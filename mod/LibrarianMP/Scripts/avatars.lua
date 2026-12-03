-- LibrarianMP: Other players: spawning avatars and their models (the game's body, billboards, meshes).
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ spawning
GS_cached = nil
function GS()
    if not valid(GS_cached) then GS_cached = StaticFindObject("/Script/Engine.Default__GameplayStatics") end
    return GS_cached
end

IDENT_Q = { X = 0, Y = 0, Z = 0, W = 1 }

function spawn(world, class_path, loc)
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
STANDIN_MESHES = {
    { "/Engine/BasicShapes/Cylinder.Cylinder", { X = 0.5, Y = 0.5, Z = 1.6 }, -10 },
    { "/Engine/EngineMeshes/Cylinder.Cylinder", { X = 0.5, Y = 0.5, Z = 1.6 }, -10 },
    { "/Engine/BasicShapes/Cube.Cube", { X = 0.45, Y = 0.45, Z = 1.6 }, -10 },
    { "/Engine/EngineMeshes/Cube.Cube", { X = 0.45, Y = 0.45, Z = 1.6 }, -10 },
    { "/Engine/BasicShapes/Sphere.Sphere", { X = 0.6, Y = 0.6, Z = 1.6 }, -10 },
}

function find_mesh(path)
    local mesh = StaticFindObject(path)
    if not valid(mesh) then pcall(function() mesh = LoadAsset(path) end) end
    if not valid(mesh) then pcall(function() mesh = StaticFindObject(path) end) end
    if valid(mesh) then return mesh end
    return nil
end

function make_standin_body(world, loc, peer)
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
MODELS_DIR = ROOT .. "/models"
BUILTIN_MODELS = {
    ["3d"] = { type = "3d" },
    placeholder = { type = "billboard", image = "placeholder.png", height = 180 },
}
function model_def(name)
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
function model_for(peer)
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
BB_PLANE = "/Engine/BasicShapes/Plane.Plane"
BB_MATERIALS = {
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
BB_DEFAULT_ORIENT = 3
BB_ORIENT = { { 90, 0, 180 }, { -90, 0, 0 }, { 0, 90, -90 }, { 0, -90, 90 } }

function game_dir()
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

function make_billboard(world, loc, peer, def)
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
        pcall(function() mid:SetVectorParameterValue(FName("TintColorAndOpacity"), { R = br, G = br, B = br, A = 1 }) end)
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
function bb_pose(bb, yaw)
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

function make_mesh_body(world, loc, peer, def)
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

function make_3d_body(pawn, world, loc, peer)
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

function make_avatar(pawn, world, peer)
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

function drop_world_cache()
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
    S.carry_last = {}
    S.clear_at, S.clear_cases, S.clear_books = nil, nil, nil
    S.slot_of, S.slot_scan, S.slot_scan_t = nil, nil, nil
    S.skill, S.shelve_queue, S.pawn = {}, {}, nil
end

function destroy_avatar(peer)
    if valid(peer.actor) then pcall(function() peer.actor:K2_DestroyActor() end) end
    if valid(peer.tag) then pcall(function() peer.tag:K2_DestroyActor() end) end
    peer.actor, peer.tag, peer.body_z = nil, nil, nil
    peer.bb, peer.bb_tex, peer.body_yaw, peer.model_shown, peer.bb_scale = nil, nil, nil, nil, nil
end
