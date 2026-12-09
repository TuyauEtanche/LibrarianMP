---
name: lmp-ui
description: Rules for LibrarianMP's UI pak and the Lua screens built on it (ui/, ui.lua, docs/ui-kit.md): LMP_Tick and LMP_Event, the nine generic widgets, PakVersion, how a new pak reaches LogicMods. Use for any menu, panel or other UI work.
---

# LibrarianMP UI pak

Widget details are in docs/ui-kit.md (read only the widgets you use); building the pak is ui/BUILDING.md (TuyauEtanche only). Lua mod rules are in the lmp-lua-mod skill.

## Rules
- The pak's ModActor calls empty custom events that ui.lua catches with `RegisterCustomEvent`:
  `LMP_Ready`, `LMP_Tick` (every frame, title screen and pause included: the tick for menus) and
  `LMP_Event(Uid, Event, Value)`. They run on the game thread. Use one ModActor per world
  (BPModLoaderMod spawns two on the title screen); `ui_watch` spawns it when BPModLoaderMod is absent.
- Build screens in Lua from the nine generic widgets (`ui_create(kind, on)`), never with new
  Blueprint logic. A pak change that Lua depends on bumps `PakVersion` and `PAK_VERSION` together
  (ui/BUILDING.md).
- A mounted pak is locked: the updater's new pak (Mods/LibrarianMP/ui) reaches Content/Paks/LogicMods
  through the restart helpers (relaunch_ps.go `uiCopy`, `FB_RESTART`), or at start when none is there.
- The Multiplayer menu is `menu.lua` (`menu_tick` runs from `ui_tick`; Ctrl+F2 until the main
  menu's button exists). It changes the input mode (mouse up, keyboard to the code field) and
  restores it on close; those calls are `pcall`ed and unverified in the real game, so check them
  first when a menu misbehaves. A join's result reaches it through `S.last_notice`
  (`notify_net`). The `code` sim drives it with fake widgets (`fire` in test/harness.lua).
- Player-count UI (Create's max-players control, status panel, lobby cards, player lists) never
  assumes 4 or a fixed 2 to 8: show `n/max_players` from the effective capacity (plan §9.1), size
  lists from it, label sizes above 4 untested, and say why when a relay ceiling lowers a request.
  The status panel does this today (`capacity_text` in ui.lua, from `S.capacity`; strings in
  STRINGS en/fr): "2/4 players", "(untested size)" above `TESTED_PLAYERS`, and a detail line when the
  relay or the safety limit lowered the request. The Create tab's size control (M5) must use the same
  helper and `valid_max_players`.
- Anything the UI does per frame must be cheap and change widgets only when its text changes
  (`status_tick` compares a signature); a failed build retries after 5 s, never every frame.
- Placing a widget in the viewport: call `SetPositionInViewport` first, then `SetAnchorsInViewport`
  and `SetAlignmentInViewport`. `SetPositionInViewport` resets the anchors to the top-left, so
  calling it last put the status panel above the top of the screen (0.3.65, fixed in 0.3.66).
- The UI calls run inside `pcall`, so a failure leaves nothing in the log. When a widget doesn't
  show, log each call's result and the widget's `IsInViewport`, `GetDesiredSize`,
  `GetAnchorsInViewport` and `GetAlignmentInViewport` for one run (0.3.66 was found that way).

