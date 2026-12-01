# Catio Games — Technical Architecture

Last reviewed: 2026-11-30. Scope: repository main branch; live database and Pages configuration not independently inspected. This is a living document; update alongside implementation changes.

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

## 2. Hosting and DNS
| Host | DNS | Status |
|---|---|---|
| blitz.catioresort.com | GitHub Pages | Existing custom domain recorded in CNAME and README |
| farkle.catioresort.com | CNAME to jtbaldwinii.github.io | DNS added per owner; Pages binding and HTTPS unverified |
| games.catioresort.com | CNAME to jtbaldwinii.github.io | DNS added per owner; Pages binding and HTTPS unverified |

Repository: jtbaldwinii/CatioDutchBlitz, main. The current repository has a single CNAME containing blitz.catioresort.com and a shared index.html. Do not assume multiple custom domains can be bound to one Pages site; decide whether aliases use separate Pages sites or redirects. Preserve the existing Blitz URL. Verify DNS, TLS and routing before marking the other domains operational. Browser sessionStorage is origin-scoped; shared player accounts do not automatically imply cross-domain single sign-on.

## 3. Frontend components
| File | Responsibility |
|---|---|
| index.html | App shell, accessibility regions, dialogs, CSP, versioned static assets |
| style.css | Responsive presentation |
| blitz.js | Shared app controller, authentication UI, RPC transport, state synchronization, Dutch Blitz gameplay, history, leaderboard and profiles |
| farkle.js | Physical/virtual dice gameplay, selection and scoring previews, turns, history, results |
| achievements.js | Derives achievement events from game records, historical recognition, notification eligibility, profile and result awards |
| results-share.js | Canvas-generated PNG result cards, optional player photos, sharing/download |
| supabase/v2-release.sql | Account and scoring migration extending existing v2 database |
| supabase/functional-test.sql | Transactional functional checks for account/scoring rules |

The client stores the application session token in sessionStorage. It polls the room state every three seconds while visible, skipping overlapping reads and busy periods. Game links use query parameters game and id. Static asset versions in index.html must be updated when appropriate to avoid stale client code.

## 4. Backend/API
Browser sends JSON POST requests to Supabase /rest/v1/rpc/ with a public publishable key and application session token. The key is not an authorization secret; database access must be enforced server-side.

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

Logical model (not a complete physical ERD): registered accounts and sessions; invitations/recovery; Dutch Blitz games, participants, rounds and scores; Farkle games and versioned board state with players, turns and rolls; profile data and derived stats. Guest players are game-scoped. The v2 migration uses blitz_v2 and explicitly revokes public/anon/authenticated direct access to its schema/tables/functions; exposes catio_v2 via controlled execute grants. The full current database catalog, RPC signatures, constraints and policies require a separate live read-only review; do not infer their deployment from this migration alone.

## 5. Game rules and data flow
Dutch Blitz: players or authorized host enter played cards and remaining Blitz pile; base score is played cards minus twice remaining Blitz cards. Round completion requires all scores and a qualifying empty pile per README; current rule variants should be checked in server code before changes. Running standings, blitz counts, game history and leaderboards derive from recorded rounds. Farkle: manual and virtual dice modes; tracks scoring selections, rolls, banked points, hot dice, Farkles and forfeited points. Client provides score previews; backend must validate mutations. README documents 500-point opening and 10,000-point final round with additional rounds for tied leaders. Treat current server implementation as authoritative if the README differs.

## 6. Identity and security
Application-managed username/passphrase login and session tokens, not assumed to be Supabase Auth. README documents reusable invitations expiring after four hours, single-use recovery codes, eight-hour admin sessions, and fresh passphrase confirmation for protected operations. Host/admin and player roles determine scoring and management permissions. Client-side permission checks are not a security boundary. index.html restricts content sources using CSP and uses no-referrer. Repository is public: never commit privileged keys, actual passphrases, session tokens, invitations, recovery codes or personal records. Review actual RPC authorization, rate limits, data exposure, input validation, and concurrency before security-sensitive releases; these were not independently audited here.

## 7. Statistics and achievements
Completed results are aggregated per registered player and game type. Tied wins are credited per game rules. Achievements are derived client-side from game records, not assumed to be durable award rows. The module includes historical/launch-boundary logic separating earlier accomplishments from notification eligibility. Result cards include eligible awards; profile views aggregate achievements. Deleting historical games can affect derived results/awards; verify before changing retention semantics. Document scoring-probability definitions, observed denominators and rule variants when extending statistics.

## 8. Operations and release checklist
- Deploy frontend through the existing Pages workflow; verify app load, asset versions and HTTPS.
- Apply database changes as version-controlled migrations; test in an isolated environment first, avoid destructive production changes, and plan recovery.
- Run relevant transactional functional checks; inspect auth, guest/host actions, scoring edge cases, cross-browser behavior, game completion, history and sharing.
- Keep UI scoring previews consistent with backend rules; test concurrent updates and stale state.
- Verify all supported hostnames and origin-specific session behavior.
- Never expose production credentials or player data in logs or public documentation.
- Update this document and README when relevant behavior changes.

## 9. Open architecture items
- Confirm live Supabase schema, RPC definitions, security policies, backup/restore procedures, and migration coverage.
- Verify additional custom domains and select deployment/redirect strategy.
- Reconcile documentation with current rule variants, especially tie behavior and scoring options.
- Review automated test coverage and production monitoring; neither was verified in this review.

## 10. Decision log
| Date | Decision | Reason/status |
|---|---|---|
| 2026-11-30 | Keep architecture documentation in existing shared repository | Both games currently share one app shell and backend |
| 2026-11-30 | Document new hostnames as pending verification | DNS additions alone do not establish Pages routing or TLS |
| 2026-11-30 | Document architecture changes in same change set as implementation | Prevent documentation drift |

