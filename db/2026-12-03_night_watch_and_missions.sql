-- Cloak and Lantern: the night watch (everyone does something at night, so the Traitors cannot be spotted
-- by who is busy on their phone) and three new mission types. Mission results stay anonymous: counts only.
-- Tables (applied as night_watch_and_missions_tables): mission_tasks.riddle_id nullable + payload jsonb;
-- mission_secrets (hidden answers); night_whispers (one per living player per night, private to the writer).

-- ---------- the night watch ----------
create or replace function whisper(p_game uuid, p_suspect uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare me players; n nights; note text;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into me from players where game_id = p_game and user_id = auth.uid() and alive;
  if not found then raise exception 'Only players still in the castle keep the night watch'; end if;
  select * into n from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
  if not found then raise exception 'The night watch is only kept at night'; end if;
  if p_suspect = me.id then raise exception 'You cannot suspect yourself'; end if;
  if not exists (select 1 from players where id = p_suspect and game_id = p_game and alive) then raise exception 'Choose someone still in the castle'; end if;
  note := trim(coalesce(p_note, ''));
  if char_length(note) < 2 then raise exception 'Write a few words about why'; end if;
  if char_length(note) > 200 then raise exception 'Keep it under 200 characters'; end if;
  insert into night_whispers (night_id, game_id, player_id, user_id, suspect, note) values (n.id, p_game, me.id, auth.uid(), p_suspect, note)
  on conflict (night_id, player_id) do update set suspect = excluded.suspect, note = excluded.note, created_at = now();
end $$;

-- In the morning the Hall hears the whispers, with no names attached to who wrote them.
create or replace function _after_night_delivered() returns trigger
language plpgsql security definer set search_path = public as $$
declare tops text; notes text; total int;
begin
  if new.status = 'delivered' and old.status <> 'delivered' then
    select count(*) into total from night_whispers where night_id = new.id;
    if total = 0 then return new; end if;
    select string_agg(nm || ' (' || c || ')', ', ' order by c desc, nm) into tops from (
      select _name(suspect) nm, count(*) c from night_whispers where night_id = new.id and suspect is not null
      group by suspect order by count(*) desc limit 3) s;
    select string_agg('"' || note || '"', '  ') into notes from (
      select note from night_whispers where night_id = new.id order by random() limit 3) s;
    perform _hall_say(new.game_id, 'Whispers from the night watch. The castle''s suspicions fell on ' || coalesce(tops, 'nobody') ||
      '. Some of what was whispered: ' || coalesce(notes, '') );
  end if;
  return new;
end $$;
create or replace trigger after_night_delivered after update of status on nights for each row execute function _after_night_delivered();

-- Host-led nights also wait for every living player's whisper.
create or replace function _host_ready(p_game uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare g games; r roundtables; n nights; a int; w int;
begin
  select * into g from games where id = p_game;
  if g.status <> 'active' then return 'The game is not in play.'; end if;
  if not g.roles_dealt then return 'Send the letters first, so everyone knows their role.'; end if;
  if g.phase = 'day' then
    if exists (select 1 from missions where game_id = p_game and status = 'open') then return 'Waiting for the mission to finish.'; end if;
    if exists (select 1 from recruit_offers where game_id = p_game and status = 'pending') then return 'Waiting for a player to answer their letter.'; end if;
    return null;
  elsif g.phase = 'roundtable' then
    select * into r from roundtables where game_id = p_game order by id desc limit 1;
    if not found or r.day <> g.day then return 'The round table has not sat yet.'; end if;
    if r.status <> 'done' then return 'Waiting for the round table to finish.'; end if;
    return null;
  elsif g.phase = 'night' then
    select * into n from nights where game_id = p_game order by id desc limit 1;
    if found and n.status <> 'delivered' then
      select count(*) into a from players where game_id = p_game and alive;
      select count(*) into w from night_whispers nw join players p on p.id = nw.player_id where nw.night_id = n.id and p.alive;
      if w < a then return 'Waiting for the night watch: ' || w || ' of ' || a || ' players have whispered.'; end if;
      if n.status = 'choosing' and exists (select 1 from player_roles pr join players p on p.id = pr.player_id where pr.game_id = p_game and pr.role = 'traitor' and p.alive)
        then return 'Waiting for the Traitors to make their choice.'; end if;
    end if;
    return null;
  end if;
  return null;
end $$;

-- ---------- missions ----------
create or replace function start_mission(p_game uuid, p_kind text) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; m_id bigint; n int; kind text; t record; w text; sc text; tid bigint;
  words text[] := array['LANTERN','BANQUET','DUNGEON','CHALICE','TAPESTRY','CANDLE','GOBLET','TURRET','RAMPART','SCROLL',
    'DAGGER','CLOAK','THRONE','HARVEST','FALCON','MOAT','ARMOUR','CHAPEL','KNIGHT','SHADOW','WHISPER','CELLAR','TORCH','BELFRY','SECRET'];
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game for update;
  if not found then raise exception 'Game not found'; end if;
  if g.host_id <> auth.uid() then raise exception 'Only the host can start a mission'; end if;
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  if g.clock_mode <> 'off' and g.phase <> 'day' then raise exception 'Missions can only start during the open day'; end if;
  if exists (select 1 from missions where game_id = p_game and status = 'open') then raise exception 'A mission is already under way'; end if;
  if g.clock_mode <> 'off' and exists (select 1 from missions where game_id = p_game and day = g.day) then
    raise exception 'Today''s mission has already been played';
  end if;
  if not exists (select 1 from players where game_id = p_game and alive) then raise exception 'There is nobody left to play'; end if;
  kind := coalesce(nullif(p_kind, ''), 'surprise');
  if kind = 'surprise' then kind := _pick(array['riddles', 'memory', 'sequence', 'anagram']); end if;
  if kind not in ('riddles', 'memory', 'sequence', 'anagram') then raise exception 'Unknown mission'; end if;

  insert into missions (game_id, day, kind, title) values (p_game, g.day, kind,
    case kind when 'riddles' then 'The Riddles of the Lantern Hall' when 'memory' then 'The Treasury Match'
              when 'sequence' then 'The Candle Sequence' else 'The Scrambled Scrolls' end) returning id into m_id;

  if kind = 'riddles' then
    insert into mission_tasks (mission_id, game_id, player_id, user_id, riddle_id, prompt)
    select m_id, p_game, p.id, p.user_id, r.id, r.prompt
    from (select id, user_id, row_number() over (order by random()) rn from players where game_id = p_game and alive) p
    join (select id, prompt, row_number() over (order by random()) rn from riddles) r on r.rn = p.rn;
  elsif kind = 'memory' then
    insert into mission_tasks (mission_id, game_id, player_id, user_id, prompt, payload)
    select m_id, p_game, p.id, p.user_id,
      'Match all eight pairs of castle treasures. You may make no more than 8 wrong guesses.',
      jsonb_build_object('cards', (select jsonb_agg(x order by random()) from (select generate_series(0, 7) x union all select generate_series(0, 7)) s), 'max_misses', 8)
    from players p where p.game_id = p_game and p.alive;
  elsif kind = 'sequence' then
    insert into mission_tasks (mission_id, game_id, player_id, user_id, prompt, payload)
    select m_id, p_game, p.id, p.user_id,
      'Watch the candles light up, then repeat the pattern. Each round adds one more. Reach eight to succeed; one mistake and the candles go out.',
      jsonb_build_object('seq', (select jsonb_agg(floor(random() * 4)::int) from generate_series(1, 8)), 'target', 8)
    from players p where p.game_id = p_game and p.alive;
  else
    for t in select p.id, p.user_id, row_number() over (order by random()) rn from players p where p.game_id = p_game and p.alive loop
      w := words[1 + ((t.rn - 1 + floor(random() * array_length(words, 1))::int) % array_length(words, 1))];
      loop
        select string_agg(c, '' order by random()) into sc from regexp_split_to_table(w, '') c;
        exit when sc <> w;
      end loop;
      insert into mission_tasks (mission_id, game_id, player_id, user_id, prompt, payload)
      values (m_id, p_game, t.id, t.user_id, 'Unscramble the castle word: ' || sc, jsonb_build_object('scrambled', sc, 'length', char_length(w)))
      returning id into tid;
      insert into mission_secrets (task_id, answers) values (tid, array[w]);
    end loop;
  end if;
  get diagnostics n = row_count;
  update missions set total = (select count(*) from mission_tasks where mission_id = m_id) where id = m_id;

  perform _hall_say(p_game, 'A mission has begun: ' ||
    case kind when 'riddles' then 'The Riddles of the Lantern Hall. Each of you has been handed a riddle, with one attempt to answer it.'
              when 'memory' then 'The Treasury Match. Each of you must match the castle''s treasures from memory.'
              when 'sequence' then 'The Candle Sequence. Each of you must repeat the candles'' pattern as it grows.'
              else 'The Scrambled Scrolls. Each of you has a scrambled castle word to put right, with one attempt.' end ||
    ' Open the Mission tab. Every success adds 100 gold to the pot. Only the number of successes will ever be told.');
  return m_id;
end $$;

create or replace function start_mission(p_game uuid) returns bigint
language sql security definer set search_path = public as $$ select start_mission(p_game, 'riddles') $$;

-- Answer a riddle or a scroll (checked against the hidden answer).
create or replace function answer_mission(p_mission bigint, p_answer text) returns boolean
language plpgsql security definer set search_path = public as $$
declare m missions; t mission_tasks; n text; ok boolean; g games;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into m from missions where id = p_mission for update;
  if not found then raise exception 'Mission not found'; end if;
  if m.status <> 'open' then raise exception 'This mission is over'; end if;
  select * into g from games where id = m.game_id;
  if g.status <> 'active' then raise exception 'This game is not in play'; end if;
  if g.clock_mode <> 'off' and g.phase <> 'day' then raise exception 'Missions can only be played during the open day'; end if;
  select * into t from mission_tasks where mission_id = p_mission and user_id = auth.uid() for update;
  if not found then raise exception 'You have no task in this mission'; end if;
  if t.answered_at is not null then raise exception 'You have already given your answer'; end if;
  if char_length(trim(coalesce(p_answer, ''))) not between 1 and 100 then raise exception 'Write an answer first'; end if;
  n := riddle_norm(p_answer);
  if t.riddle_id is not null then
    ok := n <> '' and exists (select 1 from riddles r, unnest(r.answers) a where r.id = t.riddle_id
      and (riddle_norm(a) = n or riddle_norm(a) || 's' = n or riddle_norm(a) = n || 's'));
  else
    ok := n <> '' and exists (select 1 from mission_secrets s, unnest(s.answers) a where s.task_id = t.id and riddle_norm(a) = n);
  end if;
  update mission_tasks set answer = trim(p_answer), correct = ok, answered_at = now() where id = t.id;
  update missions set answered = answered + 1, solved = solved + case when ok then 1 else 0 end where id = p_mission returning * into m;
  if m.answered >= m.total then perform _finish_mission(p_mission); end if;
  return ok;
end $$;

-- Report the result of a memory or sequence game.
create or replace function submit_mission_game(p_mission bigint, p_success boolean, p_score int) returns void
language plpgsql security definer set search_path = public as $$
declare m missions; t mission_tasks; g games;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into m from missions where id = p_mission for update;
  if not found then raise exception 'Mission not found'; end if;
  if m.status <> 'open' then raise exception 'This mission is over'; end if;
  if m.kind not in ('memory', 'sequence') then raise exception 'This mission is answered in words'; end if;
  select * into g from games where id = m.game_id;
  if g.clock_mode <> 'off' and g.phase <> 'day' then raise exception 'Missions can only be played during the open day'; end if;
  select * into t from mission_tasks where mission_id = p_mission and user_id = auth.uid() for update;
  if not found then raise exception 'You have no task in this mission'; end if;
  if t.answered_at is not null then raise exception 'You have already played'; end if;
  update mission_tasks set answer = coalesce(p_score, 0)::text, correct = coalesce(p_success, false), answered_at = now() where id = t.id;
  update missions set answered = answered + 1, solved = solved + case when p_success then 1 else 0 end where id = p_mission returning * into m;
  if m.answered >= m.total then perform _finish_mission(p_mission); end if;
end $$;

-- Results: how many succeeded and how many failed, never who.
create or replace function _finish_mission(p_mission bigint) returns void
language plpgsql security definer set search_path = public as $$
declare m missions; won int; pot int; failed int;
begin
  select * into m from missions where id = p_mission for update;
  if not found or m.status <> 'open' then return; end if;
  won := m.solved * m.gold_per;
  failed := m.total - m.solved;
  update missions set status = 'done', ended_at = now(), gold_won = won where id = p_mission;
  update games set gold = gold + won where id = m.game_id returning gold into pot;
  perform _hall_say(m.game_id, 'The mission is over. ' || m.solved || ' succeeded and ' || failed || ' failed, adding ' || won ||
    ' gold to the pot. The pot now holds ' || pot || ' gold.');
end $$;

-- ---------- test tools: bots whisper, and play any mission ----------
create or replace function _test_bots_night(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare n nights; b record; tgt uuid; cnt int := 0; wc int := 0; sus uuid;
  notes text[] := array['Too quiet today.','Something felt off at the round table.','They agreed with everyone.','Gut feeling.',
    'They voted against a Faithful.','Far too calm.','Watch their eyes.'];
begin
  select * into n from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
  if not found then return null; end if;
  for b in select p.* from players p where p.game_id = p_game and p.alive and p.is_bot
           and not exists (select 1 from night_whispers w where w.night_id = n.id and w.player_id = p.id) loop
    select id into sus from players where game_id = p_game and alive and id <> b.id order by random() limit 1;
    if sus is not null then
      insert into night_whispers (night_id, game_id, player_id, user_id, suspect, note) values (n.id, p_game, b.id, b.user_id, sus, _pick(notes));
      wc := wc + 1;
    end if;
  end loop;
  if n.status = 'choosing' then
    select mv.target into tgt from murder_votes mv join players p on p.id = mv.traitor
      where mv.night_id = n.id and not p.is_bot and p.alive order by mv.updated_at desc limit 1;
    if tgt is null then select mv.target into tgt from murder_votes mv where mv.night_id = n.id order by mv.updated_at desc limit 1; end if;
    if tgt is null then
      select p.id into tgt from players p join player_roles pr on pr.player_id = p.id
        where p.game_id = p_game and p.alive and pr.role = 'faithful' order by random() limit 1;
    end if;
    if tgt is not null then
      for b in select p.* from players p join player_roles pr on pr.player_id = p.id
               where p.game_id = p_game and p.alive and p.is_bot and pr.role = 'traitor' loop
        if not exists (select 1 from murder_votes where night_id = n.id and traitor = b.id and target = tgt) then
          insert into murder_votes (night_id, game_id, traitor, target, updated_at) values (n.id, p_game, b.id, tgt, now())
          on conflict (night_id, traitor) do update set target = excluded.target, updated_at = now();
          cnt := cnt + 1;
        end if;
      end loop;
      perform _night_check(n.id);
    end if;
  end if;
  if cnt = 0 and wc = 0 then return null; end if;
  return trim(both ' .' from
    case when wc > 0 then wc || ' bots whispered on the night watch. ' else '' end ||
    case when cnt > 0 then cnt || ' bot Traitors chose ' || _name(tgt) else '' end);
end $$;

revoke execute on function _after_night_delivered() from public, anon, authenticated;
revoke execute on function whisper(uuid, uuid, text), start_mission(uuid, text), submit_mission_game(bigint, boolean, int) from public, anon;
grant execute on function whisper(uuid, uuid, text), start_mission(uuid, text), submit_mission_game(bigint, boolean, int) to authenticated;

-- ---------- host-led days need a mission (host_ready_requires_mission, test_skip_requires_mission) ----------
-- _host_ready: during the day, also returns 'Start today''s mission first. The day cannot end without one.'
--   unless a mission for g.day has status 'done'.
-- test_skip (host mode): refuses to leave the day while no mission has been started today.

-- ---------- round table timing (rt_fast_ticker_and_finish_now) ----------
-- _tick_all_roundtables(): moves on every round table whose stage deadline has passed (internal only).
-- pg_cron job 'tick-roundtables' runs it every 5 seconds, so stages change on time even if every phone is asleep.
-- rt_finish_now(p_game): the host ends the discussion early and the vote opens.
-- (Not yet applied: a daily clean-up of cron.job_run_details, which grows by ~17,000 rows a day.)

-- ---------- no chat before the morning letter (no_chat_before_morning_letter) ----------
-- chat_open_for_room(): returns false while the player has an unread survived/murdered/recruited letter.
