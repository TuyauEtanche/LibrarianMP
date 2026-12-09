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
docs/PLAN.md sets the direction for all new work. Where it conflicts with these notes or a skill,
the plan wins. Don't read it whole: read its "Suggested order of work", then the sections the
current step names (it has `##` headings: grep them). When a step lands, tick it off there in one
line and update the skill whose rules changed in the same commit.

## Always
- **Only touch game objects on the game thread** (the character tick hook, `LMP_Tick`, or
  `ExecuteInGameThread`), never from async or keybind callbacks. The details are in lmp-lua-mod.
- Every Lua module shares one environment. Top-level functions and tables have no `local`.
- Prefer the game's own functions to Lua copies of their effects.
- Read only the latest CHANGELOG.md section, never the whole file.
- Every change that ships bumps versions as lmp-ship says. Docs and tooling changes don't
  (put "(no release)" in the commit title).
- Credit only TuyauEtanche in commits and PRs, never a real name or email.
- Never commit real relay addresses, passwords, LAN IPs or player names. They live in
  `local/friend-config.json` and `relay/.env` (both gitignored). Never commit decompiled game code.
- When you ship a build, tell the owner the version number and the commit code.

## Testing
- Use `bash scripts/test-changed.sh` during development for change-appropriate checks.
- Before declaring any code task complete, run `bash scripts/test.sh` and resolve
  any failures. Selective checks do not replace the full regression suite.

## Efficient workflow
- At the start of a task, run `bash scripts/change-report.sh` to understand the
  branch and existing working-tree changes, then run
  `python3 scripts/efficiency-report.py --guidance` and apply relevant findings (it prints a
  one-line notice and nothing else where there are no local transcripts, e.g. in the cloud).
  Do not dump entire source files or directory trees just to establish project state.
- Read only the source files, skill sections and plan sections relevant to the task.
  Prefer targeted searches and excerpts over reading entire large files.
- During development, use `bash scripts/test-changed.sh`. Its full logs are kept
  locally; inspect them only when a check fails or more detail is needed.
- Keep command output concise. Do not print successful test logs in full.

## Efficiency feedback

- Before substantial tasks, run
  `python3 scripts/efficiency-report.py --guidance`.
- Use its findings to reduce avoidable repeated commands, oversized tool
  output, unnecessary file rereads, and preventable command errors.
- Prefer targeted searches and excerpts; keep successful command output short.
- Do not skip necessary investigation, implementation, or regression tests
  merely to reduce token usage.
- Treat diagnostic thresholds as review signals, not proof of waste.
- The report analyzes local aggregate transcript metrics; never copy prompts,
  source code, or private transcript contents into reports or documentation.
