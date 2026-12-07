#!/usr/bin/env bash
set -euo pipefail
cluster=$1
[[ "$PGHOST" == "$cluster" && "$cluster" == /tmp/catio-sql.* && -S "$cluster/.s.PGSQL.5432" ]]
query() { psql -X -qAt -v ON_ERROR_STOP=1 "$@"; }
query <<'SQL'
insert into blitz_v2.players(id,username,display_name,status) values
 ('33333333-3333-4333-8333-333333333333','table_race_a','Race A','approved'),
 ('44444444-4444-4444-8444-444444444444','table_race_b','Race B','approved'),
 ('55555555-5555-4555-8555-555555555555','table_race_shared','Shared','approved'),
 ('66666666-6666-4666-8666-666666666666','table_race_c','Race C','approved');
insert into blitz_v2.sessions(token_hash,player_id,expires_at) values
 (extensions.digest(repeat('1',64),'sha256'),'33333333-3333-4333-8333-333333333333',now()+interval '1 hour'),
 (extensions.digest(repeat('2',64),'sha256'),'44444444-4444-4444-8444-444444444444',now()+interval '1 hour'),
 (extensions.digest(repeat('3',64),'sha256'),'66666666-6666-4666-8666-666666666666',now()+interval '1 hour');
SQL
winner_pid= loser_pid=
cleanup() {
  exec 3>&- || true
  for pid in "$winner_pid" "$loser_pid"; do
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  done
}
trap cleanup EXIT
for kind in blitz farkle; do
  if [[ "$kind" == blitz ]]; then action=start; table=games; else action=farkle_start; table=farkle_games; fi
  first="select public.catio_create_table('$action','{\"target\":75,\"deck_packs\":[\"green\"],\"players\":[{\"id\":\"33333333-3333-4333-8333-333333333333\"},{\"id\":\"55555555-5555-4555-8555-555555555555\"}]}',repeat('1',64));"
  second="select public.catio_create_table('$action','{\"target\":75,\"deck_packs\":[\"blue\"],\"players\":[{\"id\":\"44444444-4444-4444-8444-444444444444\"},{\"id\":\"55555555-5555-4555-8555-555555555555\"}]}',repeat('2',64));"
  for scenario in start reactivate; do
    query -c "update blitz_v2.$table set status='completed' where host_id in ('33333333-3333-4333-8333-333333333333','44444444-4444-4444-8444-444444444444')"
    loser="$second"
    if [[ "$scenario" == reactivate ]]; then
      query -c "$second" >/dev/null
      retired=$(query -c "select id from blitz_v2.$table where host_id='44444444-4444-4444-8444-444444444444' and status='active'")
      if [[ "$kind" == farkle ]]; then
        query -c "select public.catio_farkle('farkle_bank',jsonb_build_object('game','$retired','version',0,'points',500),repeat('2',64)); select public.catio_farkle('farkle_finish',jsonb_build_object('game','$retired','version',1),repeat('2',64));" >/dev/null
        loser="select public.catio_farkle('farkle_undo',jsonb_build_object('game','$retired','version',2),repeat('2',64));"
      else
        query -c "update blitz_v2.games set status='completed' where id='$retired'"
        loser="select public.catio_v2('reopen',jsonb_build_object('game','$retired'),repeat('2',64));"
      fi
    fi
    fifo="$cluster/$kind-$scenario.fifo"; winner_log="$cluster/$kind-$scenario-winner.log"; loser_log="$cluster/$kind-$scenario-loser.log"
    mkfifo "$fifo"
    PGOPTIONS='-c statement_timeout=15000 -c idle_in_transaction_session_timeout=15000' \
      psql -X -qAt -v ON_ERROR_STOP=1 <"$fifo" >"$winner_log" 2>&1 &
    winner_pid=$!
    exec 3>"$fifo"
    printf 'begin;\nset local role anon;\n%s\n\\echo TABLE_RESERVED\n' "$first" >&3
    for attempt in {1..100}; do
      if grep -q '^TABLE_RESERVED$' "$winner_log"; then break; fi
      sleep .05
    done
    grep -q '^TABLE_RESERVED$' "$winner_log" || { cat "$winner_log" >&2; exit 1; }
    PGAPPNAME=catio-table-competing PGOPTIONS='-c statement_timeout=15000' query -c "set role anon; $loser" >"$loser_log" 2>&1 &
    loser_pid=$!
    waited=false
    for attempt in {1..100}; do
      if [[ $(query -c "select exists(select 1 from pg_stat_activity where application_name='catio-table-competing' and wait_event_type='Lock')") == t ]]; then waited=true; break; fi
      sleep .05
    done
    [[ "$waited" == true ]] || { cat "$winner_log" "$loser_log" >&2; exit 1; }
    # A disjoint roster must be able to start while the first transaction is open.
    query -c "set role anon; select public.catio_create_table('$action','{\"target\":75,\"deck_packs\":[\"green\"],\"players\":[{\"id\":\"66666666-6666-4666-8666-666666666666\"},{\"name\":\"Guest\"}]}',repeat('3',64));" >/dev/null
    printf 'commit;\n' >&3
    exec 3>&-
    wait "$winner_pid" || { cat "$winner_log" >&2; exit 1; }; winner_pid=
    if wait "$loser_pid"; then printf 'Overlapping %s %s unexpectedly succeeded\n' "$kind" "$scenario" >&2; exit 1; fi
    loser_pid=
    grep -Fq 'already in an active' "$loser_log" || { cat "$loser_log" >&2; exit 1; }
    [[ $(query -c "select count(*) from blitz_v2.$table where status='active'") == 2 ]]
    query -c "update blitz_v2.$table set status='completed' where status='active'"
    printf '%s concurrent %s and disjoint-start assertions passed\n' "$kind" "$scenario"
  done
done
query <<'SQL'
delete from blitz_v2.rounds where game_id in (select id from blitz_v2.games where host_id in (select id from blitz_v2.players where username like 'table_race_%'));
delete from blitz_v2.participants where game_id in (select id from blitz_v2.games where host_id in (select id from blitz_v2.players where username like 'table_race_%'));
delete from blitz_v2.games where host_id in (select id from blitz_v2.players where username like 'table_race_%');
delete from blitz_v2.farkle_games where host_id in (select id from blitz_v2.players where username like 'table_race_%');
delete from blitz_v2.sessions where player_id in (select id from blitz_v2.players where username like 'table_race_%');
delete from blitz_v2.players where username like 'table_race_%';
SQL
