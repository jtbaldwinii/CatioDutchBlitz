-- Fit existing administrator sessions into the same eight-hour maximum.
update blitz_v2.sessions s set expires_at=s.expires_at-interval '29 days 16 hours'
from blitz_v2.players p where p.id=s.player_id and p.site_admin and s.expires_at>now();

CREATE OR REPLACE FUNCTION blitz_v2.login_player(p_username text, p_password text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare a blitz_v2.players%rowtype; t text;
begin
select * into a from blitz_v2.players where username=lower(trim(p_username)) for update;
if not found then return jsonb_build_object('error','Invalid login'); end if;
if a.locked_until>now() then return jsonb_build_object('error','Try again later'); end if;
if p_password is null or octet_length(p_password)>72 or a.password_hash is null or extensions.crypt(p_password,a.password_hash) is distinct from a.password_hash then
update blitz_v2.players set failed_logins=case when failed_logins>=4 then 0 else failed_logins+1 end,locked_until=case when failed_logins>=4 then now()+interval '5 minutes' else null end where id=a.id;
return jsonb_build_object('error','Invalid login'); end if;
if a.status<>'approved' then return jsonb_build_object('error','Account not approved'); end if;
update blitz_v2.players set failed_logins=0,locked_until=null where id=a.id;
delete from blitz_v2.sessions where player_id=a.id and expires_at<=now();
t:=encode(extensions.gen_random_bytes(32),'hex');
insert into blitz_v2.sessions values(extensions.digest(t,'sha256'),a.id,now()+case when a.site_admin then interval '8 hours' else interval '30 days' end);
return jsonb_build_object('token',t,'id',a.id,'name',a.display_name,'site_admin',a.site_admin);
end $function$;

create function blitz_v2.verify_passphrase(p_actor uuid, p_passphrase text)
returns boolean language plpgsql set search_path='' as $$
declare confirmation jsonb;
begin
  if p_passphrase is null or length(p_passphrase)=0 or octet_length(p_passphrase)>72 then return false; end if;
  select blitz_v2.login_player(username,p_passphrase) into confirmation
  from blitz_v2.players where id=p_actor and status='approved';
  if confirmation->>'token' is null then return false; end if;
  delete from blitz_v2.sessions where token_hash=extensions.digest(confirmation->>'token','sha256');
  return true;
end
$$;
revoke execute on function blitz_v2.verify_passphrase(uuid,text) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION blitz_v2.change_password(p_token text, p_old text, p_new text)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare a uuid:=blitz_v2.actor(p_token); begin
if p_new is null or char_length(p_new)<12 or octet_length(p_new)>72 then raise exception 'Invalid new passphrase length'; end if;
if p_old is null or octet_length(p_old)>72 then raise exception 'Invalid current passphrase'; end if;
update blitz_v2.players set password_hash=extensions.crypt(p_new,extensions.gen_salt('bf',12)) where id=a and password_hash=extensions.crypt(p_old,password_hash);
if not found then raise exception 'Invalid current passphrase'; end if;
delete from blitz_v2.sessions where player_id=a;
delete from blitz_v2.recovery where player_id=a;
end $function$;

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
  invite_hash bytea;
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
      code := lower(trim(data->>'invite'));
      if code is null or code !~ '^[0-9a-f]{32}$' then raise exception 'Enter a valid invitation code'; end if;
      select i.code_hash into invite_hash from blitz_v2.invitations i
        where i.code_hash=extensions.digest(code,'sha256') and (i.reusable or i.redeemed_at is null)
          and i.expires_at>clock_timestamp() for update;
      if invite_hash is null then raise exception 'Invitation code is invalid, expired, or already used'; end if;
      result := blitz_v2.register_player(data->>'username',data->>'name',passphrase,data->>'email',data->>'phone');
      if result->>'status'='pending' then
        update blitz_v2.players set status='approved'
          where username=lower(trim(data->>'username')) and status='pending';
        if not found then raise exception 'Could not activate the invited account'; end if;
        update blitz_v2.invitations set redeemed_at=coalesce(redeemed_at,clock_timestamp()) where code_hash=invite_hash;
        return jsonb_build_object('status','approved');
      end if;
      return result;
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
  if action in ('approve','issue_invite','issue_code') then
    if not me.site_admin then raise exception 'Site administrator required'; end if;
    if not blitz_v2.verify_passphrase(actor_id,passphrase) then
      return jsonb_build_object('error','Passphrase verification failed. Check your passphrase or try again later.');
    end if;
  end if;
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
    when 'issue_invite' then
      if not me.site_admin then raise exception 'Site administrator required'; end if;
      code := encode(extensions.gen_random_bytes(16),'hex');
      insert into blitz_v2.invitations(code_hash,issued_by,expires_at,reusable)
        values(extensions.digest(code,'sha256'),actor_id,clock_timestamp()+interval '4 hours',true);
      return jsonb_build_object('code',code);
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

CREATE OR REPLACE FUNCTION public.catio_delete_game(data jsonb, session_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  if not blitz_v2.verify_passphrase(actor,data->>'password') then
    return jsonb_build_object('error','Passphrase verification failed. Check your passphrase or try again later.');
  end if;

  delete from blitz_v2.score_audit where game_id=game.id;
  delete from blitz_v2.scores where game_id=game.id;
  delete from blitz_v2.rounds where game_id=game.id;
  delete from blitz_v2.participants where game_id=game.id;
  delete from blitz_v2.games where id=game.id;
  return '{}'::jsonb;
end
$function$;
