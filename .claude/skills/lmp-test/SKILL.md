---
name: lmp-test
description: How to run and debug LibrarianMP's tests (scripts/test.sh, and the selective scripts/test-changed.sh): the twelve sims, test hooks, flaky sims, Ghost, and getting lua5.4 in a cloud session. Use when running tests, adding a sim or test, or chasing a test failure.
---

# LibrarianMP tests

- No `lua5.4`? Run `.claude/skills/lmp-test/scripts/build-lua.sh` (builds it from third_party/lua-5.4.7 into ~/.local/bin; nothing to install).
- To keep output short, run `scripts/test.sh 2>&1 | tail -40`. Each sim ends with `game simulation (<sim>): OK`,
  and the script stops at the first one that fails: the lines just above its `FAILED` say why. To rerun
  only the failing one, use `SIMS="<sim>" scripts/test.sh`.

## Notes
- `scripts/test.sh`: Go tests and two fake games (test/harness.lua) through a local relay in four
  sims. In each, both games host when their level loads and B joins A through the relay with Ctrl+F3
  (the harness presses it once B hosts); before B joins, A shelves book 6 (in the save B loads: the
  replay must leave its floor copy as is); while B loads A's save, A shelves book 1, which B must
  get from the replay, inserted once. Sims: `relay` (the plain run, with health lines every 4 s),
  `closed` (A takes no new players for 6 s: B finds no game or is refused, and hosts until it gets
  in), `restart` (the relay is stopped for 3 s mid-play: nobody may be dropped), `code` (A's room is
  private: B finds nothing with Ctrl+F3, is refused a wrong code, gets in with A's code, handed
  over in a file by `LMP_TEST_CODEFILE`) and `stack` (A
  carries all books for 26 s: lines and game work per second on B stay flat, pick-ups applied once;
  `LMP_TEST_STACK=1`), each under `lua5.4` with the bridge in-process (the DLL built as a Linux
  .so). Seven more sims (`sim_cap`, `LMP_TEST_CAP=1`: no book scenario; A hosts a private room, games
  J1..Jn join it by code 3 s apart and report `cap:` lines) check the player limit and identity:
  `cap4` (3 joiners in, the 4th refused "full"), `cap6`, `cap2`, `cap12` (safety ceiling: the host
  sees "Capacity 12 requested, 8 allowed"), `build` (`LMP_BUILD` differs: refused before any save
  moves) `dup` (two joiners share a `player-id.txt`: the second is refused) and `burst` (5 joiners at the same instant, `LMP_TEST_STAGGER=0`, for 3 seats: exactly 3 get in; it fails on the old h.count()-only check). The Windows shell
  has no Go or lua5.4: run the suite in WSL (`wsl -d Ubuntu -- bash <repo>/scripts/test.sh`, with
  `WSLENV=SIMS:KEEP` to pass `SIMS`/`KEEP`). The `net_set` hook (closing the door) works under `dev_mode` only. A flaky sim is a bug
  until shown otherwise: loop it (`SIMS="relay relay ..."` with `KEEP=1`) and read both
  bridge.log files; 0.3.48 found two real races that way.
  Ghost (`tools/ghost`) is a real-relay client for manual runs. Both connect when their level loads; the harness waits until they see each other
  before its script starts, and paces frames on real time through the DLL's `now`/`sleep` (never
  busy-wait on `os.clock`: it counts CPU time, which the bridge's threads push ahead).

## Selective development checks

- Run it with `bash scripts/test-changed.sh`. It needs Bash 4.4+ (Linux, WSL, Git Bash, CI);
  macOS's bash 3.2 is not supported and the script stops with a message.
- On the owner's machine only, a Claude Stop hook also runs it (`.claude/hooks/stop-check.sh`,
  wired in `settings.local.json`; both are local and not in the repo, so other clones and
  cloud sessions don't have it). The hook fingerprints the working tree and skips repeating a
  successful run for identical changes in the same Claude session. It blocks a stop at most 3
  times in a row on failures, then lets Claude stop and report. A run past 570 s, or a busy
  suite (exit 75: the lock is held or port 17999/17997 is in use, usually the owner testing),
  never blocks.
- Bridge changes run `go test ./...` in `bridge/`.
- Relay changes run `go vet ./...` and `go test -count=1 ./...` in `relay/`.
- Lua production changes and Lua unit-test changes run all four Lua unit tests.
- Changes to the simulation harness, test/build scripts, vendored dependencies, or
  unclassified files trigger the full suite.
- Documentation-only changes skip tests.

## Completion requirement

The full `bash scripts/test.sh` (Go tests, Lua unit tests, the native bridge build and all
sims) must pass before a code task is complete; a selective run never counts (CLAUDE.md, "Testing and
workflow").

## Efficient test output

- `scripts/test-changed.sh` stores complete output in `/tmp/lmp-tests.*.log`.
- Successful runs show a concise summary and the log path.
- Failed runs show the last 60 lines and preserve the complete log for diagnosis.
- Use the printed log path to inspect more context; do not rerun a successful test
  merely to recover its output.
