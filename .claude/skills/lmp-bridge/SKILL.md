---
name: lmp-bridge
description: Rules for LibrarianMP's Go bridge DLL (bridge/): build, rooms and joining through the relay, sequenced links, relay restart, host token check, updater and fallback updater, relaunch. Use before changing or reviewing anything in bridge/.
---

# LibrarianMP bridge

Each rule below was found the hard way (most by link_chaos_test.go or a real session). Keep it current: when a change alters one, update this file in the same commit. To read bridge.log files, use the bridge-log-triage agent.

## Rules
- bridge/ builds as the DLL only (`-tags dll -buildmode=c-shared`, cgo, MinGW-w64; Lua C module
  `luaopen_lmpnet`, see dll.go/lmpnet.c), loaded into the game. Its version is `NetVersion` in
  bridge/main.go = `NET_VERSION` in main.lua. Inside the game never call `os.Exit`/`log.Fatal` (it
  closes the game): use `stopRun`.
- UE4SS exports no Lua API: the DLL links its own Lua 5.4.7 (UE4SS's version) and uses it on the
  game's state. Keep lmpnet.c to calls that allocate nothing (type checks, tolstring on strings,
  pushinteger).
- No Steam (removed in 0.3.67): the bridge never loads `steam_api64.dll`. Every session goes
  through the relay; don't add a Steam route back without the owner asking. The plan (docs/PLAN.md
  §7) now also wants a LAN path (direct IP, then discovery) under the same gameplay protocol, and
  keeps Steam sockets as an optional spike: build the transport seam when the second transport is
  written, and keep `link.go` and the hub transport-independent. The player limit defaults to four
  including the host and is host-settable to any integer of 2 or more, bounded by the effective
  capacity (plan §9.1: host's `max_players`, relay `LMP_MAX_PLAYERS`, safety ceiling; the lowest wins). The numbers live in `limits.go`
  (`DefaultPlayers` 4, `SafetyCeiling` 8, provisional; they repeat /limits.json and a test fails when
  they differ); `effectiveCapacity` is the one computation. `runRoom` keeps the host's request apart
  from the effective value, learns the relay's ceiling from its welcome and tells the mod with a
  `capacity` line; every join check and listing uses the effective value only (`atCapacity`,
  `joinReason` in joincheck.go: the host decides every join, build and pid included). A seat is
  held from the host's yes (`adm.reserve`, 30 s) through the relay's introduction to the link: join
  checks count `seats()` (hub peers, members, promised seats), never `h.count()` alone, or joins decided
  together all take the last seat (found in the M1 review; the `burst` sim and a Go test guard it).
  Identity: `pid` is the number in `Mods/LibrarianMP/player-id.txt` (identity.go, made once, repaired
  when missing or corrupt); a join with a pid that a live member or the host already uses is refused
  `duplicate_id`, only a member whose relay connection is gone can come back. The hello's `build` is
  the SHA-256 of the game executable (`LMP_BUILD` overrides it in tests; `unknown` when unreadable,
  which never matches): the relay and the host both refuse a mismatch with `game_build`, before any
  save moves.
- The bridge runs `runRoom` (room.go): every game hosts its own session (the hub) when its level
  loads (`hosting` on) and becomes a client only on the player's `net_join` (Ctrl+F3, later the
  Lobby Browser); leaving or losing that game (`endSession`) hosts again. There is no automatic
  join-or-host search any more: never add one back. Players join through the relay's lobby list
  (`join_req`, brokered by the host: `join_ask`/`join_ans`/`join_peer`). A player's id (`pid` to
  the relay, the hub's key) is random per run. Host options: `privacy` (`public`, listed, locked
  when `lobby_password` is set; or `private`, code only: the host refuses a join without
  `with_code` too), and `max_players`/`accepting`/`privacy` changeable live through `net_set`. An
  old config (no `privacy`) is public, and `who_can_join: anyone` ignores its password. The room
  code reaches the mod as `{"t":"room"}` and is kept for the whole hosting session (reopening after
  a relay restart asks for it back). `net_join` takes `lobby` or `code`, and `pass`; refusals
  (`full`, `closed`...) reach the player as `lx` and break the link at once (link.go).
- Joining (hub.go): hello gets a welcome only; the joiner loads the host's save (savegame.lua), then
  sends `ready`; the hub replays its keyed state (`replay` ... `replay_end`) and only then
  broadcasts `join`. A peer that never got ready is never announced, nor its leave. The replay is
  the latest state per key, so applying it must stay idempotent (a "shelved" for a book already in
  that slot does nothing, not even a show: the save drew it; "fly", "throw" and "spell" lines are
  skipped during a replay). Every player link is sequenced (`link.go`: numbered frames, acks,
  unacked buffer, `lo`/`lk` open with each side's received count), so nothing is lost when the
  relay drops lines or restarts.
- Link rules that keep it correct (each found by `link_chaos_test.go` or `link_burst_test.go`; keep
  those tests passing): only the next sequence number is delivered; unacked lines are sent again
  after 1.5 s without progress (a lost tail with nothing after it), 64 at a time, the wait doubling
  up to 12 s while it brings no progress; the receiver keeps lines that arrive after a gap and its
  `rq` lists only the missing ones (never resend the whole backlog on a request: under a steady
  stream that became a flood, 0.3.48); a peer that still needs lines dropped from a full buffer
  breaks the link (`gap`) instead of asking forever.
- Relay restart: `_down` forgets every relay id (the relay numbers from 1 again). The player asks the
  host's new lobby to take it back with `join_req` `room_code` + `host_pid` (never through the
  list: private rooms aren't in it), gets a new token and sends it as
  `lo` `res`; the host admits it in `hostOpen` (`mem.tok` becomes the new token so a repeat is
  accepted). Grace: 90 s (`relayGrace`).
- Every `lo` reaching the host goes through `hostOpen` (room.go): `res` continues a session (from
  the member's relay id, or with a new token after a restart), a repeat of the first open (same
  token, same relay id) goes to the link, anything else from a known player is a restart (fresh
  session).
- The host enforces the relay's one-time token (`admit.go`): a player's first `lo` must carry it,
  from the relay id the relay announced. Unknown tokens are ignored so the player retries (the
  token can arrive after the first `lo`); an open without a token is refused, so a stranger's
  messages never reach the hub.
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
  (`scripts/build.sh` checks they match; the steps are in lmp-ship).
- Restarting the game (bridge/relaunch_windows.go): never wait in a child of the game, since Steam
  counts the game's children as the game and ignores a launch while they live. The helper is
  created through WMI (Win32_Process.Create) so it sits outside the game's process tree. What it
  starts (`relaunchTarget`): the game's exe when Steam didn't launch it (no `SteamGameId` /
  `SteamClientLaunch=1` in the environment) or for a test copy (steam_appid.txt), else
  `steam://rungameid/<app>`; the fallback updater's restart follows the same rule.
- A run ends when `ipc/session.txt` changes (a new session) or the mod sends `quit`; the DLL stays loaded.

