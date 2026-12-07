-- Apply atomically before publishing the matching frontend.
-- Existing RPCs keep their scoring/authentication rules; triggers also protect old clients.
begin;
lock table blitz_v2.games, blitz_v2.participants, blitz_v2.farkle_games in share row exclusive mode;

create table blitz_v2.active_table_players (
  game_type text not null check (game_type in ('blitz','farkle')),
  player_id uuid not null references blitz_v2.players(id),
  game_id uuid not null,
  primary key (game_type, player_id)
);
create index active_table_players_game on blitz_v2.active_table_players(game_type,game_id);
alter table blitz_v2.active_table_players enable row level security;
revoke all on blitz_v2.active_table_players from public, anon, authenticated, service_role;

create function blitz_v2.sync_table_players(kind text, match_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare
  accounts uuid[];
  reserved integer;
begin
  -- Parent row lock serializes roster/lifecycle changes for this specific game.
  if kind='blitz' then
    perform 1 from blitz_v2.games where id=match_id for update;
    select array_agg(distinct id order by id) into accounts from (
      select host_id id from blitz_v2.games where id=match_id and status='active'
      union
      select p.player_id from blitz_v2.participants p join blitz_v2.games g on g.id=p.game_id
        where g.id=match_id and g.status='active' and p.player_id is not null
    ) members;
  elsif kind='farkle' then
    perform 1 from blitz_v2.farkle_games where id=match_id for update;
    select array_agg(distinct id order by id) into accounts from (
      select host_id id from blitz_v2.farkle_games where id=match_id and status='active' and deleted_at is null
      union
      select (p->>'account_id')::uuid from blitz_v2.farkle_games g,
        jsonb_array_elements(g.board->'players') p
        where g.id=match_id and g.status='active' and g.deleted_at is null and p->>'account_id' is not null
    ) members;
  else raise exception 'Unknown table type';
  end if;
  accounts := coalesce(accounts,array[]::uuid[]);
  delete from blitz_v2.active_table_players where game_type=kind and game_id=match_id
    and not (player_id=any(accounts));
  -- The unique key arbitrates racing starts/reopens, even across DB snapshots.
  insert into blitz_v2.active_table_players(game_type,player_id,game_id)
    select kind,id,match_id from unnest(accounts) id order by id
    on conflict (game_type,player_id) do nothing;
  select count(*) into reserved from blitz_v2.active_table_players
    where game_type=kind and game_id=match_id and player_id=any(accounts);
  if reserved<>cardinality(accounts) then
    raise exception 'A registered player or host is already in an active % table. Choose a separate roster.',
      case when kind='blitz' then 'Dutch Blitz' else 'Farkle' end;
  end if;
end
$$;

create function blitz_v2.track_table_players()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='participants' then
    if tg_op<>'INSERT' then perform blitz_v2.sync_table_players('blitz',old.game_id); end if;
    if tg_op<>'DELETE' then perform blitz_v2.sync_table_players('blitz',new.game_id); end if;
  elsif tg_table_name='games' then
    perform blitz_v2.sync_table_players('blitz',coalesce(new.id,old.id));
  else
    perform blitz_v2.sync_table_players('farkle',coalesce(new.id,old.id));
  end if;
  return null;
end
$$;
revoke all on function blitz_v2.sync_table_players(text,uuid) from public,anon,authenticated,service_role;
revoke all on function blitz_v2.track_table_players() from public,anon,authenticated,service_role;

create trigger blitz_table_players after insert or delete or update of status,host_id on blitz_v2.games
  for each row execute function blitz_v2.track_table_players();
create trigger blitz_roster_table_players after insert or delete or update of player_id,game_id on blitz_v2.participants
  for each row execute function blitz_v2.track_table_players();
create trigger farkle_table_players after insert or delete or update of status,host_id,board,deleted_at on blitz_v2.farkle_games
  for each row execute function blitz_v2.track_table_players();

-- Preserve active games. Overlapping legacy rosters abort the entire migration.
do $$
declare g record;
begin
  for g in select id from blitz_v2.games where status='active' order by id loop
    perform blitz_v2.sync_table_players('blitz',g.id);
  end loop;
  for g in select id from blitz_v2.farkle_games where status='active' and deleted_at is null order by id loop
    perform blitz_v2.sync_table_players('farkle',g.id);
  end loop;
end
$$;
drop index blitz_v2.blitz_one_active_game;
drop index blitz_v2.farkle_one_active_game;

create function public.catio_create_table(action text, data jsonb, session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid := blitz_v2.actor(session_token);
  created_id uuid;
begin
  if action='start' then
    perform public.catio_start_with_decks(data,session_token);
    select id into strict created_id from blitz_v2.games where host_id=actor and status='active';
  elsif action='farkle_start' then
    perform public.catio_farkle(action,data,session_token);
    select id into strict created_id from blitz_v2.farkle_games
      where host_id=actor and status='active' and deleted_at is null;
  else raise exception 'Unknown table creation action';
  end if;
  -- A host reserves a seat even when using a legacy host-only roster.
  return jsonb_build_object('game_id',created_id);
end
$$;
revoke all on function public.catio_create_table(text,jsonb,text) from public;
grant execute on function public.catio_create_table(text,jsonb,text) to anon,authenticated,service_role;
commit;
