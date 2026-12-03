-- Cloak and Lantern: recruitment. (Applied in three parts: recruitment_tables, recruitment_functions_a, recruitment_functions_b.)
-- A recruitment replaces that night's murder. The Traitors agree on a Faithful; at 9am that player's letter
-- offers them the cloak (Yes / No, by the 8pm round table; no answer counts as No). Refusing keeps them Faithful,
-- and only the Traitors are told. Owed when a Traitor leaves (see forecast_and_leaving) or is banished while more
-- than 4 players remain and only one or two Traitors are left.

alter table nights add column if not exists mode text not null default 'murder';
-- who a morning letter is about, so a victim's name only greys out once each player opens their letter
alter table letters add column if not exists subject_player uuid references players(id) on delete set null;
alter table nights drop constraint if exists nights_mode_check;
alter table nights add constraint nights_mode_check check (mode in ('murder', 'recruit'));

create table if not exists recruit_offers (
  id bigint generated always as identity primary key,
  game_id uuid not null references games(id) on delete cascade,
  night_id bigint references nights(id) on delete set null,
  player_id uuid not null references players(id) on delete cascade,
  user_id uuid not null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'refused', 'expired')),
  deadline timestamptz not null,
  created_at timestamptz not null default now(),
  answered_at timestamptz
);
alter table recruit_offers enable row level security;
create policy "see own offers" on recruit_offers for select using (user_id = auth.uid());
grant select on recruit_offers to authenticated;
alter publication supabase_realtime add table recruit_offers;

-- Open the night: a recruitment night if one is owed and the Traitors still have someone to recruit with.
create or replace function _night_open(p_game uuid) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; nid bigint; tr uuid; m text := 'murder'; t int;
begin
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' or not g.roles_dealt then return null; end if;
  if exists (select 1 from nights where game_id = p_game and status <> 'delivered') then return null; end if;
  if exists (select 1 from nights where game_id = p_game and day = g.day) then return null; end if;
  select count(*) into t from player_roles pr join players p on p.id = pr.player_id where pr.game_id = p_game and pr.role = 'traitor' and p.alive;
  if g.recruit_owed > 0 and t > 0 and (select count(*) from players where game_id = p_game and alive) > _endgame_at() then m := 'recruit'; end if;
  tr := _ensure_traitors_room(p_game);
  insert into nights (game_id, day, mode) values (p_game, g.day, m) returning id into nid;
  if tr is not null then
    insert into messages (room_id, player_id, body, is_system) values (tr, null,
      case when m = 'recruit'
        then 'Night has fallen. Tonight there is no murder: you are owed a recruitment. Choose a Faithful to offer the cloak. Every Traitor must pick the same name; if you cannot agree by 7am, fate will choose from your picks. They will answer by the 8pm round table.'
        else 'Night has fallen, and this room is yours. Choose tonight''s victim from the Faithful. Every Traitor must pick the same name. If you cannot agree by 7am, fate will choose from your picks.' end, true);
  end if;
  return nid;
end $$;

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
      case when n.mode = 'recruit' then 'It is decided. ' || _name(agreed) || ' will be offered the cloak in the morning.'
           else 'It is decided. ' || _name(agreed) || ' will not see the morning.' end, true);
  end if;
  return true;
end $$;

-- 9am: the letters.
create or replace function _night_deliver(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare n nights; g games; vname text; dl timestamptz;
begin
  select * into n from nights where game_id = p_game and status = 'decided' order by id desc limit 1 for update;
  if not found then return; end if;
  select * into g from games where id = p_game;
  vname := _name(n.victim);

  if n.mode = 'recruit' then
    dl := case when g.clock_mode = 'real' then _next_wall(g.timezone, time '20:00') else now() + interval '3 minutes' end;
    insert into letters (game_id, player_id, user_id, kind, day, title, body)
    select p_game, p.id, p.user_id, 'survived', g.day, 'You survived the night',
      'Morning has come, and you are still standing.' || E'\n\n' ||
      'Nobody was murdered in the night. Whether that is mercy or a plan, only the Traitors know.' || E'\n\n' ||
      'Watch closely today. The cloaks are still among you.'
    from players p where p.game_id = p_game and p.alive and p.id is distinct from n.victim;
    if n.victim is not null then
      insert into letters (game_id, player_id, user_id, kind, day, title, body)
      select p_game, p.id, p.user_id, 'recruited', g.day, 'The Traitors have chosen you',
        'In the dead of night, the Traitors came to your door. They did not come to kill you.' || E'\n\n' ||
        'They offer you the cloak. Join them, and you will become a Traitor: you will learn who they are, and from tonight you will choose with them who the Faithful lose next.' || E'\n\n' ||
        'Refuse, and you remain Faithful. Only the Traitors will know your answer, and what you tell the others is up to you.' || E'\n\n' ||
        'Decide before the round table at 8pm. If you do not answer, it counts as a refusal.'
      from players p where p.id = n.victim;
      insert into recruit_offers (game_id, night_id, player_id, user_id, deadline)
      select p_game, n.id, p.id, p.user_id, dl from players p where p.id = n.victim;
    end if;
    update games set recruit_owed = greatest(0, recruit_owed - 1) where id = p_game;
    perform _hall_say(p_game, 'The morning letters have arrived. Open yours to learn what happened in the night.');
  else
    insert into letters (game_id, player_id, user_id, kind, day, title, body, subject_player)
    select p_game, p.id, p.user_id, 'survived', g.day, 'You survived the night',
      'Morning has come, and you are still standing.' || E'\n\n' ||
      case when n.victim is null then 'For once, the Traitors did not strike. Nobody was murdered in the night.'
           else 'The Traitors struck in the dark. ' || vname || ' was murdered, and their ghost now walks the castle.' end || E'\n\n' ||
      'Watch closely today. The cloaks are still among you.', n.victim
    from players p where p.game_id = p_game and p.alive and p.id is distinct from n.victim;
    if n.victim is not null then
      insert into letters (game_id, player_id, user_id, kind, day, title, body, subject_player)
      select p_game, p.id, p.user_id, 'murdered', g.day, 'The Traitors have murdered you',
        'The Traitors came for you in the night. You will not see another day in the castle.' || E'\n\n' ||
        'You are now a ghost. You can still watch everything that happens, but you can no longer speak, vote or take part.' || E'\n\n' ||
        'Thank you for keeping the lantern lit for as long as you did.', n.victim
      from players p where p.id = n.victim;
      update players set alive = false where id = n.victim;
    end if;
    perform _hall_say(p_game, 'The morning letters have arrived. Open yours to learn what happened in the night.');
  end if;
  update nights set status = 'delivered', delivered_at = now() where id = n.id;
end $$;

-- Close an offer and tell the Traitors.
create or replace function _offer_close(p_offer bigint, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o recruit_offers; tr uuid;
begin
  select * into o from recruit_offers where id = p_offer for update;
  if not found or o.status <> 'pending' then return; end if;
  update recruit_offers set status = p_status, answered_at = now() where id = p_offer;
  if p_status = 'accepted' then
    update player_roles set role = 'traitor' where player_id = o.player_id;
  end if;
  tr := _ensure_traitors_room(o.game_id);
  if tr is not null then
    insert into messages (room_id, player_id, body, is_system) values (tr, null,
      case p_status
        when 'accepted' then _name(o.player_id) || ' has accepted the cloak. Welcome your new Traitor: from tonight, they choose with you.'
        when 'refused' then _name(o.player_id) || ' has refused the cloak and remains Faithful. They do not know who you are, but they know you exist.'
        else _name(o.player_id) || ' did not answer in time. They remain Faithful.' end, true);
  end if;
end $$;

create or replace function answer_recruitment(p_offer bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare o recruit_offers;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into o from recruit_offers where id = p_offer and user_id = auth.uid();
  if not found then raise exception 'There is no offer for you'; end if;
  if o.status <> 'pending' then raise exception 'You have already given your answer'; end if;
  if o.deadline <= now() then raise exception 'Too late: the round table has begun, and your silence counted as a refusal'; end if;
  if not exists (select 1 from players where id = o.player_id and alive) then raise exception 'Only players still in the castle can answer'; end if;
  perform _offer_close(p_offer, case when p_accept then 'accepted' else 'refused' end);
end $$;

-- Recruitment is owed when a Traitor is banished early, with only one or two Traitors left.
create or replace function _after_rt_done() returns trigger
language plpgsql security definer set search_path = public as $$
declare a int; t int;
begin
  if new.status = 'done' and old.status <> 'done' and new.banished_role = 'Traitor' then
    select count(*) into a from players where game_id = new.game_id and alive;
    select count(*) into t from player_roles pr join players p on p.id = pr.player_id where pr.game_id = new.game_id and pr.role = 'traitor' and p.alive;
    if a > _endgame_at() and t between 1 and 2 then
      update games set recruit_owed = recruit_owed + 1 where id = new.game_id;
      insert into messages (room_id, player_id, body, is_system)
      select id, null, 'One of you has been banished. You are owed a recruitment: tonight, instead of a murder, you may offer a Faithful the cloak.', true
      from rooms where game_id = new.game_id and kind = 'traitors' limit 1;
    end if;
  end if;
  return new;
end $$;
create or replace trigger after_rt_done after update of status on roundtables for each row execute function _after_rt_done();

-- Unanswered offers lapse at the deadline (checked by the minute cron).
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
  for r in select id from recruit_offers where status = 'pending' and deadline <= now() loop
    perform _offer_close(r.id, 'expired');
  end loop;
end $$;

-- Anyone in the game can ask the castle to lapse their game's overdue offers (keeps fast mode snappy).
create or replace function expire_offers(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if not (is_player_in_game(p_game) or is_game_host(p_game)) then return; end if;
  for r in select id from recruit_offers where game_id = p_game and status = 'pending' and deadline <= now() loop
    perform _offer_close(r.id, 'expired');
  end loop;
end $$;

-- Forecast: recruitment nights have no murder.
create or replace function game_forecast(p_game uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g games; a int; ph text; t timestamptz; d int; cur record; first boolean := true; guard int := 0; ends timestamptz;
  owed int; cn nights;
begin
  if not (is_player_in_game(p_game) or is_game_host(p_game)) then return null; end if;
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' then return null; end if;
  select count(*) into a from players where game_id = p_game and alive;
  owed := g.recruit_owed;
  if g.clock_mode = 'off' or g.phase_ends_at is null then
    d := 0;
    while a > _endgame_at() and guard < 50 loop guard := guard + 1; a := a - 2; d := d + 1; end loop;
    return jsonb_build_object('alive', (select count(*) from players where game_id = p_game and alive), 'round_tables_left', d + 1, 'end_at', null);
  end if;
  select * into cn from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
  ph := g.phase; t := g.phase_ends_at; d := g.day;
  while guard < 300 loop
    guard := guard + 1;
    if ph = 'roundtable' then
      if not (first and exists (select 1 from roundtables where game_id = p_game and day = g.day and status = 'done')) then
        if a <= _endgame_at() then ends := t; exit; end if;
        a := a - 1;
      end if;
    elsif ph = 'night' then
      if first and cn.id is not null then
        if cn.mode = 'recruit' then owed := greatest(0, owed - 1); else a := a - 1; end if;
      elsif owed > 0 then owed := owed - 1;
      else a := a - 1; end if;
    elsif ph = 'dawn' and first then
      if cn.id is not null and cn.status = 'decided' and cn.mode = 'murder' then a := a - 1; end if;
    end if;
    first := false;
    if g.clock_mode = 'real' then
      select * into cur from clock_phase_at(g.timezone, t);
      if cur.phase = 'day' and ph in ('night', 'dawn') then d := d + 1; end if;
      ph := cur.phase; t := cur.ends_at;
    else
      if ph = 'day' then ph := 'roundtable'; t := t + interval '2 minutes';
      elsif ph = 'roundtable' then ph := 'night'; t := t + interval '90 seconds';
      elsif ph = 'night' then ph := 'dawn'; t := t + interval '30 seconds';
      else ph := 'day'; d := d + 1; t := t + interval '3 minutes'; end if;
    end if;
  end loop;
  return jsonb_build_object(
    'alive', (select count(*) from players where game_id = p_game and alive),
    'end_at', ends, 'final_day', d, 'days_left', d - g.day, 'endgame_at', _endgame_at());
end $$;

-- Test tools: bots answer offers; hints mention recruitment.
create or replace function _test_bots_offers(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare o record; acc boolean; out text[] := '{}';
begin
  for o in select ro.* from recruit_offers ro join players p on p.id = ro.player_id
           where ro.game_id = p_game and ro.status = 'pending' and p.is_bot loop
    acc := random() < 0.5;
    perform _offer_close(o.id, case when acc then 'accepted' else 'refused' end);
    out := out || (_name(o.player_id) || case when acc then ' accepted the cloak' else ' refused the cloak' end);
  end loop;
  if array_length(out, 1) is null then return null; end if;
  return array_to_string(out, '. ');
end $$;

create or replace function test_bots_act(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; r roundtables; b record; t record; tgt uuid; did text[] := '{}'; n int; ok boolean; m missions;
  sp uuid; hall uuid; guard int; nt text; ot text;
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
  ot := _test_bots_offers(p_game);
  if ot is not null then did := did || ot; end if;

  if array_length(did, 1) is null then return _test_hint(p_game); end if;
  return array_to_string(did, '. ') || '.';
end $$;

create or replace function _test_hint(p_game uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare g games; r roundtables; n nights;
begin
  select * into g from games where id = p_game;
  if not g.roles_dealt then return 'Bots are waiting for the letters. Press "Send the letters" so everyone gets a role.'; end if;
  if exists (select 1 from recruit_offers where game_id = p_game and status = 'pending') then
    return 'A human player has been offered the cloak and has until the round table to answer (or press Skip, and silence counts as No).';
  end if;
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
    if found and n.status = 'decided' then
      return case when n.mode = 'recruit' then 'The Traitors have chosen who to recruit. Press Skip for dawn.' else 'The Traitors have chosen their victim. Press Skip for dawn.' end;
    end if;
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

-- Skip: a pending offer lapses first (silence counts as No), then the usual skipping.
create or replace function test_skip(p_game uuid) returns text
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint; guard int := 0; st text; nphase text; nends timestamptz; nday int; mr record; hall uuid; o record;
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  select * into o from recruit_offers where game_id = p_game and status = 'pending' order by id desc limit 1;
  if found then
    perform _offer_close(o.id, 'expired');
    return 'Skipped the recruitment offer: ' || _name(o.player_id) || ' did not answer, so they remain Faithful.';
  end if;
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

revoke execute on function _offer_close(bigint, text), _after_rt_done(), _test_bots_offers(uuid) from public, anon, authenticated;
revoke execute on function answer_recruitment(bigint, boolean), expire_offers(uuid) from public, anon;
grant execute on function answer_recruitment(bigint, boolean), expire_offers(uuid) to authenticated;
