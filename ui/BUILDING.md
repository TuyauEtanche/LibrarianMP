# Building the UI pak

The UI pak holds the ModActor and nine generic widgets that the mod's Lua builds every screen
from (spec: `docs/ui-kit.md`). It is built in the Unreal editor on Windows. CI can't build it, so
the built files live in `ui/pak/` and every release copies them from there.

Only rebuild when the widgets change. Screens, text and behaviour live in Lua.

## One-time setup

1. **Unreal Engine 5.5** from the Epic Games Launcher: Unreal Engine → Library → **+** next to
   Engine Versions → 5.5.x → Install. The core engine alone is enough (about 9 GB to download). The
   game is on 5.5.3; any 5.5 hotfix builds compatible paks.
2. **Open the project**: double-click `ui/Librarian/Librarian.uproject`. The project must be named
   `Librarian` (the game's name), so the pak's paths match the game's. If it asks to pick an
   engine version, pick 5.5. Visual Studio is not needed: the project is Blueprint-only.

## What is in the project

`Content/Mods/LibrarianMP/` (the folder and the pak must both be called `LibrarianMP`, or
BPModLoaderMod won't load it):

| Asset | What |
| --- | --- |
| `ModActor` | Blueprint Actor. `PakVersion` (Integer), `Kinds` (array of `WBP_LMPBase` classes, in the order of `docs/ui-kit.md`), function `LMP_Create(Kind, Uid) -> Widget`, empty custom events `LMP_Ready` (from BeginPlay), `LMP_Tick(DeltaSeconds)` (from Event Tick) and `LMP_Event(Uid, Event, Value)`. Class Defaults: Tick Even when Paused on. |
| `WBP_LMPBase` | Widget Blueprint, empty designer. `Uid` (Integer), `Mod` (ModActor reference), function `Send(Event, Value)` → validated get of `Mod` → `LMP_Event(Uid, Event, Value)`. |
| `WBP_Panel` … `WBP_Backdrop` | The nine kit widgets, parent class `WBP_LMPBase` (Graph → Class Settings → Parent Class). Named inner widgets have **Is Variable** ticked. |
| `LibrarianMP_Label` | Primary Asset Label: Priority 1, Chunk ID 4500, Cook Rule Always Cook, Label Assets in My Directory and Is Runtime Label ticked. |

Project Settings → Packaging (advanced shown): Use Pak File, Use Io Store, Generate Chunks, Cook
everything in the project content directory and Chunk Hard References Only on; Share Material
Shader Code off. These are saved in `Config/DefaultGame.ini`.

## Changing a widget

1. Edit it. **Compile** (green tick) and **Save**.
2. If Lua must know about the change (a new widget, a new function or event, a renamed inner
   widget): add 1 to `PakVersion` in the ModActor's defaults, and change `PAK_VERSION` in
   `mod/LibrarianMP/Scripts/ui.lua` to the same number. A new widget kind also goes at the end of
   `Kinds`, `UI_KIND` and `UI_CLASS` (ui.lua) and the table in `docs/ui-kit.md`.

## Building

1. Toolbar → **Platforms → Windows → Binary Configuration → Shipping**.
2. **Platforms → Windows → Package Project**, into a folder outside the repo (for example
   `D:\Modding\LibrarianUI\Build`). Delete the old build folder first. If it warns that the Windows
   SDK is not set up, click **Continue**.
3. In `<build>\Windows\Librarian\Content\Paks\`, take the three `pakchunk4500-Windows` files
   (`.pak`, `.utoc`, `.ucas`). If there is no `pakchunk4500`, open the label, change nothing, save
   it and package again (Tools → Audit → Asset Audit with platform **Editor** → Add Chunks should
   list `Chunk_4500`).
4. Rename them `LibrarianMP.pak`, `LibrarianMP.utoc`, `LibrarianMP.ucas` and put them in `ui/pak/`.
   Commit the project's changed `.uasset` files with them.

## Testing

1. With the game closed, copy the three files into the game's `Librarian\Content\Paks\LogicMods\`.
2. Start the game. `UE4SS.log` (in `Librarian\Binaries\Win64`) should show
   `[BPModLoaderMod] Loading mod: LibrarianMP` and `Actor: ModActor_C ...Intro...` (title screen),
   then `[LibrarianMP] UI pak ready (version N)`.
3. Test on Windows and under Proton.

## How the pak reaches players

- The install zip puts it in `Content/Paks/LogicMods/`, and a copy in `Mods/LibrarianMP/ui/`.
- The mod's zip (the updater's) carries it in `Mods/LibrarianMP/ui/`. The game mounts paks only at
  start and keeps them locked, so the new pak is copied into `LogicMods` by the restart helper
  after an update (`bridge/relaunch_ps.go`, the fallback updater's `fallback-restart.ps1`), once
  the game has closed. If `LogicMods` has no pak yet, the mod copies it at start (it shows up from
  the next start).
- Without BPModLoaderMod, the mod spawns the ModActor itself (`ui_watch` in ui.lua).
