# LibrarianMP — notes for Claude

Online co-op mod for Librarian: Tidy Up the Arcane Library! (UE 5.5, UE4SS Lua: an experimental
build, `package/ue4ss`; stable 3.0.1 does not support UE 5.5 and never loads the mod). README.md
has the layout: read only the part you need.

This file loads on every session, so it holds only what applies to almost all work. The detailed
rules live in skills (`.claude/skills/`) that load when their area comes up. Open the matching
skill **before** changing code in that area.

| Working on | Skill |
| --- | --- |
| Lua in `mod/LibrarianMP/Scripts` (game thread, UE4SS safety, books, perf, config, roles) | `lmp-lua-mod` |
| Menus, panels, the UI pak (`ui/`, `ui.lua`, docs/ui-kit.md) | `lmp-ui` |
| A game class, function or property (instead of reading docs/game-classes.txt) | `lmp-game-api` |
| `bridge/` (Go DLL, rooms, links, updater, relaunch) | `lmp-bridge` |
| `relay/` | `lmp-relay` |
| Running or debugging tests, adding a sim | `lmp-test` |
| Versions, CHANGELOG, pushing to `test` | `lmp-ship` |

Agents (`.claude/agents/`) do heavy reading in their own context and return a short answer:
`dump-researcher` for how the game's Blueprints behave (full dumps outside the repo), and
`bridge-log-triage` for bridge.log files from a real session.

## The plan
docs/PLAN.md is the authoritative roadmap and sets the direction for all new work. Where it
conflicts with these notes or a skill, the plan wins. Don't read it whole: read its "Suggested
order of work" (§13), then the sections the current step names (numbered `##` headings: grep
them). Consult it before any significant feature; respect the agreed architecture; when work
materially changes the plan, update it in the same commit, mark finished steps in one line, record
newly found limits, and never silently drop an agreed requirement. Update the skill whose rules
changed too.

## Architecture in brief (the detail is in the plan)
- LibrarianMP is an existing, working mod that evolves in increments. Inspect the current code
  before adding or replacing anything; don't rewrite a working system to match a name or an
  abstraction. Prefer small testable steps.
- Player limit: 4 by default, host included, and the host can set any supported number of 2 or more by hand (not unlimited); the effective capacity is the lowest of the host's `max_players`, the relay's `LMP_MAX_PLAYERS` and a safety ceiling (plan §9.1); read that one value, never a literal 4, and label sizes above 4 untested. The host is authoritative for shared library state:
  clients request, the host validates and commits, the relay only forwards and brokers. (Today
  books and shelves are still peer-applied: authority is milestone M2, so don't describe it as
  built.)
- LAN and online share one gameplay protocol; only the transport differs. Matchmaking (finding a
  room) is separate from the gameplay transport.
- Cooperative progression has two modes, a fresh library and an imported single-player save. A
  cooperative library is always a separate save: never overwrite or modify a single-player save,
  and never ship an importer that can lose progress.
- Don't assume game internals: look up the real class, function, property or save behaviour
  (lmp-game-api, dump-researcher), keep verified facts apart from hypotheses, and record
  uncertainty in the plan or docs/game-notes.md.

## Always
- **Only touch game objects on the game thread** (the character tick hook, `LMP_Tick`, or
  `ExecuteInGameThread`), never from async or keybind callbacks. The details are in lmp-lua-mod.
- Every Lua module shares one environment. Top-level functions and tables have no `local`.
- Prefer the game's own functions to Lua copies of their effects: they are cheaper and stay
  correct.
- Read only the latest CHANGELOG.md section, never the whole file.
- Every change that ships bumps versions as lmp-ship says. Docs and tooling changes don't
  (put "(no release)" in the commit title).
- Credit only TuyauEtanche in commits and PRs, never a real name or email.
- Never commit real relay addresses, passwords, LAN IPs or player names. They live in
  `local/friend-config.json` and `relay/.env` (both gitignored). Never commit decompiled game
  code, nor quote decompiled Blueprints beyond a signature (the repo is public).
- When you ship a build, tell the owner the version number and the commit code.

## Testing and workflow
- During development run `bash scripts/test-changed.sh` (it picks the checks a change needs;
  details in lmp-test). Before declaring any code task complete, run the full
  `bash scripts/test.sh` and fix every failure: a selective run never replaces it.
- Optional: `bash scripts/change-report.sh` shows branch, changed files and version consistency
  in one call, when you need that state.
- Before a substantial task, run `python3 scripts/efficiency-report.py --guidance` and apply what
  is relevant. It reads this machine's transcripts only (elsewhere it prints one line). Its
  thresholds are signals, not proof of waste: never skip investigation or tests to save tokens,
  and never copy prompts, code or transcript content into reports or docs.
- Read targeted excerpts (source, skill and plan sections), not whole files or trees. Keep
  successful command output short.
