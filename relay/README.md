# LibrarianMP relay

The optional fallback server. Players' bridges use it only when Steam peer-to-peer is unavailable
(or when `"mode": "relay"`). It forwards messages between players in the same room and remembers
where books are, so someone joining late sees the current library.

## Run with Docker

```sh
cp .env.example .env        # then set LMP_PASSWORD
docker compose up -d --build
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
