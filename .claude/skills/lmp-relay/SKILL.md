---
name: lmp-relay
description: Rules for LibrarianMP's relay lobby coordinator (relay/): its version, protocol, password and redeploy rules. Use before changing anything in relay/.
---

# LibrarianMP relay

## Rules
- `relay/` is a lobby coordinator (relay 0.5.0, protocol 4; `coord.go` documents the messages at
  its top). It carries every session's traffic (no Steam route since 0.3.67), and names players
  by the `pid` their bridge sends. The relay's own version is `Version` in `relay/server.go`: bump it with any relay
  change (the "Relay image" workflow tags the Docker image with it). Relay changes ship by
  redeploying the relay, not through the mod updater.
- A hello with another `proto` is refused as `relay_version`. Protocol 4 needs mod 0.3.70 or
  later: redeploy the relay when players update to it (older mods can't use it, and 0.3.70 can't
  use an older relay).
- Room codes and privacy: every lobby has a code (`codeAlphabet`, 6 characters) unique among open
  lobbies; a host reopening its lobby asks for its old code back (`room_code` in `lobby_open`).
  Private lobbies never appear in `lobbies` and are joined only with the code. Wrong codes count
  per IP like passwords (`LMP_AUTH_LIMIT`), except a member's resume (`host_pid` with the code),
  which answers `bad_code` whether the code or the pid was wrong, so it reveals nothing.
- `LMP_PASSWORD` is required. Never log message contents or lobby passwords. Relay tests:
  `cd relay && go test ./...` (also run by `scripts/test.sh`).
- The relay forwards and brokers; it never validates or holds gameplay state (host-authoritative,
  docs/PLAN.md §4.3, §7.1). The effective limit is the lowest of the host's `max_players` (default four), the operator's
  `LMP_MAX_PLAYERS` (a ceiling that clamps host requests; not a product limit; default 8 = the provisional safety ceiling in limits.json, never above it; values under 2 or over 8 are corrected at start; not measured, only 4 is tested)
  and the safety ceiling (plan §9.1). Don't change protocol 4 without a stated need in the plan.
