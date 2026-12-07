# Catio Dutch Blitz 2.0

The app is served by GitHub Pages from `main` at [blitz.catioresort.com](https://blitz.catioresort.com). Serve the repository over HTTP to run the frontend locally. Separate GitHub Pages deployments for the Games portal and Farkle entry point are described in the architecture.

Players register with a reusable invitation code issued by a site administrator that expires after four hours. Players can sign in with their username and personal passphrase as soon as they redeem a valid invitation. Site administrator sessions expire after eight hours. Account status changes, invitation issuance, recovery-code issuance, and permanent game deletion require a fresh passphrase. Recovery codes are single-use. The game creator can enter scores for anyone on their roster, including guests. A round finishes after all scores arrive and exactly one player has an empty Blitz pile. Scores use played cards minus the Blitz cards left multiplied by the game penalty (1 or 2, default 2). The leaderboard groups completed results by registered account and credits tied winners.

The configured Supabase project keeps player data in `blitz_v2`. The browser calls Supabase RPCs with the publishable key and its game session token. It checks for changes every three seconds while the tab is visible. The migration in `supabase/v2-release.sql` extends the preexisting v2 scoring and account schema.

The game room includes Farkle alongside Dutch Blitz. Farkle records scoring rolls, hot dice, banked turns, and forfeited points. The server enforces the 500-point opening minimum and begins final turns at 10,000. Choose **Standard Final Round** (the default) or **Extended Overtime** at setup. In Extended Overtime, each new sole leader gives every other player another challenge in seating order. If the queue ends in a tie, tied leaders play a tiebreak. Rematches keep the selected rule. Both games offer a shareable PNG result card, with optional profile photos. No messages are sent automatically.

## Resume an active table

The Games landing page opens **Tables**, showing your active games across Dutch Blitz, Farkle, manual Flip 7 and Flip 7 Online. Choose **Resume table** to open that specific session. Your turn or missing-score/ready actions are highlighted. Other active tables already visible in the shared room are collapsed below your games. Completed games remain in each game's history. Use the **Tables** navigation button to switch games. Existing game setup controls remain below the lobby.

This lobby prepares stable table identities and links for the future grouped-table design; private friend groups and additional concurrent-game creation are separate work.

## Install Catio Games

Open [games.catioresort.com](https://games.catioresort.com) on your phone. On iPhone in Safari, choose Share, Add to Home Screen, then Open as Web App. On Android in Chrome, open the browser menu and choose the install option. Launch Catio Games from the black-cat icon. Both games require a connection.

In Catio Games, select **Remember this device** when you sign in to stay signed in for up to seven days. Administrator sign-ins remain limited to eight hours. Use **Sign out** to remove the saved session. Sensitive actions still require confirmation.

In an active game, **Game readiness** shows who has opened the game and who marked themselves ready. The host can use **Notify players to join** to send an invitation to rostered players who enabled app notifications. Guests are managed by the host.

## Run the SQL tests locally

Install PostgreSQL 17 server tools with the `pgcrypto` and `uuid-ossp` extensions, then run:

```sh
bash supabase/test/run-sql-tests.sh
```

If PostgreSQL is installed but its commands are outside your PATH, set `PG_BIN` to its `bin` directory. The runner creates an empty database on a private local socket, loads the schema baseline and subsequent app migrations, and runs the functional, permissions, and scoring suites. It uses fixture records and removes the disposable database on exit. It does not require Supabase credentials, a network listener, or a production database connection.

To verify that the Farkle client refreshes immediately when the server rejects a stale action, also run `node supabase/test/farkle-client-sync.cjs` with Node.js 18 or newer.

When changing the database, add subsequent application migrations to the runner in rollout order and add relevant permission assertions. See [the local SQL test setup](supabase/test/README.md) for what the baseline includes.

## Technical documentation

See [the living technical architecture](docs/ARCHITECTURE.md) and [AGENTS.md](AGENTS.md) for documentation maintenance requirements.


## Upcoming: simultaneous tables

The implementation for issue #13 allows separate rosters to run multiple Dutch Blitz or Farkle games at once. Start a game from **Tables → Play a game** and resume any existing table from its card. A registered player or host can occupy one active table per game type; physical and virtual Farkle count together. Guests are local to each table. The room remains shared and does not provide friend-group privacy.

This change is pending its database migration and release. The combined automated and multiplayer/PWA verification plan is in [Tables testing](docs/TABLES_TESTING.md).
