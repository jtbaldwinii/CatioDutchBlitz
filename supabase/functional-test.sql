begin;
do $$
declare
  admin_id uuid;
  player_id uuid;
  guest_id uuid;
  participant_id uuid;
  game_id uuid;
  admin_token text;
  player_token text;
  recovered_token text;
  code text;
  invite text;
  state jsonb;
  sample_user text := 'test_' || left(replace(gen_random_uuid()::text,'-',''),16);
begin
  if has_schema_privilege('anon','blitz_v2','USAGE')
    or has_table_privilege('anon','blitz_v2.players','SELECT') then
    raise exception 'Private schema is exposed';
  end if;
  begin
    perform public.catio_v2('state');
    raise exception 'Expected session denial';
  exception when raise_exception then
    if sqlerrm<>'Sign in required' then raise; end if;
  end;
  insert into blitz_v2.players(username,display_name,password_hash,site_admin,status)
    values(sample_user||'a','Fixture Host',extensions.crypt('fixture-admin-phrase',extensions.gen_salt('bf',4)),true,'approved')
    returning id into admin_id;
  admin_token := public.catio_v2('login',jsonb_build_object('username',sample_user||'a','password','fixture-admin-phrase'))->>'token';
  assert admin_token is not null;
  invite := public.catio_v2('issue_invite','{}',admin_token)->>'code';
  assert public.catio_v2('register',jsonb_build_object('invite',invite,'username',sample_user,'name','Fixture Player','password','fixture-player-phrase'))->>'status'='pending';
  assert public.catio_v2('login',jsonb_build_object('username',sample_user,'password','fixture-player-phrase'))->>'error'='Account not approved';
  select id into player_id from blitz_v2.players where username=sample_user;
  perform public.catio_v2('approve',jsonb_build_object('id',player_id,'status','approved'),admin_token);
  player_token := public.catio_v2('login',jsonb_build_object('username',sample_user,'password','fixture-player-phrase'))->>'token';
  assert player_token is not null;
  perform public.catio_v2('profile','{"name":"Fixture Player","email":"test@example.test","phone":"123"}',player_token);
  state := public.catio_v2('state','{}',player_token);
  assert state->'me'->>'email'='test@example.test';
  assert state->'me'->>'phone'='123';
  assert not jsonb_path_exists(public.catio_v2('state','{}',admin_token),'$.players[*].email');
  begin
    perform public.catio_v2('issue_code',jsonb_build_object('id',player_id),player_token);
    raise exception 'Expected admin authorization failure';
  exception when raise_exception then
    if sqlerrm<>'Site administrator required' then raise; end if;
  end;
  perform public.catio_v2('start',jsonb_build_object('target',10,'players',jsonb_build_array(
    jsonb_build_object('id',player_id),jsonb_build_object('name','Fixture Guest'))),admin_token);
  state := public.catio_v2('state','{}',player_token);
  game_id := (state->'games'->0->>'id')::uuid;
  select p.id into guest_id from blitz_v2.participants p where p.game_id=(state->'games'->0->>'id')::uuid and p.player_id is null;
  select p.id into participant_id from blitz_v2.participants p where p.game_id=(state->'games'->0->>'id')::uuid and p.display_name='Fixture Player';
  begin
    perform public.catio_v2('score',jsonb_build_object('game',game_id,'round',1,'player',guest_id,'played',8,'remaining',1),player_token);
    raise exception 'Expected proxy authorization failure';
  exception when raise_exception then
    if sqlerrm<>'Not authorized to submit this score' then raise; end if;
  end;
  assert public.catio_v2('score',jsonb_build_object('game',game_id,'round',1,'player',participant_id,'played',12,'remaining',0),player_token)->>'round_finalized'='false';
  assert public.catio_v2('score',jsonb_build_object('game',game_id,'round',1,'player',guest_id,'played',8,'remaining',1),admin_token)->>'round_finalized'='true';
  assert public.catio_v2('state','{}',player_token)->'games'->0->>'status'='completed';
  perform public.catio_v2('reopen',jsonb_build_object('game',game_id),admin_token);
  assert public.catio_v2('score',jsonb_build_object('game',game_id,'round',1,'player',participant_id,'played',7,'remaining',0),admin_token)->>'round_finalized'='true';
  assert public.catio_v2('state','{}',player_token)->'games'->0->>'current_round'='2';
  code := public.catio_v2('issue_code',jsonb_build_object('id',player_id),admin_token)->>'code';
  perform public.catio_v2('recover',jsonb_build_object('username',sample_user,'code',code,'password','fixture-recovered-phrase'));
  begin
    perform public.catio_v2('recover',jsonb_build_object('username',sample_user,'code',code,'password','fixture-recovered-phrase'));
    raise exception 'Expected single-use code rejection';
  exception when raise_exception then
    if sqlerrm<>'Invalid or expired recovery code' then raise; end if;
  end;
  begin
    perform public.catio_v2('state','{}',player_token);
    raise exception 'Expected revoked session denial';
  exception when raise_exception then
    if sqlerrm<>'Sign in required' then raise; end if;
  end;
  recovered_token := public.catio_v2('login',jsonb_build_object('username',sample_user,'password','fixture-recovered-phrase'))->>'token';
  assert recovered_token is not null;
  perform public.catio_v2('password','{"old":"fixture-recovered-phrase","password":"fixture-updated-phrase"}',recovered_token);
  assert public.catio_v2('login',jsonb_build_object('username',sample_user,'password','fixture-updated-phrase'))->>'token' is not null;
  perform public.catio_v2('approve',jsonb_build_object('id',player_id,'status','disabled'),admin_token);
  assert public.catio_v2('login',jsonb_build_object('username',sample_user,'password','fixture-updated-phrase'))->>'error'='Account not approved';
end $$;
select 'Functional and authorization assertions passed' as result;
rollback;
