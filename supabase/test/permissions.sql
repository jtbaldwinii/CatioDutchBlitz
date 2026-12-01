begin;
set local plpgsql.check_asserts = on;

create function pg_temp.expect_denied(statement text, expected_state text, expected_message text)
returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when others then
    if sqlstate = expected_state and strpos(sqlerrm, expected_message) > 0 then
      return;
    end if;
    raise;
  end;
  raise exception 'Expected denial: % %', expected_state, expected_message;
end;
$$;

do $$
declare
  host uuid := gen_random_uuid();
  player uuid := gen_random_uuid();
  outsider uuid := gen_random_uuid();
  blitz_id uuid;
  farkle_id uuid;
  player_seat uuid;
  game_version integer;
  score_request jsonb;
  farkle_request jsonb;
  presence_request jsonb;
  result jsonb;
begin
  insert into blitz_v2.players(id,username,display_name,password_hash,status)
  values
    (host,'permission_host','Host',extensions.crypt('fixture-host-passphrase',extensions.gen_salt('bf',4)),'approved'),
    (player,'permission_player','Player',null,'approved'),
    (outsider,'permission_outsider','Outsider',null,'approved');

  insert into blitz_v2.sessions(token_hash,player_id,expires_at) values
    (extensions.digest(repeat('a',64),'sha256'),host,now()+interval '1 hour'),
    (extensions.digest(repeat('b',64),'sha256'),player,now()+interval '1 hour'),
    (extensions.digest(repeat('c',64),'sha256'),outsider,now()+interval '1 hour'),
    (extensions.digest(repeat('d',64),'sha256'),host,now()-interval '1 minute');

  perform public.catio_v2('start',jsonb_build_object('target',75,'players',jsonb_build_array(
    jsonb_build_object('id',host),jsonb_build_object('id',player))),repeat('a',64));
  perform public.catio_farkle('farkle_start',jsonb_build_object('mode','physical','players',jsonb_build_array(
    jsonb_build_object('id',host),jsonb_build_object('id',player))),repeat('a',64));

  select id into strict blitz_id from blitz_v2.games where host_id=host;
  select id,version into strict farkle_id,game_version from blitz_v2.farkle_games where host_id=host;
  select id into strict player_seat from blitz_v2.participants where game_id=blitz_id and player_id=player;
  score_request := jsonb_build_object('game',blitz_id,'round',1,'player',player_seat,'played',5,'remaining',1);
  farkle_request := jsonb_build_object('game',farkle_id,'version',game_version,'points',500);
  presence_request := jsonb_build_object('kind','farkle','game',farkle_id);

  set local role anon;
  perform pg_temp.expect_denied('select * from blitz_v2.players','42501','permission denied');
  perform pg_temp.expect_denied('select public.catio_claim_turn_push()','42501','permission denied');
  perform pg_temp.expect_denied('select public.catio_claim_game_ready()','42501','permission denied');
  perform pg_temp.expect_denied(
    'select public.catio_room_state(repeat(''d'',64))','P0001','Sign in required');
  perform pg_temp.expect_denied(format(
    'select public.catio_v2(''score'',%L,repeat(''d'',64))',score_request),'P0001','Sign in required');
  perform pg_temp.expect_denied(format(
    'select public.catio_v2(''score'',%L,repeat(''c'',64))',score_request),'P0001','Not authorized to submit');
  perform pg_temp.expect_denied(format(
    'select public.catio_end_game(''cancel'',%L,repeat(''b'',64))',score_request),'P0001','Only the game host');
  perform pg_temp.expect_denied(format(
    'select public.catio_delete_game(%L,repeat(''c'',64))',score_request),'P0001','Only the game host');
  perform pg_temp.expect_denied(format(
    'select public.catio_farkle(''farkle_bank'',%L,repeat(''b'',64))',farkle_request),'P0001','Only the active player');
  perform pg_temp.expect_denied(format(
    'select public.catio_farkle(''farkle_bank'',%L,repeat(''c'',64))',farkle_request),'P0001','Only the active player');
  perform pg_temp.expect_denied(format(
    'select public.catio_farkle(''farkle_cancel'',%L,repeat(''d'',64))',farkle_request),'P0001','Sign in required');
  assert (public.catio_game_presence('heartbeat',presence_request,repeat('c',64))->>'available')::boolean is false;
  perform pg_temp.expect_denied(format(
    'select public.catio_game_presence(''announce'',%L,repeat(''b'',64))',presence_request),'P0001','Only the game host');
  perform pg_temp.expect_denied(
    'select public.catio_v2(''issue_invite'',''{}'',repeat(''a'',64))','P0001','Site administrator required');
  reset role;

  set local role authenticated;
  perform pg_temp.expect_denied('select * from blitz_v2.turn_push_subscriptions','42501','permission denied');
  perform pg_temp.expect_denied('select public.catio_claim_turn_push_tests()','42501','permission denied');
  perform pg_temp.expect_denied('select public.catio_remove_turn_push(''fixture'',''fixture'')','42501','permission denied');
  reset role;

  assert not exists(select 1 from blitz_v2.scores where game_id=blitz_id);
  assert (select status='active' from blitz_v2.games where id=blitz_id);
  assert (select status='active' and version=game_version from blitz_v2.farkle_games where id=farkle_id);
  assert not exists(select 1 from blitz_v2.game_ready_announcements where game_id=farkle_id);
  assert not exists(select 1 from blitz_v2.invitations where issued_by=host);

  set local role anon;
  perform public.catio_v2('score',score_request,repeat('b',64));
  perform public.catio_farkle('farkle_bank',farkle_request,repeat('a',64));
  result := public.catio_game_presence('announce',presence_request,repeat('a',64));
  assert result->>'announced' is not null;
  perform public.catio_farkle('farkle_finish',farkle_request || jsonb_build_object('version',game_version+1),repeat('a',64));
  result := public.catio_farkle('farkle_delete',farkle_request || jsonb_build_object('version',game_version+2),repeat('a',64));
  assert result->>'error' like 'Passphrase verification failed%';
  reset role;

  assert exists(select 1 from blitz_v2.scores where game_id=blitz_id and participant_id=player_seat);
  assert (select status='completed' and deleted_at is null from blitz_v2.farkle_games where id=farkle_id);

  set local role anon;
  perform public.catio_farkle('farkle_delete',farkle_request || jsonb_build_object(
    'version',game_version+2,'password','fixture-host-passphrase'),repeat('a',64));
  reset role;
  assert (select deleted_at is not null from blitz_v2.farkle_games where id=farkle_id);

  set local role service_role;
  perform public.catio_claim_turn_push();
  perform public.catio_claim_turn_push_tests();
  perform public.catio_claim_game_ready();
  reset role;
end
$$;

select 'Server permission assertions passed' as result;
rollback;
