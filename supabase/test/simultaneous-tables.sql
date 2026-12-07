begin;
set local plpgsql.check_asserts=on;
create function pg_temp.table_denied(statement text, message text) returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when raise_exception or insufficient_privilege then
    if sqlerrm not like '%'||message||'%' then raise; end if;
    return;
  end;
  raise exception 'Expected denial: %',message;
end
$$;
do $$
declare
  a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); e uuid:=gen_random_uuid();
  x uuid; y uuid; f uuid; h uuid; z uuid; seat uuid; before_game jsonb; result jsonb;
  roster_a jsonb; roster_c jsonb; overlap jsonb;
begin
  insert into blitz_v2.players(id,username,display_name,status) values
    (a,'table_a','Table A','approved'),(b,'table_b','Table B','approved'),
    (c,'table_c','Table C','approved'),(d,'table_d','Table D','approved'),(e,'table_e','Table E','approved');
  insert into blitz_v2.sessions(token_hash,player_id,expires_at) values
    (extensions.digest(repeat('a',64),'sha256'),a,now()+interval '1 hour'),
    (extensions.digest(repeat('c',64),'sha256'),c,now()+interval '1 hour'),
    (extensions.digest(repeat('e',64),'sha256'),e,now()+interval '1 hour');
  roster_a:=jsonb_build_object('target',75,'deck_packs',jsonb_build_array('green'), 'players',
    jsonb_build_array(jsonb_build_object('id',a,'color','red','symbol','carriage'),jsonb_build_object('id',b),jsonb_build_object('name','Shared Guest')));
  roster_c:=jsonb_build_object('target',75,'deck_packs',jsonb_build_array('blue'), 'players',
    jsonb_build_array(jsonb_build_object('id',c),jsonb_build_object('id',d,'color','blue','symbol','pump'),jsonb_build_object('name','Shared Guest')));
  overlap:=jsonb_build_object('target',75,'players',jsonb_build_array(jsonb_build_object('id',e),jsonb_build_object('id',b)));
  set local role anon;
  x:=(public.catio_create_table('start',roster_a,repeat('a',64))->>'game_id')::uuid;
  y:=(public.catio_create_table('start',roster_c,repeat('c',64))->>'game_id')::uuid;
  assert x<>y;
  perform pg_temp.table_denied(format('select public.catio_v2(''start'',%L,repeat(''e'',64))',overlap),'already in an active');
  perform pg_temp.table_denied('select * from blitz_v2.active_table_players','permission denied');
  perform pg_temp.table_denied('select blitz_v2.sync_table_players(''blitz'',gen_random_uuid())','permission denied');
  perform pg_temp.table_denied('select public.catio_create_table(''start'',''{}'',null)','Sign in required');
  reset role;
  assert (select count(*)=4 from blitz_v2.active_table_players where game_type='blitz');
  assert (select deck_packs=array['green']::text[] from blitz_v2.games where id=x);
  assert (select deck_packs=array['blue']::text[] from blitz_v2.games where id=y);
  assert exists(select 1 from blitz_v2.participants where game_id=x and player_id=a and deck_color='red');
  select to_jsonb(g) into before_game from blitz_v2.games g where id=y;
  select id into seat from blitz_v2.participants where game_id=x and player_id=a;
  set local role anon;
  perform public.catio_v2('score',jsonb_build_object('game',x,'round',1,'player',seat,'played',12,'remaining',0),repeat('a',64));
  perform pg_temp.table_denied(format('select public.catio_v2(''score'',%L,repeat(''c'',64))',
    jsonb_build_object('game',x,'round',1,'player',seat,'played',20,'remaining',0)),'Not authorized');
  result:=public.catio_room_state(repeat('c',64));
  assert jsonb_array_length(result->'games')=2;
  reset role;
  assert (select to_jsonb(g)=before_game from blitz_v2.games g where id=y);
  assert not exists(select 1 from blitz_v2.scores where game_id=y);
  update blitz_v2.games set status='completed',ended_at=now() where id=x;
  set local role anon;
  z:=(public.catio_create_table('start',overlap||'{"deck_packs":["green"]}',repeat('e',64))->>'game_id')::uuid;
  perform pg_temp.table_denied(format('select public.catio_v2(''reopen'',%L,repeat(''a'',64))',jsonb_build_object('game',x)),'already in an active');
  reset role;
  update blitz_v2.games set status='cancelled' where id=z;
  set local role anon;
  perform public.catio_v2('reopen',jsonb_build_object('game',x),repeat('a',64));
  reset role;
  assert (select status='active' from blitz_v2.games where id=y);
  -- A host-only legacy roster still reserves the host, even with only guests seated.
  update blitz_v2.games set status='completed' where id=x;
  set local role anon;
  perform public.catio_v2('start','{"target":75,"players":[{"name":"Guest One"},{"name":"Guest Two"}]}',repeat('a',64));
  perform pg_temp.table_denied(format('select public.catio_v2(''start'',%L,repeat(''e'',64))',
    jsonb_build_object('target',75,'players',jsonb_build_array(jsonb_build_object('id',e),jsonb_build_object('id',a)))),'already in an active');
  -- Cross-type participation is unchanged; physical and virtual share Farkle occupancy.
  f:=(public.catio_create_table('farkle_start',roster_a||'{"mode":"physical"}',repeat('a',64))->>'game_id')::uuid;
  h:=(public.catio_create_table('farkle_start',roster_c||'{"mode":"virtual"}',repeat('c',64))->>'game_id')::uuid;
  perform pg_temp.table_denied(format('select public.catio_farkle(''farkle_start'',%L,repeat(''e'',64))',overlap),'already in an active');
  perform public.catio_farkle('farkle_bank',jsonb_build_object('game',f,'version',0,'points',500),repeat('a',64));
  perform public.catio_farkle('farkle_virtual_roll',jsonb_build_object('game',h,'version',0),repeat('c',64));
  perform pg_temp.table_denied(format('select public.catio_farkle(''farkle_bank'',%L,repeat(''c'',64))',
    jsonb_build_object('game',f,'version',1,'points',500)),'Only the active player');
  perform public.catio_farkle('farkle_finish',jsonb_build_object('game',f,'version',1),repeat('a',64));
  z:=(public.catio_create_table('farkle_start',overlap,repeat('e',64))->>'game_id')::uuid;
  perform pg_temp.table_denied(format('select public.catio_farkle(''farkle_undo'',%L,repeat(''a'',64))',jsonb_build_object('game',f,'version',2)),'already in an active');
  reset role;
  update blitz_v2.farkle_games set status='cancelled' where id=z;
  set local role anon;
  perform public.catio_farkle('farkle_undo',jsonb_build_object('game',f,'version',2),repeat('a',64));
  reset role;
  assert (select status='active' and version=3 and board->'players'->0->>'score'='500' from blitz_v2.farkle_games where id=f);
  assert (select status='active' and version=1 and jsonb_array_length(board->'dice')>0 and jsonb_array_length(board->'turns')=0 from blitz_v2.farkle_games where id=h);
  assert not has_table_privilege('authenticated','blitz_v2.active_table_players','SELECT');
  assert not has_function_privilege('anon','blitz_v2.sync_table_players(text,uuid)','EXECUTE');
end
$$;
select 'Simultaneous table lifecycle, isolation and permission assertions passed' as result;
rollback;
