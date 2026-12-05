# LibrarianMP — notes for Claude

Online co-op mod for Librarian: Tidy Up the Arcane Library! (UE 5.5, UE4SS Lua: an experimental
build, `package/ue4ss`; stable 3.0.1 does not support UE 5.5 and never loads the mod). Read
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
- Menu code (the Ctrl+F4 dump) runs where there is no character tick (title screen): it is queued
  with `ExecuteInGameThread`, never run in an async thread.
- Register new hooks via `ExecuteInGameThread`, never from inside the tick hook itself.
- Drop every cached UObject when the world changes (`drop_world_cache`); never call methods on
  objects from a previous world.
- Wrap UE4SS calls in `pcall`; check `IsValid` before use. `pcall` does NOT catch a call on a null
  object (e.g. an empty `FindFirstOf` result): that crashes the game. Hook game functions a few
  seconds after a level loads, not as it loads (0.3.19 crashed both games that way).
- Book identity: `ItemInfo.AssetIdx` + `ItemInfo.Chapter` (`book:<aidx>|<chapter>`); actor name
  suffix disambiguates duplicates. Bookcases are level-placed, so their full names match on every
  machine. `PlacingBookInfo` is the slot array (0-based slot index in game calls).
- A book's `AttachedActor` is its bookcase. `InsertBook`'s `MoveToBookCase` (slide, attachment,
  glow, floor copy) runs only for a book the local character owns (`OwningCharacter`), so
  `game_shelve` lends the book to the local pawn for the `InsertBook` call (0.3.57). Prefer the
  game's own functions to copies of their effects in Lua: they are cheaper and stay correct.
  Others' spells: one "spell" message, flown by `ReturnBookToCase` (0.3.58). Others' throws: one
  "throw" message (start pose, mesh linear and angular velocity), flown by the receiver's physics,
  then "placed" snaps it (0.3.59); "fly" streaming is only the fallback. Call
  `SetSimulate(false)` only on a falling book: on a loose book off the floor (a top shelf) the game
  sends the book back to its spawn point ("went past the boundaries of the map"). How the game's books
  and bookcases behave: docs/game-notes.md (0.3.56; never commit decompiled Blueprints).
- Useful game functions (see docs/game-classes.txt): `BP_BookCase_C:InsertBook(slot, book)`,
  `BookDetached(book)`, `SetPlacingBookInfo(slot, book)`; `GameManager:GetAllBookActorWithIndex`;
  book `MoveToBookCase`, `SetActorVisible`.
- Echo guard: game calls made to apply remote events run inside `applying(...)` so our own hooks
  don't send them back.
- Never sweep every book or bookcase in response to another player's action: the library has 3,072
  books, and a game call on each (e.g. `ToggleSameTypeEffect`, which updates and hides the book's
  floor copy) freezes the game. Track the objects concerned (`clear_highlights` keeps the bookcases
  and books other players shelved; 0.3.53). Where a book is shelved comes from `S.slot_of`
  (`find_case_slot`, books.lua: built once per world, updated by the InsertBook hook, verified on
  each lookup, one bookcase re-read every 0.25 s), never from reading every slot (0.3.54).
- Several books can be in a player's hands at once, all shown, each streamed as "carry". The
  receiver keys carried books by book (`S.carried[name]`, `S.carry_last[peer]`), never by player:
  a "carry" for a book already carried only moves it. Anything per message must stay cheap (no
  `find_case_slot`, `FindAllOf` or show/hide per pose line): a slow frame means more lines next
  frame, and the games spiral (0.3.48). The `stack` sim checks this.

## Mod layout
- `main.lua` holds `VERSION` and `NET_VERSION` (the build scripts read them there) and loads the
  modules (core, config, ui, net, avatars, books, debug, perf, savegame, updater, game) into ONE shared
  environment: a module's top-level names are seen by every module, so write top-level functions
  and tables without `local`; locals inside functions stay local. Top-level statements may only use
  what earlier modules defined. The harness flags reads of names nobody defined.
- `perf.lua` times every frame on the wall clock (the DLL's `now`; S.clock caps frames at 0.4 s):
  give new tick work its own `perf_mark("name")` and wrap new hooks in `perf_wrap("label", fn)`, so a
  slow frame in `UE4SS.log` / `slow-frames.txt` names the part that took the time. It also sends
  "lag" lines to the others, saves bug reports (Ctrl+F12, or by itself after 10 s of slow frames;
  the zip is written by bridge/report.go: add new logs to its manifest in `perf_save_report`), and
  bridge.log gets per-link health lines every minute (`link.health`).
- `config_version` (config.lua): when the meaning of config keys changes, bump `CONFIG_VERSION` and
  extend `migrate_config`. The updater never writes config.json, so the mod migrates it (with a copy).
- `dev_mode` gates the Ctrl+F4 to F10 keys, traces, discovery dumps and the dev-only key `mode`.
  Ctrl+F3 (join a game) stays for everyone until the Lobby Browser (plan step 6), Ctrl+F11 (install
  an update) until the update prompt (plan step 9).
- Roles (plan step 4): `S.role` is "host" (the local welcome says `host`) or "client"; `S.joined` is
  true once the shared world is loaded here. A client drops others' book events until the hub's
  `replay`, and sends no pose or book of its own before that. Gate anything new that sends or
  applies game state on `S.joined`. `join_game`/`leave_game`/`net_set` (net.lua) are what the UI
  will call.

## UI pak (ui/, docs/ui-kit.md)
- The pak's ModActor calls empty custom events that ui.lua catches with `RegisterCustomEvent`:
  `LMP_Ready`, `LMP_Tick` (every frame, title screen and pause included: the tick for menus) and
  `LMP_Event(Uid, Event, Value)`. They run on the game thread. Use one ModActor per world
  (BPModLoaderMod spawns two on the title screen); `ui_watch` spawns it when BPModLoaderMod is absent.
- Build screens in Lua from the nine generic widgets (`ui_create(kind, on)`), never with new
  Blueprint logic. A pak change that Lua depends on bumps `PakVersion` and `PAK_VERSION` together
  (ui/BUILDING.md); the pak is rebuilt by TuyauEtanche only.
- A mounted pak is locked: the updater's new pak (Mods/LibrarianMP/ui) reaches Content/Paks/LogicMods
  through the restart helpers (relaunch_ps.go `uiCopy`, `FB_RESTART`), or at start when none is there.
- Anything the UI does per frame must be cheap and change widgets only when its text changes
  (`status_tick` compares a signature); a failed build retries after 5 s, never every frame.

## Bridge
- bridge/ builds as the DLL only (`-tags dll -buildmode=c-shared`, cgo, MinGW-w64; Lua C module
  `luaopen_lmpnet`, see dll.go/lmpnet.c), loaded into the game. Its version is `NetVersion` in
  bridge/main.go = `NET_VERSION` in main.lua. Inside the game never call `os.Exit`/`log.Fatal` (it
  closes the game): use `stopRun`. Never use Steam's manual callback dispatch: it takes the game's
  callbacks (`pollInProcess` collects lobby call results instead).
- UE4SS exports no Lua API: the DLL links its own Lua 5.4.7 (UE4SS's version) and uses it on the
  game's state. Keep lmpnet.c to calls that allocate nothing (type checks, tolstring on strings,
  pushinteger).
- Steam is called through `syscall.LazyDLL` on the game's
  `Engine/Binaries/ThirdParty/Steamworks/Steamv157/Win64/steam_api64.dll` (SDK 1.57 flat API:
  `SteamUser_v021`, `SteamFriends_v017`, `SteamMatchmaking_v009`, `SteamNetworkingMessages_SteamAPI_v002`).
- The bridge runs `runRoom` (room.go): every game hosts its own session (the hub) when its level
  loads (`hosting` on) and becomes a client only on the player's `net_join` (Ctrl+F3, later the
  Lobby Browser); leaving or losing that game (`endSession`) hosts again. Steam invites and the
  friends list's "Join game" are not handled (dropped in 0.3.60): don't add them back. There is
  no automatic join-or-host search any more: never add one back. Players join through the relay's
  lobby list (`join_req`, brokered by the host: `join_ask`/`join_ans`/`join_peer`) or, as Steam
  friends, through the Steam lobby. Host options: `who_can_join` (`friends` = no relay lobby,
  `password` = locked), and `max_players`/`accepting` changeable live through `net_set`; refusals
  (`full`, `closed`...) reach the player as `lx` and break the link at once (link.go).
- Joining (hub.go): hello gets a welcome only; the joiner loads the host's save (savegame.lua), then
  sends `ready`; the hub replays its keyed state (`replay` ... `replay_end`) and only then
  broadcasts `join`. A peer that never got ready is never announced, nor its leave. The replay is
  the latest state per key, so applying it must stay idempotent (a "shelved" for a book already in
  that slot does nothing, not even a show: the save drew it; "fly", "throw" and "spell" lines are skipped during a replay). Every player link is sequenced (`link.go`: numbered frames, acks,
  unacked buffer, `lo`/`lk` open and switch with each side's received count), so it moves between
  Steam and the relay with no loss. Auto = Steam first, relay after 5 s, back on failure; `route`
  `steam`/`relay` and host `allow_relay` come from config or Lua's `net_set`.
- Link rules that keep it correct (each found by `link_chaos_test.go`; keep those tests passing):
  only the next sequence number is delivered; a side that gets `lo` on another route answers `lk`
  but keeps sending on the old route until a line arrives on the new one (a one-way route cannot
  take the link away); unacked lines are sent again after 1.5 s without progress (a lost tail with
  nothing after it), 64 at a time, the wait doubling up to 12 s while it brings no progress; the
  receiver keeps lines that arrive after a gap and its `rq` lists only the missing ones (never
  resend the whole backlog on a request: under a steady stream that became a flood, 0.3.48, see
  `link_burst_test.go`); a peer that still needs lines dropped from a full buffer breaks the link
  (`gap`) instead of asking forever; "prefer Steam" goes back to Steam only after Steam answered probes for 30 s without a break.
- Relay restart: `_down` forgets every relay id (the relay numbers from 1 again). The player asks the
  host's new lobby (found by the host's Steam id) to take it back, gets a new token and sends it as
  `lo` `res` (`reg` when Steam carries the traffic: record only, no switch); the host admits it in
  `hostOpen` (`mem.tok` becomes the new token so a repeat is accepted). Grace: 90 s (`relayGrace`).
- Every `lo` reaching the host goes through `hostOpen` (room.go), members' too: `res` continues a
  session, a repeat of the first open (same token, or a Steam friend with nothing received yet)
  goes to the link, anything else from a known player is a restart (fresh session).
- The host enforces the relay's one-time token (`admit.go`): a relay-brokered player's first `lo`
  must carry it, from the announced Steam ID (Steam) or relay id (relay). Unknown tokens are ignored
  so the player retries (the token can arrive after the first `lo`). Tokenless Steam opens are
  accepted only from members of the host's Steam lobby; others are ignored (Steam may deliver the
  `lo` before the host sees the join), so a stranger's messages never reach the hub.
- The updater (bridge/update.go, DLL only) installs `LibrarianMP-<ver>-Mod.zip` from the latest
  GitHub release, checked against the release's `SHA256SUMS.txt`: keep those asset names and the
  zip's `Mods/LibrarianMP/` layout in scripts/release-assets.sh. It never writes config.json, ipc/,
  or a bridge file that already exists (versioned names).
- Fallback updater (updater.lua, 0.3.51): when the DLL can't load (Smart App Control), the same
  update steps run through PowerShell: Lua writes `update/fallback-update.ps1` (from `FB_SCRIPT`),
  `fallback-restart.ps1` and `fallback-job.json`, starts it with `start "" /min powershell ...` (not
  waited for) and follows `update/state.json`. Keep its install rules the same as `installZip` in
  update.go, keep the script ASCII and Constrained-Language-safe (cmdlets only: no `::`, `Add-Type`,
  `New-Object`, .NET types; `test/fallback_update_test.lua` checks), and pick releases and URLs in Lua.
- The DLL name carries its version (`LibrarianMP-Net-<ver>.dll`) because a running game keeps the
  loaded DLL locked. Changing bridge/: bump `NetVersion` and `NET_VERSION` together
  (`scripts/build.sh` checks they match). Mod-only changes bump `VERSION` in main.lua alone and
  ship no new DLL.
- Restarting the game (bridge/relaunch_windows.go): never wait in a child of the game, since Steam
  counts the game's children as the game and ignores a launch while they live. The helper is
  created through WMI (Win32_Process.Create) so it sits outside the game's process tree. What it
  starts (`relaunchTarget`): the game's exe when Steam didn't launch it (no `SteamGameId` /
  `SteamClientLaunch=1` in the environment) or for a test copy (steam_appid.txt), else
  `steam://rungameid/<app>`; the fallback updater's restart follows the same rule.
- A run ends when `ipc/session.txt` changes (a new session) or the mod sends `quit`; the DLL stays loaded.
- `go vet` on Windows reports "possible misuse of unsafe.Pointer" for reads of Steam-owned memory;
  expected.

## Relay
- `relay/` is a lobby coordinator (relay 0.3.0, protocol 2; `coord.go` documents the messages at
  its top). The relay's own version is `Version` in `relay/server.go`: bump it with any relay
  change (the "Relay image" workflow tags the Docker image with it). Relay changes ship by
  redeploying the relay, not through the mod updater.
- The old room protocol is gone (`legacy.go` deleted in 0.3.47): a hello without `proto` is refused
  as `relay_version`. Redeploy the relay only after players run mod 0.3.47 or later.
- `LMP_PASSWORD` is required. Never log message contents or lobby passwords. Relay tests:
  `cd relay && go test ./...` (also run by `scripts/test.sh`).

## Shipping
- Push finished, tested work straight to the `test` branch (fetch it and merge/rebase onto it
  first; bump `VERSION` in main.lua and add a CHANGELOG section). Each new version there publishes
  a pre-release `v<version>-test`, which the owner's game installs by itself
  (`"auto_update": "test"`). The owner merges `test` into `main` for full releases.

## Testing
- `scripts/test.sh`: Go tests and two fake games (test/harness.lua) through a local relay in eight
  sims. In each, both games host when their level loads and B joins A with Ctrl+F3 (the harness
  presses it once B hosts); before B joins, A shelves book 6 (in the save B loads: the replay must leave its floor copy as is);
  while B loads A's save, A shelves book 1, which B must get from the
  replay, inserted once. Sims: `relay` (no Steam), `steam` (fake Steam, friends visible), `closed`
  (as steam, but A takes no new players for 6 s: B is refused and hosts until it gets in), `token` (friends hidden: relay-
  brokered, Steam route, token enforced) and `switch` (token plus route flips and a Steam outage,
  asserting no lost lines), `restart` and `restart-steam` (the relay is stopped for 3 s mid-play,
  the player on the relay / on Steam: nobody may be dropped) and `stack` (A carries all books for
  26 s: lines and game work per second on B stay flat, pick-ups applied once; `LMP_TEST_STACK=1`), each under `lua5.4` with the bridge in-process (the DLL built as a
  Linux .so; `steam_fake.go` fakes Steam through a shared folder, env `LMP_FAKE_STEAM*`).
  Route/outage hooks (`net_set`, `LMP_TEST_ROUTES_*`, `LMP_TEST_OUTAGE`, both on B's frames) work
  under `dev_mode` only. A flaky sim is a bug until shown otherwise: loop it (`SIMS="steam steam ..."`
  with `KEEP=1`) and read both bridge.log files; 0.3.48 found two real races that way.
  Ghost (`tools/ghost`) is a real-relay client for manual runs. Both connect when their level loads; the harness waits until they see each other
  before its script starts, and paces frames on real time through the DLL's `now`/`sleep` (never
  busy-wait on `os.clock`: it counts CPU time, which the bridge's threads push ahead). Steam can
  only be tested on Windows with Steam running.
- No `lua5.4` in a cloud session? Build one from `third_party/lua-5.4.7` with a 15-line `main()`
  that sets `arg` and runs the script (gcc is there); no package install needed.

## Secrets
- Never commit real relay addresses, passwords, LAN IPs or player names. They live in
  `local/friend-config.json` and `relay/.env` (both gitignored).
