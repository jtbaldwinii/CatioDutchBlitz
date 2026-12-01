# Local PostgreSQL tests

Run `bash supabase/test/run-sql-tests.sh` from the repository root as a normal operating-system user. Use PostgreSQL 17 with `initdb`, `pg_ctl`, `psql`, `pgcrypto`, and `uuid-ossp`. Set `PG_BIN` when the binaries are outside PATH. The runner creates a temporary cluster, uses a private Unix socket, disables TCP, and shuts down and removes its cluster on exit.

## Schema and migration order

1. `bootstrap.sql` creates local equivalents for the Supabase database roles and installs the extensions referenced by the app.
2. `schema-baseline.sql` contains definitions and grants for `public`, `blitz_v2`, and `blitz_private` as of December 1, 2026 after the game-readiness release. It was generated from a schema-only review of the verified application backup, with no table rows or secrets. Historical migrations before this snapshot are already represented in it.
3. The runner applies `farkle-extended-overtime.sql` after the snapshot. Append later application migrations here in deployment order. Keep the baseline and migration list in sync when refreshing the snapshot.
4. The existing functional suite and the permissions suite each use fixture data and roll back their changes. A success message appears for each suite. PostgreSQL stops on the first failed assertion.

The local tests cover SQL calls, browser-role grants, application session authorization, and game side effects. Hosted API configuration, delivery through Edge Functions, production backup operations, and two-browser timing need separate checks. Cron and notification delivery are disabled in this cluster.
