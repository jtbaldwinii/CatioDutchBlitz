create table if not exists blitz_v2.farkle_games (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references blitz_v2.players(id),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  status text not null default 'active' check (status in ('active','completed','cancelled')),
  version integer not null default 0,
  board jsonb not null,
  previous jsonb
);
create unique index if not exists farkle_one_active_game on blitz_v2.farkle_games ((true)) where status='active';
alter table blitz_v2.farkle_games enable row level security;
revoke all on blitz_v2.farkle_games from public,anon,authenticated;

create or replace function public.catio_room_state(session_token text)
returns jsonb language sql security definer set search_path='' as $$
select public.catio_state_with_profile(session_token) || jsonb_build_object('farkle_games',coalesce((
  select jsonb_agg((to_jsonb(g)-'previous') || jsonb_build_object('can_undo', g.previous is not null) order by started_at desc)
  from blitz_v2.farkle_games g where status<>'cancelled'
),'[]'::jsonb))
$$;
revoke execute on function public.catio_room_state(text) from public;
grant execute on function public.catio_room_state(text) to anon,authenticated;

create or replace function public.catio_farkle(action text, data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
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
begin
  if data is null or jsonb_typeof(data)<>'object' or octet_length(data::text)>8192 then
    raise exception 'Invalid request';
  end if;
  if action='farkle_start' then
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
      'players',roster,'current',0,'phase','normal','queue','[]'::jsonb,'rolls','[]'::jsonb,'turns','[]'::jsonb));
    return '{}'::jsonb;
  end if;
  select * into game from blitz_v2.farkle_games where id=(data->>'game')::uuid for update;
  if not found then raise exception 'Game is unavailable'; end if;
  if game.version is distinct from (data->>'version')::integer then raise exception 'The game changed. Refresh and try again'; end if;
  is_host := game.host_id=actor or exists(select 1 from blitz_v2.players where id=actor and site_admin and status='approved');
  if action='farkle_undo' then
    if not is_host then raise exception 'Only the host can undo a Farkle action'; end if;
    if game.previous is null or game.status='cancelled' then raise exception 'There is no action to undo'; end if;
    update blitz_v2.farkle_games set board=game.previous,previous=null,status='active',ended_at=null,version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;
  if game.status<>'active' then raise exception 'This game has already ended'; end if;
  if action='farkle_cancel' then
    if not is_host then raise exception 'Only the host or a site administrator can cancel this game'; end if;
    if not blitz_v2.verify_passphrase(actor,data->>'password') then
      return jsonb_build_object('error','Passphrase verification failed. Check your passphrase or try again later.');
    end if;
    update blitz_v2.farkle_games set status='cancelled',ended_at=now(),version=version+1 where id=game.id;
    return '{}'::jsonb;
  end if;
  if action not in ('farkle_roll','farkle_bank','farkle_bust') or action is null then raise exception 'Unknown action'; end if;

  next_board := game.board;
  roster := next_board->'players';
  current_pos := (next_board->>'current')::integer;
  person := roster->current_pos;
  if not is_host and person->>'account_id' is distinct from actor::text then
    raise exception 'Only the active player or the host can record this turn';
  end if;
  rolls := next_board->'rolls';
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
      rolls := rolls || '[{"points":0,"hot":false,"farkle":true}]'::jsonb;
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
  update blitz_v2.farkle_games set board=next_board,previous=game.board,
    status=coalesce(new_status,'active'),ended_at=case when new_status='completed' then now() end,
    version=version+1 where id=game.id;
  return '{}'::jsonb;
exception when unique_violation then
  raise exception 'A Farkle game is already active';
end
$$;
revoke execute on function public.catio_farkle(text,jsonb,text) from public;
grant execute on function public.catio_farkle(text,jsonb,text) to anon,authenticated;
