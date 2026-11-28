alter table blitz_v2.games
  add column deck_packs text[] not null default array['green']::text[]
  check (cardinality(deck_packs)>0 and deck_packs <@ array['green','blue','purple']::text[]);

alter table blitz_v2.participants
  add column deck_color text,
  add column deck_symbol text;

create function public.catio_start_with_decks(data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  host uuid := blitz_v2.actor(session_token);
  packs text[];
  result jsonb;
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
  update blitz_v2.games set deck_packs=packs where host_id=host and status='active';
  return result;
end
$$;
revoke execute on function public.catio_start_with_decks(jsonb,text) from public;
grant execute on function public.catio_start_with_decks(jsonb,text) to anon,authenticated;

create function public.catio_set_deck(data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid := blitz_v2.actor(session_token);
  game blitz_v2.games%rowtype;
  member blitz_v2.participants%rowtype;
  color text := nullif(data->>'color','');
  symbol text := nullif(data->>'symbol','');
begin
  select * into game from blitz_v2.games where id=(data->>'game')::uuid for update;
  if not found or game.status<>'active' then raise exception 'This game is no longer active'; end if;
  select * into member from blitz_v2.participants where id=(data->>'player')::uuid and game_id=game.id;
  if not found or (
    member.player_id is distinct from actor and game.host_id<>actor and not exists (
      select 1 from blitz_v2.players where id=actor and site_admin and status='approved'
    )
  ) then raise exception 'You can only change deck markers for your own player'; end if;
  if (color is not null or symbol is not null) and not exists (
    select 1 from (values
      ('green','red','carriage'), ('green','green','pump'), ('green','blue','plow'), ('green','yellow','pail'),
      ('blue','red','plow'), ('blue','green','pail'), ('blue','blue','pump'), ('blue','yellow','carriage'),
      ('purple','orange','hat'), ('purple','navy','wheelbarrow'), ('purple','pink','watering_can'), ('purple','purple','butter_churn')
    ) as deck(pack, deck_color, deck_symbol)
    where deck.pack=any(game.deck_packs) and deck.deck_color=color and deck.deck_symbol=symbol
  ) then raise exception 'Choose a deck from the packs selected for this game'; end if;
  update blitz_v2.participants set deck_color=color, deck_symbol=symbol where id=member.id;
  return '{}'::jsonb;
end
$$;
revoke execute on function public.catio_set_deck(jsonb,text) from public;
grant execute on function public.catio_set_deck(jsonb,text) to anon,authenticated;
