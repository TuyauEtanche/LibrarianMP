-- Config migration test: lua5.4 test/config_test.lua <Scripts dir>, run from an empty folder.
-- Loads the core and config modules the way main.lua does, against old config.json files.
local scripts = assert(arg[1], "usage: config_test.lua <Scripts dir>")
package.path = scripts .. "/?.lua;" .. package.path
local json = require("json")

local function load_config(raw)
    os.execute("rm -rf Mods && mkdir -p Mods/LibrarianMP")
    local f = assert(io.open("Mods/LibrarianMP/config.json", "w")); f:write(raw); f:close()
    local env = setmetatable({ VERSION = "9.9.9", NET_VERSION = "0", MOD = "LibrarianMP" }, { __index = _G })
    for _, name in ipairs({ "core", "config" }) do
        assert(loadfile(scripts .. "/" .. name .. ".lua", "t", env))()
    end
    local g = assert(io.open("Mods/LibrarianMP/config.json", "r")); local now = g:read("a"); g:close()
    local b = io.open("Mods/LibrarianMP/config.before-9.9.9.json", "r")
    local bak = b and b:read("a"); if b then b:close() end
    return env.cfg, json.decode(now), bak
end

local fails = 0
local function check(cond, what) if not cond then fails = fails + 1; print("FAIL: " .. what) end end

-- An old player config: removed keys go, settings and secrets stay, a copy is kept.
local old = '{"mode":"both","steam_host":"auto","name":"Ada","servers":[{"server":"x:1","tls":true}],'
    .. '"password":"pw","room":"library","autoconnect":true,"net":"auto","real_shelving":true,'
    .. '"join_button":true,"auto_update":"test","landing":"physics"}'
local cfg, file, bak = load_config(old)
for _, k in ipairs({ "mode", "steam_host", "autoconnect", "net", "real_shelving", "join_button", "who_can_join", "landing" }) do
    check(file[k] == nil, k .. " removed from the file")
end
check(file.config_version == 6, "config_version written")
check(file.name == "Ada" and file.password == "pw" and file.servers[1].server == "x:1", "settings kept")
check(file.auto_update == "test", "other keys kept")
check(bak == old, "the old file is kept as config.before-<version>.json")
check(cfg.mode == nil and cfg.dev_mode == false and cfg.hosting == true, "defaults without dev_mode")

-- A developer config: the removed keys go too ("mode" was dev-only until Steam went, 0.3.67).
cfg, file = load_config('{"dev_mode":true,"mode":"relay","host_after":0.3,"steam_host":"host","autoconnect":true}')
check(file.mode == nil and file.autoconnect == nil and file.dev_mode == true, "mode goes, even in dev_mode")
check(file.host_after == nil and file.steam_host == nil, "the join-or-host search keys go, even in dev_mode")

-- A version 2 file with a lobby password: the lobby keeps asking for it.
cfg, file = load_config('{"config_version":2,"lobby_password":"secret","host_after":1}')
check(file.config_version == 6 and file.privacy == "public" and file.lobby_password == "secret" and file.who_can_join == nil
    and file.host_after == nil, "lobby_password stays on a public room")
cfg, file = load_config('{"config_version":2,"lobby_password":""}')
check(file.who_can_join == nil and cfg.privacy == "public" and cfg.lobby_password == "", "no password: a public room")
cfg, file = load_config('{"config_version":5,"who_can_join":"anyone","lobby_password":"old"}')
check(file.lobby_password == nil and file.privacy == "public", "anyone with a leftover password: the password goes")
cfg, file = load_config('{"config_version":5,"who_can_join":"password","lobby_password":"pw"}')
check(file.lobby_password == "pw" and file.privacy == "public" and file.who_can_join == nil, "password: a public room with it")

-- A version 3 file: live_drops and landing go (0.3.62: falling books always show, throws always
-- end where they rest for the thrower); the rest stays.
cfg, file, bak = load_config('{"config_version":3,"live_drops":false,"landing":"physics","name":"Ada","interp_delay":0.2}')
check(file.config_version == 6 and file.live_drops == nil and file.landing == nil, "live_drops and landing removed")
check(file.name == "Ada" and file.interp_delay == 0.2 and bak ~= nil, "version 3: other keys kept, copy made")
check(cfg.live_drops == nil and cfg.landing == nil, "no default left for live_drops or landing")

-- A version 4 file: the Steam keys go (0.3.67: every session goes through the relay), and a
-- Steam-friends-only session asks for its password if it has one, else is open to anyone.
cfg, file = load_config('{"config_version":4,"route":"steam","allow_relay":false,"steam_appid":1,"who_can_join":"friends","name":"Ada"}')
check(file.config_version == 6 and file.route == nil and file.allow_relay == nil and file.steam_appid == nil, "Steam keys removed")
check(file.who_can_join == nil and file.privacy == "public" and file.name == "Ada", "friends without a password: a public room")
cfg, file = load_config('{"config_version":4,"who_can_join":"friends","lobby_password":"secret"}')
check(file.privacy == "public" and file.lobby_password == "secret", "friends with a password: a public room with it")

-- trace in a current file does nothing without dev_mode; the file is left alone.
local cur = '{"config_version":6,"trace":true,"privacy":"private"}'
cfg, file, bak = load_config(cur)
check(cfg.trace == false, "trace ignored without dev_mode")
check(bak == nil and file.trace == true, "a current file is not rewritten")

os.execute("rm -rf Mods")
print(fails == 0 and "config migration: OK" or ("config migration: " .. fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
