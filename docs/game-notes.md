# How the game's books and bookcases behave

Our own notes, written from a one-time study of the game's Blueprints (December 2026, game build
5.5.3-39772772). They describe behaviour only. The decompiled Blueprints themselves are the
developer's code and stay out of this repo. `docs/game-classes.txt` lists the classes and functions.

## Books (BP_GrabbingBook, parent BP_GrabbingItem)

- **Floor copy.** A book lying still is drawn as an instance in BP_HISM_Manager, with the book
  actor hidden. `SetActorVisible(true)` shows the actor and hides its instance at once.
  `SetActorVisible(false)` places the instance at the actor's transform and hides the actor 0.2 s
  later.
- **AttachedActor** is the bookcase holding the book:
  - Set by `MoveToBookCase` (only when the local player owns the book; see below), by
    `MoveToCaseWithSkill` (spells) and by the bookcase's `SetPlacingBookInfo` (save load).
  - Cleared by `DetachActor`, which also calls the bookcase's `BookDetached`, but only when the
    book is attached to that bookcase.
- **OwningCharacter** is the local player carrying it. It is set by the grab and cleared on drop
  (`HoldCancel`, `Cancel`) and by `MoveToBookCase`.
- **`CanBeGrab`** is true only when the book has neither an AttachedActor nor an OwningCharacter.
- **`MoveToBookCase(target, case)`** does nothing at all when the local player doesn't own the
  book. Otherwise it records AttachedActor and plays the `ToBookCase` timeline. When the timeline
  ends, the book stops ticking and plays the placement glow if `NeedPlayCorrectEffect` is set; the
  floor copy appears when the glow ends, or at once when there is no glow.
- **`SetSimulate(on)`:**
  - With `on`: physics starts. After 3 s the book checks its speed every second, and puts itself to
    rest once it has been still for two checks or has moved for more than 10.
  - With `off` on an attached book: physics stops and the book records its transform. Nothing else.
  - With `off` on a loose book: the actor moves to the mesh and the mesh is re-attached. Then the
    game projects the book onto the navigation mesh. If that works, the book turns into its floor
    copy (unless its same-type highlight is on). If not, the book is moved to its **SpawnTransform**
    and the notice "The book went past the boundaries of the map, thus returned to its original
    position." appears. A top shelf is too far above the floor for the projection.
- **Grab** (`Interact`): `SetSimulate(false)` first, then the actor is shown, `DetachActor`, and
  `PickUpGameItem` into the player's bag. The book's place in the hand stack is its index in the
  bag times `Height`.
- **`ToggleSameTypeEffect(off)`** on a loose, unowned book calls `SetActorVisible(IsSimulating)`,
  so a resting book becomes its floor copy.

## Bookcases (BP_BookCase; the 4x5, 4x16 and 6x16 versions only set the layout)

- **`InsertBook(idx, book)`**, in this order:
  1. Calls the book's `MoveToBookCase` with the slot's transform. This does nothing for another
     player's book, so that book stays unattached.
  2. Puts the book in `PlacingBookInfo[idx]`.
  3. Drops the book from the **local player's** bag (`DropGameItem`).
  4. Raises the counters: `GameManager.BookInserted`, and `RowFinished` when the row is complete.
  5. Gives the book its verdict (`Correct`).

  So a remote shelving counts, but the mod must attach the book itself.
- **`BookDetached(book)`** lowers the counters (`BookTaken`, and `RowUnfinished` if the row was
  done) and empties the book's slot. It does not clear the book's AttachedActor.
- **`SetPlacingBookInfo(idx, book)`** ignores anything that isn't a book (nil included). It fills
  the slot, attaches the book, snaps it to the slot and checks whether the row is finished.
- **`ReturnBookToCase(idx, book, pop)`** is the spell path, and it works for any book, whoever owns
  it:
  1. It calls `MoveToCaseWithSkill` (attaches the book, shows it, starts a Bezier flight with the
     magic trail).
  2. It sets `MovingIndex`.
  3. It gives the verdict (`Correct`).
  4. It binds the book's `BookDonePlace`.

  When the flight ends, the book broadcasts `BookDonePlace` (only if `NeedPlayCorrectEffect`, which
  `Correct` sets). The bookcase's handler then fills `PlacingBookInfo[MovingIndex]`, calls
  `BookInserted` and checks the row, and the glow plays. With `pop`, the book is put in place at
  once, hidden, and never broadcasts, so the slot stays empty.
- **`MoveToCaseWithSkill(target, case, offset, pop)`** names its target only by transform. The
  mod matches it against the bookcase's `SpawnPoints` to find the slot (0.3.58).

## What this means for the mod

- To apply another player's shelving, set the book's `OwningCharacter` to the local pawn just
  before `InsertBook` (0.3.57). `MoveToBookCase` then does the whole shelving as for the player's
  own book: slide, attachment, glow and floor copy. (0.3.56 set `AttachedActor` itself and slid the
  book by hand.) Before 0.3.56 the book was left unattached. Without it:
  - Putting the book to rest on a high shelf sent it back to its spawn point.
  - Grabbing it later skipped `BookDetached`, so the slot kept the book and the counters didn't go
    down.
- Call `SetSimulate(false)` only on a book that is falling. On a loose book at rest it is useless,
  and off the floor it sends the book back to its spawn point.
- To apply another player's throw: put the book at the thrower's start pose, call `SetSimulate(true)`
  (the game's own rest checks follow), then set the mesh's `SetPhysicsLinearVelocity` and
  `SetPhysicsAngularVelocityInDegrees` to the thrower's (read with `GetPhysicsLinearVelocity` and
  `GetPhysicsAngularVelocityInDegrees` just after release) (0.3.59).
- To apply another player's spell, call `ReturnBookToCase(idx, book, false)` on the bookcase. The
  slot fills when the book arrives, so the caster's later "shelved" is ignored while that flight
  is under way (0.3.58).
- `BookDetached` shows the bookcase's slot preview (`PreviewBookLocation`). Only `Interact` and
  `EndLooking` hide it again. After applying another player's detach, call `EndLooking` unless the
  local player is aiming at that bookcase (`LookingIdx >= 0`).
- When another player shelves a book that is also in your hands, `InsertBook` takes it out of your
  bag but leaves it drawn in your hands, which leaves a gap in the stack. Two players holding the
  same book is the plan's "Conflicts" item.

## M0 findings (2026-12-09)

Verified:
- `InteractObjectBase` has `UniqueIDName` (docs/game-classes.txt). `ItemInfo.AssetIdx` is a book
  kind, not a per-copy id: `GameManager:GetAllBookActorWithIndex(AssetIdx)` returns several actors.
  The mod's `book_key` is `AssetIdx|Chapter`.
- Remote shelving through `InsertBook` raises `BookInserted` / `RowFinished` (see Bookcases).
- Saves: `%LOCALAPPDATA%\Librarian\Saved\SaveGames\Map%02d\Save%02d` or `AutoSave%02d`, each with
  `GameData.sav` and `SlotData.sav`; save classes `LibrarianSaveGame`, `SkillSaveData`.
- Reconnect: the bridge hub keys players by link address and drops one after 20 s of silence.
  Only a relay restart is survived (90 s grace). There is no player-level reconnect by `pid`.

Hypotheses (unverified):
- `UniqueIDName` is probably empty or auto-named on runtime-spawned books.
- Actor names (`BP_GrabbingBook_C_123`) are spawn-order names, not stable across saves.
- `GameManager.InsertBookNumToSave` suggests the inserted count is saved; the other counters are unknown.

From the CXX header dump (signatures only; triggers are not in the headers):
- `ULibrarianSaveGame`: `GameplayData` (bag, containers, level, player transform), `GameProgressData`
  (counters, play time, tutorial state), `BookCaseSaveData` and `BookSaveData` (TMaps keyed by FName,
  probably `UniqueIDName`: hypothesis), `FurnitureSaveData`, `PlayerExtraData` (unspent skill points,
  `SkillData`, `CollectedItems`, carried books). Slot metadata is in `ULibrarianSlotSaveGame`.
- `GameManager` has no save function. Save and load are on `LibrarianGameInstanceBase`:
  `SaveGameData(slot, isAutoSave)`, `LoadGameData(level, slot, isAutoSave)`, `GameSaveData` (the live
  save object), `StartNewGame` (a bool property), `NextLoadSlotInfo`. What calls the autosave is
  unknown (hypothesis: HUD or player-info autosave path).
- `UniqueIDName` (FName) is inherited by books (`BP_GrabbingBook` > `BP_GrabbingItem` >
  `GrabbingItemBase` > `InteractObjectBase`). Other book props: `ItemInfo` (`AssetIdx`, `Chapter`,
  appearance), `ItemIdx`. Whether it is set per copy is unknown.
- There is no class for unlocks or discoveries. The persisted candidates are
  `PlayerExtraData.CollectedItems`, `SkillData`, `LeftUpgradeNum` and `TutorialShownState`.

Manual pass results (two games, 2026-12-09):
- VERIFIED book identity: all 3,072 books on both games log a 32-hex-digit `UniqueIDName` (a GUID),
  unique per book and identical on both machines for every book. The `AssetIdx|Chapter` key is also
  unique across the 3,072 (no `copy#2`). The actor-name suffix is NOT stable: the two games number
  the same books in opposite orders (6144 to 9215 on one, 9215 to 6144 on the other), and some
  suffixes are 2147xxxxxx. Never use the actor name as an id. Use `UniqueIDName` for the M2 ledger.
  (Whether the game keeps the same GUIDs across a New Game or another save is untested.)
- VERIFIED counters: a remote shelving and un-shelving moves the inserted-book and row counters
  on both games equally, with the correct good/bad glow; row completion and un-completion match.
- VERIFIED reconnect: after a relay restart both games are back with no visible gap. A joiner who
  quits shows as gone to the host only when it reopens (the hub waits for its 20 s timeout, and a
  returning player may be seen as a duplicate session): no reconnect by `pid` yet (M6).
- VERIFIED New Game from the main menu: the game loads the previous save first; the mod's UI
  disappears and returns after about 5 s, then a joiner can join. Return to Title keeps the
  connection but hides the UI.
- Autosave works; its trigger was not identified.

Still open: what the New Game path resets, the autosave trigger, where unlocks and discoveries are
stored (no class for them; see the candidates above).
