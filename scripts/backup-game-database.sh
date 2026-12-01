#!/usr/bin/env bash
set -euo pipefail
umask 077

if [[ $# != 1 ]]; then
  printf 'Usage: %s BACKUP_DIRECTORY\n' "$0" >&2
  exit 2
fi
: "${PGHOST:?Set PGHOST to the Supabase database or session pooler host}"
: "${PGUSER:?Set PGUSER to the database login}"
: "${CATIO_BACKUP_RECIPIENT:?Set CATIO_BACKUP_RECIPIENT to the public age recipient}"
case "$CATIO_BACKUP_RECIPIENT" in
  age1*) ;;
  *) printf 'Use a native age public recipient.\n' >&2; exit 2 ;;
esac

for tool in pg_dump age; do
  if ! command -v "$tool" >/dev/null; then
    printf 'Missing required tool: %s\n' "$tool" >&2
    exit 2
  fi
done

destination=$1
mkdir -p -- "$destination"
timestamp=$(date -u +%Y%m%dT%H%M%SZ)
archive="$destination/catio-games-$timestamp.dump.age"
temporary=$(mktemp "$destination/.catio-games-XXXXXXXX")
trap 'rm -f -- "$temporary"' EXIT

export PGDATABASE="${PGDATABASE:-postgres}" PGPORT="${PGPORT:-5432}"
export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-15}"
pg_dump --no-password --format=custom --no-owner --lock-wait-timeout=5s \
  --schema=public --schema=blitz_private --schema=blitz_v2 \
  --exclude-table-data='blitz_v2.sessions' \
  --exclude-table-data='blitz_v2.invitations' \
  --exclude-table-data='blitz_v2.recovery' \
  --exclude-table-data='blitz_v2.login_attempts' \
  --exclude-table-data='blitz_v2.turn_push_subscriptions' \
  --exclude-table-data='blitz_v2.turn_push_events' \
  --exclude-table-data='blitz_v2.turn_push_tests' \
  --exclude-table-data='blitz_v2.room_presence' \
  --exclude-table-data='blitz_v2.game_presence' \
  --exclude-table-data='blitz_v2.game_ready_announcements' |
  age --encrypt --recipient "$CATIO_BACKUP_RECIPIENT" > "$temporary"

if [[ ! -s "$temporary" ]]; then
  printf 'The encrypted archive is empty.\n' >&2
  exit 1
fi
if ! ln -- "$temporary" "$archive"; then
  printf 'Could not publish the archive for %s.\n' "$timestamp" >&2
  exit 1
fi
printf 'Saved encrypted game database archive: %s\n' "$archive"
