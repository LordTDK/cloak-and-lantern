-- Push notifications for the installed (home-screen) app.
create extension if not exists pg_net;

create table if not exists push_config (id int primary key default 1 check (id = 1), vapid_public text not null, vapid_private text not null, subject text not null);
alter table push_config enable row level security;
insert into push_config (vapid_public, vapid_private, subject) values ('BCutnNoQOfVl83eeFZB-VOjH4aUhk5jloLj9PH8-gzGCaeAzpzI3-MRdGQLhLtvleN4x0LpkieB-ixcKJQjhkO4', '<VAPID PRIVATE KEY - kept only in the database>', 'mailto:cloak-and-lantern@users.noreply.github.com')
on conflict (id) do nothing;

create table if not exists push_subs (endpoint text primary key, user_id uuid not null, p256dh text not null, auth text not null, created_at timestamptz not null default now());
create index if not exists push_subs_user on push_subs (user_id);
alter table push_subs enable row level security;

create table if not exists push_outbox (id bigserial primary key, user_id uuid not null, title text not null, body text not null, tag text, created_at timestamptz not null default now());
alter table push_outbox enable row level security;

alter table players add column if not exists away boolean not null default false;

create or replace function save_push_sub(p_endpoint text, p_p256dh text, p_auth text) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  insert into push_subs (endpoint, user_id, p256dh, auth) values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;
create or replace function remove_push_sub(p_endpoint text) returns void language plpgsql security definer set search_path = public as $$
begin delete from push_subs where endpoint = p_endpoint and user_id = auth.uid(); end $$;
create or replace function set_away(p_game uuid, p_away boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  update players set away = coalesce(p_away, false), seen_at = case when p_away then seen_at else now() end where game_id = p_game and user_id = auth.uid();
end $$;
grant execute on function save_push_sub(text, text, text), remove_push_sub(text), set_away(uuid, boolean) to authenticated;

-- queue a push for these players, if they are not looking at the game right now
create or replace function _push(p_game uuid, p_players uuid[], p_title text, p_body text, p_tag text) returns void language plpgsql security definer set search_path = public as $$
begin
  insert into push_outbox (user_id, title, body, tag)
  select distinct p.user_id, p_title, p_body, p_tag from players p
  where p.game_id = p_game and not p.is_bot and (p_players is null or p.id = any(p_players))
    and (p.away or p.seen_at is null or p.seen_at < now() - interval '45 seconds')
    and exists (select 1 from push_subs s where s.user_id = p.user_id);
end $$;
create or replace function _push_alive(p_game uuid, p_title text, p_body text, p_tag text) returns void language sql security definer set search_path = public as $$
  select _push(p_game, array(select id from players where game_id = p_game and alive), p_title, p_body, p_tag)
$$;

-- one call to the sender per statement that queued anything
create or replace function _push_kick() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(url := 'https://kjvgvzreapdrjxtjcpfm.supabase.co/functions/v1/push', body := '{}'::jsonb, headers := '{"Content-Type":"application/json"}'::jsonb);
  return null;
exception when others then return null;
end $$;
drop trigger if exists push_kick on push_outbox;
create trigger push_kick after insert on push_outbox for each statement execute function _push_kick();

-- the moments that matter
create or replace function _push_on_letter() returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin perform _push(new.game_id, array[new.player_id], 'A sealed letter has arrived', 'Open Cloak and Lantern to read it.', 'letter');
  exception when others then null; end;
  return null;
end $$;
drop trigger if exists push_letter on letters;
create trigger push_letter after insert on letters for each row execute function _push_on_letter();

create or replace function _push_on_mission() returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin perform _push_alive(new.game_id, 'The mission has begun', 'Your puzzle is waiting.', 'mission'); exception when others then null; end;
  return null;
end $$;
drop trigger if exists push_mission on missions;
create trigger push_mission after insert on missions for each row execute function _push_on_mission();

create or replace function _push_on_rt() returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin perform _push_alive(new.game_id, 'The round table is gathering', 'Take your seat.', 'rt'); exception when others then null; end;
  return null;
end $$;
drop trigger if exists push_rt on roundtables;
create trigger push_rt after insert on roundtables for each row execute function _push_on_rt();

create or replace function _push_on_game() returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    if new.status = 'active' and old.status = 'lobby' then
      perform _push(new.id, null, 'The game has begun', 'Step into the castle.', 'start');
    elsif new.status = 'finished' and old.status <> 'finished' then
      perform _push(new.id, null, 'The game is over', 'Open the Finale to see who was who.', 'end');
    elsif new.stage = 'deliberation' and old.stage is distinct from 'deliberation' then
      perform _push_alive(new.id, 'Night has fallen', 'Keep the night watch.', 'night');
    elsif new.finale_status = 'voting' and old.finale_status is distinct from 'voting' then
      perform _push_alive(new.id, 'The end game', 'Light your sconce.', 'end');
    elsif new.finale_status = 'cards' and old.finale_status is distinct from 'cards' then
      perform _push_alive(new.id, 'Stalemate', 'Draw a card.', 'end');
    end if;
  exception when others then null; end;
  return null;
end $$;
drop trigger if exists push_game on games;
create trigger push_game after update on games for each row execute function _push_on_game();
