# Local PostgreSQL tests

Run `bash supabase/test/run-sql-tests.sh` from the repository root as a normal operating-system user. Use PostgreSQL 17 with `initdb`, `pg_ctl`, `psql`, `pgcrypto`, and `uuid-ossp`. Set `PG_BIN` when the binaries are outside PATH. The runner creates a temporary cluster, uses a private Unix socket, disables TCP, and shuts down and removes its cluster on exit.

## Schema and migration order

1. `bootstrap.sql` creates local equivalents for the Supabase database roles and installs the extensions referenced by the app.
2. `schema-baseline.sql` contains definitions and grants for `public`, `blitz_v2`, and `blitz_private` as of December 1, 2026 after the game-readiness release. It was generated from a schema-only review of the verified application backup, with no table rows or secrets. Historical migrations before this snapshot are already represented in it.
3. The runner applies `farkle-extended-overtime.sql` after the snapshot. Append later application migrations here in deployment order. Keep the baseline and migration list in sync when refreshing the snapshot.
4. The functional, permissions, and Dutch Blitz round suites use fixture data and roll back. The Farkle concurrency suite commits fixture turns across two separate database sessions, then the runner removes the entire local cluster. Each suite reports success. PostgreSQL stops on a failed assertion.

The local tests cover SQL calls, browser-role grants, application session authorization, and game side effects. The Farkle race test observes the competing session waiting on the game lock before letting the winning request commit. It verifies rejection of the stale change and continued play after reading current state. Run `node supabase/test/farkle-client-sync.cjs` separately to check that the client requests and displays fresh state without resubmitting the stale action. Hosted API configuration, Edge Function delivery, production backup operations, and a device-level browser check need separate testing. Cron and notification delivery are disabled in this cluster.


## Simultaneous-table migration

After the overtime migration, the runner applies `simultaneous-tables.sql`. The new lifecycle/permission suite runs in a rolled-back transaction. `table-creation-concurrency.sh` verifies overlapping starts and reactivations across real connections for Blitz and Farkle and verifies disjoint creation while another transaction is open. It removes its committed fixture data before the existing stale-turn race test. The combined workflow runs the entire suite as an unprivileged user in a disposable PostgreSQL 17 container with no network.
