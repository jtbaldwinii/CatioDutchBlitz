#!/usr/bin/env bash
set -euo pipefail

# Run only in the private PostgreSQL cluster owned by run-sql-tests.sh.
cluster=$1
[[ "$PGHOST" == "$cluster" && "$cluster" == /tmp/catio-sql.* ]]
[[ -S "$cluster/.s.PGSQL.5432" ]]

query() {
  psql -X -qAt -v ON_ERROR_STOP=1 "$@"
}

query <<'SQL'
insert into blitz_v2.players(id,username,display_name,status) values
  ('11111111-1111-4111-8111-111111111111','race_host','Race Host','approved'),
  ('22222222-2222-4222-8222-222222222222','race_player','Race Player','approved');
insert into blitz_v2.sessions(token_hash,player_id,expires_at) values
  (extensions.digest(repeat('a',64),'sha256'),'11111111-1111-4111-8111-111111111111',now()+interval '1 hour'),
  (extensions.digest(repeat('b',64),'sha256'),'22222222-2222-4222-8222-222222222222',now()+interval '1 hour');
set role anon;
do $$
begin
  perform public.catio_farkle('farkle_start','{"mode":"physical","players":[
    {"id":"22222222-2222-4222-8222-222222222222"},
    {"id":"11111111-1111-4111-8111-111111111111"}]}',repeat('a',64));
end
$$;
SQL

game=$(query -c "select id from blitz_v2.farkle_games where status='active'")
version=$(query -c "select version from blitz_v2.farkle_games where status='active'")
[[ -n "$game" && "$version" =~ ^[0-9]+$ ]]

winner_input="$cluster/farkle-winner.sql"
winner_log="$cluster/farkle-winner.log"
loser_log="$cluster/farkle-loser.log"
mkfifo "$winner_input"
winner_pid=
loser_pid=
cleanup() {
  exec 3>&- || true
  for pid in "$winner_pid" "$loser_pid"; do
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  done
}
trap cleanup EXIT

PGOPTIONS='-c statement_timeout=15000 -c idle_in_transaction_session_timeout=15000' \
  psql -X -qAt -v ON_ERROR_STOP=1 -v game="$game" -v version="$version" \
  <"$winner_input" >"$winner_log" 2>&1 &
winner_pid=$!
exec 3>"$winner_input"
cat >&3 <<'SQL'
begin;
set local role anon;
select public.catio_farkle('farkle_bank',jsonb_build_object(
  'game',:'game','version',:'version','points',500),repeat('b',64));
\echo FARKLE_FIRST_TURN_WRITTEN
SQL

for attempt in {1..100}; do
  if grep -q '^FARKLE_FIRST_TURN_WRITTEN$' "$winner_log"; then break; fi
  sleep .05
done
grep -q '^FARKLE_FIRST_TURN_WRITTEN$' "$winner_log" || { cat "$winner_log" >&2; exit 1; }

PGAPPNAME=catio-farkle-stale PGOPTIONS='-c statement_timeout=15000' \
  psql -X -qAt -v ON_ERROR_STOP=1 -v game="$game" -v version="$version" \
  >"$loser_log" 2>&1 <<'SQL' &
set role anon;
select public.catio_farkle('farkle_bust',jsonb_build_object(
  'game',:'game','version',:'version'),repeat('a',64));
SQL
loser_pid=$!

# Prove the requests overlapped instead of merely submitting a stale version later.
lock_wait=false
for attempt in {1..100}; do
  if [[ $(query -c "select exists(select 1 from pg_stat_activity
    where application_name='catio-farkle-stale' and wait_event_type='Lock')") == t ]]; then
    lock_wait=true
    break
  fi
  sleep .05
done
[[ "$lock_wait" == true ]] || { cat "$winner_log" "$loser_log" >&2; exit 1; }

printf 'commit;\n' >&3
exec 3>&-
wait "$winner_pid" || { cat "$winner_log" >&2; exit 1; }
winner_pid=
if wait "$loser_pid"; then
  printf 'The stale Farkle update unexpectedly succeeded.\n' >&2
  exit 1
fi
loser_pid=
grep -Fq 'The game changed. Refresh and try again' "$loser_log" || { cat "$loser_log" >&2; exit 1; }

query -v initial_version="$version" <<'SQL'
select set_config('catio.fixture_initial_version',:'initial_version',false) as initial_version \gset
set role anon;
do $$
declare
  game jsonb;
  initial_version integer := current_setting('catio.fixture_initial_version')::integer;
  refreshed jsonb;
begin
  game := public.catio_room_state(repeat('a',64))->'farkle_games'->0;
  assert (game->>'version')::integer=initial_version+1 and game->'board'->>'current'='1';
  assert jsonb_array_length(game->'board'->'turns')=1;
  assert game->'board'->'turns'->0->>'banked'='500';
  perform public.catio_farkle('farkle_bank',jsonb_build_object(
    'game',game->>'id','version',game->>'version','points',600),repeat('a',64));
  refreshed := public.catio_room_state(repeat('a',64))->'farkle_games'->0;
  assert (refreshed->>'version')::integer=initial_version+2 and refreshed->'board'->>'current'='0';
  assert jsonb_array_length(refreshed->'board'->'turns')=2;
  assert refreshed->'board'->'turns'->1->>'banked'='600';
end
$$;
SQL
printf 'Farkle concurrent mutation and refresh assertions passed\n'
