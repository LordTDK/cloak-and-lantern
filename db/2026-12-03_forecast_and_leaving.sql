-- Cloak and Lantern: game length forecast, leaving mid-game, and replacing a Traitor who leaves.

alter table games add column if not exists recruit_owed integer not null default 0;

-- The end game begins at the first round table with this many players or fewer.
create or replace function _endgame_at() returns int language sql immutable as $$ select 4 $$;

-- Forecast: when will the final round table end? Each round table banishes one player, each night murders one.
create or replace function game_forecast(p_game uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g games; a int; ph text; t timestamptz; d int; cur record; first boolean := true; guard int := 0; ends timestamptz;
begin
  if not (is_player_in_game(p_game) or is_game_host(p_game)) then return null; end if;
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' then return null; end if;
  select count(*) into a from players where game_id = p_game and alive;
  if g.clock_mode = 'off' or g.phase_ends_at is null then
    -- no clock: count round tables only
    d := 0;
    while a > _endgame_at() and guard < 50 loop guard := guard + 1; a := a - 2; d := d + 1; end loop;
    return jsonb_build_object('alive', (select count(*) from players where game_id = p_game and alive), 'round_tables_left', d + 1, 'end_at', null);
  end if;
  ph := g.phase; t := g.phase_ends_at; d := g.day;
  while guard < 300 loop
    guard := guard + 1;
    if ph = 'roundtable' then
      -- today's round table: skip it if it has already banished someone
      if not (first and exists (select 1 from roundtables where game_id = p_game and day = g.day and status = 'done')) then
        if a <= _endgame_at() then ends := t; exit; end if;
        a := a - 1;
      end if;
    elsif ph = 'night' then
      a := a - 1;
    elsif ph = 'dawn' and first then
      -- the night's victim is still on the list until the 9am letters
      if exists (select 1 from nights where game_id = p_game and status = 'decided') then a := a - 1; end if;
    end if;
    first := false;
    -- step to the next phase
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
    'end_at', ends,
    'final_day', d,
    'days_left', d - g.day,
    'endgame_at', _endgame_at());
end $$;

-- A Traitor has fled: give the remaining Traitors a recruitment, or choose a new Traitor if none remain.
create or replace function _after_traitor_leaves(p_game uuid, p_player uuid) returns void
language plpgsql security definer set search_path = public as $$
declare a int; t int; pick players; tr uuid;
begin
  select count(*) into a from players where game_id = p_game and alive;
  if a <= _endgame_at() then return; end if;
  select count(*) into t from player_roles pr join players p on p.id = pr.player_id
    where pr.game_id = p_game and pr.role = 'traitor' and p.alive;
  if t = 0 then
    select p.* into pick from players p join player_roles pr on pr.player_id = p.id
      where p.game_id = p_game and p.alive and pr.role = 'faithful' order by random() limit 1;
    if pick.id is null then return; end if;
    update player_roles set role = 'traitor' where player_id = pick.id;
    tr := _ensure_traitors_room(p_game);
    insert into letters (game_id, player_id, user_id, kind, day, title, body)
    values (p_game, pick.id, pick.user_id, 'role', (select day from games where id = p_game), 'You are now a Traitor',
      'A Traitor has fled the castle, and the shadows have chosen you to take their place.' || E'\n\n' ||
      'The cloak is yours. You are now a Traitor. Smile, blend in and let no one see what you have become. When night falls, you will choose who the Faithful lose next.' || E'\n\n' ||
      'You walk alone. There are no other Traitors.' || E'\n\n' ||
      'Keep this letter to yourself.');
    if tr is not null then
      insert into messages (room_id, player_id, body, is_system) values (tr, null,
        'The last Traitor has fled. ' || pick.display_name || ', the cloak is now yours. This room is open to you at night.', true);
    end if;
  else
    update games set recruit_owed = recruit_owed + 1 where id = p_game;
    select id into tr from rooms where game_id = p_game and kind = 'traitors' limit 1;
    if tr is not null then
      insert into messages (room_id, player_id, body, is_system) values (tr, null,
        _name(p_player) || ' has fled the castle, and you are one Traitor fewer. You are owed a recruitment: you may offer a Faithful the cloak.', true);
    end if;
  end if;
end $$;

-- Someone leaves a game that is under way: they become a ghost.
create or replace function _player_leaves(p_player uuid) returns void
language plpgsql security definer set search_path = public as $$
declare p players; was_traitor boolean;
begin
  select * into p from players where id = p_player for update;
  if not found or not p.alive then return; end if;
  was_traitor := exists (select 1 from player_roles where player_id = p_player and role = 'traitor');
  update players set alive = false where id = p_player;
  perform _hall_say(p.game_id, p.display_name || ' has left the castle for good. Their ghost will watch the rest of the game in silence.');
  if was_traitor then perform _after_traitor_leaves(p.game_id, p_player); end if;
end $$;

create or replace function leave_game(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g games; me players;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game for update;
  if not found then return; end if;
  if g.status = 'active' then
    select * into me from players where game_id = p_game and user_id = auth.uid();
    if not found then return; end if;
    perform _player_leaves(me.id);
    return;
  end if;
  delete from players where game_id = p_game and user_id = auth.uid();
  if g.status = 'closed' and not exists (select 1 from players where game_id = p_game) then
    delete from games where id = p_game;
  end if;
end $$;

-- Test tool: a bot leaves (optionally a bot Traitor, to test the replacement rules).
create or replace function test_bot_leave(p_game uuid, p_traitor boolean) returns text
language plpgsql security definer set search_path = public as $$
declare g games; b players; t_before int; t_after int; newt text;
begin
  g := _test_guard(p_game);
  if g.status <> 'active' then raise exception 'Start the game first'; end if;
  select p.* into b from players p left join player_roles pr on pr.player_id = p.id
    where p.game_id = p_game and p.alive and p.is_bot and (not p_traitor or pr.role = 'traitor')
    order by random() limit 1;
  if b.id is null then return case when p_traitor then 'There are no bot Traitors left in the castle.' else 'There are no bots left in the castle.' end; end if;
  select count(*) into t_before from player_roles pr join players p on p.id = pr.player_id where pr.game_id = p_game and pr.role = 'traitor' and p.alive;
  perform _player_leaves(b.id);
  select count(*) into t_after from player_roles pr join players p on p.id = pr.player_id where pr.game_id = p_game and pr.role = 'traitor' and p.alive;
  if p_traitor and t_after = t_before then
    select string_agg(p.display_name, ', ') into newt from player_roles pr join players p on p.id = pr.player_id
      where pr.game_id = p_game and pr.role = 'traitor' and p.alive;
    return b.display_name || ' (a Traitor) left. The castle chose a new Traitor: ' || newt || '.';
  elsif p_traitor then
    return b.display_name || ' (a Traitor) left. ' || case when (select recruit_owed from games where id = p_game) > 0
      then 'The remaining Traitors are owed a recruitment.' else 'Too few players remain for a replacement.' end;
  end if;
  return b.display_name || ' left the game.';
end $$;

revoke execute on function _endgame_at(), _after_traitor_leaves(uuid, uuid), _player_leaves(uuid) from public, anon, authenticated;
revoke execute on function game_forecast(uuid), test_bot_leave(uuid, boolean) from public, anon;
grant execute on function game_forecast(uuid), test_bot_leave(uuid, boolean) to authenticated;
