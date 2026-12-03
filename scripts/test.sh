#!/usr/bin/env bash
# Tests: Go unit tests, then two simulated games (test/harness.lua) talking through real bridges
# and a local relay. Game A runs under lua5.4 with the bridge loaded in-process as a Lua C module
# (the DLL, built here as a Linux .so); game B runs under LuaTeX's Lua with the bridge exe.
# Without lua5.4 both games use the exe.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
(cd bridge && go test ./...)
command -v luatex >/dev/null || { echo "luatex not found: skipping the game simulation"; exit 0; }
luatex --luaonly test/savesync_test.lua mod/LibrarianMP/Scripts
T=$(mktemp -d); trap 'pkill -f "$T/" 2>/dev/null; [ -n "${KEEP:-}" ] && echo "kept $T" || rm -rf "$T"' EXIT
(cd bridge && go build -o "$T/bridge" .); (cd relay && go build -o "$T/relay" .)
DLL=; LUA_A=luatex
if command -v lua5.4 >/dev/null; then
  mkdir -p "$T/lua"
  for f in third_party/lua-5.4.7/*.c; do gcc -O2 -fPIC -fvisibility=hidden -c "$f" -o "$T/lua/$(basename "$f" .c).o"; done
  ar rcs "$T/lua/liblua.a" "$T"/lua/*.o
  (cd bridge && CGO_ENABLED=1 CGO_LDFLAGS="$T/lua/liblua.a -lm" go build -tags dll -buildmode=c-shared -o "$T/lmpnet.so" .)
  DLL="$T/lmpnet.so"; LUA_A=lua5.4
else
  echo "lua5.4 not found: game A uses the bridge exe instead of the in-process DLL"
fi
LMP_PASSWORD=pw "$T/relay" -addr 127.0.0.1:17999 > "$T/relay.log" 2>&1 &
# A fake GitHub "latest release" (newer than any mod version) for the updater in game A's DLL.
mkdir -p "$T/gh"; echo '{"tag_name":"v9.9.9","assets":[]}' > "$T/gh/latest"
python3 -m http.server 17998 --bind 127.0.0.1 --directory "$T/gh" > /dev/null 2>&1 &
for i in $(seq 50); do curl -sf http://127.0.0.1:17998/latest >/dev/null && break; sleep 0.1; done
BIN=$T
# sim <mode>: one two-game run with "mode" set to <mode> (relay: the relay is the room; both:
# one game hosts and the other reaches it through the relay, tunnelled).
sim() {
  MODE=$1; W="$T/sim-$MODE"; mkdir -p "$W"
  for r in A B; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$W/$r/Mods/LibrarianMP/"
    # A asks to be shown as a picture: B must draw A as that billboard.
    model=; [ $r = A ] && model=',"model":"testpic"'
    # A connects at start, B only when its player clicks the Join Player row of the pause menu (the harness clicks it).
    auto=',"join_button":true,"menu_delay":0,"menu_start":0'; [ $r = A ] && auto=',"autoconnect":true'
    # B has testpic.png with no definition: the file name alone makes it a model.
    [ $r = B ] && cp mod/LibrarianMP/models/placeholder.png "$W/$r/Mods/LibrarianMP/models/testpic.png"
    net=',"net":"exe"'; lua="luatex --luaonly"; secs=14
    # Both mode: A (connected from the start) hosts at once; B, connecting later, joins it.
    hostafter=; [ $r = A ] && hostafter=',"host_after":0.3'
    # A's network ends with its process (the bridge is inside it), and the Go threads make its
    # os.clock run ahead: keep it running a little longer so B still sees A at its end.
    [ $r = A ] && [ -n "$DLL" ] && { net=',"net":"dll","net_lib":"'$DLL'","update_url":"http://127.0.0.1:17998/latest","auto_update":"test"'; lua=lua5.4; secs=18; }
    echo '{"mode":"'$MODE'","servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-'$MODE'","name":"Player'$r'","trace":true'$auto$model$net$hostafter'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    (cd "$W/$r" && timeout 34 $lua "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $secs > "$W/$r.out" 2>&1 &)
  done
  for i in $(seq 50); do [ -f "$W/A/Mods/LibrarianMP/ipc/session.txt" ] && [ -f "$W/B/Mods/LibrarianMP/ipc/session.txt" ] && break; sleep 0.1; done
  for r in A B; do
    [ $r = A ] && [ -n "$DLL" ] && continue # A's bridge runs inside its game
    (cd "$W/$r" && "$BIN/bridge" Mods/LibrarianMP/ipc "$(cat Mods/LibrarianMP/ipc/session.txt)" Mods/LibrarianMP/config.json &)
  done
  # Wait for both games to finish (each prints its save sync result last).
  for i in $(seq 300); do grep -q "harness A\] save sync" "$W/A.out" 2>/dev/null && grep -q "harness B\] save sync" "$W/B.out" 2>/dev/null && break; sleep 0.1; done
  fail=0
  for r in A B; do
    line=$(grep "harness $r\] book2" "$W/$r.out" || true)
    echo "$line"
    case "$line" in *"slot1=true"*"inserts=4"*) ;; *) fail=1 ;; esac
    grep -q "undefined global" "$W/$r.out" && { grep "undefined global" "$W/$r.out"; fail=1; }
    # The green placement preview is switched off after another player's placement.
    grep -q "harness $r\] preview cleared=true" "$W/$r.out" || { echo "$r: placement preview not cleared"; fail=1; }
    # Both shelvings glow on both games: A's in its exact slot (yellow), B's in the wrong order (orange).
    line=$(grep "harness $r\] placement glows" "$W/$r.out" || true); echo "$line"
    case "$line" in *"book2=true,false") ;; *) fail=1 ;; esac
  done
  line=$(grep "harness B\] book3 fall" "$W/B.out" || true); echo "$line"
  case "$line" in *"loc=360,0,20 physics=false solid=true floorcopy=true"*) n=${line#*frames=}; [ "${n%% *}" -ge 10 ] || fail=1 ;; *) fail=1 ;; esac
  line=$(grep "harness B\] t=3.3s" "$W/B.out" || true); echo "$line"
  case "$line" in *"hidden=false carried=true floorcopy=false"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] shelved by A" "$W/B.out" || true); echo "$line"
  case "$line" in *"loc=900,10,152 copy=900,10,152 swapped=true"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] midair" "$W/B.out" || true); echo "$line"
  case "$line" in *"copies=0"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] avatar steps" "$W/B.out" || true); echo "$line"
  case "$line" in *"smooth=true"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] spell" "$W/B.out" || true); echo "$line"
  case "$line" in *"book4 slot=true at=900,10,154"*"book5 slot=true at=900,10,155"*) ;; *) fail=1 ;; esac
  for k in 4 5; do m=$(echo "$line" | sed -n "s/.*book$k slot=[a-z]* at=[-0-9,]* moves=\([0-9]*\).*/\1/p"); [ "${m:-0}" -ge 8 ] || fail=1; done
  line=$(grep "harness B\] billboard" "$W/B.out" || true); echo "$line"
  case "$line" in *"tex=testpic.png mesh=Plane scale=0.9,1.8 "*"z=90") ;; *) fail=1 ;; esac
  grep -q "billboard for" "$W/A.out" && { echo "A drew a billboard it was not asked for"; fail=1; }
  grep -q "menu discovery written" "$W/B.out" || { echo "menu discovery did not run"; fail=1; }
  grep -q "menu: Join Player clicked (pause)" "$W/B.out" || { echo "B did not connect with the Join Player row"; fail=1; }
  line=$(grep "harness B\] join row" "$W/B.out" || true); echo "$line"
  case "$line" in *"children=2 button=LMP_Button_Join text=LMP_Text_Join label=Join Player"*"resumed=true"*) ;; *"children=2 button=LMP_Button_Join text=LMP_Text_Join label=Joining"*"resumed=true"*) ;; *) fail=1 ;; esac
  grep -q "not connected; press Ctrl+F5" "$W/B.out" || { echo "B started the network at boot"; fail=1; }
  # Save sync: the player who joined second loads the other's save into slot 30, after backing up its own.
  a=$(grep "harness A\] save sync" "$W/A.out" || true); b=$(grep "harness B\] save sync" "$W/B.out" || true); echo "$a"; echo "$b"
  ok=0
  case "$a|$b" in
    *"A] save sync: coop=GAME-B| size=140000 slot=SLOT-B backup=OWN-A opened=L_Library next=30"*"B] save sync: coop=none"*) ok=1 ;;
    *"A] save sync: coop=none"*"B] save sync: coop=GAME-A| size=140000 slot=SLOT-A backup=OWN-B opened=L_Library next=30"*) ok=1 ;;
  esac
  [ $ok = 1 ] || fail=1
  n=$(grep -c "mesh=" "$W/B/LibrarianMP-trace.log" 2>/dev/null || echo 0); echo "trace lines with book state on B: $n"
  [ "$n" -ge 20 ] || fail=1
  if [ -n "$DLL" ]; then
    line=$(grep "bridge dll" "$W/A.out" | head -1 || true); echo "$line"
    case "$line" in *"bridge dll "*" started"*) ;; *) fail=1 ;; esac
    grep -q "(dll) session" "$W/A/Mods/LibrarianMP/ipc/bridge.log" || { echo "A's bridge.log does not show the DLL"; fail=1; }
    # Test mode installs by itself; this fake release has no files, so the install must fail cleanly.
    grep -q "test mode: installing version 9.9.9" "$W/A.out" || { echo "A's test mode did not install"; fail=1; }
    grep -q "the update failed: the release has no" "$W/A.out" || { echo "A's failed install was not reported"; fail=1; }
  fi
  if [ $MODE = both ]; then
    grep -q "relay: joining PlayerA's session" "$W/B/Mods/LibrarianMP/ipc/bridge.log" \
      || { echo "B did not join A through the relay tunnel"; fail=1; }
  fi
  [ $fail = 0 ] && echo "game simulation ($MODE): OK" || { echo "game simulation ($MODE): FAILED"; exit 1; }
}
for m in ${SIMS:-relay both}; do sim $m; done
