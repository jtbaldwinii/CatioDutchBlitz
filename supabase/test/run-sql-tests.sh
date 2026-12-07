#!/usr/bin/env bash
set -euo pipefail
umask 077

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ -n ${PG_BIN:-} ]]; then
  export PATH="$PG_BIN:$PATH"
fi

for tool in initdb pg_ctl psql; do
  if ! command -v "$tool" >/dev/null; then
    printf 'Install PostgreSQL 17 server tools or set PG_BIN to their bin directory. Missing: %s\n' "$tool" >&2
    exit 2
  fi
done
if [[ $(pg_ctl --version) != *" 17."* ]]; then
  printf 'Use PostgreSQL 17 to match the game database.\n' >&2
  exit 2
fi

cluster=$(mktemp -d /tmp/catio-sql.XXXXXXXX)
cleanup() {
  pg_ctl -D "$cluster/data" -m fast -w stop >/dev/null 2>&1 || true
  rm -rf -- "$cluster"
}
trap cleanup EXIT

# Use only our private Unix socket. Ignore any production connection settings.
unset PGSERVICE PGSERVICEFILE PGHOSTADDR PGOPTIONS PGPASSWORD PGPASSFILE
export PGHOST="$cluster" PGPORT=5432 PGUSER=postgres PGDATABASE=postgres PGSSLMODE=disable
initdb -D "$cluster/data" -U postgres --auth=trust --no-locale --encoding=UTF8 >"$cluster/init.log"
pg_ctl -D "$cluster/data" -l "$cluster/postgres.log" -o "-c listen_addresses='' -k $cluster" -w start >/dev/null

apply() {
  psql -X -v ON_ERROR_STOP=1 -q -f "$1"
}

apply "$root/test/bootstrap.sql"
apply "$root/test/schema-baseline.sql"
apply "$root/farkle-extended-overtime.sql"
apply "$root/simultaneous-tables.sql"
apply "$root/functional-test.sql"
apply "$root/test/permissions.sql"
apply "$root/test/blitz-rounds.sql"
apply "$root/test/simultaneous-tables.sql"
bash "$root/test/table-creation-concurrency.sh" "$cluster"
bash "$root/test/farkle-concurrency.sh" "$cluster"

