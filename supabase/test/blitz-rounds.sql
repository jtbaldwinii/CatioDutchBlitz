begin;
set local plpgsql.check_asserts = on;

do $$
declare
  host uuid := gen_random_uuid();
  player uuid := gen_random_uuid();
  game uuid;
  host_seat uuid;
  player_seat uuid;
  host_token text := repeat('a',64);
  player_token text := repeat('b',64);
  host_score jsonb;
  player_score jsonb;
  result jsonb;
begin
  insert into blitz_v2.players(id,username,display_name,status) values
    (host,'round_host','Round Host','approved'),
    (player,'round_player','Round Player','approved');
  insert into blitz_v2.sessions(token_hash,player_id,expires_at) values
    (extensions.digest(host_token,'sha256'),host,now()+interval '1 hour'),
    (extensions.digest(player_token,'sha256'),player,now()+interval '1 hour');
  perform public.catio_v2('start',jsonb_build_object('target',75,'players',
    jsonb_build_array(jsonb_build_object('id',host),jsonb_build_object('id',player))),host_token);
  select id into strict game from blitz_v2.games where host_id=host;
  select id into strict host_seat from blitz_v2.participants where game_id=game and player_id=host;
  select id into strict player_seat from blitz_v2.participants where game_id=game and player_id=player;

  host_score := jsonb_build_object('game',game,'round',1,'player',host_seat,'played',12,'remaining',1);
  player_score := jsonb_build_object('game',game,'round',1,'player',player_seat,'played',10,'remaining',2);
  set local role anon;
  perform public.catio_v2('score',host_score,host_token);
  result := public.catio_v2('score',player_score,player_token);
  assert result->>'submitted'='2' and result->>'round_finalized'='false', 'Zero empty piles must leave the round open';
  reset role;
  assert (select finalized_at is null from blitz_v2.rounds where game_id=game and number=1);
  assert (select current_round=1 from blitz_v2.games where id=game);

  -- Round two begins only after a complete roster and exactly one empty pile.
  set local role anon;
  result := public.catio_v2('score',host_score || '{"remaining":0}',host_token);
  assert result->>'round_finalized'='true', 'Exactly one empty pile must finalize a fully scored round';
  reset role;
  assert (select current_round=2 from blitz_v2.games where id=game);

  -- Start round two with one empty pile and reject a second before finalizing.
  host_score := host_score || '{"round":2,"remaining":0}';
  player_score := player_score || '{"round":2,"remaining":0}';
  set local role anon;
  result := public.catio_v2('score',host_score,host_token);
  assert result->>'round_finalized'='false', 'One empty pile is insufficient if a score is missing';
  begin
    perform public.catio_v2('score',player_score,player_token);
    raise exception 'Expected a second empty pile to be rejected';
  exception when raise_exception then
    if sqlerrm not like 'Another player already has a Blitz this round.%' then raise; end if;
  end;
  reset role;
  assert (select count(*)=1 from blitz_v2.scores where game_id=game and round_number=2);
  assert (select finalized_at is null from blitz_v2.rounds where game_id=game and number=2);
  assert (select current_round=2 from blitz_v2.games where id=game);

  set local role anon;
  result := public.catio_v2('score',player_score || '{"remaining":1}',player_token);
  assert result->>'round_finalized'='true', 'The corrected score must finalize the round';
  reset role;
  assert (select current_round=3 from blitz_v2.games where id=game);
end
$$;

select 'Dutch Blitz round completion assertions passed' as result;
rollback;
