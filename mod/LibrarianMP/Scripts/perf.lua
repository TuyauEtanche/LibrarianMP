-- LibrarianMP: Frame timing. Finds out, after the fact, why the game was slow.
-- Loaded by main.lua into the mod's shared environment (see main.lua).
--
-- Every frame is timed on the wall clock: the whole frame (start of one character tick to the
-- next), the mod's own work in each part of the tick, and the mod's hook callbacks that run
-- between ticks. The game's own clock can't do this: Unreal counts a frame as 0.4 s at most, so a
-- 2 s frame looks like a 0.4 s one in S.clock and in the trace.
--   * A slow frame (cfg.perf_hitch_ms, 250 ms) writes one line to UE4SS.log (at most one a second
--     while it lasts) with what the mod did in it, then a summary when the game is fast again.
--     When the mod's share is small, the game itself took the time.
--   * Mods/LibrarianMP/slow-frames.txt gets the last 300 frames before each slow run (the lead-up),
--     each slow frame, and the run's summary. Capped at 1 MB (the previous one is kept as .old).
--   * dev_mode: the mod's own work over cfg.perf_budget_ms (8 ms) in a frame is logged too, at
--     most once every 5 s, with the part of the tick that took it.
--   * Ctrl+F8 (status) adds the session's frame summary.
-- Cheap enough to stay on for everyone: two clock reads per part of the tick, no table built per
-- frame (the history is a ring of plain numbers).

PERF_RING = 300
PERF_FILE = ROOT .. "/slow-frames.txt"
PERF = {
    frames = 0, slow = 0, worst = 0, slow_runs = 0,
    sec = {}, sec_order = {},     -- this frame's mod time per part of the tick (ms)
    hook_ms = 0, hook_n = {},     -- hook callbacks since the last tick (ms, calls per hook)
    in_n = 0, out_n = 0,          -- messages in and out this frame
    in_tick = false,
    ring_i = 0, r_frame = {}, r_mod = {}, r_hook = {}, r_in = {}, r_out = {}, r_top = {}, r_clock = {},
    run = nil, last_line = nil, last_budget = nil,
}

--- Wall clock in ms: the bridge DLL's "now" when it is loaded (real time everywhere), else
--- os.clock (wall time on Windows, CPU time elsewhere). The DLL's value wraps every 1e9 ms.
function perf_now()
    if net_lib_fn then
        local ok, v = pcall(net_lib_fn, "now")
        if ok and type(v) == "number" then return v, "dll" end
    end
    return os.clock() * 1000, "os"
end
PERF_WRAP = 1000000000
function perf_since(t0, t1)
    local d = t1 - t0
    if d < 0 then d = d + PERF_WRAP end
    return d
end

--- Called by the character tick hook before tick(), with the engine's DeltaSeconds: closes the
--- previous frame (now that its full length is known) and starts this one. A long gap the engine
--- didn't see as one long frame (dt small) means the character didn't tick for a while (the game
--- paused, a menu, a level change): not a slow frame.
function perf_frame_start(dt)
    local t, src = perf_now()
    if PERF.t_start and PERF.src == src then
        local frame_ms = perf_since(PERF.t_start, t)
        PERF.gap = type(dt) == "number" and frame_ms >= 250 and dt < 0.2
        perf_finish(frame_ms)
    end
    PERF.t_start, PERF.t_mark, PERF.src = t, t, src
    PERF.in_tick = true
end

--- Charge the time since the last mark to one part of the tick.
function perf_mark(name)
    if not PERF.in_tick then return end
    local t = perf_now()
    local s = PERF.sec
    if s[name] == nil then PERF.sec_order[#PERF.sec_order + 1] = name; s[name] = 0 end
    s[name] = s[name] + perf_since(PERF.t_mark, t)
    PERF.t_mark = t
end

function perf_tick_end()
    if not PERF.in_tick then return end
    local t = perf_now()
    PERF.mod_ms = perf_since(PERF.t_start, t)
    PERF.in_tick = false
end

--- Hook callbacks: perf_hook_end(label, perf_hook_begin()) around the callback's work. A hook the
--- mod's own game call fires inside the tick is already in that part's time: only counted.
function perf_hook_begin() return (perf_now()) end
function perf_hook_end(label, t0)
    PERF.hook_n[label] = (PERF.hook_n[label] or 0) + 1
    if PERF.in_tick or not t0 then return end
    PERF.hook_ms = PERF.hook_ms + perf_since(t0, (perf_now()))
end

--- A hook callback, timed: RegisterHook(path, perf_wrap("label", function(self, ...) ... end)).
--- Errors still reach UE4SS as before.
function perf_wrap(label, fn)
    return function(...)
        local t0 = perf_hook_begin()
        local ok, err = pcall(fn, ...)
        perf_hook_end(label, t0)
        if not ok then error(err, 0) end
    end
end

function perf_count_in(n) PERF.in_n = PERF.in_n + (n or 1) end
function perf_count_out() PERF.out_n = PERF.out_n + 1 end

local function count(t) local n = 0; if t then for _ in pairs(t) do n = n + 1 end end; return n end

--- What the mod was doing: the parts of the tick that took time, hooks, messages, and the books
--- and players it was handling. Built only when a line is written.
function perf_breakdown(frame_ms)
    local parts = {}
    for _, name in ipairs(PERF.sec_order) do
        local v = PERF.sec[name]
        if v and v >= 1 then parts[#parts + 1] = { name, v } end
    end
    table.sort(parts, function(a, b) return a[2] > b[2] end)
    local p = {}
    for i = 1, math.min(4, #parts) do p[i] = ("%s %d"):format(parts[i][1], parts[i][2]) end
    local hooks = {}
    for label, n in pairs(PERF.hook_n) do hooks[#hooks + 1] = ("%s x%d"):format(label, n) end
    table.sort(hooks)
    local mod_ms, hook_ms = PERF.mod_ms or 0, PERF.hook_ms
    local s = ("mod %d ms%s; hooks %d ms%s"):format(mod_ms, #p > 0 and (" (" .. table.concat(p, ", ") .. ")") or "",
        hook_ms, #hooks > 0 and (" (" .. table.concat(hooks, ", ", 1, math.min(6, #hooks)) .. ")") or "")
    if frame_ms and frame_ms > 0 and mod_ms + hook_ms < frame_ms * 0.2 then
        s = s .. " -> mostly the game itself, not the mod's Lua"
    end
    return s
end

function perf_context()
    local watched = (trace_f and S.watch) and count(S.watch) or 0
    return ("in %d, out %d | holding %d, others carrying %d, dropping %d, landing %d, flying %d, spells %d | peers %d%s | Lua %.1f MB")
        :format(PERF.in_n, PERF.out_n, count(S.bag), count(S.carried), count(S.settling), count(S.landing),
            count(S.flying), count(S.spelling), count(S.peers),
            trace_f and (" | trace on (%d watched)"):format(watched) or "",
            collectgarbage("count") / 1024)
end

--- slow-frames.txt: opened for each write (rarely: once per slow run, then per slow frame).
function perf_file_write(lines)
    pcall(function()
        local f = io.open(PERF_FILE, "r")
        if f then
            local size = f:seek("end"); f:close()
            if size and size > 1024 * 1024 then os.remove(PERF_FILE .. ".old"); os.rename(PERF_FILE, PERF_FILE .. ".old") end
        end
        f = io.open(PERF_FILE, "a")
        if not f then return end
        f:write(table.concat(lines, "\n"), "\n")
        f:close()
    end)
end

--- The frames before this one, oldest first: frame ms, mod ms, hook ms, in, out, slowest part.
function perf_history_lines(out)
    out[#out + 1] = "  game clock  frame ms  mod ms  hooks ms  in  out  slowest part"
    for k = 1, PERF_RING do
        local i = (PERF.ring_i + k - 1) % PERF_RING + 1
        local fr = PERF.r_frame[i]
        if fr then
            out[#out + 1] = ("  %10.2f  %8d  %6d  %8d  %3d  %3d  %s"):format(PERF.r_clock[i] or 0, fr, PERF.r_mod[i] or 0,
                PERF.r_hook[i] or 0, PERF.r_in[i] or 0, PERF.r_out[i] or 0, PERF.r_top[i] or "-")
        end
    end
end

--- The previous frame is over: record it, then look for a slow frame or mod work over budget.
function perf_finish(frame_ms)
    PERF.frames = PERF.frames + 1
    local mod_ms, hook_ms = PERF.mod_ms or 0, PERF.hook_ms
    local top, top_ms = nil, 0
    for _, name in ipairs(PERF.sec_order) do
        local v = PERF.sec[name]
        if v and v > top_ms then top, top_ms = name, v end
    end
    local wall = PERF.t_start or 0
    -- Not counted: a level loading (its first 10 s) and a gap the character didn't tick through.
    local loading = PERF.gap or not S.world_t or not S.world_key or S.clock - S.world_t < 10
    local hitch = cfg.perf_hitch_ms or 250
    if not loading and frame_ms >= hitch then
        PERF.slow = PERF.slow + 1
        if frame_ms > PERF.worst then PERF.worst = frame_ms end
        local run = PERF.run
        if not run then
            run = { t0 = wall, n = 0, worst = 0, total = 0, mod = 0, clock = S.clock }
            PERF.run = run
            PERF.slow_runs = PERF.slow_runs + 1
            local lines = { "", ("=== slow frames start %s, LibrarianMP %s, map %s, game clock %.2f; the frames before:")
                :format(os.date("%Y-%m-%d %H:%M:%S"), VERSION, tostring(S.map), S.clock) }
            perf_history_lines(lines)
            perf_file_write(lines)
        end
        run.n, run.total, run.mod = run.n + 1, run.total + frame_ms, run.mod + mod_ms + hook_ms
        if frame_ms > run.worst then run.worst = frame_ms end
        run.last = wall
        local detail = ("slow frame: %d ms | %s | %s"):format(frame_ms, perf_breakdown(frame_ms), perf_context())
        if run.n <= 200 then perf_file_write({ ("  %10.2f  " .. detail):format(S.clock) }) end
        if not PERF.last_line or perf_since(PERF.last_line, wall) >= 1000 then
            PERF.last_line = wall
            log(detail)
        end
    elseif PERF.run and perf_since(PERF.run.last, wall) >= 3000 then
        local run = PERF.run
        PERF.run = nil
        local line = ("slow frames over: %d frames of %d ms or more in %.1f s (worst %d ms, average %d ms); the mod's share %d%%")
            :format(run.n, hitch, perf_since(run.t0, wall) / 1000, run.worst, math.floor(run.total / run.n),
                math.floor(run.mod * 100 / math.max(1, run.total)))
        log(line)
        perf_file_write({ "=== " .. line })
    elseif cfg.dev_mode and not loading and mod_ms + hook_ms >= (cfg.perf_budget_ms or 8)
        and (not PERF.last_budget or perf_since(PERF.last_budget, wall) >= 5000) then
        PERF.last_budget = wall
        log(("mod work over budget: %d ms in a %d ms frame | %s | %s"):format(mod_ms + hook_ms, frame_ms,
            perf_breakdown(frame_ms), perf_context()))
    end
    -- History ring, then reset this frame's counters (keeping the tables).
    local i = PERF.ring_i % PERF_RING + 1
    PERF.ring_i = i
    PERF.r_frame[i], PERF.r_mod[i], PERF.r_hook[i] = frame_ms, mod_ms, hook_ms
    PERF.r_in[i], PERF.r_out[i], PERF.r_top[i], PERF.r_clock[i] = PERF.in_n, PERF.out_n, top_ms >= 1 and top or nil, S.clock
    for name in pairs(PERF.sec) do PERF.sec[name] = 0 end
    for label in pairs(PERF.hook_n) do PERF.hook_n[label] = nil end
    PERF.hook_ms, PERF.in_n, PERF.out_n, PERF.mod_ms = 0, 0, 0, 0
end

--- One line for the status report (Ctrl+F8).
function perf_status()
    return ("frames %d, slow (%d ms or more) %d in %d run(s), worst %d ms%s"):format(PERF.frames, cfg.perf_hitch_ms or 250,
        PERF.slow, PERF.slow_runs, PERF.worst, PERF.run and ", slow right now" or "")
end
