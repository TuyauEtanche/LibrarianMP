-- LibrarianMP: The updater prompt and restart (the download itself is in the bridge DLL, bridge/update.go).
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ updater
-- At start the DLL looks for a newer GitHub release (bridge/update.go) and writes its progress to
-- update/state.json. In a level the player is asked: Ctrl+F11 installs it (the files the release
-- replaces go to backup-<version>/; config.json is kept), then Ctrl+F11 again restarts the game
-- through Steam. Not restarting is fine: the next start uses the new version.
UPD = { state = nil, version = nil, shown = nil, shown_n = 0, shown_t = -1e9, read_t = -1e9, check_t = 0 }
UPDATE_TEST = cfg.auto_update == "test" -- testing: install and restart by itself
UPDATE_EVERY = 90 -- seconds between checks in test mode (GitHub allows 60 anonymous calls an hour)
-- Normal players follow full releases; test mode also takes the pre-releases of the test branch.
UPDATE_URL = cfg.update_url
    or (UPDATE_TEST and "https://api.github.com/repos/TuyauEtanche/LibrarianMP/releases?per_page=10" or "")

function update_start()
    if cfg.auto_update == false then return end
    local lmp, err = net_lib()
    if not lmp then log("update check skipped: bridge DLL " .. tostring(err)); return end
    local ok, r = pcall(lmp, "update_check", ROOT, VERSION, UPDATE_URL)
    if ok and r == 0 then UPD.state = "checking" else log("update check did not start: " .. tostring(r)) end
end

update_key = nil -- Ctrl+F11 (below); test mode presses it itself

UPDATE_TEXT = {
    available = "version %s is available: press Ctrl+F11 to install it",
    downloading = "downloading version %s...",
    ready = "version %s is installed: press Ctrl+F11 to restart the game now (or it is used next time)",
}

-- Called from the tick: follows the updater and shows its prompts (a few times, a minute apart).
-- In test mode it checks again every UPDATE_EVERY seconds and goes through both steps itself.
function update_poll(now, pawn)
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
