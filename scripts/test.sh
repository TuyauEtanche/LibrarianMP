#!/usr/bin/env bash
# Tests: Go unit tests, then twelve sims (relay, closed, restart, code, stack, then cap4, cap6, cap2, cap12, build, dup, burst), most of them two simulated games (test/harness.lua) talking through a local relay.
# Both games run under lua5.4 with the bridge loaded in-process as a Lua C module (the DLL, built
# here as a Linux .so), as in the real game. Needs Go, gcc and lua5.4.
set -euo pipefail
cd "$(dirname "$0")/.."

# Serialize all full-suite runs: manual and automatic runs share this lock.
# Exit 75 means another run owns the test environment; it is not a test failure.
# Git Bash on Windows has no flock: skip the lock there rather than report "busy".
if command -v flock >/dev/null; then
  exec 9>"${TMPDIR:-/tmp}/lmp-regression-tests.lock"
  if ! flock -n 9; then
    echo "TEST BUSY: another regression suite is already running; skipping this run."
    exit 75
  fi
fi

# The sims need the relay ports. Something listening there is usually the owner testing by hand
# (a run the lock above cannot see): report busy, not a failure.
for port in 17999 17997; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
    echo "TEST BUSY: port $port is in use (a manual test run?); skipping this run."
    exit 75
  fi
done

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
# sim <mode>: one two-game run, A hosts and B joins it through the relay's lobby list (brokered
# with the one-time token); the relay carries the traffic.
#   relay    the plain run
#   closed   A takes no new players for its first 6 s: B finds no game, or is refused, and hosts
#            again until it gets in
#   restart  the relay is stopped for 3 s mid-play: nobody may be dropped, nothing lost
#   code     A's room is private: B finds no game with Ctrl+F3 (it is not listed), is refused a
#            wrong code, and gets in with A's code (typed in lower case, as a player might)
sim() {
  MODE=$1; W="$T/sim-$MODE"; rm -rf "$W"; mkdir -p "$W" # a repeated sim starts afresh
  EXTRA=""; BSECS=16; ASECS=18
  [ $MODE = closed ] && EXTRA="LMP_TEST_CLOSED_SECS=6"
  [ $MODE = relay ] && EXTRA="LMP_TEST_HEALTH_SECS=4"
  [ $MODE = code ] && EXTRA="LMP_TEST_CODEFILE=$W/code.txt"
  if [ $MODE = restart ]; then
    EXTRA="LMP_TEST_TRACK=1"; BSECS=44; ASECS=46
    # The relay is stopped for three seconds while both games play: nobody may be dropped.
    ( sleep 24; pkill -f "$T/relay -addr"; sleep 3
      LMP_PASSWORD=pw LMP_HEALTH_ADDR=127.0.0.1:17997 "$T/relay" -addr 127.0.0.1:17999 >> "$T/relay.log" 2>&1 & ) &
  fi
  for r in A B; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$W/$r/Mods/LibrarianMP/"
    # A asks to be shown as a picture: B must draw A as that billboard.
    model=; [ $r = A ] && model=',"model":"testpic"'
    [ $r = A ] && [ $MODE = code ] && model="$model"',"privacy":"private"'
    # B has testpic.png with no definition: the file name alone makes it a model.
    [ $r = B ] && cp mod/LibrarianMP/models/placeholder.png "$W/$r/Mods/LibrarianMP/models/testpic.png"
    net=',"net_lib":"'$DLL'"'; secs=$BSECS
    # Both games host when their level loads; B joins A with Ctrl+F3 (the harness presses it).
    hostafter=
    # A's network ends with its process (the bridge is inside it), and the Go threads make its
    # os.clock run ahead: keep it running a little longer so B still sees A at its end.
    [ $r = A ] && { net="$net"',"update_url":"http://127.0.0.1:17998/latest","auto_update":"test"'; secs=$ASECS; }
    echo '{"servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-'$MODE'","name":"Player'$r'","trace":true,"dev_mode":true,"config_version":6'$model$net$hostafter'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    (cd "$W/$r" && env $EXTRA LMP_TEST_LIB="$DLL" timeout $((secs + 20)) lua5.4 "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $secs > "$W/$r.out" 2>&1 &)
  done
  # Wait for both games to finish (each prints its save sync result last).
  for i in $(seq 900); do grep -q "harness A\] save sync" "$W/A.out" 2>/dev/null && grep -q "harness B\] save sync" "$W/B.out" 2>/dev/null && break; sleep 0.1; done
  fail=0
  # relay: the bridge's health lines (every 4 s here, every minute in the game) name the other player.
  if [ $MODE = relay ]; then
    for r in A B; do
      o=PlayerB; [ $r = B ] && o="host PlayerA"
      line=$(grep "health:   $o (open)" "$W/$r/Mods/LibrarianMP/ipc/bridge.log" | tail -1 || true); echo "$r $line"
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
    want="Hosting - 2/4 players"; [ $r = B ] && want="'s library - 2 players"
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
  joined_via="relay: joining PlayerA's lobby"; [ $MODE = code ] && joined_via="relay: joining a room by its code"
  grep -q "$joined_via" "$bl" && grep -q "room: linked to PlayerA" "$bl" \
    || { echo "B did not join A through the relay"; fail=1; }
  if [ $MODE = code ]; then
    grep -q "hosting through the relay" "$W/A/Mods/LibrarianMP/ipc/bridge.log" && grep -q "(private true)" "$W/A/Mods/LibrarianMP/ipc/bridge.log" \
      || { echo "A's room was not private"; fail=1; }
    grep -q "connect: no open game found" "$W/B.out" || { echo "B found A's private room in the list"; fail=1; }
    grep -q "connect: could not join: no open room has this code" "$W/B.out" || { echo "B's wrong code was not refused"; fail=1; }
    # B uses the Multiplayer menu (mod/.../menu.lua): the code field shows the code with its dash, a
    # refusal is shown in the menu, and the menu closes once B is in A's library.
    grep -q "menu: wrong code typed, field shows ZZZ-ZZZ" "$W/B.out" || { echo "the menu's code field did not format the code"; fail=1; }
    grep -q "menu: wrong code says: Could not join: no open room has this code" "$W/B.out" || { echo "the menu did not show the refusal"; fail=1; }
    grep -qE "menu: joined with A's room code, field shows [A-Z0-9]{3}-[A-Z0-9]{3}$" "$W/B.out" || { echo "B did not join through the menu"; fail=1; }
    grep -q "menu open after joining=false" "$W/B.out" || { echo "the menu stayed open after joining"; fail=1; }
    grep -q "relay: join refused: bad_code" "$bl" || { echo "the relay did not refuse the wrong code"; fail=1; }
    [ "$(grep -c "relay: joining PlayerA's lobby" "$bl")" = 0 ] || { echo "B joined A by lobby id"; fail=1; }
  fi
  if [ $MODE = closed ]; then
    grep -qE "connect: (could not join: the game is not taking new players|no open game found)" "$W/B.out" \
      || { echo "B got in while A took no new players"; fail=1; }
  fi
  if [ $MODE = restart ]; then
    grep -q "relay: introduced to PlayerA again" "$bl" && grep -q "room: back on the relay" "$bl" \
      || { echo "B did not come back through the restarted relay"; fail=1; }
    grep -q "is back on the relay" "$W/A/Mods/LibrarianMP/ipc/bridge.log" || { echo "A did not take B back"; fail=1; }
    [ "$(grep -c "relay: joining PlayerA's lobby" "$bl")" = 1 ] || { echo "B joined again from scratch"; fail=1; }
    grep -qE "lost the connection|host went silent|dropping" "$bl" "$W/A/Mods/LibrarianMP/ipc/bridge.log" && { echo "a player was dropped"; fail=1; }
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
  W="$T/sim-stack"; rm -rf "$W"; mkdir -p "$W"; secs=26
  for r in A B; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"; cp -r mod/LibrarianMP/models "$W/$r/Mods/LibrarianMP/"
    hostafter=
    s=$secs; [ $r = A ] && s=$((secs + 2))
    echo '{"servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-stack","name":"Player'$r'","dev_mode":true,"config_version":6,"auto_update":"off","net_lib":"'$DLL'"'$hostafter'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    (cd "$W/$r" && env LMP_TEST_STACK=1 LMP_TEST_LIB="$DLL" timeout $((s + 20)) lua5.4 "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $s > "$W/$r.out" 2>&1 &)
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
  grep -h "link .*broken\|open refused: gap" "$W/A/Mods/LibrarianMP/ipc/bridge.log" "$W/B/Mods/LibrarianMP/ipc/bridge.log" && fail=1
  [ $fail = 0 ] && echo "game simulation (stack): OK" || { echo "game simulation (stack): FAILED"; exit 1; }
}
# sim_cap <name> <joiners> <host max_players or ""> [dup|build]: the capacity, build and player-id
# checks. Game A hosts a private room; J1..Jn each join it by code, 3 s apart (harness LMP_TEST_CAP).
#   cap4   default capacity: A and 3 joiners get in, the 4th joiner is refused with "full"
#   cap6   max_players 6 (untested size): A and 5 joiners get in, the 6th is refused
#   cap2   max_players 2: A and 1 joiner get in, the 2nd is refused
#   cap12  max_players 12: the safety ceiling (8) applies; the host sees both numbers
#   build  the joiner's game build differs from the host's: refused before any save moves
#   burst  5 joiners ask at the same instant for 3 seats: exactly 3 get in, the others are refused "full"
#   dup    two joiners share one player id: the second is refused, never replacing the first
sim_cap() {
  NAME=$1; N=$2; MAXP=$3; KIND=${4:-}; W="$T/sim-$NAME"; rm -rf "$W"; mkdir -p "$W"; secs=$((3 * N + 16))
  [ "$NAME" = burst ] && secs=60 # three joins load the host's save at once: slower than one by one
  roles="A"; for i in $(seq $N); do roles="$roles J$i"; done
  for r in $roles; do
    mkdir -p "$W/$r/Mods/LibrarianMP/ipc"
    extra=; [ $r = A ] && extra=',"privacy":"private"'
    [ $r = A ] && [ -n "$MAXP" ] && extra="$extra"',"max_players":'$MAXP
    echo '{"servers":[{"server":"127.0.0.1:17999","tls":false}],"password":"pw","room":"t-'$NAME'","name":"Player'$r'","dev_mode":true,"config_version":7,"auto_update":"off","net_lib":"'$DLL'"'$extra'}' \
      > "$W/$r/Mods/LibrarianMP/config.json"
    [ "$KIND" = dup ] && case $r in J1|J2) echo 4242424243 > "$W/$r/Mods/LibrarianMP/player-id.txt" ;; esac
    b=; if [ "$KIND" = build ]; then b=LMP_BUILD=host-build; [ $r = J1 ] && b=LMP_BUILD=other-build; fi
    st=; [ "$NAME" = burst ] && st=LMP_TEST_STAGGER=0
    (cd "$W/$r" && env $b $st LMP_TEST_CAP=1 LMP_TEST_CODEFILE="$W/code.txt" LMP_TEST_LIB="$DLL" timeout $((secs + 25)) lua5.4 "$ROOT/test/harness.lua" "$ROOT/mod/LibrarianMP/Scripts" $r $secs > "$W/$r.out" 2>&1 &)
  done
  for i in $(seq 1200); do
    all=1; for r in $roles; do grep -q "harness $r\] cap done" "$W/$r.out" 2>/dev/null || all=0; done
    [ $all = 1 ] && break; sleep 0.1
  done
  fail=0; joined=0; refused=0
  for r in $roles; do
    line=$(grep -h "harness $r\] cap:" "$W/$r.out" || true); echo "$line"
    [ -n "$line" ] || { echo "$r: no result"; fail=1; continue; }
    grep -q "undefined global" "$W/$r.out" && { grep "undefined global" "$W/$r.out"; fail=1; }
    [ $r = A ] && continue
    case "$line" in *"joined=true"*) joined=$((joined + 1)) ;; *) refused=$((refused + 1)); case "$line" in *"opened=0"*) ;; *) echo "$r: a refused player already moved a save"; fail=1 ;; esac ;; esac
  done
  hp=$(grep -h "harness A\] cap panel" "$W/A.out" || true); echo "$hp"
  want_j=; want_why=; want_panel=
  case $NAME in
    cap4)  want_j=3; want_why="is full"; want_panel="OK  Hosting - 4/4 players | " ;;
    cap6)  want_j=5; want_why="is full"; want_panel="OK  Hosting - 6/6 players (untested size) | " ;;
    burst) want_j=3; want_why="is full"; want_panel="OK  Hosting - 4/4 players | " ;;
    cap2)  want_j=1; want_why="is full"; want_panel="OK  Hosting - 2/2 players | " ;;
    cap12) want_j=1; want_why=; want_panel="OK  Hosting - 2/8 players (untested size) | " ;;
    build) want_j=0; want_why="different version"; want_panel="OK  Hosting - 1/4 players" ;;
    dup)   want_j=1; want_why="already uses your player id"; want_panel="OK  Hosting - 2/4 players" ;;
  esac
  [ "$joined" = "$want_j" ] || { echo "$NAME: $joined joined, expected $want_j"; fail=1; }
  [ -z "$want_why" ] || [ "$refused" = $((N - want_j)) ] || { echo "$NAME: $refused refused, expected $((N - want_j))"; fail=1; }
  [ -z "$want_why" ] || grep -h "harness J.*\] cap:" "$W"/J*.out | grep -q "refusal=.*$want_why" || { echo "$NAME: no refusal saying '$want_why'"; fail=1; }
  [ $NAME != cap12 ] || case "$hp" in *"Capacity 12 requested, 8 allowed by the mod's safety limit"*) ;; *) echo "cap12: the host is not told its request was lowered"; fail=1 ;; esac
  case "$hp" in *"$want_panel"*) ;; *) echo "$NAME: host panel is not '$want_panel'"; fail=1 ;; esac
  # (the relay refuses a build mismatch itself; the host's own build check is covered by the Go tests)
  [ $NAME = dup ] && ! grep -q "refused .*duplicate_id" "$W/A/Mods/LibrarianMP/ipc/bridge.log" && { echo "dup: the host did not log the refusal"; fail=1; }
  [ $fail = 0 ] && echo "game simulation ($NAME): OK" || { echo "game simulation ($NAME): FAILED"; exit 1; }
}

for m in ${SIMS:-relay closed restart code stack cap4 cap6 cap2 cap12 build dup burst}; do
  case $m in
    stack) sim_stack ;;
    cap4) sim_cap cap4 4 "" ;;
    cap6) sim_cap cap6 6 6 ;;
    cap2) sim_cap cap2 2 2 ;;
    cap12) sim_cap cap12 1 12 ;;
    build) sim_cap build 1 "" build ;;
    dup) sim_cap dup 2 "" dup ;;
    burst) sim_cap burst 5 "" ;;
    *) sim $m ;;
  esac
done
