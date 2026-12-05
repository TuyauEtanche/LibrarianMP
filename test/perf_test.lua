-- Frame timing test: lua5.4 test/perf_test.lua <Scripts dir>, run from an empty folder.
-- Loads perf.lua with a fake wall clock and plays frames through the tick hook's calls
-- (perf_frame_start, perf_mark, perf_tick_end, perf_wrap). Checked: a slow frame is logged with
-- what the mod did in it, at most one line a second, the lead-up goes to slow-frames.txt, a summary
-- follows once the game is fast again; a level loading, a gap the character didn't tick through
-- (paused) and the clock wrapping are not slow frames; mod work over budget is logged in dev_mode
-- only; a hook the mod fires inside its own tick is not counted twice.
local scripts = assert(arg[1], "usage: perf_test.lua <Scripts dir>")
package.path = scripts .. "/?.lua;" .. package.path

local fails = 0
local function check(cond, what) if not cond then fails = fails + 1; print("FAIL: " .. what) end end

local logs = {}
local function load_mod(dev, mods)
    os.execute("rm -rf Mods && mkdir -p Mods/LibrarianMP")
    local f = assert(io.open("Mods/LibrarianMP/config.json", "w"))
    f:write(dev and '{"dev_mode":true}' or '{}'); f:close()
    local env = setmetatable({ VERSION = "9.9.9", NET_VERSION = "0", MOD = "LibrarianMP" }, { __index = _G })
    for _, name in ipairs(mods or { "core", "config", "perf" }) do
        assert(loadfile(scripts .. "/" .. name .. ".lua", "t", env))()
    end
    env.log = function(m) logs[#logs + 1] = m end
    env.now_ms = 0
    env.perf_now = function() return env.now_ms, "dll" end
    env.S.world_key, env.S.world_t, env.S.clock = "w", 0, 100
    return env
end
local function file()
    local f = io.open("Mods/LibrarianMP/slow-frames.txt", "r")
    if not f then return "" end
    local s = f:read("a"); f:close(); return s
end
local function count(pat) local n = 0; for _, l in ipairs(logs) do if l:find(pat, 1, true) then n = n + 1 end end; return n end

--- One frame: tick starts, the mod spends work_ms (in "my carry"), then the frame lasts frame_ms
--- in all. A tick's DeltaSeconds is the length of the frame before it, as the engine saw it
--- (capped at 0.4 s); dt overrides what the engine will report for this frame (a pause: small).
local function frame(env, frame_ms, work_ms, dt)
    env.perf_frame_start(env.next_dt or 0.016)
    env.next_dt = dt or math.min(0.4, frame_ms / 1000)
    env.now_ms = env.now_ms + (work_ms or 0)
    env.perf_mark("my carry")
    env.perf_tick_end()
    env.now_ms = env.now_ms + frame_ms - (work_ms or 0)
    env.S.clock = env.S.clock + math.min(0.4, frame_ms / 1000)
end

-- 1. Fast frames: nothing logged, nothing written.
local env = load_mod(false)
for _ = 1, 400 do frame(env, 16, 0) end
check(#logs == 0, "fast frames log nothing")
check(file() == "", "fast frames write no file")

-- 2. A slow run: 600 ms frames for ~3 s, the game's own (the mod spends 1 ms).
for _ = 1, 5 do frame(env, 600, 1) end
frame(env, 16, 0) -- closes the last slow frame
check(count("slow frame: 600 ms") >= 2 and count("slow frame: 600 ms") <= 4, "slow frames logged at most once a second (got " .. count("slow frame") .. ")")
check(count("mostly the game itself") >= 1, "a slow frame the mod barely touched says so")
check(count("my carry 1") >= 1, "the part of the tick that took time is named")
local txt = file()
check(txt:find("=== slow frames start", 1, true) ~= nil, "slow-frames.txt has the run's header")
local hist = 0; for _ in txt:gmatch("\n +[%d.]+ +16 +0 ") do hist = hist + 1 end
check(hist >= 290, "the 300 frames before the run are kept (got " .. hist .. ")")
check(select(2, txt:gsub("slow frame: 600", "")) == 5, "every slow frame is in the file")
for _ = 1, 250 do frame(env, 16, 0) end -- 4 s of fast frames
check(count("slow frames over: 5 frames") == 1, "a summary once the game is fast again")
check(file():find("=== slow frames over", 1, true) ~= nil, "the summary is in the file")
check(env.PERF.slow == 5 and env.PERF.worst == 600 and env.PERF.slow_runs == 1, "session counters")
check(env.perf_status():find("slow (250 ms or more) 5 in 1 run", 1, true) ~= nil, "status line")

-- 3. The mod's own slow frame: named, and not blamed on the game.
logs = {}
frame(env, 500, 450); frame(env, 16, 0)
check(count("slow frame: 500 ms | mod 450 ms (my carry 450)") == 1, "a slow frame the mod caused shows its share")
check(count("mostly the game itself") == 0, "...and isn't blamed on the game")
for _ = 1, 250 do frame(env, 16, 0) end

-- 4. Not slow frames: a gap the character didn't tick through (paused: the engine's dt is small),
--    a level loading (first 10 s), and the DLL clock wrapping.
logs = {}
frame(env, 5000, 0, 0.016); frame(env, 16, 0)
env.S.world_t = env.S.clock - 2; frame(env, 3000, 0); frame(env, 16, 0)
env.S.world_t = 0
env.now_ms = env.PERF_WRAP - 5; frame(env, 16, 0); frame(env, 16, 0) -- the clock wraps during these
env.now_ms = env.now_ms % env.PERF_WRAP; frame(env, 16, 0); frame(env, 16, 0)
check(count("slow frame") == 0, "pause, level load and clock wrap are not slow frames")

-- 5. A hook between ticks counts as hook time; the same hook fired inside the tick is only counted.
logs = {}
local cb = env.perf_wrap("InsertBook", function() env.now_ms = env.now_ms + 300 end)
env.perf_frame_start(0.016); env.perf_tick_end()
cb() -- between ticks: 300 ms
env.now_ms = env.now_ms + 10
env.perf_frame_start(0.31) -- closes the frame with the hook
check(count("hooks 300 ms (InsertBook x1)") == 1, "a hook between ticks is charged as hook time")
logs = {}
env.PERF.last_line = nil -- the line above was under a second ago
cb() -- inside the tick (frame started, not ended): already in the tick's time
env.perf_mark("my carry"); env.perf_tick_end(); env.now_ms = env.now_ms + 10
env.perf_frame_start(0.4)
check(count("hooks 0 ms (InsertBook x1)") == 1 and count("mod 300 ms") == 1, "a hook inside the tick isn't counted twice")
local ok = pcall(env.perf_wrap("bad", function() error("boom") end))
check(not ok, "an error in a hook still reaches UE4SS")

-- 6. Mod work over budget (8 ms): dev_mode only, at most once every 5 s.
logs = {}
env = load_mod(false)
for _ = 1, 20 do frame(env, 30, 12) end
check(count("over budget") == 0, "no budget lines without dev_mode")
env = load_mod(true)
for _ = 1, 20 do frame(env, 30, 12) end
check(count("mod work over budget: 12 ms in a 30 ms frame") == 1, "dev_mode: over-budget work logged once per 5 s")
for _ = 1, 200 do frame(env, 30, 12) end
check(count("over budget") == 2, "...and again after 5 s (got " .. count("over budget") .. ")")

-- 7. The other players hear of it: "lag" when a slow run starts and when it ends (in a session only).
logs = {}
env = load_mod(false, { "core", "config", "ui", "net", "perf" })
env.log = function(m) logs[#logs + 1] = m end
local sent = {}
env.send = function(m) sent[#sent + 1] = m end
local notices = {}
env.notice = function(t, secs, quiet) notices[#notices + 1] = t; if not quiet then env.log(t) end end
for _ = 1, 50 do frame(env, 16, 0) end
for _ = 1, 3 do frame(env, 500, 0) end
for _ = 1, 250 do frame(env, 16, 0) end
check(#sent == 0, "no lag message outside a session")
env.S.started, env.S.my_id, env.S.joined = true, 1, true
for _ = 1, 3 do frame(env, 500, 0) end
for _ = 1, 250 do frame(env, 16, 0) end
check(#sent == 2 and sent[1].t == "lag" and sent[1].st == "start" and sent[1].ms == 500, "lag start sent")
check(sent[2] and sent[2].st == "end" and sent[2].n == 3 and sent[2].worst == 500 and sent[2].share == 0, "lag end sent with the run's summary")

-- 8. Another player's lag: logged, in slow-frames.txt, on screen at most once a minute, named in
--    this game's own slow-frame lines while it lasts.
logs, notices = {}, {}
env.S.peers[2] = { name = "Lindiis" }
env.handle(nil, { t = "lag", st = "start", ms = 700, from = 2 })
check(count("Lindiis's game is lagging (slow frames since") == 1, "another player's lag is logged")
check(#notices == 1 and notices[1] == "Lindiis's game is lagging", "...and shown on screen")
check(env.perf_context():find("(lagging: Lindiis)", 1, true) ~= nil, "...and named in this game's lines")
env.handle(nil, { t = "lag", st = "end", n = 40, secs = 12.5, worst = 1300, share = 3, from = 2 })
check(count("Lindiis's game is fast again: 40 slow frames in 12.5 s (worst 1300 ms), its mod's share 3%") == 1, "...and when it is over")
check(env.perf_context():find("lagging", 1, true) == nil, "...then no longer named")
env.handle(nil, { t = "lag", st = "start", from = 2 })
check(#notices == 1, "on screen at most once a minute per player")
check(file():find("Lindiis's game is lagging", 1, true) ~= nil, "another player's lag is in slow-frames.txt")
env.handle(nil, { t = "lag", st = "start", from = 1 })
check(count("lagging") == 2, "my own lag message coming back is ignored")

-- 9. A bug report by itself after 10 s of slow frames (once per run, at most every 10 minutes),
--    written by the DLL; Ctrl+F12's path; none without the DLL.
logs, notices = {}, {}
local calls = {}
env.net_lib_fn = function(op, a, b) calls[#calls + 1] = { op = op, a = a, b = b }; return 0 end
for _ = 1, 30 do frame(env, 500, 0) end -- 15 s
for _ = 1, 250 do frame(env, 16, 0) end
check(#calls == 1 and calls[1].op == "report", "one report for a long lag (got " .. #calls .. ")")
local c = calls[1] or {}
check((c.a or ""):match("^Mods/LibrarianMP/reports/report%-%d+%-%d+%-lag%.zip$") ~= nil, "report path " .. tostring(c.a))
local man = c.b and env.json.decode(c.b) or {}
local want = { ["UE4SS.log"] = true, ["bridge.log"] = true, ["slow-frames.txt"] = true }
for _, f in ipairs(man.files or {}) do want[f.as] = nil end
check(next(want) == nil, "the report takes UE4SS.log, bridge.log and slow-frames.txt")
check(man.config == "Mods/LibrarianMP/config.json", "...and config.json (the DLL removes its passwords)")
check((man.info or ""):find("lagged for 10 s or more", 1, true) and (man.info or ""):find("Lindiis", 1, true), "info says why and who was there")
check(#notices == 1 and notices[1]:find("bug report was saved", 1, true), "the player is told once the lag is over")
for _ = 1, 30 do frame(env, 500, 0) end
for _ = 1, 250 do frame(env, 16, 0) end
check(#calls == 1, "no second automatic report within 10 minutes")
check(env.perf_save_report("manual") == "Mods/LibrarianMP/reports" and #calls == 2, "Ctrl+F12 saves one at any time")
env.net_lib_fn = function() return 3 end
check(env.perf_save_report("manual") == nil and count("another one is being written") == 1, "busy: not saved, said why")
env.net_lib_fn = nil
check(env.perf_save_report("manual") == nil and count("needs the network DLL") == 1, "no DLL: not saved, said why")

if fails > 0 then print(("perf: %d check(s) failed"):format(fails)); os.exit(1) end
print("perf: all checks passed")
