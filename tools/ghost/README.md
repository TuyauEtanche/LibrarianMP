# Ghost: solo testing tools

For testing LibrarianMP on one PC: one game with a simulated second player, or several games through
a local relay. Needs Python 3 on Windows (for Ghost). These are development tools, not part of the
install zip.

- **start-relay.bat**: the real relay server (`relay.exe`, from the same release) on this PC only,
  with the password `ghost`. Run it first. (Two games on one PC can use it without Ghost too.)
- **ghost.py** / **start-ghost.bat**: Ghost, a simulated player. It looks for an open game in the
  relay's lobby list, joins it the way a friend would, and walks in a circle around you. With
  `--books` it borrows each book you shelve for a few seconds and puts it back in the same slot; with
  `--drops` it picks up each book you put down (not on a shelf) and throws it back toward you,
  streamed live so you can watch it fall. `start-ghost.bat` runs it with both.
  By hand: `python ghost.py [--server 127.0.0.1:7777] [--password ghost] [--books] [--drops]`.

Point the mod at the local relay in `config.json`: `"dev_mode": true`, `"mode": "relay"` (no Steam;
leave it out to use Steam too), `"servers": [{ "server": "127.0.0.1:7777", "tls": false }]`,
`"password": "ghost"`. Start the relay, then the game, load a level, then Ghost: the game opens
its session a few seconds after the level loads (when it finds no game to join) and Ghost joins it.
Ghost reaches the game through the relay only.
