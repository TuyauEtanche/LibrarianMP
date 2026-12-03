# Ghost: solo testing tools

For testing LibrarianMP on one PC (one game with Ghost, or several games through the local relay). Needs Python 3 on Windows.

- **ghost_relay.py** — a local relay. On its own it is a plain relay: real players (for example two
  games on one PC) see each other and nobody else. With `--ghost` it adds a simulated player,
  "Ghost", who walks in a circle around you; with `--books` it borrows each book you shelve for a few seconds and puts
  it back in the same slot; with `--drops` it picks up each book you put down (not on a shelf) and
  throws it back toward you, streamed live so you can watch it fall. It accepts any hello and ignores the password.
  Point the mod at it in `config.json`: `"dev_mode": true`, `"mode": "relay"`, `"servers": [{ "server": "127.0.0.1:7777", "tls": false }]`.
  Start it with `start-relay.bat` (no Ghost) or `start-ghost.bat` (Ghost with `--books` and `--drops`),
  or `python ghost_relay.py [--port 7777] [--ghost] [--books] [--drops]` (`--books`/`--drops` imply `--ghost`).

These are development tools, not part of the install zip.
