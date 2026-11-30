create or replace function public.catio_start_with_decks(data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  host uuid := blitz_v2.actor(session_token);
  packs text[];
  result jsonb;
  match_id uuid;
  marker record;
begin
  if jsonb_typeof(data->'deck_packs') is distinct from 'array' then
    raise exception 'Choose at least one deck pack';
  end if;
  select array_agg(distinct value) into packs from jsonb_array_elements_text(data->'deck_packs');
  if packs is null or array_position(packs,null) is not null
    or not (packs <@ array['green','blue','purple']::text[]) then
    raise exception 'Choose at least one deck pack from the list';
  end if;
  result := public.catio_v2('start',data,session_token);
  update blitz_v2.games set deck_packs=packs where host_id=host and status='active' returning id into match_id;
  for marker in
    select p.id, entry->>'color' as color, entry->>'symbol' as symbol
    from jsonb_array_elements(data->'players') entry
    join blitz_v2.participants p on p.game_id=match_id and
      (p.player_id=(entry->>'id')::uuid or (p.player_id is null and p.display_name=entry->>'name'))
    where entry ? 'color'
  loop
    perform public.catio_set_deck(jsonb_build_object('game',match_id,'player',marker.id,
      'color',marker.color,'symbol',marker.symbol),session_token);
  end loop;
  return result;
end
$$;
