# LibrarianMP — notes for Claude

Online co-op mod for Librarian: Tidy Up the Arcane Library! (UE 5.5, UE4SS 3.0.1 Lua). Read
README.md for the layout. Things learned the hard way:

## Game and UE4SS
- **Only touch game objects on the game thread.** All object work runs inside the hook on
  `BP_LibrarianCharacter_C:ReceiveTick`. Never from `LoopAsync`/keybind callbacks (they set flags;
  the tick acts on them). The Archipelago mod for this game crashed from async writes.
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
- Windows build: `GOOS=windows`, `-H windowsgui`, no cgo. Steam is called through
  `syscall.LazyDLL` on the game's `Engine/Binaries/ThirdParty/Steamworks/Steamv157/Win64/steam_api64.dll`
  (SDK 1.57 flat API: `SteamUser_v021`, `SteamFriends_v017`, `SteamMatchmaking_v009`,
  `SteamNetworkingMessages_SteamAPI_v002`, manual callback dispatch). All Steam calls on one locked
  OS thread.
- The exe name carries the bridge's version (`LibrarianMP-Bridge-<ver>.exe`) because a running
  game keeps the old exe locked. The bridge has its OWN version, like the relay: bump `Version` in
  bridge/main.go and `BRIDGE_VERSION` in main.lua together, only when bridge/ changes
  (`scripts/build.sh` checks they match). Mod-only changes bump `VERSION` in main.lua alone and
  ship no new exe: Windows Smart App Control blocks new unsigned exes it has no reputation for.
- The bridge exits when the game process is gone or `ipc/session.txt` changes.
- `go vet` on Windows reports "possible misuse of unsafe.Pointer" for reads of Steam-owned memory;
  expected.

## Testing
- `scripts/test.sh`: hub unit tests and two fake games (test/harness.lua via `luatex --luaonly`)
  through real bridges and a relay. Steam mode can only be tested on Windows with Steam running.

## Secrets
- Never commit real relay addresses, passwords, LAN IPs or player names. They live in
  `local/friend-config.json` and `relay/.env` (both gitignored).
