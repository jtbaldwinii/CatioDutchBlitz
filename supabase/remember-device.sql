create function public.catio_remembered_login(data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  login_result jsonb;
  deadline timestamptz;
begin
  -- Use the established sign-in path, including rate limits and account rules.
  login_result := public.catio_v2('login',data,null);
  if login_result->>'token' is null then
    return login_result;
  end if;

  -- Keep stricter limits, including the existing eight-hour administrator limit.
  update blitz_v2.sessions
  set expires_at=least(expires_at,now()+interval '7 days')
  where token_hash=extensions.digest(login_result->>'token','sha256')
  returning expires_at into deadline;
  if not found then raise exception 'Sign-in session could not be remembered'; end if;

  return login_result || jsonb_build_object('remembered_until',deadline);
end;
$$;
revoke all on function public.catio_remembered_login(jsonb) from public,anon,authenticated;
grant execute on function public.catio_remembered_login(jsonb) to anon,authenticated;
