---
name: lmp-relay
description: Rules for LibrarianMP's relay lobby coordinator (relay/): its version, protocol, password and redeploy rules. Use before changing anything in relay/.
---

# LibrarianMP relay

## Rules
- `relay/` is a lobby coordinator (relay 0.4.0, protocol 3; `coord.go` documents the messages at
  its top). It carries every session's traffic (no Steam route since 0.3.67), and names players
  by the `pid` their bridge sends. The relay's own version is `Version` in `relay/server.go`: bump it with any relay
  change (the "Relay image" workflow tags the Docker image with it). Relay changes ship by
  redeploying the relay, not through the mod updater.
- A hello with another `proto` is refused as `relay_version`. Protocol 3 needs mod 0.3.67 or
  later: redeploy the relay when players update to it (older mods can't use it, and 0.3.67 can't
  use an older relay).
- `LMP_PASSWORD` is required. Never log message contents or lobby passwords. Relay tests:
  `cd relay && go test ./...` (also run by `scripts/test.sh`).

