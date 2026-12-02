# LibrarianMP

Online co-op for **Librarian: Tidy Up the Arcane Library!** (Steam app 4197610, Unreal Engine 5.5),
as a UE4SS 3.0.1 Lua mod plus a small companion program.

Every player runs their own game from the same save. Players see each other as avatars with name
tags; a book one player picks up disappears for everyone, and a book one player shelves is shelved
in everyone's game with the bookcase's own `InsertBook`, so it counts toward everyone's progress.

## How it fits together

```
game (UE4SS Lua mod)  <-- files in Mods/LibrarianMP/ipc -->  bridge  <-- network -->  other players
                                                   (LibrarianMP-Net.dll inside the game,
                                                    or LibrarianMP-Bridge.exe beside it)
```

- **mod/LibrarianMP/Scripts** — the Lua mod. Hooks the character tick (all game-object work happens
  there, on the game thread), sends poses and book events, applies other players' events.
- **bridge/** — Go. UE4SS Lua has no sockets, so the mod and the bridge talk through append-only
  JSON-lines files. Two builds of the same code:
  - **DLL** (default, `LibrarianMP-Net-<ver>.dll`, cgo + MinGW-w64): a Lua C module the mod loads
    with `package.loadlib`; it runs the bridge as goroutines inside the game (`dll.go`,
    `lmpnet.c`). UE4SS exports no Lua API, so it links its own Lua 5.4.7 (`third_party/`).
  - **exe** (`LibrarianMP-Bridge-<ver>.exe`, no cgo): started by the mod when the DLL can't load.

  Network modes:
  - **steam** (default): loads the game's own `steam_api64.dll`, joins a Steam friend who is hosting
    (friends-only lobby) or hosts itself; traffic over `ISteamNetworkingMessages`. The host's bridge
    runs the room (`hub.go`).
  - **relay** (fallback, or `"mode": "relay"`): TCP/TLS to the relay server.
- **relay/** — optional Go relay server with Docker files.
- **package/** — templates for the friend install zip (readme, uninstaller, UE4SS settings).
- **test/** — `harness.lua`, a fake UE4SS/game environment for running the mod outside the game.
- **tools/ghost/** — local testing: a local relay (optionally with a simulated second player, Ghost), and a Python
  stand-in for the bridge exe.
- **docs/game-classes.txt** — reflection dump of the game's book/bookcase classes (Ctrl+F7 in game).

## Build

Needs Go 1.22+ (cross-compiles the Windows exe from any OS), `zip`, and for the DLL the MinGW-w64
C compiler (`apt-get install gcc-mingw-w64-x86-64`). Tests also use `luatex` and `lua5.4`.

```sh
scripts/build.sh                          # bridge exe into mod/LibrarianMP/bridge, relay into build/
scripts/build.sh --ue4ss <ue4ss-folder>   # also dist/LibrarianMP-<version>-Install.zip
scripts/test.sh                           # Go tests + two simulated games (needs luatex)
```

For friend packages with your real relay settings, copy `mod/LibrarianMP/config.json` to
`local/friend-config.json` and fill in `servers` and `password`. `local/` is gitignored.

## Releases

Test builds: pushing a version bump to the `test` branch publishes a pre-release `v<version>-test`
(`.github/workflows/prerelease.yml`); games with `"auto_update": "test"` install it by themselves.
Merging `test` (or a PR) into `main` publishes the full release that every player is offered.

Merging a PR into `main` publishes a GitHub release (`.github/workflows/release.yml`) tagged with the
mod version in `main.lua`, with that version's CHANGELOG section as notes and the mod zip, bridge exe
and relay builds attached. A merge that doesn't bump the mod version publishes nothing.

## Config (`Mods/LibrarianMP/config.json`)

| key | meaning |
|---|---|
| `mode` | `both` (default): Steam friends and relay players in the same session; `steam` (relay only as fallback) or `relay` |
| `net` | the bridge: `auto` (default: the DLL, else the exe), `dll` or `exe` |
| `steam_host` | `auto` (join a friend's session, else host), `host`, or `join` |
| `auto_update` | look for a newer GitHub release at start and offer it in game (Ctrl+F11); default `true`; `"test"`: check every 90 s and install + restart by itself; `false`: off |
| `host_after` | seconds to look for a session before hosting one (default 6-9) |
| `name` | name tag; empty = Steam name (or Windows user name in relay mode) |
| `servers` | relay servers tried in order: `[{ "server": "host:port", "tls": bool }]` |
| `password`, `room` | relay password and room |
| `autoconnect` | `true` connects at game start; default `false`: connect with Ctrl+F5 in a level |
| `save_sync` | a joiner loads the host's save (own saves backed up to `save-backups/` first) |
| `coop_slot` | save slot the host's save goes into on a joiner's PC (default 30) |
| `real_shelving` | shelve other players' books with the game's `InsertBook` (counts progress) |
| `live_drops` | show a dropped or thrown book falling, frame by frame, on the other players' screens (default `true`) |
| `landing` | another player's thrown book: `snap` (default) settles it under physics, then moves it to exactly where it rests for the thrower, the same for both players; `physics` leaves it where your own physics settled it |
| `model` | how the other players see you, if they have that model (default `3d`) |
| `others_model` | how you see everyone else, e.g. `placeholder`; empty (default) = each player's own `model` |
| `player_models` | how you see one player: `{ "Name": "model" }` (wins over `others_model`) |
| `models` | your own models, beside the built-in `3d` and `placeholder` (see below) |
| `interp_delay` | seconds other players and falling books are shown behind, so their motion stays smooth (default `0.15`) |

## Player models

Other players are drawn with a model. Built in: `3d` (the game's character, or a stand-in body
when the game has none to copy) and `placeholder` (a picture of a figure). Add your own in
`models`:

```json
"models": {
  "joe":   { "type": "billboard", "image": "joe.png", "height": 180 },
  "crate": { "type": "mesh", "mesh": "/Engine/BasicShapes/Cube.Cube", "scale": { "X": 0.6, "Y": 0.6, "Z": 0.6 } }
},
"others_model": "joe"
```

- `billboard`: a PNG in `Mods/LibrarianMP/models/` (transparency is cut out), standing on the
  floor and always turned toward you. `height` in cm (width follows the picture), `z` raises it,
  `brightness` (default `0.4`, or config `billboard_brightness`; the picture is unlit, so `1` glows), `orient` 0-7 if it shows turned or mirrored: **Ctrl+F6** cycles it in game and shows the number
  next to the name tag.
- `mesh`: any static mesh the game has (`scale`, `z`, `yaw` optional).

A picture in `models/` with no definition is a model by its file name (`joe.png` → `"joe"`,
180 cm tall). A model that can't be shown (missing file, unknown name) falls back to `3d`, with the reason in
`UE4SS.log`. Each player needs the picture in their own `models` folder to see it.

## Keys in game

- **Ctrl+F6** — turn billboard pictures (orientation 0-7), if one shows sideways or mirrored

- **Ctrl+F5** — connect to the other players (the network is off until you do; or set `autoconnect`)
- **Ctrl+F4** — write `LibrarianMP-menu-discovery.txt` (menu widget tree, for a future Join button)
- **Ctrl+F8** — connection status to `UE4SS.log`
- **Ctrl+F11** — when offered: install the newer release, then restart the game with it
- **Ctrl+F9** — start/stop the book trace `LibrarianMP-trace.log` (next to the game exe); **Ctrl+F10** — mark the moment in it. To trace from the start, set `"trace": true` in config.json or create an empty `Mods/LibrarianMP/trace-on.txt`.
- **Ctrl+F7** — write `Mods/LibrarianMP/discovery.txt` (class dump for development)

## Install / uninstall (players)

Extract the install zip into the game folder; run `Uninstall LibrarianMP.bat` there to remove it.
See `package/LibrarianMP - README.txt`.

UE4SS is MIT-licensed (its license ships in the zip as `UE4SS-LICENSE.txt`).
