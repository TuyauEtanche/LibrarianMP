-- LibrarianMP — online co-op for Librarian: Tidy Up the Arcane Library! (UE4SS Lua mod)
--
-- Every player runs their own copy of the game, loaded from the SAME save. This mod:
--   * sends your position to the other players and shows each of them as an avatar with a name tag;
--   * tells the others when you pick a book up (it disappears from their library) and where it
--     ends up when you put it down (it moves there in theirs). A book you shelve is shelved in their
--     game with the bookcase's own InsertBook, so it counts toward their rows and progress too;
--   * streams a book you drop or throw while it falls, so the others see it fall live;
--   * other players are drawn with a model of your choice: the game's body, a picture that faces
--     you (billboard) or any mesh (see "player models"); Ctrl+F6 turns billboard pictures;
--   * Ctrl+F7 writes discovery.txt (the game's book/bookcase classes) for the next version;
--   * Ctrl+F5 connects to the others (the network is not started at boot): joins a friend who is
--     hosting, else hosts; then the host's save is fetched and loaded;
--   * Ctrl+F8 writes the connection status to the UE4SS log.
--
-- Networking is done by the bridge: LibrarianMP-Net.dll loaded into the game (no separate program,
-- since Smart App Control blocks new unsigned exes), or else LibrarianMP-Bridge.exe, which this mod
-- starts. Either way the two talk through files in Mods/LibrarianMP/ipc. By default it uses Steam peer-to-peer (friends join whoever is hosting,
-- no server needed); the relay servers in config.json are the fallback. Every game-object change happens inside the character's tick (the game
-- thread): changing objects from UE4SS's async loops is what crashed the Archipelago mod.

local VERSION = "0.3.44"
-- The bridge exe keeps its own version, bumped only when bridge/ changes: every new unsigned exe
-- can be blocked by Windows Smart App Control, so mod-only updates keep launching the same one.
local BRIDGE_VERSION = "0.3.10"
-- The bridge as a DLL loaded into the game (bridge/dll.go), with its own version too.
local NET_VERSION = "0.6.0"
local MOD = "LibrarianMP"

local json = require("json")
local ipc = require("ipc")
local savesync = require("savesync")

local ROOT = "Mods/LibrarianMP"
local CHAR_BP = "/Game/Librarian/Blueprints/Character/BP_LibrarianCharacter.BP_LibrarianCharacter_C"
local CASE_BP = "/Game/Librarian/Gimmick/G01/Blueprint/BP_BookCase.BP_BookCase_C"

local function log(msg) print(("[%s] %s\n"):format(MOD, tostring(msg))) end

-- ------------------------------------------------------------------ config
local DEFAULTS = {
    server = "", tls = false, password = "", room = "library", name = "",
    mode = "both",           -- "both": Steam friends and relay players in one session; "steam": Steam
                             -- peer-to-peer, relay as fallback; "relay": relay only
    servers = nil,           -- list of { server = "host:port", tls = bool }, tried in order
    sync_books = true,       -- send/apply book pick-ups and put-downs
    real_shelving = true,    -- shelve other players' books with the game's own InsertBook (counts progress)
    shelve_glow = true,      -- give others' shelved books the game's placement glow (yellow / faint orange)
    avatar_anim = true,      -- give avatars the character's animation blueprint (idle pose)
    model = "3d",            -- how the others see me, if they have that model (see "player models")
    others_model = "",       -- how I see everyone else; "" = each player's own "model"
    player_models = nil,     -- { ["name"] = "model" }: how I see one player (wins over others_model)
    models = nil,            -- { ["name"] = { type = ..., ... } }: my own models, beside the built-in ones
    pose_hz = 15,
    live_drops = true,
    show_carried = true,     -- show the book another player picked up in front of them (else hide it)       -- stream a dropped book's position while it falls (and show others' falling)
    landing = "snap",        -- another player's thrown book: "snap" settles under physics, then moves to
                             -- exactly where it rests for the thrower (same for both players);
                             -- "physics" leaves it where your physics settled it (may differ by a bit)
    interp_delay = 0.15,     -- seconds remote players and falling books are shown behind, to smooth them
    log_messages = false,    -- log every network message (debugging)
    trace = false,           -- write LibrarianMP-trace.log from the start (Ctrl+F9 toggles it in game)
    net = "auto",            -- the bridge: "dll" (inside the game), "exe" (separate program), "auto" (dll, else exe)
    join_button = false,     -- add a "Join Player" row to the title and pause menus (off: it crashed 0.3.42)
    menu_delay = 1.0,        -- seconds a menu is on screen before the row is added
    menu_start = 8,          -- seconds after the mod loads before menus are looked at
    autoconnect = false,     -- true: connect when the game starts; false: only when you press Ctrl+F5 in a level
    auto_update = true,      -- look for a newer release on GitHub at start and offer it (Ctrl+F11);
                             -- "test": look every 90 s and install + restart with no questions
    save_sync = true,        -- joining: load the host's save (own saves backed up first); hosting: send it
    coop_slot = 30,          -- the save slot a joiner's copy of the host's save goes into
}
local cfg = {}
do
    local f = io.open(ROOT .. "/config.json", "r")
    local raw = f and f:read("a"); if f then f:close() end
    local parsed = raw and json.decode(raw) or nil
    for k, v in pairs(DEFAULTS) do cfg[k] = v end
    if type(parsed) == "table" then for k, v in pairs(parsed) do cfg[k] = v end end
    if not parsed then log("config.json missing or unreadable: using defaults") end
    if type(cfg.name) ~= "string" or cfg.name:match("^%s*$") then cfg.name = os.getenv("USERNAME") or "Librarian" end
end

-- ------------------------------------------------------------------ state
local S = {
    net = "off", net_msg = "", my_id = nil, started = false,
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
    carried = {},        -- peer id -> { b=, name= }: the book they last picked up, shown in front of them
    flying = {},         -- book full name -> { b=, tr=, t= }: someone else's book falling, shown live
    pending = {},        -- book messages waiting for a world to apply into
    want_dump = false, want_status = false, want_trace = false, want_mark = false, want_update = false,
    watch = {},          -- book full name -> { b=, till= }: books the trace follows
    clock = 0,
    -- Save sync (kept across level loads): phase nil | "ask" | "receiving" | "loading" | "done".
    save = { phase = nil, asked_t = nil, tries = 0, host = nil, pct = 0, out = nil },
}

-- ------------------------------------------------------------------ helpers
local function v3(v)
    if not v then return nil end
    local x, y, z
    pcall(function() x, y, z = v.X, v.Y, v.Z end)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    return { X = x, Y = y, Z = z }
end
local function rot(r)
    local p, y, ro
    pcall(function() p, y, ro = r.Pitch, r.Yaw, r.Roll end)
    if type(y) ~= "number" then return nil end
    return { Pitch = p or 0, Yaw = y, Roll = ro or 0 }
end
local function valid(o)
    local ok, v = pcall(function() return o ~= nil and o:IsValid() end)
    return ok and v
end
local function full_name(o)
    local n; pcall(function() n = o:GetFullName() end); return n
end
local function r1(x) return math.floor(x * 10 + 0.5) / 10 end
local function lerp(a, b, t) return a + (b - a) * t end
local function lerp_yaw(a, b, t)
    local d = (b - a + 540) % 360 - 180
    return a + d * t
end

local function send(m) ipc.send(m) end

-- A tumbling book's rotation can't be interpolated angle by angle: when its pitch passes 90 degrees
-- the game flips yaw and roll by 180, and blending those separately spins the book wildly between
-- two samples. Blend the rotations as quaternions instead (same conventions as UE's FRotator/FQuat).
local D2R, R2D = math.pi / 180, 180 / math.pi
local function rot_to_quat(p, y, r)
    local sp, cp = math.sin(p * D2R / 2), math.cos(p * D2R / 2)
    local sy, cy = math.sin(y * D2R / 2), math.cos(y * D2R / 2)
    local sr, cr = math.sin(r * D2R / 2), math.cos(r * D2R / 2)
    return { cr * sp * sy - sr * cp * cy, -cr * sp * cy - sr * cp * sy,
             cr * cp * sy - sr * sp * cy, cr * cp * cy + sr * sp * sy }
end
local function norm180(a) return (a + 180) % 360 - 180 end
local function quat_to_rot(q)
    local x, y, z, w = q[1], q[2], q[3], q[4]
    local s = z * x - w * y
    local yaw = math.atan(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)) * R2D
    if s < -0.4999995 then return -90, yaw, norm180(-yaw - 2 * math.atan(x, w) * R2D) end
    if s > 0.4999995 then return 90, yaw, norm180(yaw - 2 * math.atan(x, w) * R2D) end
    return math.asin(2 * s) * R2D, yaw, math.atan(-2 * (w * x + y * z), 1 - 2 * (x * x + y * y)) * R2D
end
--- Rotation between two FRotator-like {p, y, r} triples, t in 0..1, along the shortest arc.
local function slerp_rot(pa, ya, ra, pb, yb, rb, t)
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
local function track_new(angles, rot) return { list = {}, off = nil, angles = angles or {}, rot = rot } end

local function track_push(tr, ts, v)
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
local function track_sample(tr)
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

-- ------------------------------------------------------------------ bridge start
-- Windows paths for the bridge (left alone off Windows, in tests).
local function native(path)
    if package.config:sub(1, 1) ~= "\\" then return path end
    return (path:gsub("/", "\\"))
end

-- The bridge DLL as a Lua function lmp(op, ...) (see bridge/dll.go), loaded once; nil, why when it
-- is missing or Windows refuses it (Smart App Control).
local net_lib_fn, net_lib_err
local function net_lib()
    if net_lib_fn or net_lib_err then return net_lib_fn, net_lib_err end
    local lib = cfg.net_lib or native(ROOT .. "/bridge/LibrarianMP-Net-" .. NET_VERSION .. ".dll")
    local f = io.open(lib, "rb")
    if not f then net_lib_err = "not found: " .. lib; return nil, net_lib_err end
    f:close()
    local open, err = package.loadlib(lib, "luaopen_lmpnet")
    if not open then net_lib_err = "could not be loaded (" .. tostring(err) .. ")" end
    net_lib_fn = open
    return net_lib_fn, net_lib_err
end

local function start_bridge()
    math.randomseed(os.time())
    local session = ("%d-%06d"):format(os.time(), math.random(0, 999999))
    S.net = "starting"
    local ok, err = ipc.init(ROOT .. "/ipc", session)
    if not ok then log("IPC init failed: " .. tostring(err)); S.net = "error"; return end
    if cfg.mode == "relay" and (cfg.server or "") == "" and type(cfg.servers) ~= "table" then
        S.net, S.net_msg = "error", "set \"servers\" in Mods/LibrarianMP/config.json"
        log(S.net_msg); return
    end
    local ipc_dir, cfg_path = native(ROOT .. "/ipc"), native(ROOT .. "/config.json")
    local how, launched = nil, false
    if cfg.net ~= "exe" then
        -- Versioned name: a running game keeps the loaded DLL locked, so updates never overwrite it.
        local open, err = net_lib()
        if open then
            local ok, r = pcall(open, "start", ipc_dir, session, cfg_path)
            launched = ok and r == 0
            how = "dll " .. NET_VERSION
            if not launched then log("bridge DLL did not start: " .. tostring(r)) end
        else
            -- Smart App Control or antivirus refusing the DLL ends up here.
            log("bridge DLL " .. tostring(err) .. (cfg.net == "dll" and "" or ", starting the exe"))
        end
        if not launched and cfg.net == "dll" then how = how or ("dll " .. NET_VERSION) end
    end
    if not launched and cfg.net ~= "dll" then
        -- Versioned name: a running game keeps the old exe locked, so updates never need to overwrite it.
        local exe = native(ROOT .. "/bridge/LibrarianMP-Bridge-" .. BRIDGE_VERSION .. ".exe")
        local cmd = ('start "" "%s" "%s" "%s" "%s"'):format(exe, ipc_dir, session, cfg_path)
        launched = pcall(function() os.execute(cmd) end)
        how = "exe " .. BRIDGE_VERSION
    end
    S.bridge = how
    S.started = launched
    S.save.wanted = true
    local list = {}
    for _, e in ipairs(type(cfg.servers) == "table" and cfg.servers or {}) do list[#list + 1] = tostring(e.server) end
    if #list == 0 then list[1] = tostring(cfg.server) end
    log(("v%s: bridge %s %s (session %s, mode %s, relay %s, room %s, name %s)")
        :format(VERSION, tostring(how), launched and "started" or "FAILED to start", session, tostring(cfg.mode),
            table.concat(list, ", "), cfg.room, cfg.name))
end

-- ------------------------------------------------------------------ spawning
local GS_cached
local function GS()
    if not valid(GS_cached) then GS_cached = StaticFindObject("/Script/Engine.Default__GameplayStatics") end
    return GS_cached
end

local IDENT_Q = { X = 0, Y = 0, Z = 0, W = 1 }

local function spawn(world, class_path, loc)
    local cls = StaticFindObject(class_path)
    if not valid(cls) then return nil end
    local actor
    -- UWorld:SpawnActor is UE4SS's helper; the deferred GameplayStatics route is the fallback.
    pcall(function() actor = world:SpawnActor(cls, loc, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not valid(actor) then
        pcall(function()
            local tf = { Translation = loc, Rotation = IDENT_Q, Scale3D = { X = 1, Y = 1, Z = 1 } }
            actor = GS():BeginDeferredActorSpawnFromClass(world, cls, tf, 1, nil, 1)
            if valid(actor) then GS():FinishSpawningActor(actor, tf, 1) end
        end)
    end
    if valid(actor) then return actor end
    return nil
end

-- Stand-in body: a static mesh shaped roughly like a person. Engine basic shapes first; they are
-- only present if the game cooked them, so each is tried by find and then by load.
local STANDIN_MESHES = {
    { "/Engine/BasicShapes/Cylinder.Cylinder", { X = 0.5, Y = 0.5, Z = 1.6 }, -10 },
    { "/Engine/EngineMeshes/Cylinder.Cylinder", { X = 0.5, Y = 0.5, Z = 1.6 }, -10 },
    { "/Engine/BasicShapes/Cube.Cube", { X = 0.45, Y = 0.45, Z = 1.6 }, -10 },
    { "/Engine/EngineMeshes/Cube.Cube", { X = 0.45, Y = 0.45, Z = 1.6 }, -10 },
    { "/Engine/BasicShapes/Sphere.Sphere", { X = 0.6, Y = 0.6, Z = 1.6 }, -10 },
}

local function find_mesh(path)
    local mesh = StaticFindObject(path)
    if not valid(mesh) then pcall(function() mesh = LoadAsset(path) end) end
    if not valid(mesh) then pcall(function() mesh = StaticFindObject(path) end) end
    if valid(mesh) then return mesh end
    return nil
end

local function make_standin_body(world, loc, peer)
    for _, c in ipairs(STANDIN_MESHES) do
        local mesh = find_mesh(c[1])
        if mesh then
            local a = spawn(world, "/Script/Engine.StaticMeshActor", loc)
            if a then
                local ok = pcall(function()
                    local comp = a.StaticMeshComponent
                    comp:SetMobility(2) -- Movable, or moving it later does nothing
                    comp:SetStaticMesh(mesh)
                    comp:SetCollisionEnabled(0)
                end)
                pcall(function() a:SetActorEnableCollision(false) end)
                pcall(function() a:SetActorScale3D(c[2]) end)
                if ok then
                    peer.body_z = c[3]
                    log(("stand-in body for %s: %s"):format(peer.name, c[1]))
                    return a
                end
                pcall(function() a:K2_DestroyActor() end)
            end
        end
    end
    log("no stand-in body mesh found for " .. tostring(peer.name) .. " (name tag only)")
    return nil
end

-- ------------------------------------------------------------------ player models
-- How another player is drawn. A model is a name, looked up in config "models" and then in the
-- built-in list below. Types:
--   { type = "3d" }  the game's character mesh, or the stand-in body when the pawn has none
--   { type = "billboard", image = "file.png", height = 180, z = 0, orient = 3, brightness = 0.4 }
--       a picture (in Mods/LibrarianMP/models) standing on the floor and always turned to you;
--       height in cm (width follows the picture), z raises it, orient 0-7 if it shows rotated or
--       mirrored (Ctrl+F6 cycles it in game to find the right one)
--       brightness 0-1+ scales the picture (it is unlit, so 1 glows; default config
--       billboard_brightness, else 0.4)
--   { type = "mesh", mesh = "/Game/Path/SM_Thing.SM_Thing", scale = { X = 1, Y = 1, Z = 1 }, z = 0, yaw = 0 }
--       any static mesh the game has loaded or can load
-- A name with no definition but a picture Mods/LibrarianMP/models/<name>.png is a 180 cm billboard
-- of that picture, so dropping joe.png in the folder makes "joe" a model.
-- Which model a player gets: config player_models[their name], else others_model, else the
-- model they chose for themselves (sent with their position), else "3d". A model that can't be
-- shown (missing picture, unknown name) falls back to "3d".
local MODELS_DIR = ROOT .. "/models"
local BUILTIN_MODELS = {
    ["3d"] = { type = "3d" },
    placeholder = { type = "billboard", image = "placeholder.png", height = 180 },
}
local function model_def(name)
    if type(name) ~= "string" or name == "" then return nil end
    local m = type(cfg.models) == "table" and cfg.models[name] or nil
    if type(m) ~= "table" then m = BUILTIN_MODELS[name] end
    if type(m) == "table" and type(m.type) == "string" then return m end
    -- No definition: a picture models/<name>.png is a billboard of that name.
    if name:match("^[%w_%-]+$") then
        local f = io.open(MODELS_DIR .. "/" .. name .. ".png", "rb")
        if f then
            f:close()
            m = { type = "billboard", image = name .. ".png", height = 180 }
            BUILTIN_MODELS[name] = m
            return m
        end
    end
    return nil
end
local function model_for(peer)
    local choices = { type(cfg.player_models) == "table" and cfg.player_models[peer.name] or nil,
                      cfg.others_model, peer.model }
    for i = 1, 3 do
        if model_def(choices[i]) then return choices[i] end
    end
    return "3d"
end

-- A billboard is the engine's 1 m plane mesh drawn with the material UWidgetComponent uses for
-- 3D widgets: it takes any texture as "SlateUI" and uses its alpha as the cut-out. The picture is
-- loaded from disk at runtime (ImportFileAsTexture2D). Override with "billboard_material" and
-- "billboard_param" in config.json if a game lacks these.
local BB_PLANE = "/Engine/BasicShapes/Plane.Plane"
local BB_MATERIALS = {
    "/Engine/EngineMaterials/Widget3DPassThrough_Masked.Widget3DPassThrough_Masked",
    "/Engine/EngineMaterials/Widget3DPassThrough_Translucent.Widget3DPassThrough_Translucent",
    "/Engine/EngineMaterials/Widget3DPassThrough_Masked_OneSided.Widget3DPassThrough_Masked_OneSided",
    "/Engine/EngineMaterials/Widget3DPassThrough_Translucent_OneSided.Widget3DPassThrough_Translucent_OneSided",
    "/Engine/EngineMaterials/Widget3DPassThrough_Opaque.Widget3DPassThrough_Opaque",
    "/Engine/EngineMaterials/Widget3DPassThrough.Widget3DPassThrough",
}
-- The plane faces +Z. Each orientation turns it to face the actor's +X (toward you) with the
-- plane's X axis up, down, left or right; 4-7 are the same mirrored.
-- Orientation a picture gets without "orient": 3 is the plane turned a quarter clockwise from 0,
-- which is how the engine plane's texture runs (checked in game 2026-12-02).
local BB_DEFAULT_ORIENT = 3
local BB_ORIENT = { { 90, 0, 180 }, { -90, 0, 0 }, { 0, 90, -90 }, { 0, -90, 90 } }

local function game_dir()
    if S.game_dir == nil then
        S.game_dir = false
        pcall(function()
            local dirs = rawget(_G, "IterateGameDirectories")()
            local d = dirs.Game.Binaries.Win64.__absolute_path
            if type(d) == "string" and d ~= "" then S.game_dir = d:gsub("\\", "/") end
        end)
    end
    return S.game_dir
end

local function make_billboard(world, loc, peer, def)
    if type(def.image) ~= "string" or def.image == "" then return nil, "no image set" end
    local rel = MODELS_DIR .. "/" .. def.image
    local f = io.open(rel, "rb")
    if not f then return nil, "picture not found: " .. rel end
    f:close()
    local mesh = find_mesh(BB_PLANE)
    if not mesh then return nil, "plane mesh not found" end
    local mat, mat_path
    local mats = type(cfg.billboard_material) == "string" and { cfg.billboard_material } or BB_MATERIALS
    for _, mp in ipairs(mats) do
        mat = find_mesh(mp)
        if mat then mat_path = mp; break end
    end
    if not mat then return nil, "no billboard material found" end
    local KRL = StaticFindObject("/Script/Engine.Default__KismetRenderingLibrary")
    if not valid(KRL) then return nil, "KismetRenderingLibrary not found" end
    local path = game_dir() and (game_dir() .. "/" .. rel) or rel
    local tex
    pcall(function() tex = KRL:ImportFileAsTexture2D(world, path) end)
    if not valid(tex) then return nil, "could not load " .. path end
    local w, h
    pcall(function() w, h = tex:Blueprint_GetSizeX(), tex:Blueprint_GetSizeY() end)
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then w, h = 1, 2 end
    local a = spawn(world, "/Script/Engine.StaticMeshActor", loc)
    if not a then return nil, "could not spawn the billboard actor" end
    local param = type(cfg.billboard_param) == "string" and cfg.billboard_param or "SlateUI"
    local ok, err = pcall(function()
        local comp = a.StaticMeshComponent
        comp:SetMobility(2)
        comp:SetStaticMesh(mesh)
        comp:SetCollisionEnabled(0)
        pcall(function() comp:SetCastShadow(false) end)
        local mid = comp:CreateDynamicMaterialInstance(0, mat, FName("None"))
        assert(valid(mid), "no material instance")
        mid:SetTextureParameterValue(FName(param), tex)
        pcall(function() mid:SetScalarParameterValue(FName("OpacityFromTexture"), 1) end)
        -- The 3D-widget material is unlit, so the picture glows at full strength; the tint scales it.
        local br = tonumber(def.brightness) or tonumber(cfg.billboard_brightness) or 0.4
        local tint_ok, tint_err = pcall(function() mid:SetVectorParameterValue(FName("TintColorAndOpacity"), { R = br, G = br, B = br, A = 1 }) end)
        -- Read it back and list the material's parameters, so the UE4SS log shows whether the tint took.
        local rb
        pcall(function()
            local c = mid:K2_GetVectorParameterValue(FName("TintColorAndOpacity"))
            rb = ("%.2f,%.2f,%.2f,%.2f"):format(c.R, c.G, c.B, c.A)
        end)
        local names = {}
        pcall(function()
            mid.VectorParameterValues:ForEach(function(_, v)
                local n; pcall(function() n = v:get().ParameterInfo.Name:ToString() end)
                names[#names + 1] = "vec:" .. tostring(n)
            end)
        end)
        pcall(function()
            mid.ScalarParameterValues:ForEach(function(_, v)
                local n; pcall(function() n = v:get().ParameterInfo.Name:ToString() end)
                names[#names + 1] = "scalar:" .. tostring(n)
            end)
        end)
        log(("billboard tint %.2f: set %s%s, reads back %s; material params: %s"):format(br, tint_ok and "ok" or "FAILED",
            tint_ok and "" or (" (" .. tostring(tint_err) .. ")"), tostring(rb), #names > 0 and table.concat(names, ", ") or "none listed"))
        peer.bb_tex = tex -- keep a hold of it while the avatar lives
    end)
    pcall(function() a:SetActorEnableCollision(false) end)
    if not ok then
        pcall(function() a:K2_DestroyActor() end)
        return nil, "material setup failed: " .. tostring(err)
    end
    local H = tonumber(def.height) or 180
    peer.bb = { H = H, W = H * w / h, orient = tonumber(def.orient) or BB_DEFAULT_ORIENT, z = tonumber(def.z) or 0 }
    log(("billboard for %s: %s (%dx%d, %s)"):format(peer.name, def.image, w, h, mat_path:match("([^%.]+)$")))
    return a
end

--- World rotation and scale of a billboard turned to face `yaw` (degrees).
local function bb_pose(bb, yaw)
    local o = math.floor(S.bb_orient or bb.orient or 0) % 8
    local r = BB_ORIENT[o % 4 + 1]
    local x_up = o % 4 < 2
    local sx, sy = (x_up and bb.H or bb.W) / 100, (x_up and bb.W or bb.H) / 100
    if o >= 4 then sy = -sy end
    -- facing yaw applied after the plane's own turn: q = q_yaw * q_orient
    local a, b = rot_to_quat(0, yaw, 0), rot_to_quat(r[1], r[2], r[3])
    local q = { a[4] * b[1] + a[1] * b[4] + a[2] * b[3] - a[3] * b[2],
                a[4] * b[2] - a[1] * b[3] + a[2] * b[4] + a[3] * b[1],
                a[4] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[4],
                a[4] * b[4] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3] }
    local p, y, ro = quat_to_rot(q)
    return { Pitch = p, Yaw = y, Roll = ro }, { X = sx, Y = sy, Z = 1 }
end

local function make_mesh_body(world, loc, peer, def)
    local mesh = type(def.mesh) == "string" and find_mesh(def.mesh)
    if not mesh then return nil, "mesh not found: " .. tostring(def.mesh) end
    local a = spawn(world, "/Script/Engine.StaticMeshActor", loc)
    if not a then return nil, "could not spawn the mesh actor" end
    local ok = pcall(function()
        local comp = a.StaticMeshComponent
        comp:SetMobility(2)
        comp:SetStaticMesh(mesh)
        comp:SetCollisionEnabled(0)
    end)
    pcall(function() a:SetActorEnableCollision(false) end)
    if not ok then pcall(function() a:K2_DestroyActor() end); return nil, "mesh setup failed" end
    if type(def.scale) == "table" then pcall(function() a:SetActorScale3D(def.scale) end) end
    peer.body_z, peer.body_yaw = tonumber(def.z) or 0, tonumber(def.yaw) or 0
    return a
end

local function make_3d_body(pawn, world, loc, peer)
    local a = spawn(world, "/Script/Engine.SkeletalMeshActor", loc)
    if a then
        pcall(function() a:SetActorEnableCollision(false) end)
        local comp; pcall(function() comp = a.SkeletalMeshComponent end)
        local my_mesh; pcall(function() my_mesh = pawn.Mesh end)
        local asset
        pcall(function() asset = my_mesh.SkeletalMeshAsset end)
        if not valid(asset) then pcall(function() asset = my_mesh:GetSkeletalMeshAsset() end) end
        if not valid(asset) then pcall(function() asset = my_mesh.SkeletalMesh end) end
        local set = false
        if valid(comp) and valid(asset) then
            set = pcall(function() comp:SetSkeletalMeshAsset(asset) end)
            if not set then set = pcall(function() comp:SetSkeletalMesh(asset, false) end) end
            if cfg.avatar_anim then
                pcall(function()
                    local ac = my_mesh.AnimClass
                    if valid(ac) then comp:SetAnimInstanceClass(ac) end
                end)
            end
        end
        log(("avatar for %s spawned (mesh %s)"):format(peer.name, set and "copied" or "NOT set"))
        if not set then
            -- First-person game: the pawn has no full-body mesh to copy. Use a stand-in body.
            pcall(function() a:K2_DestroyActor() end)
            a = make_standin_body(world, loc, peer)
        end
    else
        log("could not spawn an avatar for " .. tostring(peer.name))
    end
    return a
end

local function make_avatar(pawn, world, peer)
    local loc = peer.cur and { X = peer.cur.x, Y = peer.cur.y, Z = peer.cur.z } or { X = 0, Y = 0, Z = 0 }
    local name = model_for(peer)
    local def = model_def(name)
    peer.model_shown = name
    local a, why
    if def.type == "billboard" then
        a, why = make_billboard(world, loc, peer, def)
    elseif def.type == "mesh" then
        a, why = make_mesh_body(world, loc, peer, def)
    elseif def.type ~= "3d" then
        why = "unknown model type " .. tostring(def.type)
    end
    if not a then
        if def.type ~= "3d" then log(("model %s for %s: %s; using 3d"):format(name, peer.name, tostring(why))) end
        peer.bb = nil
        a = make_3d_body(pawn, world, loc, peer)
    end
    peer.actor = a

    local t = spawn(world, "/Script/Engine.TextRenderActor", loc)
    if t then
        pcall(function()
            local tr = t.TextRender
            tr:K2_SetText(FText(peer.name))
            tr:SetHorizontalAlignment(1)
            tr:SetWorldSize(22)
            tr:SetTextRenderColor({ R = 255, G = 225, B = 140, A = 255 })
        end)
        pcall(function() t:SetActorEnableCollision(false) end)
    end
    peer.tag = t
end

local function drop_world_cache()
    -- The world key also changes when the pawn is replaced in the same world (a second load right
    -- after the first). Avatars from before are then still alive: destroy them, or they stay
    -- frozen in place next to the new ones.
    for _, peer in pairs(S.peers) do
        if valid(peer.actor) then pcall(function() peer.actor:K2_DestroyActor() end) end
        if valid(peer.tag) then pcall(function() peer.tag:K2_DestroyActor() end) end
        peer.actor, peer.tag, peer.body_z, peer.spawn_failed = nil, nil, nil, nil
        peer.bb, peer.bb_tex, peer.body_yaw, peer.model_shown, peer.bb_scale = nil, nil, nil, nil, nil
    end
    S.book_index, S.book_index_t = nil, -1e9
    S.bag, S.settling, S.cases, S.flying, S.carried, S.landing, S.shelving, S.glowed, S.glowcheck = {}, {}, nil, {}, {}, {}, {}, {}, {}
    S.skill, S.shelve_queue, S.pawn = {}, {}, nil
end

local function destroy_avatar(peer)
    if valid(peer.actor) then pcall(function() peer.actor:K2_DestroyActor() end) end
    if valid(peer.tag) then pcall(function() peer.tag:K2_DestroyActor() end) end
    peer.actor, peer.tag, peer.body_z = nil, nil, nil
    peer.bb, peer.bb_tex, peer.body_yaw, peer.model_shown, peer.bb_scale = nil, nil, nil, nil, nil
end

-- ------------------------------------------------------------------ books
local function book_key(book)
    local aidx, ch
    pcall(function()
        local info = book.ItemInfo
        aidx, ch = tonumber(info.AssetIdx), tonumber(info.Chapter)
    end)
    if aidx == nil or ch == nil then return nil end
    return ("book:%d|%d"):format(aidx, ch)
end

--- key -> list of book actors, rebuilt at most every 5 s on a miss.
local function find_books(key, allow_rebuild)
    if (not S.book_index) or (allow_rebuild and S.clock - S.book_index_t > 5) then
        S.book_index, S.book_index_t = {}, S.clock
        local all = FindAllOf("BP_GrabbingBook_C") or {}
        for _, b in pairs(all) do
            local k = valid(b) and book_key(b)
            if k then
                local l = S.book_index[k]; if not l then l = {}; S.book_index[k] = l end
                l[#l + 1] = b
            end
        end
    end
    local l = S.book_index[key]
    if l then
        local out = {}
        for _, b in ipairs(l) do if valid(b) then out[#out + 1] = b end end
        if #out > 0 or not allow_rebuild then return out end
    end
    if allow_rebuild and S.clock - S.book_index_t > 5 then return find_books(key, false) end
    return {}
end

local function bag_items(pawn)
    local list = {}
    pcall(function()
        local items = pawn.ItemBagComponent.Items
        local n = #items
        for i = 1, math.min(n, 64) do
            local b = items[i]
            pcall(function() if b.get then b = b:get() end end)
            if valid(b) then list[#list + 1] = b end
        end
    end)
    return list
end

--- Every bookcase by full name, rebuilt once per world (bookcases are placed in the level, so
--- their names match on every player's machine).
local function cases_by_name(rebuild)
    if S.cases and not rebuild then return S.cases end
    S.cases = {}
    pcall(function()
        for _, c in pairs(FindAllOf("BookCaseBase") or {}) do
            local n = valid(c) and full_name(c)
            if n then S.cases[n] = c end
        end
    end)
    return S.cases
end

--- Which bookcase slot holds this book, if any: case object, its full name, and the 0-based slot.
local function find_case_slot(book)
    local name = full_name(book)
    local fc, fn, fi
    for cname, c in pairs(cases_by_name(false)) do
        if valid(c) then
            pcall(function()
                local pbi = c.PlacingBookInfo
                for i = 1, #pbi do
                    local b = pbi[i]
                    if valid(b) and full_name(b) == name then fc, fn, fi = c, cname, i - 1; return end
                end
            end)
            if fc then break end
        end
    end
    return fc, fn, fi
end

local function slot_book(case, idx)
    local b
    pcall(function() b = case.PlacingBookInfo[idx + 1] end)
    if valid(b) then return b end
    return nil
end

local function set_book_hidden(b, hidden)
    pcall(function() b:SetActorHiddenInGame(hidden) end)
    pcall(function() b:SetActorEnableCollision(not hidden) end)
end

--- The part of a book that physics moves. A dropped book's mesh (SM_Book_1) simulates on its
--- own and leaves the actor behind at hand height, so its pose is the mesh's, not the actor's.
local function book_mesh(b)
    local m
    pcall(function() m = b.SM_Book_1 end)
    if valid(m) then return m end
    pcall(function() m = b:K2_GetRootComponent() end)
    if valid(m) then return m end
    return nil
end

local function near_origin(loc) return math.abs(loc.X) + math.abs(loc.Y) + math.abs(loc.Z) < 1 end

--- World location and rotation of a book as seen on screen; nil if unknown or not a real place.
local function book_pose(b)
    local loc, r
    local mesh = book_mesh(b)
    if mesh then pcall(function() loc = v3(mesh:K2_GetComponentLocation()); r = rot(mesh:K2_GetComponentRotation()) end) end
    if not (loc and r) then pcall(function() loc = v3(b:K2_GetActorLocation()); r = rot(b:K2_GetActorRotation()) end) end
    if loc and r and not near_origin(loc) then return loc, r end
    return nil
end

--- Put a book at a world pose: the actor, then the mesh (which may be detached by physics).
local function set_book_pose(b, loc, r)
    pcall(function() b:K2_SetActorLocationAndRotation(loc, r, false, {}, true) end)
    local mesh = book_mesh(b)
    if mesh then pcall(function() mesh:K2_SetWorldLocationAndRotation(loc, r, false, {}, true) end) end
end

-- Books lying still are drawn by the game as instances of BP_HISM_Manager (a cheap floor copy);
-- the book actor itself is shown only while it is in use. From the game's own calls (trace):
--   SetActorVisible(true)  shows the actor and hides its floor copy (UpdateInstance at 0,0,0);
--   SetActorVisible(false) hides the actor and puts the floor copy where the actor is;
--   SetSimulate(false)     puts the book to rest: physics off, then SetActorVisible(false);
--   SetSimulate(true)      physics on (a drop).
-- The game picks a book up with SetSimulate(false) then SetActorVisible(true), and it also swaps
-- books near the crosshair back and forth on its own, so a book we move is kept visible each tick.

--- Take a book over so we can move it (someone else carries or throws it), in the game's order:
--- stop physics (which rests it), then show the actor and hide its floor copy. Then move it.
local function freeze_and_move(b, loc, r)
    local ok = pcall(function() b:SetSimulate(false) end)
    if not ok then
        local mesh = book_mesh(b)
        if mesh then pcall(function() mesh:SetSimulatePhysics(false) end) end
    end
    pcall(function() b:SetActorVisible(true) end)
    if loc and not near_origin(loc) then set_book_pose(b, loc, r) end
end

--- While we move a book, keep it shown: the game may have swapped it back to its floor copy.
local function keep_shown(b)
    local h; pcall(function() h = b.bHidden end)
    if h == true then pcall(function() b:SetActorVisible(true) end); pcall(function() b:SetActorHiddenInGame(false) end) end
end

--- Make a book a normal loose book again where it now is: solid, and under physics, so it
--- settles on the floor here (even if the floor is a little lower than for the thrower) and can
--- be bumped and picked up.
--- (The game's SetSimulate also lets the book turn back into its floor copy once it rests.)
local function unfreeze(b)
    pcall(function() b:SetActorVisible(true) end)
    pcall(function() b:SetActorHiddenInGame(false) end)
    pcall(function() b:SetActorEnableCollision(true) end)
    local ok = pcall(function() b:SetSimulate(true) end)
    if not ok then
        local mesh = book_mesh(b)
        if mesh then
            pcall(function() mesh:SetCollisionEnabled(3) end) -- QueryAndPhysics
            pcall(function() mesh:SetSimulatePhysics(true) end)
        end
    end
end

--- Leave a book at rest where it is, as the game does once a book has stopped: SetSimulate(false)
--- (actor hidden, floor copy placed here). If that call is missing, let physics settle it.
local function settle_here(b)
    pcall(function() b:SetActorEnableCollision(true) end)
    local ok = pcall(function() b:SetSimulate(false) end)
    if not ok then unfreeze(b) end
end

local function in_my_bag(pawn, b)
    local n = full_name(b)
    for _, it in ipairs(bag_items(pawn)) do if full_name(it) == n then return true end end
    return false
end

-- ------------------------------------------------------------------ book trace (Ctrl+F9, mark Ctrl+F10)
-- Writes LibrarianMP-trace.log next to the game exe: every book message in and out, and 10 times
-- a second the state of each book involved (actor and mesh position, hidden, on ground, physics,
-- what the mesh is attached to), for 15 s after its last event.
local TRACE_FILE = "LibrarianMP-trace.log"
local trace_f
local function short(n) return n and (n:match("([^%.:]+)$") or n) or "?" end
local function trace(line)
    if trace_f then pcall(function() trace_f:write(("%8.2f "):format(S.clock), line, "\n"); trace_f:flush() end) end
end
local function trace_watch(b)
    if not trace_f or not valid(b) then return end
    local n = full_name(b)
    if n then S.watch[n] = { b = b, till = S.clock + 15 } end
end
local function fmt3(l) return l and ("%.0f,%.0f,%.0f"):format(l.X, l.Y, l.Z) or "-" end
local function book_state(b)
    local aloc, mloc, hid, ground, sim, simbp, attach, coll
    pcall(function() aloc = v3(b:K2_GetActorLocation()) end)
    local mesh = book_mesh(b)
    if mesh then
        pcall(function() mloc = v3(mesh:K2_GetComponentLocation()) end)
        pcall(function() sim = mesh:IsSimulatingPhysics(FName("None")) end)
        pcall(function() attach = short(full_name(mesh:GetAttachParent())) end)
    end
    pcall(function() simbp = b:IsSimulatePhysics() end)
    pcall(function() hid = b.bHidden end)
    pcall(function() ground = b.IsOnGround end)
    pcall(function() coll = b:GetActorEnableCollision() end)
    local tick, tl
    pcall(function() tick = b:IsActorTickEnabled() end)
    pcall(function() tl = b.ToBookCase:IsPlaying() end)
    return ("actor=%s mesh=%s hidden=%s ground=%s sim=%s simBP=%s coll=%s attach=%s tick=%s shelving=%s"):format(fmt3(aloc), fmt3(mloc),
        tostring(hid), tostring(ground), tostring(sim), tostring(simbp), tostring(coll), tostring(attach), tostring(tick), tostring(tl))
end
local function trace_start(pawn)
    -- Keep the log from growing without end when tracing is always on: start a fresh one past 5 MB.
    pcall(function()
        local f = io.open(TRACE_FILE, "r")
        if f then
            local size = f:seek("end"); f:close()
            if size and size > 5 * 1024 * 1024 then os.remove(TRACE_FILE .. ".old"); os.rename(TRACE_FILE, TRACE_FILE .. ".old") end
        end
    end)
    trace_f = io.open(TRACE_FILE, "a")
    if not trace_f then log("could not open " .. TRACE_FILE); return end
    S.watch = {}
    trace(("=== trace start, LibrarianMP %s, map %s, me #%s"):format(VERSION, S.map, tostring(S.my_id)))
    local b = FindFirstOf("BP_GrabbingBook_C")
    if valid(b) then
        local root; pcall(function() root = short(full_name(b:K2_GetRootComponent())) end)
        trace(("sample book %s root=%s mesh=%s"):format(short(full_name(b)), tostring(root), tostring(book_mesh(b) and short(full_name(book_mesh(b))))))
    end
    log("trace on: " .. TRACE_FILE)
end
-- The game's own book and floor-copy calls, logged while the trace is on: what it does when you
-- pick a book up, drop it and it comes to rest is what other players' books should mirror.
local BOOK_BP = "/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C"
local BOOK_FNS = { "SetActorVisible", "SetSimulate", "GrabFromPlayer", "HoldCancel", "DetachActor", "Cancel",
                   "AddImpulse", "MoveToSpaceArea", "SpawnBehindPlayer", "TeleportEffect", "SetBookInfo", "RefreshInfo",
                   "MoveToBookCase", "ToBookCase__FinishedFunc", "Correct", "CorrectEffect__FinishedFunc",
                   "ToggleSameTypeEffect", "ToggleMeshEffectBP", "MoveToCaseWithSkill", "GrabFromSkill",
                   "BezierCurveMove__FinishedFunc", "GoToPath__FinishedFunc", "ToCenterPoint__FinishedFunc",
                   "RotateFromCenter__FinishedFunc" }
-- Shelving: how the game animates a book into its slot is what a shelving from another player
-- must reproduce.
local CASE_FNS = { "InsertBook", "BookDetached", "SetPlacingBookInfo", "BookDonePlace_Event", "BackToCorrectPlace",
                   "ToggleCorrectBookCaseEffect", "Shelve", "ReturnBookToCase", "Looking", "EndLooking" }
-- Spells (Auto-Shelving): which of these the game calls, and in what order with the book calls.
local CHAR_FNS = { "AutoShelve", "TryExecuteSkillBySlot", "MajorSkillUsed", "FinalSkillUsed" }
local HISM_FNS = { "UpdateInstance", "UpdateWPO", "SetCustomData" }
local trace_hooked, trace_hook_asked = false, false
local info_fields -- field names of the Info struct the floor-copy manager takes

local function arg_str(a)
    local v = a
    pcall(function() if type(a) == "userdata" and a.get then v = a:get() end end)
    if type(v) ~= "userdata" then return tostring(v) end
    local l = v3(v); if l then return fmt3(l) end
    local tr; pcall(function() tr = v3(v.Translation) end); if tr then return "T=" .. fmt3(tr) end
    if info_fields then
        local parts = {}
        for _, f in ipairs(info_fields) do
            local fv; pcall(function() fv = v[f] end)
            if type(fv) ~= "userdata" then parts[#parts + 1] = f .. "=" .. tostring(fv) end
        end
        if #parts > 0 then return "{" .. table.concat(parts, " ") .. "}" end
    end
    local n = full_name(v); if n then return short(n) end
    return "?"
end

local function hism_class_path()
    local m = FindFirstOf("BP_HISM_Manager_C")
    if not valid(m) then return nil end -- calling into a null object crashes the game, pcall or not
    local n; pcall(function() n = m:GetClass():GetFullName() end)
    return n and n:match("^%S+%s+(.+)$")
end

local function register_trace_hooks()
    if trace_hooked then return end
    trace_hooked = true
    local hp = hism_class_path()
    -- Field names of the Info struct (from UpdateInstance's parameter), for printing.
    pcall(function()
        local fn = hp and StaticFindObject(hp .. ":UpdateInstance")
        if not valid(fn) then return end
        fn:ForEachProperty(function(prop)
            if prop:GetFName():ToString() == "Info" then
                info_fields = {}
                prop:GetStruct():ForEachProperty(function(f) info_fields[#info_fields + 1] = f:GetFName():ToString() end)
            end
        end)
    end)
    trace(("floor-copy manager %s, Info fields: %s"):format(tostring(hp), info_fields and table.concat(info_fields, ",") or "?"))
    local function hook(path, label, is_book)
        local ok, err = pcall(function()
            RegisterHook(path, function(self, ...)
                if not trace_f then return end
                local args = {}
                for i, a in ipairs({ ... }) do args[i] = arg_str(a) end
                local o; pcall(function() o = self:get() end)
                local extra = ""
                if is_book == "case" and valid(o) then
                    pcall(function() extra = (" | AutoShelving=%s AutoShelveNum=%s"):format(tostring(o.AutoShelving), tostring(o.AutoShelveNum)) end)
                elseif is_book == "char" and valid(o) then
                    pcall(function() extra = " | IsAutoShelving=" .. tostring(o.IsAutoShelving) end)
                elseif is_book and valid(o) then
                    extra = " | " .. book_state(o)
                end
                trace(("game %s(%s) %s%s"):format(label, table.concat(args, ", "), short(full_name(o)), extra))
            end)
        end)
        if not ok then trace("could not hook " .. label .. ": " .. tostring(err)) end
    end
    for _, f in ipairs(BOOK_FNS) do hook(BOOK_BP .. ":" .. f, f, true) end
    for _, f in ipairs(CASE_FNS) do hook(CASE_BP .. ":" .. f, "case." .. f, "case") end
    for _, f in ipairs(CHAR_FNS) do hook("/Script/Librarian.LibrarianCharacter:" .. f, "char." .. f, "char") end
    if hp then for _, f in ipairs(HISM_FNS) do hook(hp .. ":" .. f, "HISM." .. f, false) end end
    trace("game calls hooked")
end

local function trace_stop()
    if trace_f then trace("=== trace stop"); pcall(function() trace_f:close() end) end
    trace_f = nil; S.watch = {}
    log("trace off")
end
local function trace_tick(pawn)
    if S.want_trace then S.want_trace = false; if trace_f then trace_stop() else trace_start(pawn) end end
    if not trace_f then return end
    -- Hook the game's functions only once the level has settled: done right as it loads (trace
    -- on from the start, 0.3.19) both games crashed at that moment.
    if not trace_hook_asked and S.clock - (S.world_t or S.clock) > 3 then
        trace_hook_asked = true; ExecuteInGameThread(register_trace_hooks)
    end
    if S.want_mark then S.want_mark = false; trace("=== MARK (Ctrl+F10)") end
    S.trace_acc = (S.trace_acc or 0) + 1
    if S.clock - (S.trace_t or -1) < 0.1 then return end
    S.trace_t = S.clock
    local me; pcall(function() me = v3(pawn:K2_GetActorLocation()) end)
    for n, w in pairs(S.watch) do
        if S.clock > w.till or not valid(w.b) then S.watch[n] = nil
        else trace(("  %s %s me=%s"):format(short(n), book_state(w.b), fmt3(me))) end
    end
end

--- Run a game call that would otherwise fire our own hooks and echo the change back.
local function applying(fn)
    S.applying = true
    local ok, err = pcall(fn)
    S.applying = false
    return ok, err
end

--- Take a book off whatever shelf holds it here, the way the game does when a player grabs it.
local function detach_here(b)
    local case, cname, idx = find_case_slot(b)
    if not case then return false end
    local ok = applying(function() case:BookDetached(b) end)
    -- If the game's own detach did not clear the slot, clear it directly.
    if slot_book(case, idx) and full_name(slot_book(case, idx)) == full_name(b) then
        applying(function() case:SetPlacingBookInfo(idx, nil) end)
    end
    return ok
end

--- The game's verdict on a book it has just been told to shelve. Traced (0.3.27): InsertBook calls
--- the book's Correct(IsAbsCorrect) at once for the right bookcase, which sets NeedPlayCorrectEffect
--- and "Is Abs Correct"; the glow itself (timeline CorrectEffect: yellow for the right slot, faint
--- orange for the right bookcase in the wrong order) only starts when the shelving animation ends
--- (ToBookCase__FinishedFunc) and lasts 1 s, after which the game draws the book as its floor copy.
--- No Correct means a wrong bookcase: no glow.
--- Returns "abs", "near", "none", or nil if the flags can't be read.
local function placement_glow(b)
    local need, abs
    pcall(function() need = b.NeedPlayCorrectEffect end)
    pcall(function() abs = b["Is Abs Correct"] end)
    if type(need) ~= "boolean" then return nil end
    if not need then return "none" end
    return abs == true and "abs" or "near"
end

local function glow_playing(b)
    local on; pcall(function() on = b.CorrectEffect:IsPlaying() end)
    return on
end

--- Last resort: run the game's own end of the shelving animation, which starts the glow. Done
--- only if starting the glow's timeline didn't work; the book is put back if it moved.
local function finish_like_game(b, pose)
    local ok, err = applying(function() b:ToBookCase__FinishedFunc() end)
    local now = book_pose(b)
    if pose and now and math.abs(now.X - pose.loc.X) + math.abs(now.Y - pose.loc.Y) + math.abs(now.Z - pose.loc.Z) > 5 then
        freeze_and_move(b, pose.loc, pose.r)
        trace("glow: the game's animation end moved " .. short(full_name(b)) .. " to " .. fmt3(now) .. ": put back")
    end
    return ok, err
end

--- Start the game's placement glow on another player's book that the mod slid into its slot: the
--- game never ends its own shelving animation for it, so it never starts the glow. Skipped when
--- the game's animation did end (it started the glow itself) or for a wrong bookcase.
local function play_glow(b, sh)
    local n = full_name(b) or ""
    local g = sh.glow
    if not cfg.shelve_glow or not valid(b) then return end
    if (S.glowed[n] or -1) >= sh.t then trace("glow: the game's own animation ended on " .. short(n)); return end
    if g ~= "abs" and g ~= "near" then trace(("glow: none for %s (%s)"):format(short(n), tostring(g))); return end
    local loc, r = book_pose(b)
    local pose = loc and { loc = loc, r = r }
    local ok, err = pcall(function() b.CorrectEffect:PlayFromStart() end)
    trace(("glow: %s on %s, CorrectEffect started%s"):format(g, short(n), ok and "" or (" failed: " .. tostring(err))))
    if not ok then
        local ok2, err2 = finish_like_game(b, pose)
        trace("glow: ran the game's animation end instead" .. (ok2 and "" or (", failed: " .. tostring(err2))))
        return
    end
    S.glowcheck[n] = { b = b, t = S.clock, pose = pose }
end

--- The game shows where a held book would go (a green preview book in the slot the player aims
--- at, "Looking"/"EndLooking" on the bookcase; also the matching-shelf and same-type highlights)
--- and clears it when the book is placed or put away. For a book another player places here that
--- never happens, and the green preview stayed on the shelf. After each such placement, switch
--- all of these off, unless I hold a book myself (then they are mine and right).
local function schedule_clear()
    S.clear_at = { S.clock + 0.3, S.clock + 1.5 }
end

local function clear_highlights(pawn)
    if #bag_items(pawn) > 0 then return end
    local nc, nb = 0, 0
    for _, c in pairs(FindAllOf("BP_BookCase_C") or {}) do
        if valid(c) then
            pcall(function() c:EndLooking() end)
            pcall(function() c:ToggleCorrectBookCaseEffect(false) end)
            nc = nc + 1
        end
    end
    for _, b in pairs(FindAllOf("BP_GrabbingBook_C") or {}) do
        if valid(b) then
            pcall(function() b:ToggleSameTypeEffect(false) end)
            nb = nb + 1
        end
    end
    trace(("cleared placement highlights on %d bookcases, %d books"):format(nc, nb))
end

--- 0.2 s after starting a glow, check its timeline runs; if not, try the game's animation end.
local function glow_tick()
    for n, c in pairs(S.glowcheck) do
        if not valid(c.b) then S.glowcheck[n] = nil
        elseif S.clock - c.t > 0.2 then
            S.glowcheck[n] = nil
            local on = glow_playing(c.b)
            if on == false and (S.glowed[n] or -1) < c.t then
                local ok, err = finish_like_game(c.b, c.pose)
                trace(("glow: CorrectEffect not playing on %s, ran the game's animation end%s"):format(short(n),
                    ok and "" or (" failed: " .. tostring(err))))
            else
                trace(("glow: CorrectEffect playing on %s: %s"):format(short(n), tostring(on)))
            end
        end
    end
end

local function pick_book(m)
    local books = find_books(m.key, true)
    if #books == 0 then return nil end
    if m.obj then
        for _, c in ipairs(books) do
            local n = full_name(c) or ""
            if n:sub(-#m.obj) == m.obj then return c end
        end
    end
    return books[1]
end

local function apply_book(pawn, m)
    if not cfg.sync_books then return end
    local b = pick_book(m)
    if not b then
        log(("book %s from #%s: no such book here (different save?)"):format(m.key, tostring(m.from)))
        return
    end
    if in_my_bag(pawn, b) then
        log(("book %s: #%s has it too, but it is in your bag; keeping yours"):format(m.key, tostring(m.from)))
        return
    end
    local bname = full_name(b) or ""
    if trace_f then
        trace(("<- #%s %s %s %s | before: %s"):format(tostring(m.from), m.st, short(bname),
            m.x and ("%.0f,%.0f,%.0f"):format(m.x, m.y or 0, m.z or 0) or "", book_state(b)))
        trace_watch(b)
    end
    -- While my own dropped book is still falling, my game's physics is the authority. A "fly" or
    -- "placed" for it can only be an echo of my own messages (two bridges attached at once):
    -- applying it would freeze my book in mid-air, and I would then report it resting there.
    if S.settling[bname] and (m.st == "fly" or m.st == "placed") then return end
    -- "carry": where the holder's game shows the book in their hands, streamed while it moves.
    -- The first one (e.g. after joining) also does what "held" does.
    if m.st == "carry" then
        local c = S.carried[m.from]
        if not (c and c.name == bname) then
            apply_book(pawn, { t = "book", key = m.key, obj = m.obj, from = m.from, st = "held" })
            c = S.carried[m.from]
        end
        if c and c.name == bname and m.x and not near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then
            c.tr = c.tr or track_new(nil, { "P", "Yw", "R" })
            track_push(c.tr, m.ts, { X = m.x, Y = m.y, Z = m.z, P = m.p or 0, Yw = m.yw or 0, R = m.r or 0 })
        end
        return
    end
    local hand -- the streamed path of this book while it was carried, if any
    for id, c in pairs(S.carried) do if c.name == bname then hand = c.tr; S.carried[id] = nil end end
    local function pose_of(mm) return { X = mm.x, Y = mm.y, Z = mm.z }, { Pitch = mm.p or 0, Yaw = mm.yw or 0, Roll = mm.r or 0 } end

    if m.st == "fly" then
        -- Someone dropped or threw this book: show it falling. The first frame takes it off any
        -- shelf here and shows it; the tick moves it along the interpolated path (move_flying).
        if not (cfg.live_drops and m.x) or near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then return end
        S.remote_held[m.key] = nil
        local f = S.flying[bname]
        if not f or f.b ~= b then
            detach_here(b)
            local tr = track_new(nil, { "P", "Yw", "R" })
            if hand and #hand.list > 0 then
                -- Thrown from the hands we were showing: the flight continues the carried path
                -- (same clock), so it leaves the hand where it was instead of hopping.
                tr.list, tr.off, tr.target, tr.at = hand.list, hand.off, hand.target, hand.at
                freeze_and_move(b, nil)
            else
                freeze_and_move(b, pose_of(m))
            end
            set_book_hidden(b, false)
            f = { b = b, tr = tr }
            S.flying[bname] = f
        end
        f.t = S.clock
        track_push(f.tr, m.ts, { X = m.x, Y = m.y, Z = m.z, P = m.p or 0, Yw = m.yw or 0, R = m.r or 0 })
        return
    end
    local was_flying = S.flying[bname] ~= nil
    S.flying[bname] = nil -- any other state ends a flight
    S.landing[bname] = nil

    if m.st == "held" then
        S.remote_held[m.key] = m.from
        detach_here(b)
        -- The book they picked up is carried in front of them (move_carried); a book they picked
        -- up before it goes into their bag, out of sight.
        local prev = S.carried[m.from]
        if prev and prev.name ~= bname and valid(prev.b) then set_book_hidden(prev.b, true) end
        freeze_and_move(b, nil) -- also hides the floor copy, carried or not
        if cfg.show_carried then
            set_book_hidden(b, false)
            pcall(function() b:SetActorEnableCollision(false) end)
            S.carried[m.from] = { b = b, name = bname }
        else
            set_book_hidden(b, true)
        end

    elseif m.st == "shelved" and m.case and m.idx then
        S.remote_held[m.key] = nil
        local case = cases_by_name(false)[m.case]
        if not valid(case) then case = cases_by_name(true)[m.case] end
        local here = valid(case) and slot_book(case, m.idx)
        if here and full_name(here) == full_name(b) then set_book_hidden(b, false); return end
        set_book_hidden(b, false)
        local inserted = false
        if valid(case) and cfg.real_shelving and not here then
            detach_here(b)
            -- Start the flight from the shelf's front so it doesn't cross the library. A book shown
            -- flying here (a spell's flight, streamed) goes on from where it is now, without a hop.
            if was_flying and book_pose(b) then freeze_and_move(b, nil)
            elseif m.x then freeze_and_move(b, { X = m.x, Y = m.y, Z = m.z }, { Pitch = m.p or 0, Yaw = m.yw or 0, Roll = m.r or 0 }) end
            -- InsertBook starts the game's shelving animation (MoveToBookCase, timeline ToBookCase).
            -- For a book that wasn't grabbed here the timeline may never run (seen in a trace: the
            -- book stayed in mid-air), so make sure the book ticks, and shelve_tick checks on it.
            pcall(function() b:SetActorTickEnabled(true) end)
            pcall(function() b.ToBookCase:SetComponentTickEnabled(true) end)
            local sh = { b = b, t = S.clock, from = book_pose(b), now = was_flying }
            S.shelving[bname] = sh
            -- Clear the game's verdict from an earlier shelving so a stale one can't glow this one.
            pcall(function() b.NeedPlayCorrectEffect = false end)
            pcall(function() b["Is Abs Correct"] = false end)
            local ok, err = applying(function() case:InsertBook(m.idx, b) end)
            inserted = ok
            if not ok then log("InsertBook failed: " .. tostring(err)); S.shelving[bname] = nil
            else
                sh.glow = placement_glow(b)
                trace(("shelving %s for #%s: glow %s"):format(short(bname), tostring(m.from), tostring(sh.glow)))
            end
        end
        if not inserted and m.x then
            freeze_and_move(b, { X = m.x, Y = m.y, Z = m.z }, { Pitch = m.p or 0, Yaw = m.yw or 0, Roll = m.r or 0 })
            log(("book %s shelved by #%s: shown in place, not counted here (%s)"):format(m.key, tostring(m.from),
                not valid(case) and "bookcase not found" or (here and "that slot is taken here" or "shelving call failed")))
        end

    elseif m.st == "placed" and m.x then
        S.remote_held[m.key] = nil
        detach_here(b)
        set_book_hidden(b, false)
        local loc, r = pose_of(m)
        if near_origin(loc) then return end -- a bad report (older version): leave the book where it is
        -- Finish the landing with the game's own physics, as for a book you drop yourself: from a
        -- hair above where it came to rest for the thrower, it settles on whatever lies there here
        -- (other books included) instead of sinking into it. The game puts it to rest itself once
        -- it stops (SetSimulate(false)); land_tick does it after 6 s if the game has not.
        -- If the replayed flight already ended there (the usual case), it doesn't need lifting:
        -- "snap" just leaves it at rest on that spot, "physics" lets it settle from a hair above.
        local now = book_pose(b)
        local close = now and math.abs(now.X - loc.X) + math.abs(now.Y - loc.Y) + math.abs(now.Z - loc.Z) < 3
        if close and cfg.landing == "snap" then
            freeze_and_move(b, loc, r)
            settle_here(b)
            return
        end
        freeze_and_move(b, { X = loc.X, Y = loc.Y, Z = loc.Z + (close and 1 or 8) }, r)
        local ok = pcall(function() b:SetSimulate(true) end)
        if ok then S.landing[bname] = { b = b, t = S.clock, loc = loc, r = r } else settle_here(b) end
    end
end

--- Others' books going into a slot. The game's shelving animation can't be relied on for a book
--- that wasn't grabbed here: in traces it either never started, or (when its timeline was
--- restarted) it flew the book to the map origin, because the animation's start and end are
--- set up by the grab. So: if the book hasn't moved after 0.3 s, slide it into the slot
--- ourselves (to the slot transform the game's MoveToBookCase was given); and whatever moved it,
--- once 0.8 s have passed make sure it rests in that slot, not elsewhere.
local function shelve_tick()
    for n, sh in pairs(S.shelving) do
        local b = sh.b
        local now, nowr
        if valid(b) then now, nowr = book_pose(b) end
        local age = S.clock - sh.t
        if not valid(b) or age > 5 or not sh.target then
            if age > 1 or not valid(b) then S.shelving[n] = nil end
        elseif sh.anim then
            local u = math.min(1, (S.clock - sh.anim) / 0.5)
            local e = u * u * (3 - 2 * u)
            local a, t = sh.from, sh.target
            local p, y, r = slerp_rot(sh.fromr.Pitch, sh.fromr.Yaw, sh.fromr.Roll, t.P, t.Yw, t.R, e)
            pcall(function() set_book_pose(b, { X = lerp(a.X, t.X, e), Y = lerp(a.Y, t.Y, e), Z = lerp(a.Z, t.Z, e) },
                { Pitch = p, Yaw = y, Roll = r }) end)
            keep_shown(b)
            if u >= 1 then
                S.shelving[n] = nil
                -- At rest in the slot, as the game ends it. Show it first: SetSimulate(false) only
                -- moves the floor copy when the book is shown, and the game may have swapped it
                -- for its copy mid-slide (the copy then stayed short of the shelf).
                pcall(function() b:SetActorVisible(true) end)
                pcall(function() b:SetSimulate(false) end)
                trace("shelving done by the mod: " .. short(n))
                play_glow(b, sh)
                schedule_clear()
            end
        else
            local t = sh.target
            local moved = now and sh.from and math.abs(now.X - sh.from.X) + math.abs(now.Y - sh.from.Y) + math.abs(now.Z - sh.from.Z) > 1
            -- (A book that was flying here is already ours to move: no wait for the game's animation.)
            if not moved and (age > 0.3 or sh.now) then
                sh.from = now or sh.from
                sh.fromr = nowr or { Pitch = t.P, Yaw = t.Yw, Roll = t.R }
                sh.anim = S.clock
                trace("shelving: the game's animation did not start for " .. short(n) .. ", sliding it in")
            elseif moved and age > 0.8 then
                S.shelving[n] = nil
                local off = not now or math.abs(now.X - t.X) + math.abs(now.Y - t.Y) + math.abs(now.Z - t.Z) > 5
                if off then
                    freeze_and_move(b, { X = t.X, Y = t.Y, Z = t.Z }, { Pitch = t.P, Yaw = t.Yw, Roll = t.R })
                    pcall(function() b:SetSimulate(false) end)
                    trace(("shelving: %s ended at %s, not in its slot: moved it there"):format(short(n), now and fmt3(now) or "?"))
                    play_glow(b, sh)
                    schedule_clear()
                else
                    trace("shelving: the game's animation put " .. short(n) .. " in its slot")
                    play_glow(b, sh) -- no-op if the game's own animation end played it
                    schedule_clear()
                end
            end
        end
    end
end

--- Books landing under physics: once at rest (the game's SetSimulate(false), or ours after 6 s),
--- with landing = "snap" move them to exactly where they rest for the thrower.
local function land_tick()
    for n, l in pairs(S.landing) do
        local sim; pcall(function() sim = l.b:IsSimulatePhysics() end)
        if not valid(l.b) then
            S.landing[n] = nil
        elseif sim == false or S.clock - l.t > 6 then
            S.landing[n] = nil
            if cfg.landing == "snap" then
                local now = book_pose(l.b)
                if not now or math.abs(now.X - l.loc.X) + math.abs(now.Y - l.loc.Y) + math.abs(now.Z - l.loc.Z) > 1 then
                    freeze_and_move(l.b, l.loc, l.r)
                end
                settle_here(l.b)
            elseif sim ~= false then
                settle_here(l.b)
            end
        end
    end
end

--- Move the books others are dropping along their interpolated path (every tick).
local function move_flying()
    for n, f in pairs(S.flying) do
        if not valid(f.b) or S.clock - f.t > 10 then
            S.flying[n] = nil -- the thrower left or the final pose never came: let it fall here
            if valid(f.b) then unfreeze(f.b) end
        else
            local v = track_sample(f.tr)
            keep_shown(f.b)
            if v then
                pcall(function()
                    set_book_pose(f.b, { X = v.X, Y = v.Y, Z = v.Z }, { Pitch = v.P, Yaw = v.Yw, Roll = v.R })
                end)
            end
        end
    end
end

--- Keep each book another player is carrying in front of their avatar, at hand height (every tick).
local function move_carried()
    for id, c in pairs(S.carried) do
        local p = S.peers[id]
        if not valid(c.b) then
            S.carried[id] = nil
        elseif c.tr and #c.tr.list > 0 then
            -- Streamed from the holder's game: exactly where it is in their hands.
            local v = track_sample(c.tr)
            keep_shown(c.b)
            if v then set_book_pose(c.b, { X = v.X, Y = v.Y, Z = v.Z }, { Pitch = v.P, Yaw = v.Yw, Roll = v.R }) end
        elseif p and p.cur and p.pose and p.pose.map == S.map then
            local face = math.rad((p.cur.yaw or 0) + 90) -- the mesh faces 90 degrees off the actor
            local x, y = (p.cur.tx or p.cur.x), (p.cur.ty or p.cur.y)
            local z = (p.cur.tz or p.cur.z) - 105 + 15     -- tag is 105 above the actor centre
            keep_shown(c.b)
            set_book_pose(c.b, { X = x + math.cos(face) * 45, Y = y + math.sin(face) * 45, Z = z },
                { Pitch = 0, Yaw = (p.cur.yaw or 0) + 180, Roll = 0 })
        end
    end
end

--- Show again the books a player was carrying when they left or the connection dropped.
local function release_held(pawn, who)
    for id, c in pairs(S.carried) do
        if who == nil or id == who then
            S.carried[id] = nil
            if valid(c.b) then unfreeze(c.b) end -- it drops where they stood
        end
    end
    for k, holder in pairs(S.remote_held) do
        if who == nil or holder == who then
            S.remote_held[k] = nil
            if pawn then
                for _, b in ipairs(find_books(k, false)) do
                    if not in_my_bag(pawn, b) then set_book_hidden(b, false); unfreeze(b) end
                end
            end
        end
    end
end

--- Send a book's state, skipping exact repeats (the shelve hook and the settle check both report).
local function send_book(m)
    -- Until the host's save is loaded here, my books are not the shared ones: keep them to myself.
    if S.save.phase == "ask" or S.save.phase == "receiving" or S.save.phase == "loading" then return end
    S.sent_state = S.sent_state or {}
    local sig = table.concat({ m.st, tostring(m.case), tostring(m.idx),
        (m.st == "placed" or m.st == "fly" or m.st == "carry") and table.concat({ tostring(m.x), tostring(m.y), tostring(m.z),
            tostring(m.p), tostring(m.yw), tostring(m.r) }, ",") or "" }, "|")
    if S.sent_state[m.key] == sig then return end
    S.sent_state[m.key] = sig
    send(m)
    if trace_f then
        trace(("-> %s %s %s"):format(m.st, short(m.obj), m.x and ("%.0f,%.0f,%.0f"):format(m.x, m.y, m.z) or ""))
        for _, c in ipairs(find_books(m.key, false)) do if m.obj and (full_name(c) or ""):sub(-#m.obj) == m.obj then trace_watch(c) end end
    end
end

local function shelved_msg(b, case_name, idx)
    local k = book_key(b)
    if not k then return nil end
    local m = { t = "book", key = k, st = "shelved", obj = (full_name(b) or ""):match("([^%.:]+)$"),
                case = case_name, idx = idx }
    pcall(function()
        local loc, r = book_pose(b)
        if loc and r then
            m.x, m.y, m.z, m.p, m.yw, m.r = r1(loc.X), r1(loc.Y), r1(loc.Z), r1(r.Pitch), r1(r.Yaw), r1(r.Roll)
        end
    end)
    return m
end

--- Where my hands are: the start of a spell's flight that the others can't be shown.
local function hand_pose()
    local pawn = S.pawn
    if not valid(pawn) then return nil end
    local loc, r
    pcall(function()
        local c = pawn:GetGrabItemPositionComp()
        if valid(c) then loc = v3(c:K2_GetComponentLocation()); r = rot(c:K2_GetComponentRotation()) end
    end)
    if not loc then pcall(function() loc = v3(pawn:K2_GetActorLocation()) end) end
    if loc and not near_origin(loc) then return loc, r or { Pitch = 0, Yaw = 0, Roll = 0 } end
    return nil
end

--- Whether one of the book's own animations (a spell's flight, the slide into a slot) is playing.
local SKILL_TIMELINES = { "ToBookCase", "BezierCurveMove", "GoToPath", "ToCenterPoint", "RotateFromCenter" }
local function skill_moving(b)
    for _, tl in ipairs(SKILL_TIMELINES) do
        local playing = false
        pcall(function()
            local c = b[tl]
            if valid(c) and c:IsPlaying() == true then playing = true end
        end)
        if playing then return true end
    end
    return false
end

--- A book of mine that a spell (Auto-Shelving) sends to a shelf: it flies there on its own, so it
--- is followed like a dropped book (its flight streamed as "fly", "shelved" once it rests in its
--- slot) instead of being reported shelved the moment the game inserts it.
local function mark_skill(b)
    local n, k = full_name(b), book_key(b)
    if not (n and k) then return end
    S.skill[n] = S.clock
    S.shelve_queue[n] = nil
    -- Already reported shelved (the spell's calls came in another order): let the final
    -- "shelved" through again once it lands.
    if S.sent_state then S.sent_state[k] = nil end
    local st = S.settling[n]
    if not (st and st.skill) then
        local hl, hr = hand_pose()
        S.settling[n] = { key = k, t0 = S.clock, b = b, skill = true, hand = hl, handr = hr }
    end
end

local function auto_shelving(case)
    local on = false
    pcall(function() if S.pawn and S.pawn.IsAutoShelving == true then on = true end end)
    pcall(function() if case.AutoShelving == true then on = true end end)
    return on
end

--- Hook target: the local player (or their skill) shelving a book. Sent a moment later, from the
--- tick (flush_shelves): the spell may call MoveToCaseWithSkill on the book just after.
local function on_insert_book(case, idx, b)
    if S.applying or not S.my_id or not cfg.sync_books then return end
    if not (valid(case) and valid(b)) then return end
    local n = full_name(b)
    if not n then return end
    if (S.skill[n] and S.clock - S.skill[n] < 10) or auto_shelving(case) then
        mark_skill(b)
        trace("spell shelving " .. short(n) .. ": following its flight")
        return
    end
    local m = shelved_msg(b, full_name(case), idx)
    -- Shelved while hidden: it came out of the bag, not from my hand (a spell the hooks above
    -- didn't recognise). The others slide it in from my hands.
    local hidden; pcall(function() hidden = b.bHidden end)
    if m and hidden == true then
        local h, hr = hand_pose()
        if h then m.x, m.y, m.z, m.p, m.yw, m.r = r1(h.X), r1(h.Y), r1(h.Z), r1(hr.Pitch), r1(hr.Yaw), r1(hr.Roll) end
    end
    if m then
        S.settling[n] = nil
        S.just_shelved[n] = S.clock
        S.shelve_queue[n] = { m = m, t = S.clock }
    end
end

local function flush_shelves()
    for n, q in pairs(S.shelve_queue) do
        if S.clock - q.t >= 0.04 then
            S.shelve_queue[n] = nil
            send_book(q.m)
        end
    end
end

local function track_my_books(pawn)
    if not cfg.sync_books then return end
    local now_bag = {}
    for _, b in ipairs(bag_items(pawn)) do
        local n, k = full_name(b), book_key(b)
        if n and k then
            now_bag[n] = k
            if not S.bag[n] then
                S.settling[n] = nil
                send_book({ t = "book", key = k, st = "held", obj = n:match("([^%.:]+)$") })
            end
        end
    end
    for n, k in pairs(S.bag) do
        -- Shelved straight from the bag: the shelve hook already reported it, nothing falls.
        local js = S.just_shelved[n]
        local sk = S.settling[n] and S.settling[n].skill
        if not now_bag[n] and not (js and S.clock - js < 1) and not sk then S.settling[n] = { key = k, t0 = S.clock } end
    end
    S.bag = now_bag
end

--- Follow the books I just dropped or threw (runs at pose rate): while one moves, stream its pose
--- ("fly") so the others see it fall; once it rests (or after 6 s), send where it ended up.
--- Stream where the book in my hands is (runs at pose rate), so others show it exactly there and
--- a throw leaves from the same spot. Books in the bag but not in hand are hidden: skipped.
local function follow_carry(pawn)
    if not cfg.show_carried then return end
    S.carry_sent = S.carry_sent or {}
    local seen = {}
    for _, b in ipairs(bag_items(pawn)) do
        local n, k = full_name(b), book_key(b)
        local hidden; pcall(function() hidden = b.bHidden end)
        local js = S.just_shelved[n]
        local sk = n and S.skill[n] and S.clock - S.skill[n] < 10
        if n and k and hidden ~= true and not (js and S.clock - js < 2) and not sk then
            seen[n] = true
            local loc, r = book_pose(b)
            local sent = S.carry_sent[n]
            if loc and r and (not sent
                or math.abs(loc.X - sent.X) + math.abs(loc.Y - sent.Y) + math.abs(loc.Z - sent.Z) > 0.5
                or math.abs(r.Pitch - sent.P) + math.abs(r.Yaw - sent.Yw) + math.abs(r.Roll - sent.R) > 1) then
                S.carry_sent[n] = { X = loc.X, Y = loc.Y, Z = loc.Z, P = r.Pitch, Yw = r.Yaw, R = r.Roll }
                send_book({ t = "book", key = k, st = "carry", obj = n:match("([^%.:]+)$"),
                            ts = math.floor(S.clock * 1000 + 0.5) / 1000,
                            x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z), p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
            end
        end
    end
    for n in pairs(S.carry_sent) do if not seen[n] then S.carry_sent[n] = nil end end
end

local function follow_drops()
    for n, st in pairs(S.settling) do
        local b = st.b
        if not valid(b) then
            b = nil
            for _, c in ipairs(find_books(st.key, false)) do if full_name(c) == n then b = c end end
            st.b = b
        end
        local loc, r
        if b then loc, r = book_pose(b) end
        if not b then
            S.settling[n] = nil
        elseif not (loc and r) then
            -- No usable pose this time (e.g. at the origin while the game moves it): try again.
            if S.clock - st.t0 > (st.skill and 10 or 6) then S.settling[n] = nil end
        else
            local obj = n:match("([^%.:]+)$")
            local age = S.clock - st.t0
            local hidden; pcall(function() hidden = b.bHidden end)
            local sent = st.sent
            if cfg.live_drops and hidden ~= true and (not sent
                or math.abs(loc.X - sent.X) + math.abs(loc.Y - sent.Y) + math.abs(loc.Z - sent.Z) > 0.5
                or math.abs(r.Pitch - sent.P) + math.abs(r.Yaw - sent.Yw) + math.abs(r.Roll - sent.R) > 1) then
                st.sent = { X = loc.X, Y = loc.Y, Z = loc.Z, P = r.Pitch, Yw = r.Yaw, R = r.Roll }
                send_book({ t = "book", key = st.key, st = "fly", obj = obj, ts = math.floor(S.clock * 1000 + 0.5) / 1000,
                            x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z),
                            p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
            end
            -- At rest: under 0.5 units of movement over 0.2 s, checked from 0.8 s after the drop.
            if S.clock - (st.chk or -1e9) >= 0.2 then
                local still = st.last and math.abs(loc.X - st.last.X) + math.abs(loc.Y - st.last.Y)
                    + math.abs(loc.Z - st.last.Z) < 0.5
                st.last, st.chk = loc, S.clock
                st.still_n = still and (st.still_n or 0) + 1 or 0
                local _, cname, idx = find_case_slot(b)
                -- A spell's flight can pause on the way (books gather before they fly): it is
                -- over once the book rests in a slot (or after 4 s still, 10 s in all).
                local done
                if st.skill then
                    done = (st.still_n >= 2 and not skill_moving(b) and (cname or age > 4)) or age > 10
                else done = (still and age > 0.8) or age > 6 end
                if done then
                    if cname then
                        local m = shelved_msg(b, cname, idx)
                        -- Never shown flying (hidden all the way): the others slide it in from
                        -- my hands, where they last saw it.
                        if m and st.skill and not st.sent and st.hand then
                            local h, hr = st.hand, st.handr or {}
                            m.x, m.y, m.z = r1(h.X), r1(h.Y), r1(h.Z)
                            m.p, m.yw, m.r = r1(hr.Pitch or 0), r1(hr.Yaw or 0), r1(hr.Roll or 0)
                        end
                        if m then S.just_shelved[n] = S.clock; send_book(m) end
                    else
                        send_book({ t = "book", key = st.key, st = "placed", obj = obj,
                                    x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z),
                                    p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
                    end
                    S.settling[n] = nil
                    S.skill[n] = nil
                end
            end
        end
    end
end

-- ------------------------------------------------------------------ messages
local function peer(id, name)
    local p = S.peers[id]
    if not p then
        p = { name = name or ("Player " .. tostring(id)) }
        S.peers[id] = p
    elseif name then
        p.name = name
    end
    return p
end

-- ------------------------------------------------------------------ save sync
-- A joiner asks the host (the lowest player id: the Steam host is #1) for its save. The host saves
-- its current game into its newest autosave slot (the game rotates those anyway, so no manual
-- save is touched), then sends that slot's two files. The joiner backs up its own saves to
-- Mods/LibrarianMP/save-backups/<date>, writes the host's files into its co-op slot (coop_slot),
-- and loads that slot. Once per game session; book events are held back until then.
local SAVE_PATH_FOLDER, SAVE_PATH_GAMEDATA, SAVE_PATH_SLOTDATA = 0, 1, 2

local function saves_dir()
    local la = os.getenv("LOCALAPPDATA")
    return la and (la:gsub("\\", "/") .. "/Librarian/Saved/SaveGames") or nil
end

local function game_instance(pawn)
    local gi
    pcall(function() gi = pawn:GetWorld():GetGameInstance() end)
    if valid(gi) then return gi end
    -- UWorld:GetGameInstance is not always reachable from Lua (the 0.3.28 host answered "no game
    -- loaded"); look the instance up by class, as the save dump does.
    for _, cls in ipairs({ "BP_LibrarianGameInstance_C", "LibrarianGameInstanceBase" }) do
        pcall(function() gi = FindFirstOf(cls) end)
        if valid(gi) then return gi end
    end
    return nil
end

local function notify(text)
    log("save sync: " .. text)
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), 4.0) end
    end)
end

-- Folder of a slot, as an absolute path. Asks the game (GetSaveDataPath) and falls back to the
-- layout seen on disk (Map01/Save01, Map01/AutoSave01).
local function slot_folder(gi, map, slot, auto)
    local base = saves_dir()
    local got
    pcall(function()
        local r = gi:GetSaveDataPath(map, slot, SAVE_PATH_GAMEDATA, auto)
        got = type(r) == "string" and r or r:ToString()
    end)
    if type(got) == "string" and got ~= "" then
        got = got:gsub("\\", "/")
        local dir = got:match("^(.*)/[^/]*$") or got
        if dir:match("^%a:/") then return dir, got end
        local rel = dir:match("SaveGames/(.*)$") or dir
        if base then return base .. "/" .. rel, got end
    end
    if not base then return nil, got end
    return ("%s/Map%02d/%s%02d"):format(base, map, auto and "AutoSave" or "Save", slot), got
end

local function read_slot(dir)
    local g = savesync.read_file(dir .. "/GameData.sav")
    local sd = savesync.read_file(dir .. "/SlotData.sav")
    if not g or not sd then return nil end
    return { { name = "GameData.sav", data = g }, { name = "SlotData.sav", data = sd } }
end

-- Host: a player asked for the save. Save now, read the files a moment later (save_tick).
local function save_request(pawn, from)
    local gi = game_instance(pawn)
    if not gi then send({ t = "savefail", to = from, msg = "host has no game loaded" }); return end
    local map, slot = 1, nil
    pcall(function() map = gi.SelectedLevel end)
    pcall(function()
        local info = gi:ScanAutoSaveSlots()
        slot = info.NewestSlot
        if type(slot) ~= "number" or slot < 0 then slot = info.FirstEmptySlot end
    end)
    if type(slot) == "number" and slot >= 0 then
        local ok, err = pcall(function() gi:SaveGameData(slot, true) end)
        log(("save sync: #%s asked for the save; saved autosave slot %d of map %d (%s)")
            :format(tostring(from), slot, map, ok and "ok" or tostring(err)))
    else
        log("save sync: no autosave slot to save into; sending the newest save as it is")
    end
    S.save.out = { to = from, t = S.clock + 1.5, map = map, slot = slot }
end

local function save_send_files(pawn)
    local o = S.save.out
    S.save.out = nil
    local gi = game_instance(pawn)
    local files, from
    if gi and type(o.slot) == "number" and o.slot >= 0 then
        local dir, raw = slot_folder(gi, o.map, o.slot, true)
        log(("save sync: autosave %d is %s (game path %s)"):format(o.slot, tostring(dir), tostring(raw)))
        files = dir and read_slot(dir)
        from = dir
    end
    if not files and gi then
        -- The game's own idea of the newest save.
        pcall(function()
            local nl = gi:GetNewestSaveSlot()
            local dir = slot_folder(gi, o.map, nl.SlotNum, nl.AutoSave)
            files = dir and read_slot(dir)
            from = dir
        end)
    end
    if not files then
        send({ t = "savefail", to = o.to, msg = "host could not read its save" })
        log("save sync: could not read a save to send")
        return
    end
    savesync.queue(o.to, files, { map = o.map, ver = VERSION })
    log(("save sync: sending %s to #%s (%d bytes)"):format(tostring(from), tostring(o.to), #files[1].data + #files[2].data))
end

-- Joiner: every file arrived. Back up, write the co-op slot, load it.
local function save_install(pawn, files, map)
    local gi = game_instance(pawn)
    local base = saves_dir()
    if not gi or not base then notify("cannot find the save folder; keeping your own game"); return false end
    map = tonumber(map) or 1
    local slot = tonumber(cfg.coop_slot) or 30
    local slot_dirs = {}
    for mi = 1, 4 do
        for i = 1, 30 do slot_dirs[#slot_dirs + 1] = ("Map%02d/Save%02d"):format(mi, i) end
        for i = 1, 3 do slot_dirs[#slot_dirs + 1] = ("Map%02d/AutoSave%02d"):format(mi, i) end
    end
    local broot = ROOT .. "/save-backups"
    savesync.prune(broot, 9) -- with the new one, the 10 newest stay
    local bdir = broot .. "/" .. os.date("%Y%m%d-%H%M%S")
    local n, found = savesync.backup(base, bdir, slot_dirs, { "SystemSetting.sav", "Sav_Backup.sav" })
    if n < found then notify(("backup incomplete (%d of %d files); keeping your own game"):format(n, found)); return false end
    log(("save sync: backed up %d save files to %s"):format(n, bdir))
    local dir = slot_folder(gi, map, slot, false)
    local ok, err = savesync.install(dir, files)
    if not ok then notify("could not write the host's save: " .. tostring(err)); return false end
    log(("save sync: host's save written to %s"):format(dir))
    -- Load it: the title menu's way, the next level load reads NextLoadSlotInfo.
    local lvl
    pcall(function() lvl = gi:GetPlayLevelName(map); lvl = type(lvl) == "string" and lvl or lvl:ToString() end)
    pcall(function() gi.SelectedLevel = map end)
    pcall(function() gi.StartNewGame = false end)
    pcall(function() gi.NextLoadSlotInfo.SlotNum = slot end)
    pcall(function() gi.NextLoadSlotInfo.AutoSave = false end)
    local check = "?"
    pcall(function() check = tostring(gi.NextLoadSlotInfo.SlotNum) end)
    log(("save sync: loading slot %d of map %d (level %s, NextLoadSlotInfo.SlotNum=%s)"):format(slot, map, tostring(lvl), check))
    if type(lvl) ~= "string" or lvl == "" then notify("saved the host's game in slot " .. slot .. "; load it from the menu"); return true end
    notify("loading the host's game")
    local okl, errl = pcall(function()
        local gs = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if not valid(gs) then error("no GameplayStatics") end
        gs:OpenLevel(pawn, FName(lvl), true, "")
    end)
    if not okl then notify("saved the host's game in slot " .. slot .. "; load it from the menu (" .. tostring(errl) .. ")") end
    return true
end

-- Called every tick.
local function save_tick(pawn)
    local sv = S.save
    if sv.out and S.clock >= sv.out.t then save_send_files(pawn) end
    if savesync.sending() then savesync.tick(send) end
    if not cfg.save_sync or sv.phase == "done" or sv.phase == "loading" then return end
    if not sv.wanted or not S.my_id or S.net ~= "connected" then return end
    -- Only a joiner asks: the host is the lowest id in the room.
    local host = nil
    for id in pairs(S.peers) do if type(id) == "number" and (not host or id < host) then host = id end end
    if not host or host > S.my_id then
        if sv.phase == nil and next(S.peers) then sv.phase = "done" end -- I'm the host
        return
    end
    if S.clock - (S.world_t or S.clock) < 1 then return end
    if sv.phase == nil or (sv.phase == "ask" and S.clock - sv.asked_t > 20)
        or (sv.phase == "receiving" and S.clock - sv.last_t > 30) then
        if sv.tries >= 3 then sv.phase = "done"; notify("the host did not send its save; playing your own"); return end
        sv.tries, sv.phase, sv.asked_t, sv.host = sv.tries + 1, "ask", S.clock, host
        savesync.reset_incoming()
        send({ t = "savereq", to = host, ver = VERSION })
        log(("save sync: asked #%d for the save (try %d)"):format(host, sv.tries))
    end
end

local function save_message(pawn, m)
    if m.to ~= S.my_id then return end
    if m.t == "savereq" then
        if m.from then save_request(pawn, m.from) end
    elseif m.t == "savefail" then
        S.save.phase = "done"
        notify("the host could not send its save (" .. tostring(m.msg) .. "); playing your own")
    elseif m.t == "save" and S.save.phase ~= "done" and S.save.phase ~= "loading" then
        S.save.phase, S.save.last_t = "receiving", S.clock
        local done, res, prog = savesync.receive(m)
        if done == true then
            S.save.phase = "loading"
            local ok, err = pcall(save_install, pawn, res, m.map)
            if not ok then log("save sync: install error " .. tostring(err)) end
            S.save.phase = "done"
        elseif done == false then
            S.save.phase = "ask"; S.save.asked_t = -1e9 -- ask again at once
            log("save sync: " .. tostring(res))
        elseif prog and math.floor(prog * 4) > S.save.pct then
            S.save.pct = math.floor(prog * 4)
            if S.save.pct < 4 then notify(("receiving the host's game %d%%"):format(S.save.pct * 25)) end
        end
    end
end

local function handle(pawn, m)
    if cfg.log_messages then log("<- " .. json.encode(m)) end
    local t = m.t
    if t == "net" then
        S.net, S.net_msg = m.state, m.msg or ""
        log(("network: %s %s"):format(S.net, S.net_msg))
        if m.state == "disconnected" then
            for _, p in pairs(S.peers) do destroy_avatar(p) end
            S.peers, S.my_id = {}, nil
            release_held(pawn, nil)
        end
    elseif t == "welcome" then
        S.my_id, S.net = m.id, "connected"
        S.last_sent = nil
        for _, p in ipairs(m.peers or {}) do peer(p.id, p.name) end
        log(("connected as #%s, %d other player(s) in the room"):format(tostring(m.id), #(m.peers or {})))
        -- Re-announce what I am carrying so a fresh relay knows.
        S.bag, S.sent_state = {}, {}
    elseif t == "error" then
        S.net, S.net_msg = "error", m.msg or ""
        log("relay refused: " .. tostring(m.msg))
    elseif t == "savereq" or t == "save" or t == "savefail" then
        save_message(pawn, m)
    elseif t == "join" then
        peer(m.id, m.name)
        log(tostring(m.name) .. " joined")
    elseif t == "leave" then
        local p = S.peers[m.id]
        if p then destroy_avatar(p) end
        S.peers[m.id] = nil
        release_held(pawn, m.id)
        log(tostring(m.name) .. " left")
    elseif t == "pose" and m.from then
        local p = peer(m.from)
        p.map = m.map
        p.pose = m
        p.model = type(m.model) == "string" and m.model:sub(1, 64) or nil
        if type(m.x) == "number" and type(m.yaw) == "number" then
            p.track = p.track or track_new({ yaw = true })
            track_push(p.track, m.ts, { x = m.x, y = m.y, z = m.z, yaw = m.yaw,
                                        tx = m.tx or m.x, ty = m.ty or m.y, tz = m.tz or m.z })
            if not p.cur then p.cur = track_sample(p.track) end
        end
    elseif t == "book" and m.from and m.from ~= S.my_id then
        if pawn then apply_book(pawn, m) else S.pending[#S.pending + 1] = m end
    end
end

-- ------------------------------------------------------------------ discovery dump (Ctrl+F7)
local function dump_class(out, cls, label)
    if not valid(cls) then out[#out + 1] = "## " .. label .. ": not found"; return end
    out[#out + 1] = "## " .. label .. "  (" .. tostring(full_name(cls)) .. ")"
    local c, depth = cls, 0
    while valid(c) and depth < 6 do
        local cname = "?"; pcall(function() cname = c:GetFName():ToString() end)
        if cname == "Actor" or cname == "Object" or cname == "ActorComponent" or cname == "Pawn" then break end
        out[#out + 1] = "  [" .. cname .. "]"
        pcall(function()
            c:ForEachProperty(function(prop)
                local pn, pc = "?", "?"
                pcall(function() pn = prop:GetFName():ToString() end)
                pcall(function() pc = prop:GetClass():GetFName():ToString() end)
                if pc == "StructProperty" then
                    pcall(function() pc = pc .. "<" .. prop:GetStruct():GetFName():ToString() .. ">" end)
                end
                out[#out + 1] = "    prop " .. pn .. " : " .. pc
            end)
        end)
        pcall(function()
            c:ForEachFunction(function(fn)
                local fname = "?"; pcall(function() fname = fn:GetFName():ToString() end)
                local params = {}
                pcall(function()
                    fn:ForEachProperty(function(prop)
                        local pn, pc = "?", "?"
                        pcall(function() pn = prop:GetFName():ToString() end)
                        pcall(function() pc = prop:GetClass():GetFName():ToString() end)
                        if pc == "StructProperty" then
                            pcall(function() pc = pc .. "<" .. prop:GetStruct():GetFName():ToString() .. ">" end)
                        end
                        params[#params + 1] = pn .. ":" .. pc
                    end)
                end)
                out[#out + 1] = "    func " .. fname .. "(" .. table.concat(params, ", ") .. ")"
            end)
        end)
        local sup; pcall(function() sup = c:GetSuperStruct() end)
        c = sup; depth = depth + 1
    end
end

local function discovery_dump(pawn)
    local out = { "LibrarianMP " .. VERSION .. " discovery dump " .. os.date() }
    local function inst_class(name)
        local o = FindFirstOf(name); local c
        if valid(o) then pcall(function() c = o:GetClass() end) end
        return c
    end
    local targets = {
        { "/Script/Librarian.BookCaseBase", "BookCaseBase" },
        { "/Script/Librarian.GameManager", "GameManager" },
        { "/Script/Librarian.ItemBagComponent", "ItemBagComponent" },
        { "/Script/Librarian.LibrarianCharacter", "LibrarianCharacter" },
        { "/Script/Librarian.LibrarianGameMode", "LibrarianGameMode" },
        { "/Script/Librarian.LibrarianPlayerInfo", "LibrarianPlayerInfo" },
    }
    for _, t in ipairs(targets) do dump_class(out, StaticFindObject(t[1]), t[2]) end
    for _, n in ipairs({ "BP_GrabbingBook_C", "BP_BookCase_C", "BP_HISM_Manager_C" }) do
        dump_class(out, inst_class(n), n)
    end
    -- One live bookcase and one book, with values.
    pcall(function()
        local c = FindFirstOf("BP_BookCase_C")
        if valid(c) then
            local pbi, rs = c.PlacingBookInfo, c.RowStatus
            out[#out + 1] = ("## sample case %s: PlacingBookInfo=%d RowStatus=%d")
                :format(tostring(full_name(c)), #pbi, #rs)
        end
    end)
    pcall(function()
        local b = FindFirstOf("BP_GrabbingBook_C")
        if valid(b) then
            out[#out + 1] = ("## sample book %s key=%s"):format(tostring(full_name(b)), tostring(book_key(b)))
        end
    end)
    local f = io.open(ROOT .. "/discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("discovery dump written to %s/discovery.txt (%d lines)"):format(ROOT, #out))
end

-- Save system dump (for the save sync work): the game instance's save/load functions and the save
-- classes, written once per game session to save-discovery.txt shortly after a level loads.
local function save_dump(pawn)
    local out = { "LibrarianMP " .. VERSION .. " save discovery " .. os.date() }
    local gi
    pcall(function() gi = pawn:GetWorld():GetGameInstance() end)
    if not valid(gi) then pcall(function() gi = FindFirstOf("LibrarianGameInstanceBase") end) end
    out[#out + 1] = "game instance: " .. tostring(full_name(gi))
    local gic; if valid(gi) then pcall(function() gic = gi:GetClass() end) end
    dump_class(out, gic, "GameInstance")
    for _, n in ipairs({ "LibrarianGameInstanceBase", "LibrarianSaveGame", "LibrarianSlotSaveGame",
        "SystemSaveGame", "LibrarianSaveData", "LibrarianSaveMetadata", "BookSaveInfo", "GameProgressData",
        "SaveSlotInfo", "LibrarianSlotInfo", "SlotInfo", "AutoSaveSlotInfo" }) do
        dump_class(out, StaticFindObject("/Script/Librarian." .. n), n)
    end
    -- A few live values.
    for _, pn in ipairs({ "MaxSaveSlots", "MaxAutoSaveSlots", "SaveGameName", "SelectedLevel" }) do
        pcall(function() out[#out + 1] = ("value %s = %s"):format(pn, tostring(gi[pn])) end)
    end
    pcall(function()
        local nl = gi.NextLoadSlotInfo
        out[#out + 1] = "value NextLoadSlotInfo = " .. tostring(nl)
        for _, f in ipairs({ "SlotIndex", "MapIndex", "IsAutoSave", "isAutoSave", "SlotNum", "AutoSave", "LevelIdx" }) do
            pcall(function() out[#out + 1] = ("  .%s = %s"):format(f, tostring(nl[f])) end)
        end
    end)
    local f = io.open("LibrarianMP-save-discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("save discovery written to LibrarianMP-save-discovery.txt (%d lines)"):format(#out))
end

-- A short message on screen (game thread only).
local function notify_net(text)
    log("connect: " .. text)
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), 4.0) end
    end)
end

-- ------------------------------------------------------------------ updater
-- At start the DLL looks for a newer GitHub release (bridge/update.go) and writes its progress to
-- update/state.json. In a level the player is asked: Ctrl+F11 installs it (the files the release
-- replaces go to backup-<version>/; config.json is kept), then Ctrl+F11 again restarts the game
-- through Steam. Not restarting is fine: the next start uses the new version.
local UPD = { state = nil, version = nil, shown = nil, shown_n = 0, shown_t = -1e9, read_t = -1e9, check_t = 0 }
local UPDATE_TEST = cfg.auto_update == "test" -- testing: install and restart by itself
local UPDATE_EVERY = 90 -- seconds between checks in test mode (GitHub allows 60 anonymous calls an hour)
-- Normal players follow full releases; test mode also takes the pre-releases of the test branch.
local UPDATE_URL = cfg.update_url
    or (UPDATE_TEST and "https://api.github.com/repos/TuyauEtanche/LibrarianMP/releases?per_page=10" or "")

local function update_start()
    if cfg.auto_update == false or cfg.net == "exe" then return end
    local lmp, err = net_lib()
    if not lmp then log("update check skipped: bridge DLL " .. tostring(err)); return end
    local ok, r = pcall(lmp, "update_check", ROOT, VERSION, UPDATE_URL)
    if ok and r == 0 then UPD.state = "checking" else log("update check did not start: " .. tostring(r)) end
end

local update_key -- Ctrl+F11 (below); test mode presses it itself

local UPDATE_TEXT = {
    available = "version %s is available: press Ctrl+F11 to install it",
    downloading = "downloading version %s...",
    ready = "version %s is installed: press Ctrl+F11 to restart the game now (or it is used next time)",
}

-- Called from the tick: follows the updater and shows its prompts (a few times, a minute apart).
-- In test mode it checks again every UPDATE_EVERY seconds and goes through both steps itself.
local function update_poll(now, pawn)
    if UPDATE_TEST and (UPD.state == "none" or UPD.state == "error") and now - UPD.check_t >= UPDATE_EVERY then
        UPD.check_t = now
        local lmp = net_lib()
        if lmp and pcall(lmp, "update_check", ROOT, VERSION, UPDATE_URL) then UPD.state = "checking" end
    end
    if not UPD.state or now - UPD.read_t < 1 then return end
    UPD.read_t = now
    local f = io.open(ROOT .. "/update/state.json", "r")
    local st = f and json.decode(f:read("a") or "") or nil
    if f then f:close() end
    if type(st) ~= "table" or type(st.state) ~= "string" then return end
    if st.state ~= UPD.state then
        local was = UPD.state
        UPD.state, UPD.version = st.state, st.version
        log(("update: %s %s %s"):format(st.state, tostring(st.version or ""), tostring(st.msg or "")))
        if st.state == "error" and was == "downloading" then notify_net("the update failed: " .. tostring(st.msg)) end
        if UPDATE_TEST and (st.state == "available" or st.state == "ready") then
            notify_net(("test mode: %s version %s"):format(st.state == "ready" and "restarting with" or "installing", tostring(st.version)))
            update_key(pawn)
            return
        end
    end
    local text = UPDATE_TEXT[UPD.state]
    if not text then return end
    if UPD.shown ~= UPD.state then UPD.shown, UPD.shown_n, UPD.shown_t = UPD.state, 0, -1e9 end
    if UPD.state ~= "downloading" and UPD.shown_n < 3 and now - UPD.shown_t >= 60 then
        UPD.shown_n, UPD.shown_t = UPD.shown_n + 1, now
        notify_net(text:format(tostring(UPD.version)))
    elseif UPD.state == "downloading" and UPD.shown_n == 0 then
        UPD.shown_n = 1
        notify_net(text:format(tostring(UPD.version)))
    end
end

-- Ctrl+F11, on the game thread.
function update_key(pawn)
    local lmp = net_lib()
    if not lmp then return end
    if UPD.state == "available" then
        local ok, r = pcall(lmp, "update_apply")
        if ok and r == 0 then UPD.state, UPD.shown = "downloading", nil; UPD.read_t = -1e9 end
    elseif UPD.state == "ready" then
        local ok, r = pcall(lmp, "relaunch")
        log("update: restarting the game (relaunch " .. tostring(r) .. ")")
        if ok and r == 0 then
            pcall(function()
                local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
                local pc = pawn.Controller
                if valid(ksl) then ksl:QuitGame(pawn, valid(pc) and pc or nil, 0, false) end
            end)
        else
            notify_net("restart the game yourself to use version " .. tostring(UPD.version))
        end
    end
end

-- Menu discovery (Ctrl+F4, press it on the title screen or with the pause menu open): lists the live
-- widgets and the tree of the menu-like ones, to find where a "Join player" button can go.
-- Read-only; it runs on the game thread (ExecuteInGameThread), since the character's tick does not
-- run on the title screen.
local function widget_tree(out, w, depth, seen)
    if depth > 8 or not valid(w) or seen[w] then return end
    seen[w] = true
    local cname, label = "?", ""
    pcall(function() cname = w:GetClass():GetFName():ToString() end)
    pcall(function() label = (" text=%q"):format(w:GetText():ToString()) end)
    local vis = ""
    pcall(function() vis = " vis=" .. tostring(w:GetVisibility()) end)
    out[#out + 1] = ("%s%s [%s]%s%s"):format(("  "):rep(depth), tostring(full_name(w)):match("([^%.:]+)$") or "?", cname, label, vis)
    local n = 0
    pcall(function() n = w:GetChildrenCount() end)
    for i = 0, math.min(n, 40) - 1 do
        local c; pcall(function() c = w:GetChildAt(i) end)
        widget_tree(out, c, depth + 1, seen)
    end
    pcall(function()
        local inner = w.WidgetTree
        if valid(inner) and valid(inner.RootWidget) then widget_tree(out, inner.RootWidget, depth + 1, seen) end
    end)
    pcall(function()
        local content = w:GetContent()
        if valid(content) then widget_tree(out, content, depth + 1, seen) end
    end)
end

local function menu_dump()
    local out = { "LibrarianMP " .. VERSION .. " menu discovery " .. os.date() }
    local all = FindAllOf("UserWidget") or {}
    out[#out + 1] = ("## %d live widgets"):format(#all)
    local menus = {}
    for _, w in pairs(all) do
        if valid(w) then
            local cname = "?"; pcall(function() cname = w:GetClass():GetFName():ToString() end)
            local shown = "?"; pcall(function() shown = tostring(w:IsInViewport()) end)
            out[#out + 1] = ("%s [%s] inViewport=%s"):format(tostring(full_name(w)), cname, shown)
            local lc = cname:lower()
            if lc:find("title", 1, true) or lc:find("menu", 1, true) or lc:find("main", 1, true) or lc:find("pause", 1, true) then
                menus[#menus + 1] = w
            end
        end
    end
    for _, w in ipairs(menus) do
        out[#out + 1] = "## tree of " .. tostring(full_name(w))
        widget_tree(out, w, 0, {})
        local c; pcall(function() c = w:GetClass() end)
        if valid(c) then dump_class(out, c, "class of " .. tostring(full_name(w))) end
    end
    local f = io.open("LibrarianMP-menu-discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("menu discovery written to LibrarianMP-menu-discovery.txt (%d lines)"):format(#out))
end

-- Start the network on request (Ctrl+F5, or the Join Player row). No game objects are touched.
local function connect_now()
    if S.started then return true end
    S.save.phase, S.save.tries = nil, 0
    start_bridge()
    return S.started
end

-- ------------------------------------------------------------------ "Join Player" menu rows
-- A row is added to the title screen's and the pause menu's button lists (both are WBP_ widgets
-- made of a VerticalBox of Buttons, see the 0.3.37 menu dump). Neither runs on the character's
-- tick (there is no character on the title screen), so a LoopAsync only queues work with
-- ExecuteInGameThread, and all widget calls happen there. The new Button and TextBlock are
-- copies (template objects) of the menu's own Quit button and its text, so they look the same.
-- A click is seen by polling the button's IsPressed/IsHovered (a new button has no event
-- bound to it). Mouse only: keyboard or gamepad selection does not know the new row.
-- Every step is logged ("menu: ...") before it is done, so a crash points at its step.
local JOIN_MENUS = {
    { class = "WBP_Title_C", vbox = "VerticalBox_0", quit = "Button_QuitGame", spacer = "Spacer0_1", kind = "title" },
    { class = "WBP_PauseMenu_C", vbox = "VerticalBox_168", quit = "Button_QuitGame", spacer = "Spacer0", kind = "pause" },
}
local menus = {} -- widget full name -> { spec=, t0=, btn=, text=, failed=, was= }

local function mlog(msg) log("menu: " .. msg) end

local function join_label()
    if S.started then return "Joining... (load a game)" end
    return "Join Player"
end

local function add_join_row(w, st)
    local spec = st.spec
    mlog(("adding the Join Player row to %s"):format(tostring(full_name(w))))
    local vbox, quit, tree = w[spec.vbox], w[spec.quit], w.WidgetTree
    if not (valid(vbox) and valid(quit) and valid(tree)) then error("menu parts not found") end
    local qtext
    mlog("find the Quit button's text")
    qtext = quit:GetChildAt(0)
    if not valid(qtext) then error("no text on the Quit button") end
    local cbutton, ctext = StaticFindObject("/Script/UMG.Button"), StaticFindObject("/Script/UMG.TextBlock")
    if not (valid(cbutton) and valid(ctext)) then error("UMG classes not found") end
    -- A spacer like the menu's own, so the row is spaced like the others.
    local sp = w[spec.spacer]
    if valid(sp) then
        mlog("copy a spacer")
        local csp = StaticFindObject("/Script/UMG.Spacer")
        local nsp = StaticConstructObject(csp, tree, FName("LMP_Spacer_Join"), 0, 0, false, false, sp)
        if valid(nsp) then mlog("add the spacer"); vbox:AddChildToVerticalBox(nsp) end
    end
    mlog("copy the Quit button")
    local btn = StaticConstructObject(cbutton, tree, FName("LMP_Button_Join"), 0, 0, false, false, quit)
    if not valid(btn) then error("could not copy the button") end
    mlog("copy the Quit text")
    local text = StaticConstructObject(ctext, tree, FName("LMP_Text_Join"), 0, 0, false, false, qtext)
    if not valid(text) then error("could not copy the text") end
    mlog("set the text")
    text:SetText(FText(join_label()))
    mlog("put the text in the button")
    btn:AddChild(text)
    mlog("add the button to the menu")
    vbox:AddChildToVerticalBox(btn)
    st.btn, st.text = btn, text
    -- Keyboard/gamepad list: best effort (the row is only reachable with the mouse otherwise).
    pcall(function() local ml = w.MenuList; ml[#ml + 1] = btn end)
    mlog("done")
end

local function join_clicked(w, st)
    mlog("Join Player clicked (" .. st.spec.kind .. ")")
    local ok = connect_now()
    pcall(function() st.text:SetText(FText(ok and join_label() or "Could not connect")) end)
    if st.spec.kind == "pause" then
        -- Back into the game so the character's tick runs and the connection is followed.
        pcall(function() w:Resume() end)
    end
end

local function menu_scan()
    local now = os.clock()
    for _, spec in ipairs(JOIN_MENUS) do
        for _, w in pairs(FindAllOf(spec.class) or {}) do
            if valid(w) then
                local key = full_name(w)
                local inview = false
                pcall(function() inview = w:IsInViewport() end)
                if inview and key and not menus[key] then menus[key] = { spec = spec, t0 = now, w = w } end
            end
        end
    end
end

local function menu_step()
    local now = os.clock()
    for key, st in pairs(menus) do
        local w = st.w
        if not valid(w) then
            menus[key] = nil
        elseif not st.failed and not st.btn and now - st.t0 >= (tonumber(cfg.menu_delay) or 1) then
            local ok, err = pcall(add_join_row, w, st)
            if not ok then st.failed = true; mlog("failed: " .. tostring(err)) end
        elseif st.btn then
            if not valid(st.btn) then
                menus[key] = nil
            else
                local pressed, hover = false, false
                pcall(function() pressed = st.btn:IsPressed() end)
                pcall(function() hover = st.btn:IsHovered() end)
                -- A click: the button was pressed and is released over itself.
                if st.was and not pressed and hover then join_clicked(w, st) end
                st.was = pressed
            end
        end
    end
end

local menu_tick_n = 0
local function menu_poll()
    menu_tick_n = menu_tick_n + 1
    if menu_tick_n % 15 == 1 then menu_scan() end -- widgets come and go: look every ~0.5 s
    menu_step()
end

local function menu_start()
    if not cfg.join_button or not LoopAsync then return end
    local t0 = os.time()
    LoopAsync(33, function()
        if os.time() - t0 >= (tonumber(cfg.menu_start) or 8) then
            ExecuteInGameThread(function()
                local ok, err = pcall(menu_poll)
                if not ok then mlog("poll error: " .. tostring(err)) end
            end)
        end
        return false
    end)
end

local function status_report()
    local names = {}
    for id, p in pairs(S.peers) do
        names[#names + 1] = ("#%s %s%s"):format(tostring(id), tostring(p.name),
            (p.map and p.map ~= S.map) and " (other map)" or "")
    end
    log(("status v%s (bridge %s): %s %s | me #%s | map %s | peers: %s"):format(VERSION, tostring(S.bridge), S.net, S.net_msg,
        tostring(S.my_id), S.map, #names > 0 and table.concat(names, ", ") or "none"))
end

-- ------------------------------------------------------------------ the tick
local shelf_hooked, shelf_hook_asked = false, false
local hook_shelf -- defined with the other hooks below
local vis_hooked, vis_hook_asked = false, false
local hook_visible -- defined with the other hooks below

local function tick(pawn, dt)
    S.clock = S.clock + dt
    S.pawn = pawn

    local world; pcall(function() world = pawn:GetWorld() end)
    local wkey = (full_name(world) or "?") .. "@" .. tostring(full_name(pawn))
    if wkey ~= S.world_key then
        S.world_key = wkey
        S.world_t = S.clock
        drop_world_cache()
        local m = full_name(world) or "?"
        S.map = m:match("([^%.]+)$") or m
        log("world: " .. S.map)
    end

    update_poll(S.clock, pawn)
    if S.want_update then S.want_update = false; update_key(pawn) end

    -- Network in.
    if S.want_connect then
        S.want_connect = false
        if S.started then
            notify_net("already connecting or connected (" .. tostring(S.net) .. ")")
        else
            notify_net("connecting to the other players...")
            connect_now()
            if not S.started then notify_net("could not start the network (see UE4SS.log)") end
        end
    end
    for _, m in ipairs(S.started and ipc.poll() or {}) do
        local ok, err = pcall(handle, pawn, m)
        if not ok then log("message error: " .. tostring(err)) end
    end
    if #S.pending > 0 then
        local p = S.pending; S.pending = {}
        for _, m in ipairs(p) do pcall(apply_book, pawn, m) end
    end

    -- My pose out.
    if S.my_id and S.clock - S.last_pose_t >= 1 / (cfg.pose_hz or 15) then
        S.last_pose_t = S.clock
        local mesh_loc, mesh_rot, act_loc
        pcall(function()
            local mesh = pawn.Mesh
            mesh_loc = v3(mesh:K2_GetComponentLocation())
            mesh_rot = rot(mesh:K2_GetComponentRotation())
            act_loc = v3(pawn:K2_GetActorLocation())
        end)
        if mesh_loc and mesh_rot and act_loc then
            local m = { t = "pose", key = "pose:" .. tostring(S.my_id), own = true, map = S.map,
                        x = r1(mesh_loc.X), y = r1(mesh_loc.Y), z = r1(mesh_loc.Z), yaw = r1(mesh_rot.Yaw),
                        tx = r1(act_loc.X), ty = r1(act_loc.Y), tz = r1(act_loc.Z + 105) }
            if type(cfg.model) == "string" and cfg.model ~= "" and cfg.model ~= "3d" then m.model = cfg.model end
            local l = S.last_sent
            local moved = not l or math.abs(l.x - m.x) + math.abs(l.y - m.y) + math.abs(l.z - m.z) > 1
                or math.abs(l.yaw - m.yaw) > 1 or S.clock - l.at > 1
            if moved then
                m.ts = math.floor(S.clock * 1000 + 0.5) / 1000 -- my clock, so others can space samples evenly
                send(m); m.at = S.clock; S.last_sent = m
            end
        end
    end

    -- Avatars.
    local cam_yaw, cam_loc
    pcall(function()
        local pc = pawn:GetController()
        cam_yaw = rot(pc.PlayerCameraManager:GetCameraRotation()).Yaw
        cam_loc = v3(pc.PlayerCameraManager:GetCameraLocation())
    end)
    if S.want_orient then
        S.want_orient = false
        local cur
        for _, p in pairs(S.peers) do if p.bb then cur = cur or p.bb.orient end end
        S.bb_orient = (math.floor(S.bb_orient or cur or 0) + 1) % 8
        log(("billboard orientation %d (put \"orient\": %d in the model to keep it)"):format(S.bb_orient, S.bb_orient))
        for _, p in pairs(S.peers) do
            if valid(p.tag) then
                pcall(function() p.tag.TextRender:K2_SetText(FText(("%s [%d]"):format(p.name, S.bb_orient))) end)
            end
        end
    end
    for id, p in pairs(S.peers) do
        local pose = p.pose
        if pose and pose.map == S.map and world and p.track then
            p.cur = track_sample(p.track) or p.cur
            if p.model_shown and p.model_shown ~= model_for(p) then
                destroy_avatar(p) -- their model changed: build the new one
                p.spawn_failed = nil
            end
            if not valid(p.actor) and not p.spawn_failed then
                make_avatar(pawn, world, p)
                if not p.actor then p.spawn_failed = true end
            end
            local c = p.cur
            local tag_z = c.tz
            if valid(p.actor) and p.bb then
                -- Standing on the floor under the player (their actor is ~90 above it, tz 105
                -- above that), turned to face my camera.
                local bb = p.bb
                local floor = c.tz - 195 + bb.z
                local yaw = (cam_yaw or 0) + 180
                if cam_loc then yaw = math.atan(cam_loc.Y - c.ty, cam_loc.X - c.tx) * R2D end
                local r, sc = bb_pose(bb, yaw)
                pcall(function()
                    p.actor:K2_SetActorLocationAndRotation({ X = c.tx, Y = c.ty, Z = floor + bb.H / 2 }, r, false, {}, true)
                    if not (p.bb_scale and p.bb_scale.X == sc.X and p.bb_scale.Y == sc.Y) then
                        p.actor:SetActorScale3D(sc); p.bb_scale = sc
                    end
                end)
                tag_z = math.max(c.tz, floor + bb.H + 15)
            elseif valid(p.actor) then
                pcall(function()
                    p.actor:K2_SetActorLocationAndRotation({ X = c.x, Y = c.y, Z = c.z + (p.body_z or 0) },
                        { Pitch = 0, Yaw = c.yaw + (p.body_yaw or 0), Roll = 0 }, false, {}, true)
                end)
            end
            if valid(p.tag) then
                pcall(function()
                    p.tag:K2_SetActorLocationAndRotation({ X = c.tx, Y = c.ty, Z = tag_z },
                        { Pitch = 0, Yaw = (cam_yaw or 0) + 180, Roll = 0 }, false, {}, true)
                end)
            end
        elseif valid(p.actor) or valid(p.tag) then
            destroy_avatar(p) -- they went to another map
        end
    end

    -- My books out: the bag 5x per second is plenty; dropped books at pose rate so the fall is smooth.
    S.book_acc = (S.book_acc or 0) + dt
    if S.my_id and S.book_acc >= 0.2 then
        S.book_acc = 0
        local ok, err = pcall(track_my_books, pawn)
        if not ok then log("book tracking error: " .. tostring(err)) end
    end
    S.drop_acc = (S.drop_acc or 0) + dt
    if S.my_id and cfg.sync_books and next(S.settling) and S.drop_acc >= 1 / (cfg.pose_hz or 15) then
        S.drop_acc = 0
        local ok, err = pcall(follow_drops)
        if not ok then log("drop tracking error: " .. tostring(err)) end
    end
    S.carry_acc = (S.carry_acc or 0) + dt
    if S.my_id and cfg.sync_books and next(S.bag) and S.carry_acc >= 1 / (cfg.pose_hz or 15) then
        S.carry_acc = 0
        local ok, err = pcall(follow_carry, pawn)
        if not ok then log("carry tracking error: " .. tostring(err)) end
    end
    if next(S.shelve_queue) then pcall(flush_shelves) end
    if next(S.flying) then pcall(move_flying) end
    if next(S.carried) then pcall(move_carried) end
    if next(S.landing) then pcall(land_tick) end
    if next(S.shelving) then pcall(shelve_tick) end
    if next(S.glowcheck) then pcall(glow_tick) end
    if S.clear_at and S.clock >= S.clear_at[1] then
        table.remove(S.clear_at, 1)
        if #S.clear_at == 0 then S.clear_at = nil end
        pcall(clear_highlights, pawn)
    end

    -- The bookcase blueprint loads with the library map; hook it from outside this tick.
    if not shelf_hooked and not shelf_hook_asked and valid(StaticFindObject(CASE_BP)) then
        shelf_hook_asked = true
        ExecuteInGameThread(hook_shelf)
    end

    if not vis_hooked and not vis_hook_asked and S.clock - (S.world_t or S.clock) > 3 and valid(StaticFindObject(BOOK_BP)) then
        vis_hook_asked = true
        ExecuteInGameThread(hook_visible)
    end

    do
        local ok, err = pcall(save_tick, pawn)
        if not ok then log("save sync error: " .. tostring(err)) end
    end
    if S.want_dump then S.want_dump = false; pcall(discovery_dump, pawn); pcall(save_dump, pawn) end
    if not S.save_dumped and S.clock - (S.world_t or S.clock) > 5 then
        S.save_dumped = true
        pcall(save_dump, pawn)
    end
    if S.want_status then S.want_status = false; status_report() end
    if trace_f or S.want_trace then pcall(trace_tick, pawn) end
end

-- ------------------------------------------------------------------ hooks
hook_shelf = function()
    if shelf_hooked or not valid(StaticFindObject(CASE_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(CASE_BP .. ":InsertBook", function(self, BookPlaceIdx, PlacingBook)
            local case, idx, b
            pcall(function() case = self:get() end)
            pcall(function() idx = BookPlaceIdx:get() end)
            pcall(function() b = PlacingBook:get() end)
            local ok2, e2 = pcall(on_insert_book, case, idx, b)
            if not ok2 then log("shelve hook error: " .. tostring(e2)) end
        end)
    end)
    shelf_hooked = ok
    log(ok and "hooked bookcase InsertBook" or ("could not hook InsertBook: " .. tostring(err)))
end

-- The game swaps the book nearest the crosshair between actor and floor copy on its own
-- (SetActorVisible). For a book another player throws or carries, that left a frozen floor copy
-- hanging in mid-air for a few frames while the real book flew on (and bHidden doesn't always
-- change, so the per-tick check missed it). This hook runs after the game's call and shows the
-- book again at once.
local function moved_by_us(name)
    if S.flying[name] then return true end
    local sh = S.shelving[name]
    if sh and sh.anim then return true end
    for _, c in pairs(S.carried) do if c.name == name then return true end end
    return false
end
hook_visible = function()
    if vis_hooked or not valid(StaticFindObject(BOOK_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(BOOK_BP .. ":SetActorVisible", function(self, bVisible)
            if S.reshowing then return end
            local v; pcall(function() v = bVisible:get() end)
            if v ~= false then return end
            local b; pcall(function() b = self:get() end)
            if not valid(b) or not moved_by_us(full_name(b) or "") then return end
            S.reshowing = true
            pcall(function() b:SetActorVisible(true) end)
            S.reshowing = false
        end)
    end)
    vis_hooked = ok
    log(ok and "hooked book SetActorVisible" or ("could not hook SetActorVisible: " .. tostring(err)))
    pcall(function()
        RegisterHook(BOOK_BP .. ":ToBookCase__FinishedFunc", function(self)
            local b; pcall(function() b = self:get() end)
            if valid(b) then S.glowed[full_name(b) or ""] = S.clock end
        end)
    end)
    pcall(function()
        RegisterHook(BOOK_BP .. ":MoveToBookCase", function(self, TargetTransform)
            local b; pcall(function() b = self:get() end)
            local sh = valid(b) and S.shelving[full_name(b) or ""]
            if not sh then return end
            pcall(function()
                local tf = TargetTransform:get()
                local l, q = tf.Translation, tf.Rotation
                local p, y, r = quat_to_rot({ q.X, q.Y, q.Z, q.W })
                sh.target = { X = l.X, Y = l.Y, Z = l.Z, P = p, Yw = y, R = r }
            end)
        end)
    end)
    -- A spell (Auto-Shelving) flying one of my books to a shelf.
    pcall(function()
        RegisterHook(BOOK_BP .. ":MoveToCaseWithSkill", function(self)
            if S.applying or not S.my_id or not cfg.sync_books then return end
            local b; pcall(function() b = self:get() end)
            if not valid(b) then return end
            local n = full_name(b)
            if n and (S.bag[n] or S.shelve_queue[n] or (S.pawn and in_my_bag(S.pawn, b))) then pcall(mark_skill, b) end
        end)
    end)
end

local tick_hooked = false
local function hook_tick()
    if tick_hooked then return end
    if not valid(StaticFindObject(CHAR_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(CHAR_BP .. ":ReceiveTick", function(self, DeltaSeconds)
            local pawn, dt
            pcall(function() pawn = self:get() end)
            pcall(function() dt = DeltaSeconds:get() end)
            if not valid(pawn) then S.world_key = nil; return end
            local ok2, e2 = pcall(tick, pawn, (type(dt) == "number" and dt > 0) and dt or 1 / 60)
            if not ok2 then
                S.tick_errors = (S.tick_errors or 0) + 1
                if S.tick_errors <= 20 then log("tick error: " .. tostring(e2)) end
            end
        end)
    end)
    tick_hooked = ok
    log(ok and "hooked the character tick" or ("could not hook the character tick: " .. tostring(err)))
end

-- The character blueprint only exists once a level with the player has loaded. ClientRestart
-- fires on every possession; the hook itself is registered from the game thread.
RegisterHook("/Script/Engine.PlayerController:ClientRestart", function()
    if tick_hooked then return end
    ExecuteInGameThread(hook_tick)
end)
pcall(function()
    RegisterLoadMapPostHook(function()
        if tick_hooked then return end
        ExecuteInGameThread(hook_tick)
    end)
end)

RegisterKeyBind(Key.F5, { ModifierKey.CONTROL }, function() S.want_connect = true end)
RegisterKeyBind(Key.F4, { ModifierKey.CONTROL }, function()
    ExecuteInGameThread(function() local ok, err = pcall(menu_dump); if not ok then log("menu discovery failed: " .. tostring(err)) end end)
end)
RegisterKeyBind(Key.F6, { ModifierKey.CONTROL }, function() S.want_orient = true end)
RegisterKeyBind(Key.F7, { ModifierKey.CONTROL }, function() S.want_dump = true end)
RegisterKeyBind(Key.F8, { ModifierKey.CONTROL }, function() S.want_status = true end)
RegisterKeyBind(Key.F9, { ModifierKey.CONTROL }, function() S.want_trace = true end)
RegisterKeyBind(Key.F10, { ModifierKey.CONTROL }, function() S.want_mark = true end)
pcall(function() RegisterKeyBind(Key.F11, { ModifierKey.CONTROL }, function() S.want_update = true end) end)
-- Tracing from the start: "trace": true in config.json, or a file Mods/LibrarianMP/trace-on.txt
-- (easy to add and delete while testing, without touching the config).
local function trace_marker()
    local f = io.open(ROOT .. "/trace-on.txt", "r")
    if f then f:close(); return true end
    return false
end
if cfg.trace or trace_marker() then S.want_trace = true end

update_start()
pcall(menu_start)
if cfg.autoconnect then start_bridge() else log("v" .. VERSION .. ": not connected; press Ctrl+F5 in a level to connect") end
-- Late-loaded mod (hot reload): the character may already exist.
pcall(function() if valid(FindFirstOf("BP_LibrarianCharacter_C")) then ExecuteInGameThread(hook_tick) end end)
