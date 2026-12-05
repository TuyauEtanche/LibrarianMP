# UE4SS bundled with LibrarianMP

`dwmapi.dll` and `UE4SS.dll` here go into `LibrarianMP-<version>-Install-with-UE4SS.zip`
(`scripts/release-assets.sh`, both release workflows check `SHA256SUMS` first).

- Build: UE4SS experimental, "v3.0.1 Beta #0", Git SHA `0196ef29` (Game__Shipping__Win64, MSVC),
  from https://github.com/UE4SS-RE/RE-UE4SS. MIT licence: `LICENSE`.
- Why this one: Librarian runs on Unreal Engine 5.5, which stable UE4SS 3.0.1 does not support
  (UE 5.5 support is only in the experimental builds). 0.3.54 and earlier bundled stable 3.0.1, and a
  fresh install never loaded the mod: no UE4SS.log, no error. This exact build runs the game and
  the mod (it is the one the Archipelago mod for this game installs), and recognises the engine
  ("Using engine version: 5.5"). Its loader also shows "Failed to load UE4SS.dll" instead of
  failing silently.
- Layout: flat, everything in `Librarian/Binaries/Win64` (this build finds `UE4SS.dll` next to
  `dwmapi.dll`), with `../UE4SS-settings.ini`.
- The bridge DLL embeds Lua 5.4.7 and works on this build's Lua state. Before changing this build,
  check the new one's Lua version matches, and try it in the game.
