-- Catio application schema only, captured December 1, 2026 after game readiness.
-- No table data, credentials, Vault, cron jobs, or Edge Function configuration.
--
-- PostgreSQL database dump
--


-- Dumped from database version 17.12
-- Dumped by pg_dump version 17.12 (Postgres.app)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: blitz_private; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA blitz_private;


--
-- Name: blitz_v2; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA blitz_v2;


--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: active_game_roster(text, uuid); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.active_game_roster(kind text, game uuid) RETURNS TABLE(host_id uuid, player_id uuid)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select g.host_id,p.player_id from blitz_v2.games g
    join blitz_v2.participants p on p.game_id=g.id
    where kind='blitz' and g.id=game and g.status='active'
  union all
  select g.host_id,(p->>'account_id')::uuid from blitz_v2.farkle_games g
    cross join lateral jsonb_array_elements(g.board->'players') p
    where kind='farkle' and g.id=game and g.status='active' and g.deleted_at is null;
$$;


--
-- Name: actor(text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.actor(p_token text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare a uuid; begin
if p_token is null or length(p_token)<>64 then raise exception 'Sign in required'; end if;
select s.player_id into a from blitz_v2.sessions s join blitz_v2.players p on p.id=s.player_id where s.token_hash=extensions.digest(p_token,'sha256') and s.expires_at>now() and p.status='approved';
if a is null then raise exception 'Sign in required'; end if; return a; end $$;


--
-- Name: allow_login_attempt(); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.allow_login_attempt() RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  request_ip inet;
  bucket_digest bytea;
  checked_at timestamptz := clock_timestamp();
begin
  -- Supabase's hosted edge supplies this header. Never use forwarded-for values.
  begin
    request_ip := nullif(current_setting('request.headers',true),'')::jsonb->>'cf-connecting-ip';
  exception when invalid_text_representation then
    request_ip := null;
  end;
  if family(request_ip)=6 then
    request_ip := network(set_masklen(request_ip,64))::inet;
  end if;
  bucket_digest := extensions.digest(coalesce(host(request_ip),'unknown'),'sha256');
  if not pg_try_advisory_xact_lock(hashtextextended('catio-login:'||encode(bucket_digest,'hex'),0)) then
    return false;
  end if;
  delete from blitz_v2.login_attempts l where l.attempted_at<=checked_at-interval '1 minute';
  if (select count(*) from blitz_v2.login_attempts l where l.source_key=bucket_digest
      and l.attempted_at>checked_at-interval '1 minute')>=20 then
    return false;
  end if;
  insert into blitz_v2.login_attempts values(checked_at,bucket_digest);
  return true;
end
$$;


--
-- Name: approve_player(text, uuid, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.approve_player(p_token text, p_player uuid, p_status text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare a uuid:=blitz_v2.actor(p_token); begin
if not exists(select 1 from blitz_v2.players where id=a and site_admin) then raise exception 'Site administrator required'; end if;
if p_status not in ('approved','disabled') or p_status is null or p_player=a then raise exception 'Invalid account change'; end if;
update blitz_v2.players set status=p_status where id=p_player and not site_admin;
if not found then raise exception 'Account not eligible'; end if;
if p_status='disabled' then delete from blitz_v2.sessions where player_id=p_player; end if; end $$;


--
-- Name: change_password(text, text, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.change_password(p_token text, p_old text, p_new text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare a uuid:=blitz_v2.actor(p_token); begin
if p_new is null or char_length(p_new)<12 or octet_length(p_new)>72 then raise exception 'Invalid new passphrase length'; end if;
if p_old is null or octet_length(p_old)>72 then raise exception 'Invalid current passphrase'; end if;
update blitz_v2.players set password_hash=extensions.crypt(p_new,extensions.gen_salt('bf',12)) where id=a and password_hash=extensions.crypt(p_old,password_hash);
if not found then raise exception 'Invalid current passphrase'; end if;
delete from blitz_v2.sessions where player_id=a;
delete from blitz_v2.recovery where player_id=a;
end $$;


--
-- Name: clear_finished_game_presence(); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.clear_finished_game_presence() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if tg_op='DELETE' or new.status<>'active' or
     (tg_argv[0]='farkle' and to_jsonb(new)->>'deleted_at' is not null) then
    delete from blitz_v2.game_presence where game_type=tg_argv[0] and game_id=old.id;
    update blitz_v2.game_ready_announcements set pending=false
      where game_type=tg_argv[0] and game_id=old.id and pending;
    if tg_op='DELETE' then
      delete from blitz_v2.game_ready_announcements where game_type=tg_argv[0] and game_id=old.id;
    end if;
  end if;
  return null;
end;
$$;


--
-- Name: farkle_dice_points(integer[]); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.farkle_dice_points(dice integer[]) RETURNS integer
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO ''
    AS $$
declare
  counts integer[] := array[0,0,0,0,0,0];
  face integer;
  n integer;
  singles integer;
  score integer := 0;
  face_score integer;
  special integer;
begin
  if cardinality(dice) not between 1 and 6 then return null; end if;
  foreach face in array dice loop
    if face is null or face not between 1 and 6 then return null; end if;
    counts[face] := counts[face]+1;
  end loop;
  if cardinality(dice)=6 then
    special := case
      when counts=array[1,1,1,1,1,1] then 1500
      when (select count(*) from unnest(counts) c where c=2)=3 then 1500
      when 4=any(counts) and 2=any(counts) then 1500
      when (select count(*) from unnest(counts) c where c=3)=2 then 2500
    end;
  end if;
  for face in 1..6 loop
    n := counts[face];
    if n=0 then continue; end if;
    singles := case face when 1 then 100 when 5 then 50 else 0 end;
    if singles=0 and n<3 then return special; end if;
    face_score := case n when 3 then case when face=1 then n*singles else face*100 end when 4 then 1000 when 5 then 2000 when 6 then 3000 else n*singles end;
    score := score+face_score;
  end loop;
  return greatest(score,special);
end
$$;


--
-- Name: farkle_roll_dice(integer); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.farkle_roll_dice(amount integer) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  dice integer[] := '{}';
  sample integer;
begin
  if amount not between 1 and 6 or amount is null then raise exception 'Invalid dice count'; end if;
  while cardinality(dice)<amount loop
    sample := get_byte(extensions.gen_random_bytes(1),0);
    if sample<252 then dice := array_append(dice,1+sample%6); end if;
  end loop;
  return to_jsonb(dice);
end
$$;


--
-- Name: login_player(text, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.login_player(p_username text, p_password text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare a blitz_v2.players%rowtype; t text; failures integer;
begin
if not blitz_v2.allow_login_attempt() then
  return jsonb_build_object('error','Too many sign-in attempts. Try again shortly.');
end if;
begin
  select * into a from blitz_v2.players where username=lower(trim(p_username)) for update nowait;
exception when lock_not_available then
  return jsonb_build_object('error','Invalid login');
end;
if not found then return jsonb_build_object('error','Invalid login'); end if;
if a.locked_until>clock_timestamp() then return jsonb_build_object('error','Invalid login'); end if;
if p_password is null or octet_length(p_password)>72 or a.password_hash is null or extensions.crypt(p_password,a.password_hash) is distinct from a.password_hash then
failures:=least(a.failed_logins+1,8);
update blitz_v2.players set failed_logins=failures,
  locked_until=case when failures>=5 then clock_timestamp()+make_interval(secs=>15*(1 << (failures-5))) else null end
where id=a.id;
return jsonb_build_object('error','Invalid login'); end if;
if a.status<>'approved' then return jsonb_build_object('error','Account not approved'); end if;
update blitz_v2.players set failed_logins=0,locked_until=null where id=a.id;
delete from blitz_v2.sessions where player_id=a.id and expires_at<=now();
t:=encode(extensions.gen_random_bytes(32),'hex');
insert into blitz_v2.sessions values(extensions.digest(t,'sha256'),a.id,now()+case when a.site_admin then interval '8 hours' else interval '30 days' end);
return jsonb_build_object('token',t,'id',a.id,'name',a.display_name,'site_admin',a.site_admin);
end $$;


--
-- Name: profile(text, text, text, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.profile(p_token text, p_name text, p_email text, p_phone text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin update blitz_v2.players set display_name=trim(p_name),email=nullif(trim(p_email),''),phone=nullif(trim(p_phone),'') where id=blitz_v2.actor(p_token); end $$;


--
-- Name: queue_farkle_turn_push(); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.queue_farkle_turn_push() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  next_player uuid;
begin
  if new.status <> 'active' or new.deleted_at is not null then
    delete from blitz_v2.turn_push_events where game_id=new.id;
  elsif new.board->'current' is distinct from old.board->'current' then
    delete from blitz_v2.turn_push_events where game_id=new.id;
    next_player := (new.board->'players'->((new.board->>'current')::integer)->>'account_id')::uuid;
    if next_player is not null then
      insert into blitz_v2.turn_push_events values(new.id,next_player,new.version,now()+interval '2 minutes');
    end if;
  end if;
  return new;
end;
$$;


--
-- Name: register_player(text, text, text, text, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.register_player(p_username text, p_name text, p_password text, p_email text DEFAULT NULL::text, p_phone text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
if p_password is null or char_length(p_password)<12 or octet_length(p_password)>72 then raise exception 'Passphrase must be at least 12 characters and at most 72 bytes'; end if;
insert into blitz_v2.players(username,display_name,password_hash,email,phone) values(lower(trim(p_username)),trim(p_name),extensions.crypt(p_password,extensions.gen_salt('bf',12)),nullif(trim(p_email),''),nullif(trim(p_phone),''));
return jsonb_build_object('status','pending');
exception when unique_violation then return jsonb_build_object('error','Username unavailable');
end $$;


--
-- Name: submit_authenticated(text, uuid, integer, uuid, integer, integer); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.submit_authenticated(p_token text, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer) RETURNS jsonb
    LANGUAGE sql
    SET search_path TO ''
    AS $$ select blitz_v2.submit_score(blitz_v2.actor(p_token),p_game,p_round,p_participant,p_played,p_remaining) $$;


--
-- Name: submit_score(uuid, uuid, integer, uuid, integer, integer); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.submit_score(p_actor uuid, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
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
end $$;


--
-- Name: verify_passphrase(uuid, text); Type: FUNCTION; Schema: blitz_v2; Owner: -
--

CREATE FUNCTION blitz_v2.verify_passphrase(p_actor uuid, p_passphrase text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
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


--
-- Name: blitz_read(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.blitz_read() RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select jsonb_build_object('version',version,'data',data) from blitz_private.state where id=1;
$$;


--
-- Name: blitz_write(text, bigint, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.blitz_write(p_pin text, p_version bigint, p_data jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare s blitz_private.secret%rowtype; current_state blitz_private.state%rowtype;
begin
 select * into s from blitz_private.secret where id=1 for update;
 if s.blocked_until > now() then return jsonb_build_object('error','Temporarily locked after failed attempts'); end if;
 if p_pin is null or octet_length(p_pin)>72 or extensions.crypt(p_pin,s.hash) is distinct from s.hash then
 update blitz_private.secret set failures=case when failures>=4 then 0 else failures+1 end, blocked_until=case when failures>=4 then now()+interval '5 minutes' else null end where id=1;
 return jsonb_build_object('error','Incorrect passphrase');
 end if;
 update blitz_private.secret set failures=0,blocked_until=null where id=1;
 select * into current_state from blitz_private.state where id=1 for update;
 if p_version is distinct from current_state.version then return jsonb_build_object('error','Scores changed on another device. Refresh and retry'); end if;
 if p_data is null or octet_length(p_data::text)>2000000 or jsonb_typeof(p_data) is distinct from 'object' or jsonb_typeof(p_data->'players') is distinct from 'array' or jsonb_typeof(p_data->'games') is distinct from 'array' or not (p_data ? 'active') then return jsonb_build_object('error','Invalid score data'); end if;
 insert into blitz_private.audit(version,previous_data) values(current_state.version,current_state.data);
 update blitz_private.state set version=version+1,data=p_data where id=1;
 return public.blitz_read();
end; $$;


--
-- Name: catio_claim_game_ready(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_claim_game_ready() RETURNS TABLE(game_type text, game_id uuid, endpoint text, p256dh text, auth_key text)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
  with candidates as (
    select a.game_type,a.game_id from blitz_v2.game_ready_announcements a
    where a.pending order by a.sent_at limit 20 for update skip locked
  ), claimed as (
    update blitz_v2.game_ready_announcements a set pending=false from candidates c
    where a.game_type=c.game_type and a.game_id=c.game_id returning a.*
  )
  select distinct a.game_type,a.game_id,s.endpoint,s.p256dh,s.auth_key
  from claimed a
  cross join lateral blitz_v2.active_game_roster(a.game_type,a.game_id) r
  join blitz_v2.players p on p.id=r.player_id and p.status='approved' and p.id<>r.host_id
  join blitz_v2.sessions t on t.player_id=p.id and t.expires_at>now()
  join blitz_v2.turn_push_subscriptions s on s.token_hash=t.token_hash
  where a.sent_at>now()-interval '2 minutes';
$$;


--
-- Name: catio_claim_turn_push(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_claim_turn_push() RETURNS TABLE(game_id uuid, version integer, endpoint text, p256dh text, auth_key text)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
  with candidates as (
    select e.game_id from blitz_v2.turn_push_events e
    order by e.expires_at limit 20 for update skip locked
  ), removed as (
    delete from blitz_v2.turn_push_events e using candidates c
    where e.game_id=c.game_id returning e.*
  )
  select e.game_id,e.version,s.endpoint,s.p256dh,s.auth_key
  from removed e
  join blitz_v2.farkle_games g on g.id=e.game_id
  join blitz_v2.players p on p.id=e.player_id and p.status='approved'
  join blitz_v2.sessions a on a.player_id=p.id and a.expires_at>now()
  join blitz_v2.turn_push_subscriptions s on s.token_hash=a.token_hash
  where e.expires_at>now() and g.status='active' and g.deleted_at is null
    and g.board->'players'->((g.board->>'current')::integer)->>'account_id'=p.id::text;
$$;


--
-- Name: catio_claim_turn_push_tests(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_claim_turn_push_tests() RETURNS TABLE(endpoint text, p256dh text, auth_key text)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
  with candidates as (
    select t.endpoint from blitz_v2.turn_push_tests t
    where t.pending order by t.requested_at limit 20 for update skip locked
  ), claimed as (
    update blitz_v2.turn_push_tests t set pending=false
    from candidates c where t.endpoint=c.endpoint returning t.*
  )
  select s.endpoint,s.p256dh,s.auth_key
  from claimed t
  join blitz_v2.turn_push_subscriptions s
    on s.endpoint=t.endpoint and s.token_hash=t.token_hash
  join blitz_v2.sessions a on a.token_hash=s.token_hash and a.expires_at>now()
  join blitz_v2.players p on p.id=a.player_id and p.status='approved'
  where t.requested_at>now()-interval '1 minute';
$$;


--
-- Name: catio_delete_game(jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_delete_game(data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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
$$;


--
-- Name: catio_end_game(text, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_end_game(action text, data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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


--
-- Name: catio_farkle(text, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_farkle(action text, data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  actor uuid := blitz_v2.actor(session_token);
  game blitz_v2.farkle_games%rowtype;
  is_host boolean;
  next_board jsonb;
  roster jsonb := '[]'::jsonb;
  person jsonb;
  member_id uuid;
  name text;
  pos integer := 0;
  current_pos integer;
  queue jsonb;
  phase text;
  rolls jsonb;
  points integer;
  subtotal integer;
  hot boolean;
  banked integer;
  leaders jsonb;
  top integer;
  new_status text;
  mode text;
  faces jsonb;
  chosen integer[];
  positions integer[];
  dice_left integer;
  bust_faces jsonb;
  acknowledging boolean := action is not distinct from 'farkle_ack_bust';
begin
  if data is null or jsonb_typeof(data)<>'object' or octet_length(data::text)>8192 then
    raise exception 'Invalid request';
  end if;
  if action='farkle_start' then
    mode := coalesce(data->>'mode','physical');
    if mode not in ('physical','virtual') then raise exception 'Choose physical or virtual dice'; end if;
    if jsonb_typeof(data->'players') is distinct from 'array' then raise exception 'Choose 2–8 players'; end if;
    if jsonb_array_length(data->'players') not between 2 and 8 then raise exception 'Choose 2–8 players'; end if;
    for person in select value from jsonb_array_elements(data->'players') loop
      member_id := nullif(person->>'id','')::uuid;
      if member_id is null then
        name := trim(person->>'name');
      else
        select display_name into name from blitz_v2.players where id=member_id and status='approved';
      end if;
      if coalesce(length(name),0) not between 1 and 40 then
        raise exception 'Choose approved players or enter a guest name';
      end if;
      if exists(select 1 from jsonb_array_elements(roster) r where lower(r->>'name')=lower(name)
        or r->>'account_id'=member_id::text) then raise exception 'Use a distinct name for every player'; end if;
      roster := roster || jsonb_build_array(jsonb_build_object('pos',pos,'account_id',member_id,
        'name',name,'score',0,'opened',false));
      pos := pos+1;
    end loop;
    insert into blitz_v2.farkle_games(host_id,board) values(actor,jsonb_build_object(
      'mode',mode,'players',roster,'current',0,'phase','normal','queue','[]'::jsonb,'rolls','[]'::jsonb,'turns','[]'::jsonb));
    return '{}'::jsonb;
  end if;
  select * into game from blitz_v2.farkle_games where id=(data->>'game')::uuid and deleted_at is null for update;
  if not found then raise exception 'Game is unavailable'; end if;
  if game.version is distinct from (data->>'version')::integer then raise exception 'The game changed. Refresh and try again'; end if;
  is_host := game.host_id=actor or exists(select 1 from blitz_v2.players where id=actor and site_admin and status='approved');
  mode := coalesce(game.board->>'mode','physical');
  if action='farkle_undo' then
    if mode='virtual' then raise exception 'Virtual dice actions cannot be undone'; end if;
    if not is_host then raise exception 'Only the host can undo a Farkle action'; end if;
    if game.previous is null or game.status='cancelled' then raise exception 'There is no action to undo'; end if;
    update blitz_v2.farkle_games set board=game.previous,previous=null,status='active',ended_at=null,version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;
  if action='farkle_delete' then
    if not is_host then raise exception 'Only the host or a site administrator can delete this game'; end if;
    if game.status<>'completed' then raise exception 'Only completed games can be deleted from history'; end if;
    if not blitz_v2.verify_passphrase(actor,data->>'password') then
      return jsonb_build_object('error','Passphrase verification failed. Check your passphrase or try again later.');
    end if;
    update blitz_v2.farkle_games set deleted_at=now(),deleted_by=actor,version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;
  if game.status<>'active' then raise exception 'This game has already ended'; end if;
  if action='farkle_finish' then
    if not is_host then raise exception 'Only the host or a site administrator can finish this game early'; end if;
    select max((r->>'score')::integer) into top from jsonb_array_elements(game.board->'players') r;
    if coalesce(top,0)=0 then raise exception 'Bank points before finishing this game early'; end if;
    select jsonb_agg((r->>'pos')::integer order by (r->>'pos')::integer) into leaders
      from jsonb_array_elements(game.board->'players') r where (r->>'score')::integer=top;
    next_board := (game.board-'dice'-'pending_bust') || jsonb_build_object(
      'rolls','[]'::jsonb,'queue','[]'::jsonb,'winners',leaders,'winner',(leaders->>0)::integer,'finished_early',true);
    update blitz_v2.farkle_games set board=next_board,previous=game.board,
      status='completed',ended_at=now(),version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;
  if action='farkle_cancel' then
    if not is_host then raise exception 'Only the host or a site administrator can cancel this game'; end if;
    if not blitz_v2.verify_passphrase(actor,data->>'password') then
      return jsonb_build_object('error','Passphrase verification failed. Check your passphrase or try again later.');
    end if;
    update blitz_v2.farkle_games set status='cancelled',ended_at=now(),version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;


  next_board := game.board;
  roster := next_board->'players';
  current_pos := (next_board->>'current')::integer;
  person := roster->current_pos;
  if not is_host and person->>'account_id' is distinct from actor::text then
    raise exception 'Only the active player or the host can record this turn';
  end if;
  rolls := next_board->'rolls';
  if next_board ? 'pending_bust' then
    if not acknowledging then raise exception 'Acknowledge the Farkle before continuing'; end if;
    bust_faces := nullif(next_board->'pending_bust'->'faces','null'::jsonb);
    next_board := next_board-'pending_bust';
    action := 'farkle_bust';
  else
    if acknowledging then raise exception 'There is no Farkle to acknowledge'; end if;
    if mode='virtual' then
      faces := next_board->'dice';
      if action='farkle_virtual_roll' then
        if faces is not null then raise exception 'Choose which dice to keep first'; end if;
        dice_left := 6;
      elsif action='farkle_virtual_bust' then
        if faces is null then raise exception 'Roll the dice before calling Farkle'; end if;
        bust_faces := faces;
        action := 'farkle_bust';
      elsif action in ('farkle_virtual_continue','farkle_virtual_bank') then
        if faces is null or jsonb_typeof(data->'kept') is distinct from 'array' then
          raise exception 'Roll the dice and select scoring dice first';
        end if;
        if jsonb_array_length(data->'kept') not between 1 and jsonb_array_length(faces)
          or exists(select 1 from jsonb_array_elements_text(data->'kept') x where x is null or x !~ '^[0-5]$') then
          raise exception 'Choose which scoring dice to keep';
        end if;
        select array_agg(x::integer order by tap_order) into positions
        from jsonb_array_elements_text(data->'kept') with ordinality as kept(x,tap_order);
        if (select count(distinct x) from unnest(positions) x)<>cardinality(positions)
          or (select max(x) from unnest(positions) x)>=jsonb_array_length(faces) then
          raise exception 'Choose valid dice from this roll';
        end if;
        select array_agg((faces->>x)::integer order by x) into chosen from unnest(positions) x;
        points := blitz_v2.farkle_dice_points(chosen);
        if points is null or points=0 then raise exception 'Every selected die must contribute to the score'; end if;
        dice_left := jsonb_array_length(faces)-cardinality(chosen);
        hot := dice_left=0;
        rolls := rolls || jsonb_build_array(jsonb_build_object('points',points,'hot',hot,'faces',faces,'kept',positions));
        if action='farkle_virtual_bank' then
          action := 'farkle_bank';
        elsif jsonb_array_length(rolls)>=250 then
          raise exception 'Bank before recording another roll';
        end if;
      else raise exception 'Use the virtual dice controls for this game';
      end if;
      next_board := next_board-'dice';
      if action not in ('farkle_bank','farkle_bust') then
        faces := blitz_v2.farkle_roll_dice(case when dice_left=0 then 6 else dice_left end);
        next_board := next_board || jsonb_build_object('dice',faces);
        action := 'farkle_roll';
      end if;
    else
      if action not in ('farkle_roll','farkle_bank','farkle_bust') or action is null then raise exception 'Unknown action'; end if;
      if action in ('farkle_roll','farkle_bank') then
        points := nullif(data->>'points','')::integer;
        hot := coalesce((data->>'hot')::boolean,false);
        if points is null and (action='farkle_roll' or hot) then raise exception 'Enter points from this roll'; end if;
        if points is not null then
          if points not between 50 and 10000 or points % 50<>0 then
            raise exception 'Enter 50–10,000 points in increments of 50';
          end if;
          if jsonb_array_length(rolls)>=250 then raise exception 'Bank or Farkle before recording another roll'; end if;
          rolls := rolls || jsonb_build_array(jsonb_build_object('points',points,'hot',hot));
        end if;
      end if;
    end if;
  end if;
  if action='farkle_roll' then
    next_board := jsonb_set(next_board,'{rolls}',rolls);
  else
    select coalesce(sum((r->>'points')::integer),0) into subtotal from jsonb_array_elements(rolls) r;
    banked := 0;
    if action='farkle_bank' then
      if subtotal=0 then raise exception 'Record points before banking'; end if;
      if not (person->>'opened')::boolean and subtotal<500 then raise exception 'Bank at least 500 points to get on the board'; end if;
      banked := subtotal;
      person := person || jsonb_build_object('score',(person->>'score')::integer+banked,'opened',true);
      roster := jsonb_set(roster,array[current_pos::text],person);
    else
      rolls := rolls || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('points',0,'hot',false,'farkle',true,'faces',bust_faces)));
    end if;
    next_board := next_board || jsonb_build_object('players',roster,'rolls','[]'::jsonb,'turns',
      (next_board->'turns') || jsonb_build_array(jsonb_build_object('player',current_pos,'rolls',rolls,
        'banked',banked,'forfeited',subtotal-banked,'farkle',action='farkle_bust')));

    phase := next_board->>'phase';
    queue := next_board->'queue';
    if phase='normal' then
      if (person->>'score')::integer>=10000 then
        phase := 'final';
        select jsonb_agg((current_pos+i)%jsonb_array_length(roster) order by i) into queue
          from generate_series(1,jsonb_array_length(roster)-1) i;
      else
        current_pos := (current_pos+1)%jsonb_array_length(roster);
      end if;
    else
      queue := queue-0;
      if queue='[]'::jsonb then
        select max((r->>'score')::integer) into top from jsonb_array_elements(roster) r;
        select jsonb_agg((r->>'pos')::integer order by (r->>'pos')::integer) into leaders
          from jsonb_array_elements(roster) r where (r->>'score')::integer=top;
        if jsonb_array_length(leaders)=1 then
          new_status := 'completed';
          next_board := next_board || jsonb_build_object('winner',(leaders->>0)::integer);
        else
          phase := 'tie';
          queue := leaders;
        end if;
      end if;
    end if;
    if queue<>'[]'::jsonb then current_pos := (queue->>0)::integer; end if;
    next_board := next_board || jsonb_build_object('current',current_pos,'phase',phase,'queue',queue);
  end if;
  update blitz_v2.farkle_games set board=next_board,previous=case when acknowledging then game.previous else game.board end,
    status=coalesce(new_status,'active'),ended_at=case when new_status='completed' then now() end,
    version=version+1 where id=game.id;
  return '{}'::jsonb;
exception when unique_violation then
  raise exception 'A Farkle game is already active';
end
$_$;


--
-- Name: catio_game_presence(text, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_game_presence(action text, data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  player uuid := blitz_v2.actor(session_token);
  kind text := data->>'kind';
  game uuid := (data->>'game')::uuid;
  host uuid;
  roster uuid[];
  joined boolean;
  announced timestamptz;
begin
  if player is null then return jsonb_build_object('available',false); end if;
  if action='lobby' then
    insert into blitz_v2.room_presence values(player,now()) on conflict(player_id) do update
      set seen_at=excluded.seen_at where room_presence.seen_at<now()-interval '8 seconds';
    return jsonb_build_object('available',true);
  end if;
  if kind='blitz' then
    perform 1 from blitz_v2.games where id=game and status='active' for share;
  elsif kind='farkle' then
    perform 1 from blitz_v2.farkle_games where id=game and status='active' and deleted_at is null for share;
  end if;
  select min(r.host_id::text)::uuid,array_agg(r.player_id) filter(where r.player_id is not null)
    into host,roster from blitz_v2.active_game_roster(kind,game) r;
  if player is null or host is null then return jsonb_build_object('available',false); end if;
  joined := coalesce(player=any(roster),false);
  if player<>host and not joined then return jsonb_build_object('available',false); end if;

  if action='announce' then
    if player<>host then raise exception 'Only the game host can notify players'; end if;
    insert into blitz_v2.game_ready_announcements(game_type,game_id) values(kind,game)
      on conflict do nothing;
  elsif action='heartbeat' or action='ready' then
    insert into blitz_v2.room_presence values(player,now()) on conflict(player_id) do update
      set seen_at=excluded.seen_at where room_presence.seen_at<now()-interval '8 seconds';
    if joined then
      insert into blitz_v2.game_presence(game_type,game_id,player_id,seen_at,ready)
        values(kind,game,player,now(),action='ready' and coalesce((data->>'ready')::boolean,false))
        on conflict(game_type,game_id,player_id) do update
        set seen_at=excluded.seen_at,
            ready=case when action='ready' then excluded.ready else game_presence.ready end
        where action='ready' or game_presence.seen_at<now()-interval '8 seconds';
    end if;
  else
    raise exception 'Unknown readiness action';
  end if;

  select a.sent_at into announced from blitz_v2.game_ready_announcements a
    where a.game_type=kind and a.game_id=game;
  return jsonb_build_object('available',true,'announced',announced,'can_announce',player=host,
    'joined',joined,'players',coalesce((
      select jsonb_object_agg(member.id,jsonb_build_object(
        'status',case when p.seen_at>now()-interval '45 seconds' then 'present'
                      when online.seen_at>now()-interval '45 seconds' then 'elsewhere'
                      when p.seen_at is not null then 'away' else 'not_joined' end,
        'ready',coalesce(p.ready and p.seen_at>now()-interval '45 seconds',false)))
      from unnest(roster) member(id)
      left join blitz_v2.game_presence p on p.player_id=member.id and p.game_type=kind and p.game_id=game
      left join blitz_v2.room_presence online on online.player_id=member.id
    ),'{}'::jsonb));
end;
$$;


--
-- Name: catio_profile_photo(jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_profile_photo(data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  actor uuid := blitz_v2.actor(session_token);
  photo text := data->>'photo';
begin
  if data is null or not (data ? 'photo') then raise exception 'Choose a photo'; end if;
  if photo is not null and (
    length(photo)>22000 or photo !~ '^/9j/[A-Za-z0-9+/]+={0,2}$'
  ) then raise exception 'Choose a valid profile photo under 16 KB after resizing'; end if;
  update blitz_v2.players set profile_photo=photo where id=actor;
  return '{}'::jsonb;
end
$_$;


--
-- Name: catio_remembered_login(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_remembered_login(data jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  login_result jsonb;
  deadline timestamptz;
begin
  -- Use the established sign-in path, including rate limits and account rules.
  login_result := public.catio_v2('login',data,null);
  if login_result->>'token' is null then
    return login_result;
  end if;

  -- Keep stricter limits, including the existing eight-hour administrator limit.
  update blitz_v2.sessions
  set expires_at=least(expires_at,now()+interval '7 days')
  where token_hash=extensions.digest(login_result->>'token','sha256')
  returning expires_at into deadline;
  if not found then raise exception 'Sign-in session could not be remembered'; end if;

  return login_result || jsonb_build_object('remembered_until',deadline);
end;
$$;


--
-- Name: catio_remove_turn_push(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_remove_turn_push(push_endpoint text, push_key text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
  delete from blitz_v2.turn_push_subscriptions where endpoint=push_endpoint and p256dh=push_key;
$$;


--
-- Name: catio_room_state(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_room_state(session_token text) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
select public.catio_state_with_profile(session_token) || jsonb_build_object('farkle_games',coalesce((
  select jsonb_agg((to_jsonb(g)-'previous'-'deleted_at'-'deleted_by') || jsonb_build_object('can_undo', g.previous is not null and g.board->>'mode' is distinct from 'virtual') order by started_at desc)
  from blitz_v2.farkle_games g where status<>'cancelled' and deleted_at is null
),'[]'::jsonb))
$$;


--
-- Name: catio_set_deck(jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_set_deck(data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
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
  if (color is not null or symbol is not null) and not exists (
    select 1 from (values
      ('green','red','carriage'), ('green','green','pump'), ('green','blue','plow'), ('green','yellow','pail'),
      ('blue','red','plow'), ('blue','green','pail'), ('blue','blue','pump'), ('blue','yellow','carriage'),
      ('purple','orange','hat'), ('purple','navy','wheelbarrow'), ('purple','pink','watering_can'), ('purple','purple','butter_churn')
    ) as deck(pack, deck_color, deck_symbol)
    where deck.pack=any(game.deck_packs) and deck.deck_color=color and deck.deck_symbol=symbol
  ) then raise exception 'Choose a deck from the packs selected for this game'; end if;
  update blitz_v2.participants set deck_color=color, deck_symbol=symbol where id=member.id;
  return '{}'::jsonb;
end
$$;


--
-- Name: catio_start_with_decks(jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_start_with_decks(data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  host uuid := blitz_v2.actor(session_token);
  packs text[];
  result jsonb;
  match_id uuid;
  marker record;
begin
  if jsonb_typeof(data->'deck_packs') is distinct from 'array' then
    raise exception 'Choose at least one deck pack';
  end if;
  select array_agg(distinct value) into packs from jsonb_array_elements_text(data->'deck_packs');
  if packs is null or array_position(packs,null) is not null
    or not (packs <@ array['green','blue','purple']::text[]) then
    raise exception 'Choose at least one deck pack from the list';
  end if;
  result := public.catio_v2('start',data,session_token);
  update blitz_v2.games set deck_packs=packs where host_id=host and status='active' returning id into match_id;
  for marker in
    select p.id, entry->>'color' as color, entry->>'symbol' as symbol
    from jsonb_array_elements(data->'players') entry
    join blitz_v2.participants p on p.game_id=match_id and
      (p.player_id=(entry->>'id')::uuid or (p.player_id is null and p.display_name=entry->>'name'))
    where entry ? 'color'
  loop
    perform public.catio_set_deck(jsonb_build_object('game',match_id,'player',marker.id,
      'color',marker.color,'symbol',marker.symbol),session_token);
  end loop;
  return result;
end
$$;


--
-- Name: catio_state_with_profile(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_state_with_profile(session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  state jsonb := public.catio_v2('state','{}',session_token);
  photo text;
  players jsonb;
begin
  select profile_photo into photo from blitz_v2.players where id=(state->'me'->>'id')::uuid;
  select coalesce(jsonb_agg(
    case when p.profile_photo is null then entry.value
         else entry.value || jsonb_build_object('photo',p.profile_photo) end
    order by entry.ordinality
  ),'[]'::jsonb) into players
  from jsonb_array_elements(state->'players') with ordinality as entry(value,ordinality)
  left join blitz_v2.players p on p.id=(entry.value->>'id')::uuid and p.status='approved';
  return jsonb_set(jsonb_set(state,'{me,photo}',coalesce(to_jsonb(photo),'null'::jsonb)),'{players}',players);
end
$$;


--
-- Name: catio_turn_push(text, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_turn_push(action text, data jsonb, session_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  player uuid := blitz_v2.actor(session_token);
  session_hash bytea := extensions.digest(session_token,'sha256');
  url text := data->>'endpoint';
begin
  if player is null then raise exception 'Sign in again to manage notifications'; end if;
  if url is null or length(url) > 2048 or url !~
    '^https://(fcm\.googleapis\.com|web\.push\.apple\.com|updates\.push\.services\.mozilla\.com)/[A-Za-z0-9_~./:%+?=&-]+$' then
    raise exception 'Unsupported browser push endpoint';
  end if;

  if action = 'enable' then
    if coalesce(data->>'p256dh','') !~ '^B[A-Za-z0-9_-]{86}$'
       or coalesce(data->>'auth','') !~ '^[A-Za-z0-9_-]{22}$' then
      raise exception 'Invalid browser push keys';
    end if;
    insert into blitz_v2.turn_push_subscriptions(endpoint,token_hash,p256dh,auth_key)
      values(url,session_hash,data->>'p256dh',data->>'auth')
      on conflict (endpoint) do update set token_hash=excluded.token_hash,
        p256dh=excluded.p256dh,auth_key=excluded.auth_key
      where turn_push_subscriptions.p256dh=excluded.p256dh
        and turn_push_subscriptions.auth_key=excluded.auth_key;
    if not found then raise exception 'Could not register this device'; end if;
  elsif action = 'disable' then
    delete from blitz_v2.turn_push_subscriptions
      where endpoint=url and token_hash=session_hash;
  elsif action = 'test' then
    -- Lock the device subscription so enrolling or disabling cannot race this request.
    perform 1 from blitz_v2.turn_push_subscriptions
      where endpoint=url and token_hash=session_hash for update;
    if not found then raise exception 'Enable notifications on this device first'; end if;
    insert into blitz_v2.turn_push_tests(endpoint, token_hash, requested_at, pending)
      values(url,session_hash,clock_timestamp(),true)
      on conflict (endpoint) do update set token_hash=excluded.token_hash,
        requested_at=excluded.requested_at,pending=true
      where turn_push_tests.requested_at<=clock_timestamp()-interval '1 minute';
    if not found then raise exception 'Wait one minute before sending another test'; end if;
    return jsonb_build_object('queued',true);
  elsif action = 'status' then
    return jsonb_build_object('enabled',exists(
      select 1 from blitz_v2.turn_push_subscriptions where endpoint=url and token_hash=session_hash));
  else
    raise exception 'Unknown notification action';
  end if;
  return jsonb_build_object('enabled', action = 'enable');
end;
$_$;


--
-- Name: catio_v2(text, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.catio_v2(action text, data jsonb DEFAULT '{}'::jsonb, session_token text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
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
$_$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: audit; Type: TABLE; Schema: blitz_private; Owner: -
--

CREATE TABLE blitz_private.audit (
    version bigint NOT NULL,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    previous_data jsonb NOT NULL
);


--
-- Name: secret; Type: TABLE; Schema: blitz_private; Owner: -
--

CREATE TABLE blitz_private.secret (
    id integer NOT NULL,
    hash text NOT NULL,
    failures integer DEFAULT 0 NOT NULL,
    blocked_until timestamp with time zone,
    CONSTRAINT secret_id_check CHECK ((id = 1))
);


--
-- Name: state; Type: TABLE; Schema: blitz_private; Owner: -
--

CREATE TABLE blitz_private.state (
    id integer NOT NULL,
    version bigint DEFAULT 0 NOT NULL,
    data jsonb NOT NULL,
    CONSTRAINT state_id_check CHECK ((id = 1))
);


--
-- Name: farkle_games; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.farkle_games (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    host_id uuid NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    ended_at timestamp with time zone,
    status text DEFAULT 'active'::text NOT NULL,
    version integer DEFAULT 0 NOT NULL,
    board jsonb NOT NULL,
    previous jsonb,
    deleted_at timestamp with time zone,
    deleted_by uuid,
    CONSTRAINT farkle_games_status_check CHECK ((status = ANY (ARRAY['active'::text, 'completed'::text, 'cancelled'::text])))
);


--
-- Name: game_presence; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.game_presence (
    game_type text NOT NULL,
    game_id uuid NOT NULL,
    player_id uuid NOT NULL,
    seen_at timestamp with time zone NOT NULL,
    ready boolean DEFAULT false NOT NULL,
    CONSTRAINT game_presence_game_type_check CHECK ((game_type = ANY (ARRAY['blitz'::text, 'farkle'::text])))
);


--
-- Name: game_ready_announcements; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.game_ready_announcements (
    game_type text NOT NULL,
    game_id uuid NOT NULL,
    sent_at timestamp with time zone DEFAULT now() NOT NULL,
    pending boolean DEFAULT true NOT NULL,
    CONSTRAINT game_ready_announcements_game_type_check CHECK ((game_type = ANY (ARRAY['blitz'::text, 'farkle'::text])))
);


--
-- Name: games; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.games (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    host_id uuid NOT NULL,
    target integer DEFAULT 75 NOT NULL,
    current_round integer DEFAULT 1 NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    ended_at timestamp with time zone,
    blitz_penalty smallint,
    deck_packs text[] DEFAULT ARRAY['green'::text] NOT NULL,
    CONSTRAINT games_blitz_penalty_check CHECK ((blitz_penalty = ANY (ARRAY[1, 2]))),
    CONSTRAINT games_current_round_check CHECK ((current_round > 0)),
    CONSTRAINT games_deck_packs_check CHECK (((cardinality(deck_packs) > 0) AND (deck_packs <@ ARRAY['green'::text, 'blue'::text, 'purple'::text]))),
    CONSTRAINT games_status_check CHECK ((status = ANY (ARRAY['active'::text, 'completed'::text, 'cancelled'::text]))),
    CONSTRAINT games_target_check CHECK (((target >= 1) AND (target <= 999)))
);


--
-- Name: invitations; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.invitations (
    code_hash bytea NOT NULL,
    issued_by uuid NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    redeemed_at timestamp with time zone,
    reusable boolean DEFAULT false NOT NULL
);


--
-- Name: login_attempts; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.login_attempts (
    attempted_at timestamp with time zone NOT NULL,
    source_key bytea NOT NULL
);


--
-- Name: participants; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.participants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    game_id uuid NOT NULL,
    player_id uuid,
    display_name text NOT NULL,
    deck_color text,
    deck_symbol text,
    CONSTRAINT participants_display_name_check CHECK (((char_length(display_name) >= 1) AND (char_length(display_name) <= 60)))
);


--
-- Name: players; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.players (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    username text NOT NULL,
    display_name text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    site_admin boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    email text,
    phone text,
    password_hash text,
    failed_logins integer DEFAULT 0 NOT NULL,
    locked_until timestamp with time zone,
    profile_photo text,
    CONSTRAINT players_display_name_check CHECK (((char_length(display_name) >= 1) AND (char_length(display_name) <= 60))),
    CONSTRAINT players_email_check CHECK (((email IS NULL) OR ((char_length(email) <= 254) AND (email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'::text)))),
    CONSTRAINT players_phone_check CHECK (((phone IS NULL) OR ((char_length(phone) >= 3) AND (char_length(phone) <= 40)))),
    CONSTRAINT players_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'disabled'::text]))),
    CONSTRAINT players_username_check CHECK ((username ~ '^[a-z0-9_]{3,32}$'::text))
);


--
-- Name: recovery; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.recovery (
    code_hash bytea NOT NULL,
    player_id uuid NOT NULL,
    expires_at timestamp with time zone NOT NULL
);


--
-- Name: room_presence; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.room_presence (
    player_id uuid NOT NULL,
    seen_at timestamp with time zone NOT NULL
);


--
-- Name: rounds; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.rounds (
    game_id uuid NOT NULL,
    number integer NOT NULL,
    finalized_at timestamp with time zone,
    CONSTRAINT rounds_number_check CHECK ((number > 0))
);


--
-- Name: score_audit; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.score_audit (
    id bigint NOT NULL,
    game_id uuid NOT NULL,
    round_number integer NOT NULL,
    participant_id uuid NOT NULL,
    actor_id uuid NOT NULL,
    before_value jsonb,
    after_value jsonb,
    changed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: score_audit_id_seq; Type: SEQUENCE; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.score_audit ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME blitz_v2.score_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: scores; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.scores (
    game_id uuid NOT NULL,
    round_number integer NOT NULL,
    participant_id uuid NOT NULL,
    submitted_by uuid NOT NULL,
    played integer NOT NULL,
    remaining integer NOT NULL,
    points integer GENERATED ALWAYS AS (
CASE
    WHEN (blitz_penalty IS NULL) THEN (played - (2 * remaining))
    ELSE GREATEST(0, (played - (blitz_penalty * remaining)))
END) STORED,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    blitz_penalty smallint,
    CONSTRAINT scores_blitz_penalty_check CHECK ((blitz_penalty = ANY (ARRAY[1, 2]))),
    CONSTRAINT scores_played_check CHECK (((played >= 0) AND (played <= 40))),
    CONSTRAINT scores_remaining_check CHECK (((remaining >= 0) AND (remaining <= 10)))
);


--
-- Name: sessions; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.sessions (
    token_hash bytea NOT NULL,
    player_id uuid NOT NULL,
    expires_at timestamp with time zone NOT NULL
);


--
-- Name: turn_push_events; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.turn_push_events (
    game_id uuid NOT NULL,
    player_id uuid NOT NULL,
    version integer NOT NULL,
    expires_at timestamp with time zone NOT NULL
);


--
-- Name: turn_push_subscriptions; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.turn_push_subscriptions (
    endpoint text NOT NULL,
    token_hash bytea NOT NULL,
    p256dh text NOT NULL,
    auth_key text NOT NULL
);


--
-- Name: turn_push_tests; Type: TABLE; Schema: blitz_v2; Owner: -
--

CREATE TABLE blitz_v2.turn_push_tests (
    endpoint text NOT NULL,
    token_hash bytea NOT NULL,
    requested_at timestamp with time zone NOT NULL,
    pending boolean NOT NULL
);


--
-- Name: audit audit_pkey; Type: CONSTRAINT; Schema: blitz_private; Owner: -
--

ALTER TABLE ONLY blitz_private.audit
    ADD CONSTRAINT audit_pkey PRIMARY KEY (version);


--
-- Name: secret secret_pkey; Type: CONSTRAINT; Schema: blitz_private; Owner: -
--

ALTER TABLE ONLY blitz_private.secret
    ADD CONSTRAINT secret_pkey PRIMARY KEY (id);


--
-- Name: state state_pkey; Type: CONSTRAINT; Schema: blitz_private; Owner: -
--

ALTER TABLE ONLY blitz_private.state
    ADD CONSTRAINT state_pkey PRIMARY KEY (id);


--
-- Name: farkle_games farkle_games_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.farkle_games
    ADD CONSTRAINT farkle_games_pkey PRIMARY KEY (id);


--
-- Name: game_presence game_presence_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.game_presence
    ADD CONSTRAINT game_presence_pkey PRIMARY KEY (game_type, game_id, player_id);


--
-- Name: game_ready_announcements game_ready_announcements_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.game_ready_announcements
    ADD CONSTRAINT game_ready_announcements_pkey PRIMARY KEY (game_type, game_id);


--
-- Name: games games_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.games
    ADD CONSTRAINT games_pkey PRIMARY KEY (id);


--
-- Name: invitations invitations_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.invitations
    ADD CONSTRAINT invitations_pkey PRIMARY KEY (code_hash);


--
-- Name: participants participants_game_id_id_key; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.participants
    ADD CONSTRAINT participants_game_id_id_key UNIQUE (game_id, id);


--
-- Name: participants participants_game_id_player_id_key; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.participants
    ADD CONSTRAINT participants_game_id_player_id_key UNIQUE (game_id, player_id);


--
-- Name: participants participants_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.participants
    ADD CONSTRAINT participants_pkey PRIMARY KEY (id);


--
-- Name: players players_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.players
    ADD CONSTRAINT players_pkey PRIMARY KEY (id);


--
-- Name: players players_username_key; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.players
    ADD CONSTRAINT players_username_key UNIQUE (username);


--
-- Name: recovery recovery_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.recovery
    ADD CONSTRAINT recovery_pkey PRIMARY KEY (code_hash);


--
-- Name: recovery recovery_player_id_key; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.recovery
    ADD CONSTRAINT recovery_player_id_key UNIQUE (player_id);


--
-- Name: room_presence room_presence_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.room_presence
    ADD CONSTRAINT room_presence_pkey PRIMARY KEY (player_id);


--
-- Name: rounds rounds_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.rounds
    ADD CONSTRAINT rounds_pkey PRIMARY KEY (game_id, number);


--
-- Name: score_audit score_audit_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.score_audit
    ADD CONSTRAINT score_audit_pkey PRIMARY KEY (id);


--
-- Name: scores scores_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.scores
    ADD CONSTRAINT scores_pkey PRIMARY KEY (game_id, round_number, participant_id);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (token_hash);


--
-- Name: turn_push_events turn_push_events_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_events
    ADD CONSTRAINT turn_push_events_pkey PRIMARY KEY (game_id);


--
-- Name: turn_push_subscriptions turn_push_subscriptions_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_subscriptions
    ADD CONSTRAINT turn_push_subscriptions_pkey PRIMARY KEY (endpoint);


--
-- Name: turn_push_tests turn_push_tests_pkey; Type: CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_tests
    ADD CONSTRAINT turn_push_tests_pkey PRIMARY KEY (endpoint);


--
-- Name: blitz_one_active_game; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE UNIQUE INDEX blitz_one_active_game ON blitz_v2.games USING btree ((true)) WHERE (status = 'active'::text);


--
-- Name: farkle_one_active_game; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE UNIQUE INDEX farkle_one_active_game ON blitz_v2.farkle_games USING btree ((true)) WHERE (status = 'active'::text);


--
-- Name: login_attempts_source_time; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE INDEX login_attempts_source_time ON blitz_v2.login_attempts USING btree (source_key, attempted_at);


--
-- Name: login_attempts_time; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE INDEX login_attempts_time ON blitz_v2.login_attempts USING btree (attempted_at);


--
-- Name: turn_push_subscriptions_session; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE INDEX turn_push_subscriptions_session ON blitz_v2.turn_push_subscriptions USING btree (token_hash);


--
-- Name: turn_push_tests_session; Type: INDEX; Schema: blitz_v2; Owner: -
--

CREATE INDEX turn_push_tests_session ON blitz_v2.turn_push_tests USING btree (token_hash);


--
-- Name: games clear_blitz_presence; Type: TRIGGER; Schema: blitz_v2; Owner: -
--

CREATE TRIGGER clear_blitz_presence AFTER DELETE OR UPDATE ON blitz_v2.games FOR EACH ROW EXECUTE FUNCTION blitz_v2.clear_finished_game_presence('blitz');


--
-- Name: farkle_games clear_farkle_presence; Type: TRIGGER; Schema: blitz_v2; Owner: -
--

CREATE TRIGGER clear_farkle_presence AFTER DELETE OR UPDATE ON blitz_v2.farkle_games FOR EACH ROW EXECUTE FUNCTION blitz_v2.clear_finished_game_presence('farkle');


--
-- Name: farkle_games queue_farkle_turn_push; Type: TRIGGER; Schema: blitz_v2; Owner: -
--

CREATE TRIGGER queue_farkle_turn_push AFTER UPDATE ON blitz_v2.farkle_games FOR EACH ROW EXECUTE FUNCTION blitz_v2.queue_farkle_turn_push();


--
-- Name: farkle_games farkle_games_deleted_by_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.farkle_games
    ADD CONSTRAINT farkle_games_deleted_by_fkey FOREIGN KEY (deleted_by) REFERENCES blitz_v2.players(id);


--
-- Name: farkle_games farkle_games_host_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.farkle_games
    ADD CONSTRAINT farkle_games_host_id_fkey FOREIGN KEY (host_id) REFERENCES blitz_v2.players(id);


--
-- Name: game_presence game_presence_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.game_presence
    ADD CONSTRAINT game_presence_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id) ON DELETE CASCADE;


--
-- Name: games games_host_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.games
    ADD CONSTRAINT games_host_id_fkey FOREIGN KEY (host_id) REFERENCES blitz_v2.players(id);


--
-- Name: invitations invitations_issued_by_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.invitations
    ADD CONSTRAINT invitations_issued_by_fkey FOREIGN KEY (issued_by) REFERENCES blitz_v2.players(id);


--
-- Name: participants participants_game_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.participants
    ADD CONSTRAINT participants_game_id_fkey FOREIGN KEY (game_id) REFERENCES blitz_v2.games(id);


--
-- Name: participants participants_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.participants
    ADD CONSTRAINT participants_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id);


--
-- Name: recovery recovery_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.recovery
    ADD CONSTRAINT recovery_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id) ON DELETE CASCADE;


--
-- Name: room_presence room_presence_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.room_presence
    ADD CONSTRAINT room_presence_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id) ON DELETE CASCADE;


--
-- Name: rounds rounds_game_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.rounds
    ADD CONSTRAINT rounds_game_id_fkey FOREIGN KEY (game_id) REFERENCES blitz_v2.games(id);


--
-- Name: score_audit score_audit_actor_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.score_audit
    ADD CONSTRAINT score_audit_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES blitz_v2.players(id);


--
-- Name: score_audit score_audit_game_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.score_audit
    ADD CONSTRAINT score_audit_game_id_fkey FOREIGN KEY (game_id) REFERENCES blitz_v2.games(id);


--
-- Name: scores scores_game_id_participant_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.scores
    ADD CONSTRAINT scores_game_id_participant_id_fkey FOREIGN KEY (game_id, participant_id) REFERENCES blitz_v2.participants(game_id, id);


--
-- Name: scores scores_game_id_round_number_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.scores
    ADD CONSTRAINT scores_game_id_round_number_fkey FOREIGN KEY (game_id, round_number) REFERENCES blitz_v2.rounds(game_id, number);


--
-- Name: scores scores_submitted_by_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.scores
    ADD CONSTRAINT scores_submitted_by_fkey FOREIGN KEY (submitted_by) REFERENCES blitz_v2.players(id);


--
-- Name: sessions sessions_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.sessions
    ADD CONSTRAINT sessions_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id);


--
-- Name: turn_push_events turn_push_events_game_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_events
    ADD CONSTRAINT turn_push_events_game_id_fkey FOREIGN KEY (game_id) REFERENCES blitz_v2.farkle_games(id) ON DELETE CASCADE;


--
-- Name: turn_push_events turn_push_events_player_id_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_events
    ADD CONSTRAINT turn_push_events_player_id_fkey FOREIGN KEY (player_id) REFERENCES blitz_v2.players(id) ON DELETE CASCADE;


--
-- Name: turn_push_subscriptions turn_push_subscriptions_token_hash_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_subscriptions
    ADD CONSTRAINT turn_push_subscriptions_token_hash_fkey FOREIGN KEY (token_hash) REFERENCES blitz_v2.sessions(token_hash) ON DELETE CASCADE;


--
-- Name: turn_push_tests turn_push_tests_endpoint_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_tests
    ADD CONSTRAINT turn_push_tests_endpoint_fkey FOREIGN KEY (endpoint) REFERENCES blitz_v2.turn_push_subscriptions(endpoint) ON DELETE CASCADE;


--
-- Name: turn_push_tests turn_push_tests_token_hash_fkey; Type: FK CONSTRAINT; Schema: blitz_v2; Owner: -
--

ALTER TABLE ONLY blitz_v2.turn_push_tests
    ADD CONSTRAINT turn_push_tests_token_hash_fkey FOREIGN KEY (token_hash) REFERENCES blitz_v2.sessions(token_hash) ON DELETE CASCADE;


--
-- Name: audit; Type: ROW SECURITY; Schema: blitz_private; Owner: -
--

ALTER TABLE blitz_private.audit ENABLE ROW LEVEL SECURITY;

--
-- Name: secret; Type: ROW SECURITY; Schema: blitz_private; Owner: -
--

ALTER TABLE blitz_private.secret ENABLE ROW LEVEL SECURITY;

--
-- Name: state; Type: ROW SECURITY; Schema: blitz_private; Owner: -
--

ALTER TABLE blitz_private.state ENABLE ROW LEVEL SECURITY;

--
-- Name: farkle_games; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.farkle_games ENABLE ROW LEVEL SECURITY;

--
-- Name: game_presence; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.game_presence ENABLE ROW LEVEL SECURITY;

--
-- Name: game_ready_announcements; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.game_ready_announcements ENABLE ROW LEVEL SECURITY;

--
-- Name: games; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.games ENABLE ROW LEVEL SECURITY;

--
-- Name: invitations; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.invitations ENABLE ROW LEVEL SECURITY;

--
-- Name: login_attempts; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.login_attempts ENABLE ROW LEVEL SECURITY;

--
-- Name: participants; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.participants ENABLE ROW LEVEL SECURITY;

--
-- Name: players; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.players ENABLE ROW LEVEL SECURITY;

--
-- Name: recovery; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.recovery ENABLE ROW LEVEL SECURITY;

--
-- Name: room_presence; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.room_presence ENABLE ROW LEVEL SECURITY;

--
-- Name: rounds; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.rounds ENABLE ROW LEVEL SECURITY;

--
-- Name: score_audit; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.score_audit ENABLE ROW LEVEL SECURITY;

--
-- Name: scores; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.scores ENABLE ROW LEVEL SECURITY;

--
-- Name: sessions; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: turn_push_events; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.turn_push_events ENABLE ROW LEVEL SECURITY;

--
-- Name: turn_push_subscriptions; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.turn_push_subscriptions ENABLE ROW LEVEL SECURITY;

--
-- Name: turn_push_tests; Type: ROW SECURITY; Schema: blitz_v2; Owner: -
--

ALTER TABLE blitz_v2.turn_push_tests ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO postgres;
GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;


--
-- Name: FUNCTION active_game_roster(kind text, game uuid); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.active_game_roster(kind text, game uuid) FROM PUBLIC;


--
-- Name: FUNCTION actor(p_token text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.actor(p_token text) FROM PUBLIC;


--
-- Name: FUNCTION allow_login_attempt(); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.allow_login_attempt() FROM PUBLIC;


--
-- Name: FUNCTION approve_player(p_token text, p_player uuid, p_status text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.approve_player(p_token text, p_player uuid, p_status text) FROM PUBLIC;


--
-- Name: FUNCTION change_password(p_token text, p_old text, p_new text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.change_password(p_token text, p_old text, p_new text) FROM PUBLIC;


--
-- Name: FUNCTION clear_finished_game_presence(); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.clear_finished_game_presence() FROM PUBLIC;


--
-- Name: FUNCTION farkle_dice_points(dice integer[]); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.farkle_dice_points(dice integer[]) FROM PUBLIC;


--
-- Name: FUNCTION farkle_roll_dice(amount integer); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.farkle_roll_dice(amount integer) FROM PUBLIC;


--
-- Name: FUNCTION login_player(p_username text, p_password text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.login_player(p_username text, p_password text) FROM PUBLIC;


--
-- Name: FUNCTION profile(p_token text, p_name text, p_email text, p_phone text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.profile(p_token text, p_name text, p_email text, p_phone text) FROM PUBLIC;


--
-- Name: FUNCTION queue_farkle_turn_push(); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.queue_farkle_turn_push() FROM PUBLIC;


--
-- Name: FUNCTION register_player(p_username text, p_name text, p_password text, p_email text, p_phone text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.register_player(p_username text, p_name text, p_password text, p_email text, p_phone text) FROM PUBLIC;


--
-- Name: FUNCTION submit_authenticated(p_token text, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.submit_authenticated(p_token text, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer) FROM PUBLIC;


--
-- Name: FUNCTION submit_score(p_actor uuid, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.submit_score(p_actor uuid, p_game uuid, p_round integer, p_participant uuid, p_played integer, p_remaining integer) FROM PUBLIC;


--
-- Name: FUNCTION verify_passphrase(p_actor uuid, p_passphrase text); Type: ACL; Schema: blitz_v2; Owner: -
--

REVOKE ALL ON FUNCTION blitz_v2.verify_passphrase(p_actor uuid, p_passphrase text) FROM PUBLIC;


--
-- Name: FUNCTION blitz_read(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.blitz_read() FROM PUBLIC;
GRANT ALL ON FUNCTION public.blitz_read() TO service_role;


--
-- Name: FUNCTION blitz_write(p_pin text, p_version bigint, p_data jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.blitz_write(p_pin text, p_version bigint, p_data jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.blitz_write(p_pin text, p_version bigint, p_data jsonb) TO service_role;


--
-- Name: FUNCTION catio_claim_game_ready(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_claim_game_ready() FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_claim_game_ready() TO service_role;


--
-- Name: FUNCTION catio_claim_turn_push(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_claim_turn_push() FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_claim_turn_push() TO service_role;


--
-- Name: FUNCTION catio_claim_turn_push_tests(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_claim_turn_push_tests() FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_claim_turn_push_tests() TO service_role;


--
-- Name: FUNCTION catio_delete_game(data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_delete_game(data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_delete_game(data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_delete_game(data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_delete_game(data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_end_game(action text, data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_end_game(action text, data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_end_game(action text, data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_end_game(action text, data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_end_game(action text, data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_farkle(action text, data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_farkle(action text, data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_farkle(action text, data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_farkle(action text, data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_farkle(action text, data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_game_presence(action text, data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_game_presence(action text, data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_game_presence(action text, data jsonb, session_token text) TO service_role;
GRANT ALL ON FUNCTION public.catio_game_presence(action text, data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_game_presence(action text, data jsonb, session_token text) TO authenticated;


--
-- Name: FUNCTION catio_profile_photo(data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_profile_photo(data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_profile_photo(data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_profile_photo(data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_profile_photo(data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_remembered_login(data jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_remembered_login(data jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_remembered_login(data jsonb) TO service_role;
GRANT ALL ON FUNCTION public.catio_remembered_login(data jsonb) TO anon;
GRANT ALL ON FUNCTION public.catio_remembered_login(data jsonb) TO authenticated;


--
-- Name: FUNCTION catio_remove_turn_push(push_endpoint text, push_key text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_remove_turn_push(push_endpoint text, push_key text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_remove_turn_push(push_endpoint text, push_key text) TO service_role;


--
-- Name: FUNCTION catio_room_state(session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_room_state(session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_room_state(session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_room_state(session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_room_state(session_token text) TO service_role;


--
-- Name: FUNCTION catio_set_deck(data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_set_deck(data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_set_deck(data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_set_deck(data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_set_deck(data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_start_with_decks(data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_start_with_decks(data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_start_with_decks(data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_start_with_decks(data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_start_with_decks(data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_state_with_profile(session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_state_with_profile(session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_state_with_profile(session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_state_with_profile(session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_state_with_profile(session_token text) TO service_role;


--
-- Name: FUNCTION catio_turn_push(action text, data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_turn_push(action text, data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_turn_push(action text, data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_turn_push(action text, data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_turn_push(action text, data jsonb, session_token text) TO service_role;


--
-- Name: FUNCTION catio_v2(action text, data jsonb, session_token text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.catio_v2(action text, data jsonb, session_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.catio_v2(action text, data jsonb, session_token text) TO anon;
GRANT ALL ON FUNCTION public.catio_v2(action text, data jsonb, session_token text) TO authenticated;
GRANT ALL ON FUNCTION public.catio_v2(action text, data jsonb, session_token text) TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- PostgreSQL database dump complete
--


