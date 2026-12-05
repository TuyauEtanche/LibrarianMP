---
name: lmp-test
description: How to run and debug LibrarianMP's tests (scripts/test.sh): the eight sims, fake Steam, test hooks, flaky sims, Ghost, and getting lua5.4 in a cloud session. Use when running tests, adding a sim or test, or chasing a test failure.
---

# LibrarianMP tests

- No `lua5.4`? Run `.claude/skills/lmp-test/scripts/build-lua.sh` (builds it from third_party/lua-5.4.7 into ~/.local/bin; nothing to install).
- To keep output short, run `scripts/test.sh 2>&1 | tail -40`. Each sim ends with `game simulation (<sim>): OK`,
  and the script stops at the first one that fails: the lines just above its `FAILED` say why. To rerun
  only the failing one, use `SIMS="<sim>" scripts/test.sh`.

## Notes
- `scripts/test.sh`: Go tests and two fake games (test/harness.lua) through a local relay in eight
  sims. In each, both games host when their level loads and B joins A with Ctrl+F3 (the harness
  presses it once B hosts); before B joins, A shelves book 6 (in the save B loads: the replay must leave its floor copy as is);
  while B loads A's save, A shelves book 1, which B must get from the
  replay, inserted once. Sims: `relay` (no Steam), `steam` (fake Steam, friends visible), `closed`
  (as steam, but A takes no new players for 6 s: B is refused and hosts until it gets in), `token` (friends hidden: relay-
  brokered, Steam route, token enforced) and `switch` (token plus route flips and a Steam outage,
  asserting no lost lines), `restart` and `restart-steam` (the relay is stopped for 3 s mid-play,
  the player on the relay / on Steam: nobody may be dropped) and `stack` (A carries all books for
  26 s: lines and game work per second on B stay flat, pick-ups applied once; `LMP_TEST_STACK=1`), each under `lua5.4` with the bridge in-process (the DLL built as a
  Linux .so; `steam_fake.go` fakes Steam through a shared folder, env `LMP_FAKE_STEAM*`).
  Route/outage hooks (`net_set`, `LMP_TEST_ROUTES_*`, `LMP_TEST_OUTAGE`, both on B's frames) work
  under `dev_mode` only. A flaky sim is a bug until shown otherwise: loop it (`SIMS="steam steam ..."`
  with `KEEP=1`) and read both bridge.log files; 0.3.48 found two real races that way.
  Ghost (`tools/ghost`) is a real-relay client for manual runs. Both connect when their level loads; the harness waits until they see each other
  before its script starts, and paces frames on real time through the DLL's `now`/`sleep` (never
  busy-wait on `os.clock`: it counts CPU time, which the bridge's threads push ahead). Steam can
  only be tested on Windows with Steam running.
- No `lua5.4` in a cloud session? Build one from `third_party/lua-5.4.7` with a 15-line `main()`
  that sets `arg` and runs the script (gcc is there); no package install needed.

