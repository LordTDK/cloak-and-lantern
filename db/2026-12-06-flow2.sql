-- * the castle always chooses the mission: never one already played, until every kind has been played
-- * a host-led game moves on to open discussions by itself once the mission and the shield are settled
-- * private rooms: only with people in the same room as you; nobody can be added afterwards
do $do$ declare d text; begin
  d := pg_get_functiondef('_start_mission(uuid,text)'::regprocedure);
  d := replace(d, $q$  kind := coalesce(nullif(p_kind, ''), 'surprise');
  if kind = 'surprise' then
    -- a kind not yet played in this game, if there is one
    select x into kind from unnest(kinds) x where not exists (select 1 from missions mm where mm.game_id = p_game and mm.kind = x) order by random() limit 1;
    if kind is null then kind := kinds[1 + floor(random() * array_length(kinds, 1))::int]; end if;
  end if;$q$, $q$  -- the castle always chooses: one of the kinds played least so far in this game, so nothing repeats until every kind has had its turn
  select x into kind from unnest(kinds) x
  order by (select count(*) from missions mm where mm.game_id = p_game and mm.kind = x), random() limit 1;$q$);
  if position('played least so far' in d) = 0 then raise exception 'mission patch failed'; end if;
  execute d;

  d := pg_get_functiondef('_tick_all_roundtables()'::regprocedure);
  d := replace(d, $q$  for r in select id from nights where status = 'choosing'$q$, $q$  -- a host-led mission: once it is over and the shield is settled, open discussions begin
  for r in select g.id from games g where g.status = 'active' and g.clock_mode = 'host' and g.stage = 'mission' and g.finale_round = 0
             and coalesce(g.stage_at, now()) <= now() - interval '5 seconds'
             and exists (select 1 from missions m where m.game_id = g.id and m.day = g.day)
             and not exists (select 1 from missions m where m.game_id = g.id and m.status = 'open') loop
    if _host_ready(r.id) is null then perform _stage_enter(r.id, 'discussion', null); end if;
  end loop;
  for r in select id from nights where status = 'choosing'$q$);
  if position('open discussions begin' in d) = 0 then raise exception 'tick patch failed'; end if;
  execute d;
end $do$;

create or replace function create_private_room(p_game uuid, p_name text, p_members uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare me players; r uuid; g games; n int;
begin
  select * into g from games where id = p_game;
  if g.status = 'closed' then raise exception 'This game has been closed'; end if;
  if g.clock_mode <> 'off' and g.phase <> 'day' then raise exception 'Private rooms can only be created during the open day'; end if;
  select * into me from players where game_id = p_game and user_id = auth.uid() and alive;
  if not found then raise exception 'You are not a living player in this game'; end if;
  -- in the castle, a private talk can only be set up with people in the same room as you
  select count(*) into n from players p where p.game_id = p_game and p.id = any(p_members) and p.id <> me.id and p.alive
    and (me.location is null or not _castle_open(g) or p.location = me.location);
  if n = 0 then raise exception 'You can only set up a private talk with people in the same room as you'; end if;
  insert into rooms(game_id, name, kind, created_by) values (p_game, left(trim(p_name), 40), 'private', me.id) returning id into r;
  insert into room_members(room_id, player_id) values (r, me.id);
  insert into room_members(room_id, player_id)
    select r, p.id from players p where p.game_id = p_game and p.id = any(p_members) and p.id <> me.id and p.alive
      and (me.location is null or not _castle_open(g) or p.location = me.location);
  return r;
end $$;

create or replace function add_room_members(p_room uuid, p_members uuid[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  raise exception 'People cannot be added to a room. Set up a new private talk with the people in the same room as you.';
end $$;
