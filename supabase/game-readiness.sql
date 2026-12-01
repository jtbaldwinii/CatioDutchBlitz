create table blitz_v2.room_presence (
  player_id uuid primary key references blitz_v2.players(id) on delete cascade,
  seen_at timestamptz not null
);
alter table blitz_v2.room_presence enable row level security;
revoke all on blitz_v2.room_presence from public,anon,authenticated;

create table blitz_v2.game_presence (
  game_type text not null check (game_type in ('blitz','farkle')),
  game_id uuid not null,
  player_id uuid not null references blitz_v2.players(id) on delete cascade,
  seen_at timestamptz not null,
  ready boolean not null default false,
  primary key(game_type,game_id,player_id)
);
create table blitz_v2.game_ready_announcements (
  game_type text not null check (game_type in ('blitz','farkle')),
  game_id uuid not null,
  sent_at timestamptz not null default now(),
  pending boolean not null default true,
  primary key(game_type,game_id)
);
alter table blitz_v2.game_presence enable row level security;
alter table blitz_v2.game_ready_announcements enable row level security;
revoke all on blitz_v2.game_presence,blitz_v2.game_ready_announcements from public,anon,authenticated;

create function blitz_v2.active_game_roster(kind text, game uuid)
returns table(host_id uuid,player_id uuid)
language sql stable set search_path='' as $$
  select g.host_id,p.player_id from blitz_v2.games g
    join blitz_v2.participants p on p.game_id=g.id
    where kind='blitz' and g.id=game and g.status='active'
  union all
  select g.host_id,(p->>'account_id')::uuid from blitz_v2.farkle_games g
    cross join lateral jsonb_array_elements(g.board->'players') p
    where kind='farkle' and g.id=game and g.status='active' and g.deleted_at is null;
$$;
revoke all on function blitz_v2.active_game_roster(text,uuid) from public,anon,authenticated;

create function public.catio_game_presence(action text,data jsonb,session_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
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
revoke all on function public.catio_game_presence(text,jsonb,text) from public,anon,authenticated;
grant execute on function public.catio_game_presence(text,jsonb,text) to anon,authenticated;

create function public.catio_claim_game_ready()
returns table(game_type text,game_id uuid,endpoint text,p256dh text,auth_key text)
language sql security definer set search_path='' as $$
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
revoke all on function public.catio_claim_game_ready() from public,anon,authenticated;
grant execute on function public.catio_claim_game_ready() to service_role;

create function blitz_v2.clear_finished_game_presence()
returns trigger language plpgsql security definer set search_path='' as $$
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
revoke all on function blitz_v2.clear_finished_game_presence() from public,anon,authenticated;
create trigger clear_blitz_presence after update or delete on blitz_v2.games
for each row execute function blitz_v2.clear_finished_game_presence('blitz');
create trigger clear_farkle_presence after update or delete on blitz_v2.farkle_games
for each row execute function blitz_v2.clear_finished_game_presence('farkle');
