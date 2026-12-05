#!/usr/bin/env bash
# Tests: Go unit tests, then two simulated games (test/harness.lua) talking through a local relay.
# Both games run under lua5.4 with the bridge loaded in-process as a Lua C module (the DLL, built
# here as a Linux .so), as in the real game. Needs Go, gcc and lua5.4.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
(cd bridge && go test ./...)
(cd relay && go vet ./... && go test -count=1 ./...)
command -v lua5.4 >/dev/null || { echo "lua5.4 not found: the game simulation needs it" >&2; exit 1; }
lua5.4 test/savesync_test.lua mod/LibrarianMP/Scripts
(C=$(mktemp -d) && cd "$C" && lua5.4 "$ROOT/test/config_test.lua" "$ROOT/mod/LibrarianMP/Scripts"; r=$?; rm -rf "$C"; exit $r)
(C=$(mktemp -d) && cd "$C" && lua5.4 "$ROOT/test/perf_test.lua" "$ROOT/mod/LibrarianMP/Scripts" | grep -v "^\[LibrarianMP\]" | grep -v "^$"; r=${PIPESTATUS[0]}; rm -rf "$C"; exit $r)
(C=$(mktemp -d) && cd "$C" && lua5.4 "$ROOT/test/fallback_update_test.lua" "$ROOT/mod/LibrarianMP/Scripts" | grep -v "^\[LibrarianMP\]" | grep -v "^$"; r=${PIPESTATUS[0]}; rm -rf "$C"; exit $r)
T=$(mktemp -d); trap 'pkill -f "$T/" 2>/dev/null; [ -n "${KEEP:-}" ] && echo "kept $T" || rm -rf "$T"' EXIT
(cd relay && go build -o "$T/relay" .)
mkdir -p "$T/lua"
for f in third_party/lua-5.4.7/*.c; do gcc -O2 -fPIC -fvisibility=hidden -c "$f" -o "$T/lua/$(basename "$f" .c).o"; done
ar rcs "$T/lua/liblua.a" "$T"/lua/*.o
(cd bridge && CGO_ENABLED=1 CGO_LDFLAGS="$T/lua/liblua.a -lm" go build -tags dll -buildmode=c-shared -o "$T/lmpnet.so" .)
DLL="$T/lmpnet.so"
LMP_PASSWORD=pw LMP_HEALTH_ADDR=127.0.0.1:17997 "$T/relay" -addr 127.0.0.1:17999 > "$T/relay.log" 2>&1 &
for i in $(seq 50); do LMP_HEALTH_ADDR=127.0.0.1:17997 "$T/relay" -healthcheck 2>/dev/null && break; sleep 0.1; done
LMP_HEALTH_ADDR=127.0.0.1:17997 "$T/relay" -healthcheck || { echo "relay /healthz does not answer"; exit 1; }
# Another test run still going would share its relay and mix its games into these ones.
pgrep -f "$T/relay -addr" >/dev/null || { echo "the test relay did not start (is another test run using port 17999?)"; cat "$T/relay.log"; exit 1; }
# A fake GitHub "latest release" (newer than any mod version) for the updater in game A's DLL.
mkdir -p "$T/gh"; echo '{"tag_name":"v9.9.9","assets":[]}' > "$T/gh/latest"
python3 -m http.server 17998 --bind 127.0.0.1 --directory "$T/gh" > /dev/null 2>&1 &
for i in $(seq 50); do curl -sf http://127.0.0.1:17998/latest >/dev/null && break; sleep 0.1; done
# sim <mode>: one two-game run, A hosts and B joins it. The Steam routes run on a fake Steam (a
# folder the two games share, bridge/steam_fake.go).
#   relay   no Steam: B joins through the relay's lobby list and the relay carries the traffic
#   steam   fake Steam, friends visible: B joins A's Steam lobby (Steam route only)
#   token   fake Steam, friends hidden: B joins through the relay's lobby list, brokered with
#           the one-time token, and plays over Steam
#   closed  like steam, but A takes no new players for its first 6 s: B's joins are refused and
#           B hosts again until it gets in
#   switch  like token, with B changing its route setting during play (relay, Steam, relay, Steam)
#           and Steam going down for a while (on B's frames, so it is ordered with B's changes):
#           every change must lose nothing
sim() {
  MODE=$1; W="$T/sim-$MODE"; rm -rf "$W"; mkdir -p "$W/steam" # a repeated sim starts afresh (no old lobbies)
  CFGMODE=both; { [ $MODE = relay ] || [ $MODE = restart ]; } && CFGMODE=relay
  GAMEENV=""; case $MODE in token|switch|restart-steam) GAMEENV="LMP_FAKE_NOFRIENDS=1" ;; esac
  EXTRA=""; BSECS=16; ASECS=18
  if [ $MODE = switch ]; then
    EXTRA="LMP_TEST_OUTAGE=450:800"; BSECS=36; ASECS=38
  fi
  [ $MODE = closed ] && EXTRA="LMP_TEST_CLOSED_SECS=6"
  [ $MODE = relay ] && EXTRA="LMP_TEST_HEALTH_SECS=4"
  if [ $MODE = restart ] || [ $MODE = restart-steam ]; then
    EXTRA="LMP_TEST_TRACK=1"; BSECS=44; ASECS=46
    # The relay is stopped for three seconds while both games play: nobody may be dropped.
    ( sleep 24; pkill -f "$T/relay -addr"; sleep 3
      LMP_PASSWORD=pw LMP_HEALTH_ADDR=127.0.0.1:17997 "$T/relay" -addr 127.0.0.1:17999 >> "$T/relay.log" 2>&1 & ) &
  fi
  for r in A B; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$W/$r/Mods/LibrarianMP/"
    # A asks to be shown as a picture: B must draw A as that billboard.
    model=; [ $r = A ] && model=',"model":"testpic"'
    # B has testpic.png with no definition: the file name alone makes it a model.
    [ $r = B ] && cp mod/LibrarianMP/models/placeholder.png "$W/$r/Mods/LibrarianMP/models/testpic.png"
    net=',"net_lib":"'$DLL'"'; secs=$BSECS
    # Both games host when their level loads; B joins A with Ctrl+F3 (the harness presses it).
    hostafter=
    # A's network ends with its process (the bridge is inside it), and the Go threads make its
    # os.clock run ahead: keep it running a little longer so B still sees A at its end.
    [ $r = A ] && { net="$net"',"update_url":"http://127.0.0.1:17998/latest","auto_update":"test"'; secs=$ASECS; }
    echo '{"mode":"'$CFGMODE'","servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-'$MODE'","name":"Player'$r'","trace":true,"dev_mode":true,"config_version":4'$model$net$hostafter'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    n=1; [ $r = B ] && n=2
    routes=""; [ $MODE = switch ] && [ $r = B ] && routes="30:relay,150:steam,300:relay,420:steam,810:relay,830:steam"
    (cd "$W/$r" && env $GAMEENV $EXTRA LMP_FAKE_STEAM="$W/steam" LMP_FAKE_STEAM_ID=7656119000000000$n LMP_TEST_ROUTES_$r="$routes" LMP_TEST_LIB="$DLL" timeout $((secs + 20)) lua5.4 "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $secs > "$W/$r.out" 2>&1 &)
  done
  # steam: a stranger (a Steam account in no lobby, with no token) tries every kind of open and
  # sends game lines to the host; none of it may reach the game.
  if [ $MODE = steam ]; then
    ( sleep 6; for m in '{"t":"lo","a":0,"id":"76561190000000003"}' '{"t":"lo","a":0,"id":"76561190000000003","res":true}' \
        '{"t":"lo","a":0,"id":"76561190000000003","tok":"guess"}' '{"t":"f","q":1,"a":0,"d":{"t":"hello","name":"Stranger","ver":"x"}}'; do
        for i in 1 2 3; do echo "76561190000000003 $(printf %s "$m" | base64 -w0)" >> "$W/steam/msg.76561190000000001"; sleep 0.3; done
      done ) &
  fi
  # Wait for both games to finish (each prints its save sync result last).
  for i in $(seq 900); do grep -q "harness A\] save sync" "$W/A.out" 2>/dev/null && grep -q "harness B\] save sync" "$W/B.out" 2>/dev/null && break; sleep 0.1; done
  fail=0
  # relay: the bridge's health lines (every 4 s here, every minute in the game) name the other player.
  if [ $MODE = relay ]; then
    for r in A B; do
      o=PlayerB; [ $r = B ] && o="host PlayerA"
      line=$(grep "health:   $o via relay" "$W/$r/Mods/LibrarianMP/ipc/bridge.log" | tail -1 || true); echo "$r $line"
      case "$line" in *"in "*"/s, out "*"ack time "*) ;; *) echo "$r: no health line for $o"; fail=1 ;; esac
    done
  fi
  # B pressed Ctrl+F12 at its frame 210: the bridge wrote a bug report zip (bridge/report.go).
  zip=$(ls "$W/B/Mods/LibrarianMP/reports/"report-*-manual.zip 2>/dev/null | head -1 || true)
  python3 - "$zip" <<'PY' || { echo "B: no usable bug report"; fail=1; }
import sys, zipfile
try:
    z = zipfile.ZipFile(sys.argv[1])
except Exception as e:
    print("[report] missing:", e); sys.exit(1)
names = set(z.namelist())
info, cfg = z.read("info.txt").decode(), z.read("config.json").decode()
ok = {"info.txt", "config.json", "bridge.log"} <= names and "Ctrl+F12" in info and '"pw"' not in cfg and "(removed)" in cfg
print("[report] %s: %s" % ("OK" if ok else "BAD", " ".join(sorted(names))))
if not ok: print(info); print(cfg)
sys.exit(0 if ok else 1)
PY
  for r in A B; do
    line=$(grep "harness $r\] book2" "$W/$r.out" || true)
    echo "$line"
    # inserts: A's two shelvings of book 2, B's, and book 1 shelved by A while B was joining (once).
    case "$line" in *"slot1=true slot3=false inserts=5"*) ;; *) fail=1 ;; esac
    # The bookcase's slots are on a shelf above the floor's navigation mesh: a shelved book the mod
    # leaves unattached is sent back to its spawn point by the game (0.3.55: books shelved by
    # another player on a top shelf), and taking it off the shelf must reach the bookcase.
    line=$(grep "harness $r\] map boundary resets" "$W/$r.out" || true); echo "$line"
    case "$line" in *"resets=0, taken off shelves="[1-9]*) ;; *) echo "$r: book sent back to its spawn point, or never taken off its shelf"; fail=1 ;; esac
    line=$(grep "harness $r\] book1 shelved during the join" "$W/$r.out" || true); echo "$line"
    case "$line" in *"slot8=true") ;; *) fail=1 ;; esac
    grep -q "undefined global" "$W/$r.out" && { grep "undefined global" "$W/$r.out"; fail=1; }
    # The status panel (UI pak, fake ModActor): built once (5 widgets), says the session in words.
    sp=$(grep -h "harness $r\] status panel" "$W/$r.out"); echo "$sp"
    want="Hosting - 2 players"; [ $r = B ] && want="'s library - 2 players"
    case "$sp" in *"$want | widgets=5 shown=true"*) ;; *) echo "$r: status panel wrong"; fail=1 ;; esac
    grep "LibrarianMP\] slow frame\|over budget" "$W/$r.out" | head -3 || true
    # The green placement preview is switched off after another player's placement.
    grep -q "harness $r\] preview cleared=true" "$W/$r.out" || { echo "$r: placement preview not cleared"; fail=1; }
    # Only the bookcases and books other players shelved are cleared, never the whole library
    # (0.3.52: every bookcase and all 3,072 books, a 0.3 s freeze per shelved book).
    hl=$(grep -h "harness $r\] highlight clears" "$W/$r.out"); echo "$hl"
    case "$hl" in *"other bookcase=0, books touched="[0-4]" "*) ;; *) echo "$r: highlights cleared beyond the shelved books"; fail=1 ;; esac
    # Both shelvings glow on both games: A's in its exact slot (yellow), B's in the wrong order (orange).
    line=$(grep "harness $r\] placement glows" "$W/$r.out" || true); echo "$line"
    case "$line" in *"book2=true,false") ;; *) fail=1 ;; esac
  done
  line=$(grep "harness B\] book3 fall" "$W/B.out" || true); echo "$line"
  case "$line" in *"loc=360,0,20 physics=false solid=true floorcopy=true"*) n=${line#*frames=}; [ "${n%% *}" -ge 10 ] || fail=1 ;; *) fail=1 ;; esac
  # A's throw flies under B's own physics from one "throw" message with its launch speed (0.3.59):
  # launched once, and the mod never moves it while physics does.
  case "$line" in *"launched=1 mod moves=0"*) ;; *) echo "B: A's throw was not flown by B's physics alone"; fail=1 ;; esac
  line=$(grep "harness B\] t=3.3s" "$W/B.out" || true); echo "$line"
  case "$line" in *"hidden=false carried=true floorcopy=false"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] shelved by A" "$W/B.out" || true); echo "$line"
  case "$line" in *"loc=900,10,702 copy=900,10,702 game slides="[3-9]*) ;; *) fail=1 ;; esac
  # Others' shelvings run the game's own slide into the slot (the book is lent to the local
  # character for MoveToBookCase, 0.3.57): never the fallback that drops it into the slot.
  for r in A B; do
    grep -q "the game's slide did not start" "$W/$r/LibrarianMP-trace.log" 2>/dev/null && { echo "$r: a shelving fell back to dropping the book in its slot"; fail=1; }
  done
  line=$(grep "harness B\] midair" "$W/B.out" || true); echo "$line"
  case "$line" in *"copies=0"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] avatar steps" "$W/B.out" || true); echo "$line"
  case "$line" in *"smooth=true"*) ;; *) fail=1 ;; esac
  line=$(grep "harness B\] spell" "$W/B.out" || true); echo "$line"
  case "$line" in *"book4 slot=true at=900,10,704"*"book5 slot=true at=900,10,705"*) ;; *) fail=1 ;; esac
  # A's spell plays as the game's own spell flight on B (ReturnBookToCase, 0.3.58), one message per
  # book instead of a streamed path; the mod never moves a book during that flight.
  case "$line" in *"game flights=2 mod moves=0,0"*) ;; *) echo "B: A's spell was not flown by B's game alone"; fail=1 ;; esac
  for k in 4 5; do m=$(echo "$line" | sed -n "s/.*book$k slot=[a-z]* at=[-0-9,]* moves=\([0-9]*\).*/\1/p"); [ "${m:-0}" -ge 8 ] || fail=1; done
  line=$(grep "harness B\] billboard" "$W/B.out" || true); echo "$line"
  case "$line" in *"tex=testpic.png mesh=Plane scale=0.9,1.8 "*"z=90") ;; *) fail=1 ;; esac
  grep -q "billboard for" "$W/A.out" && { echo "A drew a billboard it was not asked for"; fail=1; }
  grep -q "menu discovery written" "$W/B.out" || { echo "menu discovery did not run"; fail=1; }
  for r in A B; do
    grep -q "harness $r\] other game seen=true" "$W/$r.out" || { echo "$r never saw the other game"; fail=1; }
    grep -q "connects when a level loads" "$W/$r.out" || { echo "$r: no start-up line"; fail=1; }
    grep -q "level loaded: connecting" "$W/$r.out" || { echo "$r did not connect when the level loaded"; fail=1; }
    grep -q "LibrarianMP bridge .* session" "$W/$r/Mods/LibrarianMP/ipc/bridge.log" || { echo "$r: no bridge.log from the DLL"; fail=1; }
  done
  # The join flow: A hosted when its level loaded, B joined with Ctrl+F3, loaded A's save, and
  # only then got the replay (book 1, shelved by A meanwhile, skipped while loading) and was announced.
  grep -q "harness A\] shelved book1 while PlayerB is joining" "$W/A.out" || { echo "A did not shelve book 1 during the join"; fail=1; }
  # Book 6, shelved by A before B joined, is in the save B loads: the replay's "shelved" for it must
  # leave it as the save drew it, its floor copy with the actor hidden (0.3.60 showed the actor too).
  grep -q "harness A\] shelved book6 before PlayerB joined" "$W/A.out" || { echo "A did not shelve book 6 before the join"; fail=1; }
  line=$(grep "harness B\] book6 shelved before the join" "$W/B.out" || true); echo "$line"
  case "$line" in *"slot=true floorcopy=true hidden=true") ;; *) echo "B: the replay changed how book 6 is drawn in its slot"; fail=1 ;; esac
  # A spell's flight in the replay is skipped, like a throw's: its "shelved" follows.
  line=$(grep "harness B\] spell in a replay" "$W/B.out" || true); echo "$line"
  case "$line" in *"flown=0") ;; *) echo "B: a replayed spell was flown"; fail=1 ;; esac
  grep -q "hosting as #1" "$W/A.out" && grep -q "hosting as #1" "$W/B.out" || { echo "a game did not host when its level loaded"; fail=1; }
  grep -q "joined PlayerA's session as #2" "$W/B.out" || { echo "B did not join A"; fail=1; }
  grep -q "connect: PlayerB is joining" "$W/A.out" || { echo "A was not told that B is joining"; fail=1; }
  line=$(grep "joined: the latest state of PlayerA's library" "$W/B.out" || true); echo "$line"
  case "$line" in *"; "[1-9]*" events skipped while loading)"*) ;; *) echo "B did not skip A's events while loading"; fail=1 ;; esac
  # A hears of B only after B has loaded A's save and asked for the replay.
  r=$(grep -n "save sync: ready" "$W/B.out" | head -1 | cut -d: -f1); [ -n "$r" ] || { echo "B never said ready"; fail=1; }
  grep -q "joined PlayerB\|PlayerB joined" "$W/B.out" && { echo "B announced itself"; fail=1; }
  grep -q "Player[AB] left" "$W/A.out" "$W/B.out" && { echo "a player left"; fail=1; }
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
  line=$(grep "bridge dll" "$W/A.out" | head -1 || true); echo "$line"
  case "$line" in *"bridge dll "*" started"*) ;; *) fail=1 ;; esac
  # Test mode installs by itself; this fake release has no files, so the install must fail cleanly.
  grep -q "test mode: installing version 9.9.9" "$W/A.out" || { echo "A's test mode did not install"; fail=1; }
  grep -q "the update failed: the release has no" "$W/A.out" || { echo "A's failed install was not reported"; fail=1; }
  bl="$W/B/Mods/LibrarianMP/ipc/bridge.log"
  case $MODE in
    relay|restart) grep -q "relay: joining PlayerA's lobby" "$bl" && grep -q "linked to PlayerA through relay" "$bl" \
             || { echo "B did not join A through the relay"; fail=1; } ;;
    closed) grep -q "connect: could not join: the game is not taking new players" "$W/B.out" \
             || { echo "B was not refused while A took no new players"; fail=1; }
           grep -q "linked to .* through steam" "$bl" || { echo "B did not get in once A opened again"; fail=1; } ;;
    steam) grep -q "steam: joined lobby" "$bl" && grep -q "linked to .* through steam" "$bl" \
             || { echo "B did not join A through the Steam lobby"; fail=1; }
           grep -q "link Fake3" "$W/A/Mods/LibrarianMP/ipc/bridge.log" && { echo "A let a stranger in"; fail=1; }
           grep -q "Stranger" "$W/A.out" "$W/B.out" && { echo "a stranger's line reached a game"; fail=1; } ;;
    token|switch|restart-steam) grep -q "relay: joining PlayerA's lobby" "$bl" && grep -q "linked to PlayerA through steam" "$bl" \
             || { echo "B did not join A through the relay's introduction and play over Steam"; fail=1; } ;;
  esac
  if [ $MODE = restart-steam ]; then # Steam carried the traffic: the relay coming back must not move it
    grep -q "route steam -> relay" "$bl" && { echo "B left Steam when the relay restarted"; fail=1; }
  fi
  if [ $MODE = restart ] || [ $MODE = restart-steam ]; then
    grep -q "relay: introduced to PlayerA again" "$bl" && grep -q "room: back on the relay" "$bl" \
      || { echo "B did not come back through the restarted relay"; fail=1; }
    grep -q "is back on the relay" "$W/A/Mods/LibrarianMP/ipc/bridge.log" || { echo "A did not take B back"; fail=1; }
    [ "$(grep -c "relay: joining PlayerA's lobby" "$bl")" = 1 ] || { echo "B joined again from scratch"; fail=1; }
    grep -qE "lost the connection|host went silent|dropping" "$bl" "$W/A/Mods/LibrarianMP/ipc/bridge.log" && { echo "a player was dropped"; fail=1; }
  fi
  if [ $MODE = switch ] || [ $MODE = restart ] || [ $MODE = restart-steam ]; then
    [ $MODE = switch ] && {
    to_relay=$(grep -c "route steam -> relay" "$bl" || true); to_steam=$(grep -c "route relay -> steam" "$bl" || true)
    echo "B's route changes: to relay $to_relay, to Steam $to_steam"
    { [ "$to_relay" -ge 3 ] && [ "$to_steam" -ge 3 ]; } || { echo "B did not change routes as asked and when Steam went down"; fail=1; }
    }
    line=$(grep "harness B\] A kept moving" "$W/B.out" || true); echo "$line"
    dx=$(echo "$line" | sed -n 's/.*dx=\(-\?[0-9]*\) expected=\([0-9]*\).*/\1 \2/p')
    set -- $dx
    { [ -n "${1:-}" ] && [ "$1" -ge $(( $2 - 150 )) ] && [ "$1" -le $(( $2 + 20 )) ]; } || { echo "A's avatar did not keep up on B"; fail=1; }
  fi
  [ $fail = 0 ] && echo "game simulation ($MODE): OK" || { echo "game simulation ($MODE): FAILED"; exit 1; }
}
# stack: A carries every book at once (all in view, as the game shows several books in hand) for
# 26 s while walking. Each book's pose is streamed, so lines per second grow with the number of
# books but must stay flat over time, and each line must cost B a pose update only: B applies each
# pick-up once, its game work per second stays flat and small, and it shows the whole stack.
# (0.3.48: every line re-ran the pick-up on B, and B got slower and slower until unplayable.)
sim_stack() {
  W="$T/sim-stack"; rm -rf "$W"; mkdir -p "$W/steam"; secs=26
  for r in A B; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$W/$r/Mods/LibrarianMP/"
    hostafter=
    s=$secs; [ $r = A ] && s=$((secs + 2))
    echo '{"mode":"both","servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-stack","name":"Player'$r'","dev_mode":true,"config_version":4,"auto_update":"off","net_lib":"'$DLL'"'$hostafter'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    n=1; [ $r = B ] && n=2
    (cd "$W/$r" && env LMP_FAKE_NOFRIENDS=1 LMP_TEST_STACK=1 LMP_FAKE_STEAM="$W/steam" LMP_FAKE_STEAM_ID=7656119000000000$n LMP_TEST_LIB="$DLL" timeout $((s + 20)) lua5.4 "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $s > "$W/$r.out" 2>&1 &)
  done
  for i in $(seq 900); do grep -q "harness A\] save sync" "$W/A.out" 2>/dev/null && grep -q "harness B\] save sync" "$W/B.out" 2>/dev/null && break; sleep 0.1; done
  fail=0
  for f in "A] stack sent/s" "B] stack msgs/s" "B] stack work/s" "B] stack max work" "B] stack pickups" "B] stack shown"; do
    grep "harness $f" "$W/A.out" "$W/B.out" -h || { echo "missing: $f"; fail=1; }
  done
  grep -q "undefined global" "$W/A.out" "$W/B.out" && { grep -h "undefined global" "$W/A.out" "$W/B.out"; fail=1; }
  # flat: seconds 3-7 against the last five (the stack is picked up at 1 s); never a spike
  flat() { # name, numbers...: the last 5 s at most 1.3x seconds 3-7 (+slack), no second over 2x
    awk -v name="$1" -v slack="$2" '{ for (i = 3; i <= 7; i++) a += $i; for (i = NF - 5; i < NF; i++) b += $i
        for (i = 3; i < NF; i++) if ($i > mx) mx = $i
        ok = (b <= a * 1.3 + slack) && (mx <= a / 5 * 2 + slack)
        printf "%s: seconds 3-7 %d, last 5 %d, busiest second %d: %s\n", name, a, b, mx, ok ? "flat" : "GROWING"
        exit ok ? 0 : 1 }' <<< "$3"
  }
  sent=$(grep -h "harness A\] stack sent/s" "$W/A.out" | sed 's/.*: //'); flat "A lines sent" 10 "$sent" || fail=1
  msgs=$(grep -h "harness B\] stack msgs/s" "$W/B.out" | sed 's/.*: //'); flat "B lines handled" 10 "$msgs" || fail=1
  work=$(grep -h "harness B\] stack work/s" "$W/B.out" | sed 's/.*: //'); flat "B game work" 30 "$work" || fail=1
  # Each line is a pose update, not a pick-up: about a game call per book per frame (keeping it
  # shown), never a shelf search per line. 5 books at 30 frames: under 400 calls a second.
  echo "$work" | awk '{ for (i = 3; i < NF; i++) if ($i > 400) bad = 1 } END { exit bad }' \
    || { echo "B does too much game work per second while A carries books"; fail=1; }
  # Including the second A picks the stack up: with 62 bookcases, a full slot search per book
  # (0.3.53) costs over 300 reads there; the slot table one read of each bookcase, once.
  echo "$work" | awk '{ for (i = 1; i <= NF; i++) if ($i > 200) bad = 1 } END { exit bad }' \
    || { echo "B searches every bookcase when A picks books up"; fail=1; }
  line=$(grep -h "harness B\] stack pickups" "$W/B.out"); n=$(echo "$line" | sed -n 's/.*applied=\([0-9]*\).*/\1/p')
  [ "${n:-99}" -le 10 ] || { echo "B applied a pick-up $n times for 5 books"; fail=1; }
  # The top book goes into A's bag (hidden there) 5 s before the end: B hides it too.
  grep -q "harness B\] stack shown in A's hands=4 heights=4" "$W/B.out" || { echo "B does not show A's stack as A does"; fail=1; }
  grep -h "harness B\] stack book put in the bag" "$W/B.out"
  grep -q "harness B\] stack book put in the bag hidden=true" "$W/B.out" || { echo "B still shows the book A put in its bag"; fail=1; }
  grep -h "link .*broken\|route refused: gap" "$W/A/Mods/LibrarianMP/ipc/bridge.log" "$W/B/Mods/LibrarianMP/ipc/bridge.log" && fail=1
  [ $fail = 0 ] && echo "game simulation (stack): OK" || { echo "game simulation (stack): FAILED"; exit 1; }
}
for m in ${SIMS:-relay steam closed token switch restart restart-steam stack}; do if [ $m = stack ]; then sim_stack; else sim $m; fi; done
