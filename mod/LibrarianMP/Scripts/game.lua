-- LibrarianMP: The game loop: the character tick, the game hooks, keys and start-up.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ the tick
shelf_hooked, shelf_hook_asked = false, false
hook_shelf = nil -- defined with the other hooks below
vis_hooked, vis_hook_asked = false, false
hook_visible = nil -- defined with the other hooks below

function tick(pawn, dt)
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

    perf_mark("start")
    update_poll(S.clock, pawn)
    if S.want_update then S.want_update = false; update_key(pawn) end

    -- Network in.
    -- The network starts by itself in the first level and hosts this library (hosting on);
    -- Ctrl+F3 joins someone else's game; Ctrl+F5 (dev_mode) restarts the network.
    if not S.started and not S.auto_tried and cfg.hosting ~= false then
        S.auto_tried = true
        log("level loaded: connecting, hosting this library")
        connect_now()
        if not S.started then notify_net("could not start the network (see UE4SS.log)") end
    end
    if S.want_join then S.want_join = false; join_game(nil) end
    if S.want_connect then
        S.want_connect = false
        notify_net(S.started and "reconnecting..." or "connecting to the other players...")
        if S.started then
            for id, p in pairs(S.peers) do pcall(destroy_avatar, p); S.peers[id] = nil end
            S.my_id, S.started = nil, false
        end
        connect_now()
        if not S.started then notify_net("could not start the network (see UE4SS.log)") end
    end
    perf_mark("update")
    local inbox = S.started and ipc.poll() or {}
    perf_count_in(#inbox)
    perf_mark("net read")
    for _, m in ipairs(inbox) do
        local ok, err = pcall(handle, pawn, m)
        if not ok then log("message error: " .. tostring(err)) end
    end
    if #S.pending > 0 then
        local p = S.pending; S.pending = {}
        for _, m in ipairs(p) do pcall(apply_book, pawn, m) end
    end

    perf_mark("messages")
    -- My pose out (a joining player is shown once the host's world has loaded here).
    if S.my_id and S.joined and S.clock - S.last_pose_t >= 1 / (cfg.pose_hz or 15) then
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

    perf_mark("my pose")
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

    perf_mark("avatars")
    -- My books out: the bag 5x per second is plenty; dropped books at pose rate so the fall is smooth.
    S.book_acc = (S.book_acc or 0) + dt
    if S.my_id and S.joined and S.book_acc >= 0.2 then
        S.book_acc = 0
        local ok, err = pcall(track_my_books, pawn)
        if not ok then log("book tracking error: " .. tostring(err)) end
    end
    perf_mark("my bag")
    S.drop_acc = (S.drop_acc or 0) + dt
    if S.my_id and S.joined and cfg.sync_books and next(S.settling) and S.drop_acc >= 1 / (cfg.pose_hz or 15) then
        S.drop_acc = 0
        local ok, err = pcall(follow_drops)
        if not ok then log("drop tracking error: " .. tostring(err)) end
    end
    perf_mark("my drops")
    S.carry_acc = (S.carry_acc or 0) + dt
    if S.my_id and S.joined and cfg.sync_books and next(S.bag) and S.carry_acc >= 1 / (cfg.pose_hz or 15) then
        S.carry_acc = 0
        local ok, err = pcall(follow_carry, pawn)
        if not ok then log("carry tracking error: " .. tostring(err)) end
    end
    perf_mark("my carry")
    if next(S.shelve_queue) then pcall(flush_shelves) end
    if next(S.flying) then pcall(move_flying) end
    if next(S.carried) then pcall(move_carried) end
    if next(S.landing) then pcall(land_tick) end
    if next(S.spelling) and S.clock - (S.spell_t or -1e9) >= 0.5 then S.spell_t = S.clock; pcall(spell_tick, pawn) end
    perf_mark("others' books")
    -- The shelf-slot table (books.lua): built once 5 s into a level, then one bookcase re-read every 0.25 s.
    if not S.slot_of and S.world_t and S.clock - S.world_t > 5 then pcall(slot_index) end
    if S.slot_of and S.clock - (S.slot_scan_t or -1e9) >= 0.25 then S.slot_scan_t = S.clock; pcall(slot_refresh_tick) end
    perf_mark("shelf table")

    -- The bookcase blueprint loads with the library map; hook it from outside this tick.
    if not shelf_hooked and not shelf_hook_asked and valid(StaticFindObject(CASE_BP)) then
        shelf_hook_asked = true
        ExecuteInGameThread(hook_shelf)
    end

    if not vis_hooked and not vis_hook_asked and S.clock - (S.world_t or S.clock) > 3 and valid(StaticFindObject(BOOK_BP)) then
        vis_hook_asked = true
        ExecuteInGameThread(hook_visible)
    end

    perf_mark("hook setup")
    do
        local ok, err = pcall(save_tick, pawn)
        if not ok then log("save sync error: " .. tostring(err)) end
    end
    if S.want_dump then S.want_dump = false; pcall(discovery_dump, pawn); pcall(save_dump, pawn) end
    if cfg.dev_mode and not S.save_dumped and S.clock - (S.world_t or S.clock) > 5 then
        S.save_dumped = true
        pcall(save_dump, pawn)
    end
    perf_mark("save sync")
    if S.want_status then S.want_status = false; status_report() end
    if S.want_report then
        S.want_report = false
        local where = perf_save_report("manual")
        notice(where and ("saving a bug report in " .. where) or "could not save a bug report (see UE4SS.log)", 6.0)
    end
    if trace_f or S.want_trace then pcall(trace_tick, pawn) end
    perf_mark("trace")
end

-- ------------------------------------------------------------------ hooks
hook_shelf = function()
    if shelf_hooked or not valid(StaticFindObject(CASE_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(CASE_BP .. ":InsertBook", perf_wrap("InsertBook", function(self, BookPlaceIdx, PlacingBook)
            local case, idx, b
            pcall(function() case = self:get() end)
            pcall(function() idx = BookPlaceIdx:get() end)
            pcall(function() b = PlacingBook:get() end)
            local ok2, e2 = pcall(on_insert_book, case, idx, b)
            if not ok2 then log("shelve hook error: " .. tostring(e2)) end
        end))
    end)
    shelf_hooked = ok
    log(ok and "hooked bookcase InsertBook" or ("could not hook InsertBook: " .. tostring(err)))
end

-- The game swaps the book nearest the crosshair between actor and floor copy on its own
-- (SetActorVisible). For a book another player throws or carries, that left a frozen floor copy
-- hanging in mid-air for a few frames while the real book flew on (and bHidden doesn't always
-- change, so the per-tick check missed it). This hook runs after the game's call and shows the
-- book again at once.
function moved_by_us(name)
    return S.flying[name] ~= nil or S.carried[name] ~= nil
end
hook_visible = function()
    if vis_hooked or not valid(StaticFindObject(BOOK_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(BOOK_BP .. ":SetActorVisible", perf_wrap("SetActorVisible", function(self, bVisible)
            if S.reshowing then return end
            local v; pcall(function() v = bVisible:get() end)
            if v ~= false then return end
            local b; pcall(function() b = self:get() end)
            if not valid(b) or not moved_by_us(full_name(b) or "") then return end
            S.reshowing = true
            pcall(function() b:SetActorVisible(true) end)
            S.reshowing = false
        end))
    end)
    vis_hooked = ok
    log(ok and "hooked book SetActorVisible" or ("could not hook SetActorVisible: " .. tostring(err)))
    -- A spell (Auto-Shelving) flying one of my books to a shelf.
    pcall(function()
        RegisterHook(BOOK_BP .. ":MoveToCaseWithSkill", perf_wrap("MoveToCaseWithSkill", function(self, TargetTransform, AttachedActor, BezierPointOffset, IsPop)
            if S.applying or not S.my_id or not S.joined or not cfg.sync_books then return end
            local b; pcall(function() b = self:get() end)
            if not valid(b) then return end
            local n = full_name(b)
            if n and (S.bag[n] or S.shelve_queue[n] or (S.pawn and in_my_bag(S.pawn, b))) then
                pcall(mark_skill, b)
                local ok, err = pcall(send_spell, b, TargetTransform, AttachedActor, IsPop)
                if not ok then log("spell sync error: " .. tostring(err)) end
            end
        end))
    end)
end

tick_hooked = false
function hook_tick()
    if tick_hooked then return end
    if not valid(StaticFindObject(CHAR_BP)) then return end
    local ok, err = pcall(function()
        RegisterHook(CHAR_BP .. ":ReceiveTick", function(self, DeltaSeconds)
            local pawn, dt
            pcall(function() pawn = self:get() end)
            pcall(function() dt = DeltaSeconds:get() end)
            if not valid(pawn) then S.world_key = nil; return end
            pcall(perf_frame_start, dt)
            local ok2, e2 = pcall(tick, pawn, (type(dt) == "number" and dt > 0) and dt or 1 / 60)
            pcall(perf_tick_end)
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
        -- A level was (re)loaded: the next tick starts from a new world even if the level and the
        -- character keep their names (a joiner loading the host's save into the same library).
        S.level_loads = (S.level_loads or 0) + 1
        S.world_key = nil
        if tick_hooked then return end
        ExecuteInGameThread(hook_tick)
    end)
end)

if cfg.dev_mode then
    RegisterKeyBind(Key.F5, { ModifierKey.CONTROL }, function() S.want_connect = true end)
    RegisterKeyBind(Key.F4, { ModifierKey.CONTROL }, function()
        ExecuteInGameThread(function() local ok, err = pcall(menu_dump); if not ok then log("menu discovery failed: " .. tostring(err)) end end)
    end)
    RegisterKeyBind(Key.F6, { ModifierKey.CONTROL }, function() S.want_orient = true end)
    RegisterKeyBind(Key.F7, { ModifierKey.CONTROL }, function() S.want_dump = true end)
    RegisterKeyBind(Key.F8, { ModifierKey.CONTROL }, function() S.want_status = true end)
    RegisterKeyBind(Key.F9, { ModifierKey.CONTROL }, function() S.want_trace = true end)
    RegisterKeyBind(Key.F10, { ModifierKey.CONTROL }, function() S.want_mark = true end)
    log("dev_mode is on: Ctrl+F4 to Ctrl+F10 work and traces can run")
end
-- Ctrl+F3 joins a game: a friend's (their Steam lobby), else an open one on the relay. Everyone
-- keeps it until the Lobby Browser (plan step 6).
pcall(function() RegisterKeyBind(Key.F3, { ModifierKey.CONTROL }, function() S.want_join = true end) end)
-- Ctrl+F12 saves a bug report (perf.lua). Everyone keeps it until Mod Settings' button (plan step 9).
pcall(function() RegisterKeyBind(Key.F12, { ModifierKey.CONTROL }, function() S.want_report = true end) end)
-- Ctrl+F11 installs an offered update. Everyone keeps it until the update prompt (plan step 9).
pcall(function() RegisterKeyBind(Key.F11, { ModifierKey.CONTROL }, function() S.want_update = true end) end)
-- Tracing from the start (dev_mode): "trace": true in config.json, or a file
-- Mods/LibrarianMP/trace-on.txt (easy to add and delete while testing, without touching the config).
function trace_marker()
    local f = io.open(ROOT .. "/trace-on.txt", "r")
    if f then f:close(); return true end
    return false
end
if cfg.dev_mode and (cfg.trace or trace_marker()) then
    S.want_trace = true
    S.trace_auto = cfg.trace and 'config.json\'s "trace"' or "trace-on.txt" -- said on screen at each level load
end

update_start()
log(("v%s: %s"):format(VERSION, cfg.hosting ~= false and "connects when a level loads (hosting); Ctrl+F3 joins a game"
    or "hosting is off: playing alone; Ctrl+F3 joins a game"))
-- Late-loaded mod (hot reload): the character may already exist.
pcall(function() if valid(FindFirstOf("BP_LibrarianCharacter_C")) then ExecuteInGameThread(hook_tick) end end)
