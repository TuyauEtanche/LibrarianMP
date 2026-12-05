---
name: lmp-game-api
description: Find a class, function or property of Librarian (the game) for LibrarianMP without reading the 113 KB docs/game-classes.txt dump. Use whenever code needs a game method, property name or signature.
---

# Game classes lookup

Never open `docs/game-classes.txt` whole. Use the script (run from anywhere in the repo):

```
.claude/skills/lmp-game-api/scripts/lookup.sh 'InsertBook|BookDetached'   # matches, with class and section
.claude/skills/lmp-game-api/scripts/lookup.sh --class BP_BookCase_C        # one class's own members
.claude/skills/lmp-game-api/scripts/lookup.sh --list                       # classes in the dump
```

Output lines read `Class [owning section]  func Name(params)`: the section is the class that
declares it (a parent shows up as its own section).

- How the game's books and bookcases *behave* (what a function does, when it acts): read the
  matching section of `docs/game-notes.md` (it has `##` headings: grep them first).
- Not in either file, or a question about Blueprint logic: hand it to the `dump-researcher` agent,
  which searches the full dumps outside the repo and returns a short answer.
- Prefer the game's own functions to copies of their effects in Lua.
- Never commit decompiled Blueprints or quote them beyond a signature: the repo is public.
