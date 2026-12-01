create table blitz_v2.turn_push_tests (
  endpoint text primary key references blitz_v2.turn_push_subscriptions(endpoint) on delete cascade,
  token_hash bytea not null references blitz_v2.sessions(token_hash) on delete cascade,
  requested_at timestamptz not null,
  pending boolean not null
);
create index turn_push_tests_session on blitz_v2.turn_push_tests(token_hash);
alter table blitz_v2.turn_push_tests enable row level security;
revoke all on blitz_v2.turn_push_tests from public, anon, authenticated;

create or replace function public.catio_turn_push(action text, data jsonb, session_token text)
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
  elsif action = 'test' then
    -- Lock the device subscription so enrolling or disabling cannot race this request.
    perform 1 from blitz_v2.turn_push_subscriptions
      where endpoint=url and token_hash=session_hash for update;
    if not found then raise exception 'Enable notifications on this device first'; end if;
    insert into blitz_v2.turn_push_tests(endpoint, token_hash, requested_at, pending)
      values(url,session_hash,clock_timestamp(),true)
      on conflict (endpoint) do update set token_hash=excluded.token_hash,
        requested_at=excluded.requested_at,pending=true
      where turn_push_tests.requested_at<=clock_timestamp()-interval '1 minute';
    if not found then raise exception 'Wait one minute before sending another test'; end if;
    return jsonb_build_object('queued',true);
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

create function public.catio_claim_turn_push_tests()
returns table(endpoint text, p256dh text, auth_key text)
language sql security definer set search_path = '' as $$
  with candidates as (
    select t.endpoint from blitz_v2.turn_push_tests t
    where t.pending order by t.requested_at limit 20 for update skip locked
  ), claimed as (
    update blitz_v2.turn_push_tests t set pending=false
    from candidates c where t.endpoint=c.endpoint returning t.*
  )
  select s.endpoint,s.p256dh,s.auth_key
  from claimed t
  join blitz_v2.turn_push_subscriptions s
    on s.endpoint=t.endpoint and s.token_hash=t.token_hash
  join blitz_v2.sessions a on a.token_hash=s.token_hash and a.expires_at>now()
  join blitz_v2.players p on p.id=a.player_id and p.status='approved'
  where t.requested_at>now()-interval '1 minute';
$$;
revoke all on function public.catio_claim_turn_push_tests() from public, anon, authenticated;
grant execute on function public.catio_claim_turn_push_tests() to service_role;
