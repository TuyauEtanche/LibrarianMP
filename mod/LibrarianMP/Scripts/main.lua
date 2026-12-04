-- LibrarianMP — online co-op for Librarian: Tidy Up the Arcane Library! (UE4SS Lua mod)
--
-- Every player runs their own copy of the game, loaded from the SAME save (the host's). This mod:
--   * connects by itself when a level loads (Steam friends and relay players in one session; the
--     player who joins later gets the host's save, after their own saves are backed up);
--   * sends your position to the other players and shows each of them as an avatar with a name tag;
--   * tells the others when you pick a book up and where it ends up when you put it down. A book you
--     shelve is shelved in their game with the bookcase's own InsertBook, so it counts there too;
--   * streams a book you drop or throw while it falls, so the others see it fall live;
--   * draws other players with a model of your choice (see "player models").
--
-- Networking is done by the bridge, LibrarianMP-Net-<version>.dll, loaded into the game. The two
-- talk through files in Mods/LibrarianMP/ipc. Every game-object change happens inside the
-- character's tick (the game thread): changing objects from UE4SS's async loops is what crashed the
-- Archipelago mod. Developer keys (Ctrl+F4 to Ctrl+F10) and traces need "dev_mode": true.

local VERSION = "0.3.64"
-- The bridge DLL (bridge/dll.go) has its own version, bumped only when bridge/ changes.
local NET_VERSION = "0.9.3"
local MOD = "LibrarianMP"


-- ------------------------------------------------------------------ modules
-- The mod is split into modules (core, config, ui, net, avatars, books, debug, perf, savegame,
-- updater, game) that share ONE environment, MOD_ENV: each module's top-level names (functions, tables,
-- flags) live there and every module sees them, as when this was one file. Names nobody defined
-- still fall through to the real globals (UE4SS's API), so a typo shows up as a nil global (the
-- test harness reports those). Modules load in order; a top-level statement may only use what an
-- earlier module defined, while function bodies may use anything.
local MODULES = { "core", "config", "ui", "net", "avatars", "books", "debug", "perf", "savegame", "updater", "game" }

local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\][^/\\]+$")
local function module_path(name)
    -- Next to this file; else on the require path (UE4SS adds Scripts/ to it); else the mod folder
    -- relative to the game's working directory, as config.json is read.
    for _, p in ipairs({ here and (here .. "/" .. name .. ".lua") or false,
                         package.searchpath(name, package.path) or false,
                         "Mods/LibrarianMP/Scripts/" .. name .. ".lua" }) do
        local f = p and io.open(p, "r")
        if f then f:close(); return p end
    end
    error("LibrarianMP: module " .. name .. " not found")
end

local declared = {}  -- top-level names a module defines: nil there means nil, not a global
-- A real global (pcall, pairs, FindFirstOf...) is copied into MOD_ENV the first time it is read,
-- so the tick reads it directly afterwards instead of through this function every time.
local MOD_ENV = setmetatable({ VERSION = VERSION, NET_VERSION = NET_VERSION, MOD = MOD }, {
    __index = function(t, k)
        if declared[k] then return nil end
        local v = _G[k]
        if v ~= nil then rawset(t, k, v) end
        return v
    end,
})
for _, name in ipairs(MODULES) do
    local path = module_path(name)
    local f = assert(io.open(path, "r"))
    local src = f:read("a"); f:close()
    for line in src:gmatch("[^\n]+") do
        local fn = line:match("^function ([%a_][%w_]*)")
        if fn then declared[fn] = true end
        local lhs = line:match("^([%a_][%w_]*[%w_%s,]*)=[^=]")
        if lhs then for n in lhs:gmatch("[%a_][%w_]*") do declared[n] = true end end
    end
    local chunk = assert(load(src, "@" .. path, "t", MOD_ENV))
    chunk()
end

-- The test harness drives the mod through its own functions (e.g. net_set to change the
-- connection route mid-game); only in developer mode.
if MOD_ENV.cfg and MOD_ENV.cfg.dev_mode then LMP_ENV = MOD_ENV end
