alter table blitz_v2.invitations add column reusable boolean not null default false;

-- Existing invitations were issued with a 24-hour lifetime. Shorten their validity
-- without widening the permissions of codes that have already been shared.
update blitz_v2.invitations
set expires_at=expires_at-interval '20 hours'
where redeemed_at is null and expires_at>clock_timestamp();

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
