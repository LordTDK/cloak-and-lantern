-- Test tools, round two: bots chat by themselves, the panel explains what bots are waiting for,
-- and Skip works with the real-time clock as well as fast test mode.

-- Next time the wall clock (in the game's time zone) reads p_t, after now.
create or replace function _next_wall(p_tz text, p_t time) returns timestamptz
language plpgsql stable set search_path = public as $$
declare d date := (now() at time zone p_tz)::date; ts timestamptz;
begin
  ts := (d + p_t) at time zone p_tz;
  if ts <= now() then ts := ((d + 1) + p_t) at time zone p_tz; end if;
  return ts;
end $$;

-- Can a bot speak in the Hall right now?
create or replace function _hall_open_for_bots(p_game uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select g.status = 'active'
     and not exists (select 1 from roundtables t where t.game_id = g.id and t.status = 'pleas')
     and (g.clock_mode = 'off' or g.phase in ('day', 'roundtable'))
  from games g where g.id = p_game
$$;

-- What are the bots waiting for? Plain English for the test panel.
create or replace function _test_hint(p_game uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare g games; r roundtables;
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
  if exists (select 1 from missions where game_id = p_game and status = 'open') then
    return 'Every bot has answered its riddle. Waiting for the human players (or end the mission in the Mission tab).';
  end if;
  if g.clock_mode = 'off' then
    return 'Nothing for bots to do. Start a mission (Mission tab) or open the round table (Round Table tab).';
  end if;
  return case g.phase
    when 'day' then 'It is the open day. Start a mission in the Mission tab, or press Skip to jump to the round table.'
    when 'roundtable' then 'The round table hour has begun. Press Skip to move to night.'
    else 'It is night. Bots will choose a murder victim once that part of the game is built. Press Skip for dawn.' end;
end $$;

-- Every bot does whatever the current stage asks of it. Returns a short summary or a hint.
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

  if array_length(did, 1) is null then return _test_hint(p_game); end if;
  return array_to_string(did, '. ') || '.';
end $$;

-- Automatic mode: now and then a bot says something in the Hall, then every bot does its job.
create or replace function test_bots_auto(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; b players; hall uuid; said text := ''; acted text;
  lines text[] := array['Has anyone else noticed how quiet it has been?','I trust nobody in this castle.','We need to talk about last night.',
    'I think we should all share who we suspect.','That mission went suspiciously badly.','Can I have a word in private later?',
    'I am Faithful, for what it is worth.','Someone here is lying, and I intend to find out who.','Who has not said a word all day?',
    'I have my eye on someone, but I am not saying who yet.','If you are Faithful, prove it.','The candles are burning low tonight.'];
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then return 'The game has not started yet.'; end if;
  if g.roles_dealt and _hall_open_for_bots(p_game) and random() < 0.4 then
    select * into b from players where game_id = p_game and alive and is_bot order by random() limit 1;
    if found then
      select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
      insert into messages (room_id, player_id, body) values (hall, b.id, _pick(lines));
      said := b.display_name || ' spoke in the Hall. ';
    end if;
  end if;
  acted := test_bots_act(p_game);
  return said || acted;
end $$;

-- Jump to the end of whatever is happening now. Works with the real-time clock too.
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
    return 'Skipped ahead. It is now ' || case g.phase when 'day' then 'day ' || g.day when 'roundtable' then 'the round table' else 'night' end || '.';
  end if;
  if g.clock_mode = 'real' then
    -- move on one phase, and let it run until the next real boundary (8pm, 10pm or 7am)
    nday := g.day;
    if g.phase = 'day' then nphase := 'roundtable'; nends := _next_wall(g.timezone, time '22:00');
    elsif g.phase = 'roundtable' then nphase := 'night'; nends := _next_wall(g.timezone, time '07:00');
    else nphase := 'day'; nday := g.day + 1; nends := _next_wall(g.timezone, time '20:00');
    end if;
    update games set phase = nphase, day = nday, phase_ends_at = nends where id = p_game;
    if nphase <> 'day' then
      for mr in select id from missions where game_id = p_game and status = 'open' loop perform _finish_mission(mr.id); end loop;
    end if;
    select id into hall from rooms where game_id = p_game and kind = 'hall' limit 1;
    if hall is not null then
      insert into messages (room_id, player_id, body, is_system) values (hall, null, clock_message(nphase, nday, false), true);
    end if;
    if nphase = 'roundtable' then perform _rt_open(p_game); end if;
    return 'Skipped ahead. It is now ' || case nphase when 'day' then 'day ' || nday when 'roundtable' then 'the round table' else 'night' end ||
      ', and the real clock carries on from here.';
  end if;
  return 'Nothing to skip. Start the clock, start a mission or open the round table first.';
end $$;

revoke execute on function _next_wall(text, time), _hall_open_for_bots(uuid), _test_hint(uuid) from public, anon, authenticated;
revoke execute on function test_bots_auto(uuid) from public, anon;
grant execute on function test_bots_auto(uuid) to authenticated;

-- (follow-up) Bots chat more often, and a banished bot stays quiet while its role is revealed.
-- See the live definition of test_bots_auto: chance 0.65, excludes the banished player during 'statement' and 'final'.
