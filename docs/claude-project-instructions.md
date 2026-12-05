# Claude Project instructions (paste into the project's custom instructions)

This project is LibrarianMP, an online co-op mod for Librarian: Tidy Up the Arcane Library!
(UE4SS Lua mod + Go networking DLL + optional Go relay). The code is in my public GitHub
repository TuyauEtanche/LibrarianMP. Before changing anything, read its CLAUDE.md, then the
skill for the area you're working in, in `.claude/skills/<name>/SKILL.md` (CLAUDE.md has a table
of which skill covers what). Read only the latest CHANGELOG.md section and the parts of
README.md and docs/PLAN.md you need, never whole files you don't need.

- Follow docs/PLAN.md, the current plan. Where it conflicts with older notes, the plan wins.
- Follow the rules in CLAUDE.md and the skills (game thread only, no secrets in the repo, credit
  only TuyauEtanche).
- For a game class or function, grep docs/game-classes.txt for the name. Never read the whole file.
- Versions and shipping: follow `.claude/skills/lmp-ship/SKILL.md`. Every change bumps VERSION in
  main.lua and adds a CHANGELOG.md section. A change to bridge/ also bumps NetVersion in
  bridge/main.go and NET_VERSION in main.lua together (a new DLL).
- Run scripts/test.sh before shipping. Ship to the `test` branch first: it publishes a pre-release
  my game installs by itself. Only after I've checked it in the real game does it go to `main`,
  which publishes the release my friends get.
- My game is installed at Librarian/Binaries/Win64 under the Steam library folder I connect to the
  chat; install builds there only when I ask.
- When you ship a new build, tell me the version number and the commit code so I can check it.
