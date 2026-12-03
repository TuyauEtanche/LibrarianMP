# LibrarianMP — notes for Claude

Online co-op mod for Librarian: Tidy Up the Arcane Library! (UE 5.5, UE4SS 3.0.1 Lua). Read
README.md for the layout.

## Current plan
The plan below (docs/PLAN.md) sets the direction for all new work. Where it conflicts with the
notes further down, the plan wins: update these notes to match as each step lands, and tick off
the plan's steps as they're done.

@docs/PLAN.md

Things learned the hard way:

## Game and UE4SS
- **Only touch game objects on the game thread.** All object work runs inside the hook on
  `BP_LibrarianCharacter_C:ReceiveTick`. Never from `LoopAsync`/keybind callbacks (they set flags;
  the tick acts on them). The Archipelago mod for this game crashed from async writes.
- Don't build menu widgets from Lua by copying the game's (0.3.41 Join Player rows): the copy
  keeps the original's text binding and events, showed "Quit Game" and crashed the title screen
  in 0.3.42. UI comes from the UI pak (docs/PLAN.md).
- Menu code (the Join Player rows, Ctrl+F4 dump) runs where there is no character tick (title
  screen): it is queued with `ExecuteInGameThread` from a `LoopAsync`, never run in the async thread.
- Register new hooks via `ExecuteInGameThread`, never from inside the tick hook itself.
- Drop every cached UObject when the world changes (`drop_world_cache`); never call methods on
  objects from a previous world.
- Wrap UE4SS calls in `pcall`; check `IsValid` before use. `pcall` does NOT catch a call on a null
  object (e.g. an empty `FindFirstOf` result): that crashes the game. Hook game functions a few
  seconds after a level loads, not as it loads (0.3.19 crashed both games that way).
- Book identity: `ItemInfo.AssetIdx` + `ItemInfo.Chapter` (`book:<aidx>|<chapter>`); actor name
  suffix disambiguates duplicates. Bookcases are level-placed, so their full names match on every
  machine. `PlacingBookInfo` is the slot array (0-based slot index in game calls).
- Useful game functions (see docs/game-classes.txt): `BP_BookCase_C:InsertBook(slot, book)`,
  `BookDetached(book)`, `SetPlacingBookInfo(slot, book)`; `GameManager:GetAllBookActorWithIndex`;
  book `MoveToBookCase`, `SetActorVisible`.
- Echo guard: game calls made to apply remote events run inside `applying(...)` so our own hooks
  don't send them back.

## Bridge
- Two builds of bridge/: the DLL (`-tags dll -buildmode=c-shared`, cgo, MinGW-w64; Lua C module
  `luaopen_lmpnet`, see dll.go/lmpnet.c) loaded into the game by default, and the exe as fallback.
  The DLL has its own version (`NetVersion` in bridge/main.go = `NET_VERSION` in main.lua). Inside
  the game never call `os.Exit`/`log.Fatal` (it closes the game): use `stopRun`. Never use Steam
  manual dispatch in-process (`inProcess`): it takes the game's callbacks.
- UE4SS exports no Lua API: the DLL links its own Lua 5.4.7 (UE4SS's version) and uses it on the
  game's state. Keep lmpnet.c to calls that allocate nothing (type checks, tolstring on strings,
  pushinteger).
- Exe build: `GOOS=windows`, `-H windowsgui`, no cgo. Steam is called through
  `syscall.LazyDLL` on the game's `Engine/Binaries/ThirdParty/Steamworks/Steamv157/Win64/steam_api64.dll`
  (SDK 1.57 flat API: `SteamUser_v021`, `SteamFriends_v017`, `SteamMatchmaking_v009`,
  `SteamNetworkingMessages_SteamAPI_v002`, manual callback dispatch). All Steam calls on one locked
  OS thread.
- `"mode": "both"` (default) and Steam inside the game run `runRoom` (room.go): one bridge hosts
  the hub; Steam friends reach it by lobby, relay players by the host's `lmphost` announcement and
  `tun` messages through the relay. The exe's own Steam mode keeps the old `runSteam` loop.
- The updater (bridge/update.go, DLL only) installs `LibrarianMP-<ver>-Mod.zip` from the latest
  GitHub release, checked against the release's `SHA256SUMS.txt`: keep those asset names and the
  zip's `Mods/LibrarianMP/` layout in scripts/release-assets.sh. It never writes config.json, ipc/,
  or a bridge file that already exists (versioned names).
- Changing shared bridge code: bump `NetVersion` (new DLL); bump the exe `Version` only if the exe's
  behaviour changes.
- The exe name carries the bridge's version (`LibrarianMP-Bridge-<ver>.exe`) because a running
  game keeps the old exe locked. The bridge has its OWN version, like the relay: bump `Version` in
  bridge/main.go and `BRIDGE_VERSION` in main.lua together, only when bridge/ changes
  (`scripts/build.sh` checks they match). Mod-only changes bump `VERSION` in main.lua alone and
  ship no new exe: Windows Smart App Control blocks new unsigned exes it has no reputation for.
- Restarting the game (bridge/relaunch_windows.go): never wait in a child of the game, since Steam
  counts the game's children as the game and ignores a launch while they live. The helper is
  created through WMI (Win32_Process.Create) so it sits outside the game's process tree.
- The bridge exits when the game process is gone or `ipc/session.txt` changes.
- `go vet` on Windows reports "possible misuse of unsafe.Pointer" for reads of Steam-owned memory;
  expected.

## Shipping
- Push finished, tested work straight to the `test` branch (fetch it and merge/rebase onto it
  first; bump `VERSION` in main.lua and add a CHANGELOG section). Each new version there publishes
  a pre-release `v<version>-test`, which the owner's game installs by itself
  (`"auto_update": "test"`). The owner merges `test` into `main` for full releases.

## Testing
- `scripts/test.sh`: hub unit tests and two fake games (test/harness.lua) through real bridges and
  a relay, once in relay mode and once in both mode: A under `lua5.4` with the bridge in-process
  (the DLL built as a .so), B under `luatex --luaonly` with the exe. Steam mode can only be tested on Windows with Steam running.

## Secrets
- Never commit real relay addresses, passwords, LAN IPs or player names. They live in
  `local/friend-config.json` and `relay/.env` (both gitignored).
