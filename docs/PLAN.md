# LibrarianMP — Project Specification and Roadmap

Last updated: 2026-12-09 (replaces the 2026-12-05 brief; its still-valid decisions are carried
forward below, the rest is in git history).

How to read this file: don't read it whole. Read §13's "Suggested order of work" (a numbered list
1 to 12 whose items are labelled M0 to M11, so list number = M number + 1: grep `**M<n>:`) and the
sections the current milestone names (numbered `##` headings: grep them). When a milestone lands,
tick its `[ ]` in §13 in one line and update the skill whose rules changed, in the same commit. Never
silently drop a requirement: change it here first, and say why.

Labels used throughout: **Verified** (read in the code or a test this session), **Documented**
(stated in repo docs, not re-checked), **Hypothesis / Investigate** (not known: find out before
building on it). Status words: Implemented, Partial, Experimental, Missing, Unverified.

Working rules from the owner: credit only TuyauEtanche; no real relay addresses, passwords, LAN
IPs or player names in git; no decompiled game code in the repo; ask before large deletions.

---

## 1. Project overview

LibrarianMP is an existing co-op mod for *Librarian: Tidy Up the Arcane Library!* (Steam app
4197610, Unreal Engine 5.5, game build 5.5.3-39772772 at the last study). It runs as a UE4SS Lua
mod (experimental UE4SS build in `package/ue4ss`; stable 3.0.1 does not support UE 5.5) with an
in-process Go networking DLL and an optional Go relay.

Goal: several players cooperate inside **one shared library**. Single-player gameplay stays as the
game made it. The library is one shared simulation (books, shelves, progress, spells), not just
avatars of other people.

Today's experience (Implemented, see §3): every player runs their own game in the host's
library; others show as avatars with name tags; picking up, carrying, dropping, throwing and
shelving a book shows for everyone; shelving counts for everyone's progress (Unverified, §15).

## 2. Confirmed project decisions

1. **Player limit: 4 by default, host included** (one host + up to three clients), and the host
   can set any supported number of 2 or more by hand: in Create, live from the pause panel, or
   `max_players` in `config.json`. "Any number" is not "unlimited": the effective capacity is the
   lowest of three limits (§9.1). One effective limit is enforced consistently in session
   management, the lobby listing, the join handshake and game integration (host and relay both).
   Nothing may be sized by a literal 4 (ids, arrays, UI lists). Four is the default and the
   initial tested baseline, not a product maximum; larger sessions are allowed but untested until
   tested, and the UI says so past 4.
2. **Two progression modes, both required:** Fresh Cooperative Library and Imported Single-Player
   Library (§6).
3. **Two network modes, both required:** LAN and online, sharing one gameplay protocol (§7).
4. **Host-authoritative gameplay.** Clients request, the host validates and commits. The relay
   forwards and brokers; it never decides gameplay (§4.3).
5. **Separate cooperative saves.** A cooperative library never overwrites a single-player save.
   Only the host writes the canonical shared-world save (§10).
6. **Shared library state.** Rows, collections, unlocks, discoveries, evaluation and shelf state
   belong to the team. Ability unlocks are shared; activation stays individual (§8.5).
7. **Extend, don't rebuild.** The existing relay, bridge, sync, UI pak, updater, tests and
   safeguards stay unless an investigation shows a concrete reason to change one.
8. Carried forward from the earlier plan, unchanged: the Archipelago-style UI (Lua drives a
   Blueprint pak, §11); Multiplayer menus modelled on Over the Hill (Server / Create / Join by
   code); rooms are Public or Private with a relay-issued `XXX-XXX` code; lobby password on
   Public rooms only; hosting is chosen in Create and the game's Play / Continue stays solo;
   Steam Deck / Linux (Proton) supported; optional host migration, off by default (post-1.0
   unless noted, §16).

**Decisions changed by this specification** (the owner's instruction of 2026-12-09 overrides the
old "ask before changing Decisions" rule):

| Old decision | Now |
| --- | --- |
| Max players 2 to 8, default 4 (earlier drafts: "hard cap 4 for v1") | No fixed maximum. Default 4, host-settable to any whole number of 2 or more, bounded by the effective-capacity rule (§9.1) and the provisional safety ceiling of 8. Historical: the bridge, config and relay clamped to 2 to 8 until 0.3.73 (M1). |
| Relay only; Steam networking removed in 0.3.67 | Relay stays the baseline online transport. Steam networking is an investigation (§7.4), not a commitment; Steam matchmaking and gameplay transport are separate concerns. |
| Every session goes through a relay | Online does. LAN needs a path that works without a public relay (§7.2). |

## 3. Current project status

Evidence: source read on 2026-12-09, `CHANGELOG.md` top section (0.3.72), `docs/game-notes.md`.
Tests were **not run** for this documentation task.

### 3.1 Architecture today

```
game (UE4SS Lua mod) <-- JSON-lines files in Mods/LibrarianMP/ipc --> bridge DLL (in the game)
                                                   <-- sequenced links via relay --> other players
```

- **Lua mod** (`mod/LibrarianMP/Scripts`): `core`, `config` (versioned, migrated), `ui`, `menu`,
  `net`, `avatars`, `books`, `debug`, `perf`, `savegame`, `savesync`, `updater`, `game`. One shared
  Lua environment; all game-object work runs in the character tick on the game thread.
- **Bridge** (`bridge/`, Go, `LibrarianMP-Net-<ver>.dll`, bridge 0.11.0): links its own Lua 5.4.7.
  `room.go` runs a session through the relay; `hub.go` is the host's hub (player ids, join/leave,
  forwarding, a keyed "latest state" store replayed to joiners); `link.go` sequences, acknowledges
  and resumes every player link after a relay restart; `update.go` / `relaunch_*.go` the updater.
- **Relay** (`relay/`, relay 0.5.0, protocol 4): lobby coordinator (registry, list, join
  brokering, room codes, privacy, version check, forwarding in a star around the host, `/healthz`,
  Docker image). It keeps no game state. Message type `hello` carries `ver`, `net`, `build`, `pid`.
- **UI pak** (`ui/`): ModActor plus nine generic widgets; `menu.lua` builds the Multiplayer menu.
- **Tests**: `scripts/test.sh` (Go tests for bridge and relay; Lua `savesync`, `config`, `perf`,
  `fallback_update` tests; five two-game sims `relay`, `closed`, `restart`, `code`, `stack` through
  a local relay and the real DLL built as a `.so`); Ghost (`tools/ghost`) simulates a player on a
  real relay. A Stop hook runs the regression suite; port 17999 busy means the owner is testing.

### 3.2 Feature status

| Requirement | Status | Evidence / gap |
| --- | --- | --- |
| In-process networking, sequenced resumable links | Implemented | `link.go`, `link_*_test.go`, `restart` sim |
| Relay lobby registry, list, brokering, version check, privacy, room codes | Implemented | `relay/coord.go`, 0.3.70; `code` sim |
| Version / protocol refusal | Built in 0.3.73 (M1); real-game run pending | The hello carries the SHA-256 of the game executable as `build`; the relay and the host both refuse a mismatch, an empty build or `unknown` (`game_build`) before any save moves. Mod-version mismatch behaviour on the host side: Unverified |
| Host / client roles; client ignores world events until replay | Implemented | `hub.go` header, `S.role`, `S.joined` |
| Join flow: host forces a save, joiner backs up own saves, installs host save in slot 30 (`coop_slot`), loads it, replay then "joined" | Implemented | `savegame.lua`, `savesync.lua`, `hub.go` replay |
| Player identity | Built in 0.3.73 (M1) | `pid` is the lasting number in `Mods/LibrarianMP/player-id.txt` (repaired when missing or corrupt). A join with a pid already used by a live member or the host is refused (`duplicate_id`); a member whose connection is gone can come back. Names are display-only; the pid is an identity, not authentication |
| Configurable player limit (default 4, host-set, bounded by §9.1) | Built in 0.3.73 (M1); sizes above 4 untested | Effective capacity = lowest of `max_players`, relay `LMP_MAX_PLAYERS`, safety ceiling 8 (`limits.json`, provisional), computed in the bridge and shown by the status panel (`n/capacity`, "untested size" above 4, requested vs allowed). Gaps: Create tab and pause-panel control (M5, M8); no LAN limit (no LAN transport yet) |
| Player sync (position, rotation, animation) | Partial | `pose` messages from the tick hook, 0.15 s interpolation. Avatar models: `3d`, placeholder, billboards, meshes. Animation / movement-state fidelity: Unverified |
| Book pickup, carry (stacks), drop, throw, shelve, glow, spell auto-shelving | Implemented (peer-driven) | `books.lua`; each game applies the action locally and broadcasts it. Applies remote shelving through the game's own `InsertBook` / `ReturnBookToCase` |
| Book identity | Partial | `book:<AssetIdx>\|<Chapter>` plus actor-name suffix for duplicates (`book_key`, `pick_book`). Uniqueness over all 3,072 books: **Unverified** (§15) |
| Host validation of book / shelf actions | **Missing** | The hub stores keyed state and forwards; it does not validate, reserve or arbitrate. The old plan's "first request wins" is a plan item, not code (no conflict handling in `books.lua`; game-notes.md records two players holding one book as an open item) |
| Explicit book states (ground, reserved, carried, dropped, shelved) | Missing | Only `st` values on messages (`held`, `carry`, `fly`, `throw`, `placed`, `shelved`, `spell`) and `S.remote_held` |
| Inventory ledger (who holds what, host-side) | Missing | Each game's bag is local; a leaving player's books are dropped where they stood (documented behaviour) |
| Shelf occupancy agreement | Partial | `S.slot_of` per game; a drift check (checksum every 60 s) is planned (old step 7), not built |
| Shared progression (counters, completed rows) | Unverified | Remote shelving goes through `InsertBook`, which raises the game's counters on each machine; never checked with two games |
| Magical abilities | Partial | Remote spell shown through `ReturnBookToCase`; no host validation; shared unlocks / activation split: Unverified |
| Reconnect | Partial | Link resumes after relay restart / short drops. Player-level "reconnect, replay missed events" is documented in the old plan, not confirmed built; a returning player does a full join today (Unverified) |
| Hosting on map load | Implemented, to be replaced | Solo play still hosts when `hosting` is true (default); Multiplayer menu / Create replaces it (M5) |
| Multiplayer menu | Partial (Experimental) | 0.3.72: Ctrl+F2 opens it in a level; Join by code tab works; Server and Create tabs "Coming soon"; no main-menu button yet |
| LAN discovery / direct IP | **Missing** | No UDP, mDNS or direct-connect code in bridge or relay. A relay can be run on a LAN (`servers` is an ordered list; Ghost's `start-relay.bat`), which gives LAN play but not discovery or relay-less play |
| Steam invites / Steam transport | Removed (0.3.67) | Steam is only the launcher for the updater restart |
| Fresh cooperative library (own save) | **Missing** | The host plays in their own save; the game's autosave rotation writes there |
| Imported single-player library | **Missing** | Not implemented and not investigated beyond the save-slot file copy used for joins |
| Cooperative save isolation, backups, recovery, migration | Partial | Joiner side is isolated and backed up (`save-backups/`). Host side: none (see §10, a serious finding) |
| Status panel, ping, pause session panel, kick / ban | Partial / Missing | Status panel partial (old step 5); pause panel, kick, ban, `bans.json` not built |
| Updater, bug report zip (Ctrl+F12), config migration, dev mode | Implemented | Updater prompt UI and Mod Settings still keys / missing |
| Host migration | Missing | Post-1.0 (§16) |
| Packaging, Proton | Implemented / Unverified | Zip and uninstaller exist; Proton pass not done |
| Bridge DLL signing | Missing | Smart App Control blocks unsigned DLLs (old step 13) |

## 4. Target architecture

Logical responsibilities, mapped to today's modules. **No refactor to match these names.** Move
code only when a milestone needs the seam.

| Layer | Responsibility | Today | Gap |
| --- | --- | --- | --- |
| 4.1 Game Integration | Everything that touches the game: player pawn, books, bag, shelves, spells, progression, save load/serialize | `books.lua`, `avatars.lua`, `savegame.lua`, `game.lua`; knowledge in `docs/game-notes.md`, `docs/game-classes.txt` | Keep game calls out of net code. Add a startup check that every class and function in game-notes exists (planned in the old plan, status Unverified) |
| 4.2 Session Manager | Create / join / leave, identity, capacity, connection state, reconnect, end | `net.lua`, `bridge/room.go`, `hub.go`, relay `coord.go` | Lasting `pid`, configurable limit (default 4), reconnect as a first-class state |
| 4.3 Authority Manager | Validate and commit book, inventory, shelf, progression and ability changes; resolve races | **Absent**: peers apply and broadcast. `hub.go` is a store-and-forward | The central new work (M2, M3) |
| 4.4 Replication Manager | Initial sync, incremental updates, ordering, de-duplication, reconciliation, resync | `hub.go` keyed state replay, `link.go` ordering, per-line `seq` | Incremental authoritative events, revisions, drift check |
| 4.5 Transport | Interchangeable connection methods under one protocol | Relay only (bridge `relaylink.go`) | LAN transport (M7), Steam optional (§7.4). Add the abstraction at the point the second transport is built, not before |
| 4.6 Persistence | Fresh / imported coop saves, autosave, validation, backups, recovery, migration | `savegame.lua` / `savesync.lua` for join transfer only | Host-side coop save system (M4) |
| 4.7 User Interface | Menus, lobby, player list, notices, indicators | `ui/`, `ui.lua`, `menu.lua`, status panel | §11 |

**Authority model (target).** Today every game is the author of its own actions. Target: the
local game still plays the action immediately (carrying a book must feel instant), sends a
*request*, and treats the host's answer as truth. On a rejection the local game undoes the action
quietly, as the old plan describes ("the book stays in their hand", no error). Hub state stays
the replay source for joiners and becomes the validated state, with a revision per object.

**Data flow.** Mod (Lua, game thread) to bridge (files) to hub (host) to links to clients. The
hub already runs on one goroutine, which gives a natural total order of host decisions. Where the
host's validation needs game knowledge (is this slot empty, is this the right shelf), the host's
Lua mod decides and the hub only orders and forwards: the Go hub does not know the game.
Investigate whether validation belongs in Lua (game knowledge, game thread) or in the hub (strict
order, no frame dependency); the recommended start is a Lua authority module on the host with the
hub unchanged, because the hub has no game model.

## 5. Session lifecycle

| Phase | Today | Target |
| --- | --- | --- |
| Hosting | Level load starts hosting if `hosting` is true; relay registers the room, replies with code | Multiplayer → Create chooses library mode (§6), privacy, name, password; solo play hosts nothing. Player limit (default 4, host-configurable, shown as the effective value, §9.1) |
| Initialisation | Host's current save is the world | Fresh or imported coop library with a session id, own coop save (§10) |
| Joining | `savereq` → host forces autosave → chunked transfer → joiner backs up, installs slot 30, loads → `ready` → replay → `join` broadcast | Same flow, plus version / build / game-build / session-id checks before the transfer, a player-limit check on the host, and the replay carrying authoritative revisions |
| Synchronisation | Pose stream; event messages; replay on join | Requests / commits with revisions, periodic checksum drift check |
| Leaving | Held books dropped where the player stood | Host reclaims the player's books through the ledger (state back to dropped at the last known position); others see "left" |
| Reconnect | Link-level resume after relay restart; player-level: Unverified | Returning within a grace window (30 s, old plan) resumes by `pid` and replays missed events without a save reload; after the window a full re-join |
| Termination | Host quits: clients return to the main menu | Same, with a final host save and a clear message. Host migration is post-1.0 |

Every exit, drop and return has a message and a next step (carried from the old plan).

## 6. Progression modes

Both modes create a **cooperative library** with its own id, save slot(s) and generation counter.
The host selects the mode in Multiplayer → Create → Library.

### 6.1 Fresh Cooperative Library
- Start from the game's own new-game initialisation, through whatever the game uses today to
  start a new save (Investigate which function; do not guess names).
- Create a session id and a coop save that belongs to the mod; initialise shared progression.
- Never touch single-player slots.
- Acceptance: a new coop library starts with the original starting state; single-player slot
  files are byte-identical before and after (§14 test P1).

### 6.2 Imported Single-Player Library
- List the player's save slots (`saves_dir()` already resolves `%LOCALAPPDATA%\Librarian\Saved\SaveGames`; slot folders are read by `slot_folder` / `read_slot`).
- Validate the selected slot (files present, loadable, compatible game build) before offering it.
- Import by **copying the slot's files into a coop slot** and loading that, which is what the
  join transfer already does for a joiner (Implemented for transfer, Unverified as an import
  path). Preserved by construction: shelf occupancy, books, rows, unlocks, because the game loads
  its own file.
- The original is read-only to the mod. Back it up first anyway (`save-backups/`).
- **Blockers / investigation before this ships** (do not ship a lossy importer):
  1. What the game's save contains and whether it holds everything the team shares (rows,
     collections, unlocks, discoveries, evaluation). Use the Ctrl+F7 save dump (dev mode).
  2. Whether the coop session needs data the single-player save lacks (session id, per-player
     state), and where to store it (a sidecar file beside the slot, never inside the game's file).
  3. Whether the game loads a save from a non-standard slot number without side effects
     (`coop_slot` 30 works today for joiners: Documented).
- Acceptance: import, save, quit, reload gives an identical library (§14 test P2); original
  untouched.
- **Release exception record:** import is required (§2.2). If these blockers are unresolved at a
  release, shipping Fresh only is an explicit exception, not a change of decision; note here which
  blocker stands and that §14 P2 remains unmet. Current state: not investigated, no blocker verified.

## 7. Networking architecture

One **gameplay protocol** (JSON-lines messages with `t`, `from`, `key`/object id, `seq`,
revision), independent of transport. The transport delivers ordered, reliable byte lines per
peer: online it is the sequenced link over the relay (today's only transport); on a LAN it is a
direct socket (§7.2, not built) or, as a fallback, a relay.

### 7.1 Online (relay), baseline
- Preserve the relay, its protocol 4, room codes, privacy, resume and Docker image. Changing the
  protocol is permitted only for a stated need (the player limit is a value, not a protocol change).
- The relay is a **forwarder and broker, not an authority**: no game state, no validation. The
  host's game is the authority. The relay enforces only what it already does (password, version,
  rate limits, listing); the effective player limit (§9.1) is enforced by host and relay both; the relay's part is its operator's `LMP_MAX_PLAYERS` ceiling, which also clamps a host's request, and the host UI must say so.
- Online is not "done" because a relay exists: it needs M6's tests (NAT, interruptions, real
  internet) and the operator docs.

### 7.2 LAN
Required: discovery, hosting, joining, direct IP, session validation, same gameplay sync.
- **Missing today** (§3.2). Options, in the recommended order:
  1. **Direct connection:** the host's bridge also listens on a TCP port; a joiner enters an IP
     (`host:port`) and the same hello / welcome / sequenced-link code runs over that socket.
     Reuses `link.go` and the hub unchanged; only the "lobby brokering" step differs.
  2. **Discovery:** UDP broadcast (or mDNS) announcing the session on the LAN: name, host, players
     n/`max_players` (the actual effective capacity, never a fixed count), versions, session id. No
     external service.
  3. A relay on the LAN (works today) stays a supported fallback (relay-backed LAN).
- Investigate: Windows Firewall prompts when a game process starts listening (a player-facing
  risk, §15); the in-process DLL listening inside the game; Proton / Deck networking.
- Authority and validation are identical to online: the LAN host is the same host.
- **Capacity on LAN:** relay-less LAN (direct IP / discovery) has no relay, so no operator
  ceiling: the effective limit is the host's `max_players` bounded by the implementation safety
  ceiling (§9.1), enforced by the host's own listener. A LAN session that uses a relay
  (relay-backed LAN) is also bound by that relay's `LMP_MAX_PLAYERS`, and the host sees requested
  and allowed values. Open decision: the value of the safety ceiling.

### 7.3 Matchmaking versus transport
Finding rooms (relay list, code, LAN broadcast, Steam lobby) is separate from carrying gameplay
(relay link, direct socket, Steam sockets). A Steam lobby does not provide gameplay networking.

### 7.4 Steam (investigation, not a commitment)
Order of preference: (1) existing relay, (2) Steam Networking Sockets **if** the mod can reach
the Steamworks interfaces from the bridge DLL (the game process already has `steam_api64`; this
is a hypothesis), (3) an independent relay anyone can self-host (exists), (4) direct internet
connections as an advanced option (shares the LAN code, adds port-forwarding burden).
The mod makes no Steam API calls today (Documented); Steam invites were dropped in 0.3.60 /
0.3.67 because they did not work from inside the game. Do not reintroduce Steam without a
spike that proves access, and document operational and distribution needs first.

### 7.5 Protocol responsibilities
- Handshake: mod version, net version, protocol, game build id (SHA-256 of the game executable, built in M1), session
  id, `pid`, name. A mismatch is refused with a reason code and a plain message, never a desync.
- Delivery: reliable ordered for permanent changes (pickup, drop, shelve, progress, ability
  results); latest-wins and rate-limited for pose. Never stream all 3,072 books: only changes and
  the objects in someone's hands (the `carry` stream is per held book).
- Validation: bounds on message size (relay 64 KB), field types, rate limits, `from` set by the
  hub (already: the hub overwrites `from`), reject requests for objects the sender doesn't hold.

## 8. Shared-world synchronization

Target behaviour per system; "today" is in §3.2. Where the game provides a function, call it
(rule from CLAUDE.md); investigate before inventing.

### 8.1 Players
Position, rotation, movement state, animation, identity, carried-book state, connection state.
Today: `pose` from the character tick. Investigate the character's animation state source
before replacing the avatar representation. Slow senders (low-fps clients) look choppy: send at
a steady rate and extrapolate briefly (old step 12 note).

### 8.2 Books
One stable identity per logical book. Track: identity, series, volume, position, rotation, state,
holder, shelf location, state revision. Titles are never identities.
- Today's key is `AssetIdx` + `Chapter` plus actor-name suffix. **Investigate:** does this
  uniquely name all 3,072 books, and is the actor name stable across machines and saves?
  If not, build a mapping table (logical id to local actor) created once per level load on every
  machine, from data both machines share.
- Series and volume: presumably what `AssetIdx` / `Chapter` mean (Hypothesis).

### 8.3 Book states
`on_ground`, `reserved`, `carried`, `dropped`, `shelved`. Allowed transitions, host-validated:

```
on_ground/dropped --request pickup--> reserved --commit--> carried(holder)
carried --drop/throw--> dropped (position) --rest--> on_ground
carried --shelve request--> reserved(slot) --commit--> shelved(case, slot)
shelved --take request--> reserved --commit--> carried
(spell) any non-carried --> shelved, committed by the host
holder leaves --> dropped at last position
```

A book is in exactly one state with one holder or slot. Duplicate requests lose: the host
processes in arrival order, the first wins, the loser's local action is quietly undone. `reserved`
exists so a slow link cannot produce two holders; it expires on a timeout. Throws are simulated
by each game from one launch message and settled by the host's "placed" (existing design, 0.3.59).

### 8.4 Inventory and shelves
- Host ledger: book id to holder / slot / revision. Pickup, drop, carry, transfer (only if the
  game's mechanics have it: Investigate), disconnect handling (drop where last seen, no book
  lost).
- Shelves: shelf id (bookcase full name is the same on every machine: Documented), slot count,
  occupancy, completed rows, placement validation. All clients converge on the host's state; the
  drift check (checksum every 60 s, resync a differing shelf) is the safety net.
- Do not sweep all books or bookcases per event (CLAUDE.md / lmp-lua-mod).

### 8.5 Magical abilities and shared progression
- **Assemble:** host validates and commits the affected books. **Insight:** local highlighting,
  not synchronised. **Auto-Shelving:** host validates and commits placements; today the caster
  sends a `spell` message and receivers fly it through the game's own function. Keep that
  presentation, add host commit.
- Shared by the team: completed rows, collections, unlocks, discoveries, progression events,
  principal evaluation. Activation is individual.
- **Investigate first** (this is milestone M2's first task): the game's progress functions and
  whether counters are already correct on every machine because `InsertBook` runs everywhere. If
  yes, record it and test it; if no, call the game's progress functions on remote shelving and
  add them to `docs/game-classes.txt`. Where unlocks live (game manager, save data) is unknown.

## 9. Data model and identity

| Entity | Identity | Notes |
| --- | --- | --- |
| Player | `pid`: lasting random id from `Mods/LibrarianMP/player-id.txt` (built in M1), plus a per-session numeric `id` assigned by the hub (1 is the host) | Names display-only; `pid` is not authenticated, good enough between friends |
| Session | Session id (new) + relay lobby id + room code (`XXX-XXX`, stable for the session) | Session id also names the coop save |
| Cooperative library | Library id + generation counter incremented per host save | Basis for save validation, later migration of host |
| Book | Logical book id (to define, §8.2); today `book:<AssetIdx>\|<Chapter>` | Plus: state, holder `id`, slot ref, revision (monotonic per book) |
| Bookcase / slot | Bookcase full name + 0-based slot index | Same on all machines (Documented) |
| Message | `t`, `from`, optional `key` (hub state key), `seq`, `rev` | `key` lets the hub keep latest state; hub cap 20,000 keys |
| Protocol | relay `proto` (4), bridge `NetVersion`, mod `VERSION`, game build id, (new) gameplay-protocol version | All checked at handshake |

### 9.1 Player capacity: the effective limit
Three different values, never confused:
- **`max_players`**: the host's selected session size, host included; default 4
  (`DEFAULT_MAX_PLAYERS`), integer of 2 or more, set in Create, live from the pause panel, or in
  `config.json`. A request below 2 or not a number is invalid and falls back to the default.
- **`LMP_MAX_PLAYERS`**: the relay operator's ceiling on any lobby of that relay. It applies to
  every session that uses that relay, including a LAN session routed through it; a relay-less LAN
  session has no operator ceiling. Not a product limit.
- **Implementation safety ceiling**: a value protecting the transport and frame budget (message
  rates, buffers, avatar count). It has one source of truth (a single definition that the Lua mod,
  the bridge and the relay all read or are tested against; no independently chosen constants that
  can drift apart). **Decided (owner, 2026-12-09):** the ceiling is 8,
  host included, and **provisional**: not a measured or validated limit. The default stays 4.
  Capacities above 4 are labelled untested in the UI and docs, and the ceiling is not raised
  without real multiplayer tests at that size. The one source is `/limits.json`; `bridge/limits.go`,
  `relay/limits.go` and `config.lua` repeat it and a test in each fails when they differ.

**Effective capacity = min(`max_players`, relay `LMP_MAX_PLAYERS` when a relay is used, safety ceiling).**
Four values are kept apart: host-requested capacity, relay operator capacity, safety ceiling,
effective session capacity. The effective value is computed once per language from that single
source, stored in one place, and used by the join check, the lobby listing, the UI, and every list
or array (nothing is sized by a literal 4). The host's requested value is preserved when a relay
or transport imposes a lower one (never overwritten); the host sees both ("Capacity 8 requested,
6 allowed by this relay").

Live changes: lowering capacity below the current participant count disconnects no one and
refuses new joins; joins are allowed again once the current participant count falls below the
effective capacity. The UI keeps both the participant count and the effective capacity visible
(`n/capacity`). Anything above 4 is labelled untested until §14 N0b/N1 have run at that size.

Participant counts always include the host: capacity 4 is one host plus three clients.

## 10. Save architecture

Investigation first (Ctrl+F7 dump, `savegame.lua`): the game saves to
`%LOCALAPPDATA%\Librarian\Saved\SaveGames` in slot folders (a folder, game data and slot data
files; the mod writes these through plain file copies, never through the game's save objects).
Prefer reusing this native format (it works for the join transfer today). Do **not** assume a
custom JSON save; a sidecar file beside the coop slot may hold mod-only data (session id,
library id, generation, `pid`s).

**Serious finding.** Today the host plays inside their own save: the game's autosave rotation
writes there, and "forces a fresh save" for each joiner writes the newest autosave slot. So a
cooperative session on the host **modifies the host's single-player progress**, which conflicts
with decision 5. The joiner side is isolated (slot 30 plus `save-backups/`). Fixing the host is
M4: a hosted coop library lives in a coop slot loaded at Create; the host's own slots are left
alone. Not fixed in this task.

| Concern | Design |
| --- | --- |
| Fresh | §6.1; coop slot, sidecar metadata |
| Import | §6.2; copy, never modify the original; back up first |
| Isolation | Coop slots (host: a reserved slot range, joiner: `coop_slot`) never overlap single-player slots. Check what the game's own slot picker does with them (Investigate) |
| Saving | Only the host writes the canonical save: on a timer, on leaving, on a shelf milestone; atomic (write to temp, flush, rename); the game's own save function is preferred over file writes when it exists |
| Backups | Rolling backups of the coop slot (keep N, existing `prune`); a snapshot before any import or migration |
| Validation | On load: files present, sizes, checksum from the sidecar (adler32 exists in `savesync.lua`), game build, library id |
| Corruption / incomplete | Fall back to the newest valid backup and say so; never load a partial slot silently; never delete the bad copy |
| Migration | Sidecar carries `format`; a migration function per version step, tested with fixture saves, with a backup first (same pattern as `config_version`) |
| Joiner copies | Disposable; the host's save is the truth. Late joiners get a fresh transfer each time |

## 11. User experience

Keep the interface consistent with the game. UX principles carried forward: zero setup, everything
in-game for mouse / keyboard / controller, every status says what is wrong and what to do next
(icon plus words, never colour alone), never risk a player's saves and say so, don't interrupt
play, English and French from a strings table.

- **Main menu:** a Multiplayer button (placement needs the Ctrl+F4 menu dump) opening the
  full-screen Multiplayer menu: tabs **Server** (public rooms on the selected relay, filters,
  room card, incompatible rooms greyed with the reason), **Create** (privacy, max players (default 4; range 2 up to the effective supported capacity, §9.1, with the reason shown when a relay or the safety ceiling lowers it; a note past 4: untested),
  name, password, Library: Fresh / Imported slot / continue coop library, relay), **Join by
  code** (works today), and a **LAN** tab (§7.2) for discovery and direct IP. Q / E tabs, key-hint bar,
  Esc back.
- **Library selection (Create):** lists slots with validation state; Fresh versus Imported
  explained in one line each, with the "your saves are never changed" reassurance.
- **Join flow:** password prompt, first-time note ("You'll play in <host>'s library; your saves are backed up"), progress steps
  (Connecting, Waiting for host, Host is saving, Downloading save, Loading library), plain-message errors with one action each (Full, Wrong password / code, Banned, Version mismatch, Host left, Timed out).
- **Session:** status panel (bottom right; relay light, player count n/`max_players` (the effective capacity, never a fixed 4); host extras: room code with Copy,
  privacy, relay), pause-menu session panel (player list with ping and state, host: kick, ban,
  accepting toggle, end session; client: leave), join / leave / reconnect toasts, compact in-game
  indicators (name tags exist; add a small player list).
- **Updater and Mod Settings:** the updater prompt (main menu only) and Mod Settings screen
  (player, connection, interface, advanced, bug report button) replace today's keys
  (Ctrl+F11, Ctrl+F12) in M9.
- **Packaging / Proton:** UI pak is built by TuyauEtanche in the Unreal editor (`ui/BUILDING.md`,
  `docs/ui-kit.md`); Claude can't edit it. Content and behaviour stay in Lua so pak rebuilds
  are rare. Every screen works with a controller and at 1280x800; Deck needs the Steam launch
  option `WINEDLLOVERRIDES="dwmapi=n,b" %command%` documented first in troubleshooting.

## 12. Compatibility and security

- **Version gate:** mod version, net version, relay protocol, game build id (fix the empty
  `build`), gameplay-protocol version, session id on LAN. Refuse with a reason and the Update
  button when updating fixes it. Record the game build each mod version was tested on; warn when
  the installed game build is newer.
- **Save compatibility:** a joiner on a different game build than the host is refused before the
  transfer (a save from another build may not load).
- **Startup check:** confirm each class and function in `docs/game-notes.md` exists; turn off
  only the dependent feature when one is missing.
- **Validation:** host checks every request: sender is a joined player, object exists, state
  transition legal, rate and size limits, no trust in sender-supplied `from`.
- **Trust model:** friends-level. Passwords gate the relay; the room code is an invitation; the
  `pid` is unauthenticated; bans are best-effort. Never log message contents or passwords.
  LAN direct listening opens a port: default off or behind a prompt, validate the hello before
  any state, cap peers at the configured limit.
- **Supported:** Windows (primary), Steam Deck / Linux through Proton (target), single UE4SS
  experimental build shipped in the zip. **Mod conflicts:** installing and uninstalling must not
  break other UE4SS mods (merge `mods.txt`, remove only our files); co-op together with the
  Archipelago mod is not a goal. Smart App Control blocks the unsigned DLL: signing is M10.
- **Saves are never touched** by the mod's updater, config migration or uninstaller.

## 13. Development roadmap

Each milestone ends with tests passing, version bumps and a CHANGELOG entry (lmp-ship). Where it
says **Investigate**, do the investigation first, record the facts in `docs/game-notes.md`
(behaviour only; no decompiled code) and the skill, then build. Done work from the old plan is
kept as one line each.

**Done (from the old plan):** cleanup and modules (0.3.45); relay coordinator (0.3.46); sequenced
links and relay-only (0.3.47 to 0.3.67); host roles, state replay on join (0.3.52); UI pak and
tick source (0.3.65); room codes, privacy, join by code, config migration v6 (0.3.70 to 0.3.71);
Multiplayer menu stage 1 (0.3.72).

**Suggested order of work** (tick as they land):

1. [x] **M0: Verify and record** (done 2026-12-09; findings in docs/game-notes.md; the unlock store and autosave trigger stay open for M3 and M4). Run the full suite and the two-game manual pass; answer the
   §15 questions that are cheap (book-id uniqueness, counters on remote shelving, player-level
   reconnect, what the game does at a new game / save). No feature code.
2. [ ] **M1: Configurable player capacity and identity** (built in 0.3.73, awaiting the owner's real-game checks; not ticked yet). Default capacity 4; host-configurable
   session capacity (any integer of 2 or more up to the effective limit, §9.1); one effective-limit
   computation enforced consistently at relay, host, menu and game integration; relay-operator
   ceiling handling (`LMP_MAX_PLAYERS`; investigate and measure supported capacity first, no
   default change until then; host told when it lowers the request, requested value preserved);
   decide and implement the safety ceiling from one shared source (replacing the 2 to 8 clamp); config migration (old
   `max_players` values kept, invalid ones to 4, README and `config.lua` comments updated);
   correct UI ranges (no fixed 2 to 8, no `n/4`); compatibility with existing sessions and
   rooms (protocol 4 unchanged; an older relay or bridge still works with its own ceiling); lasting
   `pid` in `player-id.txt`; send the game build in the hello and enforce it. *Deps:* none.
   *Deliver:* limit+1 total participants refused with "Full"; limit changeable live without
   disconnecting anyone. *Accept:* §14 N0, N0b, N0c, N0d. *Test:* Go (hub / relay cap), config
   migration test, sims with default 4 (host + 3 clients, fifth participant refused), custom 6
   (host + 5 clients, seventh refused) and custom 2 (host + 1 client, third refused); build
   mismatch refused.
3. [ ] **M2: Authority for books and shelves.** Host ledger and revisions; request / commit /
   reject for pickup, drop, throw settle, shelve; `reserved` state; quiet local undo; player leaves
   → books dropped by the ledger; progress counters verified or fixed (§8.5). Key the ledger on `UniqueIDName` (M0), with a quiet startup check that warns once on an empty or duplicate id. *Deps:* M0, M1.
   *Deliver:* an Authority module (Lua, host side) over the existing hub, extended replay with
   revisions, new messages documented in lmp-lua-mod. *Accept:* no duplicate holders or slot
   conflicts under simultaneous requests; counters equal on all games. *Test:* new sims `race`
   (same book, same slot, near-simultaneous from two games) and `leave` (drop while carrying);
   unit tests of the ledger; the `stack` sim still passes its ceilings.
4. [ ] **M3: Abilities and shared progression.** Host commit for Assemble and Auto-Shelving,
   local Insight, shared unlocks (after investigating where they live). *Deps:* M2. *Test:* a
   `spells` sim with simultaneous activations; in-game check.
5. [ ] **M4: Cooperative saves.** Investigate the save contents and slot behaviour, then: host
   coop slot and sidecar, Fresh mode, isolation of single-player saves, atomic autosave, backups,
   validation and recovery. *Deps:* M0. *Accept:* §14 P1, P3 to P5. Imported mode (M4b) remains a required
   project goal (§2.2); it follows once the §6.2 blockers are closed. If a verified technical
   blocker remains, Fresh may ship first as an explicit release exception (record the blocker and
   the remaining §14 P2 criteria in §6.2); the requirement is not removed.
6. [ ] **M5: Multiplayer menu completion.** Create tab (Library selector), Server tab, main-menu
   button, join screen steps; end hosting on map load. *Deps:* M1, M4. UI pak changes need
   TuyauEtanche in the editor: walk them through, one step at a time.
7. [ ] **M6: Reliability and reconnect.** Player-level reconnect by `pid` with grace window and
   missed-event replay; drift check; network interruption handling; online validation over a real
   relay across NAT. *Test:* `restart` sim kept, new `drop` sim (link cut mid-play), manual
   online test.
8. [ ] **M7: LAN.** Direct-IP then discovery (§7.2). *Deps:* M1, M6. *Accept:* §14 N1 and N0c with no
   relay. Investigate firewall behaviour first.
9. [ ] **M8: Session UI.** Pause session panel, kick / ban, player list, status panel's remaining
   states (old step 7).
10. [ ] **M9: Updater prompt and Mod Settings, bug-report button** (old step 9); French text.
11. [ ] **M10: Steam Deck / Linux pass and DLL signing** (old steps 11, 13; SignPath first, Microsoft Artifact Signing fallback; ask before applying).
12. [ ] **M11: Polish:** slow-sender smoothing, release checklist run (the old plan named `docs/release-checklist.md`; it does not exist yet: write it), four-player soak as the baseline, plus a separate larger configured-session soak (e.g. 6), reported as untested until it passes.
13. [ ] **Steam transport spike** (optional, §7.4), only after M7, only if cheap.

Release rhythm (carried forward): `test` shouldn't run far ahead of `main`; after a passing
real-game test with a friend, the owner merges `test` into `main`. One coding session at a time on
`test`.

## 14. Testing matrix

Kinds: **A** automated (`scripts/test.sh`: Go, Lua unit, two-game sims, Ghost); **G** in-game
(owner or a tester with the real game, one machine); **M** multiplayer integration (two to four
participants, host included, on real games / PCs; more only for the larger-limit check); **V** manual validation (checklist). Nothing here is claimed to pass: all
rows are targets until run. Existing sims `relay`, `closed`, `restart`, `code`, `stack` cover the
connection, closed-door, relay restart, private room and carry-stack cases only.

| # | Scenario | Expected outcome | Kind | Covered today |
| --- | --- | --- | --- | --- |
| B1 | Two players pick up different books | Both hold theirs; each shown in the other's game; one holder per book | A (sim), G | Partial (`stack`) |
| B2 | Two players pick up the same book | Host's first request wins; loser's book returns quietly; one copy exists | A (`race` sim), M | No |
| B3 | Two players target the same shelf slot | One shelved; the other's book stays in hand; all games agree | A, M | No |
| B4 | A player drops several books | All become `dropped` / `on_ground` once, at the right place, on every game | A, G | Partial |
| B5 | A player disconnects while carrying | Books dropped where they were; none lost or duplicated | A (`leave` sim), M | Documented behaviour, no test |
| B6 | A player reconnects within the grace window | Same `pid` and identity, missed events replayed, no save reload | A (`drop` sim), M | No (link level only: `restart`) |
| B7 | A player joins an active session | Save transferred, replay applied, state equals host's; others see "joined" | A (`relay`), M | Yes (two games) |
| S1 | Host saves, quits and restarts | Coop library reloads identical (shelves, rows, unlocks) | G, V | No |
| S2 | Restore from backup | Newest valid backup loads, message shown; corrupt file kept aside | A (Lua unit), G | No |
| S3 | Corrupt / incomplete save on load | Refused or recovered, never partial; no crash | A (fixtures) | No |
| P1 | Fresh coop library | Starts as a new game; single-player slots byte-identical afterwards | A (hash), G | No |
| P2 | Import a single-player save | Books, shelves, rows, unlocks preserved; original untouched; coop save independent | G, V | No |
| P3 | Single-player save never modified by hosting | Slot files unchanged after a coop session | A (hash), G | **No (known issue §10)** |
| P4 | Progress counters | Shelving raises books-placed and rows for all players | A (sim), M | Unverified |
| A1 | Simultaneous ability use | Host commits once per book; presentation on all games; no duplicates | A (`spells` sim), M | No |
| W1 | All 3,072 books represented | Every book maps to one logical id; no duplicates or misses; startup under budget | A (id table test), G | No |
| N0 | Default capacity 4 | One host + three clients connect; a fifth total participant is refused with "Full" | A (sim, Ghost), M | Sim `cap4` (A); manual two-game run pending |
| N0b | Custom capacity 6 | One host + five clients connect; a seventh total participant is refused; the listing shows 6 | A (Go, sim), M | Sim `cap6` and Go (A); untested with real games, so sizes above 4 stay labelled untested |
| N0c | Lowered capacity 2 | One host + one client connect; a third total participant is refused | A (Go, sim) | Sim `cap2` and Go (A) |
| N0d | Capacity changed during an active session | Raising or lowering disconnects no one; new joins follow the updated capacity (lowered below the current count: nobody removed, joins refused until the count falls below the capacity, then allowed again; count and effective capacity both shown) | A (sim), M | No |
| N0e | Host exceeds the relay ceiling | A request above `LMP_MAX_PLAYERS` is clamped to the ceiling, the requested value is kept, and the UI shows requested and allowed with the reason; never exceeds the lowest limit | A (Go), M | Go (relay clamp, safety ceiling) and sim `cap12` (A); relay-ceiling display manual |
| N0f | LAN capacity | A relay-less LAN host enforces its `max_players` bounded by the safety ceiling only (no relay ceiling); a LAN session through a relay is also bound by that relay's ceiling; discovery advertises the effective value | A, M | Missing (no LAN) |
| N1 | Four participants (one host + three clients) interact at once (baseline for performance and regression) | No divergence at the end (drift check clean); frame time within the 1 ms mod budget; message rate under the ceilings. Larger sessions repeat N1 at their size and stay labelled untested until they pass | A (`stack` extended), M | No |
| N2 | LAN connection | Direct IP and discovery work without internet or relay | M, V | Missing |
| N3 | Online connection | Join through a real relay from a different network | M, V | Partly (owner has done it; Unverified) |
| N4 | Network interruption | Link resumes; nobody dropped within limits; nothing lost | A (`restart`, link chaos Go tests), M | Yes (relay restart, link chaos) |
| N5 | Incompatible versions | Refused before any state, plain message, Update offered when it fixes it | A (relay tests, sim), M | Partial (build check inert, §3.2) |
| U1 | UI flows | Each screen usable with mouse, keyboard, controller, 1280x800 | V | Manual checklist to write |

Rules: no test is bypassed; hooks stay; run `scripts/test-changed.sh` while working and the full
`scripts/test.sh` before declaring a code task done (CLAUDE.md). Performance ceilings (full shelf
scans, actor searches per event, messages per second per player) stay enforced by the harness.

## 15. Technical risks

| Risk | Why it matters | Next step |
| --- | --- | --- |
| Authority is absent today | Races duplicate books or conflict on a slot; old "first wins" was never built | M2 |
| Host's single-player save is modified by hosting | Breaks decision 5; players may lose progress | M4; tell the owner before wide release |
| ~~Book id uniqueness unverified~~ | Verified in M0: `UniqueIDName` is a unique GUID per book, equal on both games; actor names are not stable | Use `UniqueIDName` for the ledger (M2); id-table test W1 |
| ~~Counters on remote shelving unverified~~ | Verified in M0: counters and rows match on both games | Keep the check in M2 |
| Import may lose data | Save may hold state the mod can't reproduce | §6.2 investigation; if blocked, Fresh may ship first as a recorded release exception, import stays required |
| Game-build check inert (`build` empty) | Incompatible builds join and desync | M1 |
| Safety ceiling 8 is a placeholder, not a measured limit | Sessions above 4 run untested; the ceiling must not rise without real multiplayer tests at that size (owner decision, 2026-12-09) | M1 (labelled), later tests |
| Safety ceiling value undecided | No agreed maximum protecting transport and frame budget; "any number" must not mean unlimited | Decide in M1 from N1 measurements; document in §9.1 |
| Sessions above 4 are untested | Load, shelf contention and frame budget grow with players | Label as untested; N1 at larger sizes before advertising |
| LAN needs a listening socket in the game process | Firewall prompts, Proton limits; none built | M7 spike |
| Steam sockets access from the mod unknown | Might be unavailable; was dropped once | §7.4 spike, optional |
| Relay is a single point and an operational burden | Friends need one; no public relay | Document self-hosting; LAN path reduces dependence |
| `pid` unauthenticated | Ban evasion, impersonation | Acceptable between friends; later relay check |
| Game patches rename functions | Silent breakage | Startup check, record tested build |
| Slow senders and multi-player load | Choppy avatars, frame spirals (0.3.48, 0.3.50) | Perf budget, `stack` ceilings, M11 |
| Unsigned DLL under Smart App Control | No networking for some players | M10 |
| UE4SS experimental build is the only one for UE 5.5 | Upstream changes, other mods that ship another UE4SS | Pin and test both install paths |
| UI pak depends on TuyauEtanche's editor time | UI milestones block | Keep logic in Lua; batch pak changes |

Open questions: how the game starts a new library and loads from non-standard slots; where
unlocks and discoveries are stored; whether book transfer between players exists in the game;
whether the animation state is readable for avatars; whether reconnection by `pid` already works
at the hub level.

## 16. Release scope

**Version 1.0 (required):** configurable player capacity (default 4, bounded by §9.1; sizes above 4 labelled untested until tested); host-authoritative books, shelves and abilities with the
race and leave cases passing; shared progression verified; Fresh cooperative library with an
isolated, atomic, backed-up host save; LAN (direct IP at least) and online (relay) on one protocol;
version / build gate; reconnect within a grace window; Multiplayer menu (Server, Create, Join by
code, LAN); status and pause panels with kick / ban; updater prompt and Mod Settings; EN / FR;
Windows plus a Deck pass; the full test matrix run.

**Release exception:** Imported single-player library is required (§2.2). If a verified technical blocker stands at release, 1.0 may ship Fresh only; this defers import, it does not drop it. Record the blocker and the remaining acceptance criteria (§6.2, §14 P2), and ship import as soon as they are met.

**Recommended after 1.0:** Imported single-player library if it was deferred under that exception; LAN discovery if only
direct IP shipped; host migration and shared library handover; relay-side player verification;
DLL signing if not done; Steam lobbies / invites if feasible; tested and supported sessions larger than four.

**Long term:** Steam Networking Sockets transport; public relay network with a server browser;
spectators; mod-conflict-aware co-op with other content mods.

## 17. Current development priorities

1. **M0**: run the suite, then answer the cheap unknowns (book ids, counters, reconnect, new-game
   and save behaviour). Everything after depends on these facts.
2. **M1**: configurable player capacity (default 4, effective-limit rule §9.1) and the game-build check (small, high value, unblocks UI ranges).
3. **M2**: the host authority for books and shelves, starting with the `race` sim. This is the
   biggest gap between the agreed architecture and the repository.
4. **M4**: stop the host's single-player save being modified by hosting, in parallel with M2 when
   a second session can take it (separate area: `savegame.lua`).
5. Menu completion (M5) after M4, since Create's Library choice needs the save work.

The highest-priority implementation milestone is **M2** (M0 and M1 first, as they are short).
