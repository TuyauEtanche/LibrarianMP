LibrarianMP 0.3.0 - online co-op for Librarian: Tidy Up the Arcane Library!
=============================================================================

INSTALL
1. In Steam: right-click the game > Manage > Browse local files.
   That opens the game folder (the one with Librarian.exe).
2. Extract everything from this zip into that folder. Say yes if Windows asks
   to merge folders.
3. Start Steam, then start the game as usual.

PLAYING TOGETHER
Load a level and your library is open to your friends: Steam friends and
players on the same relay can join it. To join a friend instead, load any
level and press Ctrl+F3 (a friend's game first, else an open game on the
relay; if you already have players, press it twice). You then play in your
friend's library: your own saves are backed up first
(Mods\LibrarianMP\save-backups) and are never changed. Accepting a friend's
Steam invite also joins their game. The session lasts while the host plays.
Traffic goes over Steam when it works and through the relay otherwise (it
switches by itself without losing anything).

Your name above your head is your Steam name. To change it, open
   Librarian\Binaries\Win64\Mods\LibrarianMP\config.json
in Notepad and put your name between the quotes after "name".

If Windows Defender or Smart App Control asks about LibrarianMP-Net (a .dll)
or dwmapi.dll, allow it: LibrarianMP-Net is the mod's network connection, and
dwmapi.dll is UE4SS, the mod loader.

WHAT IT DOES
- You see the other players as avatars with name tags.
- A book someone picks up disappears from everyone's library; when they shelve
  it, it is shelved in everyone's game and counts toward everyone's progress.
- When a newer version is offered in game, Ctrl+F11 installs it and
  Ctrl+F11 again restarts the game with it.

UNINSTALL
Close the game and double-click "Uninstall LibrarianMP.bat" in the game folder.
It removes the mod (and the UE4SS loader, unless you have other UE4SS mods).
Your saves are never touched. Steam > Verify integrity of game files also
works as a last resort for the game's own files.
