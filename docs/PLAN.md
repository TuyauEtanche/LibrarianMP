# LibrarianMP — Project Brief

Last updated: 2026-12-04

## How to use this brief

You are continuing **LibrarianMP**, an existing online co-op mod for *Librarian: Tidy Up the Arcane Library!* (Steam app 4197610, Unreal Engine 5.5, UE4SS experimental build). Repo: [github.com/TuyauEtanche/LibrarianMP](https://github.com/TuyauEtanche/LibrarianMP). Improve and extend what is there, and remove code this design makes unused. Do not start over.

- Read `CLAUDE.md`, `README.md` and `CHANGELOG.md` first. They describe how the code works today.
- Where this brief and the repo disagree (code, README or CLAUDE.md), this brief wins. Update the repo's docs to match as you go.
- Credit only **TuyauEtanche** in commits and PRs. Never a real name or email.
- Ask before large deletions, and before changing anything listed under Decisions.

**UX principles for every feature**

- Zero setup for friends: extract the zip, launch, play. Sensible defaults everywhere.
- Everything a player needs is in-game, usable with mouse, keyboard and controller. `config.json` stays editable but is never required.
- Every status says what is wrong and what to do next, with a Retry or Fix button where possible. Never colour alone: always an icon and words too.
- Never risk a player's own saves, and say so where it matters.
- Don't interrupt play. Prompts are small and non-blocking unless a decision is needed. Anything that can wait for the main menu waits.
- English and French text from the start, kept in one strings table rather than inline.

## What already exists (extend, don't rebuild)

The repo already has a working co-op core, around mod 0.3.38 with bridge DLL 0.3.0 and relay 0.1.0. Build on these:

| Area | Built today | What changes |
| --- | --- | --- |
| Networking | Go bridge built as a Lua C module (`lmpnet`) loaded in-process, with its own Lua 5.4.7. An .exe fallback also exists. | The DLL becomes the only path (see Cleanup). |
| Steam | `ISteamNetworkingMessages` through the game's `steam_api64.dll`; friends-only lobby. | Host role becomes explicit. No Steam invites (see Decisions). |
| Steam + relay together | `mode: both`: Steam friends and relay players share one session. The host's bridge runs the hub (`room.go`). | Keep. The host is whoever loaded the map; drop the lower-Steam-ID tie-break. |
| Relay | Go server in `relay/`: lobby coordinator (0.3.0) with Docker image; rooms removed. | Bridge joins by lobby list and brokering (step 3). Step 6 adds room privacy, room codes and join by code. |
| Save sync | `savesync.lua`: the joiner gets the host's newest autosave, backs up their own saves to `save-backups/`, installs the host save in slot 30 (`coop_slot`). | The host forces a fresh save for each joiner. Started by the join flow. |
| Updater | Checks GitHub releases at start, verifies `SHA256SUMS.txt`, backs up replaced files, keeps `config.json`, restarts through Steam. Open PR #9 adds a test channel. | Gets a real prompt (see Updater). |
| Avatars | Avatars with name tags. Models: `3d`, `placeholder`, custom billboard PNGs and meshes. | Exposed in Mod Settings. |
| Books | Pickup, carry with exact hand pose, bag books hidden, drop, throw (each game flies it, then it snaps to where it rests for the thrower), real shelving through `InsertBook`, placement glow, spell auto-shelving, 0.15 s interpolation. | Keep as is. Verify the counters (see In-game sync). |
| Packaging | Install zip extracted over the game, `Uninstall LibrarianMP.bat`, a release bundled with UE4SS (experimental build, `package/ue4ss`: UE 5.5 needs it), release CI when the version is bumped. | Add the UI pak. Don't break other mods. |
| Tests | `scripts/test.sh`: hub tests and two fake games through `test/harness.lua`; `tools/ghost` simulated player that joins a real relay; fake Steam on Linux. | Extend for every new feature. |
| Debug | Ctrl+F4 to Ctrl+F11 keys, book trace log, menu/class/save discovery dumps. | Developer mode only (see Developer mode). |

## Hosting

A session is hosted on purpose, from **Multiplayer → Create** (see Multiplayer menu). The player who creates the room is the host. The game's own Play / Continue stays plain solo play: the mod connects nothing and nobody can join.

- **Starts from Create.** Choosing Create loads the chosen library and opens the room; networking starts by itself, no key press. This replaces hosting on map load (step 4), `autoconnect` and Ctrl+F5.
- **Player-facing word: "room".** Menus say room (Over the Hill's word); the code, relay and this plan keep "lobby" for the same thing.
- **One session, two ways in, one place to find it.** There are no invites. A room is found in the joiner's Server tab (relay listing, or the host's Steam lobby for friends) or reached with its code in Join by code. Both routes end up in the same game (today's `mode: both`).
- **Privacy**, the room's main setting:
  - **Public:** listed in everyone's Server tab on the relay. Optional room password (lock icon); the host's Steam friends skip it unless the host turns that off.
  - **Friends only:** shown only to the host's Steam friends (through the host's friends-only Steam lobby); registered on the relay but not listed. Anyone with the room code can still join.
  - **Private:** listed nowhere (private Steam lobby type, unlisted on the relay). Join by code only.
- **Room code.** Every room gets a 6-character code shown as `XXX-XXX`, from an alphabet without look-alike characters (no 0/O, 1/I/L). The relay issues it when the room registers, unique among open rooms, and it stays the same for the whole session (and across a host migration). The host sees it in the status panel and pause panel with a Copy button; it is hidden behind a show toggle by default, so streaming doesn't leak it. A code is an invitation: it gets past Friends only and Private, but not a ban, a full room or a closed door.
- **Room settings** are chosen in the Create tab and remembered for next time; the host can change most of them live from the pause panel:
  - Privacy: Public / Friends only / Private. Default Friends only. Changeable live; the code stays the same.
  - Room name. Default "\<Steam name>'s Library".
  - Room password, Public only. Masked, with a show toggle.
  - Steam friends skip the password: On / Off, only with a password. Default On.
  - Max players. Default 4, range 2 to 8, − / + live. Lowering it below the current count removes no one; it only stops new joins.
  - Accepting new players: On / Off (pause panel). Closes the door without ending the session.
  - Allow relay route: On / Off.
  - Host migration: Off / On. Off by default (see Host migration).
  - Relay: the relay the room registers on (the Create tab's equivalent of Over the Hill's Server Region): the current relay by default, or one from the recent relays list.
- **Leaving your own session to join another** asks first: "End your session? N players will be disconnected."
- **The host's save is the shared world.** Clients play in a copy of it (see Joining).

## Status panel (bottom-left)

A small window at the bottom-left of the screen shows whether this game can be reached through Steam and the relay, and warns early when something will go wrong. Everyone sees it in a loaded level; the host gets extra controls.

- **Collapsed by default:** two status lights with labels (Steam, Relay) and the player count. Expands on click, hover or a controller button, and collapses again after 5 s.
- **Opens by itself** only when a status gets worse, then collapses again.
- Can be hidden in Mod Settings; remembers its last state.
- **Expanded (host):** room name, privacy, room code (hidden, show toggle, Copy), max players (− / +), host migration, relay address, Change relay.
- **Solo play:** the panel stays hidden (there is no session).
- **Expanded (client):** host name, connection route (Steam or relay) with a Switch route button, ping.

**States.** Each one shows an icon, a colour, words and one next step.

| Link | State | Shown as | Next step offered |
| --- | --- | --- | --- |
| Steam | Lobby open | Green, "Steam: friends can join" (Public, Friends only) or "Steam: code only" (Private) | None |
| Steam | Unavailable | Grey, "Steam networking unavailable" | Retry |
| Relay | Listed | Green, "Relay: listed as \<room name>" (Public) or "Relay: code \<code> ready" (Friends only, Private) and ping | None |
| Relay | Connecting | Amber, spinner | Cancel |
| Relay | Not set up | Grey, "No relay set up" | Set up relay |
| Relay | Wrong password | Red, "Relay password refused" | Edit password |
| Relay | Unreachable | Red, "Can't reach \<address>" | Retry / Change relay |
| Relay | Version mismatch | Red, "This relay needs a different mod version" | Update / Change relay |
| Relay | Secure connection failed | Red, "TLS error" | Change relay |
| Client | Connected / Reconnecting / Disconnected | Green with ping / amber countdown / red | None / Cancel / Rejoin |

**Connect to another relay.** Address field, password field (masked, with show toggle), Use secure connection (TLS) toggle on by default, Test connection button, Save. Keeps a short list of recent relays to pick from. Saves to `config.json` (`servers`, `password`). The friend package can pre-fill one relay so friends never see this form.

## Pause menu: session panel, kick and ban

Pausing shows a session panel next to the game's pause menu, with the current relay information, game status and connected players. Pausing never stops the session for others.

- **Session info:** relay name and status, Steam status, room name, privacy, room code (hidden, show toggle, Copy), players n/max, session length.
- **Player list:** name, connection icon (Steam or relay), ping, state (playing, joining, reconnecting).
- **Host, per player:** Kick and Ban; with host migration on, also Make backup host and Hand over host. Kick, Ban and Hand over host ask for confirmation; Ban takes an optional reason.
- **Host buttons:** Privacy (◀ ▶), Max players (− / +), Accepting new players toggle, Host migration toggle, Banned players (list with Unban), End session.
- **Client buttons:** Leave session. Clients see the player list read-only.
- **Kicked player:** back to the main menu with "You were removed from the session by the host." They can join again.
- **Banned player:** the same message; later join attempts are refused with "You can't join this game."

**Identity**

- Every player is identified by their SteamID64, Steam and relay players alike (Steam always runs with the game). Names are for display only.
- Relay players report their own SteamID. Verifying it with Steam auth session tickets is a later improvement.

**Ban file**

- Lives on the host's PC at `Mods/LibrarianMP/bans.json` and stays human-editable.
- One entry per ban: `steam_id`, `name`, `banned_at` (ISO date), `reason`.
- The mod reloads the file when it changes and checks it on every join request.

**Enforcement**

- Steam: the host refuses and closes sessions from banned IDs.
- Relay: the host refuses the join request. Kicks go through the relay, which accepts them only from that lobby's host.

## Multiplayer menu and join flow

Modelled on Over the Hill's multiplayer menus. The game's main menu gets a **Multiplayer** button (placed with the game's own buttons; the Ctrl+F4 menu dump finds where). It opens a full-screen **Multiplayer** menu with three tabs: **Server**, **Create** and **Join by code**.

**Layout shared by the three tabs**

- Title "MULTIPLAYER" at the top left, the three tab names under it, the current tab highlighted. Q / E switch tabs (LB / RB on a controller), with the key icons shown beside the tabs.
- The game's main-menu background stays visible behind a soft blur, so the menu feels part of the game.
- A key-hint bar at the bottom right lists what each key does on this tab (Enter, R, F, G, H, Esc on the Server tab), with controller icons when a controller is in use.
- Esc / B goes back to the main menu from any tab.

**Server tab** (browse open rooms)

- **Room list** on the left. Columns: room name, host, players n/max, lock icon (password; not shown on a friend's room when the host lets friends skip it), ping, and a friend icon on rooms hosted by a Steam friend. Mod version shows only when it differs.
- **What it lists:** Public rooms on the selected relay, plus the Friends only and Public rooms of the player's Steam friends (read from their Steam lobbies, as Ctrl+F3 does today). Private rooms are never listed. A friend's room found both ways shows once. The host writes the same details into its Steam lobby data as into the relay listing (name, players n/max, accepting, locked, mod version), so both kinds of row look and behave alike.
- **Filters on the right:** Search box; Relay picker with ping (current relay and recent relays, plus Change relay: Over the Hill's Server Region); toggles Hide full rooms, Hide locked rooms, Friends' rooms only, Show incompatible (off by default).
- **Room card** under the filters for the selected row (Over the Hill's postcard): room name, host, the players in it, library progress (books well placed, as a %), how it can be reached (Steam, relay or both), mod version.
- Sort by name, players or ping (G), ascending or descending (H); clicking a column header does the same. R refreshes; while open, the list also refreshes itself every 5 s. F jumps to the filters.
- Full rooms show "Full". Rooms not accepting players are not listed. Incompatible rooms (different mod or game version) are greyed out with the reason, and an Update button when updating fixes it.
- Empty list: "No open rooms on \<relay>. Create one, or ask a friend for their room code."
- No relay set up yet: friends' rooms still show, with a Set up relay button in place of the relay picker.
- The relay's message of the day, if its operator set one, shows above the list.

**Create tab** (host a room)

- A short list of rows, each a ◀ value ▶ stepper or a text field, in this order: Privacy (Public / Friends only / Private), Max number of players (2 to 8), Room name, Password (Public only), Steam friends skip the password (only with a password), Library, Allow relay route, Host migration, Relay. Then a **Create** button. See Hosting for what each setting does.
- **Library:** New library, one of the player's own save slots, or a co-op library on this PC whose host allowed migration (see The shared library). This replaces the separate Host a shared library menu entry.
- Every value is remembered for next time, so hosting again is Multiplayer → Create → Create.
- Create loads the library and opens the room. Once it is open, a small notice gives the room code (with Copy) for Friends only and Private rooms.
- If the relay can't be reached, the room still opens, with a warning and Retry in the status panel: Public and Friends only rooms say "Only your Steam friends can join for now"; Private rooms say "Nobody can join until the relay answers" (codes come from the relay). The room registers on the relay, with its code, as soon as the relay answers.

**Join by code tab**

- One field: "Insert session code", shown as `XXX-XXX`. Typing fills it left to right; the dash is automatic; lower case is accepted, and characters outside the code alphabet can't be typed. Pasting a code works. On a Steam Deck it opens the on-screen keyboard.
- Enter confirms. The relay resolves the code to the room and the join flow starts at once (step 1's password prompt if the room is Public with a password; a code never skips a password).
- Wrong or expired code: "No open room has this code. Check it with the host." with Try again.
- No relay set up: "Join by code needs a relay." with Set up relay.

**Join flow** (the same from the Server tab and from a code)

1. The player picks a room (double-click, Enter or the controller's confirm button) or enters its code. A password prompt appears if the room has one.
2. First time only, a short note: "You'll play in \<host>'s library. Your own saves are backed up and won't change." With a "Don't show again" box.
3. A join screen shows each step with a progress bar and Cancel: Connecting, Waiting for host, Host is saving, Downloading save (%), Loading library.
4. The host's game **forces a fresh save** with the game's own save function when the request arrives. The host sees a small "\<name> is joining" notice.
5. The host buffers game events from that save point and replays them once the joiner has loaded, so nothing done during the transfer is lost.
6. The joiner's own saves are backed up (existing `save-backups/`), the host's save goes into the co-op slot, and the game loads it.
7. The new player appears for everyone, with a "\<name> joined" notice.

**Who gets in.** The host decides every join, and checks it again even when the relay already did:

- Public: anyone, with the password if there is one (friends skip it unless the host turned that off).
- Friends only: the host's Steam friends (checked on the host with `ISteamFriends::HasFriend`, a plain call with no callback), or anyone who came with the room code.
- Private: only joins that came with the room code. The relay forwards the code with the join request and refuses wrong codes itself too.

**Errors** turn into a plain message with one action: Full (Back), Wrong password (Try again), Wrong code (Try again), Friends only ("This room is for the host's friends. Ask them for the room code."), Banned ("You can't join this game"), Version mismatch (Update), Host left (Back), Timed out (Retry). Every step has a timeout; the download timeout scales with save size.

## Session lifecycle

Players should never wonder what happened: every exit, drop and return has a message and a next step.

- **Client leaves:** Pause, Leave session, confirm, main menu. Others see "\<name> left". The co-op slot stays and is overwritten at the next join. The player's own saves are never touched.
- **Books in hand when a player leaves or drops:** dropped where they stood (existing behaviour).
- **Client loses connection:** a banner "Connection lost, reconnecting (1/3)" while the game keeps running, with automatic retries for 30 s.
  - Back within 30 s: the host replays the events the player missed. No save reload.
  - Still gone: "Lost connection to \<host>" with Rejoin and Main menu. Rejoin is a full join with a fresh save.
- **Host side of a drop:** the player's avatar shows "reconnecting" for 30 s, then disappears; any book they held drops.
- **Host ends the session or quits:** confirmation first ("End session? N players will be disconnected"). Clients see "\<host> ended the session" and return to the main menu. With host migration on, the backup host takes over instead (see Host migration).
- **Host crashes or vanishes:** clients detect the timeout and see "The host disconnected", same as above, unless host migration takes over.
- **Host pauses or alt-tabs:** the session continues.
- **Notices:** small toasts for join, leave, kick and reconnect. Mod Settings can turn them off.
- **Drift check (step 7):** every 60 s, clients compare a cheap checksum of shelf state with the host and resync any shelf that differs. Each game now runs the game's own shelving and physics for remote actions, so small differences are more likely; host migration (step 10) relies on every game holding the same library.

## Host migration and the shared library

The host can turn on host migration so the session survives the host leaving, and friends can keep playing the shared library while the host is away. It is off by default; the host turns it on from the status panel, the pause menu or Mod Settings.

**Live migration** (the host leaves, quits or crashes)

1. While migration is on, one player is the backup host: automatically the one with the most stable connection (ties go to the longest connected), or one the host picks with "Make backup host" in the player list.
2. The host keeps the backup up to date with what it needs: lobby settings, the session's ban list, the player list and the last save point. The session's bans apply for that session only; they are not added to the backup's own `bans.json`.
3. When the host leaves, the backup's game becomes the host. Every player already runs the full library, so no save transfer is needed. The others reconnect to it over their own route and resume from their last acknowledged message.
4. The Steam lobby passes to the new host, and the relay moves the lobby's host role to the backup, keeping the same lobby. The backup proves it was named with a token it received in advance.
5. Players see "\<old host> left, \<new host> is now hosting" and keep playing. If the handover doesn't finish within 10 s, the normal "host ended the session" flow runs.
6. **Hand over host** in the pause menu moves the host role to another player without anyone leaving, for example before the host has to go.

**The shared library between sessions**

- Each shared library has an id and a generation number that goes up with every save.
- Whoever hosts a session saves the shared library, so after a migration the new host holds the latest copy in their co-op slot.
- Multiplayer → Create → **Library** lists the co-op libraries on this PC whose host allowed migration. A friend can continue one while the original host is away.
- When players meet again and a joiner has a newer copy, the host is asked: "\<name> has a newer copy of this library (played \<date>). Continue from theirs?" Yes downloads it, No keeps the host's.
- The original host's own save changes only when they choose so. Their previous save is backed up first.
- Copies that went separate ways are never merged. The host picks which one continues; the other is kept as a backup.

## In-game sync

The core sync is done. Keep it, and finish the counters.

**Already completed (don't rework):** each player sees the others and the book in their hands; picking up, dropping, throwing and shelving show the way the game shows them; the yellow (right spot) and red (wrong spot) highlight stays; spell auto-shelving is shown for everyone.

**Counters.** Shelving a book raises "Books well placed" and "Completed shelves" for every player.

1. Test first. Remote shelving already goes through the game's `InsertBook`, so the counters may already update. Check with two games or Ghost.
2. If they don't, find the game's progress functions, add them to `docs/game-classes.txt`, and call them when applying a remote shelve.
3. Count exactly what single-player counts, including for red placements.
4. Everyone starts from the host's fresh save, so counters match at join.

**Conflicts.** When two players grab the same book or fill the same slot at once, the host decides: the first request it processes wins. The other player's action is quietly undone (the book stays in their hand), with no error message.

## Updater, Mod Settings and developer mode

**Updater.** A mod updater checks GitHub releases for a newer version, asks the player, downloads and installs it by itself, then offers a restart. The existing one does all of this through a key press; it needs a real prompt.

- Checks once at launch, and from a "Check for updates" button in Mod Settings.
- Prompts on the main menu only, never during a session: "LibrarianMP \<version> is available", a short what's-new excerpt, and Update now / Later / Skip this version.
- Update now: progress bar, then Restart now / Later. Restart goes through Steam (existing).
- A failed update rolls back from the backup and says so.
- A room that needs a newer version offers Update right there (Server tab, Join by code).
- Keep `auto_update` values: on (prompt), off, and the `test` channel from PR #9 for development.

**Mod Settings**, reachable from the main menu and the pause menu:

- Player: name (default: Steam name), your model, how others look (`others_model`, per-player models).
- Hosting: no section. Room settings live in Multiplayer → Create (remembered) and in the pause panel during a session.
- Connection: route (Automatic / Prefer Steam / Relay only), relay address, password, TLS, recent relays, Test connection.
- Interface: show status panel, join/leave notices, language (English/French), UI scale.
- Advanced: interpolation delay, check for updates, open mod folder.
- Everything saves to `config.json`. Add a `config_version`; the mod migrates old files and fills new keys with defaults, because the updater never overwrites `config.json`.

**Developer mode.** Keep the Ctrl+F keys for development and testing, behind `"dev_mode": true`. Final builds don't need them.

- Release builds ship with `dev_mode` off. Extend the release script's existing config check so it fails if a shipped config turns it on.
- When on, a small "DEV" tag shows in the status panel so test builds are obvious.
- Key list for the new design:

| Key | Purpose |
| --- | --- |
| Ctrl+F4 | Write the menu discovery dump (for placing UI) |
| Ctrl+F5 | Force a reconnect (it used to start networking, which now starts from Create or a join) |
| Ctrl+F6 | Cycle billboard orientation |
| Ctrl+F7 | Write the class and save discovery dump |
| Ctrl+F8 | Write connection status to UE4SS.log |
| Ctrl+F9 | Start or stop the book trace |
| Ctrl+F10 | Mark the current moment in the trace |
| Ctrl+F11 | Install the offered update without the prompt |

## Relay: a lightweight coordinator

The relay becomes a traffic organizer. Hosts register lobbies, players browse the ones accepting players, and the relay introduces them and carries their traffic when needed. This replaces today's room model; where the current relay differs, this design wins.

**What it does**

1. **Gatekeeper.** One relay password for browsing and hosting, as before. Failed password attempts are rate-limited per IP.
2. **Version check.** The first message carries mod version, net protocol version and game build ID. Mismatches are refused with a reason code the game shows as "Update required".
3. **Lobby registry.** A host registers a lobby: id, name, host name, host SteamID, mod version, game build, players n/max, has lobby password, accepting players, privacy (public / friends / private). The relay answers with the room code (see Hosting) and keeps it until the lobby closes; a migrated lobby keeps its code. The host sends a heartbeat every 10 s. The relay drops a lobby when its host disconnects or misses 3 heartbeats. Player-count and privacy changes update the listing right away.
4. **Lobby list.** Clients request the list or subscribe to live changes. It returns only public lobbies accepting players, plus full and incompatible ones flagged for the Server tab's filters. Friends only and private lobbies are never listed (friends find friends-only rooms through Steam).
5. **Join brokering.** The client asks to join a lobby, by lobby id (Server tab), by host SteamID (a friend's room found through Steam) or by room code, sending its SteamID, name and any lobby password. The relay refuses a private lobby without its code, and limits wrong-code attempts per IP like passwords. It passes the request to the host, with whether it came with the right code; the host accepts or refuses (full, banned, wrong password, friends only, closed). The relay returns the answer, plus both SteamIDs and a one-time token for the Steam route.
6. **Traffic forwarding.** For players on the relay route (see Connection routes), it forwards messages between the host and that lobby's clients, in a star around the host. The relay keeps no game state; the host is the source of truth.
7. **Host-only actions.** A kick is accepted only from the lobby's host; the relay then disconnects that player from the lobby. Bans stay on the host's PC. With host migration on, the relay moves the lobby's host role to the named backup host.
8. **Health.** HTTP `/healthz` for Docker's healthcheck. An optional `/status` with lobby and player counts (no names), off by default.

**Limits.** Configurable max lobbies, max players per lobby, max message size and per-client send buffer. Idle timeout with ping/pong. Start from today's values (64 KB messages, 2,048-message buffer, 60 s idle). Never log message contents.

**Configuration.** Every option appears in `.env.example`; only the password is required.

| Variable | Default | Purpose |
| --- | --- | --- |
| `LMP_PASSWORD` | required | Relay password |
| `LMP_ADDR` | `:7777` | Game port |
| `LMP_TLS_CERT`, `LMP_TLS_KEY` | empty | TLS. Leave empty behind Tailscale Funnel or another TLS proxy. |
| `LMP_RELAY_NAME` | `LibrarianMP Relay` | Name shown in the Server tab's relay picker |
| `LMP_MOTD` | empty | Message shown above the Server tab's room list |
| `LMP_MAX_LOBBIES` | `20` | Lobbies at once |
| `LMP_MAX_PLAYERS` | `8` | Cap per lobby; hosts can choose lower |
| `LMP_FORWARD_TRAFFIC` | `true` | `false` = matchmaking only; players must use the Steam route |
| `LMP_AUTH_LIMIT` | `5` | Failed password attempts per IP per minute |
| `LMP_HEALTH_ADDR` | `:8080` | Port for `/healthz` and `/status` |
| `LMP_STATUS_PAGE` | `false` | Turns on `/status` |
| `LMP_LOG_LEVEL` | `info` | Log detail |

**Docker**

- Publish the relay image to GitHub Container Registry on release, so `docker-compose.yml` pulls it instead of building.
- Compose: `env_file: .env`, port mappings, `restart: unless-stopped`, a healthcheck on `/healthz`, an optional read-only volume for TLS certificates.
- The relay has its own protocol version. The game shows a clear message when the relay is too old or too new.

## Connection routes: Steam or relay

Every player can connect through Steam or through the relay, chosen per player and switchable at any time from the game, with no file editing.

- **Steam route:** the relay (or a friend's Steam lobby) introduces the players, then game traffic goes through Steam's networking (`ISteamNetworkingMessages`). Steam handles routers and firewalls, and the relay server carries none of the game traffic.
- **Relay route:** game traffic goes through the relay server, as today.

**Settings**, in Mod Settings → Connection and in the status panel:

- **Client:** Connection route: Automatic (default) / Prefer Steam / Relay only.
- **Host:** Allow relay route: On (default) / Off. The panel shows how many players use each route.
- **Relay operator:** `LMP_FORWARD_TRAFFIC=false` makes a relay matchmaking-only.
- The route actually used is the client's choice, limited by what the host and relay allow. If no route fits, the join error says why and offers the other route.
- **Automatic:** try Steam first. If the Steam session isn't up within 5 s, or Steam networking is unavailable, use the relay. If the route in use fails mid-session, switch to the other one automatically.
- Changing the setting mid-session applies at once: the link switches in the background with at most a short hitch. The player list shows each player's current route.

**How it works**

1. One transport interface in the bridge (send to a peer, receive), with a Steam and a relay implementation. The hub doesn't care which one a peer uses; `mode: both` already mixes them per peer.
2. Every message carries a per-peer sequence number, and receivers acknowledge regularly. The sender keeps messages until they are acknowledged.
3. Switching route: open the new route, send "resume from N", the other side resends what was missed, then close the old route. No loss, no duplicates, no save reload. The same resume handles reconnects and host migration.
4. Steam route through the relay: when the relay brokers a join, it gives both sides the other's SteamID and a one-time token. Both send a hello over Steam at the same moment. Sending a message implicitly accepts the other side's session, so no Steam callback is needed (the DLL can't receive them today). The host only accepts SteamIDs that bring a valid token.
5. Tests: both routes, switching mid-session in both directions, a route failing mid-session, and every combination of client preference, host setting and relay setting.

## Technical rules

Keep every rule in `CLAUDE.md` (game thread, `ExecuteInGameThread`, `pcall` plus `IsValid`, hooks a few seconds after load, the echo guard, versioning, secrets). Add these:

- **UI approach.** Same as the Archipelago mod: a UE4SS Blueprint LogicMod (`.pak` in `Content/Paks/LogicMods`, loaded by BPModLoaderMod) holding a small set of generic widgets, driven from Lua through a ModActor. TuyauEtanche builds it in the Unreal editor (see The UI pak).
- **A tick outside levels.** The main menu has no `BP_LibrarianCharacter_C`, so the Multiplayer menu and join screen need another game-thread tick (the ModActor's or a menu widget's). The same applies to the pause panel if pausing stops the character tick.
- **Networking:** the in-process DLL is the only bridge. It starts from Create (host) or from the join flow (client); solo play doesn't start it. Both routes sit behind one transport interface (see Connection routes).
- **Identity:** SteamID64 for every player.
- **Authority:** the host's game is the source of truth. It settles conflicts, serves saves and replays missed events.
- **Versions:** mod `VERSION`, `NetVersion`, relay protocol version and game build ID are exchanged at connect. A mismatch is refused with a clear message, never left to desync.
- **Game patches:** read the game's Steam build ID and warn in the status panel when it is newer than the last tested build. Record the build each version was tested on.
- **Use the game's own code.** Apply a remote action by calling the game's own function where one exists (as 0.3.57 to 0.3.59 do for shelving, spells and throws); copy the game's behaviour only when there is nothing to call. Record every game function the mod relies on in `docs/game-notes.md`. For anything the game simulates, send the starting point once, let each game simulate it, then settle on the final result (the 0.3.59 throw: one launch message, then "placed" snaps to the thrower's spot). Every game function the mod calls can fire the mod's own hooks: run it inside the echo guard, with a test that nothing is sent back.
- **Startup check.** At load, confirm every game class and function in `docs/game-notes.md` exists. If one is missing (a game patch renamed or removed it), turn off only the feature that needs it and say so in the status panel, instead of crashing.
- **Performance budget.** The mod's own work stays under 1 ms per frame. Under `dev_mode`, log any frame over budget with its cause (the traces that found 0.3.53 and 0.3.54). Never scan every shelf slot or every actor per event: keep lookup tables, built once per level and updated on change.
- **Config:** `config_version` and migration. Editing the file by hand is never required.
- **Tests:** every feature extends `test/harness.lua`, Ghost and `scripts/test.sh` (lobby list, join brokering, forced save and replay, kick and ban, reconnect, route switching, host migration, version refusal). UI flows get a manual test checklist in `docs/`. Performance tests: the harness counts expensive operations per event (full shelf scans, actor searches) and messages per second per player, with ceilings, so a change that brings back a full scan or a message flood (0.3.50) fails the tests.
- **Packaging:** the install zip includes the UI pak in Content/Paks/LogicMods, and the mod's zip in Mods/LibrarianMP/ui (installed from there at start or by the restart after an update). BPModLoaderMod spawns the ModActor when installed; otherwise the mod does. Installing and uninstalling must not break other UE4SS mods: merge `mods.txt` instead of overwriting it, and remove only LibrarianMP's files. The Archipelago mod ships its own UE4SS build, so check both install cleanly. Running co-op with Archipelago at the same time is not a goal for now.
- **Secrets:** relay addresses, passwords, IPs and player names stay out of git (`local/friend-config.json`, `relay/.env`). The repo stays public because the updater reads releases without signing in.

## Steam Deck and Linux

Players on Steam Deck or Linux run the game through Proton, and the mod must give them the same experience.

- **Launch option:** UE4SS under Proton needs `WINEDLLOVERRIDES="dwmapi=n,b" %command%` in the game's Steam launch options. Without it the mod never loads and can't warn anyone, so the install guide shows this step with screenshots and puts it first in troubleshooting.
- **File layout:** under Proton, UE4SS may only load mods when `dwmapi.dll` and `UE4SS.dll` sit in the same folder ([UE4SS issue #1189](https://github.com/UE4SS-RE/RE-UE4SS/issues/1189)). Test the package under Proton. If needed, ship the flat layout (everything in `Binaries/Win64`, as the Archipelago mod does) on both platforms.
- **Install and uninstall:** the zip works the same way on Linux. Add `uninstall.sh` beside the `.bat`, and an "Uninstall LibrarianMP" button in Mod Settings that removes the files after the game closes.
- **Controller first:** every screen works with the Deck's controls alone, showing the right button icons for the device in use.
- **Text fields:** open Steam's on-screen keyboard with `ISteamUtils::ShowFloatingGamepadTextInput`, which types into the focused field.
- **Screen size:** readable at 1280×800. Add a UI scale setting that defaults larger when `IsSteamRunningOnSteamDeck()` is true.
- **Check under Proton:** the bridge DLL, both connection routes, save sync paths, the updater's download and install, and the restart through Steam.
- **Testing:** each release gets a manual pass on a Steam Deck or a Linux PC with Proton.

## The UI pak (built by TuyauEtanche)

The UI follows the Archipelago mod's pattern: Lua runs everything, and a small Blueprint `.pak` holds generic widgets plus a `ModActor` that passes messages between Lua and the widgets. Only TuyauEtanche can build the pak, in the Unreal editor; Claude can't create or edit those files.

**When work reaches step 5,** stop coding and walk TuyauEtanche through it: one small step at a time, saying where each click is, and waiting for a confirmation or screenshot before the next. Don't send the steps in advance.

**What the walkthrough covers**

1. **Check the game.** Confirm its exact Unreal version (5.5.x) and whether `Librarian/Content/Paks` holds `.utoc`/`.ucas` files; if so, the game uses IoStore and the mod's pak needs them too. If the Archipelago mod is installed, its pak loading from `LogicMods` shows the game accepts unsigned paks.
2. **Install Unreal Engine 5.5** from the Epic Games Launcher on a Windows PC. It is a large download.
3. **Create a blank project named `Librarian`**, matching the game's folder, so the pak's internal paths match the game's.
4. **Create the folder `Content/Mods/LibrarianMP`.** The folder name and the pak's file name must both be `LibrarianMP`, or UE4SS won't load it.
5. **Add a Blueprint Actor named exactly `ModActor`** in that folder. BPModLoaderMod spawns it when the game starts.
6. **Build the widget kit** from the spec in `docs/ui-kit.md` (nine generic widgets that Lua composes into the ones listed here; names, functions, events): window, tab bar (Q / E), list row with sortable column headers, button, text field (including a `XXX-XXX` code field), toggle, ◀ value ▶ stepper row, −/+ stepper, status light, progress bar, notification, confirm dialog, key-hint bar, a card with an image and text (the Server tab's room card), and a blurred full-screen backdrop for the Multiplayer menu. Standard UMG widgets only, no engine plugins the game doesn't ship. Keyboard and controller focus set on every interactive widget.
7. **Wire the bridge.** `ModActor` functions Lua calls (create a widget, set text, set list items, show, hide) and custom events Lua listens to (button pressed, text entered, value changed). A `PakVersion` variable lets Lua refuse a mismatched pak.
8. **Cook it into its own chunk:** a Primary Asset Label on `Mods/LibrarianMP` with a unique non-zero chunk ID, chunk generation on, IoStore set to match the game.
9. **Package for Windows,** find the `pakchunk<N>` files and rename them `LibrarianMP.pak` (plus `.utoc`/`.ucas` if any).
10. **Test:** copy them to `Librarian/Content/Paks/LogicMods/`, check `BPModLoaderMod : 1` in `mods.txt`, launch, and confirm in `UE4SS.log` that the `ModActor` loaded.

**Afterwards**

- Keep the Unreal project in the repo under `ui/` (plain git: the assets are small, and Claude's sessions can't upload to Git LFS). Commit the built pak too (`ui/pak`), since CI can't build it.
- `ui/BUILDING.md` is the walkthrough as a checklist, for rebuilding after a change.
- Later widget changes come as short editor instructions. Keep content and behaviour in Lua so those changes stay rare.
- Test the pak on Windows and under Proton.

References: [Made in Abyss UE4SS Blueprint setup guide](https://seekerted.github.io/MiABSFD-UE4SS-Guide/bp/setup) (same steps on an older engine), [Palworld LogicMods guide](https://www.palmods.gg/guides/modding/modding-kit) (chunk and naming checks).

## Cleanup

Remove what this design makes unused. Confirm each item is really unused before deleting it, and list removals in the CHANGELOG.

- **Bridge .exe path:** the exe fallback, its versioned-filename handling, the old `runSteam` loop, the `net` key, and the JSON-lines file exchange if only the exe needs it.
- ~~**Python bridge stand-in** in `tools/ghost`~~ (Ghost is now a plain relay client; 0.3.47), which exists only for the exe path. Move the test game that runs with the exe onto the DLL (.so) build.
- **Replaced config keys:** `autoconnect`, ~~`steam_host`, `host_after`~~ (removed in 0.3.52), `mode` (keep a relay-only setting under `dev_mode` if tests need it), and `real_shelving` if it is always on. Config migration removes them from existing files.
- ~~**Auto join-or-host search** and the lower-Steam-ID tie-break.~~ (removed in 0.3.52)
- ~~**Relay rooms**~~ (removed in 0.3.47) and keyed state replay, replaced by lobbies and host-served state.
- **Diagnostic-only code** such as the billboard brightness logging from 0.3.35. Trace hooks still worth keeping move behind `dev_mode`.
- **Split `main.lua`** (about 122 KB) into modules: net, books, avatars, savesync, updater, ui, config, debug.
- **Docs:** rewrite the README with players' install and use first and developer notes after, and update CLAUDE.md to this design.
- ~~**Version labels:**~~ reconciled: PR #9 shipped 0.3.38 to 0.3.44 in order.

## Suggested order of work

Each step ends with tests passing, a version bump and a CHANGELOG entry, so every step is a working release.

1. ~~Cleanup and restructure: modules, DLL only, config migration, developer mode.~~ Done in 0.3.45. Until later steps replace them: the network starts by itself when a level loads (hosting arrives in step 4), `mode`/`steam_host`/`host_after` work under `dev_mode` only (the Relay only setting comes back in step 3), and Ctrl+F11 installs updates for everyone (the prompt arrives in step 9).
2. ~~Relay coordinator: lobby registry, list, join brokering, version check, health endpoint, Docker image.~~ Done in 0.3.46 (relay 0.2.0). The relay also still answers the old room protocol the bridge speaks; steps 3 and 4 move the bridge onto lobbies and remove it (Cleanup: relay rooms).
3. ~~Connection routes: transport interface, sequence numbers and resume, Steam route through the relay, automatic switching.~~ Done in 0.3.47 (bridge 0.8.0, relay 0.3.0): `link.go` sequenced links, host-enforced token, `route`/`allow_relay`, relay rooms and `legacy.go` removed, Ghost rewritten as a relay client; reviewed and hardened in 0.3.48 (bridge 0.8.1). Not yet tried on real Steam. The host is still found by the bridge's scan (lowest Steam ID wins) until step 4.
4. ~~Host model: open on map load, explicit host and client roles, forced save and event replay on join.~~ Done in 0.3.52 (bridge 0.9.0). The replay is state-based: once the joiner has loaded the host's fresh save, the host's hub sends the latest state of every book and then announces the player, so whatever happened during the transfer arrives once. Host options `who_can_join`, live `max_players` and `accepting` are in the bridge (UI in steps 5 to 7). Until the Multiplayer menu (step 6), every game still hosts on map load and Ctrl+F3 joins a game, for everyone. Not yet tried on real Steam.
5. ~~UI foundation: walk TuyauEtanche through building the UI pak (see The UI pak), then a tick source for menus and the status panel.~~ Done in 0.3.65 (bridge 0.9.4): the pak (`ui/`, `ui/BUILDING.md`, `docs/ui-kit.md`), the ModActor's `LMP_Tick` as the menus' tick (title screen and paused included), a first status panel (one line, colour and words). Still to come with the bridge's per-route status: separate Steam and relay lights, ping, and the expanded host and client views (steps 6 and 7). The `.uasset` files are plain git, not LFS: Claude's sessions can't upload to GitHub's LFS storage, and they are small.
6. Multiplayer menu (see Multiplayer menu and join flow): the main menu's Multiplayer button, the Server, Create and Join by code tabs, and the join screen. Replaces Ctrl+F3 and hosting on map load: solo play no longer hosts. Needs relay work first (new relay version and protocol): lobby privacy, room codes, join by code, privacy-aware listing; and in the bridge: `privacy` replacing `who_can_join` (config migration: `friends` → Friends only, `password` → Public with a password, anything else → Public), private Steam lobby type, the host's `HasFriend` check for Friends only joins, and a `code` sim plus a `friends` sim (a non-friend refused without the code, let in with it) in `scripts/test.sh`. Also includes the `friends_skip_password` host setting (config key, default true): when it is off, a friend joining through the Steam lobby sends the password with its first message and the host refuses a wrong one as `password`, like a relay join. Today friends always skip it.
7. Pause menu session panel, kick and ban, and the drift check (see Session lifecycle).
8. ~~Steam invites~~ Dropped in 0.3.60 (see Decisions).
9. Updater prompt and Mod Settings, including a **Save a bug report** button: one click writes a zip with `UE4SS.log`, `bridge.log`, the mod, bridge and relay versions, the game build and `config.json` (passwords removed), for the player to send. Nothing is uploaded. The zip itself exists since 0.3.64 (`perf_save_report`, Ctrl+F12 and after a long lag); the button calls it. Relay version and game build are still to add to its `info.txt`.
10. Host migration and the shared library.
11. Steam Deck and Linux pass: Proton install, controller-only play, on-screen keyboard, 1280×800.
12. Counters check, French text, polish.
    - Smooth movement from slow senders: positions are sent from the tick hook, so a player whose game runs at a low frame rate (a weak laptop, a Steam Deck saving battery, or an unfocused window, which Unreal throttles) looks choppy to everyone else. Send position updates at a steady rate where possible, and make the smoothing handle sparse updates gracefully (for example by extrapolating briefly instead of freezing, then easing back).
13. Sign the bridge DLL. Windows' Smart App Control blocks unsigned DLLs it doesn't recognise, and every bridge version is a new file to it, so players with Smart App Control on get no networking (the mod still updates through the fallback updater, 0.3.51). TuyauEtanche keeps Smart App Control off on the test PC until this step.
    - First choice: SignPath Foundation (free for open source). Needs an OSI licence for the repo (none yet), a "Code signing policy" section on the README with team roles and a privacy statement (the mod talks to the relay and GitHub), version info in the DLL (product name and version), a CI signing step with manual approval per release (sign main releases; test pre-releases can stay unsigned), and 2FA on GitHub and SignPath. SignPath decides on acceptance; ask before applying.
    - Fallback: Microsoft Artifact Signing (paid, about USD 10 a month); check it accepts individual developers in Canada.
    - Afterwards: test with Smart App Control on, and add a clear in-game message when the DLL is refused ("Windows blocked the network part of the mod").

Build every UI step for controller and Proton from the start; step 11 is the final check, not the first time it runs there.

## Working practices

- **Release rhythm.** `test` should not run far ahead of `main`: friends only get fixes from `main`. After every real-game test with a friend that passes, TuyauEtanche merges `test` into `main`. `docs/release-checklist.md` lists that test: joining by Steam lobby and by the relay; shelving while someone loads; carrying several books for a few minutes; switching routes; the host quitting; shelves and counters matching at the end.
- **Lean instructions.** Every session loads CLAUDE.md and this plan first, so their size is paid on every session. Keep a finished step to one line here (the CHANGELOG holds the details). Keep CLAUDE.md to rules that apply to most work, and move game-specific findings to `docs/game-notes.md`, which sessions open when they need it. Trim both when finishing a step.
- **One coding session at a time** on `test`, or parallel sessions on clearly separate areas; version numbers and the CHANGELOG are where they collide.

## Decisions

Everything decided so far. Change any of them here before the step that depends on it.

**Decided**

- **UI approach:** the Archipelago pattern. Lua runs everything; a small Blueprint pak holds generic widgets and the `ModActor` bridge (see The UI pak).
- **Connection routes:** both available for every player, switchable in-game, Automatic by default.
- **Host migration:** optional and off by default; the host turns it on. Includes continuing the shared library while the host is away.
- **Max players:** default 4, range 2 to 8, changeable by the host at any time from the status panel and pause menu.
- **Steam invites:** dropped (0.3.60): more trouble than they were worth. No invite prompt, Invite friends button or `+connect_lobby` handling, and the bridge ignores Steam's join requests. Steam friends join from inside the game (Ctrl+F3 today, the Multiplayer menu's Server tab later), which finds their Steam lobby; anyone else joins with the room code.
- **Multiplayer menus modelled on Over the Hill:** a Multiplayer button on the main menu opens Server (room list, filters on the right, room card), Create (room settings, then Create) and Join by code (`XXX-XXX`) tabs. Rooms are Public, Friends only or Private; every room has a code from the relay, and a code gets past Friends only and Private. Hosting is chosen in Create: the game's own Play / Continue is solo and hosts nothing (replaces hosting on map load).
- **Lobby password and Steam friends:** Public rooms only. The host's Steam friends skip the room password by default; the host can turn that off so friends must type it too (Hosting: Steam friends skip the password).
- **Steam Deck and Linux (Proton):** supported.
