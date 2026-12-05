#!/usr/bin/env bash
# Build the files attached to a GitHub release (used by .github/workflows/release.yml).
#
#   scripts/release-assets.sh <out-dir> [<ue4ss-dir>]
#
# Writes into <out-dir>:
#   notes.md                                  release notes: the CHANGELOG.md section of this version
#   LibrarianMP-<ver>-Mod.zip                 Win64/Mods/LibrarianMP (scripts, bridge DLL, UI pak in ui/,
#                                             placeholder config)
#   LibrarianMP-Net-<nver>.dll                the bridge DLL on its own
#   LibrarianMP-Relay-<rver>-linux-amd64      the relay server (Linux and Windows builds)
#   LibrarianMP-Relay-<rver>-windows-amd64.exe
#   LibrarianMP-<ver>-Install-with-UE4SS.zip  the same plus UE4SS (package/ue4ss) and the UI pak in
#                                             Content/Paks/LogicMods, extracted into the game folder
#                                             (only when <ue4ss-dir> is given: a folder holding UE4SS's
#                                             dwmapi.dll, UE4SS.dll and LICENSE)
#   LibrarianMP-Ghost-Tools.zip               tools/ghost (Ghost, and the relay as relay.exe for a local relay)
#   SHA256SUMS.txt                            checksums of the files above (the mod's updater checks
#                                             the Mod.zip against it)
# and prints VERSION=, NET_VERSION=, RELAY_VERSION= lines for the workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:?usage: scripts/release-assets.sh <out-dir> [<ue4ss-dir>]}
UE4SS=${2:-}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)

VERSION=$(sed -n 's/^local VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua)
NVER=$(sed -n 's/^\tNetVersion *= "\([^"]*\)".*/\1/p' bridge/main.go)
RVER=$(sed -n 's/^\tVersion *= "\(.*\)"/\1/p' relay/server.go)
[ -n "$VERSION" ] && [ -n "$NVER" ] && [ -n "$RVER" ] || { echo "could not read the versions" >&2; exit 1; }

# Notes: the "## <version>" section of CHANGELOG.md, without its heading.
awk -v v="## $VERSION" '$0 == v { on = 1; next } on && /^## / { exit } on { print }' CHANGELOG.md \
  | sed -e '/./,$!d' > "$OUT/notes.md"
if [ ! -s "$OUT/notes.md" ]; then
  echo "CHANGELOG.md has no section \"## $VERSION\"" >&2; exit 1
fi
{
  echo
  echo "---"
  echo "Bridge DLL $NVER (\`LibrarianMP-Net-$NVER.dll\`), relay $RVER."
  echo "Install: extract \`LibrarianMP-$VERSION-Install-with-UE4SS.zip\` into the game folder (the one with Librarian.exe), or, if a UE4SS experimental build (UE 5.5 support) is already installed, \`LibrarianMP-$VERSION-Mod.zip\` into \`Librarian/Binaries/Win64\`."
} >> "$OUT/notes.md"

# The shipped configs must be players' configs: no developer mode (Ctrl+F keys, traces); the
# placeholder also has none of the old connection switches (the mod drops them from old files).
for c in mod/LibrarianMP/config.json local/friend-config.json; do
  [ -f "$c" ] || continue
  if grep -qE '"dev_mode": *true' "$c"; then echo "$c turns on dev_mode: not allowed in a release" >&2; exit 1; fi
done
if grep -qE '"(mode|steam_host|host_after|route|allow_relay|steam_appid)" *:' mod/LibrarianMP/config.json; then
  echo "mod/LibrarianMP/config.json sets a removed key (mode, steam_host, host_after, route, allow_relay, steam_appid)" >&2; exit 1
fi
scripts/build.sh >&2
DLL="mod/LibrarianMP/bridge/LibrarianMP-Net-$NVER.dll"
[ -f "$DLL" ] || { echo "the bridge DLL was not built (install gcc-mingw-w64-x86-64)" >&2; exit 1; }
cp "$DLL" "$OUT/"
(cd relay && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
  -o "$OUT/LibrarianMP-Relay-$RVER-linux-amd64" .)
(cd relay && GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
  -o "$OUT/LibrarianMP-Relay-$RVER-windows-amd64.exe" .)

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
M="$STAGE/Mods/LibrarianMP"
mkdir -p "$M/Scripts" "$M/bridge" "$M/ipc"
cp mod/LibrarianMP/Scripts/*.lua "$M/Scripts/"
cp "$DLL" "$M/bridge/"
cp mod/LibrarianMP/config.json mod/LibrarianMP/README.md "$M/"
cp mod/LibrarianMP/ipc/.keep "$M/ipc/"
# The UI pak (ui/pak, built in the Unreal editor: ui/BUILDING.md). The mod copies it from here into
# Content/Paks/LogicMods (first start, or the restart after an update: the game locks a mounted pak).
mkdir -p "$M/ui"
for f in LibrarianMP.pak LibrarianMP.utoc LibrarianMP.ucas; do
  [ -f "ui/pak/$f" ] || { echo "missing ui/pak/$f" >&2; exit 1; }
  cp "ui/pak/$f" "$M/ui/"
done
: > "$M/enabled.txt"
rm -f "$OUT/LibrarianMP-$VERSION-Mod.zip" "$OUT/LibrarianMP-Ghost-Tools.zip"
(cd "$STAGE" && zip -qr "$OUT/LibrarianMP-$VERSION-Mod.zip" Mods)
mkdir -p "$STAGE/tools" && cp -r tools/ghost "$STAGE/tools/ghost" && cp "$OUT/LibrarianMP-Relay-$RVER-windows-amd64.exe" "$STAGE/tools/ghost/relay.exe"
(cd "$STAGE/tools" && zip -qr "$OUT/LibrarianMP-Ghost-Tools.zip" ghost)

if [ -n "$UE4SS" ]; then
  for f in dwmapi.dll UE4SS.dll LICENSE; do
    [ -f "$UE4SS/$f" ] || { echo "missing $UE4SS/$f" >&2; exit 1; }
  done
  B="$STAGE/bundle"; W="$B/Librarian/Binaries/Win64"
  mkdir -p "$W"
  cp -r "$M/.." "$W/Mods"
  cp "$UE4SS/dwmapi.dll" "$UE4SS/UE4SS.dll" "$W/"
  mkdir -p "$B/Librarian/Content/Paks/LogicMods"
  cp "$M"/ui/LibrarianMP.* "$B/Librarian/Content/Paks/LogicMods/"
  cp "$UE4SS/LICENSE" "$W/UE4SS-LICENSE.txt"
  cp package/UE4SS-settings.ini "$W/"
  cp "package/Uninstall LibrarianMP.bat" "package/LibrarianMP - README.txt" "$B/"
  sed -i "s/^LibrarianMP [0-9.]* - online co-op/LibrarianMP $VERSION - online co-op/" "$B/LibrarianMP - README.txt"
  rm -f "$OUT/LibrarianMP-$VERSION-Install-with-UE4SS.zip"
  (cd "$B" && zip -qr "$OUT/LibrarianMP-$VERSION-Install-with-UE4SS.zip" .)
fi

(cd "$OUT" && rm -f SHA256SUMS.txt && sha256sum -- *.zip *.exe *.dll LibrarianMP-Relay-*-linux-amd64 > SHA256SUMS.txt)

echo "VERSION=$VERSION"
echo "NET_VERSION=$NVER"
echo "RELAY_VERSION=$RVER"
