-- Cloak and Lantern: night (the Traitors' Room and the murder), dawn (7-9am silence) and the 9am letters.
-- Day:        09:00-20:00  everyone may talk; missions
-- Round table 20:00-22:00  Hall only
-- Night:      22:00-07:00  only the Traitors' Room is open; the Traitors choose a victim
-- Dawn:       07:00-09:00  the castle is silent; nobody can do anything
-- 09:00 the letters arrive: survivors learn who died, the victim learns they are a ghost.

alter table games drop constraint if exists games_phase_check;
alter table games add constraint games_phase_check check (phase in ('day', 'roundtable', 'night', 'dawn'));
alter table rooms drop constraint if exists rooms_kind_check;
alter table rooms add constraint rooms_kind_check check (kind in ('hall', 'private', 'traitors'));

-- ---------- the real-time clock ----------
create or replace function clock_phase_at(p_tz text, p_t timestamptz)
returns table(phase text, ends_at timestamptz) language plpgsql stable as $$
declare lt timestamp; d date; tod time;
begin
  lt := p_t at time zone p_tz;
  d := lt::date; tod := lt::time;
  if tod >= time '09:00' and tod < time '20:00' then
    return query select 'day'::text, ((d + time '20:00') at time zone p_tz);
  elsif tod >= time '20:00' and tod < time '22:00' then
    return query select 'roundtable'::text, ((d + time '22:00') at time zone p_tz);
  elsif tod >= time '22:00' then
    return query select 'night'::text, (((d + 1) + time '07:00') at time zone p_tz);
  elsif tod < time '07:00' then
    return query select 'night'::text, ((d + time '07:00') at time zone p_tz);
  else
    return query select 'dawn'::text, ((d + time '09:00') at time zone p_tz);
  end if;
end $$;

create or replace function clock_message(p_phase text, p_day integer, p_started boolean) returns text
language sql immutable as $$
  select case p_phase
    when 'day' then case when p_started
      then 'The clock has started. Day ' || p_day || ' begins. Speak to whoever you wish, and choose your words with care.'
      else 'Day ' || p_day || ' begins. Private rooms are open again, so speak to whoever you wish.' end
    when 'roundtable' then case when p_started
      then 'The clock has started. It is the round table of day ' || p_day || '. Private rooms are closed, so make your case in the Hall.'
      else 'The round table is open. Private rooms are now closed, so make your case here in the Hall.' end
    when 'dawn' then case when p_started
      then 'The clock has started. It is dawn, and the castle is silent until the morning letters arrive.'
      else 'Night is over. The castle is silent until the morning letters arrive.' end
    else case when p_started
      then 'The clock has started. It is night on day ' || p_day || '. All rooms are closed until morning.'
      else 'Night falls on the castle. All rooms are closed until morning.' end
  end;
$$;

-- ---------- who is a living Traitor? ----------
create or replace function is_alive_traitor(gid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from player_roles pr join players p on p.id = pr.player_id
                 where pr.game_id = gid and pr.user_id = auth.uid() and pr.role = 'traitor' and p.alive)
$$;

-- ---------- the Traitors' Room ----------
create or replace function _ensure_traitors_room(p_game uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  select id into rid from rooms where game_id = p_game and kind = 'traitors' limit 1;
  if rid is null then
    if not exists (select 1 from player_roles where game_id = p_game and role = 'traitor') then return null; end if;
    insert into rooms (game_id, name, kind) values (p_game, 'The Traitors'' Room', 'traitors') returning id into rid;
  end if;
  -- living Traitors are members; nobody else
  delete from room_members rm where rm.room_id = rid and not exists (
    select 1 from player_roles pr join players p on p.id = pr.player_id
    where pr.player_id = rm.player_id and pr.role = 'traitor' and p.alive);
  insert into room_members (room_id, player_id)
  select rid, pr.player_id from player_roles pr join players p on p.id = pr.player_id
  where pr.game_id = p_game and pr.role = 'traitor' and p.alive
    and not exists (select 1 from room_members x where x.room_id = rid and x.player_id = pr.player_id);
  return rid;
end $$;

-- create the room as soon as the letters are sent, so the Traitors can see it waiting for night
create or replace function _after_roles_dealt() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.roles_dealt and not coalesce(old.roles_dealt, false) then perform _ensure_traitors_room(new.id); end if;
  return new;
end $$;
drop trigger if exists after_roles_dealt on games;
create trigger after_roles_dealt after update of roles_dealt on games for each row execute function _after_roles_dealt();

-- when anyone leaves the game (banished, murdered, stepped back) they lose the Traitors' Room at once
create or replace function _after_player_out() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.alive and not new.alive then
    delete from room_members rm using rooms r where rm.room_id = r.id and r.kind = 'traitors' and rm.player_id = new.id;
  end if;
  return new;
end $$;
drop trigger if exists after_player_out on players;
create trigger after_player_out after update of alive on players for each row execute function _after_player_out();

-- ---------- nights and the murder ----------
create table if not exists nights (
  id bigint generated always as identity primary key,
  game_id uuid not null references games(id) on delete cascade,
  day integer not null,
  status text not null default 'choosing' check (status in ('choosing', 'decided', 'delivered')),
  victim uuid references players(id) on delete set null,
  method text,                         -- 'agreed' | 'random' | 'none'
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  delivered_at timestamptz
);
alter table nights enable row level security;
create policy "living traitors see their nights" on nights for select using (is_alive_traitor(game_id));
grant select on nights to authenticated;

create table if not exists murder_votes (
  night_id bigint not null references nights(id) on delete cascade,
  game_id uuid not null references games(id) on delete cascade,
  traitor uuid not null references players(id) on delete cascade,
  target uuid not null references players(id) on delete cascade,
  updated_at timestamptz not null default now(),
  primary key (night_id, traitor)
);
alter table murder_votes enable row level security;
create policy "living traitors see the choices" on murder_votes for select using (is_alive_traitor(game_id));
grant select on murder_votes to authenticated;

alter publication supabase_realtime add table nights, murder_votes;

create or replace function _night_open(p_game uuid) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; nid bigint; tr uuid;
begin
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' or not g.roles_dealt then return null; end if;
  if exists (select 1 from nights where game_id = p_game and status <> 'delivered') then return null; end if;
  if exists (select 1 from nights where game_id = p_game and day = g.day) then return null; end if;
  tr := _ensure_traitors_room(p_game);
  insert into nights (game_id, day) values (p_game, g.day) returning id into nid;
  if tr is not null then
    insert into messages (room_id, player_id, body, is_system) values (tr, null,
      'Night has fallen, and this room is yours. Choose tonight''s victim from the Faithful. Every Traitor must pick the same name. If you cannot agree by 7am, fate will choose from your picks.', true);
  end if;
  return nid;
end $$;

-- If every living Traitor has picked the same Faithful, the deed is decided.
create or replace function _night_check(p_night bigint) returns boolean
language plpgsql security definer set search_path = public as $$
declare n nights; n_tr int; agreed uuid; tr uuid;
begin
  select * into n from nights where id = p_night for update;
  if n.status <> 'choosing' then return false; end if;
  select count(*) into n_tr from player_roles pr join players p on p.id = pr.player_id
    where pr.game_id = n.game_id and pr.role = 'traitor' and p.alive;
  select mv.target into agreed from murder_votes mv join players p on p.id = mv.traitor
    where mv.night_id = p_night and p.alive group by mv.target having count(*) = n_tr and n_tr > 0;
  if agreed is null then return false; end if;
  update nights set status = 'decided', victim = agreed, method = 'agreed', decided_at = now() where id = p_night;
  select id into tr from rooms where game_id = n.game_id and kind = 'traitors' limit 1;
  if tr is not null then
    insert into messages (room_id, player_id, body, is_system) values (tr, null,
      'It is decided. ' || _name(agreed) || ' will not see the morning.', true);
  end if;
  return true;
end $$;

-- End of night: settle the victim (agreed, or a random pick from the Traitors' choices, or from all the Faithful).
create or replace function _night_resolve(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare n nights; pick uuid;
begin
  select * into n from nights where game_id = p_game and status = 'choosing' order by id desc limit 1 for update;
  if not found then return; end if;
  if _night_check(n.id) then return; end if;
  if not exists (select 1 from player_roles pr join players p on p.id = pr.player_id where pr.game_id = p_game and pr.role = 'traitor' and p.alive) then
    update nights set status = 'decided', method = 'none', decided_at = now() where id = n.id; return;
  end if;
  select mv.target into pick from murder_votes mv join players p on p.id = mv.target join player_roles pr on pr.player_id = mv.target
    where mv.night_id = n.id and p.alive and pr.role = 'faithful' order by random() limit 1;
  if pick is null then
    select p.id into pick from players p join player_roles pr on pr.player_id = p.id
      where p.game_id = p_game and p.alive and pr.role = 'faithful' order by random() limit 1;
  end if;
  update nights set status = 'decided', victim = pick, method = case when pick is null then 'none' else 'random' end, decided_at = now() where id = n.id;
end $$;

-- 9am: the letters. The victim becomes a ghost.
create or replace function _night_deliver(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare n nights; g games; vname text;
begin
  select * into n from nights where game_id = p_game and status = 'decided' order by id desc limit 1 for update;
  if not found then return; end if;
  select * into g from games where id = p_game;
  vname := _name(n.victim);
  insert into letters (game_id, player_id, user_id, kind, day, title, body)
  select p_game, p.id, p.user_id, 'survived', g.day, 'You survived the night',
    'Morning has come, and you are still standing.' || E'\n\n' ||
    case when n.victim is null then 'For once, the Traitors did not strike. Nobody was murdered in the night.'
         else 'The Traitors struck in the dark. ' || vname || ' was murdered, and their ghost now walks the castle.' end || E'\n\n' ||
    'Watch closely today. The cloaks are still among you.'
  from players p where p.game_id = p_game and p.alive and p.id is distinct from n.victim;
  if n.victim is not null then
    insert into letters (game_id, player_id, user_id, kind, day, title, body)
    select p_game, p.id, p.user_id, 'murdered', g.day, 'The Traitors have murdered you',
      'The Traitors came for you in the night. You will not see another day in the castle.' || E'\n\n' ||
      'You are now a ghost. You can still watch everything that happens, but you can no longer speak, vote or take part.' || E'\n\n' ||
      'Thank you for keeping the lantern lit for as long as you did.'
    from players p where p.id = n.victim;
    update players set alive = false where id = n.victim;
    perform _hall_say(p_game, 'The morning letters have arrived. In the night, the Traitors murdered ' || vname || '. Their ghost will watch the rest of the game in silence.');
  else
    perform _hall_say(p_game, 'The morning letters have arrived. Remarkably, nobody was murdered in the night.');
  end if;
  update nights set status = 'delivered', delivered_at = now() where id = n.id;
end $$;

-- A Traitor picks (or changes) their choice of victim.
create or replace function nominate_victim(p_game uuid, p_target uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g games; n nights; me players;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' then raise exception 'This game is not in play'; end if;
  select p.* into me from players p join player_roles pr on pr.player_id = p.id
    where p.game_id = p_game and p.user_id = auth.uid() and p.alive and pr.role = 'traitor';
  if not found then raise exception 'Only a living Traitor can choose a victim'; end if;
  select * into n from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
  if not found then raise exception 'You can only choose a victim at night'; end if;
  if n.status <> 'choosing' then raise exception 'The victim has already been chosen'; end if;
  if not exists (select 1 from players p join player_roles pr on pr.player_id = p.id
                 where p.id = p_target and p.game_id = p_game and p.alive and pr.role = 'faithful') then
    raise exception 'You can only choose one of the living Faithful';
  end if;
  insert into murder_votes (night_id, game_id, traitor, target, updated_at) values (n.id, p_game, me.id, p_target, now())
  on conflict (night_id, traitor) do update set target = excluded.target, updated_at = now();
  perform _night_check(n.id);
end $$;

-- ---------- chat rules ----------
create or replace function chat_open_for_room(rid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case
      when g.status <> 'active' then true
      when r.kind = 'traitors' then (g.clock_mode = 'off' or g.phase = 'night') and is_alive_traitor(g.id)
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

-- ghosts cannot be invited into new private rooms
create or replace function create_private_room(p_game uuid, p_name text, p_members uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare my_id uuid; r uuid;
begin
  if exists (select 1 from games where id = p_game and status = 'closed') then raise exception 'This game has been closed'; end if;
  if exists (select 1 from games where id = p_game and clock_mode <> 'off' and phase <> 'day') then
    raise exception 'Private rooms can only be created during the open day';
  end if;
  select id into my_id from players where game_id = p_game and user_id = auth.uid() and alive;
  if my_id is null then raise exception 'You are not a living player in this game'; end if;
  insert into rooms(game_id, name, kind, created_by)
    values (p_game, left(trim(p_name), 40), 'private', my_id) returning id into r;
  insert into room_members(room_id, player_id) values (r, my_id);
  insert into room_members(room_id, player_id)
    select r, id from players where game_id = p_game and id = any(p_members) and id <> my_id and alive;
  return r;
end $$;

-- ---------- the clock: four phases, with the night and morning hooks ----------
CREATE OR REPLACE FUNCTION public._advance_game(p_game uuid)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare g games; cur record; guard int := 0; changed boolean := false; hall uuid; mr record; rt_open boolean; old_phase text;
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
    old_phase := g.phase;
    if g.clock_mode = 'real' then
      select * into cur from clock_phase_at(g.timezone, g.phase_ends_at);
      if cur.phase = 'day' and old_phase in ('night', 'dawn') then g.day := g.day + 1; end if;
      g.phase := cur.phase; g.phase_ends_at := cur.ends_at;
    elsif g.phase = 'day' then
      g.phase := 'roundtable'; g.phase_ends_at := g.phase_ends_at + interval '2 minutes';
    elsif g.phase = 'roundtable' then
      g.phase := 'night'; g.phase_ends_at := g.phase_ends_at + interval '90 seconds';
    elsif g.phase = 'night' then
      g.phase := 'dawn'; g.phase_ends_at := g.phase_ends_at + interval '30 seconds';
    else
      g.phase := 'day'; g.day := g.day + 1; g.phase_ends_at := g.phase_ends_at + interval '3 minutes';
    end if;
    -- hooks for each step the clock passes through
    if old_phase = 'night' and g.phase <> 'night' then perform _night_resolve(p_game); end if;
    if g.phase = 'day' and old_phase <> 'day' then
      update games set day = g.day where id = p_game;
      perform _night_deliver(p_game);
    end if;
    if g.phase = 'night' and old_phase <> 'night' then
      update games set day = g.day where id = p_game;
      perform _night_open(p_game);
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

-- starting the clock straight into the round table hour or the night opens them too
create or replace function _rt_after_start_clock() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.clock_mode <> 'off' and old.clock_mode = 'off' then
    if new.phase = 'roundtable' then perform _rt_open(new.id); end if;
    if new.phase = 'night' then perform _night_open(new.id); end if;
  end if;
  return new;
end $$;

-- ---------- test tools: bot Traitors, hints, skipping through dawn, peeking into the Traitors' Room ----------
create or replace function _hall_open_for_bots(p_game uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select g.status = 'active'
     and not exists (select 1 from roundtables t where t.game_id = g.id and t.status = 'pleas')
     and (g.clock_mode = 'off' or g.phase in ('day', 'roundtable'))
  from games g where g.id = p_game
$$;

create or replace function _test_hint(p_game uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare g games; r roundtables; n nights;
begin
  select * into g from games where id = p_game;
  if not g.roles_dealt then return 'Bots are waiting for the letters. Press "Send the letters" so everyone gets a role.'; end if;
  select * into r from roundtables where game_id = p_game and status <> 'done' order by id desc limit 1;
  if found then
    return case r.status
      when 'voting' then 'Every bot has voted. Waiting for the human players to lock in (or press Skip).'
      when 'revealing' then 'The votes are being revealed. Press Skip to jump to the result.'
      when 'pleas' then 'A human player is pleading. Press Skip to move on.'
      when 'statement' then 'Waiting for the banished player''s final words (or press Skip).'
      else 'The castle is revealing the banished player''s role.' end;
  end if;
  if g.phase = 'night' and g.clock_mode <> 'off' then
    select * into n from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
    if found and n.status = 'decided' then return 'The Traitors have chosen their victim. Press Skip for dawn.'; end if;
    if found then return 'The bot Traitors have made their choice. Waiting for the human Traitors to agree (or press Skip and fate decides).'; end if;
    return 'It is night. Press Skip for dawn.';
  end if;
  if g.phase = 'dawn' and g.clock_mode <> 'off' then return 'It is dawn and the castle is silent. Press Skip for the morning letters.'; end if;
  if exists (select 1 from missions where game_id = p_game and status = 'open') then
    return 'Every bot has answered its riddle. Waiting for the human players (or end the mission in the Mission tab).';
  end if;
  if g.clock_mode = 'off' then
    return 'Nothing for bots to do. Start a mission or open the round table. (Night and murders need the clock running.)';
  end if;
  return case g.phase
    when 'day' then 'It is the open day. Start a mission in the Mission tab, or press Skip to jump to the round table.'
    else 'The round table hour has begun. Press Skip to move to night.' end;
end $$;

-- the night part of the bots' turn (called from test_bots_act)
create or replace function _test_bots_night(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare n nights; b record; tgt uuid; cnt int := 0;
begin
  select * into n from nights where game_id = p_game and status = 'choosing' order by id desc limit 1;
  if not found then return null; end if;
  -- follow a human Traitor's pick if there is one, otherwise agree on any living Faithful
  select mv.target into tgt from murder_votes mv join players p on p.id = mv.traitor
    where mv.night_id = n.id and not p.is_bot and p.alive order by mv.updated_at desc limit 1;
  if tgt is null then
    select mv.target into tgt from murder_votes mv where mv.night_id = n.id order by mv.updated_at desc limit 1;
  end if;
  if tgt is null then
    select p.id into tgt from players p join player_roles pr on pr.player_id = p.id
      where p.game_id = p_game and p.alive and pr.role = 'faithful' order by random() limit 1;
  end if;
  if tgt is null then return null; end if;
  for b in select p.* from players p join player_roles pr on pr.player_id = p.id
           where p.game_id = p_game and p.alive and p.is_bot and pr.role = 'traitor' loop
    if not exists (select 1 from murder_votes where night_id = n.id and traitor = b.id and target = tgt) then
      insert into murder_votes (night_id, game_id, traitor, target, updated_at) values (n.id, p_game, b.id, tgt, now())
      on conflict (night_id, traitor) do update set target = excluded.target, updated_at = now();
      cnt := cnt + 1;
    end if;
  end loop;
  perform _night_check(n.id);
  if cnt = 0 then return null; end if;
  return cnt || ' bot Traitors chose ' || _name(tgt);
end $$;

create or replace function test_bots_act(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; r roundtables; b record; t record; tgt uuid; did text[] := '{}'; n int; ok boolean; m missions;
  sp uuid; hall uuid; guard int; nt text;
  reasons text[] := array['Something about their story does not add up.','Too quiet at breakfast.','They changed the subject far too quickly.',
    'Gut feeling, I am afraid.','They voted strangely last time.','Far too calm for someone with nothing to hide.',
    'They keep agreeing with everyone.','I saw them whispering in a private room.'];
  pleas text[] := array['I swear on my lantern, I am Faithful. Look elsewhere.','You are making a terrible mistake. The real Traitor is laughing at you.',
    'I have helped every mission. Why would a Traitor do that?','Banish me and you lose one of your best allies.'];
  words text[] := array['You will regret this. Watch your backs.','It was an honour to sit at this table.','I hope you know what you are doing.',
    'Trust no one by candlelight.'];
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;

  select * into m from missions where game_id = p_game and status = 'open' order by id desc limit 1;
  if found then
    n := 0;
    for t in select mt.*, rd.answers from mission_tasks mt join players p on p.id = mt.player_id join riddles rd on rd.id = mt.riddle_id
             where mt.mission_id = m.id and p.is_bot and mt.answered_at is null loop
      ok := random() < 0.6;
      update mission_tasks set answer = case when ok then t.answers[1] else 'no idea' end, correct = ok, answered_at = now() where id = t.id;
      update missions set answered = answered + 1, solved = solved + case when ok then 1 else 0 end where id = m.id;
      n := n + 1;
    end loop;
    if n > 0 then
      did := did || (n || ' bots answered their riddles');
      select * into m from missions where id = m.id;
      if m.answered >= m.total then perform _finish_mission(m.id); end if;
    end if;
  end if;

  select * into r from roundtables where game_id = p_game and status <> 'done' order by id desc limit 1;
  if found then
    if r.status = 'voting' then
      n := 0;
      for b in select p.* from players p where p.game_id = p_game and p.alive and p.is_bot
               and not (r.round = 2 and p.id = any(r.tied))
               and not exists (select 1 from votes v where v.rt_id = r.id and v.round = r.round and v.voter = p.id) loop
        select p2.id into tgt from players p2 where p2.game_id = p_game and p2.alive and p2.id <> b.id
          and (r.round = 1 or p2.id = any(r.candidates)) order by random() limit 1;
        continue when tgt is null;
        insert into votes (rt_id, game_id, round, voter, voter_user, target, reason)
        values (r.id, p_game, r.round, b.id, b.user_id, tgt, _pick(reasons));
        update roundtables set locked = array_append(locked, b.id) where id = r.id;
        n := n + 1;
      end loop;
      if n > 0 then did := did || (n || ' bots locked in their votes'); end if;
    elsif r.status = 'pleas' then
      sp := r.tied[1 + least(array_length(r.tied, 1) - 1, greatest(0, floor(extract(epoch from now() - r.stage_started_at) / r.plea_s)::int))];
      if exists (select 1 from players where id = sp and is_bot)
         and not exists (select 1 from messages where room_id = hall and player_id = sp and created_at >= r.stage_started_at
                         + make_interval(secs => r.plea_s * (array_position(r.tied, sp) - 1))) then
        insert into messages (room_id, player_id, body) values (hall, sp, _pick(pleas));
        did := did || (_name(sp) || ' made their plea');
      end if;
    elsif r.status = 'statement' and exists (select 1 from players where id = r.banished and is_bot) then
      perform _rt_to_final(r.id, coalesce((select body from final_words where player_id = r.banished), _pick(words)));
      did := did || (_name(r.banished) || ' gave their final words');
    end if;
    guard := 0;
    while guard < 6 and _rt_tick(r.id) loop guard := guard + 1; end loop;
  end if;

  nt := _test_bots_night(p_game);
  if nt is not null then did := did || nt; end if;

  if array_length(did, 1) is null then return _test_hint(p_game); end if;
  return array_to_string(did, '. ') || '.';
end $$;

create or replace function test_bots_auto(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; b players; hall uuid; tr uuid; said text := ''; acted text;
  lines text[] := array['Has anyone else noticed how quiet it has been?','I trust nobody in this castle.','We need to talk about last night.',
    'I think we should all share who we suspect.','That mission went suspiciously badly.','Can I have a word in private later?',
    'I am Faithful, for what it is worth.','Someone here is lying, and I intend to find out who.','Who has not said a word all day?',
    'I have my eye on someone, but I am not saying who yet.','If you are Faithful, prove it.','The candles are burning low tonight.'];
  tlines text[] := array['Who do we take tonight?','The loud ones are dangerous. Let us silence one.','Nobody suspects us yet. Keep it that way.',
    'I say we go for whoever is closest to the truth.','Agreed. Let it be done quickly.','We must not vote together at the round table.'];
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then return 'The game has not started yet.'; end if;
  if g.roles_dealt and _hall_open_for_bots(p_game) and random() < 0.65 then
    select * into b from players p where p.game_id = p_game and p.alive and p.is_bot
      and not exists (select 1 from roundtables t where t.game_id = p_game and t.status in ('statement','final') and t.banished = p.id)
      order by random() limit 1;
    if found then
      select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
      insert into messages (room_id, player_id, body) values (hall, b.id, _pick(lines));
      said := b.display_name || ' spoke in the Hall. ';
    end if;
  elsif g.roles_dealt and g.phase = 'night' and g.clock_mode <> 'off' and random() < 0.5 then
    select p.* into b from players p join player_roles pr on pr.player_id = p.id
      where p.game_id = p_game and p.alive and p.is_bot and pr.role = 'traitor' order by random() limit 1;
    select id into tr from rooms where game_id = p_game and kind = 'traitors' limit 1;
    if b.id is not null and tr is not null then
      insert into messages (room_id, player_id, body) values (tr, b.id, _pick(tlines));
      said := b.display_name || ' whispered in the Traitors'' Room. ';
    end if;
  end if;
  acted := test_bots_act(p_game);
  return said || acted;
end $$;

create or replace function test_skip(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint; guard int := 0; st text; nphase text; nends timestamptz; nday int; mr record; hall uuid;
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  select id, status into rid, st from roundtables where game_id = p_game and status <> 'done' order by id desc limit 1;
  if rid is not null then
    update roundtables set stage_ends_at = now() where id = rid;
    while guard < 1 and _rt_tick(rid) loop guard := guard + 1; end loop;
    return 'Skipped the round table ' || case st when 'voting' then 'voting' when 'revealing' then 'reveal' when 'pleas' then 'pleas'
      when 'statement' then 'final words' else 'role reveal' end || '.';
  end if;
  if g.clock_mode = 'fast' then
    update games set phase_ends_at = now() where id = p_game;
    perform _advance_game(p_game);
    select * into g from games where id = p_game;
    return 'Skipped ahead. It is now ' || case g.phase when 'day' then 'day ' || g.day when 'roundtable' then 'the round table'
      when 'dawn' then 'dawn' else 'night' end || '.';
  end if;
  if g.clock_mode = 'real' then
    nday := g.day;
    if g.phase = 'day' then nphase := 'roundtable'; nends := _next_wall(g.timezone, time '22:00');
    elsif g.phase = 'roundtable' then nphase := 'night'; nends := _next_wall(g.timezone, time '07:00');
    elsif g.phase = 'night' then nphase := 'dawn'; nends := _next_wall(g.timezone, time '09:00');
    else nphase := 'day'; nday := g.day + 1; nends := _next_wall(g.timezone, time '20:00');
    end if;
    update games set phase = nphase, day = nday, phase_ends_at = nends where id = p_game;
    if g.phase = 'night' then perform _night_resolve(p_game); end if;
    if nphase = 'day' then perform _night_deliver(p_game); end if;
    if nphase = 'night' then perform _night_open(p_game); end if;
    if nphase <> 'day' then
      for mr in select id from missions where game_id = p_game and status = 'open' loop perform _finish_mission(mr.id); end loop;
    end if;
    select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
    if hall is not null then
      insert into messages (room_id, player_id, body, is_system) values (hall, null, clock_message(nphase, nday, false), true);
    end if;
    if nphase = 'roundtable' then perform _rt_open(p_game); end if;
    return 'Skipped ahead. It is now ' || case nphase when 'day' then 'day ' || nday when 'roundtable' then 'the round table'
      when 'dawn' then 'dawn' else 'night' end || ', and the real clock carries on from here.';
  end if;
  return 'Nothing to skip. Start the clock, start a mission or open the round table first.';
end $$;

-- See what the Traitors are saying and who they are choosing (testing only: spoils the game for the host).
create or replace function test_peek_traitors(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare tr uuid; n nights; out text := ''; m record; v record;
begin
  perform _test_guard(p_game);
  select id into tr from rooms where game_id = p_game and kind = 'traitors' limit 1;
  if tr is null then return 'There is no Traitors'' Room yet. Send the letters first.'; end if;
  select * into n from nights where game_id = p_game order by id desc limit 1;
  if found then
    out := 'Night of day ' || n.day || ': ' || case n.status when 'choosing' then 'still choosing' when 'decided' then 'decided' else 'letters delivered' end ||
      case when n.victim is not null then ' (victim: ' || _name(n.victim) || ', ' || n.method || ')' else '' end || E'\n';
    for v in select _name(traitor) t, _name(target) x from murder_votes where night_id = n.id loop
      out := out || '  ' || v.t || ' picks ' || v.x || E'\n';
    end loop;
  end if;
  out := out || E'\nLast words in the room:\n';
  for m in select * from (select * from messages where room_id = tr order by id desc limit 8) s order by id loop
    out := out || coalesce(_name(m.player_id), 'Host') || ': ' || m.body || E'\n';
  end loop;
  return out;
end $$;

-- ---------- permissions ----------
revoke execute on function _ensure_traitors_room(uuid), _after_roles_dealt(), _after_player_out(), _night_open(uuid), _night_check(bigint),
  _night_resolve(uuid), _night_deliver(uuid), _test_bots_night(uuid) from public, anon, authenticated;
revoke execute on function nominate_victim(uuid, uuid), test_peek_traitors(uuid) from public, anon;
grant execute on function nominate_victim(uuid, uuid), test_peek_traitors(uuid), is_alive_traitor(uuid) to authenticated;

-- games already running with letters sent get their Traitors' Room now
select _ensure_traitors_room(id) from games where status = 'active' and roles_dealt;
