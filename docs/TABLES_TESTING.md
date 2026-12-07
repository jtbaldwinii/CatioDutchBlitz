# Combined Tables and simultaneous-game verification

Status: automated checks passed in CI; SQL migration/release and physical-device verification pending.

## Automated checks

Run `node --test tests/*.test.cjs`, `node supabase/test/farkle-client-sync.cjs`, syntax checks for all game scripts, and `python3 scripts/build-games-pages.py <new-output-directory>`. Run `bash supabase/test/run-sql-tests.sh` with PostgreSQL 17. The dedicated GitHub workflow combines these checks in one job and uses an isolated, network-disabled PostgreSQL 17 container.

SQL coverage includes separate rosters, shared guest names, host-only occupancy, direct legacy RPC overlap rejection, account permissions, exact new IDs, deck markers, isolated Blitz scores, physical/virtual Farkle boards, completion/reopen/undo, cross-type participation, real two-session creation/reactivation races, disjoint starts during a competing transaction, and existing scoring/stale-version regressions. Client coverage includes table identities, action badges, exact deep links, selecting the player's own game, retained explicit selections, unavailable IDs, retained setup, and routing the successful start to its returned ID.

## One coordinated multiplayer/PWA session

Use four test accounts A/B and C/D on separate browser sessions. Use test fixtures or clearly designated disposable games. Do not change an existing social game's roster for testing.

| Check | Expected result | Result |
|---|---|---|
| Two Blitz tables, A/B and C/D | Both appear with the correct roster; each player defaults to their own game | Pending |
| Submit and correct scores at both tables | Only the selected game changes; standings and round completion remain independent | Pending |
| Start a conflicting Blitz roster | Clear rejection; existing tables and scores remain intact | Pending |
| Share and open each table link | Exact intended table opens after sign-in | Pending |
| Refresh, background/resume, close/reopen PWA | Selected active game survives; version matches deployed release | Pending |
| View one table while another ends or updates | View and draft score entry stay on the selected game | Pending |
| Open a cancelled/unavailable table link | Unavailable message; no automatic switch to another game | Pending |
| Two Farkle tables, one physical and one virtual | Rolls, selected dice, turn totals, banking and Farkles affect only their table | Pending |
| Concurrent starts sharing a registered player | One succeeds; the other rejects overlap without partial creation | Pending |
| Finish and rematch one table | Other table continues; new game opens by its returned ID | Pending |
| Reopen Blitz / undo completed physical Farkle | Allowed for an available roster; rejected if a player is in another active same-type table | Pending |
| Readiness and opted-in turn alerts | Correct roster and exact table link; no alert sent for the other table | Pending |
| Shared guest name at separate tables | Allowed; no identity collision | Pending |
| Existing completed history and leaderboard | Preserved across all tables | Pending |

Record date, release ID, platform/browser, and results when this session is performed. Passing automated checks does not complete this device checklist.
