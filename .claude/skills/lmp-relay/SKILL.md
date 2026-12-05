---
name: lmp-relay
description: Rules for LibrarianMP's relay lobby coordinator (relay/): its version, protocol, password and redeploy rules. Use before changing anything in relay/.
---

# LibrarianMP relay

## Rules
- `relay/` is a lobby coordinator (relay 0.3.0, protocol 2; `coord.go` documents the messages at
  its top). The relay's own version is `Version` in `relay/server.go`: bump it with any relay
  change (the "Relay image" workflow tags the Docker image with it). Relay changes ship by
  redeploying the relay, not through the mod updater.
- The old room protocol is gone (`legacy.go` deleted in 0.3.47): a hello without `proto` is refused
  as `relay_version`. Redeploy the relay only after players run mod 0.3.47 or later.
- `LMP_PASSWORD` is required. Never log message contents or lobby passwords. Relay tests:
  `cd relay && go test ./...` (also run by `scripts/test.sh`).

