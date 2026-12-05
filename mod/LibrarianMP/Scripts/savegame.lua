-- LibrarianMP: Save sync in the game: the host sends its save, the joiner backs up its own and loads it
-- (the file handling itself is savesync.lua).
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ save sync
-- A player who joined a session (role "client") asks its host (host_id in the welcome) for its save.
-- The host forces a fresh save into its newest autosave slot (the game rotates those anyway, so no
-- manual save is touched), then sends that slot's two files. The joiner backs up its own saves to
-- Mods/LibrarianMP/save-backups/<date>, writes the host's files into its co-op slot (coop_slot),
-- and loads that slot. Once that level has loaded (or the save could not be had), it sends "ready":
-- the host's hub replays the latest state of the shared world, and only then is the player shown
-- to the others (hub.go). Every join asks again: each one gets a fresh save.
SAVE_PATH_FOLDER, SAVE_PATH_GAMEDATA, SAVE_PATH_SLOTDATA = 0, 1, 2

function saves_dir()
    local la = os.getenv("LOCALAPPDATA")
    return la and (la:gsub("\\", "/") .. "/Librarian/Saved/SaveGames") or nil
end

function game_instance(pawn)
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

function notify(text)
    log("save sync: " .. text)
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), 4.0) end
    end)
end

-- Folder of a slot, as an absolute path. Asks the game (GetSaveDataPath) and falls back to the
-- layout seen on disk (Map01/Save01, Map01/AutoSave01).
function slot_folder(gi, map, slot, auto)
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

function read_slot(dir)
    local g = savesync.read_file(dir .. "/GameData.sav")
    local sd = savesync.read_file(dir .. "/SlotData.sav")
    if not g or not sd then return nil end
    return { { name = "GameData.sav", data = g }, { name = "SlotData.sav", data = sd } }
end

-- Host: a player asked for the save. Save now, read the files a moment later (save_tick).
function save_request(pawn, from, name)
    notify_net(tostring(name or ("Player #" .. tostring(from))) .. " is joining")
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

function save_send_files(pawn)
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
function save_install(pawn, files, map)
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
    if not okl then notify("saved the host's game in slot " .. slot .. "; load it from the menu (" .. tostring(errl) .. ")")
    else S.save.await_loads, S.save.await_t = S.level_loads or 0, S.clock end
    return true
end

-- Called every tick.
function save_tick(pawn)
    local sv = S.save
    if sv.out and S.clock >= sv.out.t then save_send_files(pawn) end
    if savesync.sending() then savesync.tick(send) end
    if S.role ~= "client" or not S.my_id or S.net ~= "connected" then return end
    if sv.phase == "done" then
        if not sv.ready_sent and save_loaded() then
            sv.ready_sent = true
            send({ t = "ready" })
            log("save sync: ready, asking the host for the latest state")
        end
        return
    end
    if sv.phase == "loading" then return end
    if not cfg.save_sync then sv.phase = "done"; log("save sync is off: playing in your own world"); return end
    local host = S.host_id
    if not host or S.clock - (S.world_t or S.clock) < 1 then return end
    if sv.phase == nil or (sv.phase == "ask" and S.clock - sv.asked_t > 20)
        or (sv.phase == "receiving" and S.clock - sv.last_t > 30) then
        if sv.tries >= 3 then sv.phase = "done"; notify("the host did not send its save; playing your own"); return end
        sv.tries, sv.phase, sv.asked_t, sv.host = sv.tries + 1, "ask", S.clock, host
        savesync.reset_incoming()
        send({ t = "savereq", to = host, ver = VERSION, name = cfg.name })
        log(("save sync: asked #%d for the save (try %d)"):format(host, sv.tries))
    end
end

-- The host's save has been loaded here (or none is coming): the world is the shared one now. After
-- OpenLevel, wait for the new level and give it a second; never more than 30 s.
function save_loaded()
    local sv = S.save
    if not sv.await_loads then return true end
    -- The load-map hook (game.lua) makes the next tick see a new world even when the level and the
    -- character keep their names.
    local loaded = S.world_t and S.world_t > sv.await_t
    if loaded and S.clock - S.world_t >= 1 then sv.await_loads = nil; return true end
    if S.clock - sv.await_t > 30 then
        log("save sync: the new level did not show up within 30 s; going on")
        sv.await_loads = nil
        return true
    end
    return false
end

function save_message(pawn, m)
    if m.to ~= S.my_id then return end
    if m.t == "savereq" then
        if m.from and S.role == "host" then save_request(pawn, m.from, m.name) end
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
