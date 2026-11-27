create function public.catio_delete_game(data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid := blitz_v2.actor(session_token);
  game blitz_v2.games%rowtype;
begin
  select * into game from blitz_v2.games where id=(data->>'game')::uuid for update;
  if not found or (game.host_id<>actor and not exists (
    select 1 from blitz_v2.players where id=actor and site_admin and status='approved'
  )) then
    raise exception 'Only the game host or a site administrator can delete this game';
  end if;
  if game.status<>'completed' then raise exception 'Only completed games can be deleted from history'; end if;

  delete from blitz_v2.score_audit where game_id=game.id;
  delete from blitz_v2.scores where game_id=game.id;
  delete from blitz_v2.rounds where game_id=game.id;
  delete from blitz_v2.participants where game_id=game.id;
  delete from blitz_v2.games where id=game.id;
  return '{}'::jsonb;
end
$$;
revoke execute on function public.catio_delete_game(jsonb,text) from public;
grant execute on function public.catio_delete_game(jsonb,text) to anon,authenticated;
