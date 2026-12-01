-- Persist the endgame rule and preserve standard behavior for older boards.
CREATE OR REPLACE FUNCTION public.catio_farkle(action text, data jsonb, session_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  endgame_rule text;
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
    endgame_rule := coalesce(data->>'endgame_rule','standard');
    if endgame_rule not in ('standard','extended') then
      raise exception 'Choose a valid endgame rule';
    end if;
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
      'mode',mode,'endgame_rule',endgame_rule,'players',roster,'current',0,'phase','normal','queue','[]'::jsonb,'rolls','[]'::jsonb,'turns','[]'::jsonb));
    return '{}'::jsonb;
  end if;
  select * into game from blitz_v2.farkle_games where id=(data->>'game')::uuid and deleted_at is null for update;
  if not found then raise exception 'Game is unavailable'; end if;
  if game.version is distinct from (data->>'version')::integer then raise exception 'The game changed. Refresh and try again'; end if;
  is_host := game.host_id=actor or exists(select 1 from blitz_v2.players where id=actor and site_admin and status='approved');
  mode := coalesce(game.board->>'mode','physical');
  endgame_rule := coalesce(game.board->>'endgame_rule','standard');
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
        phase := case when endgame_rule='extended' then 'overtime' else 'final' end;
        select jsonb_agg((current_pos+i)%jsonb_array_length(roster) order by i) into queue
          from generate_series(1,jsonb_array_length(roster)-1) i;
      else
        current_pos := (current_pos+1)%jsonb_array_length(roster);
      end if;
    else
      queue := queue-0;
      if queue='[]'::jsonb or (endgame_rule='extended' and banked>0) then
        select max((r->>'score')::integer) into top from jsonb_array_elements(roster) r;
        select jsonb_agg((r->>'pos')::integer order by (r->>'pos')::integer) into leaders
          from jsonb_array_elements(roster) r where (r->>'score')::integer=top;
        if endgame_rule='extended' and banked>0 and
           jsonb_array_length(leaders)=1 and (leaders->>0)::integer=current_pos then
          -- A challenger takes the sole lead. Everyone else can challenge again.
          phase := 'overtime';
          select jsonb_agg((current_pos+i)%jsonb_array_length(roster) order by i) into queue
            from generate_series(1,jsonb_array_length(roster)-1) i;
        elsif queue='[]'::jsonb then
          if jsonb_array_length(leaders)=1 then
            new_status := 'completed';
            next_board := next_board || jsonb_build_object('winner',(leaders->>0)::integer);
          else
            -- Finish the current queue before giving tied leaders a tiebreak.
            phase := 'tie';
            queue := leaders;
          end if;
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
$function$;
