create table blitz_v2.login_attempts (
  attempted_at timestamptz not null,
  source_key bytea not null
);
create index login_attempts_source_time on blitz_v2.login_attempts(source_key,attempted_at);
create index login_attempts_time on blitz_v2.login_attempts(attempted_at);
alter table blitz_v2.login_attempts enable row level security;
revoke all on blitz_v2.login_attempts from public,anon,authenticated;

create function blitz_v2.allow_login_attempt()
returns boolean language plpgsql set search_path='' as $$
declare
  request_ip inet;
  bucket_digest bytea;
  checked_at timestamptz := clock_timestamp();
begin
  -- Supabase's hosted edge supplies this header. Never use forwarded-for values.
  begin
    request_ip := nullif(current_setting('request.headers',true),'')::jsonb->>'cf-connecting-ip';
  exception when invalid_text_representation then
    request_ip := null;
  end;
  if family(request_ip)=6 then
    request_ip := network(set_masklen(request_ip,64))::inet;
  end if;
  bucket_digest := extensions.digest(coalesce(host(request_ip),'unknown'),'sha256');
  if not pg_try_advisory_xact_lock(hashtextextended('catio-login:'||encode(bucket_digest,'hex'),0)) then
    return false;
  end if;
  delete from blitz_v2.login_attempts l where l.attempted_at<=checked_at-interval '1 minute';
  if (select count(*) from blitz_v2.login_attempts l where l.source_key=bucket_digest
      and l.attempted_at>checked_at-interval '1 minute')>=20 then
    return false;
  end if;
  insert into blitz_v2.login_attempts values(checked_at,bucket_digest);
  return true;
end
$$;
revoke execute on function blitz_v2.allow_login_attempt() from public,anon,authenticated;

CREATE OR REPLACE FUNCTION blitz_v2.login_player(p_username text, p_password text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare a blitz_v2.players%rowtype; t text; failures integer;
begin
if not blitz_v2.allow_login_attempt() then
  return jsonb_build_object('error','Too many sign-in attempts. Try again shortly.');
end if;
begin
  select * into a from blitz_v2.players where username=lower(trim(p_username)) for update nowait;
exception when lock_not_available then
  return jsonb_build_object('error','Invalid login');
end;
if not found then return jsonb_build_object('error','Invalid login'); end if;
if a.locked_until>clock_timestamp() then return jsonb_build_object('error','Invalid login'); end if;
if p_password is null or octet_length(p_password)>72 or a.password_hash is null or extensions.crypt(p_password,a.password_hash) is distinct from a.password_hash then
failures:=least(a.failed_logins+1,8);
update blitz_v2.players set failed_logins=failures,
  locked_until=case when failures>=5 then clock_timestamp()+make_interval(secs=>15*(1 << (failures-5))) else null end
where id=a.id;
return jsonb_build_object('error','Invalid login'); end if;
if a.status<>'approved' then return jsonb_build_object('error','Account not approved'); end if;
update blitz_v2.players set failed_logins=0,locked_until=null where id=a.id;
delete from blitz_v2.sessions where player_id=a.id and expires_at<=now();
t:=encode(extensions.gen_random_bytes(32),'hex');
insert into blitz_v2.sessions values(extensions.digest(t,'sha256'),a.id,now()+case when a.site_admin then interval '8 hours' else interval '30 days' end);
return jsonb_build_object('token',t,'id',a.id,'name',a.display_name,'site_admin',a.site_admin);
end $function$;
