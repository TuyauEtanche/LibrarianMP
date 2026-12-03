-- Fallback updater test: lua5.4 test/fallback_update_test.lua <Scripts dir>, run from an empty folder.
-- The bridge DLL is missing (as when Windows refuses it), so the mod's updater must go through
-- PowerShell (Scripts/updater.lua, fallback updater). PowerShell itself only exists on Windows: here
-- each step it would take is played by a stand-in (FB_LAUNCH) that writes what the script writes.
-- Checked: which release is chosen (newest, drafts and odd tags skipped, test pre-releases in test
-- mode), only the project's own download URLs are passed on, the Ctrl+F11 steps (install, restart),
-- a step PowerShell never finishes, no fallback off Windows, and that the script stays plain ASCII
-- with nothing that Windows' Constrained Language Mode refuses.
local scripts = assert(arg[1], "usage: fallback_update_test.lua <Scripts dir>")
package.path = scripts .. "/?.lua;" .. package.path
local json = require("json")

local fails = 0
local function check(cond, what) if not cond then fails = fails + 1; print("FAIL: " .. what) end end

local quit_called = 0
local function load_mod(config)
    os.execute("rm -rf Mods && mkdir -p Mods/LibrarianMP")
    local f = assert(io.open("Mods/LibrarianMP/config.json", "w")); f:write(config); f:close()
    local env = setmetatable({ VERSION = "0.3.50", NET_VERSION = "0.8.3", MOD = "LibrarianMP",
        FindFirstOf = function() return nil end,
        FText = function(s) return s end,
        StaticFindObject = function()
            return { IsValid = function() return true end, QuitGame = function() quit_called = quit_called + 1 end }
        end,
    }, { __index = _G })
    for _, name in ipairs({ "core", "config", "ui", "net", "updater" }) do
        assert(loadfile(scripts .. "/" .. name .. ".lua", "t", env))()
    end
    env.cfg.net_lib = "Mods/LibrarianMP/bridge/blocked.dll" -- not there: as if Windows refused it
    return env
end

local function read_state()
    local f = io.open("Mods/LibrarianMP/update/state.json", "r")
    local st = f and json.decode(f:read("a")); if f then f:close() end
    return st or {}
end
local function write(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
local function ps_state(state, msg) -- what the PowerShell script writes
    write("Mods/LibrarianMP/update/state.json", json.encode({ state = state, msg = msg or "", fallback = true }))
end
local DL = "https://github.com/TuyauEtanche/LibrarianMP/releases/download/"
local function release(tag, opts)
    opts = opts or {}
    local v = tag:gsub("^v", ""):gsub("%-.*$", "")
    local host = opts.host or DL
    return { tag_name = tag, draft = opts.draft or false, assets = {
        { name = "LibrarianMP-" .. v .. "-Mod.zip", browser_download_url = host .. tag .. "/LibrarianMP-" .. v .. "-Mod.zip" },
        { name = "SHA256SUMS.txt", browser_download_url = host .. tag .. "/SHA256SUMS.txt" },
    } }
end

local pawn = { Controller = nil }
local now = 0
local function poll(env) now = now + 2; env.update_poll(now, pawn) end

-- 1. Test mode: the newest of the list wins (a draft and an odd tag are skipped), then Ctrl+F11
--    twice (test mode presses it itself): install with the release's URLs, then restart.
do
    local env = load_mod('{"auto_update":"test","dev_mode":true,"config_version":2}')
    local jobs = {}
    env.FB_WINDOWS = true
    env.FB_LAUNCH = function(job) jobs[#jobs + 1] = job; return true end
    env.update_start()
    check(env.UPD.fallback == true, "fallback updater on when the DLL can't load")
    check(jobs[1] and jobs[1].phase == "check", "first step is a check")
    check(jobs[1] and jobs[1].url == env.UPDATE_URL and env.UPDATE_URL:find("releases%?per_page"), "test mode checks the list with pre-releases")
    check(read_state().state == "checking", "state.json says checking")
    local f = io.open("Mods/LibrarianMP/update/fallback-update.ps1", "r")
    check(f ~= nil, "the script is written into update/")
    if f then f:close() end
    write("Mods/LibrarianMP/update/releases.json", json.encode({
        release("v0.3.49-test"), release("v0.3.53-test", { draft = true }), release("vnext"),
        release("v0.3.51-test"), release("v0.3.50"),
    }))
    ps_state("checked")
    poll(env) -- finds 0.3.51 and, in test mode, starts installing it at once
    check(read_state().version == "0.3.51" or env.UPD.version == "0.3.51", "chose 0.3.51 (got " .. tostring(env.UPD.version) .. ")")
    local inst = jobs[2]
    check(inst and inst.phase == "install", "test mode starts the install by itself")
    check(inst and inst.zip == "LibrarianMP-0.3.51-Mod.zip" and inst.zip_url == DL .. "v0.3.51-test/LibrarianMP-0.3.51-Mod.zip"
        and inst.sums_url == DL .. "v0.3.51-test/SHA256SUMS.txt" and inst.current == "0.3.50", "install job has the right files")
    check(env.UPD.state == "downloading", "downloading while PowerShell works")
    ps_state("ready")
    poll(env) -- test mode restarts by itself
    check(jobs[3] and jobs[3].phase == "restart", "test mode restarts by itself once installed")
    ps_state("restarting")
    poll(env)
    check(quit_called == 1, "the game quits once the restart helper is started")
end

-- 2. A normal player: the latest full release; not newer means nothing to do.
do
    local env = load_mod('{"config_version":2}')
    local jobs = {}
    env.FB_WINDOWS = true
    env.FB_LAUNCH = function(job) jobs[#jobs + 1] = job; return true end
    env.update_start()
    check(jobs[1] and jobs[1].url == env.FB_LATEST, "normal players check the latest full release")
    write("Mods/LibrarianMP/update/releases.json", json.encode(release("v0.3.50")))
    ps_state("checked")
    poll(env)
    check(env.UPD.state == "none" and #jobs == 1, "same version: nothing to install")
end

-- 3. A release whose files are not the project's own is not installed; Ctrl+F11 by hand.
do
    local env = load_mod('{"config_version":2}')
    local jobs = {}
    env.FB_WINDOWS = true
    env.FB_LAUNCH = function(job) jobs[#jobs + 1] = job; return true end
    env.update_start()
    write("Mods/LibrarianMP/update/releases.json", json.encode(release("v0.4.0", { host = "https://example.com/x/" })))
    ps_state("checked")
    poll(env)
    check(env.UPD.state == "available", "a newer release is offered (got " .. tostring(env.UPD.state) .. ")")
    check(#jobs == 1, "a normal player is asked first (no install by itself)")
    env.update_key(pawn)
    check(#jobs == 1, "no install from someone else's URLs")
    poll(env)
    check(env.UPD.state == "error" and (read_state().msg or ""):find("SHA256SUMS"), "says the release lacks its files")
end

-- 4. PowerShell never answers (Wine/Proton, or blocked): give up after FB_TIMEOUT, say why.
do
    local env = load_mod('{"config_version":2}')
    env.FB_WINDOWS = true
    env.FB_LAUNCH = function() return true end
    env.update_start()
    poll(env)
    check(env.UPD.state == "checking", "waits for PowerShell")
    env.UPD.fb_since = os.time() - env.FB_TIMEOUT - 5
    poll(env)
    check(env.UPD.state == "error" and (read_state().msg or ""):find("PowerShell"), "gives up when PowerShell does not answer")
end

-- 5. Off Windows (Linux, the Deck under Proton the DLL is not refused like this): no fallback.
do
    local env = load_mod('{"config_version":2}')
    local launched = false
    env.FB_WINDOWS = false
    env.FB_LAUNCH = function() launched = true end
    env.update_start()
    check(not env.UPD.fallback and not launched, "no fallback off Windows")
end

-- 6. The scripts: ASCII only (Windows PowerShell 5.1 reads files without a BOM as ANSI), braces
--    balanced, and nothing Constrained Language Mode refuses (.NET calls, Add-Type, new types).
do
    local env = load_mod('{"config_version":2}')
    for name, text in pairs({ update = env.FB_SCRIPT, restart = env.FB_RESTART }) do
        check(not text:find("[\128-\255]"), name .. " script is ASCII")
        local _, o = text:gsub("{", ""); local _, c = text:gsub("}", "")
        check(o == c, name .. " script braces balance")
        local _, po = text:gsub("%(", ""); local _, pc = text:gsub("%)", "")
        check(po == pc, name .. " script parentheses balance")
        for _, bad in ipairs({ "::", "Add%-Type", "New%-Object", "%[System%.", "%[Net%.", "%[IO%.", "Invoke%-Expression" }) do
            check(not text:find(bad), name .. " script avoids " .. bad)
        end
    end
end

if fails > 0 then print(("fallback updater: %d FAILED"):format(fails)); os.exit(1) end
print("fallback updater: OK")
