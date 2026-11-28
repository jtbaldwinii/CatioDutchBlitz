alter table blitz_v2.participants
  add column deck_color text check (deck_color in ('red','blue','green','yellow')),
  add column deck_symbol text check (deck_symbol in ('pump','plow','pail','carriage'));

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
  if color not in ('red','blue','green','yellow') or symbol not in ('pump','plow','pail','carriage') then
    raise exception 'Choose a deck color and symbol from the list';
  end if;
  update blitz_v2.participants set deck_color=color, deck_symbol=symbol where id=member.id;
  return '{}'::jsonb;
end
$$;
revoke execute on function public.catio_set_deck(jsonb,text) from public;
grant execute on function public.catio_set_deck(jsonb,text) to anon,authenticated;
