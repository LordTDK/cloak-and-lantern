-- Cloak and Lantern: the round table (voting, reveal, ties and pleas, final words, role reveal)

-- Prepared final words: every player can write these in advance and edit them at any time.
create table if not exists final_words (
  player_id uuid primary key references players(id) on delete cascade,
  user_id uuid not null,
  body text not null default '' check (char_length(body) <= 600),
  updated_at timestamptz not null default now()
);
alter table final_words enable row level security;
create policy "see own final words" on final_words for select using (user_id = auth.uid());
grant select on final_words to authenticated;

create table if not exists roundtables (
  id bigint generated always as identity primary key,
  game_id uuid not null references games(id) on delete cascade,
  day integer not null default 0,
  round integer not null default 1 check (round in (1, 2)),
  status text not null default 'voting' check (status in ('voting','revealing','pleas','statement','final','done')),
  candidates uuid[],                 -- null = every living player; for a revote, only the tied players
  tied uuid[],                       -- plea order
  plea_s integer,
  locked uuid[] not null default '{}',   -- players who have locked in this round (names only, never targets)
  reveal_step_ms integer,
  stage_started_at timestamptz not null default now(),
  stage_ends_at timestamptz,         -- null = no deadline (clock off: the host closes voting)
  banished uuid references players(id) on delete set null,
  banished_role text,
  final_words text,
  outcome text,                      -- 'banished' | 'random' | 'none'
  created_at timestamptz not null default now()
);
alter table roundtables enable row level security;
create policy "see round tables in own game" on roundtables for select using (is_player_in_game(game_id) or is_game_host(game_id));
grant select on roundtables to authenticated;
create index if not exists roundtables_game on roundtables(game_id, id desc);

create table if not exists votes (
  id bigint generated always as identity primary key,
  rt_id bigint not null references roundtables(id) on delete cascade,
  game_id uuid not null references games(id) on delete cascade,
  round integer not null,
  voter uuid not null references players(id) on delete cascade,
  voter_user uuid not null,
  target uuid not null references players(id) on delete cascade,
  reason text not null check (char_length(reason) between 2 and 280),
  reveal_pos integer,
  created_at timestamptz not null default now(),
  unique (rt_id, round, voter)
);
alter table votes enable row level security;

-- Votes stay secret until the reveal starts; only the most recent round table can be read.
create or replace function vote_visible(p_rt bigint, p_round int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from roundtables r
    where r.id = p_rt
      and (is_player_in_game(r.game_id) or is_game_host(r.game_id))
      and r.id = (select max(id) from roundtables x where x.game_id = r.game_id)
      and (p_round < r.round or r.status <> 'voting'))
$$;
create policy "see own vote or revealed votes" on votes for select using (voter_user = auth.uid() or vote_visible(rt_id, round));
grant select on votes to authenticated;

alter publication supabase_realtime add table roundtables, votes;

-- Timings: real games are slower than fast test mode.
create or replace function _rt_timing(p_game uuid, out step_ms int, out plea_s int, out revote_s int, out statement_s int)
language sql stable set search_path = public as $$
  select case when g.clock_mode = 'real' then 5000 else 2500 end,
         case when g.clock_mode = 'real' then 120 else 30 end,
         case when g.clock_mode = 'real' then 600 else 60 end,
         case when g.clock_mode = 'real' then 300 else 60 end
  from games g where g.id = p_game
$$;

create or replace function _hall_say(p_game uuid, p_body text) returns void
language sql security definer set search_path = public as $$
  insert into messages (room_id, player_id, body, is_system)
  select id, null, p_body, true from rooms where game_id = p_game and kind = 'hall' limit 1;
$$;

create or replace function _name(p_player uuid) returns text
language sql stable set search_path = public as $$ select display_name from players where id = p_player $$;

-- "A", "A and B", "A, B and C"
create or replace function _list(p_players uuid[]) returns text
language sql stable set search_path = public as $$
  select case when n = 0 then '' when n = 1 then names[1]
              else array_to_string(names[1:n-1], ', ') || ' and ' || names[n] end
  from (select array(select _name(x) from unnest(p_players) with ordinality t(x, o) order by o) names,
               coalesce(array_length(p_players, 1), 0) n) s
$$;

-- Open a round table for the current day (idempotent).
create or replace function _rt_open(p_game uuid) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint;
begin
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' or not g.roles_dealt then return null; end if;
  if exists (select 1 from roundtables where game_id = p_game and status <> 'done') then return null; end if;
  if g.clock_mode <> 'off' and exists (select 1 from roundtables where game_id = p_game and day = g.day) then return null; end if;
  insert into roundtables (game_id, day, stage_ends_at)
  values (p_game, g.day, case when g.clock_mode <> 'off' and g.phase = 'roundtable' then g.phase_ends_at end)
  returning id into rid;
  perform _hall_say(p_game, 'The round table is sitting. Open the Round Table tab, choose who you believe is a Traitor, give your reason and lock in your vote. Nothing is counted until every vote is locked in.');
  return rid;
end $$;

create or replace function _rt_to_statement(p_rt bigint, p_player uuid, p_outcome text) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables; t record;
begin
  select * into r from roundtables where id = p_rt;
  select * into t from _rt_timing(r.game_id);
  update roundtables set status = 'statement', banished = p_player, outcome = p_outcome,
    stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.statement_s)
  where id = p_rt;
  perform _hall_say(r.game_id, _name(p_player) || ', the round table has spoken and you have been banished. Before you leave the castle, we will hear your final words.');
end $$;

create or replace function _rt_to_final(p_rt bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables; role text; body text;
begin
  select * into r from roundtables where id = p_rt for update;
  if r.status <> 'statement' then return; end if;
  select case pr.role when 'traitor' then 'Traitor' else 'Faithful' end into role from player_roles pr where pr.player_id = r.banished;
  body := nullif(trim(coalesce(p_body, '')), '');
  if body is null then body := 'I have nothing more to say.'; end if;
  update roundtables set status = 'final', final_words = body, banished_role = coalesce(role, 'Faithful'),
    stage_started_at = now(), stage_ends_at = now() + interval '11 seconds'
  where id = p_rt;
end $$;

-- Move a round table on by one step when its time is up. Returns true if anything changed.
create or replace function _rt_tick(p_rt bigint) returns boolean
language plpgsql security definer set search_path = public as $$
declare r roundtables; t record; n_elig int; n_locked int; maxc int; leaders uuid[]; pick uuid;
begin
  select * into r from roundtables where id = p_rt for update;
  if not found or r.status = 'done' then return false; end if;
  select * into t from _rt_timing(r.game_id);

  if r.status = 'voting' then
    select count(*) into n_elig from players p where p.game_id = r.game_id and p.alive
      and (r.round = 1 or not (p.id = any(r.tied)));
    select count(*) into n_locked from votes where rt_id = p_rt and round = r.round;
    if not ((n_elig > 0 and n_locked >= n_elig) or (r.stage_ends_at is not null and r.stage_ends_at <= now())) then
      return false;
    end if;
    if n_locked = 0 then
      update roundtables set status = 'done', outcome = 'none', stage_ends_at = null where id = p_rt;
      perform _hall_say(r.game_id, 'Not a single vote was locked in. Nobody is banished tonight.');
      return true;
    end if;
    update votes v set reveal_pos = s.rn
    from (select id, row_number() over (order by random()) rn from votes where rt_id = p_rt and round = r.round) s
    where v.id = s.id;
    update roundtables set status = 'revealing', reveal_step_ms = t.step_ms, stage_started_at = now(),
      stage_ends_at = now() + make_interval(secs => (n_locked * t.step_ms + 4000) / 1000.0)
    where id = p_rt;
    perform _hall_say(r.game_id, case when n_locked < n_elig
      then 'Time is up. ' || n_locked || ' of ' || n_elig || ' votes were locked in, and the rest are lost. The votes will now be revealed, one by one, at the Round Table.'
      else 'Every vote is locked in. They will now be revealed, one by one, at the Round Table.' end);
    return true;

  elsif r.status = 'revealing' then
    if r.stage_ends_at > now() then return false; end if;
    select max(c) into maxc from (select count(*) c from votes where rt_id = p_rt and round = r.round group by target) s;
    select array_agg(target order by random()) into leaders from (
      select target from votes where rt_id = p_rt and round = r.round group by target having count(*) = maxc) s;
    if array_length(leaders, 1) = 1 then
      perform _rt_to_statement(p_rt, leaders[1], 'banished');
    elsif r.round = 1 then
      update roundtables set status = 'pleas', tied = leaders, plea_s = t.plea_s, stage_started_at = now(),
        stage_ends_at = now() + make_interval(secs => t.plea_s * array_length(leaders, 1))
      where id = p_rt;
      perform _hall_say(r.game_id, 'The vote is tied between ' || _list(leaders) ||
        '. Each will now plead their case here in the Hall, in this order: ' || array_to_string(array(select _name(x) from unnest(leaders) with ordinality t(x, o) order by o), ', ') ||
        '. Each of you has ' || case when t.plea_s >= 60 then (t.plea_s / 60) || ' minutes' else t.plea_s || ' seconds' end ||
        '. Everyone else must listen in silence.');
    else
      pick := leaders[1 + floor(random() * array_length(leaders, 1))::int];
      perform _hall_say(r.game_id, 'The revote is tied again. The castle will not wait any longer, and fate has chosen ' || _name(pick) || '.');
      perform _rt_to_statement(p_rt, pick, 'random');
    end if;
    return true;

  elsif r.status = 'pleas' then
    if r.stage_ends_at > now() then return false; end if;
    update roundtables set status = 'voting', round = 2, candidates = r.tied, locked = '{}',
      stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.revote_s)
    where id = p_rt;
    perform _hall_say(r.game_id, 'The pleas are over. Everyone except ' || _list(r.tied) ||
      ' must now vote again, choosing between only them. If the revote is also tied, fate will decide.');
    return true;

  elsif r.status = 'statement' then
    if r.stage_ends_at > now() then return false; end if;
    perform _rt_to_final(p_rt, (select body from final_words where player_id = r.banished));
    return true;

  elsif r.status = 'final' then
    if r.stage_ends_at > now() then return false; end if;
    update players set alive = false where id = r.banished;
    update roundtables set status = 'done', stage_ends_at = null where id = p_rt;
    insert into messages (room_id, player_id, body, is_system)
    select id, r.banished, r.final_words || ' I am a ' || r.banished_role || '.', false from rooms where game_id = r.game_id and kind = 'hall' limit 1;
    perform _hall_say(r.game_id, _name(r.banished) || ' has left the castle. They were ' ||
      case when r.banished_role = 'Traitor' then 'a Traitor. The Faithful have found one of them.' else 'Faithful. The Traitors are still among you.' end);
    return true;
  end if;
  return false;
end $$;

-- Client-callable nudge: anyone in the game can ask the castle to check the time.
create or replace function rt_tick(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare rid bigint; guard int := 0;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  if not (is_player_in_game(p_game) or is_game_host(p_game)) then raise exception 'You are not in this game'; end if;
  select id into rid from roundtables where game_id = p_game and status <> 'done' order by id desc limit 1;
  if rid is null then return; end if;
  while guard < 6 and _rt_tick(rid) loop guard := guard + 1; end loop;
end $$;

create or replace function open_roundtable(p_game uuid) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game;
  if not found then raise exception 'Game not found'; end if;
  if g.host_id <> auth.uid() then raise exception 'Only the host can open the round table'; end if;
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  if not g.roles_dealt then raise exception 'Send the letters first, so everyone knows their role'; end if;
  if g.clock_mode <> 'off' then raise exception 'With the clock running, the round table opens by itself at the round table hour'; end if;
  if exists (select 1 from roundtables where game_id = p_game and status <> 'done') then raise exception 'The round table is already sitting'; end if;
  rid := _rt_open(p_game);
  return rid;
end $$;

create or replace function close_voting(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game;
  if not found then raise exception 'Game not found'; end if;
  if g.host_id <> auth.uid() then raise exception 'Only the host can close the voting'; end if;
  if g.clock_mode = 'real' then raise exception 'In a real-time game, voting closes by itself at the deadline'; end if;
  select id into rid from roundtables where game_id = p_game and status = 'voting' order by id desc limit 1;
  if rid is null then raise exception 'Nobody is voting right now'; end if;
  update roundtables set stage_ends_at = now() where id = rid;
  perform rt_tick(p_game);
end $$;

create or replace function lock_vote(p_rt bigint, p_target uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables; me players; tgt players; reason text;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into r from roundtables where id = p_rt for update;
  if not found then raise exception 'Round table not found'; end if;
  if r.status <> 'voting' then raise exception 'Voting is closed'; end if;
  if r.stage_ends_at is not null and r.stage_ends_at <= now() then raise exception 'Time is up for voting'; end if;
  select * into me from players where game_id = r.game_id and user_id = auth.uid() and alive;
  if not found then raise exception 'Only players still in the castle can vote'; end if;
  if r.round = 2 and me.id = any(r.tied) then raise exception 'You are one of the tied players, so you do not vote this time'; end if;
  select * into tgt from players where id = p_target and game_id = r.game_id and alive;
  if not found then raise exception 'That player cannot be voted for'; end if;
  if tgt.id = me.id then raise exception 'You cannot vote for yourself'; end if;
  if r.round = 2 and not (tgt.id = any(r.candidates)) then raise exception 'In the revote you can only choose between the tied players'; end if;
  reason := trim(coalesce(p_reason, ''));
  if char_length(reason) < 2 then raise exception 'Give a reason for your vote'; end if;
  if char_length(reason) > 280 then raise exception 'Keep your reason under 280 characters'; end if;
  if exists (select 1 from votes where rt_id = p_rt and round = r.round and voter = me.id) then raise exception 'Your vote is already locked in'; end if;
  insert into votes (rt_id, game_id, round, voter, voter_user, target, reason)
  values (p_rt, r.game_id, r.round, me.id, auth.uid(), tgt.id, reason);
  update roundtables set locked = array_append(locked, me.id) where id = p_rt;
  perform _rt_tick(p_rt);
end $$;

create or replace function save_final_words(p_game uuid, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare me players;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into me from players where game_id = p_game and user_id = auth.uid();
  if not found then raise exception 'You are not in this game'; end if;
  if char_length(coalesce(p_body, '')) > 600 then raise exception 'Keep your final words under 600 characters'; end if;
  insert into final_words (player_id, user_id, body, updated_at) values (me.id, auth.uid(), coalesce(p_body, ''), now())
  on conflict (player_id) do update set body = excluded.body, updated_at = now();
end $$;

create or replace function deliver_final_words(p_rt bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into r from roundtables where id = p_rt;
  if not found or r.status <> 'statement' then raise exception 'There are no final words to give right now'; end if;
  if not exists (select 1 from players where id = r.banished and user_id = auth.uid()) then raise exception 'Only the banished player can speak now'; end if;
  if char_length(coalesce(p_body, '')) > 600 then raise exception 'Keep your final words under 600 characters'; end if;
  perform _rt_to_final(p_rt, p_body);
end $$;

-- Chat: during pleas only the player whose turn it is may speak, and only in the Hall.
create or replace function chat_open_for_room(rid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case
      when g.status <> 'active' then true
      when exists (select 1 from roundtables t where t.game_id = g.id and t.status = 'pleas') then
        r.kind = 'hall' and exists (
          select 1 from roundtables t join players p
            on p.id = t.tied[1 + least(array_length(t.tied, 1) - 1, greatest(0, floor(extract(epoch from now() - t.stage_started_at) / t.plea_s)::int))]
          where t.game_id = g.id and t.status = 'pleas' and p.user_id = auth.uid())
      when g.clock_mode = 'off' then true
      when g.phase = 'day' then true
      when g.phase = 'roundtable' then r.kind = 'hall'
      else false end
    from rooms r join games g on g.id = r.game_id where r.id = rid
  ), false);
$$;

-- Cron: also move round tables along.
create or replace function advance_all_clocks() returns void
language plpgsql security definer set search_path = public as $$
declare r record; guard int;
begin
  for r in select id from games where status = 'active' and clock_mode <> 'off' and phase_ends_at <= now() loop
    perform _advance_game(r.id);
  end loop;
  for r in select id from roundtables where status <> 'done' and stage_ends_at <= now() loop
    guard := 0;
    while guard < 6 and _rt_tick(r.id) loop guard := guard + 1; end loop;
  end loop;
end $$;

-- The clock: open the round table at the round table hour, and do not let dawn break while it is still unresolved.
CREATE OR REPLACE FUNCTION public._advance_game(p_game uuid)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare g games; cur record; guard int := 0; changed boolean := false; hall uuid; mr record; rt_open boolean;
begin
  select * into g from games where id = p_game for update;
  if not found or g.status <> 'active' or g.clock_mode = 'off' or g.phase_ends_at is null then return false; end if;
  rt_open := exists (select 1 from roundtables where game_id = p_game and status <> 'done');
  while g.phase_ends_at <= now() and guard < 60 loop
    guard := guard + 1;
    if g.phase = 'night' and rt_open then
      -- the round table is still deciding: hold the night a little longer
      g.phase_ends_at := now() + interval '20 seconds';
      if not changed then
        update games set phase_ends_at = g.phase_ends_at where id = p_game;
        return false;
      end if;
      exit;
    end if;
    changed := true;
    if g.clock_mode = 'real' then
      select * into cur from clock_phase_at(g.timezone, g.phase_ends_at);
      if cur.phase = 'day' and g.phase = 'night' then g.day := g.day + 1; end if;
      g.phase := cur.phase; g.phase_ends_at := cur.ends_at;
    elsif g.phase = 'day' then
      g.phase := 'roundtable'; g.phase_ends_at := g.phase_ends_at + interval '2 minutes';
    elsif g.phase = 'roundtable' then
      g.phase := 'night'; g.phase_ends_at := g.phase_ends_at + interval '1 minute';
    else
      g.phase := 'day'; g.day := g.day + 1; g.phase_ends_at := g.phase_ends_at + interval '3 minutes';
    end if;
  end loop;
  if not changed then return false; end if;
  if g.phase_ends_at <= now() then
    if g.clock_mode = 'real' then
      select * into cur from clock_phase_at(g.timezone, now());
      g.phase := cur.phase; g.phase_ends_at := cur.ends_at;
    else
      g.phase_ends_at := now() + interval '1 minute';
    end if;
  end if;
  update games set phase = g.phase, day = g.day, phase_ends_at = g.phase_ends_at where id = p_game;
  if g.phase <> 'day' then
    for mr in select id from missions where game_id = p_game and status = 'open' loop
      perform _finish_mission(mr.id);
    end loop;
  end if;
  select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
  if hall is not null then
    insert into messages (room_id, player_id, body, is_system) values (hall, null, clock_message(g.phase, g.day, false), true);
  end if;
  if g.phase = 'roundtable' then
    perform _rt_open(p_game);
  end if;
  return true;
end
$function$;

-- Starting the clock straight into the round table hour should open it too.
create or replace function _rt_after_start_clock() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.clock_mode <> 'off' and old.clock_mode = 'off' and new.phase = 'roundtable' then
    perform _rt_open(new.id);
  end if;
  return new;
end $$;
drop trigger if exists rt_after_start_clock on games;
create trigger rt_after_start_clock after update of clock_mode on games
for each row execute function _rt_after_start_clock();

-- Permissions: internal helpers are not callable from the app.
revoke execute on function _rt_open(uuid), _rt_tick(bigint), _rt_to_statement(bigint, uuid, text), _rt_to_final(bigint, text),
  _hall_say(uuid, text), _rt_timing(uuid), _rt_after_start_clock() from public, anon, authenticated;
revoke execute on function rt_tick(uuid), open_roundtable(uuid), close_voting(uuid), lock_vote(bigint, uuid, text),
  save_final_words(uuid, text), deliver_final_words(bigint, text) from public, anon;
grant execute on function rt_tick(uuid), open_roundtable(uuid), close_voting(uuid), lock_vote(bigint, uuid, text),
  save_final_words(uuid, text), deliver_final_words(bigint, text) to authenticated;
