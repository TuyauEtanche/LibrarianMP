-- LibrarianMP: Shared basics: constants, the log, the state table S, math helpers and interpolation.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

json = require("json")
ipc = require("ipc")
savesync = require("savesync")

ROOT = "Mods/LibrarianMP"
CHAR_BP = "/Game/Librarian/Blueprints/Character/BP_LibrarianCharacter.BP_LibrarianCharacter_C"
CASE_BP = "/Game/Librarian/Gimmick/G01/Blueprint/BP_BookCase.BP_BookCase_C"

function log(msg) print(("[%s] %s\n"):format(MOD, tostring(msg))) end

-- ------------------------------------------------------------------ state
S = {
    net = "off", net_msg = "", my_id = nil, started = false,
    role = nil,          -- "host" (my library is the shared one) or "client" (I joined someone's), nil: no session
    joined = false,      -- the shared world is loaded here: my events go out, others' are applied
    host_id = nil, host_name = nil, in_replay = false, level_loads = 0,
    peers = {},          -- id -> { name=, pose=, cur=, actor=, tag=, map=, last=os.clock() }
    world_key = nil,     -- changes when a new world loads: every cached object is dropped then
    map = "",
    last_pose_t = 0, last_sent = nil,
    bag = {},            -- book full name -> key, books in my bag last check
    settling = {},       -- book full name -> { key=, t0=, last=, obj_name= }
    book_index = nil, book_index_t = -1e9,
    remote_held = {},    -- key -> peer id holding it
    just_shelved = {},   -- book full name -> clock when my shelve hook reported it
    skill = {},          -- book full name -> clock: my book sent to a shelf by a spell (Auto-Shelving)
    shelve_queue = {},   -- book full name -> { m=, t=, b= }: my shelvings, sent a moment later (see flush_shelves)
    shelving = {},       -- book full name -> { b=, t=, from=, target=, glow= }: others' books animating into a slot
    glowed = {},         -- book full name -> clock the game's own shelving animation last ended on it
    glowcheck = {},      -- book full name -> { b=, t=, pose=, tried= }: glows the mod started, checked once
    landing = {},        -- book full name -> { b=, t= }: others' books finishing their landing under physics
    carried = {},        -- book full name -> { b=, name=, from=, tr= }: books others hold, shown in their hands
    carry_last = {},     -- peer id -> book full name: the book they picked up last (shown when none is streamed)
    carry_stats = { fast = 0, held = 0 }, -- "carry" lines applied as a pose only / pick-ups applied (tests, trace)
    flying = {},         -- book full name -> { b=, tr=, t= }: someone else's book falling, shown live
    pending = {},        -- book messages waiting for a world to apply into
    want_dump = false, want_status = false, want_trace = false, want_mark = false, want_update = false,
    watch = {},          -- book full name -> { b=, till= }: books the trace follows
    clock = 0,
    -- Save sync (kept across level loads): phase nil | "ask" | "receiving" | "loading" | "done".
    save = { phase = nil, asked_t = nil, tries = 0, host = nil, pct = 0, out = nil },
}

-- ------------------------------------------------------------------ helpers
function v3(v)
    if not v then return nil end
    local x, y, z
    pcall(function() x, y, z = v.X, v.Y, v.Z end)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    return { X = x, Y = y, Z = z }
end
function rot(r)
    local p, y, ro
    pcall(function() p, y, ro = r.Pitch, r.Yaw, r.Roll end)
    if type(y) ~= "number" then return nil end
    return { Pitch = p or 0, Yaw = y, Roll = ro or 0 }
end
function valid(o)
    local ok, v = pcall(function() return o ~= nil and o:IsValid() end)
    return ok and v
end
function full_name(o)
    local n; pcall(function() n = o:GetFullName() end); return n
end
function r1(x) return math.floor(x * 10 + 0.5) / 10 end
function lerp(a, b, t) return a + (b - a) * t end
function lerp_yaw(a, b, t)
    local d = (b - a + 540) % 360 - 180
    return a + d * t
end

function send(m) ipc.send(m) end

-- A tumbling book's rotation can't be interpolated angle by angle: when its pitch passes 90 degrees
-- the game flips yaw and roll by 180, and blending those separately spins the book wildly between
-- two samples. Blend the rotations as quaternions instead (same conventions as UE's FRotator/FQuat).
D2R, R2D = math.pi / 180, 180 / math.pi
function rot_to_quat(p, y, r)
    local sp, cp = math.sin(p * D2R / 2), math.cos(p * D2R / 2)
    local sy, cy = math.sin(y * D2R / 2), math.cos(y * D2R / 2)
    local sr, cr = math.sin(r * D2R / 2), math.cos(r * D2R / 2)
    return { cr * sp * sy - sr * cp * cy, -cr * sp * cy - sr * cp * sy,
             cr * cp * sy - sr * sp * cy, cr * cp * cy + sr * sp * sy }
end
function norm180(a) return (a + 180) % 360 - 180 end
function quat_to_rot(q)
    local x, y, z, w = q[1], q[2], q[3], q[4]
    local s = z * x - w * y
    local yaw = math.atan(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)) * R2D
    if s < -0.4999995 then return -90, yaw, norm180(-yaw - 2 * math.atan(x, w) * R2D) end
    if s > 0.4999995 then return 90, yaw, norm180(yaw - 2 * math.atan(x, w) * R2D) end
    return math.asin(2 * s) * R2D, yaw, math.atan(-2 * (w * x + y * z), 1 - 2 * (x * x + y * y)) * R2D
end
--- Rotation between two FRotator-like {p, y, r} triples, t in 0..1, along the shortest arc.
function slerp_rot(pa, ya, ra, pb, yb, rb, t)
    local a, b = rot_to_quat(pa, ya, ra), rot_to_quat(pb, yb, rb)
    local d = a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4]
    if d < 0 then d = -d; b = { -b[1], -b[2], -b[3], -b[4] } end
    local ka, kb
    if d > 0.9995 then
        ka, kb = 1 - t, t
    else
        local th = math.acos(d); local sn = math.sin(th)
        ka, kb = math.sin((1 - t) * th) / sn, math.sin(t * th) / sn
    end
    local q = { a[1] * ka + b[1] * kb, a[2] * ka + b[2] * kb, a[3] * ka + b[3] * kb, a[4] * ka + b[4] * kb }
    local n = math.sqrt(q[1] ^ 2 + q[2] ^ 2 + q[3] ^ 2 + q[4] ^ 2)
    for i = 1, 4 do q[i] = q[i] / n end
    return quat_to_rot(q)
end

-- ------------------------------------------------------------------ interpolation
-- Remote motion is shown a little in the past (cfg.interp_delay) and interpolated between the
-- two samples around that moment, so network and file-IPC jitter never shows. Samples carry the
-- sender's clock ("ts"); the offset to ours is the smallest seen (the fastest delivery), drifting
-- slowly up so it follows the other clock. The offset in use glides toward that (at most 10%
-- faster or slower than real time), so one early message never makes the motion jump. A sample
-- without ts uses its arrival time.
--- angles: keys blended as headings (wrapping at 180). rot: {pitch, yaw, roll} keys blended as one
--- 3D rotation (slerp_rot).
function track_new(angles, rot) return { list = {}, off = nil, angles = angles or {}, rot = rot } end

function track_push(tr, ts, v)
    if type(ts) ~= "number" then ts = S.clock end
    local l = tr.list
    local last = l[#l]
    if last and ts < last.t - 1 then l = {}; tr.list = l; tr.off, tr.target = nil, nil; last = nil end -- sender restarted
    if last and ts <= last.t then return end                                          -- duplicate or stale
    local o = S.clock - ts
    if not tr.target or o < tr.target then tr.target = o else tr.target = tr.target + (o - tr.target) * 0.02 end
    if not tr.off or math.abs(tr.target - tr.off) > 0.5 then tr.off = tr.target end
    -- After a pause in samples (the sender stopped moving), start the new motion from where it
    -- stood one sample earlier instead of stretching it over the whole pause.
    if last and ts - last.t > 0.25 then l[#l + 1] = { t = ts - 1 / 15, v = last.v } end
    l[#l + 1] = { t = ts, v = v }
    if #l > 64 then table.remove(l, 1) end
end

--- The value to show now, or nil before the first sample.
function track_sample(tr)
    local l = tr.list
    if #l == 0 then return nil end
    local dt = S.clock - (tr.at or S.clock); tr.at = S.clock
    local d, step = tr.target - tr.off, 0.1 * dt
    tr.off = tr.off + math.max(-step, math.min(step, d))
    local rt = S.clock - tr.off - (cfg.interp_delay or 0.15)
    while #l >= 2 and l[2].t <= rt do table.remove(l, 1) end
    local a, b = l[1], l[2]
    if not b or rt <= a.t then return a.v end -- hold the oldest/latest: no guessing past the data
    local f = (rt - a.t) / (b.t - a.t)
    local out = {}
    for k, va in pairs(a.v) do
        local vb = b.v[k]
        if type(va) == "number" and type(vb) == "number" then
            out[k] = tr.angles[k] and lerp_yaw(va, vb, f) or lerp(va, vb, f)
        else
            out[k] = vb
        end
    end
    local q = tr.rot
    if q then
        out[q[1]], out[q[2]], out[q[3]] = slerp_rot(a.v[q[1]], a.v[q[2]], a.v[q[3]], b.v[q[1]], b.v[q[2]], b.v[q[3]], f)
    end
    return out
end
