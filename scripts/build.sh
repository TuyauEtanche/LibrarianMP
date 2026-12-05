#!/usr/bin/env bash
# Build LibrarianMP.
#
#   scripts/build.sh                     build the bridge DLL (into the mod folder) and the relay
#
# The DLL (LibrarianMP-Net-<NetVersion>.dll) needs the MinGW-w64 C compiler
# (apt-get install gcc-mingw-w64-x86-64); without it only the relay is built.
#   scripts/build.sh --ue4ss <dir>       ...and assemble dist/LibrarianMP-<version>-Install.zip
#
# <dir> is a folder holding UE4SS's dwmapi.dll, UE4SS.dll and LICENSE (package/ue4ss) (e.g. a game's
# Binaries/Win64 with UE4SS installed). The friend package's config.json comes from
# local/friend-config.json when it exists (gitignored: put your real relay address and password
# there), otherwise from the placeholder mod/LibrarianMP/config.json.
set -euo pipefail
cd "$(dirname "$0")/.."
UE4SS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ue4ss) UE4SS="$2"; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

VERSION=$(sed -n 's/^local VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua)
WANTN=$(sed -n 's/^local NET_VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua)
NVER=$(sed -n 's/^\tNetVersion *= "\(.*\)".*/\1/p' bridge/main.go)
if [ "$WANTN" != "$NVER" ]; then
  echo "version mismatch: main.lua NET_VERSION $WANTN, bridge/main.go NetVersion $NVER" >&2; exit 1
fi
echo "LibrarianMP $VERSION (bridge dll $NVER)"

rm -f mod/LibrarianMP/bridge/*.exe mod/LibrarianMP/bridge/*.dll
CC_WIN=x86_64-w64-mingw32-gcc
if command -v $CC_WIN >/dev/null; then
  # Lua 5.4.7 (the version UE4SS 3.0.1 embeds) linked into the DLL: UE4SS exports no Lua API.
  rm -rf build/lua-win; mkdir -p build/lua-win
  for f in third_party/lua-5.4.7/*.c; do $CC_WIN -O2 -c "$f" -o "build/lua-win/$(basename "$f" .c).o"; done
  x86_64-w64-mingw32-ar rcs build/lua-win/liblua.a build/lua-win/*.o
  (cd bridge && GOOS=windows GOARCH=amd64 CGO_ENABLED=1 CC=$CC_WIN \
    CGO_LDFLAGS="$(pwd)/../build/lua-win/liblua.a -static-libgcc" \
    go build -tags dll -buildmode=c-shared -trimpath -ldflags="-s -w" \
    -o "../mod/LibrarianMP/bridge/LibrarianMP-Net-$NVER.dll" .)
  rm -f mod/LibrarianMP/bridge/LibrarianMP-Net-*.h
  echo "built mod/LibrarianMP/bridge/LibrarianMP-Net-$NVER.dll"
else
  echo "note: $CC_WIN not found, the DLL was not built" >&2
fi
mkdir -p build
(cd relay && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ../build/relay .)
echo "built build/relay"

[ -z "$UE4SS" ] && exit 0
for f in dwmapi.dll UE4SS.dll LICENSE; do
  [ -f "$UE4SS/$f" ] || { echo "missing $UE4SS/$f" >&2; exit 1; }
done
STAGE=build/package
rm -rf "$STAGE"; W="$STAGE/Librarian/Binaries/Win64"; M="$W/Mods/LibrarianMP"
mkdir -p "$M/Scripts" "$M/bridge" "$M/ipc" "$M/models"
cp "$UE4SS/dwmapi.dll" "$UE4SS/UE4SS.dll" "$W/"
cp "$UE4SS/LICENSE" "$W/UE4SS-LICENSE.txt"
cp package/UE4SS-settings.ini "$W/"
cp mod/LibrarianMP/Scripts/*.lua "$M/Scripts/"
cp mod/LibrarianMP/bridge/*.dll "$M/bridge/"
cp mod/LibrarianMP/models/*.png "$M/models/"
cp mod/LibrarianMP/ipc/.keep "$M/ipc/"
# The UI pak: in the mod (the updater's source for it) and where the game loads it.
mkdir -p "$M/ui" "$STAGE/Librarian/Content/Paks/LogicMods"
cp ui/pak/LibrarianMP.* "$M/ui/"
cp ui/pak/LibrarianMP.* "$STAGE/Librarian/Content/Paks/LogicMods/"
: > "$M/enabled.txt"
if [ -f local/friend-config.json ]; then cp local/friend-config.json "$M/config.json"
else cp mod/LibrarianMP/config.json "$M/config.json"; echo "note: using the placeholder config.json"; fi
cp "package/Uninstall LibrarianMP.bat" "package/LibrarianMP - README.txt" "$STAGE/"
sed -i "s/^LibrarianMP [0-9.]* - online co-op/LibrarianMP $VERSION - online co-op/" "$STAGE/LibrarianMP - README.txt"
mkdir -p dist
OUT="dist/LibrarianMP-$VERSION-Install.zip"
rm -f "$OUT"
(cd "$STAGE" && zip -qr "../../$OUT" .)
echo "packaged $OUT"
