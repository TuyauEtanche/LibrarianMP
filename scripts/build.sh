#!/usr/bin/env bash
# Build LibrarianMP.
#
#   scripts/build.sh                     build the bridge exe (into the mod folder) and the relay
#   scripts/build.sh --ue4ss <dir>       ...and assemble dist/LibrarianMP-<version>-Install.zip
#
# <dir> is a folder holding UE4SS 3.0.1's dwmapi.dll, UE4SS.dll and LICENSE (e.g. a game's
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
# The bridge keeps its own version (main.lua BRIDGE_VERSION = bridge/main.go Version), bumped only
# when bridge/ changes, so mod-only updates reuse an exe Smart App Control already allows.
WANT=$(sed -n 's/^local BRIDGE_VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua)
BVER=$(sed -n 's/^\tVersion *= "\(.*\)"/\1/p' bridge/main.go)
if [ "$WANT" != "$BVER" ]; then
  echo "version mismatch: main.lua BRIDGE_VERSION $WANT, bridge/main.go $BVER" >&2; exit 1
fi
echo "LibrarianMP $VERSION (bridge $BVER)"

rm -f mod/LibrarianMP/bridge/*.exe
(cd bridge && GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -H windowsgui" \
  -o "../mod/LibrarianMP/bridge/LibrarianMP-Bridge-$BVER.exe" .)
mkdir -p build
(cd relay && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ../build/relay .)
echo "built mod/LibrarianMP/bridge/LibrarianMP-Bridge-$BVER.exe and build/relay"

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
cp mod/LibrarianMP/bridge/*.exe "$M/bridge/"
cp mod/LibrarianMP/models/*.png "$M/models/"
cp mod/LibrarianMP/ipc/.keep "$M/ipc/"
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
