create function public.catio_end_game(action text, data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  host uuid := blitz_v2.actor(session_token);
  game blitz_v2.games%rowtype;
  last_round integer;
  confirmation jsonb;
begin
  if action is null or action not in ('finish','cancel') then raise exception 'Unknown action'; end if;
  select * into game from blitz_v2.games where id=(data->>'game')::uuid for update;
  if not found or game.host_id<>host then raise exception 'Only the game host can end this game'; end if;
  if game.status<>'active' then raise exception 'This game has already ended'; end if;

  if action='cancel' then
    if coalesce(data->>'password','')='' then raise exception 'Enter your passphrase to cancel'; end if;
    select blitz_v2.login_player(username,data->>'password') into confirmation from blitz_v2.players where id=host;
    if confirmation ? 'error' then
      return jsonb_build_object('error',case when confirmation->>'error'='Try again later'
        then 'Too many attempts. Try again later.' else 'Incorrect passphrase' end);
    end if;
    if confirmation->>'token' is null then raise exception 'Could not verify host passphrase'; end if;
    delete from blitz_v2.sessions where token_hash=extensions.digest(confirmation->>'token','sha256');
    update blitz_v2.games set status='cancelled',ended_at=now() where id=game.id;
  else
    select max(number) into last_round from blitz_v2.rounds where game_id=game.id and finalized_at is not null;
    if last_round is null then raise exception 'Complete at least one round before finishing early'; end if;
    delete from blitz_v2.scores where game_id=game.id and round_number>last_round;
    delete from blitz_v2.rounds where game_id=game.id and number>last_round;
    update blitz_v2.games set status='completed',ended_at=now(),current_round=last_round where id=game.id;
  end if;
  return '{}'::jsonb;
end
$$;
revoke execute on function public.catio_end_game(text,jsonb,text) from public;
grant execute on function public.catio_end_game(text,jsonb,text) to anon,authenticated;
