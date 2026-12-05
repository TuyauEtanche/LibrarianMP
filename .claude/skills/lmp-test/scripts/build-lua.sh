#!/usr/bin/env bash
# Build a lua5.4 interpreter from the repo's Lua 5.4.7 sources into ~/.local/bin (cloud sessions
# have gcc but no lua5.4). Prints the path. Safe to run again: it skips the build when one exists.
set -euo pipefail
ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
BIN="$HOME/.local/bin/lua5.4"
if command -v lua5.4 >/dev/null; then command -v lua5.4; exit 0; fi
if [ -x "$BIN" ]; then echo "$BIN (add ~/.local/bin to PATH)"; exit 0; fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
cat > "$W/main.c" <<'C'
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
#include <stdio.h>
int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: lua5.4 script.lua [args]\n"); return 1; }
  lua_State *L = luaL_newstate(); luaL_openlibs(L);
  lua_createtable(L, argc, 1);
  for (int i = 0; i < argc; i++) { lua_pushstring(L, argv[i]); lua_rawseti(L, -2, i - 1); }
  lua_setglobal(L, "arg");
  int n = 0;
  if (luaL_loadfile(L, argv[1]) == LUA_OK) {
    for (int i = 2; i < argc; i++, n++) lua_pushstring(L, argv[i]);
    if (lua_pcall(L, n, 0, 0) == LUA_OK) { lua_close(L); return 0; }
  }
  fprintf(stderr, "lua5.4: %s\n", lua_tostring(L, -1)); lua_close(L); return 1;
}
C
SRC="$ROOT/third_party/lua-5.4.7"
gcc -O2 -DLUA_USE_LINUX -I"$SRC" -o "$W/lua5.4" "$W/main.c" $(ls "$SRC"/*.c | grep -v -e '/lua\.c$' -e '/luac\.c$') -lm -ldl -Wl,-E
mkdir -p "$(dirname "$BIN")"; mv "$W/lua5.4" "$BIN"
echo "$BIN (add ~/.local/bin to PATH: export PATH=\$HOME/.local/bin:\$PATH)"
