---
name: lmp-ship
description: Ship a LibrarianMP change to the test branch: rebase onto test, bump the right versions, write the CHANGELOG section, run the tests, push, and report the version and commit. Use whenever work is ready to ship, or to check which versions a change needs.
---

# Shipping LibrarianMP

Finished, tested work goes straight to the `test` branch. Each new version there publishes a
pre-release `v<version>-test`, which the owner's game installs by itself (`"auto_update": "test"`).
The owner merges `test` into `main` for full releases (friends update from `main`); never push to
`main`.

## Steps

1. `git fetch origin test` and rebase or merge onto `origin/test`.
2. Run `.claude/skills/lmp-ship/scripts/bump.sh` with no arguments: it prints every version and
   warns (`!!`) about a bump the changed files need.
3. Bump, with the same script:
   - Mod-only change (mod/, ui/): `bump.sh <next mod version>`. No new DLL.
   - Any change in bridge/: `bump.sh <next mod version> <next net version>`. That sets `NET_VERSION`
     (main.lua) and `NetVersion` (bridge/main.go) together. The DLL file name carries the version.
   - relay/ changed: bump `Version` in relay/server.go by hand. The relay ships by redeploying it,
     not through the mod updater.
   - The UI pak changed in a way Lua depends on: bump `PakVersion` and `PAK_VERSION` together
     (ui/BUILDING.md); only TuyauEtanche rebuilds the pak.
   - Config keys changed meaning: bump `CONFIG_VERSION` and extend `migrate_config` (config.lua).
   - Docs/tooling only (docs/, .claude/, scripts with no behaviour change): no bump, no release.
     Say "(no release)" in the commit title.
4. Fill in the CHANGELOG section that `bump.sh` added. The first line is the versions. Then one bullet
   per player-visible change, in plain words. Read only the latest existing section for the house style,
   never the whole file.
5. Run `scripts/test.sh` (see the lmp-test skill). Everything must pass. A flaky sim is a bug.
6. Commit with the title `<version>: <summary>`, credit only TuyauEtanche, and push to `test`.
7. Tell the owner the **version number and the commit code** (short hash), so they can check that
   it appears in the game's menu.

## Never commit

Real relay addresses, passwords, LAN IPs or player names. They live in `local/friend-config.json`
and `relay/.env` (both gitignored). Never commit decompiled game code either.
