# Catio Games Technical Architecture

Reviewed December 1, 2026 against [the shared application source](https://github.com/jtbaldwinii/CatioDutchBlitz/tree/eb7fad8e6fdbec2e105ec8932a201433ed113eb9), public DNS and HTTPS probes, and read-only Supabase catalog and function inspection. Sections 1–8 describe observed behavior and operating procedures. Section 9 tracks remaining work.

## 1. System context
Catio Games is a shared browser application for Dutch Blitz and Farkle, with a common player directory, profile, history, and game room. It is hosted as static assets on GitHub Pages and uses Supabase PostgreSQL RPC endpoints as its backend. No separate application server is required by the current frontend.

```mermaid
flowchart TD
  B[Player browser] --> P[GitHub Pages static app]
  P --> J[Shared JavaScript application]
  J --> D[Dutch Blitz]
  J --> F[Farkle]
  J --> A[Achievements and result sharing]
  J -->|HTTPS RPC| S[Supabase public RPC functions]
  S --> DB[(PostgreSQL / private application schema)]
```

## 2. Hosting, DNS, and the games portal

| Host | DNS observed | HTTPS observed |
|---|---|---|
| `blitz.catioresort.com` | CNAME to `jtbaldwinii.github.io` | HTTP redirected to HTTPS. HTTPS returned 200 and served both game scripts. |
| `farkle.catioresort.com` | CNAME to `jtbaldwinii.github.io` | HTTP redirected to HTTPS. The HTTPS entry page opened the Games Farkle route. |
| `games.catioresort.com` | CNAME to `jtbaldwinii.github.io` | HTTP redirected to HTTPS. HTTPS served the same app assets as Blitz. |

All three CNAME answers had a 3,600 second TTL. GoDaddy is the reported DNS management interface. The [repository CNAME](../CNAME) declares the Blitz hostname and [README](../README.md) identifies `main` as the Pages source. The Pages settings confirm that Blitz deploys from `main` at the repository root with HTTPS enforced.

The [CatioGames deployment repository](https://github.com/jtbaldwinii/CatioGames) publishes the same static app at `games.catioresort.com`, the selected PWA origin. Source code for both games remains in this repository. The Games deployment workflow builds this repository’s `main` hourly and supports manual runs. Blitz publishes directly from this repository. The [CatioFarkle repository](https://github.com/jtbaldwinii/CatioFarkle) publishes a static entry page that opens `https://games.catioresort.com/?game=farkle`. Games publishes through GitHub Actions and Farkle publishes from the root of its `main` branch. Both app origins use the same backend. Browser `sessionStorage` is origin-scoped, so players sign in separately when moving from Blitz to Games.

## Games PWA

The [Games build script](../scripts/build-games-pages.py) copies only browser assets and adds the manifest, home-screen icons, and service worker registration to the Games HTML. Blitz serves the original HTML. The manifest establishes one standalone app for both games with a root start URL and scope. The service worker keeps only a static offline page in Cache Storage. It tries the network for same-origin navigation and shows the offline page on network failure. Application requests and authenticated game data remain online. When editing the offline page, increment the cache version in `pwa/sw.js`.

[Publish Catio Games](https://github.com/jtbaldwinii/CatioGames/actions/workflows/games-pages.yml) builds a single source commit and publishes the artifact using the destination repository's Pages permissions. Use Run workflow for an immediate release. Verify the app on both hostnames and confirm installation, icon rendering, and launch on iPhone Safari and Android Chrome. Native device installation and opt-in push notifications are follow-up work until verified and implemented respectively.

### Remembered device sign-in

The Games build offers opt-in remembered sign-in using an origin-scoped browser storage record containing only an opaque session token and its expiry. A dedicated RPC reuses the normal login path and caps the server session at seven days, while retaining the existing eight-hour limit for administrators. Expiry does not extend with use. The Games browser checks the recorded expiry before restoring the token, and the server validates the session on normal requests. Sign-out revokes the server session and clears the matching local record. Passphrase changes, recovery, and disabling an account retain their existing session revocation rules. Blitz and Games have separate origins, and installed/web storage sharing depends on the browser platform. The app keeps existing fresh-passphrase checks for protected actions. Email confirmation is tracked separately in [issue #10](https://github.com/jtbaldwinii/CatioDutchBlitz/issues/10).

### Opt-in Farkle turn notifications

Production delivery uses a 15-second Supabase Cron schedule to check for queued handoffs. The private VAPID key and scheduler credential are stored in Supabase. The published browser module includes the corresponding public key. End-to-end delivery on a physical device remains to be verified. The Games profile shows status from both browser permission and server enrollment for the current device and session. A player can disable notifications or request one test push per minute for their enrolled device without starting a game. The database records a pending handoff when the active Farkle seat changes. A protected Edge Function claims eligible notifications and sends Web Push. The Games service worker opens the exact Farkle game on click. Browser RPC grants cover subscription management, and only the service role can claim deliveries or remove expired endpoints. No signed-in game data goes into the notification body.

See the [rollout steps](../supabase/functions/farkle-turn-push/README.md) for provisioning, expiry, limitations, and verification.

### Player presence and game readiness

Both games use the same game-scoped presence RPC. A rostered player’s visible game view sends a heartbeat about every 12 seconds. After 45 seconds without a heartbeat, the roster shows that player as away. Guests are shown separately and the host can continue play regardless of readiness. Only the host or current roster can read the roster state. A player can mark themselves ready while viewing the game.

The host can announce readiness once per active game. The existing push dispatcher claims the announcement and delivers it to eligible opted-in rostered accounts other than the host. The service worker opens the specific game. Pending alerts expire after two minutes and completed or deleted games are excluded from delivery. Presence rows are cleared when the game ends. A signed-in lobby heartbeat lets eligible roster views mark a player online elsewhere. The database retains only the latest room heartbeat for each account. The roster displays an all-ready status without an extra push.

## 3. Frontend components
| File | Responsibility |
|---|---|
| [index.html](../index.html) | App shell, accessibility regions, dialogs, CSP, versioned static assets |
| [style.css](../style.css) | Responsive presentation |
| [blitz.js](../blitz.js) | Shared app controller, authentication UI, RPC transport, state synchronization, Dutch Blitz gameplay, history, leaderboard and profiles |
| [farkle.js](../farkle.js) | Physical/virtual dice gameplay, selection and scoring previews, turns, history, results |
| [achievements.js](../achievements.js) | Derives achievement events from game records, historical recognition, notification eligibility, profile and result awards |
| [results-share.js](../results-share.js) | Canvas-generated PNG result cards, optional player photos, sharing/download |
| [supabase/v2-release.sql](../supabase/v2-release.sql) | Account and scoring migration extending existing v2 database |
| [supabase/functional-test.sql](../supabase/functional-test.sql) | Transactional functional checks for account/scoring rules |

The client stores the application session token in sessionStorage. It polls the room state every three seconds while visible, skipping overlapping reads and busy periods. Game links use query parameters game and id. Static asset versions in index.html must be updated when appropriate to avoid stale client code.

## 4. Backend/API
Browser sends JSON POST requests to Supabase /rest/v1/rpc/ with a public publishable key and application session token. The publishable key identifies the project. Server-side checks authorize application actions.

| RPC | Purpose observed in client routing |
|---|---|
| catio_v2 | Default application actions |
| catio_room_state | Shared state retrieval |
| catio_farkle | Farkle actions |
| catio_profile_photo | Profile photo |
| catio_start_with_decks | Start Dutch Blitz with deck selection |
| catio_end_game | Finish/cancel Dutch Blitz |
| catio_delete_game | Delete game |
| catio_set_deck | Assign deck |

Live catalog, project `CatioDutchBlitz` (Postgres 17, Ohio):

| Schema and tables | Relationships and state |
|---|---|
| `blitz_v2.players`, `sessions`, `invitations`, `recovery`, `login_attempts` | Shared UUID player identity, unique username, account status and admin flag, profile data, hashed credentials or tokens and expiry, login throttling records. Sessions and recovery reference players. |
| `blitz_v2.games`, `participants`, `rounds`, `scores`, `score_audit` | Games reference the host. Participants belong to a game and optionally to a registered player, with game-scoped guests and deck assignments. Rounds are keyed by game and round number. Scores reference the round and participant in the same game and record the submitting account. Audit rows record score changes and the actor. |
| `blitz_v2.farkle_games` | One row per game with host, status, timestamps, version, current JSONB board, previous board, and soft-deletion metadata. The board holds the roster, turns, rolls, and completion state. |
| `blitz_private.audit`, `secret`, `state` | Legacy state and audit. Legacy `blitz_read` and `blitz_write` lack browser-role execute privileges. |

All 14 application tables across the two private schemas had RLS enabled, no row policies, and no effective SELECT/INSERT/UPDATE/DELETE table privileges for `anon` or `authenticated`. The public schema had no application tables. Both browser roles can execute the listed `catio_*` RPCs and the supporting `catio_state_with_profile` function. These are `SECURITY DEFINER` functions. The application session and server-side guards inside the RPCs are therefore the authorization boundary for application actions.

## 5. Game state, scoring, and synchronization

- **Dutch Blitz.** The scoring RPC locks the game row, validates the round, and upserts one score per game, round, and participant. Players can submit their own score and the host can enter scores for the roster, including guests. Points equal played cards minus remaining Blitz cards times the configured penalty (1 or 2, default 2). The round finalizes once all scores are submitted for a roster of at least two participants and exactly one participant has an empty Blitz pile. The server completes the game when the leading total reaches the game target. [Scoring rules](../supabase/game-scoring-rules.sql)
- **Farkle.** Manual mode records reported scoring rolls. Virtual mode validates kept positions against the current dice and computes the credited score on the server. The state machine tracks rolls, hot dice, banking, lost points on a Farkle, final-turn order, and tie rounds. The first bank requires 500 points. Reaching 10,000 starts final turns. The per-game `endgame_rule` is stored in the JSONB board. Standard uses the existing final queue and tiebreak rounds, including for historical boards without the field. Extended Overtime rebuilds the challenge queue in seating order whenever a challenger becomes the sole leader. Ties complete the remaining queue before tied leaders get a tiebreak. A sole lead in a tiebreak restarts the full challenge queue in Extended Overtime. Physical and virtual actions use the same endgame transition. Mutations lock the game row and compare the client-supplied version with the persisted version. The server rejects a stale action and the client immediately fetches and displays the current game. Players choose their next action against that fresh state. A saved previous board supports undo. [Farkle migrations](../supabase)
- **Live updates.** The signed-in client polls `catio_room_state` every three seconds while visible, skips overlapping or busy reads, and requests a refresh when visibility changes. Supabase Realtime subscriptions are absent from the client sync path. Game links use `game` and `id` query parameters. [Client controller](../blitz.js)

## 6. Identity and security

The application manages username/passphrase authentication and opaque session tokens. PostgreSQL verifies passphrase hashes and stores session token digests. The inspected login function issues eight-hour admin sessions and 30-day player sessions, with the browser token stored in `sessionStorage`. Reusable invitations expire after four hours and single-use recovery codes after 24 hours. Login attempts are rate-limited and repeated failures can temporarily lock the account. Sensitive administrative actions recheck the passphrase. Review RPC actor, role, and game membership checks when changing any privileged path.

The static shell sets a CSP with same-origin scripts and styles and a pinned Supabase connection origin. Use the browser publishable key only for client access. Keep privileged keys, tokens, passphrases, invitation and recovery codes, and private player data out of public documentation and logs. [App shell](../index.html)

## 7. Statistics and achievements
Completed results are aggregated per registered player and game type. Tied wins are credited per game rules. The client derives achievements from game records. The module includes historical/launch-boundary logic separating earlier accomplishments from notification eligibility. The six achievement illustrations are shared by live celebrations, profile badges, completed-game summaries, and result-card PNGs. Profile views aggregate achievements, while result cards use the existing eligibility rules. Text labels remain usable if an illustration fails to load. Deleting historical games can affect derived results/awards; verify before changing retention semantics. Document scoring-probability definitions, observed denominators and rule variants when extending statistics.

## 8. Operations and release checklist
- Publish frontend changes through GitHub Pages from `main`. Verify the app shell, linked assets, HTTPS and redirects. For domain incidents, check DNS, the Pages hostname binding, and certificate coverage in that order.
- Apply database changes as version-controlled migrations; test in an isolated environment first, avoid destructive production changes, and plan recovery.
- Run the [local SQL suites](../supabase/test/README.md) against a disposable PostgreSQL 17 cluster reconstructed from the schema-only baseline and later app migrations. They cover functional scoring and account workflows and check browser-role permissions. Smoke-test game synchronization and sharing with two browser sessions.
- Keep UI scoring previews consistent with backend rules; test concurrent updates and stale state.
- Verify all supported hostnames and origin-specific session behavior.
- Never expose production credentials or player data in logs or public documentation.
- Update this document and README when relevant behavior changes.

## 9. Backlog and verification gaps

- Verify opt-in Farkle push with two signed-in players on installed phones, including notification taps, opt-out, and physical-device coverage.
- Maintain the [local schema baseline and migration list](../supabase/test/README.md) as the hosted application schema evolves. A full Supabase platform recreation, including secrets, Cron and Edge Functions, is a separate operational procedure.
- Set up off-site daily encrypted exports and verify a recovery drill. The Free project has no Supabase scheduled backups. See [database backup operations](DATABASE_BACKUPS.md).
- Keep the two-session Farkle and Dutch Blitz round completion regression checks current. Verify device-level scoring and synchronization when changing related UI.

## 10. Decision log
| Date | Decision | Reason/status |
|---|---|---|
| 2026-11-30 | Keep architecture documentation in existing shared repository | Both games currently share one app shell and backend |
| 2026-11-30 | Track additional hostnames separately from the deployed game room | DNS, Pages binding, and certificate coverage have independent status |
| 2026-11-30 | Document architecture changes in same change set as implementation | Prevent documentation drift |
| 2026-12-01 | Use Games as the canonical PWA origin with a Farkle entry point | Keep the established Blitz deployment and publish both games from one source repository |

The Games build fingerprints the shell and published assets and puts that release ID in the HTML, script and stylesheet URLs, and version.json. The PWA checks the deployed ID on launch, resume, reconnect and every five minutes while visible. Players can also check manually. Reloading an available release is player-initiated to protect in-progress score entry. The service worker bypasses the HTTP cache on navigation.


## Table lobby — December 7, 2026

Games now starts on **Tables** after sign-in or session restore; the standalone Blitz hostname keeps its existing start page. The lobby projects active Blitz, Farkle, manual Flip 7, and online Flip 7 sessions into a shared table descriptor (`type:id`, game ID, roster, membership, status, pending action, exact resume URL). It owns no game state and starts no games. Your tables appear first, with action badges; other active tables already returned by existing server permissions appear in a collapsed section. Completed/cancelled sessions are excluded. Online list failures are displayed separately from the room sync state.

`tables.js` provides the adapters and lobby; `tables.css` supplies responsive cards. Both are included in the normal shell and Games fingerprinted build. `?game=blitz|farkle|flip7|flip7-online&id=...` routes to the corresponding exact session. Selected active IDs survive refresh for Blitz, Farkle and manual Flip 7. Online table summaries reuse the existing session-scoped list and polling guard at five-second lobby intervals, without capturing card animations. Existing gameplay mutations, scoring and server authorization remain in their game modules.

Decision: retain existing game IDs rather than create a parallel tables database or infer a global current game. This is an incremental projection for eventual group-scoped tables. **Friend groups, new visibility grants, table lifecycle management, and lifting existing game-type concurrency constraints are not implemented here.** The current room API still determines which sessions a user may see. Before private groups ship, enforce membership filtering on the server and introduce group/table lifecycle metadata and audit. Same-type concurrency without friend groups is described below and preserves current shared-room visibility. UI membership sorting is not an authorization boundary.

Validation: the table lobby CI covers all four adapters, membership, ended-game exclusion, pending-action ordering, deep links, retained selection, JavaScript syntax and the Games build. Physical-device/PWA navigation and live multi-player smoke testing remain release verification gaps until explicitly exercised.

## Simultaneous same-type tables — implementation pending release

December 7, 2026, issue #13: separate registered rosters may play multiple active Dutch Blitz games and multiple active Farkle games. Physical and virtual Farkle share one occupancy category. A registered account may participate in one active table per type; the host also counts when not seated. Guest names belong only to their table. Existing cross-type participation and shared-room visibility are unchanged. Friend groups remain deferred.

`supabase/simultaneous-tables.sql` replaces the two global active-game indexes with a private, RLS-enabled `active_table_players` reservation table. Its unique `(game_type, player_id)` key arbitrates concurrent starts and reactivations. Lifecycle and roster triggers maintain claims in the same transaction, including calls from legacy RPCs, completion, cancellation, deletion, Blitz reopening, and Farkle undo. Rejected overlap rolls back the entire action. Each game's row serializes roster changes; unique reservations prevent snapshot-based overlap races. Disjoint tables do not take a global gameplay lock. Browser and service roles have no direct reservation-table or helper access.

`catio_create_table` authenticates the session, delegates to the existing start/deck/rules RPCs, and returns the exact new `game_id`. Host occupancy guarantees one active game of that type for its lookup. Existing scoring, dice, turn-version checks, presence, and push endpoints retain their game-ID boundaries. Starting is not an idempotent retry API: after a lost response, return to Tables and resume the existing table; an overlapping retry is rejected.

The client starts new Blitz/Farkle tables from the lobby, marks accounts already occupied in that game type, defaults to the signed-in player's active table, and retains explicit selections and the setup screen during polling. An unavailable explicit selection shows an unavailable-table message instead of substituting a different game. Creation opens the returned ID. Opening a table replaces the address-bar game parameters so refreshing a shared link after switching resumes the selected table; navigation/setup clears stale routing parameters. Rematches and reopening consider only conflicting rosters. Administrators retain existing per-game powers; occupancy is not privacy or a new authorization grant.

### Rollout and recovery

1. Run the combined Node/lobby/client/build checks and disposable PostgreSQL 17 suites. The race suite observes two connections competing for the same roster during start and reactivation, while a disjoint start succeeds before the first transaction commits.
2. Apply the SQL migration atomically before publishing the matching frontend. Its locks briefly pause writers during installation. It preserves existing games and backfills reservations; unexpected preexisting overlaps abort installation. Do not resolve overlap by deleting games.
3. Publish frontend assets and verify `version.json`. Older clients remain protected by database triggers, but should update to select multiple tables correctly.
4. Perform the combined multiplayer/PWA checklist in `docs/TABLES_TESTING.md`. Physical-device results remain outstanding until performed.

If frontend rollback is needed, leave the compatible reservation migration installed. Once multiple games are active, restoring the global unique indexes requires all but one active game of each type to be ended through normal host controls. Do not restore those indexes or remove reservations automatically. No production migration or release has been performed for this change yet.

Automated validation: the combined Node/lobby, stale-client, syntax/build, PostgreSQL 17 functional/permission/lifecycle, and two-session start/reactivation/stale-turn checks passed in CI. Physical-device/multiplayer checks remain pending.
