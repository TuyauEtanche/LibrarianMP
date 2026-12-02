LibrarianMP 0.3.0 - online co-op for Librarian: Tidy Up the Arcane Library!
=============================================================================

INSTALL
1. In Steam: right-click the game > Manage > Browse local files.
   That opens the game folder (the one with Librarian.exe).
2. Extract everything from this zip into that folder. Say yes if Windows asks
   to merge folders.
3. Get the host's save file and put it in:
      %LOCALAPPDATA%\Librarian\Saved\SaveGames\
   (paste that path into the File Explorer address bar). Back up your own
   saves first. Everyone must play from the same save.
4. Start Steam, then start the game as usual and load that save.

PLAYING TOGETHER
The mod uses Steam to connect you with your Steam friends: no server, no
addresses. The first player in becomes the host; friends who start the game
afterwards join the host automatically (or use "Join game" on the host in
your Steam friends list). The session lasts while the host is playing.
If Steam can't be used, the mod falls back to the relay server in config.json.

Your name above your head is your Steam name. To change it, open
   Librarian\Binaries\Win64\Mods\LibrarianMP\config.json
in Notepad and put your name between the quotes after "name".

If Windows Defender or SmartScreen asks about LibrarianMP-Bridge or
dwmapi.dll, allow it: the bridge is the mod's network connection, and
dwmapi.dll is UE4SS, the mod loader.

WHAT IT DOES
- You see the other players as avatars with name tags.
- A book someone picks up disappears from everyone's library; when they shelve
  it, it is shelved in everyone's game and counts toward everyone's progress.
- Ctrl+F5 connects you to the other players (nothing is connected until you press it, in a level).
- Ctrl+F8 writes the connection status to Librarian\Binaries\Win64\UE4SS.log.

UNINSTALL
Close the game and double-click "Uninstall LibrarianMP.bat" in the game folder.
It removes the mod (and the UE4SS loader, unless you have other UE4SS mods).
Your saves are never touched. Steam > Verify integrity of game files also
works as a last resort for the game's own files.
