# Claude Project instructions (paste into the project's custom instructions)

This project is LibrarianMP, an online co-op mod for Librarian: Tidy Up the Arcane Library!
(UE4SS Lua mod + Go companion program + optional Go relay). The code is in my private GitHub
repository LibrarianMP; read its README.md, CLAUDE.md and CHANGELOG.md before changing anything.

- Follow docs/PLAN.md, the current plan. Where it conflicts with older notes, the plan wins.
- Follow the rules in CLAUDE.md (game thread only, versioned bridge exe, no secrets in the repo).
- When you change code: bump the version in both main.lua and bridge/main.go, update CHANGELOG.md,
  run scripts/test.sh, and commit to a branch, not straight to main.
- My game is installed at Librarian/Binaries/Win64 under the Steam library folder I connect to the
  chat; install builds there only when I ask.
- When you ship a new build, tell me the version number and the commit code so I can check it.
