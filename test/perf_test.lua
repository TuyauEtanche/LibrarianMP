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
local function load_mod(dev)
    os.execute("rm -rf Mods && mkdir -p Mods/LibrarianMP")
    local f = assert(io.open("Mods/LibrarianMP/config.json", "w"))
    f:write(dev and '{"dev_mode":true}' or '{}'); f:close()
    local env = setmetatable({ VERSION = "9.9.9", NET_VERSION = "0", MOD = "LibrarianMP" }, { __index = _G })
    for _, name in ipairs({ "core", "config", "perf" }) do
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

if fails > 0 then print(("perf: %d check(s) failed"):format(fails)); os.exit(1) end
print("perf: all checks passed")
