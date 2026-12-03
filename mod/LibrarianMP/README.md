# LibrarianMP (mod folder)

This folder goes in `Librarian/Binaries/Win64/Mods/`. It is loaded by UE4SS (enable it with
`LibrarianMP : 1` in `Mods/mods.txt`, or an empty `enabled.txt` in this folder).

- `Scripts/`: the Lua mod (`main.lua` loads the other modules)
- `bridge/`: `LibrarianMP-Net-<version>.dll`, the mod's networking, built by `scripts/build.sh`
- `models/`: pictures for billboard player models (`placeholder.png` is built in)
- `ipc/`: files the mod and the bridge exchange at runtime
- `config.json`: settings (see the repository README)

Logs: `UE4SS.log` next to the game exe (`[LibrarianMP]` lines) and `ipc/bridge.log`.
