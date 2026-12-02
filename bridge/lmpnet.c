//go:build dll

// Lua entry point of LibrarianMP-Net.dll. UE4SS does not export the Lua API, so the DLL carries
// its own copy of Lua 5.4.7 (the version UE4SS 3.0.1 embeds) and uses it on the game's Lua
// state, as the Archipelago mod's lua-apclientpp.dll does. Keep this to calls that read the
// arguments and push numbers: they allocate nothing and so never run this copy's collector.
//
//   lmp = package.loadlib(path, "luaopen_lmpnet")
//   lmp(op, a, b, c) -> integer   (see lmpCall in dll.go)

#include "lua.h"
#include "_cgo_export.h"

#ifdef _WIN32
#define LMP_EXPORT __declspec(dllexport)
#else
#define LMP_EXPORT __attribute__((visibility("default")))
#endif

LMP_EXPORT int luaopen_lmpnet(lua_State *L) {
    const char *a[4] = {"", "", "", ""};
    for (int i = 0; i < 4; i++)
        if (lua_type(L, i + 1) == LUA_TSTRING) a[i] = lua_tolstring(L, i + 1, NULL);
    lua_pushinteger(L, lmpCall((char *)a[0], (char *)a[1], (char *)a[2], (char *)a[3]));
    return 1;
}
