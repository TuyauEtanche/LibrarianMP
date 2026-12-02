//go:build dll

// Lua entry point of LibrarianMP-Net.dll. UE4SS does not export the Lua API, so the DLL carries
// its own copy of Lua 5.4.7 (the version UE4SS 3.0.1 embeds) and uses it on the game's Lua
// state, as the Archipelago mod's lua-apclientpp.dll does. Keep this to calls that read the
// arguments and push numbers: they allocate nothing and so never run this copy's collector.
//
//   lmp = package.loadlib(path, "luaopen_lmpnet")
//   lmp("start", ipc_dir, session, config_path)  -> 0 ok, 1 config error, 2 bad arguments
//   lmp("stop")                                  -> 0

#include <string.h>
#include "lua.h"
#include "_cgo_export.h"

#ifdef _WIN32
#define LMP_EXPORT __declspec(dllexport)
#else
#define LMP_EXPORT __attribute__((visibility("default")))
#endif

LMP_EXPORT int luaopen_lmpnet(lua_State *L) {
    const char *op = lua_type(L, 1) == LUA_TSTRING ? lua_tolstring(L, 1, NULL) : "";
    if (strcmp(op, "start") == 0) {
        if (lua_type(L, 2) != LUA_TSTRING || lua_type(L, 3) != LUA_TSTRING || lua_type(L, 4) != LUA_TSTRING) {
            lua_pushinteger(L, 2);
            return 1;
        }
        lua_pushinteger(L, lmpStart((char *)lua_tolstring(L, 2, NULL), (char *)lua_tolstring(L, 3, NULL),
            (char *)lua_tolstring(L, 4, NULL)));
        return 1;
    }
    if (strcmp(op, "stop") == 0) {
        lmpStop();
        lua_pushinteger(L, 0);
        return 1;
    }
    lua_pushinteger(L, 2);
    return 1;
}
