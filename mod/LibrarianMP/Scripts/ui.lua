-- LibrarianMP: On-screen messages, the UI pak bridge and the status panel.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).
--
-- The UI pak (ui/, docs/ui-kit.md) holds a ModActor and nine generic widgets. BPModLoaderMod
-- spawns the ModActor in every world, the title screen included (twice there); when
-- BPModLoaderMod isn't installed, ui_watch spawns it. The ModActor calls three empty custom events
-- that this file listens to: LMP_Ready (BeginPlay), LMP_Tick (every frame, also while paused) and
-- LMP_Event (a widget's click, text or toggle). Everything here runs on the game thread: those
-- events are Blueprint calls. Lua builds every screen out of the generic widgets.

-- A short message on screen, logged too unless quiet (game thread only).
function notice(text, secs, quiet)
    if not quiet then log(text) end
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), secs or 4.0) end
    end)
end

-- A short message on screen (game thread only).
function notify_net(text)
    log("connect: " .. text)
    S.last_notice = { text = text, t = S.clock or 0 } -- the Multiplayer menu shows what a join said
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), 4.0) end
    end)
end

-- ------------------------------------------------------------------ strings (English, French)
STRINGS = {
    en = {
        hosting = "Hosting", players1 = "1 player", playersN = "%d players", playersOf = "%d/%d players",
        untested = "untested size", cap_limited = "Capacity %d requested, %d allowed by %s",
        by_relay = "this relay", by_safety = "the mod's safety limit",
        in_lib = "In %s's library", joining = "Joining %s's library...", connecting = "Connecting...",
        offline = "Not connected", ok = "OK", busy = "...", fail = "!",
        pak_old = "LibrarianMP's menus were updated: restart the game to use them.",
        pak_installed = "LibrarianMP's menus are installed: restart the game once to see them.",
    },
    fr = {
        hosting = "Partie ouverte", players1 = "1 joueur", playersN = "%d joueurs", playersOf = "%d/%d joueurs",
        untested = "taille non testée", cap_limited = "Capacité demandée : %d, autorisée : %d par %s",
        by_relay = "ce relais", by_safety = "la limite de sécurité du mod",
        in_lib = "Dans la bibliothèque de %s", joining = "Connexion à la bibliothèque de %s...",
        connecting = "Connexion...", offline = "Non connecté", ok = "OK", busy = "...", fail = "!",
        pak_old = "Les menus de LibrarianMP ont été mis à jour : redémarrez le jeu pour les utiliser.",
        pak_installed = "Les menus de LibrarianMP sont installés : redémarrez le jeu une fois pour les voir.",
    },
}
function tr(key, ...)
    local lang = STRINGS[cfg.language] and cfg.language or "en"
    local s = STRINGS[lang][key] or STRINGS.en[key] or key
    if select("#", ...) > 0 then return s:format(...) end
    return s
end

-- ------------------------------------------------------------------ the UI pak
PAK_VERSION = 1   -- the ModActor's PakVersion this Lua expects (docs/ui-kit.md)
PAK_ACTOR = "/Game/Mods/LibrarianMP/ModActor.ModActor_C"
PAK_FILES = { "LibrarianMP.pak", "LibrarianMP.utoc", "LibrarianMP.ucas" }
-- Widget kinds: the index into the ModActor's Kinds array, and the class name for the search below.
UI_KIND = { panel = 0, row = 1, text = 2, button = 3, field = 4, check = 5, bar = 6, image = 7, backdrop = 8 }
UI_CLASS = { [0] = "WBP_Panel_C", "WBP_Row_C", "WBP_Text_C", "WBP_Button_C", "WBP_Field_C", "WBP_Check_C",
    "WBP_Bar_C", "WBP_Image_C", "WBP_Backdrop_C" }
-- ESlateVisibility
VIS = { visible = 0, collapsed = 1, hidden = 2, hit_test_invisible = 3, self_hit_test_invisible = 4 }

UI = {
    actor = nil, addr = nil,  -- the ModActor in use (one per world; BPModLoaderMod may spawn two)
    ok = false,               -- that ModActor's pak is the version this Lua expects
    bad_addr = nil,           -- a ModActor refused for its version (not looked at again)
    uid = 0, on = {},         -- widget ids, and uid -> handler(event, value)
    last_tick = nil,          -- os.time() of the last LMP_Tick from any ModActor
    spawn_fails = 0, no_pak = false, spawning = false,
    create_path = nil,        -- how LMP_Create's widget came back (logged once, see ui_create)
    panel = nil, errors = 0,
}

function obj_addr(o)
    local a; pcall(function() a = o:GetAddress() end)
    return a
end

-- Drop every widget reference (their world is gone, or the pak is refused).
function ui_drop()
    UI.panel, UI.build_after = nil, nil
    UI.on = {}
end

-- The ModActor to drive the UI from: the first valid one of the current world.
function ui_adopt(actor)
    if not valid(actor) then return false end
    local a = obj_addr(actor)
    if UI.addr == a and UI.actor then return UI.ok end
    if a and a == UI.bad_addr then return false end
    if valid(UI.actor) then return false end -- a second ModActor in the same world: ignored
    ui_drop()
    UI.actor, UI.addr = actor, a
    local v; pcall(function() v = actor.PakVersion end)
    UI.ok = (v == PAK_VERSION)
    if UI.ok then
        log(("UI pak ready (version %s)"):format(tostring(v)))
    else
        UI.bad_addr, UI.actor, UI.addr = a, nil, nil
        log(("UI pak refused: it is version %s, this mod needs %d; menus are off"):format(tostring(v), PAK_VERSION))
        if not UI.told_old then UI.told_old = true; notice(tr("pak_old"), 8, true) end
    end
    return UI.ok
end

-- A new widget of a kind ("text", "button"...): returns it, or nil. on(event, value) gets its events.
function ui_create(kind, on)
    if not (UI.ok and valid(UI.actor)) then return nil end
    local k = UI_KIND[kind]; if not k then return nil end
    UI.uid = UI.uid + 1
    local uid = UI.uid
    -- LMP_Create's result is a Blueprint output (an out parameter): depending on the UE4SS build it
    -- comes back as the call's result or in the table passed for it. Failing both, the new widget
    -- is found by its Uid (creating widgets is rare, so the search is affordable).
    local w, how
    local out = {}
    local ok, r = pcall(function() return UI.actor:LMP_Create(k, uid, out) end)
    if ok and r ~= nil and valid(r) then w, how = r, "result" end
    if not w and out.Widget ~= nil and valid(out.Widget) then w, how = out.Widget, "out table" end
    if not w then
        if not ok then pcall(function() UI.actor:LMP_Create(k, uid) end) end
        local all; pcall(function() all = FindAllOf(UI_CLASS[k]) end)
        for _, c in ipairs(all or {}) do
            local cu; pcall(function() cu = c.Uid end)
            if cu == uid and valid(c) then w, how = c, "search"; break end
        end
    end
    if not w then log("UI: could not create a " .. kind .. " widget"); return nil end
    if UI.create_path ~= how then UI.create_path = how; log("UI: widgets come back by " .. how) end
    if on then UI.on[uid] = on end
    return w
end

function ui_text(w, s)
    pcall(function() w.Label:SetText(FText(tostring(s))) end)
end
function ui_vis(w, v)
    pcall(function() w:SetVisibility(v) end)
end
function ui_add(parent, child)
    if not (valid(parent) and valid(child)) then return end
    pcall(function() parent.Box:AddChild(child) end)
end

-- ------------------------------------------------------------------ status panel (bottom-right)
-- One line, collapsed: a coloured dot, then the state and the player count in words (never colour
-- alone). It opens (detail line) for 5 s when the state gets worse, then collapses again. It never
-- takes the mouse or focus (hit-test invisible).
COLORS = {
    green = { R = 0.25, G = 0.8, B = 0.35, A = 1 }, amber = { R = 1, G = 0.7, B = 0.1, A = 1 },
    red = { R = 0.9, G = 0.2, B = 0.2, A = 1 }, grey = { R = 0.6, G = 0.6, B = 0.6, A = 1 },
}
RANK = { green = 0, grey = 1, amber = 2, red = 3 }

--- What the host says about the session size (plan 9.1): the count over the effective capacity
--- ("2/4 players"), "untested size" above TESTED_PLAYERS, and, when the relay or the safety limit
--- lowered the request, both numbers and who lowered it. Returns count text, detail text or nil.
function capacity_text(n, cap)
    if type(cap) ~= "table" or type(cap.effective) ~= "number" then
        return n == 1 and tr("players1") or tr("playersN", n), nil
    end
    local count = tr("playersOf", n, cap.effective)
    if cap.effective > TESTED_PLAYERS then count = count .. " (" .. tr("untested") .. ")" end
    local note
    if cap.limited_by and cap.requested and cap.requested > cap.effective then
        note = tr("cap_limited", cap.requested, cap.effective, tr(cap.limited_by == "relay" and "by_relay" or "by_safety"))
    end
    return count, note
end

-- What the panel says now: colour, line, detail; nil = no panel (solo play or no level).
function status_view()
    local n = 1
    for _ in pairs(S.peers) do n = n + 1 end
    local count = n == 1 and tr("players1") or tr("playersN", n)
    local cap_note
    local net = S.net
    if net == "off" or net == "idle" or net == nil then return nil end
    if S.role == "host" then count, cap_note = capacity_text(n, S.capacity) end -- only the host knows the limits
    local detail = S.net_msg or ""
    if cap_note then detail = cap_note .. (detail ~= "" and (" | " .. detail) or "") end
    if cfg.dev_mode then detail = "DEV " .. VERSION .. (detail ~= "" and (" | " .. detail) or "") end
    if S.role == "host" and S.my_id then
        return "green", tr("ok") .. "  " .. tr("hosting") .. " - " .. count, detail
    elseif S.role == "client" then
        local host = tostring(S.host_name or "?")
        if S.joined then return "green", tr("ok") .. "  " .. tr("in_lib", host) .. " - " .. count, detail end
        return "amber", tr("busy") .. "  " .. tr("joining", host), detail
    elseif net == "error" or net == "disconnected" then
        return "red", tr("fail") .. "  " .. tr("offline"), detail
    end
    return "amber", tr("busy") .. "  " .. tr("connecting"), detail
end

function status_build()
    local p = ui_create("panel"); if not p then return nil end
    local row = ui_create("row")
    local dot = ui_create("image")
    local line = ui_create("text")
    local detail = ui_create("text")
    if not (row and dot and line and detail) then return nil end
    ui_add(row, dot); ui_add(row, line)
    ui_add(p, row); ui_add(p, detail)
    pcall(function() line.Label:SetAutoWrapText(false) end)
    pcall(function()
        p:AddToViewport(50)
        -- SetPositionInViewport resets the anchors to the top-left corner, so it goes first; the
        -- anchors and alignment then make the position relative to the bottom-right (0.3.66: set
        -- last, it put the panel above the top of the screen). Bottom-right, raised above the
        -- game's books-held counter (0.3.68: bottom-left covered the spell icons).
        p:SetPositionInViewport({ X = -24, Y = -180 }, false)
        p:SetAnchorsInViewport({ Minimum = { X = 1, Y = 1 }, Maximum = { X = 1, Y = 1 } })
        p:SetAlignmentInViewport({ X = 1, Y = 1 })
    end)
    ui_vis(p, VIS.hit_test_invisible)
    ui_vis(detail, VIS.collapsed)
    return { w = p, dot = dot, line = line, detail = detail, sig = nil, rank = 0, open_till = 0, shown = true }
end

function status_tick(now)
    if cfg.status_panel == false then return end
    local in_level = S.world_key ~= nil and valid(S.pawn)
    local colour, line, detail
    if in_level then colour, line, detail = status_view() end
    local P = UI.panel
    if not colour then
        if P and P.shown then ui_vis(P.w, VIS.collapsed); P.shown = false end
        return
    end
    if not P or not valid(P.w) then
        if now < (UI.build_after or 0) then return end
        P = status_build(); UI.panel = P
        if not P then UI.build_after = now + 5; return end -- not every frame
    end
    if not P.shown then ui_vis(P.w, VIS.hit_test_invisible); P.shown = true end
    local sig = colour .. "|" .. line .. "|" .. detail
    if sig ~= P.sig then
        P.sig = sig
        pcall(function() P.dot.Img:SetColorAndOpacity(COLORS[colour]) end)
        ui_text(P.line, line)
        ui_text(P.detail, detail)
        local r = RANK[colour] or 0
        if r > P.rank and detail ~= "" then P.open_till = now + 5 end -- worse: show why for 5 s
        P.rank = r
    end
    local open = now < P.open_till or (cfg.dev_mode and detail ~= "")
    if open ~= P.open then P.open = open; ui_vis(P.detail, open and VIS.visible or VIS.collapsed) end
end

-- ------------------------------------------------------------------ the ModActor's events
function ui_tick(dt)
    UI.clock = (UI.clock or 0) + ((type(dt) == "number" and dt > 0) and dt or 0)
    for _, f in ipairs({ status_tick, menu_tick }) do
        local ok, err = pcall(f, UI.clock)
        if not ok then
            UI.errors = UI.errors + 1
            if UI.errors <= 10 then log("UI error: " .. tostring(err)) end
        end
    end
end

function ui_on_ready(ctx)
    local actor; pcall(function() actor = ctx:get() end)
    UI.last_tick = os.time()
    ui_adopt(actor)
end

function ui_on_tick(ctx, delta)
    UI.last_tick = os.time()
    local actor; pcall(function() actor = ctx:get() end)
    if not UI.actor or not valid(UI.actor) then
        if UI.actor then UI.actor, UI.addr = nil, nil; ui_drop() end
        if not ui_adopt(actor) then return end
    elseif obj_addr(actor) ~= UI.addr then
        return -- another ModActor in this world (BPModLoaderMod spawns two on the title screen)
    end
    if not UI.ok then return end
    local dt; pcall(function() dt = delta:get() end)
    ui_tick(dt)
end

function ui_on_event(ctx, uid, ev, value)
    local id, e, v
    pcall(function() id = uid:get() end)
    pcall(function() e = ev:get():ToString() end)
    pcall(function() v = value:get():ToString() end)
    local h = id and UI.on[id]
    if h then
        local ok, err = pcall(h, e, v)
        if not ok then log("UI event error: " .. tostring(err)) end
    end
end

-- These are Blueprint custom events: RegisterCustomEvent finds them by name, before the pak's class
-- has loaded (BPModLoaderMod hooks its own PrintToModLoader the same way).
pcall(function()
    RegisterCustomEvent("LMP_Ready", ui_on_ready)
    RegisterCustomEvent("LMP_Tick", ui_on_tick)
    RegisterCustomEvent("LMP_Event", ui_on_event)
end)

-- ------------------------------------------------------------------ installing the pak
-- The game mounts paks only at start, and a mounted pak can't be replaced. The mod's zip carries the
-- pak in Mods/LibrarianMP/ui/; the install zip and the restart after an update (bridge/relaunch_ps.go,
-- the fallback updater) put it in Content/Paks/LogicMods. A player who got the mod through the
-- updater from a version without the pak gets it copied here (no pak mounted yet: nothing locked);
-- it shows up from the next start.
LOGICMODS = "../../Content/Paks/LogicMods"

function read_file(path)
    local f = io.open(path, "rb"); if not f then return nil end
    local d = f:read("a"); f:close(); return d
end

function pak_install()
    local src = ROOT .. "/ui"
    if not read_file(src .. "/" .. PAK_FILES[1]) then return "none" end -- a build without the pak
    local same, missing = true, false
    for _, n in ipairs(PAK_FILES) do
        local a, b = read_file(src .. "/" .. n), read_file(LOGICMODS .. "/" .. n)
        if not b then missing = true end
        if a ~= b then same = false end
    end
    if same then return "ok" end
    if not missing then return "old" end -- mounted: replaced on the next restart through the updater
    if not read_file(LOGICMODS .. "/" .. PAK_FILES[1]) then
        os.execute(('mkdir "%s" 2>nul'):format((LOGICMODS:gsub("/", "\\"))))
    end
    for _, n in ipairs(PAK_FILES) do
        local d = read_file(src .. "/" .. n)
        local f = io.open(LOGICMODS .. "/" .. n, "wb")
        if not f then log("UI pak: could not write " .. LOGICMODS .. "/" .. n); return "failed" end
        f:write(d); f:close()
    end
    return "installed"
end

do
    local ok, r = pcall(pak_install)
    UI.pak_install = ok and r or "failed"
    if not ok then log("UI pak install: " .. tostring(r)) end
    if UI.pak_install == "installed" then log("UI pak installed in Content/Paks/LogicMods: menus from the next start")
    elseif UI.pak_install == "old" then log("UI pak in Content/Paks/LogicMods is older than the mod's: replaced at the next restart through the updater") end
end

-- ------------------------------------------------------------------ without BPModLoaderMod
-- The ModActor's class. StaticFindObject finds it only once something has loaded it, and LoadAsset
-- does not load it from the mounted pak: 0.3.68's install zip has no BPModLoaderMod, so a fresh
-- install never had menus. The asset registry loads it, as BPModLoaderMod does (UE 5.1+ form).
PAK_PACKAGE, PAK_ASSET = "/Game/Mods/LibrarianMP/ModActor", "ModActor_C"

function ui_fname(s)
    local n
    if EFindName and EFindName.FNAME_Add ~= nil then pcall(function() n = FName(s, EFindName.FNAME_Add) end) end
    if n == nil then n = FName(s) end
    return n
end

-- Returns the class, or nil and why each way failed.
function ui_find_class()
    local cls, why = nil, {}
    pcall(function() cls = StaticFindObject(PAK_ACTOR) end)
    if valid(cls) then return cls end
    local ok, err = pcall(function()
        local h = StaticFindObject("/Script/AssetRegistry.Default__AssetRegistryHelpers")
        if not valid(h) then error("no AssetRegistryHelpers") end
        cls = h:GetAsset({ PackageName = ui_fname(PAK_PACKAGE), AssetName = ui_fname(PAK_ASSET) })
    end)
    if valid(cls) then return cls end
    why[#why + 1] = "asset registry: " .. (ok and "no asset" or tostring(err))
    ok, err = pcall(function() cls = LoadAsset(PAK_ACTOR) end)
    if valid(cls) then return cls end
    why[#why + 1] = "LoadAsset: " .. (ok and "nil" or tostring(err))
    return nil, table.concat(why, "; ")
end

-- No ModActor has ticked for a while in a world with a player: spawn it ourselves (game thread).
function ui_spawn()
    local pc = FindFirstOf("PlayerController")
    if not valid(pc) then return end
    local world; pcall(function() world = pc:GetWorld() end)
    if not valid(world) then return end
    local cls, why = ui_find_class()
    if not valid(cls) then
        UI.spawn_fails = UI.spawn_fails + 1
        if UI.spawn_fails >= 3 then
            UI.no_pak = true
            log(UI.pak_install == "installed" and "UI pak: restart the game to load the menus"
                or ("UI: could not load the ModActor from Content/Paks/LogicMods/LibrarianMP.pak (%s): menus are off")
                    :format(tostring(why)))
        end
        return
    end
    local ok, err = pcall(function() world:SpawnActor(cls, { X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    log(ok and "UI: spawned the ModActor (BPModLoaderMod did not)" or ("UI: could not spawn the ModActor: " .. tostring(err)))
    UI.last_tick = os.time()
end

function ui_watch()
    if UI.no_pak or UI.spawning then return false end
    if UI.last_tick and os.time() - UI.last_tick < 8 then return false end
    if not UI.watch_since then UI.watch_since = os.time(); return false end
    if os.time() - UI.watch_since < 8 then return false end
    UI.watch_since, UI.spawning = nil, true
    ExecuteInGameThread(function()
        pcall(ui_spawn)
        UI.spawning = false
    end)
    return false
end
pcall(function() LoopAsync(2000, ui_watch) end)
