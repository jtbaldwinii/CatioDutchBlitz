create or replace function public.catio_state_with_profile(session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  state jsonb := public.catio_v2('state','{}',session_token);
  photo text;
  players jsonb;
begin
  select profile_photo into photo from blitz_v2.players where id=(state->'me'->>'id')::uuid;
  select coalesce(jsonb_agg(
    case when p.profile_photo is null then entry.value
         else entry.value || jsonb_build_object('photo',p.profile_photo) end
    order by entry.ordinality
  ),'[]'::jsonb) into players
  from jsonb_array_elements(state->'players') with ordinality as entry(value,ordinality)
  left join blitz_v2.players p on p.id=(entry.value->>'id')::uuid and p.status='approved';
  return jsonb_set(jsonb_set(state,'{me,photo}',coalesce(to_jsonb(photo),'null'::jsonb)),'{players}',players);
end
$$;
