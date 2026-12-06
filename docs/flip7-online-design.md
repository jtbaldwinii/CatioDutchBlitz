# Flip 7 Online — implementation contract

## Accepted product decisions
- Preserve manual physical-card scorekeeping as an independent mode.
- Registered players only; one authenticated player per device.
- Multiple independent games may run simultaneously.
- Round intermission: all players ready, with host override.
- Configurable turn timer, disabled by default.
- Computer opponents deferred; engine actors must be extensible.
- Separate physical and online leaderboards, plus combined profile statistics.
- Individual bust-risk preference, off by default, persisted per player. Calculate from public information only; never reveal future deck order.

## Architecture
Server owns shuffle, deck, draws, turns, scoring and action resolution. Each game has its own locked transactional state, revision, and idempotent move IDs. Clients render accepted events and may replay missed events after reconnecting. Never serialize the deck or private random state. Use authenticated RPCs consistent with existing Catio sessions; private tables with no direct client grants. Polling fallback and authenticated real-time delivery are separate implementation milestones.

## Rules and interaction
Use official Flip 7 rulebook (https://rules.dized.com/game/dPDRM857TU-BFRF7LzGE0g/flip-7) and publisher FAQs (https://theop.games/pages/flip-7-faqs). Validate deal and action ordering, duplicate handling, Second Chance transfer, Freeze, Flip Three chains, reshuffle, seven distinct numbers and target-score ties before enabling public gameplay. Default target 200. MCM original card visuals, event-driven deal/flip/freeze/bust animations; reduced motion. No undo after reveal. Host can force hold after disconnect under documented rules. Spectating, notifications and computer players are later increments.

## Release gates
1. Deterministic rules fixtures and concurrent command tests.
2. Access-control tests: unauthorized moves, stale revisions, duplicate commands, deck confidentiality.
3. Two-device lobby, reconnect, action resolution, readiness and timer tests.
4. Physical Flip 7 and other games regression checks.
5. Production publishing and live verification.
