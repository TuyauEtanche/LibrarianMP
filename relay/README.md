# LibrarianMP relay

A lightweight coordinator (relay 0.4.0, protocol 3). Hosts register lobbies with it, players browse
the lobbies that accept players, and it introduces them and carries their traffic (a star around
the host). It keeps no game state: the host's game is the source of truth. Every multiplayer
session goes through a relay: without one, players can't meet.

What it does:

- **Gatekeeper:** one password for browsing and hosting; failed attempts are rate-limited per IP
  (`LMP_AUTH_LIMIT`).
- **Version check:** the hello carries the mod, bridge (`net`) and game build versions. A relay
  that speaks another protocol is refused (`relay_version`); lobbies from another bridge version
  or game build are listed as incompatible and refuse joins (`update_required`).
- **Lobby registry and list:** hosts send a heartbeat every 10 s; three missed drops the lobby, as
  does the host disconnecting. Clients get the list, and live changes if they subscribe.
- **Join brokering:** the relay asks the host, which accepts or refuses (full, banned, password,
  closed), and returns the answer with both players' ids and a one-time token.
- **Forwarding:** `tun` messages between a lobby's host and its members.
- **Kick:** only the lobby's host can remove a member.
- **Health:** `/healthz` for Docker; `/status` (lobby and player counts, no names) if
  `LMP_STATUS_PAGE=true`. Message contents are never logged.

The protocol is described at the top of `coord.go`. A bridge that speaks another protocol is refused
as `relay_version`: protocol 3 (relay 0.4.0) needs mod 0.3.67 or later, so redeploy the relay when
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
| `LMP_MAX_PLAYERS` | `8` | Cap per lobby; hosts can choose lower |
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
