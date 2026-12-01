# Catio Games database backups

The Supabase Free project had no scheduled provider backups when checked December 1, 2026. The encrypted logical export below is a proposed replacement. The first production export, its schedule, and a restore drill are pending in [issue #12](https://github.com/jtbaldwinii/CatioDutchBlitz/issues/12).

## Coverage

The export contains application schema and data in `public`, `blitz_v2`, and `blitz_private`, including player profiles and password hashes, Dutch Blitz rounds and scores, Farkle boards and history, and legacy state. It skips rows for sessions, invitations, recovery codes, login attempts, device push subscriptions, pending alerts, and presence. Players sign in and enroll in push again after recovery. Supabase platform settings, extension setup, Edge Function secrets, and Vault are configured separately. The archive needs restricted access even though it is encrypted.

## Setup and first export

- Install PostgreSQL client tools compatible with the server version and the age encryption tool. Use the Supabase dashboard's database connection settings. The session pooler works when the machine cannot reach the direct connection.
- Keep the connection password in a protected PostgreSQL password file outside the repository. Set `PGPASSFILE` if using a dedicated file. Never put passwords in a connection command, source file, or job log.
- Generate a dedicated age key pair. Keep the private recovery key in a password manager or another protected location separate from the archives. Set `CATIO_BACKUP_RECIPIENT` to the public recipient only.
- Configure `PGHOST`, `PGPORT`, `PGDATABASE`, and `PGUSER` from the connection settings. Run `scripts/backup-game-database.sh /path/to/private-synced-directory`. The dump streams directly into encryption and publishes a file only after both commands succeed.
- Verify the encrypted archive reached the private off-site destination. The daily Mac job is scheduled for 2:15 a.m. Central. Verify that the first unattended archive syncs and flag a missing export after 26 hours.

## Retention

Retain daily archives from the most recent seven calendar days and the latest successful archive in each of the previous 12 calendar months. A month with no successful archive has no monthly recovery point. Evaluate dates in America/Chicago. Review the archive list before enabling automated cleanup.

## Isolated recovery drill

1. Use a separate, empty compatible PostgreSQL or Supabase instance with no production traffic. Recreate the roles expected by the app, install its required extensions, and apply platform settings as needed. Leave notification dispatch and any outgoing integrations disabled during the drill.
2. Decrypt a copy using the recovery identity and pipe it into `pg_restore --exit-on-error --no-owner --dbname=TEST_DATABASE`. Use connection settings for the test database and confirm its host before restoring. PostgreSQL creates a default `public` schema in a new database. If that schema already exists and is empty, remove it in the isolated test database before restoring so the archive can recreate it. Never remove it from production. Keep the recovery identity and decrypted data out of logs and shared folders.
3. Compare source and restored counts for players, Blitz games, rounds, scores, and Farkle games using the same recovery point where available. Open sample restored history and confirm scores and app permissions. Record the recovery point and time taken. Arrange secure disposal of the test copy after the drill.
