# LibrarianMP

Online co-op for **Librarian: Tidy Up the Arcane Library!** (Steam app 4197610), as a UE4SS mod.

Every player runs their own game, in the host's library. You see each other as avatars with name
tags, a book one player picks up disappears for everyone, and a book one player shelves is shelved
in everyone's game, so it counts toward everyone's progress.

## For players

### Install

1. In Steam: right-click the game > **Manage** > **Browse local files**. That opens the game folder
   (the one with `Librarian.exe`).
2. Download `LibrarianMP-<version>-Install-with-UE4SS.zip` from the
   [latest release](https://github.com/TuyauEtanche/LibrarianMP/releases/latest) and extract
   everything into that folder. Say yes if Windows asks to merge folders.
3. Start the game from Steam as usual.

If an experimental UE4SS build (one that supports Unreal Engine 5.5) is already installed,
`LibrarianMP-<version>-Mod.zip` goes into `Librarian/Binaries/Win64` instead.

### Playing together

Load a level and your library is open to others: no key to press. Players on the same relay can
join it. Every session goes through a relay server (`relay/`): without one, nobody can join.

To join a friend instead, load a level and press **Ctrl+F3**: it joins an open game on the relay
(one without a lobby password). If players are already in your library, or you are in someone
else's game, the first press says so and a second press within 10 s goes ahead. Join from inside
the game: Steam invites and Steam's "Join game" don't work. (The Lobby Browser and in-game menus
replace the key in a later version.)

Joining loads the host's library: the host's game saves first, your own saves are backed up to
`Mods/LibrarianMP/save-backups/` and are never changed, and whatever happened while you loaded is
brought in afterwards. The others see you once you are in. If the game you joined ends, your
library is open to others again.

To play alone with the mod installed, set `"hosting": false` in `config.json` (Ctrl+F3 still joins a
game).

### Updates

The mod checks GitHub for a newer version when the game starts. When one is offered in a level,
**Ctrl+F11** installs it, and Ctrl+F11 again restarts the game with it. (An in-game prompt replaces
the key in a later version.)

### Uninstall

Close the game and double-click `Uninstall LibrarianMP.bat` in the game folder. It removes only
LibrarianMP's files, its menus in `Librarian/Content/Paks/LogicMods` included (and the UE4SS
loader if no other UE4SS mod uses it). Your saves are never touched.

### Settings (`Librarian/Binaries/Win64/Mods/LibrarianMP/config.json`)

You never have to edit this file; the friend package comes set up. Settings that exist today:

| key | meaning |
|---|---|
| `name` | your name tag; empty = your Windows user name |
| `servers` | relay servers tried in order: `[{ "server": "host:port", "tls": bool }]` |
| `password` | relay password |
| `max_players`, `lobby_name` | the lobby you host: size, host included (default 4; any whole number of 2 or more; the session really allows the lowest of this, the relay's `LMP_MAX_PLAYERS` and the mod's safety limit of 8, which is provisional; only 4 is tested, larger sizes are labelled "untested size"; anything invalid becomes 4), name (default "\<name>'s Library") |
| `privacy` | `public`: your room is listed on the relay; `private`: listed nowhere, players join with its room code. Without it, the room is public |
| `lobby_password` | a public room's password (players give it to join) |
| `who_can_join` | older setting, read only when `privacy` is missing: `anyone` ignores `lobby_password`, `password` asks for it |
| `hosting` | `true` (default): your library is open to others when a level loads; `false`: play alone (Ctrl+F3 still joins) |
| `auto_update` | `true` (default): look for a newer release and offer it; `false`: off; `"test"`: development builds (see below) |
| `save_sync` | a joiner loads the host's save (own saves backed up first); default `true` |
| `coop_slot` | the save slot the host's save goes into on a joiner's PC (default 30) |
| `model`, `others_model`, `player_models`, `models` | how players look (see below) |
| `status_panel` | the status panel at the bottom-right during a session (default `true`) |
| `language` | the mod's own text: `en` (default) or `fr` |
| `interp_delay` | seconds other players and falling books are shown behind, so they move smoothly (default `0.15`) |
| `config_version` | the file's format; the mod updates old files by itself and keeps a copy (`config.before-<version>.json`) |

### Player models

Other players are drawn with a model. Built in: `3d` (the game's character) and `placeholder` (a
picture of a figure). Add your own in `models`:

```json
"models": {
  "joe":   { "type": "billboard", "image": "joe.png", "height": 180 },
  "crate": { "type": "mesh", "mesh": "/Engine/BasicShapes/Cube.Cube", "scale": { "X": 0.6, "Y": 0.6, "Z": 0.6 } }
},
"others_model": "joe"
```

- `billboard`: a PNG in `Mods/LibrarianMP/models/`, standing on the floor and always turned toward
  you. `height` in cm (width follows the picture), `z` raises it, `brightness` (default `0.4`; the
  picture is unlit, so `1` glows), `orient` 0-7 if it shows turned or mirrored.
- `mesh`: any static mesh the game has (`scale`, `z`, `yaw` optional).

A picture in `models/` with no definition is a model by its file name (`joe.png` is `"joe"`, 180 cm
tall). A model that can't be shown falls back to `3d`, with the reason in `UE4SS.log`. Each player
needs the picture in their own `models` folder to see it.

### Something wrong?

Logs: `Librarian/Binaries/Win64/UE4SS.log` (`[LibrarianMP]` lines) and
`Mods/LibrarianMP/ipc/bridge.log`. Easiest: press **Ctrl+F12** in game to save a bug report, then
send the newest zip in `Mods/LibrarianMP/reports/` (logs, versions and settings, passwords
removed; nothing is uploaded). The mod also saves one by itself when the game lags for 10 s or
more. If Windows Defender or Smart App Control asks about
`LibrarianMP-Net-<version>.dll` or `dwmapi.dll`, allow it: the DLL is the mod's network connection
and `dwmapi.dll` is UE4SS, the mod loader.

## For developers

The plan for the project is [docs/PLAN.md](docs/PLAN.md); [CLAUDE.md](CLAUDE.md) has the rules that apply to all
work, and the skills in [.claude/skills](.claude/skills) hold the rules learned the hard way for each area
(Lua mod, UI, bridge, relay, tests, shipping).

### How it fits together

```
game (UE4SS Lua mod)  <-- files in Mods/LibrarianMP/ipc -->  bridge DLL (in the game)  <-- relay -->  other players
```

- **mod/LibrarianMP/Scripts**: the Lua mod. `main.lua` holds the versions and loads the modules into
  one shared environment: `core` (state, helpers), `config` (defaults, migration), `ui` (on-screen
  messages, the UI pak bridge, the status panel), `net` (bridge, messages), `avatars`, `books`,
  `debug` (traces and dumps, `dev_mode` only), `perf` (frame timing, the lag reports), `savegame`
  (save sync in the game; file handling in `savesync.lua`), `updater` and `game` (the character
  tick, hooks, keys, start-up). `ipc.lua` (the files shared with the bridge) and `json.lua` are
  plain libraries loaded with `require`. All game-object work happens in the character tick, on
  the game thread.
- **bridge/**: Go, built as `LibrarianMP-Net-<ver>.dll` (cgo + MinGW-w64), a Lua C module the mod
  loads with `package.loadlib`; it runs as goroutines inside the game (`dll.go`, `lmpnet.c`). UE4SS
  exports no Lua API, so it links its own Lua 5.4.7 (`third_party/`). The mod and the bridge talk
  through append-only JSON-lines files. Every player link is sequenced (`link.go`): messages are numbered and
  acknowledged, so nothing is lost when the relay drops lines or restarts. Players meet in the
  relay's lobby list and play in one session whose host runs the hub (`room.go`, `hub.go`). `update.go` is the updater,
  `relaunch_windows.go` restarts the game after an update.
- **relay/**: the relay: a lobby coordinator (registry, list, join brokering, forwarding, health
  endpoint), with Docker files; its image is published to GitHub Container Registry.
- **ui/**: the UI pak: its Unreal project (`ui/Librarian`, Blueprint only) and the built pak
  (`ui/pak`, copied into every release). The pak holds a ModActor and nine generic widgets that
  the Lua builds screens from (`docs/ui-kit.md`); rebuilding it: `ui/BUILDING.md`.
- **package/**: templates for the install zip (readme, uninstaller, UE4SS settings).
- **test/**: `harness.lua`, a fake UE4SS and game for running the mod outside the game.
- **tools/ghost/**: Ghost, a simulated second player that joins a real relay (run `start-relay.bat` for a local one, then `start-ghost.bat`).
- **docs/game-classes.txt**: reflection dump of the game's book and bookcase classes.

### Build and test

Needs Go 1.22+, `zip`, and for the DLL the MinGW-w64 C compiler (`apt-get install
gcc-mingw-w64-x86-64`). The tests need `gcc` and `lua5.4`.

```sh
scripts/build.sh                          # bridge DLL into mod/LibrarianMP/bridge, relay into build/
scripts/build.sh --ue4ss <ue4ss-folder>   # also dist/LibrarianMP-<version>-Install.zip (local use)
scripts/test.sh                           # Go tests + five sims, each two games through a local relay
```

The release zips players download (`-Install-with-UE4SS.zip`, `-Mod.zip`, `Ghost-Tools.zip`, the
relay binaries and `SHA256SUMS.txt`) come from `scripts/release-assets.sh`, which the release
workflows run.

For friend packages with your real relay settings, copy `mod/LibrarianMP/config.json` to
`local/friend-config.json` and fill in `servers` and `password`. `local/` is gitignored.

### Developer mode

`"dev_mode": true` in `config.json` turns on the developer keys and the dev-only settings. Release
builds refuse a shipped config with it on.

| key | purpose |
|---|---|
| Ctrl+F4 | write `LibrarianMP-menu-discovery.txt` (menu widget tree, for placing UI) |
| Ctrl+F5 | restart the network (a reconnect) |
| Ctrl+F6 | cycle billboard orientation (shown next to the name tag) |
| Ctrl+F7 | write the class and save discovery dumps |
| Ctrl+F8 | connection status to `UE4SS.log` |
| Ctrl+F9 | start or stop the book trace `LibrarianMP-trace.log`; `"trace": true` or an empty `Mods/LibrarianMP/trace-on.txt` traces from the start |
| Ctrl+F10 | mark the moment in the trace |

Dev-only settings (ignored without `dev_mode`): `trace`. Other debugging settings: `log_messages` (log every network message) and
`net_lib` (load the bridge from another path, used by the tests).

### Releases

Test builds: pushing a version bump to the `test` branch publishes a pre-release `v<version>-test`
(`.github/workflows/prerelease.yml`); games with `"auto_update": "test"` install it and restart by
themselves. Merging into `main` publishes the full release every player is offered
(`.github/workflows/release.yml`), tagged with the mod version in `main.lua`, with that version's
CHANGELOG section as notes. A merge that doesn't bump the mod version publishes nothing.

UE4SS is MIT-licensed (its license ships in the zip as `UE4SS-LICENSE.txt`).
