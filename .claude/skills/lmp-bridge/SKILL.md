---
name: lmp-bridge
description: Rules for LibrarianMP's Go bridge DLL (bridge/): build, Steam flat API, rooms and joining, sequenced links and route switching, relay restart, host token check, updater and fallback updater, relaunch. Use before changing or reviewing anything in bridge/.
---

# LibrarianMP bridge

Each rule below was found the hard way (most by link_chaos_test.go or a real session). Keep it current: when a change alters one, update this file in the same commit. To read bridge.log files, use the bridge-log-triage agent.

## Rules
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

