# LibrarianMP relay

A lightweight coordinator (relay 0.5.0, protocol 4). Hosts register lobbies with it, players browse
the public lobbies that accept players, and it introduces them and carries their traffic (a star around
the host). It keeps no game state: the host's game is the source of truth. Every multiplayer
session goes through a relay: without one, players can't meet.

What it does:

- **Gatekeeper:** one password for browsing and hosting; failed attempts are rate-limited per IP
  (`LMP_AUTH_LIMIT`).
- **Version check:** the hello carries the mod, bridge (`net`) and game build versions. A relay
  that speaks another protocol is refused (`relay_version`); lobbies from another bridge version
  are listed as incompatible and refuse joins (`update_required`). The game build is the SHA-256 of
  the game executable: a different build, or none / `unknown` (the game could not read its
  executable), is never compatible (`game_build`), checked before any save moves.
- **Lobby registry and list:** hosts send a heartbeat every 10 s; three missed drops the lobby, as
  does the host disconnecting. Clients get the list, and live changes if they subscribe.
- **Privacy and room codes:** every lobby gets a 6-character room code (`XXX-XXX`, no look-alike
  characters), kept until it closes. A private lobby is listed nowhere and reached only with its
  code; a public one by its list entry or its code. Wrong codes count against the same per-IP
  limit as passwords (`LMP_AUTH_LIMIT`).
- **Join brokering:** the relay asks the host, which accepts or refuses (full, banned, password,
  closed, bad_code), and returns the answer with both players' ids and a one-time token.
- **Forwarding:** `tun` messages between a lobby's host and its members.
- **Kick:** only the lobby's host can remove a member.
- **Health:** `/healthz` for Docker; `/status` (lobby and player counts, no names) if
  `LMP_STATUS_PAGE=true`. Message contents are never logged.

The protocol is described at the top of `coord.go`. A bridge that speaks another protocol is refused
as `relay_version`: protocol 4 (relay 0.5.0) needs mod 0.3.70 or later, so redeploy the relay when
players update to it.

## Configuration

Environment variables (see `.env.example`); only `LMP_PASSWORD` is required.

| Variable | Default | Purpose |
| --- | --- | --- |
| `LMP_PASSWORD` | required | Relay password |
| `LMP_ADDR` | `:7777` | Game port |
| `LMP_TLS_CERT`, `LMP_TLS_KEY` | empty | TLS. Leave empty behind Tailscale Funnel or another TLS proxy. |
| `LMP_RELAY_NAME` | `LibrarianMP Relay` | Name shown in the Lobby Browser |
| `LMP_MOTD` | empty | Message shown in the Lobby Browser |
| `LMP_MAX_LOBBIES` | `20` | Lobbies at once |
| `LMP_MAX_PLAYERS` | `8` | Your ceiling per lobby (not the host's `max_players`, default 4): a host's request above it is clamped to it, and the host is told. Held to 2 up to the mod's safety ceiling (8, `limits.json`; provisional, not measured): lower or higher values are corrected at start and logged. Only 4 players has been tested: treat anything larger as untested |
| `LMP_MAX_MESSAGE_BYTES` | `65536` | Longest message accepted |
| `LMP_SEND_BUFFER` | `2048` | Queued messages per client |
| `LMP_AUTH_LIMIT` | `5` | Failed password attempts per IP per minute |
| `LMP_HEALTH_ADDR` | `:8080` | Port for `/healthz` and `/status` (`off` to disable) |
| `LMP_STATUS_PAGE` | `false` | Turns on `/status` |
| `LMP_LOG_LEVEL` | `info` | `info` or `debug` |

## Run with Docker

```sh
cp .env.example .env        # then set LMP_PASSWORD (the image comes from ghcr.io/tuyauetanche/librarianmp-relay)
docker compose pull && docker compose up -d
docker compose logs -f      # players joining and leaving
```

## Reaching it from outside your network

- Port-forward TCP 7777 to the host, and give players `"server": "<your address>:7777", "tls": false`; or
- with Tailscale Funnel, forward raw TCP with TLS on a free Funnel port (443, 8443 or 10000):

  ```sh
  sudo tailscale funnel --bg --tls-terminated-tcp=8443 tcp://localhost:7777
  ```

  and give players `"server": "<machine>.<tailnet>.ts.net:8443", "tls": true`.

## Without Docker

```sh
go build -o relay . && LMP_PASSWORD=... ./relay -addr :7777
```
