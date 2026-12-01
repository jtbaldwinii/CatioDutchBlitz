-- Browser subscriptions belong to the application session that enrolled them.
create table blitz_v2.turn_push_subscriptions (
  endpoint text primary key,
  token_hash bytea not null references blitz_v2.sessions(token_hash) on delete cascade,
  p256dh text not null,
  auth_key text not null
);

create index turn_push_subscriptions_session on blitz_v2.turn_push_subscriptions(token_hash);

create table blitz_v2.turn_push_events (
  game_id uuid primary key references blitz_v2.farkle_games(id) on delete cascade,
  player_id uuid not null references blitz_v2.players(id) on delete cascade,
  version integer not null,
  expires_at timestamptz not null
);

alter table blitz_v2.turn_push_subscriptions enable row level security;
alter table blitz_v2.turn_push_events enable row level security;
revoke all on blitz_v2.turn_push_subscriptions, blitz_v2.turn_push_events from public, anon, authenticated;

create function public.catio_turn_push(action text, data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  player uuid := blitz_v2.actor(session_token);
  session_hash bytea := extensions.digest(session_token,'sha256');
  url text := data->>'endpoint';
begin
  if player is null then raise exception 'Sign in again to manage notifications'; end if;
  if url is null or length(url) > 2048 or url !~
    '^https://(fcm\.googleapis\.com|web\.push\.apple\.com|updates\.push\.services\.mozilla\.com)/[A-Za-z0-9_~./:%+?=&-]+$' then
    raise exception 'Unsupported browser push endpoint';
  end if;

  if action = 'enable' then
    if coalesce(data->>'p256dh','') !~ '^B[A-Za-z0-9_-]{86}$'
       or coalesce(data->>'auth','') !~ '^[A-Za-z0-9_-]{22}$' then
      raise exception 'Invalid browser push keys';
    end if;
    insert into blitz_v2.turn_push_subscriptions(endpoint,token_hash,p256dh,auth_key)
      values(url,session_hash,data->>'p256dh',data->>'auth')
      on conflict (endpoint) do update set token_hash=excluded.token_hash,
        p256dh=excluded.p256dh,auth_key=excluded.auth_key
      where turn_push_subscriptions.p256dh=excluded.p256dh
        and turn_push_subscriptions.auth_key=excluded.auth_key;
    if not found then raise exception 'Could not register this device'; end if;
  elsif action = 'disable' then
    delete from blitz_v2.turn_push_subscriptions
      where endpoint=url and token_hash=session_hash;
  elsif action = 'status' then
    return jsonb_build_object('enabled',exists(
      select 1 from blitz_v2.turn_push_subscriptions where endpoint=url and token_hash=session_hash));
  else
    raise exception 'Unknown notification action';
  end if;
  return jsonb_build_object('enabled', action = 'enable');
end;
$$;
revoke all on function public.catio_turn_push(text,jsonb,text) from public;
grant execute on function public.catio_turn_push(text,jsonb,text) to anon,authenticated;

create function blitz_v2.queue_farkle_turn_push()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  next_player uuid;
begin
  if new.status <> 'active' or new.deleted_at is not null then
    delete from blitz_v2.turn_push_events where game_id=new.id;
  elsif new.board->'current' is distinct from old.board->'current' then
    delete from blitz_v2.turn_push_events where game_id=new.id;
    next_player := (new.board->'players'->((new.board->>'current')::integer)->>'account_id')::uuid;
    if next_player is not null then
      insert into blitz_v2.turn_push_events values(new.id,next_player,new.version,now()+interval '2 minutes');
    end if;
  end if;
  return new;
end;
$$;
revoke all on function blitz_v2.queue_farkle_turn_push() from public, anon, authenticated;
create trigger queue_farkle_turn_push after update on blitz_v2.farkle_games
for each row execute function blitz_v2.queue_farkle_turn_push();

-- Claim once, and discard work which is expired or has lost its eligible recipient.
create function public.catio_claim_turn_push()
returns table(game_id uuid, version integer, endpoint text, p256dh text, auth_key text)
language sql security definer set search_path = '' as $$
  with candidates as (
    select e.game_id from blitz_v2.turn_push_events e
    order by e.expires_at limit 20 for update skip locked
  ), removed as (
    delete from blitz_v2.turn_push_events e using candidates c
    where e.game_id=c.game_id returning e.*
  )
  select e.game_id,e.version,s.endpoint,s.p256dh,s.auth_key
  from removed e
  join blitz_v2.farkle_games g on g.id=e.game_id
  join blitz_v2.players p on p.id=e.player_id and p.status='approved'
  join blitz_v2.sessions a on a.player_id=p.id and a.expires_at>now()
  join blitz_v2.turn_push_subscriptions s on s.token_hash=a.token_hash
  where e.expires_at>now() and g.status='active' and g.deleted_at is null
    and g.board->'players'->((g.board->>'current')::integer)->>'account_id'=p.id::text;
$$;
revoke all on function public.catio_claim_turn_push() from public, anon, authenticated;
grant execute on function public.catio_claim_turn_push() to service_role;

create function public.catio_remove_turn_push(push_endpoint text, push_key text)
returns void language sql security definer set search_path = '' as $$
  delete from blitz_v2.turn_push_subscriptions where endpoint=push_endpoint and p256dh=push_key;
$$;
revoke all on function public.catio_remove_turn_push(text,text) from public, anon, authenticated;
grant execute on function public.catio_remove_turn_push(text,text) to service_role;
