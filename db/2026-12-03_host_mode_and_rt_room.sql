-- Cloak and Lantern: host-led mode (no clocks, the host advances when each stage is complete),
-- the round table room (gathering -> 5 min discussion -> 1 min vote -> reveal -> pleas/revote -> 1 min final words),
-- and a quieter Hall: round table steps are announced in the round table room; the Hall gets a one-line result.
-- Applied in parts: host_mode_and_rt_room_tables (structure), host_mode_rt_functions, host_mode_advance_and_tests.

-- ===== part 1 (structure) =====
-- alter table games drop constraint if exists games_clock_mode_check;
-- alter table games add constraint games_clock_mode_check check (clock_mode in ('off', 'real', 'fast', 'host'));
-- alter table roundtables drop constraint if exists roundtables_status_check;
-- alter table roundtables add constraint roundtables_status_check check (status in ('gathering','discussion','voting','revealing','pleas','statement','final','done'));
-- alter table rooms drop constraint if exists rooms_kind_check;
-- alter table rooms add constraint rooms_kind_check check (kind in ('hall', 'private', 'traitors', 'roundtable'));
-- drop policy if exists "see allowed rooms" on rooms;
-- create policy "see allowed rooms" on rooms for select using (is_player_in_game(game_id) and (kind in ('hall', 'roundtable') or is_room_member(id)));
-- create table rt_presence (rt_id, player_id, entered_at) + select policy for players in the game + realtime.

-- ===== part 2 (round table functions) =====
create or replace function can_access_room(rid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from rooms r where r.id = rid and is_player_in_game(r.game_id)
                 and (r.kind in ('hall', 'roundtable') or is_room_member(r.id)));
$$;

create or replace function _rt_times(p_game uuid, out gather_s int, out discuss_s int, out vote_s int, out step_ms int,
  out plea_s int, out revote_s int, out statement_s int)
language sql stable set search_path = public as $$
  select case g.clock_mode when 'real' then 1800 when 'fast' then 60 else null end,
         case when g.clock_mode in ('real', 'host') then 300 else 60 end,
         60,
         case when g.clock_mode in ('real', 'host') then 4000 else 2500 end,
         case when g.clock_mode in ('real', 'host') then 60 else 30 end,
         case when g.clock_mode in ('real', 'host') then 60 else 45 end,
         60
  from games g where g.id = p_game
$$;

create or replace function _rt_room(p_game uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  select id into rid from rooms where game_id = p_game and kind = 'roundtable' limit 1;
  if rid is null then
    insert into rooms (game_id, name, kind) values (p_game, 'The Round Table', 'roundtable') returning id into rid;
  end if;
  return rid;
end $$;

create or replace function _rt_say(p_game uuid, p_body text) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into messages (room_id, player_id, body, is_system) values (_rt_room(p_game), null, p_body, true);
end $$;

create or replace function _rt_open(p_game uuid) returns bigint
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint; t record;
begin
  select * into g from games where id = p_game;
  if not found or g.status <> 'active' or not g.roles_dealt then return null; end if;
  if exists (select 1 from roundtables where game_id = p_game and status <> 'done') then return null; end if;
  if g.clock_mode in ('real', 'fast', 'host') and exists (select 1 from roundtables where game_id = p_game and day = g.day) then return null; end if;
  select * into t from _rt_times(p_game);
  perform _rt_room(p_game);
  insert into roundtables (game_id, day, status, stage_ends_at)
  values (p_game, g.day, 'gathering', case when t.gather_s is null then null else now() + make_interval(secs => t.gather_s) end)
  returning id into rid;
  perform _rt_say(p_game, 'The round table is gathering. Take your seat: when everyone is here, you will have five minutes to talk, then one minute to cast your vote.');
  perform _hall_say(p_game, 'The round table is gathering. Take your seat at the Round Table.');
  return rid;
end $$;

-- A player takes their seat. When every living player is seated, the discussion begins.
create or replace function rt_enter(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables; me players;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into me from players where game_id = p_game and user_id = auth.uid() and alive;
  if not found then return; end if;
  select * into r from roundtables where game_id = p_game and status = 'gathering' order by id desc limit 1;
  if not found then return; end if;
  insert into rt_presence (rt_id, player_id) values (r.id, me.id) on conflict do nothing;
  perform _rt_tick(r.id);
end $$;

-- The host can start the discussion without waiting for everyone.
create or replace function rt_start_now(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g games; rid bigint;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into g from games where id = p_game;
  if not found or g.host_id <> auth.uid() then raise exception 'Only the host can start the discussion'; end if;
  select id into rid from roundtables where game_id = p_game and status = 'gathering' order by id desc limit 1;
  if rid is null then raise exception 'The round table is not gathering'; end if;
  update roundtables set stage_ends_at = now() where id = rid;
  perform _rt_tick(rid);
end $$;

create or replace function _rt_to_statement(p_rt bigint, p_player uuid, p_outcome text) returns void
language plpgsql security definer set search_path = public as $$
declare r roundtables; t record;
begin
  select * into r from roundtables where id = p_rt;
  select * into t from _rt_times(r.game_id);
  update roundtables set status = 'statement', banished = p_player, outcome = p_outcome,
    stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.statement_s)
  where id = p_rt;
  perform _rt_say(r.game_id, _name(p_player) || ', the round table has spoken and you have been banished. You have one minute for your final words.');
end $$;

create or replace function _rt_tick(p_rt bigint) returns boolean
language plpgsql security definer set search_path = public as $$
declare r roundtables; t record; n_elig int; n_locked int; n_alive int; n_here int; maxc int; leaders uuid[]; pick uuid;
begin
  select * into r from roundtables where id = p_rt for update;
  if not found or r.status = 'done' then return false; end if;
  select * into t from _rt_times(r.game_id);

  if r.status = 'gathering' then
    select count(*) into n_alive from players where game_id = r.game_id and alive;
    select count(*) into n_here from rt_presence rp join players p on p.id = rp.player_id where rp.rt_id = p_rt and p.alive;
    if not ((n_alive > 0 and n_here >= n_alive) or (r.stage_ends_at is not null and r.stage_ends_at <= now())) then return false; end if;
    update roundtables set status = 'discussion', stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.discuss_s) where id = p_rt;
    perform _rt_say(r.game_id, case when n_here >= n_alive then 'Everyone is seated.' else 'The round table will wait no longer.' end ||
      ' You have ' || case when t.discuss_s >= 60 then (t.discuss_s / 60) || ' minute' || case when t.discuss_s >= 120 then 's' else '' end else t.discuss_s || ' seconds' end ||
      ' to talk. Then you will have one minute to lock in your vote.');
    return true;

  elsif r.status = 'discussion' then
    if r.stage_ends_at > now() then return false; end if;
    update roundtables set status = 'voting', stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.vote_s) where id = p_rt;
    perform _rt_say(r.game_id, 'The talking is over. You have one minute to choose a name, give your reason and lock in your vote.');
    return true;

  elsif r.status = 'voting' then
    select count(*) into n_elig from players p where p.game_id = r.game_id and p.alive
      and (r.round = 1 or not (p.id = any(r.tied)));
    select count(*) into n_locked from votes where rt_id = p_rt and round = r.round;
    if not ((n_elig > 0 and n_locked >= n_elig) or (r.stage_ends_at is not null and r.stage_ends_at <= now())) then
      return false;
    end if;
    if n_locked = 0 then
      update roundtables set status = 'done', outcome = 'none', stage_ends_at = null where id = p_rt;
      perform _rt_say(r.game_id, 'Not a single vote was locked in. Nobody is banished tonight.');
      perform _hall_say(r.game_id, 'The round table could not decide. Nobody was banished.');
      return true;
    end if;
    update votes v set reveal_pos = s.rn
    from (select id, row_number() over (order by random()) rn from votes where rt_id = p_rt and round = r.round) s
    where v.id = s.id;
    update roundtables set status = 'revealing', reveal_step_ms = t.step_ms, stage_started_at = now(),
      stage_ends_at = now() + make_interval(secs => (n_locked * t.step_ms + 4000) / 1000.0)
    where id = p_rt;
    perform _rt_say(r.game_id, case when n_locked < n_elig
      then 'Time is up. ' || n_locked || ' of ' || n_elig || ' votes were locked in, and the rest are lost. The votes will now be revealed, one by one.'
      else 'Every vote is locked in. They will now be revealed, one by one.' end);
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
      perform _rt_say(r.game_id, 'The vote is tied between ' || _list(leaders) ||
        '. Each will now plead their case, in this order: ' || array_to_string(array(select _name(x) from unnest(leaders) with ordinality q(x, o) order by o), ', ') ||
        '. Each of you has ' || case when t.plea_s >= 60 then (t.plea_s / 60) || ' minute' else t.plea_s || ' seconds' end ||
        '. Everyone else must listen in silence.');
    else
      pick := leaders[1 + floor(random() * array_length(leaders, 1))::int];
      perform _rt_say(r.game_id, 'The revote is tied again. The castle will not wait any longer, and fate has chosen ' || _name(pick) || '.');
      perform _rt_to_statement(p_rt, pick, 'random');
    end if;
    return true;

  elsif r.status = 'pleas' then
    if r.stage_ends_at > now() then return false; end if;
    update roundtables set status = 'voting', round = 2, candidates = r.tied, locked = '{}',
      stage_started_at = now(), stage_ends_at = now() + make_interval(secs => t.revote_s)
    where id = p_rt;
    perform _rt_say(r.game_id, 'The pleas are over. Everyone except ' || _list(r.tied) ||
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
    values (_rt_room(r.game_id), r.banished, r.final_words || ' I am a ' || r.banished_role || '.', false);
    perform _rt_say(r.game_id, _name(r.banished) || ' has left the castle. They were ' ||
      case when r.banished_role = 'Traitor' then 'a Traitor. The Faithful have found one of them.' else 'Faithful. The Traitors are still among you.' end);
    perform _hall_say(r.game_id, _name(r.banished) || ' was banished at the round table. They were ' ||
      case when r.banished_role = 'Traitor' then 'a Traitor.' else 'Faithful.' end);
    return true;
  end if;
  return false;
end $$;

-- Chat: during a round table, only the round table room is open (to everyone during gathering and discussion,
-- to the current speaker during pleas). Otherwise the usual phase rules.
create or replace function chat_open_for_room(rid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case
      when g.status <> 'active' then true
      when r.kind = 'traitors' then (g.clock_mode = 'off' or g.phase = 'night') and is_alive_traitor(g.id)
      when exists (select 1 from roundtables t where t.game_id = g.id and t.status <> 'done') then
        r.kind = 'roundtable' and (
          exists (select 1 from roundtables t where t.game_id = g.id and t.status in ('gathering', 'discussion'))
          or exists (
            select 1 from roundtables t join players p
              on p.id = t.tied[1 + least(array_length(t.tied, 1) - 1, greatest(0, floor(extract(epoch from now() - t.stage_started_at) / t.plea_s)::int))]
            where t.game_id = g.id and t.status = 'pleas' and p.user_id = auth.uid()))
      when r.kind = 'roundtable' then false
      when g.clock_mode = 'off' then true
      when g.phase = 'day' then true
      when g.phase = 'roundtable' then r.kind = 'hall'
      else false end
    from rooms r join games g on g.id = r.game_id where r.id = rid
  ), false);
$$;

-- the round table room is made with the Traitors' Room when the letters go out
create or replace function _after_roles_dealt() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.roles_dealt and not coalesce(old.roles_dealt, false) then
    perform _ensure_traitors_room(new.id);
    perform _rt_room(new.id);
  end if;
  return new;
end $$;

revoke execute on function _rt_times(uuid), _rt_room(uuid), _rt_say(uuid, text) from public, anon, authenticated;
revoke execute on function rt_enter(uuid), rt_start_now(uuid) from public, anon;
grant execute on function rt_enter(uuid), rt_start_now(uuid) to authenticated;
select _rt_room(id) from games where status = 'active' and roles_dealt;

-- ===== part 3 (host-led mode, advancing, test tools) =====
-- see the live definitions of: start_clock, _host_ready, stage_status, advance_stage, _host_advance, _night_deliver (offer deadline),
-- game_forecast (none in host mode), test_skip / test_bots_act / test_bots_auto / _test_hint (round table room, seating).

-- ===== part 4 (game mode chosen on the create screen) =====
-- alter table games add column planned_mode text check (planned_mode in ('host','real','fast'));
-- create_game(p_name, p_display_name, p_mode): records the chosen mode ('fast' only while test tools are on).
-- start_game: a host-led game goes straight into clock_mode 'host', day 1, when it starts.
