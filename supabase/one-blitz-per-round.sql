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
insert into blitz_v2.scores(game_id,round_number,participant_id,submitted_by,played,remaining) values(p_game,p_round,p_participant,p_actor,p_played,p_remaining)
on conflict(game_id,round_number,participant_id) do update set played=excluded.played,remaining=excluded.remaining,submitted_by=excluded.submitted_by,updated_at=now() returning to_jsonb(scores) into new_score;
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
