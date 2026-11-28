alter table blitz_v2.players add column profile_photo text;

create function public.catio_state_with_profile(session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  state jsonb := public.catio_v2('state','{}',session_token);
  photo text;
begin
  select profile_photo into photo from blitz_v2.players where id=(state->'me'->>'id')::uuid;
  return jsonb_set(state,'{me,photo}',coalesce(to_jsonb(photo),'null'::jsonb));
end
$$;

create function public.catio_profile_photo(data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid := blitz_v2.actor(session_token);
  photo text := data->>'photo';
begin
  if data is null or not (data ? 'photo') then raise exception 'Choose a photo'; end if;
  if photo is not null and (
    length(photo)>22000 or photo !~ '^/9j/[A-Za-z0-9+/]+={0,2}$'
  ) then raise exception 'Choose a valid profile photo under 16 KB after resizing'; end if;
  update blitz_v2.players set profile_photo=photo where id=actor;
  return '{}'::jsonb;
end
$$;
revoke execute on function public.catio_state_with_profile(text),public.catio_profile_photo(jsonb,text) from public;
grant execute on function public.catio_state_with_profile(text),public.catio_profile_photo(jsonb,text) to anon,authenticated;
