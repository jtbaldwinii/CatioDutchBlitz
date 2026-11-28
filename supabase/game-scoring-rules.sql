-- A null penalty identifies games scored under the original rules.
alter table blitz_v2.games add column blitz_penalty smallint check (blitz_penalty in (1,2));
alter table blitz_v2.scores add column blitz_penalty smallint check (blitz_penalty in (1,2));
alter table blitz_v2.scores alter column points set expression as (
  case when blitz_penalty is null then played - 2 * remaining
       else greatest(0, played - blitz_penalty * remaining)
  end
);

CREATE OR REPLACE FUNCTION public.catio_v2(action text, data jsonb DEFAULT '{}'::jsonb, session_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor_id uuid;
  me blitz_v2.players%rowtype;
  game blitz_v2.games%rowtype;
  player uuid;
  new_game_id uuid;
  person jsonb;
  name text;
  passphrase text;
  code text;
  result jsonb;
  target integer;
  blitz_penalty integer;
begin
  if data is null or jsonb_typeof(data)<>'object' or octet_length(data::text)>8192 then
    raise exception 'Invalid request';
  end if;
  passphrase := data->>'password';
  if action in ('register','profile') and (
    length(trim(coalesce(data->>'name',''))) not between 1 and 40
    or length(coalesce(data->>'email',''))>254 or length(coalesce(data->>'phone',''))>40
  ) then raise exception 'Check the name and contact field lengths'; end if;
  case action
    when 'register' then
      if coalesce(lower(trim(data->>'username')),'') !~ '^[a-z0-9_]{3,24}$' then
        raise exception 'Use 3–24 letters, digits or underscores for your username';
      end if;
      return blitz_v2.register_player(data->>'username',data->>'name',passphrase,data->>'email',data->>'phone');
    when 'login' then
      return blitz_v2.login_player(data->>'username',passphrase);
    when 'recover' then
      if passphrase is null or length(passphrase)<12 or octet_length(passphrase)>72 then
        raise exception 'Use at least 12 characters and at most 72 bytes';
      end if;
      code := lower(trim(data->>'code'));
      if code is null or code !~ '^[0-9a-f]{32}$' then raise exception 'Invalid or expired recovery code'; end if;
      select r.player_id into player
        from blitz_v2.recovery r join blitz_v2.players p on p.id=r.player_id
        where r.code_hash=extensions.digest(code,'sha256') and r.expires_at>now()
          and p.username=lower(trim(data->>'username')) and p.status='approved'
        for update of p;
      if player is null then raise exception 'Invalid or expired recovery code'; end if;
      delete from blitz_v2.recovery where code_hash=extensions.digest(code,'sha256') and expires_at>now();
      if not found then raise exception 'Invalid or expired recovery code'; end if;
      update blitz_v2.players set password_hash=extensions.crypt(passphrase,extensions.gen_salt('bf',12)),
        failed_logins=0,locked_until=null where id=player;
      delete from blitz_v2.sessions where player_id=player;
      return '{}'::jsonb;
    else null;
  end case;
  actor_id := blitz_v2.actor(session_token);
  select * into me from blitz_v2.players where id=actor_id;
  case action
    when 'logout' then
      delete from blitz_v2.sessions where token_hash=extensions.digest(session_token,'sha256');
    when 'profile' then
      perform blitz_v2.profile(session_token,data->>'name',data->>'email',data->>'phone');
    when 'password' then
      perform blitz_v2.change_password(session_token,data->>'old',passphrase);
    when 'approve' then
      perform blitz_v2.approve_player(session_token,(data->>'id')::uuid,data->>'status');
      if data->>'status'='disabled' then
        delete from blitz_v2.recovery where player_id=(data->>'id')::uuid;
      end if;
    when 'issue_code' then
      if not me.site_admin then raise exception 'Site administrator required'; end if;
      select id into player from blitz_v2.players where id=(data->>'id')::uuid and status='approved' for update;
      if player is null then raise exception 'Approved player required'; end if;
      code := encode(extensions.gen_random_bytes(16),'hex');
      insert into blitz_v2.recovery values(extensions.digest(code,'sha256'),player,now()+interval '24 hours')
      on conflict(player_id) do update set code_hash=excluded.code_hash,expires_at=excluded.expires_at;
      return jsonb_build_object('code',code);
    when 'start' then
      target := (data->>'target')::integer;
      if target is null or target not between 1 and 999 or jsonb_typeof(data->'players') is distinct from 'array' then
        raise exception 'Enter a roster and a target between 1 and 999';
      end if;
      if jsonb_array_length(data->'players') not between 2 and 8 then raise exception 'Choose 2–8 players'; end if;
      if coalesce(data->>'blitz_penalty','2') not in ('1','2') then
        raise exception 'Choose a one- or two-point Blitz pile deduction';
      end if;
      blitz_penalty := coalesce((data->>'blitz_penalty')::integer,2);
      insert into blitz_v2.games(host_id,target,blitz_penalty) values(actor_id,target,blitz_penalty) returning id into new_game_id;
      for person in select value from jsonb_array_elements(data->'players') loop
        player := nullif(person->>'id','')::uuid;
        if player is null then
          name := trim(person->>'name');
        else
          select display_name into name from blitz_v2.players where id=player and status='approved';
        end if;
        if coalesce(length(name),0) not between 1 and 40 then raise exception 'Choose approved players or enter guest names'; end if;
        if exists(select 1 from blitz_v2.participants p where p.game_id=new_game_id and
          (p.player_id=player or lower(p.display_name)=lower(name))) then raise exception 'Each player needs a distinct roster name'; end if;
        insert into blitz_v2.participants(game_id,player_id,display_name) values(new_game_id,player,name);
      end loop;
      insert into blitz_v2.rounds(game_id,number) values(new_game_id,1);
    when 'score' then
      return blitz_v2.submit_authenticated(session_token,(data->>'game')::uuid,(data->>'round')::int,
        (data->>'player')::uuid,(data->>'played')::int,(data->>'remaining')::int);
    when 'reopen' then
      select * into game from blitz_v2.games where id=(data->>'game')::uuid for update;
      if not found or (game.host_id<>actor_id and not me.site_admin) then raise exception 'Game administrator required'; end if;
      if game.status='active' then
        if game.current_round<2 or exists(select 1 from blitz_v2.scores s where s.game_id=game.id and s.round_number=game.current_round) then
          raise exception 'The next round already has scores or there is no completed round';
        end if;
        delete from blitz_v2.rounds r where r.game_id=game.id and r.number=game.current_round;
        game.current_round := game.current_round-1;
      elsif game.status<>'completed' then raise exception 'This game cannot be reopened';
      end if;
      update blitz_v2.games set current_round=game.current_round,status='active',ended_at=null where id=game.id;
      update blitz_v2.rounds r set finalized_at=null where r.game_id=game.id and r.number=game.current_round;
    when 'state' then
      select jsonb_build_object(
        'me',jsonb_build_object('id',me.id,'username',me.username,'name',me.display_name,'email',me.email,'phone',me.phone,'admin',me.site_admin),
        'players',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.display_name,'username',p.username,'status',p.status,'admin',p.site_admin) order by p.display_name)
          from blitz_v2.players p where p.status='approved' or me.site_admin),'[]'::jsonb),
        'games',coalesce((select jsonb_agg(to_jsonb(g) || jsonb_build_object(
          'participants',(select jsonb_agg(to_jsonb(p) order by p.display_name) from blitz_v2.participants p where p.game_id=g.id),
          'rounds',(select jsonb_agg(to_jsonb(r) || jsonb_build_object(
            'scores',coalesce((select jsonb_agg(jsonb_build_object('participant_id',s.participant_id,'played',s.played,'remaining',s.remaining,'points',s.points) order by s.participant_id)
              from blitz_v2.scores s where s.game_id=g.id and s.round_number=r.number),'[]'::jsonb)
          ) order by r.number) from blitz_v2.rounds r where r.game_id=g.id)
        ) order by g.started_at desc) from blitz_v2.games g),'[]'::jsonb)
      ) into result;
      return result;
    else raise exception 'Unknown action';
  end case;
  return '{}'::jsonb;
exception when unique_violation then
  raise exception 'There is already an active game';
end
$function$;
CREATE OR REPLACE FUNCTION blitz_v2.submit_score(p_actor uuid, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare g blitz_v2.games%rowtype; a blitz_v2.players%rowtype; m blitz_v2.participants%rowtype; old_score jsonb; new_score jsonb; n integer; submitted integer; top_score integer;
begin
select * into a from blitz_v2.players where id=p_actor and status='approved';
if not found then raise exception 'Approved player required'; end if;
select * into g from blitz_v2.games where id=p_game for update;
if not found or g.status<>'active' or g.current_round is distinct from p_round then raise exception 'Round is no longer active'; end if;
select * into m from blitz_v2.participants where game_id=p_game and id=p_participant;
if not found then raise exception 'Unknown participant'; end if;
if not (g.host_id=p_actor or a.site_admin or m.player_id is not distinct from p_actor) then raise exception 'Not authorized to submit this score'; end if;
if p_played is null or p_remaining is null or p_played not between 0 and 40 or p_remaining not between 0 and 10 then raise exception 'Invalid card counts'; end if;
-- The game row lock serializes submissions, including those from different devices.
if p_remaining=0 and exists (
  select 1 from blitz_v2.scores
  where game_id=p_game and round_number=p_round and remaining=0 and participant_id<>p_participant
) then
  raise exception 'Another player already has a Blitz this round. Only one player can have zero cards left.';
end if;
select to_jsonb(s) into old_score from blitz_v2.scores s where game_id=p_game and round_number=p_round and participant_id=p_participant;
insert into blitz_v2.scores(game_id,round_number,participant_id,submitted_by,played,remaining,blitz_penalty) values(p_game,p_round,p_participant,p_actor,p_played,p_remaining,g.blitz_penalty)
on conflict(game_id,round_number,participant_id) do update set played=excluded.played,remaining=excluded.remaining,blitz_penalty=excluded.blitz_penalty,submitted_by=excluded.submitted_by,updated_at=now() returning to_jsonb(scores) into new_score;
insert into blitz_v2.score_audit(game_id,round_number,participant_id,actor_id,before_value,after_value) values(p_game,p_round,p_participant,p_actor,old_score,new_score);
select count(*) into n from blitz_v2.participants where game_id=p_game;
select count(*) into submitted from blitz_v2.scores where game_id=p_game and round_number=p_round;
if n>=2 and submitted=n and (select count(*) from blitz_v2.scores where game_id=p_game and round_number=p_round and remaining=0)=1 then
update blitz_v2.rounds set finalized_at=now() where game_id=p_game and number=p_round;
select max(total) into top_score from (select sum(points) total from blitz_v2.scores where game_id=p_game group by participant_id) t;
if top_score>=g.target then update blitz_v2.games set status='completed',ended_at=now() where id=p_game;
else update blitz_v2.games set current_round=p_round+1 where id=p_game; insert into blitz_v2.rounds(game_id,number) values(p_game,p_round+1); end if;
end if;
return jsonb_build_object('submitted',submitted,'participants',n,'round_finalized',n>=2 and submitted=n and exists(select 1 from blitz_v2.rounds where game_id=p_game and number=p_round and finalized_at is not null));
end $function$;
