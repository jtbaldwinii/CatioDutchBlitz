# Flip 7 Online backlog

Living backlog; update status and acceptance criteria as features are implemented and tested. Priorities below are proposed implementation order, not delivery dates.

## P0 — beta reliability
- [ ] Before beta graduation, identify and preview all designated online test games for owner approval; remove only approved test records and recompute/exclude derived stats, leaderboards and achievements. Preserve accounts and all legitimate manual/online game records. Do not purge automatically.
- [ ] Verify live deployment and signed-in multi-device game from lobby to final results.
- [ ] Verify private store permissions, approved-account authorization, nonparticipant denial, hidden deck confidentiality, concurrent writes and retries.
- [ ] Expand rules fixtures: initial deal, nested Flip Three, deferred action cards, Second Chance transfer, deck conservation/reshuffle, ties and two-player play.
- [ ] Verify reconnect, polling races, duplicate commands, stale revisions and multiple independent games.
- [ ] Regression test locked creator selection and rematches in Blitz, Farkle and both Flip 7 modes.
- [ ] Collect tester feedback on layout, turn visibility, targeting, animation timing and score consistency.
- [ ] Keep deployed Edge Function and database migration source reproducible in repository.
- [ ] Verify two-player recommendation in both Flip 7 setup screens; retain two-player online support.

## P1 — agreed feature completion
- [ ] Separate Online Play (invitations, your turn, in progress) from Online History (completed games, participants, date, winner, score, round results and rematch).
- [ ] Proposed permanent Test Game flag at creation, visibly labeled, excluded from competitive stats, leaderboards and achievements; allow authorized cleanup.
- [ ] Individual bust probability toggle, off by default, persisted across devices; compute only from public information, account for Second Chance, record decision risk for stats.
- [ ] Configurable server-enforced turn timer, off by default; define expiry behavior for targeting.
- [ ] Full event-driven card animations (deal, flip, hold, bust, Freeze, Second Chance, Flip Three, Flip 7 and results); ordered replay and reduced-motion support.
- [ ] Original Catio MCM card artwork; prominent turn indicator and compact game activity log.
- [ ] Per-player animation speed, optional sound (off by default) and haptics.
- [ ] Separate manual and online leaderboards, plus combined view and profile stats; distinguish human-only and computer-assisted results when bots arrive.
- [ ] Online game history, detailed final results, rematch and share image.
- [ ] Disconnect recovery, host force-hold and host transfer rules; no joining mid-game.
- [ ] Authenticated realtime delivery with polling fallback; direct game links and invitation/turn notifications.

## P2 — enhancements
- [ ] Computer opponents: host can add virtual seats to a game, including two humans plus a bot; support solo practice with bots as a proposed extension. Server executes bot decisions using only public game state, never future deck order; target action cards legally and respect readiness/timer rules. Difficulty levels proposed; separate bot-assisted competitive stats. Human participants still require registered accounts.
- [ ] Online achievements: Flip 7, 100-point hand, Second Chance save, Freeze eventual winner, successful high-risk hit, high-value bust, comeback, win without busting. Validate thresholds and award rules.
- [ ] Gameplay analytics: hit/hold choices, risk at decision, bust losses, action targeting and card frequency.
- [ ] Spectator mode with no move permissions or private deck access.

## Baseline implemented, verification ongoing
Core engine and initial 10-test CI suite, registered-player lobby, server-side deck and moves, private persistence, independent games, basic card animation, polling, readiness and host override, results. Manual scorekeeping retained. Do not treat implementation as end-to-end acceptance.

## Decisions
Three or more players recommended; two-player competitive play supported. Default target 200. One authenticated human per device. No undo after reveal. Computers are deferred, not omitted from the roadmap.
