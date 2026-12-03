-- Cloak and Lantern: test tools (bot players and host shortcuts).
-- Master switch: turn everything off for beta with
--   update app_settings set value = 'false' where key = 'test_tools';

create table if not exists app_settings (key text primary key, value jsonb not null);
alter table app_settings enable row level security;
insert into app_settings (key, value) values ('test_tools', 'true') on conflict (key) do nothing;

alter table players add column if not exists is_bot boolean not null default false;

create or replace function test_tools_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select value = 'true'::jsonb from app_settings where key = 'test_tools'), false)
$$;

create or replace function _test_guard(p_game uuid) returns games
language plpgsql security definer set search_path = public as $$
declare g games;
begin
  if not test_tools_enabled() then raise exception 'Test tools are switched off'; end if;
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game;
  if not found then raise exception 'Game not found'; end if;
  if g.host_id <> auth.uid() then raise exception 'Only the host can use the test tools'; end if;
  return g;
end $$;

create or replace function _pick(p text[]) returns text
language sql volatile as $$ select p[1 + floor(random() * array_length(p, 1))::int] $$;

-- Add bot players to a game that has not started yet.
create or replace function test_add_bots(p_game uuid, p_count int) returns int
language plpgsql security definer set search_path = public as $$
declare g games; n int; added int := 0; nm text;
  names text[] := array['Agnes','Bartholomew','Constance','Desmond','Edith','Fenwick','Gwendolyn','Horace','Imogen','Jasper',
    'Lavinia','Mortimer','Nell','Percival','Rosalind','Silas','Tabitha','Ulric','Winifred','Ambrose','Beatrix','Cuthbert'];
begin
  g := _test_guard(p_game);
  if g.status <> 'lobby' then raise exception 'Bots can only join before the game starts'; end if;
  for i in 1..least(greatest(p_count, 1), 20) loop
    select count(*) into n from players where game_id = p_game;
    exit when n >= 20;
    select x into nm from unnest(names) x
      where not exists (select 1 from players where game_id = p_game and display_name = x || ' (bot)')
      order by random() limit 1;
    exit when nm is null;
    insert into players (game_id, user_id, display_name, is_bot) values (p_game, gen_random_uuid(), nm || ' (bot)', true);
    added := added + 1;
  end loop;
  return added;
end $$;

-- Every bot does whatever the current stage asks of it. Returns a short summary.
create or replace function test_bots_act(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; r roundtables; b record; t record; tgt uuid; did text[] := '{}'; n int; ok boolean; m missions;
  sp uuid; hall uuid; guard int;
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

  -- Missions: bots answer their riddles (about 60% get it right)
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

  -- Round table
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

  if array_length(did, 1) is null then return 'The bots have nothing to do right now.'; end if;
  return array_to_string(did, '. ') || '.';
end $$;

-- A random bot says something in the Hall (ignores chat hours, test only).
create or replace function test_bots_chat(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; b players; hall uuid; line text;
  lines text[] := array['Has anyone else noticed how quiet it has been?','I trust nobody in this castle.','We need to talk about last night.',
    'I think we should all share who we suspect.','That mission went suspiciously badly.','Can I have a word in private later?',
    'I am Faithful, for what it is worth.','Someone here is lying, and I intend to find out who.'];
begin
  g := _test_guard(p_game);
  select * into b from players where game_id = p_game and alive and is_bot order by random() limit 1;
  if not found then return 'There are no bots left in the castle.'; end if;
  select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
  line := _pick(lines);
  insert into messages (room_id, player_id, body) values (hall, b.id, line);
  return b.display_name || ' spoke in the Hall.';
end $$;

-- Jump to the end of whatever is happening now.
create or replace function test_skip(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint; guard int := 0; st text;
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
  if g.clock_mode <> 'off' then
    update games set phase_ends_at = now() where id = p_game;
    perform _advance_game(p_game);
    return 'Skipped to the next part of the day.';
  end if;
  return 'Nothing to skip. Start the clock or open the round table first.';
end $$;

-- See everyone's role (testing only: this spoils the game for the host).
create or replace function test_roles(p_game uuid)
returns table (name text, role text, alive boolean, is_bot boolean)
language plpgsql security definer set search_path = public as $$
begin
  perform _test_guard(p_game);
  return query select p.display_name, coalesce(pr.role, 'not dealt'), p.alive, p.is_bot
    from players p left join player_roles pr on pr.player_id = p.id
    where p.game_id = p_game order by pr.role desc nulls last, p.joined_at;
end $$;

revoke execute on function _test_guard(uuid), _pick(text[]) from public, anon, authenticated;
revoke execute on function test_add_bots(uuid, int), test_bots_act(uuid), test_bots_chat(uuid), test_skip(uuid), test_roles(uuid) from public, anon;
grant execute on function test_add_bots(uuid, int), test_bots_act(uuid), test_bots_chat(uuid), test_skip(uuid), test_roles(uuid), test_tools_enabled() to authenticated;
