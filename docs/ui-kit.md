# UI pak: widget kit spec

The UI pak (plan step 5) holds as little as possible. Lua builds every screen out of a few
generic widgets, places them, fills in the text and reacts to events. Changing a screen is a Lua
change; the pak changes only when a new kind of widget is needed.

Everything lives in `Content/Mods/LibrarianMP` of the Unreal project `Librarian` (UE 5.5).

## What Lua can already do without the pak's help

UE4SS calls native functions on any widget, so the pak needs no wrapper functions for them:
`AddToViewport`, `RemoveFromParent`, `SetPositionInViewport`, `SetAlignmentInViewport`,
`SetVisibility`, `SetKeyboardFocus`, `IsHovered`, `PanelWidget:AddChild`, `ClearChildren`,
`TextBlock:SetText(FText(...))`, `SetColorAndOpacity`, `ProgressBar:SetPercent`,
`EditableTextBox:SetText/GetText/SetIsPassword/SetHintText`, `CheckBox:SetIsChecked`,
`Image:SetColorAndOpacity`, and `WidgetBlueprintLibrary` input-mode functions.

What Lua cannot do safely is create widgets (lmp-lua-mod skill: copying the game's widgets crashed), get
a game-thread tick outside a level, or receive widget events. That is the pak's whole job.

## ModActor (`ModActor`, parent Actor)

| Member | Kind | Purpose |
| --- | --- | --- |
| `PakVersion` | Integer variable, default 1 | Lua refuses a pak with an unexpected version. Bump on any change Lua depends on. |
| `Kinds` | Array of `WBP_LMPBase` class references | The widget classes, in the order of the table below. Lua passes the index. |
| `LMP_Create(Kind: Integer, Uid: Integer) -> Widget: WBP_LMPBase` | Function | `Create Widget` (class `Kinds[Kind]`, owning player = player controller 0), sets the widget's `Uid` and `Mod` (self), returns it. Lua then adds it to the viewport or to a parent's `Box`. |
| `LMP_Ready()` | Custom event, empty | Called from `BeginPlay`. Lua hooks it to learn that the pak is loaded and where the ModActor is. |
| `LMP_Tick(DeltaSeconds: Float)` | Custom event, empty | Called from `Event Tick`. The game-thread tick for the main menu and pause screens. |
| `LMP_Event(Uid: Integer, Event: String, Value: String)` | Custom event, empty | Every widget event ends here. Lua hooks `/Game/Mods/LibrarianMP/ModActor.ModActor_C:LMP_Event`. |

Class Defaults: Start with Tick Enabled on, **Tick Even When Paused on** (the pause panel).

## Base widget (`WBP_LMPBase`, parent UserWidget, empty designer)

- Variables `Uid` (Integer) and `Mod` (`ModActor` object reference).
- Function `Send(Event: String, Value: String)`: if `Mod` is valid, call `Mod.LMP_Event(Uid, Event, Value)`.

Every widget below has `WBP_LMPBase` as its parent class (Class Settings → Parent Class).

## Widgets

Index = position in `Kinds`. Named inner widgets must have **Is Variable** ticked so Lua can reach
them. Keyboard and controller focus: buttons, fields and checkboxes are focusable (the default);
nothing else is.

| # | Name | Designer tree | Events (`Send`) |
| --- | --- | --- | --- |
| 0 | `WBP_Panel` | `Border` "Bg" (brush colour black, alpha 0.75, padding 8) > `ScrollBox` "Scroll" > `VerticalBox` "Box" | none |
| 1 | `WBP_Row` | `HorizontalBox` "Box" | none |
| 2 | `WBP_Text` | `TextBlock` "Label" (font size 16, auto wrap on) | none |
| 3 | `WBP_Button` | `Button` "Btn" > `HorizontalBox` "Box" > `TextBlock` "Label" (size 16) | On Clicked: `click`, "" |
| 4 | `WBP_Field` | `EditableTextBox` "Input" (min width 240) | On Text Changed: `change`, text; On Text Committed: `commit`, text |
| 5 | `WBP_Check` | `CheckBox` "Check" > `TextBlock` "Label" (size 16) | On Check State Changed: `toggle`, "true"/"false" |
| 6 | `WBP_Bar` | `ProgressBar` "Bar" (height 16) | none |
| 7 | `WBP_Image` | `Image` "Img" (16 × 16, white; Lua sets the size and texture) | none |
| 8 | `WBP_Backdrop` | `Overlay` > `BackgroundBlur` "Blur" (strength 8, fill) > `Image` "Tint" (black, alpha 0.5, fill: the blur's content) | none |

The plan's widget list is built from these in Lua:

| Plan widget | Built as |
| --- | --- |
| Window | Panel with a Text title as its first child |
| List row | Button with Texts (one per column) added to its `Box`, `Label` hidden |
| Button, text field, toggle, progress bar | Button, Field, Check, Bar |
| −/+ stepper | Row: Button "−", Text, Button "+" |
| Status light | Row: Image (coloured dot), Text icon and words (never colour alone) |
| Tab bar (Q / E) | Row of Buttons; Lua highlights the current one and handles Q / E, LB / RB |
| Sortable column headers | Row of Buttons above the list; Lua sorts |
| Code field `XXX-XXX` | Field; Lua filters characters and adds the dash on `change` |
| ◀ value ▶ setting row | Row: Text name, Button ◀, Text value, Button ▶ |
| Key-hint bar | Row of Texts (and Images for controller icons) |
| Room card | Panel: Image, then Texts |
| Blurred backdrop | Backdrop added to the viewport first, full screen |
| Notification | Panel with a Text, placed and timed by Lua |
| Confirm dialog | Panel: Text, then a Row of Buttons; focus on the safe choice |

## Lua side (`mod/LibrarianMP/Scripts/ui.lua`)

- `RegisterCustomEvent` on `LMP_Ready`, `LMP_Tick` and `LMP_Event` (by name, before the pak's
  class loads). One ModActor per world is used; BPModLoaderMod spawns two on the title screen and
  the second is ignored. Without BPModLoaderMod, `ui_watch` spawns it after 8 s without a tick.
- `PakVersion` must equal `PAK_VERSION`; otherwise the UI stays off and the player is told to
  restart (an update's new pak is installed by the restart helper).
- `ui_create(kind, on)` makes a widget; `on(event, value)` gets its events (`uid -> handler`).
  `LMP_Create`'s widget is a Blueprint output: ui.lua takes it as the call's result, from the out
  table, or by searching the class for its `Uid`, and logs which once.
- Every widget reference is dropped when the ModActor changes (a new world).
- Text goes through `tr()` (`STRINGS`, English and French; config `language`).

Build and rebuild steps: `ui/BUILDING.md`.
