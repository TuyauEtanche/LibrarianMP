# Changelog

## 0.3.73
Mod 0.3.73, bridge DLL 0.12.0, relay 0.6.0.
- The size of a session is yours to choose: `max_players` is no longer held to 2 to 8. Any whole
  number of 2 or more is kept (anything else becomes 4), and what the session really allows is the
  lowest of your number, the relay's ceiling (`LMP_MAX_PLAYERS`) and the mod's safety limit (8).
  The limit is provisional: only 4 players has been tested, so any larger session is labelled
  "untested size". The status panel now reads "Hosting - 2/4 players", and says so when the relay or
  the safety limit lowered what you asked for ("Capacity 12 requested, 8 allowed by ..."). Raising
  or lowering it during a session removes nobody; it only decides who may still join.
- config.json moves to format 7 (your settings and passwords are kept; a copy of the old file is
  saved).
- Your player id now lasts: it is saved in `Mods/LibrarianMP/player-id.txt` (made once). A second
  player using an id that is already in use is refused ("another player already uses your player id")
  instead of taking the first one's place; a player whose connection really dropped can come back.
- The game build is checked before anything is sent: both games must be the same build (a
  fingerprint of the game's executable). A different or unreadable build is refused with its own
  message instead of "needs a different mod version". The relay now refuses a player or host that
  sends no build, so update the relay and the mod together.
- Players asking to join at the same moment can no longer both take the last seat: a seat is held from
  the host's "yes" until the player is in (or 30 s pass).

## 0.3.72
Mod 0.3.72 (bridge DLL unchanged at 0.11.0) (relay unchanged at 0.5.0).
- A Multiplayer menu, first stage: Ctrl+F2 opens it in a level (the main menu's button comes
  later). Its Join by code tab takes a room code (the dash comes by itself, lower case works),
  asks for the room's password when it has one, shows why a join failed, and closes once you are
  in. The Server and Create tabs say "Coming soon". Needs the UI pak (already shipped). Ctrl+F3
  still joins any open game.

## 0.3.71
Mod 0.3.71 (bridge DLL unchanged at 0.11.0) (relay unchanged at 0.5.0).
- config.json has a `privacy` setting (`public` or `private`) in place of `who_can_join`. Old files
  are updated by themselves (a copy is kept): a room is public, and a room password stays on it
  unless `who_can_join` was `anyone`.
- A game can join a room by its code (the Multiplayer menu will use it); there is a new test for
  joining a private room, with a wrong code and then the right one.

## 0.3.70
Mod 0.3.70, bridge DLL 0.11.0, relay 0.5.0 (protocol 4: redeploy the relay, older mods can't use
it and this mod can't use an older relay). UI pak unchanged.
- Every room now has a room code (`XXX-XXX`, no look-alike characters) that stays the same for the
  whole session, even when the relay restarts.
- Rooms can be private: a private room is listed nowhere and only a player with its code gets in.
  The host can switch it live. Nothing in the menus uses this yet: the Multiplayer menu comes next.
- After a relay restart, players find their host's room again by its code, so private rooms
  survive a restart too.

## 0.3.69
Mod 0.3.69 (bridge DLL unchanged at 0.10.0, relay unchanged at 0.4.0, UI pak unchanged).
- The menus show on a fresh install again. The install zip has no BPModLoaderMod, and the mod's own
  loader couldn't load the menus' pak without it. It now loads the pak through the game's asset
  registry, as BPModLoaderMod does. If that still fails, UE4SS.log says why.

## 0.3.68
Mod 0.3.68 (bridge DLL unchanged at 0.10.0, relay unchanged at 0.4.0, UI pak unchanged).
- The status panel moves to the bottom-right, above the books-held counter. At the bottom-left it
  covered the spell icons.

## 0.3.67
Mod 0.3.67, bridge DLL 0.10.0, relay 0.4.0 (protocol 3). Steam networking is gone: every session goes
through the relay.
- **Redeploy the relay with this version.** Relay 0.4.0 speaks protocol 3, which only mod 0.3.67 and
  later understand, and mod 0.3.67 can't use an older relay. Players on older versions can't join
  until they update.
- The bridge no longer loads the game's `steam_api64.dll`: no Steam lobby, no Steam friends list, no
  Steam route. Ctrl+F3 joins an open game on the relay. Without a relay in `config.json`, the mod
  says so and nobody can join.
- Your name tag defaults to your Windows user name instead of your Steam name.
- config.json format 5: `mode`, `route`, `allow_relay` and `steam_appid` are removed from old files
  (a copy is kept). `who_can_join: "friends"` (Steam friends only) becomes `"password"` if you set a
  `lobby_password`, else `"anyone"`.
- The relay's `LMP_FORWARD_TRAFFIC` setting is gone: a relay always carries the game traffic. The
  relay names players by an id their mod picks (`pid`) instead of a Steam ID.
- The game still restarts through Steam after an update when Steam started it (that is only how the
  game is launched).
- Tests: the Steam sims (`steam`, `token`, `switch`, `restart-steam`) and the fake Steam are gone;
  `relay`, `closed`, `restart` and `stack` remain, all through the relay. The link tests now cover
  one route: opening, cuts with lines in flight, refusals, buffer overflow, the relay's new token
  after a restart, and 300 seeds of one-way failures and changing delays.

## 0.3.66
Mod 0.3.66 (bridge DLL unchanged at 0.9.4, relay unchanged at 0.3.0, UI pak unchanged).
- The status panel shows at the bottom-left. In 0.3.65 it was built but placed above the top of
  the screen, so nobody saw it: the panel's position was set after its corner, and setting the
  position moves the corner back to the top-left. Checked in the game.

## 0.3.65
Mod 0.3.65, bridge DLL 0.9.4 (relay unchanged at 0.3.0). Plan step 5: the UI pak, the foundation
of every menu to come, and a first status panel.
- The UI pak (`ui/`, built in the Unreal editor: `ui/BUILDING.md`) ships with the mod: a ModActor and
  nine generic widgets (panel, row, text, button, field, checkbox, progress bar, image, blurred
  backdrop) that the Lua builds screens from (`docs/ui-kit.md`). BPModLoaderMod spawns the
  ModActor in every world, the title screen included; without BPModLoaderMod the mod spawns it.
  Its tick (`LMP_Tick`, also while paused) drives the menus where there is no character tick.
- The mod checks the pak's version and leaves the menus off, with a message, if it doesn't match.
- Status panel at the bottom-left during a session: a coloured dot and words ("Hosting - 2 players",
  "In Ada's library - 3 players", "Connecting...", "Not connected"). When the state gets worse it
  shows why for 5 s. It never takes the mouse or the keyboard. Config `status_panel` (default on).
  Separate Steam and relay lights come once the bridge reports each route.
- English and French text for the mod's own words (`language`: `en` or `fr`), in one table.
- Installing: the install zip puts the pak in `Librarian/Content/Paks/LogicMods`. The updater's zip
  carries it in `Mods/LibrarianMP/ui`: the mod copies it into LogicMods at start when there is none
  (menus from the next start), and the restart after an update replaces it once the game has
  closed (the game keeps a loaded pak locked). The uninstaller removes it.
- Tests: the simulated games now have a fake ModActor: both build the status panel once (five
  widgets) and show the session in words; a Go test checks the restart helper copies the pak
  between the game closing and starting again.

## 0.3.64
Mod 0.3.64, bridge DLL 0.9.3 (relay unchanged at 0.3.0). More help finding out why a game lagged,
building on 0.3.63's slow-frame logger.
- The other players hear of a lag: when a game's slow frames start and end it sends a "lag" line,
  so the others' `UE4SS.log` and `slow-frames.txt` say "<name>'s game is lagging" (and when it is
  fast again, with its worst frame and its mod's share) at that moment, and their own slow-frame
  lines name who is lagging. They see "<name>'s game is lagging" on screen, at most once a minute.
  Older versions ignore the line.
- Bug reports: after 10 s of slow frames the mod saves a zip by itself (at most every 10 minutes)
  and says so once the game is fast again; Ctrl+F12 saves one at any time, for everyone (until
  Mod Settings' button, plan step 9). `Mods/LibrarianMP/reports/report-<date>-<time>-<why>.zip`,
  newest 5 kept: `info.txt` (versions, map, session, players, frame summary, why), the last 4 MB
  of `UE4SS.log` and `bridge.log`, `slow-frames.txt`, the update state, the trace when it is on,
  and `config.json` with every password removed. The bridge writes it on its own thread
  (`bridge/report.go`, `lmp("report", zip, manifest)`), so the game doesn't wait; nothing is uploaded.
- `bridge.log` gets health lines every minute: the session, the relay, lines between the mod and
  the bridge per second and what waits to be sent, the bridge's memory and goroutines, and for
  each linked player: route, lines in and out per second, lines resent, gap requests, lines waiting
  for an acknowledgement, how long acknowledgements take (average and worst) and when the player
  was last heard.
- The book trace says so on screen at each level load when `trace-on.txt` (or `"trace": true`)
  turned it on by itself: it costs frame time, and one was left on for days.
- Tests: `perf_test.lua` covers the lag lines both ways, the automatic report (once per run, at most
  every 10 minutes, said afterwards), Ctrl+F12, a busy or missing DLL; Go tests for the zip
  (log tails, passwords removed, missing files noted, newest 5 kept, one at a time) and the link's
  health line; the relay sim presses Ctrl+F12 and opens the zip, and checks both games' health
  lines (every 4 s there, `LMP_TEST_HEALTH_SECS`).

## 0.3.63
Mod 0.3.63 (bridge DLL unchanged at 0.9.2, relay at 0.3.0). A lag spike can now be explained after
the fact: a long one on 2026-12-04 couldn't be, because the game's clock (and so the book trace)
counts a frame as 0.4 s at most and doesn't say which part of a frame was slow.
- New `perf.lua`: every frame is timed on the wall clock (the DLL's `now`), with the mod's work in
  each part of the tick (messages, my pose, avatars, my bag, my drops, my carry, others' books,
  shelf table, save sync, trace...) and the mod's hook callbacks between ticks.
- A frame of 250 ms or more (`perf_hitch_ms`) writes a line to `UE4SS.log`, at most one a second:
  how long it was, the mod's share and the parts that took it, hooks, messages in and out, books
  held, carried, dropping, landing and flying, peers, the trace, Lua memory. When the mod's share
  is small it says the game itself took the time. A summary follows once frames are fast again.
- `Mods/LibrarianMP/slow-frames.txt` keeps the 300 frames before each slow run (the lead-up), each
  slow frame and the summary; capped at 1 MB (previous kept as `.old`).
- Not counted as slow: the first 10 s of a level, and a gap the character didn't tick through
  (the engine's own delta is small: the game paused).
- dev_mode: the mod's own work over 8 ms in a frame (`perf_budget_ms`) is logged, at most every 5 s.
- Ctrl+F8 adds the session's frame summary.
- The book trace starts a new file past 20 MB during a game too (it only checked at the start, and
  `trace-on.txt` let one evening reach 231 MB).
- Tests: `test/perf_test.lua` (fake clock: slow runs, rate limit, lead-up file, summary, pauses,
  level loads, clock wrap, hooks inside and outside the tick, budget lines).

## 0.3.62
Mod 0.3.62 (bridge DLL unchanged at 0.9.2, relay at 0.3.0). Removed two config.json settings that
0.3.59 (each game flies another player's throw with its own physics) had changed the meaning of.
- Removed `landing`. Another player's thrown book now always ends exactly where it rests for the
  thrower (the old default, "snap"). "physics" left each game's copy where its own physics put it,
  so the players' libraries slowly stopped matching, which the drift check (plan step 7) and host
  migration (step 10) can't allow.
- Removed `live_drops`. Others' dropped and thrown books always show falling. It was meant to save
  the stream of positions a falling book sent; a throw is one message since 0.3.59, and turning it
  off also stopped that message, so books jumped to where they landed.
- config.json format 4: the mod removes both keys from existing files by itself (keeping a copy as
  `config.before-<version>.json`). The plan's Mod Settings lose "landing mode" and "live drops".

## 0.3.61
Mod 0.3.61 (bridge DLL unchanged at 0.9.2, relay at 0.3.0). Two fixes to the join replay (plan
step 4) left over from relying on the game's own code (0.3.56 to 0.3.58).
- Fix: after joining, every book shelved earlier in that session was likely drawn twice in your
  game. The host's save already has those books in their slots, drawn as the game's floor copy
  with the book itself hidden; the replay's "shelved" for such a book then showed the book itself
  as well. A book already in its slot is now left exactly as the save drew it.
- A spell's flight in progress when someone joins isn't replayed, like a throw's: its "shelved"
  follows when it lands. Before, the joiner's game flew the book again from where the caster's
  hands were when the replay was taken.
- Tests: A shelves book 6 into the second bookcase before B joins, and B's loaded save has it there
  as a floor copy; after the replay it must still be one, actor hidden (0.3.60 fails it). A spell
  line fed to B as part of a replay must not start a flight (0.3.60 fails it).

## 0.3.60
Mod 0.3.60, bridge DLL 0.9.2 (the relay is unchanged at 0.3.0). Everyone in a session must update:
a game refuses to join a host whose bridge version differs.
- Removed Steam invites: they caused more trouble than they were worth.
  - The bridge no longer listens for Steam's "join this lobby" request (an accepted invite or the
    friends list's "Join game"). Inside the game it never arrived anyway: the DLL can't receive
    Steam callbacks without taking the game's own.
  - Ctrl+F3 no longer looks for a pending invite first. It joins a friend's game on Steam, else an
    open game on the relay, as before. The "a friend invited you" notice and its Ctrl+F3
    confirmation are gone.
  - Plan: the Steam invites step (8), the invite prompt, the Invite friends button and the Do Not
    Disturb setting are dropped. The Lobby Browser will list friends' Steam games too, so
    friends-only games can still be joined.
- Steam friends still find each other's game through its friends-only Steam lobby, and the Steam
  route is unchanged.

## 0.3.59
Mod 0.3.59 (bridge DLL unchanged at 0.9.1, relay at 0.3.0). Third step of relying on the game's own
code.
- A book another player throws or drops now flies under your game's own physics. The thrower's game
  sends one message as the book leaves their hands: where it is, how fast it moves and how fast it
  spins. Your game launches it from there at that speed.
  - Before, the thrower sent the book's position many times a second for its whole flight, and your
    mod moved it along that path every frame. That was the likely cause of the lag when throwing on
    weaker PCs.
  - When the book comes to rest for the thrower, their "placed" message moves it to exactly that
    spot in your game once your physics has landed it ("snap", as before), so both games agree
    where it lies.
  - A book that leaves the hands without physics moving it within 0.3 s still has its path
    streamed, as before.
  - A throw in progress when someone joins isn't replayed: its "placed" follows.
- Test: in the harness, A's throw has a launch speed and B's physics flies it. The sims assert that
  B launches it once and that the mod never moves it while physics does.

## 0.3.58
Mod 0.3.58 (bridge DLL unchanged at 0.9.1, relay at 0.3.0). Second step of relying on the game's own
code.
- Another player's Auto-Shelving spell now plays as the game's own spell flight in your game: the
  curve, the magic trail and the glow. Your bookcase fills the slot and counts the book when it
  arrives (`ReturnBookToCase`).
  - The caster sends one message per book: which bookcase, which slot, and where it leaves from.
    Before, each book's whole path was streamed many times a second, and your mod moved the book
    along it every frame.
  - The caster's game names the target slot only by its position, so the mod finds the slot from
    the bookcase's slot positions, read once per bookcase.
  - Safety nets: if the slot can't be found, the flight is streamed as before. If a flight hasn't
    arrived after 12 s, the book is shelved the usual way. If someone grabs a book mid-flight, its
    flight stops.
- Test: the harness's bookcase flies books with the spell call as the game does. The sims assert
  that both spell books are flown by the receiver's game, and that its mod never moves them during
  the flight.

## 0.3.57
Mod 0.3.57 (bridge DLL unchanged at 0.9.1, relay at 0.3.0). First step of relying on the game's own
code instead of the mod's copies of it, for performance.
- A book another player shelves now runs the game's own shelving, exactly as for your own books:
  - the game's slide into the slot;
  - the book attached to its bookcase;
  - the counters;
  - the yellow or orange glow;
  - then the floor copy.

  The game animates only books your character holds, so the mod lends the book to your character
  for that one call (the game takes it back at once). If the game still doesn't start the slide,
  the bookcase puts the book straight into its slot, as when a save loads.
- Removed the mod's own copy of all that:
  - the slide it moved by hand every frame;
  - the glow it started and checked;
  - its call to the game's end of shelving;
  - the hooks on `MoveToBookCase` and `ToBookCase__FinishedFunc`.
- The green slot preview that stayed on a shelf after another player took a book from it: the
  bookcase shows it whenever a book leaves a slot. The mod now hides it right away on that one
  bookcase, unless you're aiming at it. This replaces two delayed passes that switched highlights
  off on every bookcase and book involved.
- Book traces show each book's bookcase (`case=`) and whether a character holds it (`owner=`).
- Test: the harness's bookcase slides only books the local character holds, as the game does. Each
  sim asserts that others' shelvings use the game's slide and never the fallback, and that the
  preview is hidden.

## 0.3.56
Mod 0.3.56 (bridge DLL unchanged at 0.9.1, relay at 0.3.0). From a study of the game's own book
and bookcase code (notes in `docs/game-notes.md`).
- Fix: books another player shelved on a high shelf (the 2nd floor's top shelf) went back to where
  they first appeared in your game, with "The book went past the boundaries of the map". In your
  game, the bookcase never took such a book as its own: the game only does that for a book you hold.
  When the mod then set the book down, the game treated it as a loose book far above the floor and
  sent it back. The mod now attaches the book to its bookcase as the game does.
- Fix: grabbing a book another player had shelved didn't take it off that bookcase in your game. The
  slot kept the book and "Books well placed" didn't go down. This is likely why a grabbed book could
  turn out to be a "fake" that snapped back to the shelf.
- Fix: a book another player took off a high shelf could go back to its spawn point too. The mod
  stopped its physics even though it wasn't falling, which ran the same check.
- A book another player shelves becomes the game's cheap floor copy once its glow ends, as your own
  do. Before, it stayed a full actor.
- The mod's fallback for emptying a slot used a call the game ignores. It is gone: the game's own
  detach always empties the slot.
- Test: the harness's book and bookcase now behave like the game's (slots on a shelf above the
  floor, attachment, the boundary check). Each sim asserts that no book is sent back to its spawn
  point and that taking a book off a shelf reaches the bookcase. 0.3.55 fails it with four resets.

## 0.3.55
Mod 0.3.55 (no code change; bridge DLL unchanged at 0.9.1, relay at 0.3.0).
- Fix: on a fresh install from `LibrarianMP-<version>-Install-with-UE4SS.zip`, the mod never
  loaded: no `UE4SS.log`, no error. The zip bundled stable UE4SS 3.0.1, which doesn't support
  Unreal Engine 5.5 (Librarian's engine; only UE4SS's experimental builds do). It now bundles the
  experimental build that runs this game (Git SHA `0196ef29`, the one the Archipelago mod installs),
  kept in `package/ue4ss` with its MIT licence and checksums. Its loader also says "Failed to load
  UE4SS.dll" when something stops it, instead of failing silently.
- Players who installed 0.3.54 or earlier from that zip on a PC without another UE4SS: extract this
  version's Install-with-UE4SS zip into the game folder again (it replaces `dwmapi.dll` and
  `UE4SS.dll`). The in-game updater only updates the mod, not UE4SS.

## 0.3.54
Mod 0.3.54 (bridge DLL unchanged at 0.9.1, relay at 0.3.0).
- Fix: a short freeze (0.21 s in a 0.3.53 trace) when another player picked up a stack of books.
  For each book picked up, the mod looked for it on every shelf in your game, reading every slot of
  every bookcase (73 bookcases, about 3,000 slots), so 9 books meant tens of thousands of reads in
  one frame. Books flying through the air (thrown, or shelved by a spell) were looked up that way
  every 0.2 s too. Now the mod keeps a table of which book sits in which slot: read once 5 s after a
  level loads, updated by every shelving it sees (the game's and its own), checked against the slot
  on each lookup, and refreshed one bookcase every 0.25 s in the background.
- Test: the `stack` simulation has 60 more bookcases; B's game work in any second, including the
  one when A picks the stack up, must stay under 200 calls (the old search: 348).

## 0.3.53
Mod 0.3.53, bridge DLL 0.9.1 (relay unchanged at 0.3.0).
- Fix: when another player shelved books, the other games froze for about 0.3 s, about once a
  second while they kept shelving (seen in a 0.3.52 trace). After each book another player shelves,
  the mod switches off the game's placement preview and highlights (0.3.34). It did that on every
  bookcase and on all 3,072 books, and switching a book's same-type highlight off makes the game
  update and hide its floor copy: about 9,000 game calls per sweep, twice per shelved book. Now it
  clears only the bookcases those books went into and those books themselves. The trace showed the
  preview only ever on the bookcases being filled and no book's same-type highlight ever switched on.
  This was in every version since 0.3.34, `main` included.
- The restart after an update starts the game the way it was started: a game Steam launched goes
  through Steam as before; a game started from `Librarian-Win64-Shipping.exe` directly (Steam sets
  `SteamGameId` or `SteamClientLaunch` only for the games it launches) is started from that exe again,
  in its own folder. The DLL's restart and the fallback updater's follow the same rule; `bridge.log`
  says which one it used.
- Tests: the game simulations have a second bookcase nobody shelves into; clearing must leave it
  alone and touch only the shelved books (the old sweep touched both bookcases and every book).
  `TestRelaunchTarget` covers the restart's choice.

## 0.3.52
Plan step 4: the host model (mod 0.3.52, bridge DLL 0.9.0; the relay is unchanged at 0.3.0).
Everyone in a session must update: a game refuses to join a host whose bridge version differs
(through the relay as before, now also through a friend's Steam lobby), with a message saying so.
- Every game hosts its own library as soon as its level loads; joining is now something you choose.
  **Ctrl+F3** joins a game: the friend whose Steam invite you accepted, else a friend's game on
  Steam, else an open game on the relay (one with no lobby password). If players are already in
  your library, or you are in someone else's game, the first press says so and a second press
  within 10 s goes ahead. Ctrl+F3 is for everyone until the Lobby Browser (plan step 6) replaces it.
- Accepting a friend's invite in the Steam overlay joins at once when nobody would be disconnected;
  otherwise the game says so and Ctrl+F3 confirms (for 5 minutes).
- When the game you joined ends (the host left, you were refused, the link broke), you are told why
  on screen and your own library is open to others again.
- Joining: the host's game saves fresh for each joiner and shows "<name> is joining". The joiner
  loads that save (own saves backed up as before), then tells the host it is ready. The host's hub
  then sends the latest state of every book and only then shows the new player to everyone
  ("<name> joined"). Whatever happened while the joiner was loading arrives once, after the load:
  before, events during the transfer were applied to the joiner's old world and lost. A joiner
  sends nothing (pose, books) until then.
- On-screen notices for players joining and leaving.
- Host options in `config.json`: `who_can_join` (`anyone` on the relay, `password`, `friends`: Steam
  friends and invites only, not listed on the relay). The bridge also takes `max_players` and
  `accepting` (closing the door without ending the session) at any time from the mod (`net_set`),
  for the status panel and pause menu to come.
- A refused join (`full`, `closed`) now ends the attempt at once instead of waiting 15 s. A friend's
  Steam lobby that never answers is skipped for a minute, so the next Ctrl+F3 tries other games.
- `hosting: false` now means "don't open my library"; you can still join a game with Ctrl+F3.
- A level load always counts as a new world (the load-map hook), even when the level and the
  character keep their names, so cached objects are dropped when a joiner loads the host's save.
- Config format 3: `steam_host` and `host_after` are removed (also from dev configs); a
  `lobby_password` from before becomes `who_can_join: "password"`.
- Removed: the automatic join-or-host search, the lower-Steam-ID tie-break, the hub's state replay
  at hello (now after `ready`). Ghost sends `ready` as soon as it is welcomed.
- Tests: in every game simulation both games host and B joins with Ctrl+F3; A shelves a book while
  B loads its save, and B must get it from the replay, inserted once. New `closed` simulation: A
  takes no new players for 6 s, B is refused through Steam, hosts again and gets in after. The
  hub test covers ready, replay and announcing.
- Not tried on real Steam yet (the Steam route as a whole is still untested there).
## 0.3.51
Mod 0.3.51 (bridge DLL unchanged at 0.8.3, relay at 0.3.0). A game whose network DLL Windows
refuses can update again.
- Windows' Smart App Control (or an antivirus) can refuse the mod's network DLL. The updater lived in
  that DLL, so such a game could never update, and every later version brings a new DLL that Windows
  doesn't know either. Now, when the DLL can't load, a fallback updater does the same job through
  PowerShell (part of Windows): the same check (full releases, or the test channel), the same prompts
  and Ctrl+F11, the same install (checked against `SHA256SUMS.txt`, replaced files backed up to
  `backup-<version>/`, `config.json`, `enabled.txt`, `ipc/` and existing bridge files left alone) and
  the same restart through Steam (a helper created through WMI). The game never waits for it: the
  script runs in the background and reports through `update/state.json` as the DLL does.
- The script is written by the mod into `update/` (so it carries no "downloaded from the internet"
  mark) and uses only plain PowerShell commands, so it also runs where Windows limits unsigned
  scripts (Constrained Language Mode). The mod picks the release and passes on only the project's
  own GitHub download URLs. Off Windows (Proton) there is no fallback; if PowerShell doesn't answer
  within 5 minutes the step is given up and logged. `"fallback_update": false` in config.json turns
  it off.
- A game already stuck on 0.3.47 (DLL refused) has no fallback yet: install this version by hand
  once (extract `LibrarianMP-0.3.51-Mod.zip` over the game); later versions then arrive by themselves.
  The new DLL is still refused, so networking stays off on that PC until the DLL is signed or Smart
  App Control is off.
- Tests: `test/fallback_update_test.lua` (release choice, URL check, install and restart steps, a step
  PowerShell never finishes, no fallback off Windows, script ASCII and free of what Constrained
  Language Mode refuses). The PowerShell script itself is not run by the tests (no PowerShell on the
  Linux test machines): check it on Windows.

## 0.3.50
Performance fix (mod 0.3.50, bridge DLL 0.8.3; the relay is unchanged at 0.3.0). When one player
carried more than one book, the other players' games got slower and slower until unplayable.
Two causes, one in the mod (also in main 0.3.45) and one in the bridge (new in 0.3.47):
- Mod: holding several books, the game shows them all in your hands, and your game streams each
  one's pose 15 times a second. The other games remembered one carried book per player, so every
  one of those lines ran the whole pick-up again on them (a search through every shelf slot,
  physics off, show and hide, a fresh smoothing track), about 75 times a second for 5 books, and
  only the last book was shown. A slower frame then had more lines to apply, which made the next
  frame slower still. Carried books are now remembered per book: a pick-up is applied once, and
  each streamed line after that only moves the book. Every book in a stack is shown where the
  holder's game shows it. A streamed book that stops while its holder walks away went into their
  bag: it is hidden, as their game hides it.
- Bridge (link): one lost line made the receiver drop every line after it, and the sender answered
  each request (and its 1.5 s timer) by sending its whole backlog again. Under a steady stream on a
  route with limited room (the relay's queue, Steam's bandwidth) that grew second by second into a
  flood that kept the route full and never recovered. Now the receiver keeps lines that arrive after
  a gap and asks for just the missing ones (`rq` lists them); resends go 64 at a time, and the timer
  waits twice as long each time a resend brings no progress (1.5 s up to 12 s). A route change still
  sends the backlog, as before.
- Tests: `bridge/link_burst_test.go` (90 s of 8 carried books over a route that drops lines and
  overflows: traffic must stay flat, the backlog small, every line delivered in order; the old link
  went from 150 to over 2,100 lines a second and lost half the lines); a new `stack` game simulation
  (A carries all five books for 26 s, then puts one in its bag): lines and game work per second on B
  must stay flat, each pick-up is applied once, B shows the stack as A does and hides the bagged book.
- The book trace no longer writes a line for each streamed pose of a book already carried (a stack
  filled a 42 MB trace).

## 0.3.49
Mod 0.3.49, bridge DLL 0.8.2 (relay unchanged at 0.3.0). A relay restart or crash no longer drops
anyone on the relay route.
- Relay restart: the bridge reconnects to the relay by itself (as before); now the player asks the
  host's new lobby to introduce them again (a new relay id and one-time token), and the host
  recognises them on the relay's new connection and carries on where the link stopped. Nothing is
  lost and nobody joins again from scratch. Players on the Steam route are not moved: the new token
  is only registered, ready for a switch to the relay. The host keeps relay players for up to 90 s
  while the relay is away (20 s otherwise), and a player waits up to 90 s for the host to come back.
  A host that refuses the player again (banned, wrong password) ends it at once.
- The relay numbers its connections from 1 again after a restart: the bridge forgets every old
  relay id when the relay goes away, so a stale id can never point at another player.
- "Prefer Steam" now goes back to Steam only after it has answered for 30 s without a break
  (checked every 5 s), so a Steam that comes and goes no longer pulls the link back and forth;
  choosing it in the settings still tries Steam at once. This replaces the probe back-off of 0.3.48.
  "Automatic" is unchanged: it stays on the route that works and moves only when that fails.
- Fixed a data race: a finished run's goroutines could read the mod folder path while the next run
  (a new game session) was starting.
- Tests: two new simulated games stop the relay for three seconds mid-play, one with the player on
  the relay and one on Steam; new link tests for the token handling and the 30 s rule.

## 0.3.48
Review of step 3 (mod 0.3.48, bridge DLL 0.8.1; the relay is unchanged at 0.3.0). The two flaky
test runs of 0.3.47 were real races, now fixed and covered.
- A Steam friend who joined the host's Steam lobby the moment it was created (before the host had
  written the lobby's data) skipped that lobby for the rest of the game. It is now tried again a
  second later; a lobby that is really unusable is skipped for 30 s instead of forever.
- The updater could report "available" twice and then not say that the download failed: the
  bridge now writes the new state before it answers the mod.
- Link: a route that works in one direction only can no longer take the link away from one that
  works (the side asked to switch keeps sending on the old route until a line arrives on the new
  one). Before, "prefer Steam" could leave the host talking into a dead Steam route for good.
- Link: lines lost at the end of a burst are sent again after 1.5 s without an acknowledgement
  (before, they waited for the next line); a peer missing lines that a full buffer dropped now
  ends the session ("gap") instead of asking for them forever; resends go out at most 2,048 at a
  time so they cannot overflow the relay connection.
- "Prefer Steam" backs off (20 s, doubling to 5 min) when Steam keeps failing soon after each
  switch back; choosing it again tries Steam at once.
- Host: a Steam friend who restarts the game gets a fresh session (before, the old session's
  numbering made the host ignore them); a repeated first open (slow answer) is no longer refused;
  a tokenless open from someone not (yet) in the Steam lobby is ignored rather than refused, so
  Steam's lobby update arriving late no longer drops a friend. Strangers still never get in.

- Tests: `link_chaos_test.go` (300 random runs with delays, one-way failures, outages and route
  changes, checking order, no duplicates, no gaps and full recovery; plus one-way failure and
  flapping cases); the fake Steam now changes lobbies atomically and reads only whole messages;
  the switch sim's Steam outage runs on B's frames, ordered with B's route changes.

## 0.3.47
Plan step 3: connection routes (mod 0.3.47, bridge DLL 0.8.0, relay 0.3.0). Redeploy the relay only
after every player has updated: relay 0.3.0 refuses bridges older than this version.
- Every player link is now sequenced (`bridge/link.go`): messages are numbered and acknowledged, and
  the link moves between Steam and the relay without losing or repeating a message. Automatic
  (default) tries Steam first, uses the relay if Steam is not up within 5 s, and switches by itself
  if the route in use fails; it checks Steam again every 20 s.
- New config keys `route` (`auto`, `steam`, `relay`), `allow_relay`, `max_players`, `lobby_name`,
  `lobby_password`. Lua can change route and `allow_relay` at runtime (`net_set`).
- The bridge joins through the relay's lobby list and join brokering. The host enforces the relay's
  one-time token (`admit.go`): a brokered player's first message must carry it, from the announced
  Steam ID or relay id. Steam-lobby friends still join without a token.
- The mod writes `ipc/mod_version.txt` for the bridge's hello.
- Tests: four sims in `scripts/test.sh` (relay, steam, token, switch) with a fake Steam on Linux
  (`steam_fake.go`), covering the Steam route, token brokering and a Steam outage with route flips.
- Ghost (`tools/ghost`) is rewritten as a client of the real relay; its zip now carries `relay.exe`
  (`start-relay.bat`).
- Removed: `runRelay` and the dev relay-only run, the relay's old room protocol (`legacy.go`),
  `steam_other.go` (replaced by `steam_fake.go`), `ghost_relay.py` and its local relay.
- Known limits: Steam-lobby friends use the Steam route
  only; "Prefer Steam" (returns to Steam as soon as it works) vs "Automatic" is my reading of the
  plan; the Steam route has not been tried on real Steam.

## 0.3.46
Plan step 2: the relay becomes a lobby coordinator (relay 0.2.0, protocol 2). The mod and bridge
DLL (0.7.0) are unchanged: this version is how you get the new relay tested; it still plays as
0.3.45 does. Redeploy the relay (see relay/README.md) to run the new one: it also answers the
older room protocol the bridge speaks today, so nothing changes for players yet.
- Relay: lobby registry (a host opens a lobby and sends a heartbeat every 10 s; three missed, or
  the host leaving, drops it), lobby list with live updates, join brokering (the relay asks the
  host, which accepts or refuses; the answer carries both Steam IDs and a one-time token),
  forwarding between a lobby's host and its members, host-only kick, version check
  (relay protocol; bridge and game build per lobby), per-IP rate limit on wrong passwords.
- Relay settings through environment variables: name, message of the day, lobby and player
  limits, message and buffer sizes, matchmaking-only mode, health and status ports, log level.
  `LMP_PASSWORD` is now required (the relay refuses to start without it).
- Relay: `/healthz` (and an optional `/status`) on port 8080; `relay -healthcheck` for Docker.
- Docker: the compose file pulls `ghcr.io/tuyauetanche/librarianmp-relay`, published by the new
  "Relay image" workflow when relay/ changes on main; it has `env_file`, a healthcheck and an
  optional read-only certificate volume. The first publish makes a private package: make it
  public in the package settings.
- Tests: the relay has its own Go tests (version and password checks, rate limit, heartbeat,
  lobby list, join brokering and refusals, forwarding, kick, limits, health, the older rooms);
  `scripts/test.sh` runs them and checks `/healthz`.
- Ghost no longer shows the relay password in its window (the hello line's key is `pass`; it
  masked `password`). Rotate your relay password if it was ever on screen.
- Not done here: the bridge does not use lobbies yet (steps 3 and 4); the old room code in the
  relay is removed with it.

## 0.3.45
Plan step 1: cleanup and restructure. Bridge DLL 0.7.0 (the exe code removed from it; it works as 0.6.0 did).
- The network starts by itself when a level loads: no key to press. `"hosting": false` in
  config.json plays alone with the mod installed. (Hosting rules come with plan step 4.)
- config.json has a format version (`config_version` 2). An older file is brought up to date when
  the game starts, after a copy is kept as `config.before-0.3.45.json`: keys that no longer do
  anything are removed (see below).
- Developer mode, `"dev_mode": true`: the Ctrl+F4 to Ctrl+F10 keys, the book trace, the discovery
  dumps and the dev-only keys `mode`, `steam_host`, `host_after` and `trace` work only with it on.
  Ctrl+F5 now restarts the network. Ctrl+F11 still installs updates for everyone until the update
  prompt (plan step 9). Releases refuse a shipped config with `dev_mode` on.
- The mod is split into modules (core, config, ui, net, avatars, books, debug, savegame, updater,
  game); `main.lua` loads them into one shared environment.
- Tests: both simulated games run the in-process bridge (the DLL built as a .so) under `lua5.4`;
  LuaTeX is no longer needed. The games connect when their level loads, the harness waits until
  they see each other before its script starts, and it paces frames on real time (the DLL's
  test-only `now`/`sleep` calls) instead of CPU time. A Lua test covers the config migration.

Removed:
- The bridge exe (`LibrarianMP-Bridge-<ver>.exe`) and everything only it used: its build and
  release asset, `BRIDGE_VERSION`, the versioned exe name, the old `runSteam` loop with Steam's
  manual callback dispatch, the game-process watchdog (`proc_*.go`), the `"steam"`-mode relay
  fallback, and the `net` config key. The DLL is the only bridge. Old exes in
  `Mods/LibrarianMP/bridge/` are no longer used and can be deleted.
- `tools/ghost/py_bridge.py` and `start-py-bridge.bat` (a stand-in for the exe).
- Config keys: `autoconnect` (replaced by connecting on level load), `net`, `real_shelving` (always
  on: others' shelved books always go through the game's `InsertBook`), `join_button`, `menu_delay`,
  `menu_start`; without `dev_mode` also `mode`, `steam_host` and `host_after`.
- The Lua-made "Join Player" menu row (0.3.41, off since 0.3.43): the Join Game button comes with
  the UI pak (plan steps 5 and 6).
- The billboard tint diagnostics from 0.3.35 (the material parameter list in UE4SS.log).

## 0.3.44
- Restart check: the first update installed and restarted by 0.3.43's new helper (DLL 0.6.0).
  No other change.

## 0.3.43
- Bridge DLL 0.6.0; the bridge exe stays 0.3.10.
- Fix: the updater's restart left Steam showing the game as running and never started it
  (0.3.42). The waiting helper was a child of the game, so Steam counted it as the game and
  ignored its request to start it, and the helper then waited forever. It is now created through
  WMI, outside the game's process tree: a hidden PowerShell waits for the game's process to end,
  then starts it again. If the game is still running after 60 s it gives up. Without PowerShell
  (Wine/Proton) the old cmd helper is used, now with no console window.
- The "Join Player" menu row is off by default (`"join_button": true` turns it on): on the title
  screen it showed "Quit Game" and crashed the game (UE4SS abort) about 40 s later. It is a
  stopgap; the real Join Game button comes with the UI pak (plan steps 5 and 6).
- Test: Go test of the restart helper's scripts (quoting of game paths with spaces, "!" and ').

## 0.3.42
- Bridge DLL 0.5.0; the bridge exe stays 0.3.10.
- The updater's restart starts the same game again: a copy of the game for testing (a folder
  with steam_appid.txt next to the exe) is started from its own exe, where it used to start the
  Steam install through steam://. The Steam install still restarts through Steam.
- Tests: `SIMS=both scripts/test.sh` runs only the chosen game simulations (for chasing flakes).

## 0.3.41
- A "Join Player" row in the game's title screen menu and in the pause menu. It is copied from
  the menu's own Quit button (same look) and added below it. Clicking it (mouse only for now)
  starts the network like Ctrl+F5; in the pause menu it also resumes the game so the connection
  is followed, on the title screen it says "Joining... (load a game)" and the host's save is
  fetched once a level is loaded. `"join_button": false` turns the rows off.
- The rows are made from Lua with no way to test outside the real game, so every step is logged
  as `menu: ...` in UE4SS.log before it is done (a crash points at its step); a failed step
  stops that menu's row and the game goes on without it. Menu code runs on the game thread
  through `ExecuteInGameThread` (the character's tick does not run on the title screen).
- Test: a fake pause menu; the second game connects by clicking the new row.

## 0.3.40
- Test-channel check: the first build installed by a game in test mode on its own (from the
  pre-release v0.3.40-test). No other change.

## 0.3.39
- Bridge DLL 0.4.0; the bridge exe stays 0.3.10.
- Test channel: pushes to the `test` branch that bump the mod version publish a GitHub
  pre-release `v<version>-test` (`.github/workflows/prerelease.yml`, same files as a release).
  Games with `"auto_update": "test"` now follow the newest release or pre-release and install it by
  themselves; everyone else still gets only full releases (merges into main).
- Test: Go test that the newest of a list of releases and pre-releases is picked (drafts never).

## 0.3.38
- Updater test mode: `"auto_update": "test"` in config.json checks GitHub every 90 s while the game
  runs and, when a newer release appears, installs it and restarts the game through Steam by
  itself, with no questions (for testing builds as soon as they are released). Normal players
  keep the two Ctrl+F11 prompts. Mod only: the bridge DLL stays 0.3.0.
- Test: game A runs in test mode against a fake release with no files; it must try to install
  it and report the failure.

## 0.3.37
- Bridge DLL 0.3.0; the bridge exe stays 0.3.10.
- Updates from GitHub: at start the mod looks at the latest release of TuyauEtanche/LibrarianMP.
  When it is newer, a message in the level offers it: **Ctrl+F11** downloads the release's mod
  zip, checks it against the release's `SHA256SUMS.txt`, saves the files it replaces in
  `backup-<old version>/` and installs it (config.json is kept). A second message offers to
  restart: **Ctrl+F11** again closes the game and starts it again through Steam; otherwise the new
  version is used at the next start. `"auto_update": false` in config.json turns it off. Needs the
  DLL (not the exe), and only releases newer than the installed version are offered.
- Releases now include `SHA256SUMS.txt`.
- The DLL takes all its calls through one entry point, `lmp(op, ...)` (start, stop, update_check,
  update_apply, relaunch).
- Test: Go test of the updater against a fake GitHub (install, kept settings, backup, refused
  checksum); in the simulation game A's DLL is offered a newer release.

## 0.3.36
- Bridge DLL 0.2.0; the bridge exe stays 0.3.10.
- Steam and the relay at the same time: new `"mode": "both"`, now the default (and in the shipped
  config.json). One player hosts the session; Steam friends join it through Steam peer-to-peer and
  everyone else through the relay, all in the same game. Players on the relay find the host by an
  announcement it leaves in the relay room and talk to it through the relay ("tunnel" messages),
  so the relay server needs no update. If two players start hosting at once, the one with the
  lower Steam id keeps the session (players without Steam give way to those with it). `"steam"`
  and `"relay"` work as before. Needs DLL 0.2.0 on every player in both mode: the installed exe
  0.3.10 treats "both" as relay mode.
- Inside the game, Steam mode now uses the same session code (with the relay only as fallback).
- New config key `host_after`: seconds to look for a session before hosting (default 6-9 s).
- Test: the two-game simulation runs twice, in relay mode and in both mode (A hosts, B joins it
  through the relay tunnel).

## 0.3.35
- Billboard brightness: the picture was still too bright in 0.3.32/0.3.33, so the log now says
  whether the tint was applied (read back from the material) and lists the material's parameters.
  Diagnostic only; nothing else changes.

## 0.3.34
- Fix: the green outline that shows where a held book would go (a preview book in the slot the
  player aims at) stayed on the shelf for a watching player after the other player placed the
  book. The game clears it itself only when its own player places or puts away a book. Now,
  0.3 s and 1.5 s after a book another player placed lands, the mod switches off the previews
  (`EndLooking` on every bookcase), the matching-shelf highlight and the same-type highlight, unless
  you hold a book yourself. The exact trigger is not proven (no trace of it yet): with the trace on
  (Ctrl+F9) the game's `Looking`, `EndLooking` and `ToggleMeshEffectBP` calls are now logged too.
- Ctrl+F4 writes `LibrarianMP-menu-discovery.txt` next to the game exe: the live widgets and the
  tree of the title/main/pause menus. Press it on the title screen, to find where a "Join player"
  button can go (read-only; no button yet).
- Test: the fake bookcase counts `EndLooking`; both games must clear the preview.

## 0.3.33
- The network no longer starts when the game boots. Load a level, then press **Ctrl+F5**: the
  mod connects (a friend who is hosting is joined, else you host; or the relay), and a joining
  player's game then fetches the host's save as in 0.3.28. Nothing is fetched or loaded unless
  you connect. `"autoconnect": true` in config.json brings back the old connect-at-boot. (The mod
  only runs once a level is loaded, so the key works inside a level, not on the title screen.)
- Fix (0.3.28): a host answered "no game loaded" to a joiner asking for its save, because the game
  instance could not be reached through the world. It is now also looked up by class.
- Test: game B connects with the key, game A with `autoconnect`; the fake world has no
  `GetGameInstance`, as in the real game.

## 0.3.32
- Billboard pictures were far too bright (the 3D-widget material is unlit, so a white suit glowed
  white). They are now drawn at 40% brightness by default. Set `"billboard_brightness"` in
  config.json for all pictures, or `"brightness"` on a model definition for one (1 = as before).

## 0.3.31
- Bridge DLL 0.1.0 (new); the bridge exe stays 0.3.10.
- The network bridge can now run inside the game as a DLL, `bridge/LibrarianMP-Net-0.1.0.dll`,
  loaded by the mod as a Lua C module (as the Archipelago mod loads lua-apclientpp.dll). No
  separate program is started, so Windows Smart App Control's block on new unsigned exes no
  longer stops multiplayer, unless it blocks the DLL too. The DLL is the same Go bridge code, with
  Lua 5.4.7 (the version UE4SS embeds) linked in because UE4SS exports no Lua API.
- New config key `net`: `"auto"` (default) loads the DLL and falls back to the exe
  `LibrarianMP-Bridge-0.3.10.exe` when the DLL is missing or Windows refuses to load it; `"dll"`
  or `"exe"` force one. The UE4SS log says which one started; Ctrl+F8 shows it too.
- Inside the game, Steam mode leaves Steam's callbacks to the game: lobby results are polled and
  sessions accepted for the lobby's members. Steam's "Join game" from the friends list is not seen
  in DLL mode (friends' sessions are still found and joined automatically).
- The exe's behaviour is unchanged, so it keeps version 0.3.10 and the copy Smart App Control
  already allows.
- Tests: simulated game A now runs under lua5.4 with the bridge loaded in-process (built as a
  Linux .so) against game B with the exe; a Go test checks a reload or quit ends the in-process
  run without closing the game. `scripts/build.sh` builds the DLL with MinGW-w64.

## 0.3.30
- Billboard pictures were shown a quarter turn counter-clockwise: the default orientation is now 3
  (a quarter turn clockwise from before). A model can still set its own `orient` (0-7), and Ctrl+F6
  still cycles it in game.

## 0.3.29
- Fix (0.3.23): books another player shelved still didn't glow. The 0.3.27 trace showed why: the
  game calls the book's `Correct` inside InsertBook, which only records the verdict; the glow
  itself (timeline `CorrectEffect`, 1 s) starts when the shelving animation ends, and that never
  happens for a book the mod slides in. 0.3.23 took the early `Correct` for "the game already
  glowed it" and did nothing. Now, when the mod's slide ends, it starts the `CorrectEffect`
  timeline (the game's verdict picks yellow or faint orange), checks 0.2 s later that it runs,
  and if not runs the game's own end of the shelving animation instead. Skipped when the game's
  own animation ended (`ToBookCase__FinishedFunc`), or for a wrong bookcase.
- Test: the fake game records the verdict in InsertBook and glows only when the shelving
  animation ends, as traced.

## 0.3.28
- A joining player gets the host's save. About a second after a joiner is in a level, their mod
  asks the host (the lowest player id; the Steam host is #1). The host's game saves into its
  newest autosave slot (no manual save is touched) and sends that slot's two files (about 3.8 MB,
  in 48 KB pieces with a checksum, through the usual connection: no new bridge or relay). The
  joiner backs up every save of theirs to `Mods/LibrarianMP/save-backups/<date>` (the 10 newest
  backups are kept), writes the host's save into slot 30 (`coop_slot`), and loads it. Once per
  game session; the joiner's book events wait until then. `"save_sync": false` turns it off.
- New file `Scripts/savesync.lua` (transfer, backup, install), with its own test.
- Test: the fake games save like the game; the second player must end up with the first one's
  save in slot 30, its own save backed up, and the level reloaded.

## 0.3.27
- Player models: a picture dropped in `Mods/LibrarianMP/models/` is a model by its file name with
  no config needed (`joe.png` makes `"joe"`, a 180 cm billboard). Another player who asks to be
  seen as `joe` shows that way for everyone who has the picture.
- Test: player A asks to be seen as `testpic`, which only exists as `models/testpic.png` on B.

## 0.3.26
- Auto-Shelving: every book the spell shelves now flies or slides into its slot on the other
  players' screens, not only the one in your hand. The caster's mod recognises a spell's shelving
  (the book's `MoveToCaseWithSkill`, or the character's/bookcase's auto-shelving flag) and follows
  each book like a dropped one: its flight is streamed while it is shown, and "shelved" is sent
  once it rests in its slot. Books still in the bag are no longer streamed as "carried" while the
  spell flies them. A book shelved while hidden in the bag (never shown flying) slides in from the
  caster's hands. A book shown flying goes into its slot from where it is, with no hop and no
  0.3 s wait.
- Trace: also logs the spell calls (`MoveToCaseWithSkill`, `GrabFromSkill`, the book's
  `BezierCurveMove`/`GoToPath`/`ToCenterPoint`/`RotateFromCenter` ends, the bookcase's `Shelve`
  and `ReturnBookToCase`, the character's `AutoShelve` and skill calls), with the auto-shelving
  flags, to check the spell in a two-game test.
- Test: the fake game casts the spell on two books (one shown flying and inserted on arrival, one
  inserted at once and flying hidden); the other player must see both move and end in their slots.
  test.sh waits for both fake games to start before starting the bridges.

## 0.3.25
- Player models: other players can be drawn as a picture that always faces you (billboard), as
  any static mesh, or as before (`3d`, the default). Models are named in config.json `models`
  (pictures go in `Mods/LibrarianMP/models/`); `others_model` picks how you see everyone,
  `player_models` how you see one player, and `model` how you would like to be seen (sent with
  your position). A model that can't be shown falls back to `3d`. Built-in `placeholder` picture.
- A billboard is the engine plane drawn with the 3D-widget material and the PNG loaded at
  runtime; Ctrl+F6 cycles its orientation (0-7) in case it shows turned or mirrored.
- Test: player A asks to be seen as `placeholder`; B must draw A as that billboard.

## 0.3.24
- Groundwork for sending the host's save to joining players: 5 s after the first level loads, the
  mod writes `LibrarianMP-save-discovery.txt` next to the game exe (beside the trace log), a list of the game's save/load functions and
  save classes (also written by Ctrl+F7). Nothing else changes.

## 0.3.23
- A book another player shelves now gets the game's own placement glow on your screen too: yellow
  in its exact slot, faint orange on the right bookcase in the wrong order, none on a wrong
  bookcase. The game decides which (its InsertBook verdict, read off the book); since the mod slides
  the book in itself, the game never ends its own animation for it, so the mod plays the game's
  `Correct` effect when the slide ends, unless the game already played it. `"shelve_glow": false`
  in config.json turns it off.
- Trace: the game's `Correct`, `CorrectEffect` end, `ToggleSameTypeEffect` and the bookcase's
  `ToggleCorrectBookCaseEffect` are logged, with the verdict for each remote shelving.
- Test: the fake game glows a shelved book as the game does; both players must see both glows.

## Tools: local relay 0.2.0 (tools/ghost, mod unchanged)
- Ghost is now opt-in. `ghost_relay.py` without flags is a plain local relay, so only real players
  show up when testing several games; `--ghost` adds Ghost back (`--books`/`--drops` imply it).
  New `start-relay.bat` (no Ghost); `start-ghost.bat` still starts Ghost with books and drops.
- The local relay now works like the real one between real players: the welcome lists the
  players already in the room, the others get a `join`, and every message except pings is
  forwarded (it used to forward only poses and books).

## 0.3.22
- Fix: a book another player shelved could look stuck just short of the shelf. The game swapped
  it for its floor copy mid-slide (crosshair), and resting it afterwards didn't move that copy,
  because the game only moves it when the book is shown. The book is now shown again at once if
  the game swaps it during the slide, and shown before it is rested in the slot.
- Test: the fake game's SetSimulate(false) leaves the floor copy alone when the book is already
  drawn as its copy, as the game does; the check after a remote shelving includes the copy.

## 0.3.21
- Fix (0.3.18): a book another player shelved could end up in the middle of the map. Restarting
  the game's shelving timeline for a book not grabbed here flies it to the map origin (its start
  and end are set up by the grab). The mod no longer restarts it: if the book hasn't moved after
  0.3 s it slides it into the slot itself, and in any case it checks after 0.8 s that the book
  rests in its slot, moving it there if not.

## 0.3.20
- Fix: with tracing on from the start (0.3.19), both games crashed as the level loaded. The trace
  looked up the floor-copy manager before it existed and called into the missing object, which
  crashes the game even inside pcall. That lookup is now checked, and the mod hooks the game's
  book functions (trace and its own) only 3 s after a level loads.

## 0.3.19
- Tracing starts by itself when a file `Mods/LibrarianMP/trace-on.txt` exists (as with
  `"trace": true` in config.json); delete the file to stop. Past 5 MB the trace log is moved to
  `LibrarianMP-trace.log.old` and a fresh one started.

## 0.3.18
- A book another player shelves no longer stays in mid-air where they held it. A trace showed
  the game's shelving call ran here (InsertBook, then MoveToBookCase) but its animation timeline
  never moved the book, so the slot counted as filled while the book hung in the air (and it
  could not be put back there). Now the mod makes sure the book ticks before shelving it, restarts
  the game's timeline if the book hasn't moved after 0.3 s, and as a last resort animates it into
  the slot itself after 0.7 s (the game's own takes about 0.5 s) (to the slot position the game's MoveToBookCase was given), then
  rests it there as the game does. When the game's own animation runs, it is left alone.
- Trace: book state also shows whether the book ticks and whether its shelving timeline plays.

## 0.3.17
- Trace (Ctrl+F9) also logs the game's shelving calls (bookcase InsertBook, BookDetached,
  SetPlacingBookInfo, BookDonePlace_Event, BackToCorrectPlace; book MoveToBookCase and the end
  of its shelving animation), to find why a book another player shelves can stay in mid-air.
- No "carry" frames for 2 s after a book is shelved, so its shelving animation is never sent as
  if it were still in hand.

## 0.3.16
- A book another player carries is shown exactly where it is in their hands: the holder's mod
  streams its position and rotation while it moves (new book state `carry`, ignored by the
  relay and hub like any other field). Before, it was placed by a guess in front of the avatar,
  about 40 units off, so a throw hopped from the guessed spot to the real one.
- A throw continues the carried path on the same clock, so the book leaves the hand smoothly.
- Test: the fake game shows a picked-up book in front of the player and leaves it out of the
  crosshair swap, as the real game does.

## 0.3.15
- No more frozen twin of a book another player throws or carries. The game swaps the book nearest
  your crosshair for its floor copy on its own; on a book in flight that left the copy hanging in
  mid-air for a few frames while the real book flew on (seen in a two-game trace). The mod now
  hooks the game's SetActorVisible and shows such a book again at once.
- No more small hop when a thrown book lands: when the replayed flight already ended on the
  thrower's final spot, `snap` just leaves it at rest there and `physics` settles it from 1 unit
  up instead of lifting it 8 units first.

## 0.3.14
- A book another player throws no longer spins wildly between frames. Its rotation was blended
  angle by angle, and when a tumbling book's pitch passed 90 degrees the game flips yaw and roll
  by 180, so the blend swung it half a turn and back. Rotations are now blended as quaternions.

## 0.3.13
- The bridge keeps its own version, bumped only when the bridge itself changes (its code is
  unchanged since 0.3.1). The mod now launches `LibrarianMP-Bridge-0.3.10.exe`, so mod-only
  updates no longer ship a new exe for Windows Smart App Control to block (it blocked 0.3.11 and
  0.3.12).

## 0.3.12
- `landing` option in config.json for another player's thrown book. `snap` (default): it settles
  under the game's physics, then is moved to exactly where it rests for the thrower, so both
  players end with the same position. `physics` (0.3.11): it stays where your own physics
  settled it, which can differ by a little if that spot differs between the two games.

## 0.3.11
- A book another player throws finishes its landing under the game's own physics, as a book you
  drop does: from just above the spot where it came to rest for the thrower, it settles on top of
  whatever lies there in your game (other books included) instead of clipping into it. The game
  puts it to rest itself once it stops; the mod does after 6 s if the game has not. (Physics
  bounced in place in 0.3.7 only because the book's floor copy was back under it.)

## 0.3.10
- Fix a book another player picks up flickering in their hands and vanishing while its floor
  copy stays on the ground. The trace of the game's own calls showed `SetSimulate(false)` puts a
  book to rest (it calls `SetActorVisible(false)`, which brings the floor copy back), and that the
  game picks a book up with `SetSimulate(false)` then `SetActorVisible(true)`. The mod did it the
  other way round. It now uses the game's order, keeps a book it moves shown every tick (the game
  swaps still books near the crosshair back to their floor copy on its own), and lands a thrown
  book with `SetSimulate(false)`, as the game does when a book stops.
- Tests: the simulated game swaps still books back to their floor copy on its own, like the game.

## 0.3.9
- A book another player throws now comes to rest the game's way when it lands: posed, physics
  off, and handed to its floor copy with the book's own `SetActorVisible(false)`. With physics on
  (0.3.7) the mesh kept bouncing in place (trace: z 216 to 224 forever), so the game never turned
  it back into a floor copy, and stepping on it launched it.
- Trace: also logs the game's own calls on books (`SetActorVisible`, `SetSimulate`, `GrabFromPlayer`,
  `HoldCancel`, `AddImpulse`, ...) and on the floor-copy manager (`UpdateInstance`, `UpdateWPO`),
  with their arguments.

## 0.3.8
- Book trace for debugging: Ctrl+F9 starts/stops `LibrarianMP-trace.log` next to the game exe
  (or `"trace": true` in config.json); Ctrl+F10 writes a MARK line. It logs every book message
  in and out and, 10 times a second, each involved book's actor and mesh position, hidden,
  on-ground, physics and attachment state.

## 0.3.7
- Fix a second, intangible copy of a book staying on the floor while another player carries it,
  and thrown books shooting off when touched: books lying still are drawn by the game as a floor
  copy (BP_HISM_Manager instances), and the book actor is shown only while it moves. Books another
  player handles now go through the book's own `SetActorVisible` and `SetSimulate` (as the game
  does), which hide the floor copy while we move the book and hand it back to the game's physics
  when it lands; the raw mesh calls remain only as a fallback.

## 0.3.6
- Fix books another player threw hovering where they landed, and passing through you: a landed
  book now always becomes a normal loose book again (collision on, physics on), so it settles on
  your floor and can be bumped and picked up. Same for a book whose flight never finished and for
  books a player was carrying when they left or the connection dropped (they fall where they are).

## 0.3.5
- A book another player picks up is shown carried in front of them, at hand height, instead of
  vanishing (`show_carried`). A book they picked up before it goes into their bag, out of sight.
  If they leave while carrying it, it drops where they stood.
- tools/ghost: Ghost throws the book toward you, landing on the floor two thirds of the way to
  you, instead of back onto the exact spot you left it.

## 0.3.4
- Fix dropped books reported (and shown to others) floating at hand height: physics moves only a
  dropped book's mesh (`SM_Book_1`), the actor stays where it left your hand. Book positions are
  now read from and written to the mesh, so the live fall streams the real fall and the landing
  spot is the real one.
- Never send or apply a book position at the world origin (the game briefly reports one while it
  moves a book); an old client's origin report is ignored.
- A book that lands on another player's screen gets its physics back once it rests there, like
  any other loose book.
- Tests: the simulated book now has a separate actor and physics mesh, as in the game.
- tools/ghost: no toss toward an origin landing spot.

## 0.3.3
- Fix books freezing in mid-air when your own book messages come back to you (two bridges attached
  to the same game, e.g. the exe and tools/ghost py_bridge.py): while your dropped book is still
  falling, "fly"/"placed" messages for it are ignored, and book messages carrying your own player
  id are ignored.
- tools/ghost/py_bridge.py refuses to start when the mod's own bridge exe is running.

## 0.3.2
- Dropped and thrown books fall live: while a book you let go of is moving, its position and
  rotation are streamed at the pose rate (15/s, `"st": "fly"` book messages) and the other players
  see it fly and land, then settle at the final pose as before. A book shelved straight from the
  bag sends no fall. `live_drops` turns it off. No relay or bridge protocol change: they forward
  the new fields as they are.
- Smooth remote movement: other players (and falling books) are shown 0.15 s in the past
  (`interp_delay`) and interpolated between the two received samples around that moment, timed by
  the sender's clock (`ts` in pose messages), instead of chasing the latest position. Network and
  file-IPC jitter no longer shows; peers on older versions are timed by arrival.
- Tests: the game simulation also throws a book (the other side must see at least 10 heights of
  the fall and the exact rest pose) and checks the avatar moves evenly frame to frame.
- tools/ghost: `--drops` (on in start-ghost.bat): Ghost picks up a book you put down and throws it
  back toward you, streamed live; Ghost's poses carry `ts`.

## 0.3.1
- Fix a frozen duplicate avatar after a world reload: the old avatar and name tag are destroyed
  before the new ones spawn (the world key also changes when the pawn is replaced in the same world).
- Stand-in body when the pawn has no full-body mesh to copy (first-person game): an engine cylinder
  160 units tall, lowered 10 units because the sent position is the capsule center; cube, then
  sphere if the cylinder is not cooked.
- tools/ghost: local relay with a simulated second player ("Ghost") and a Python stand-in bridge
  for solo testing.

## 0.3.0
- Steam peer-to-peer is the default: friends-only lobby, join a friend who is hosting or host
  yourself, "Join game" from the Steam friends list; the host's bridge runs the room.
- Relay server becomes the automatic fallback (`"mode": "relay"` to force it).

## 0.2.1
- Name defaults to the Windows user name; install zip with UE4SS and an uninstaller.

## 0.2.0
- Real shelving: other players' books are shelved with the bookcase's `InsertBook` and taken off
  with `BookDetached`, so progress counts for everyone.
- Bridge: list of relay servers tried in order; IPv4 retry; versioned exe name (a running game
  keeps the old one locked).

## 0.1.0
- Avatars with name tags, book pick-up/put-down sync, file IPC bridge, relay server.
