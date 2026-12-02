#!/usr/bin/env bash
# Tests: Go unit tests, then two simulated games (test/harness.lua, run with LuaTeX's Lua)
# talking through real bridges and a local relay.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
(cd bridge && go test ./...)
command -v luatex >/dev/null || { echo "luatex not found: skipping the game simulation"; exit 0; }
luatex --luaonly test/savesync_test.lua mod/LibrarianMP/Scripts
T=$(mktemp -d); trap 'pkill -f "$T/" 2>/dev/null; [ -n "${KEEP:-}" ] && echo "kept $T" || rm -rf "$T"' EXIT
(cd bridge && go build -o "$T/bridge" .); (cd relay && go build -o "$T/relay" .)
LMP_PASSWORD=pw "$T/relay" -addr 127.0.0.1:17999 > "$T/relay.log" 2>&1 &
for r in A B; do
  mkdir -p "$T/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$T/$r/Mods/LibrarianMP/"
  # A asks to be shown as a picture: B must draw A as that billboard.
  model=; [ $r = A ] && model=',"model":"testpic"'
  # B has testpic.png with no definition: the file name alone makes it a model.
  [ $r = B ] && cp mod/LibrarianMP/models/placeholder.png "$T/$r/Mods/LibrarianMP/models/testpic.png"
  echo '{"mode":"relay","servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t","name":"Player'$r'","trace":true'$model'}' \
    > "$T/$r/Mods/LibrarianMP/config.json"
  (cd "$T/$r" && timeout 34 luatex --luaonly "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r 14 > "$T/$r.out" 2>&1 &)
done
for i in $(seq 50); do [ -f "$T/A/Mods/LibrarianMP/ipc/session.txt" ] && [ -f "$T/B/Mods/LibrarianMP/ipc/session.txt" ] && break; sleep 0.1; done
for r in A B; do
  (cd "$T/$r" && "$T/bridge" Mods/LibrarianMP/ipc "$(cat Mods/LibrarianMP/ipc/session.txt)" Mods/LibrarianMP/config.json &)
done
sleep 15
fail=0
for r in A B; do
  line=$(grep "harness $r\] book2" "$T/$r.out" || true)
  echo "$line"
  case "$line" in *"slot1=true"*"inserts=4"*) ;; *) fail=1 ;; esac
  grep -q "undefined global" "$T/$r.out" && { grep "undefined global" "$T/$r.out"; fail=1; }
  # Both shelvings glow on both games: A's in its exact slot (yellow), B's in the wrong order (orange).
  line=$(grep "harness $r\] placement glows" "$T/$r.out" || true); echo "$line"
  case "$line" in *"book2=true,false") ;; *) fail=1 ;; esac
done
line=$(grep "harness B\] book3 fall" "$T/B.out" || true); echo "$line"
case "$line" in *"loc=360,0,20 physics=false solid=true floorcopy=true"*) n=${line#*frames=}; [ "${n%% *}" -ge 10 ] || fail=1 ;; *) fail=1 ;; esac
line=$(grep "harness B\] t=3.3s" "$T/B.out" || true); echo "$line"
case "$line" in *"hidden=false carried=true floorcopy=false"*) ;; *) fail=1 ;; esac
line=$(grep "harness B\] shelved by A" "$T/B.out" || true); echo "$line"
case "$line" in *"loc=900,10,152 copy=900,10,152 swapped=true"*) ;; *) fail=1 ;; esac
line=$(grep "harness B\] midair" "$T/B.out" || true); echo "$line"
case "$line" in *"copies=0"*) ;; *) fail=1 ;; esac
line=$(grep "harness B\] avatar steps" "$T/B.out" || true); echo "$line"
case "$line" in *"smooth=true"*) ;; *) fail=1 ;; esac
line=$(grep "harness B\] spell" "$T/B.out" || true); echo "$line"
case "$line" in *"book4 slot=true at=900,10,154"*"book5 slot=true at=900,10,155"*) ;; *) fail=1 ;; esac
for k in 4 5; do m=$(echo "$line" | sed -n "s/.*book$k slot=[a-z]* at=[-0-9,]* moves=\([0-9]*\).*/\1/p"); [ "${m:-0}" -ge 8 ] || fail=1; done
line=$(grep "harness B\] billboard" "$T/B.out" || true); echo "$line"
case "$line" in *"tex=testpic.png mesh=Plane scale=0.9,1.8 "*"z=90") ;; *) fail=1 ;; esac
grep -q "billboard for" "$T/A.out" && { echo "A drew a billboard it was not asked for"; fail=1; }
# Save sync: the player who joined second loads the other's save into slot 30, after backing up its own.
a=$(grep "harness A\] save sync" "$T/A.out" || true); b=$(grep "harness B\] save sync" "$T/B.out" || true); echo "$a"; echo "$b"
ok=0
case "$a|$b" in
  *"A] save sync: coop=GAME-B| size=140000 slot=SLOT-B backup=OWN-A opened=L_Library next=30"*"B] save sync: coop=none"*) ok=1 ;;
  *"A] save sync: coop=none"*"B] save sync: coop=GAME-A| size=140000 slot=SLOT-A backup=OWN-B opened=L_Library next=30"*) ok=1 ;;
esac
[ $ok = 1 ] || fail=1
n=$(grep -c "mesh=" "$T/B/LibrarianMP-trace.log" 2>/dev/null || echo 0); echo "trace lines with book state on B: $n"
[ "$n" -ge 20 ] || fail=1
[ $fail = 0 ] && echo "game simulation: OK" || { echo "game simulation: FAILED"; exit 1; }
