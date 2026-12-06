-- The host's moves take everyone to the right screen (client), plus the server side of it:
--  * games.stage_at: when the current stage began
--  * a host-led Dawn moves on to Breakfast by itself once every letter is open
--  * after the round table, a host-led game goes straight to the Evening (everyone to the Lounge)
--  * after the mission, nobody is herded to the Hall: open discussions can happen anywhere
--  * night: a player may leave a whisper or simply end their day
alter table games add column if not exists stage_at timestamptz default now();

do $do$ declare d text; begin
  d := pg_get_functiondef('_stage_enter(uuid,text,timestamptz,text)'::regprocedure);
  d := replace(d, 'update games set stage = p_stage, phase = newp, phase_ends_at = p_ends, day = d where id = p_game;',
                  'update games set stage = p_stage, phase = newp, phase_ends_at = p_ends, day = d, stage_at = now() where id = p_game;');
  d := replace(d, $q$elsif p_stage in ('mission', 'discussion') then perform _move_all(p_game, 'hall', 'Everyone is called back to the Hall.');$q$,
                  $q$elsif p_stage = 'mission' then perform _move_all(p_game, 'hall', 'Everyone is called back to the Hall.');$q$);
  if position('stage_at = now()' in d) = 0 or position($q$p_stage in ('mission', 'discussion')$q$ in d) > 0 then raise exception 'stage_enter patch failed'; end if;
  execute d;

  d := pg_get_functiondef('_after_rt_done()'::regprocedure);
  d := replace(d, $q$      from rooms where game_id = new.game_id and kind = 'traitors' limit 1;
    end if;
  end if;
  return new;$q$, $q$      from rooms where game_id = new.game_id and kind = 'traitors' limit 1;
    end if;
    -- a host-led game goes straight on to the Evening: everyone gathers in the Lounge
    select * into g from games where id = new.game_id;
    if g.status = 'active' and g.finale_round = 0 and g.clock_mode = 'host' and _cur_stage(g) = 'roundtable' then
      perform _stage_enter(new.game_id, 'evening', null);
    end if;
  end if;
  return new;$q$);
  if position('straight on to the Evening' in d) = 0 then raise exception 'after_rt patch failed'; end if;
  execute d;

  d := pg_get_functiondef('_tick_all_roundtables()'::regprocedure);
  d := replace(d, $q$  for r in select id from nights where status = 'choosing'$q$, $q$  -- a host-led Dawn: once every letter is open, Breakfast is served
  for r in select id from games where status = 'active' and clock_mode = 'host' and stage = 'morning' and day > 1 and finale_round = 0
             and coalesce(stage_at, now()) <= now() - interval '8 seconds' loop
    if _host_ready(r.id) is null then perform _stage_enter(r.id, 'breakfast', null); end if;
  end loop;
  for r in select id from nights where status = 'choosing'$q$);
  if position('Breakfast is served' in d) = 0 then raise exception 'tick patch failed'; end if;
  execute d;

  d := pg_get_functiondef('_host_ready(uuid)'::regprocedure);
  d := replace(d, $q$' players have whispered.'$q$, $q$' players have finished their day.'$q$);
  execute d;

  d := pg_get_functiondef('_after_night_delivered()'::regprocedure);
  d := replace(d, 'select count(*) into total from night_whispers where night_id = new.id;', 'select count(*) into total from night_whispers where night_id = new.id and suspect is not null;');
  d := replace(d, 'select note from night_whispers where night_id = new.id order by random() limit 3', 'select note from night_whispers where night_id = new.id and suspect is not null order by random() limit 3');
  if position('and suspect is not null order by random()' in d) = 0 then raise exception 'delivered patch failed'; end if;
  execute d;

  d := pg_get_functiondef('my_shield(uuid)'::regprocedure);
  d := replace(d, $q$return jsonb_build_object('choose', s.mission_id is not null, 'holder', g.shield_holder);$q$,
    $q$return jsonb_build_object('choose', s.mission_id is not null, 'holder', g.shield_holder,
    'pending', exists (select 1 from mission_shields x where x.game_id = p_game and x.status = 'won'));$q$);
  if position('''pending''' in d) = 0 then raise exception 'shield patch failed'; end if;
  execute d;

  d := pg_get_functiondef('my_night_watch(uuid)'::regprocedure);
  d := replace(d, $q$'whispered', w.player_id is not null,$q$, $q$'whispered', w.player_id is not null and w.suspect is not null, 'ended', w.player_id is not null and w.suspect is null,
    'chosen', n.status <> 'choosing',$q$);
  if position('''ended''' in d) = 0 then raise exception 'watch patch failed'; end if;
  execute d;
end $do$;

-- "End my day": done for the night without whispering
create or replace function end_my_day(p_game uuid) returns void language plpgsql security definer set search_path = public as $$
declare me players; n nights;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into me from players where game_id = p_game and user_id = auth.uid() and alive;
  if not found then raise exception 'Only players still in the castle keep the night watch'; end if;
  select * into n from nights where game_id = p_game and status <> 'delivered' order by id desc limit 1;
  if not found then raise exception 'The night watch is only kept at night'; end if;
  insert into night_whispers (night_id, game_id, player_id, user_id, suspect, note) values (n.id, p_game, me.id, auth.uid(), null, '')
  on conflict (night_id, player_id) do nothing;
end $$;
grant execute on function end_my_day(uuid) to authenticated;
