#!/usr/bin/env bash
# Show or bump LibrarianMP's versions, and warn about a missing bump.
#
#   bump.sh                      show the versions, and which parts changed since origin/test
#   bump.sh <mod> [<net>]        set VERSION (and NET_VERSION + NetVersion together when <net> is
#                                given) and add an empty "## <mod>" CHANGELOG section to fill in
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MAIN=mod/LibrarianMP/Scripts/main.lua
mod() { sed -n 's/^local VERSION = "\(.*\)"/\1/p' $MAIN; }
net() { sed -n 's/^local NET_VERSION = "\(.*\)"/\1/p' $MAIN; }
gonet() { sed -n 's/^\tNetVersion *= "\([^"]*\)".*/\1/p' bridge/main.go; }
relay() { sed -n 's/^\tVersion *= "\([^"]*\)".*/\1/p' relay/server.go; }
pak() { sed -n 's/^PAK_VERSION = \([0-9]*\).*/\1/p' mod/LibrarianMP/Scripts/ui.lua; }

if [ $# -ge 1 ]; then
  sed -i "s/^local VERSION = \".*\"/local VERSION = \"$1\"/" $MAIN
  if [ $# -ge 2 ]; then
    sed -i "s/^local NET_VERSION = \".*\"/local NET_VERSION = \"$2\"/" $MAIN
    sed -i "s/^\(\tNetVersion *= \)\"[^\"]*\"/\1\"$2\"/" bridge/main.go
  fi
  if ! grep -q "^## $1\$" CHANGELOG.md; then
    line="Mod $1, bridge DLL $(net)"; [ $# -ge 2 ] || line="Mod $1 (bridge DLL unchanged at $(net))"
    awk -v h="## $1" -v l="$line (relay unchanged at $(relay))." 'done!=1 && /^## /{print h; print l; print "- "; print ""; done=1} {print}' CHANGELOG.md > CHANGELOG.md.new && mv CHANGELOG.md.new CHANGELOG.md
  fi
fi

echo "mod $(mod)  net $(net)  bridge/main.go $(gonet)  relay $(relay)  pak $(pak)"
[ "$(net)" = "$(gonet)" ] || echo "!! NET_VERSION and NetVersion differ: bump them together"
head -20 CHANGELOG.md | grep -m1 '^## ' | sed 's/^/latest CHANGELOG: /'

BASE=$(git rev-parse -q --verify origin/test || true)
if [ -n "$BASE" ]; then
  changed=$(git diff --name-only "$BASE" -- . ; git ls-files --others --exclude-standard)
  was() { git show "$BASE:$1" 2>/dev/null | sed -n "$2"; }
  oldmod=$(was $MAIN 's/^local VERSION = "\(.*\)"/\1/p'); oldnet=$(was $MAIN 's/^local NET_VERSION = "\(.*\)"/\1/p')
  oldrelay=$(was relay/server.go 's/^\tVersion *= "\([^"]*\)".*/\1/p')
  echo "changed since origin/test: $(echo "$changed" | grep -c . || true) files"
  if echo "$changed" | grep -q '^mod/\|^bridge/\|^ui/'; then [ "$oldmod" != "$(mod)" ] || echo "!! mod/bridge/ui changed but VERSION is still $oldmod"; fi
  if echo "$changed" | grep -q '^bridge/'; then [ "$oldnet" != "$(net)" ] || echo "!! bridge/ changed but NET_VERSION is still $oldnet (new DLL needed)"; fi
  if echo "$changed" | grep -q '^relay/'; then [ "$oldrelay" != "$(relay)" ] || echo "!! relay/ changed but relay Version is still $oldrelay"; fi
  if echo "$changed" | grep -q '^ui/'; then echo "note: ui/ changed: if Lua depends on it, bump PakVersion and PAK_VERSION together"; fi
else
  echo "(no origin/test: run git fetch origin test to compare)"
fi
