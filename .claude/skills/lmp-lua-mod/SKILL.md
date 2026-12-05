---
name: lmp-lua-mod
description: Rules for LibrarianMP's Lua mod (mod/LibrarianMP/Scripts): game-thread and UE4SS safety, books and bookcases, perf marks, config migration, dev_mode and host/client roles. Use before changing or reviewing any Lua in the mod.
---

# LibrarianMP Lua mod

Things learned the hard way. When a plan step changes one of these, update this file in the same commit.
To look up a game class or function, use the lmp-game-api skill; for how a game Blueprint behaves, the dump-researcher agent.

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

