# M0 two-game manual pass

Setup: both games on the same build of the mod, `dev_mode: true` in each `config.json`, relay
running, A hosts, B joins. Logs: `UE4SS.log` on each machine. Record under each step: PASS / FAIL
and what you saw. Remove `dev_mode` afterwards.

1. **Join.** A hosts, B joins. Expect B's status panel to show both players. Observed: ____
2. **UniqueIDName.** On A, grab a book; on B, watch the same book. Then in `UE4SS.log` on both,
   search `uid-diag`. Expect one line per book actor with `uid=` a name, `NAME_None`, `empty` or
   `unreadable`. Record: how many lines, what the uids look like (path-like, numbered, None?),
   whether two copies of one book (`copy#2`) have different uids, and whether A and B print the
   same uid for the same book. Observed: ____
3. **Book key duplicates.** From step 2: any `copy#2` or higher lines? Expect none if
   `AssetIdx|Chapter` is unique. Observed: ____
4. **Remote shelving counters.** A shelves a book on a bookcase. Compare the inserted-book count
   and row progress in the HUD or save menu on A and B. Expect equal. Observed: ____
5. **Remote un-shelving.** A takes that book back off. Expect the counts to drop on both and
   still match. Observed: ____
6. **Row completion.** Complete a row on A (or a nearly full row). Expect both games to show the row
   finished and the row count equal. Observed: ____
7. **Player-level reconnect.** B quits the game, then rejoins the same room. Expect B back with
   the library state replayed; note whether A sees one B or a stale duplicate, and the time it took.
   Expect no pid-level reconnect (known: not built). Observed: ____
8. **Relay restart.** Restart the relay while both play. Expect both back within 90 s. Observed: ____
9. **New Game.** On a spare save, start a New Game on A with B not connected. Note what the game
   shows and whether any `.sav` files under `%LOCALAPPDATA%\Librarian\Saved\SaveGames` change
   (timestamps). Observed: ____
10. **Autosave.** Play a few minutes on A; note when `AutoSave*` files change (after what action
    or how long). Observed: ____

Send the two `UE4SS.log` files (or the `uid-diag` lines) and these notes; they go into
`docs/game-notes.md`.
