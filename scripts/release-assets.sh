#!/usr/bin/env bash
# Build the files attached to a GitHub release (used by .github/workflows/release.yml).
#
#   scripts/release-assets.sh <out-dir>
#
# Writes into <out-dir>:
#   notes.md                                  release notes: the CHANGELOG.md section of this version
#   LibrarianMP-<ver>-Mod.zip                 Win64/Mods/LibrarianMP (scripts, bridge exe, placeholder config)
#   LibrarianMP-Bridge-<bver>.exe             the bridge on its own
#   LibrarianMP-Relay-<rver>-linux-amd64      the relay server (Linux and Windows builds)
#   LibrarianMP-Relay-<rver>-windows-amd64.exe
#   LibrarianMP-Ghost-Tools.zip               tools/ghost (local relay, Ghost, Python bridge)
# and prints VERSION=, BRIDGE_VERSION=, RELAY_VERSION= lines for the workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:?usage: scripts/release-assets.sh <out-dir>}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)

VERSION=$(sed -n 's/^local VERSION = "\(.*\)"/\1/p' mod/LibrarianMP/Scripts/main.lua)
BVER=$(sed -n 's/^\tVersion *= "\(.*\)"/\1/p' bridge/main.go)
RVER=$(sed -n 's/^\tVersion *= "\(.*\)"/\1/p' relay/main.go)
[ -n "$VERSION" ] && [ -n "$BVER" ] && [ -n "$RVER" ] || { echo "could not read the versions" >&2; exit 1; }

# Notes: the "## <version>" section of CHANGELOG.md, without its heading.
awk -v v="## $VERSION" '$0 == v { on = 1; next } on && /^## / { exit } on { print }' CHANGELOG.md \
  | sed -e '/./,$!d' > "$OUT/notes.md"
if [ ! -s "$OUT/notes.md" ]; then
  echo "CHANGELOG.md has no section \"## $VERSION\"" >&2; exit 1
fi
{
  echo
  echo "---"
  echo "Bridge $BVER (\`LibrarianMP-Bridge-$BVER.exe\`), relay $RVER."
  echo "Install: extract \`LibrarianMP-$VERSION-Mod.zip\` into the game's \`Librarian/Binaries/Win64\` (UE4SS 3.0.1 must already be installed there)."
} >> "$OUT/notes.md"

# Releases ship with Steam mode by default; refuse to publish a config that doesn't.
grep -q '"mode": *"steam"' mod/LibrarianMP/config.json \
  || { echo "mod/LibrarianMP/config.json must have \"mode\": \"steam\" for a release" >&2; exit 1; }
scripts/build.sh >&2
EXE="mod/LibrarianMP/bridge/LibrarianMP-Bridge-$BVER.exe"
cp "$EXE" "$OUT/"
(cd relay && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
  -o "$OUT/LibrarianMP-Relay-$RVER-linux-amd64" .)
(cd relay && GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
  -o "$OUT/LibrarianMP-Relay-$RVER-windows-amd64.exe" .)

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
M="$STAGE/Mods/LibrarianMP"
mkdir -p "$M/Scripts" "$M/bridge" "$M/ipc"
cp mod/LibrarianMP/Scripts/*.lua "$M/Scripts/"
cp "$EXE" "$M/bridge/"
cp mod/LibrarianMP/config.json mod/LibrarianMP/README.md "$M/"
cp mod/LibrarianMP/ipc/.keep "$M/ipc/"
: > "$M/enabled.txt"
rm -f "$OUT/LibrarianMP-$VERSION-Mod.zip" "$OUT/LibrarianMP-Ghost-Tools.zip"
(cd "$STAGE" && zip -qr "$OUT/LibrarianMP-$VERSION-Mod.zip" Mods)
(cd tools && zip -qr "$OUT/LibrarianMP-Ghost-Tools.zip" ghost)

echo "VERSION=$VERSION"
echo "BRIDGE_VERSION=$BVER"
echo "RELAY_VERSION=$RVER"
