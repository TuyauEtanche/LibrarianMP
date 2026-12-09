-- LibrarianMP: the Multiplayer menu (plan step 6), built in Lua from the UI pak's generic widgets.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).
--
-- Stage 1: a full-screen menu with the three tabs; only Join by code works yet (Server and Create
-- come next). Until the main menu's Multiplayer button exists (it needs the menu dump), Ctrl+F2
-- opens it, in a level. Everything runs on the game thread: LMP_Tick (ui_tick) and the widgets'
-- events (LMP_Event) are Blueprint calls.

for lang, t in pairs({
    en = { mp_title = "MULTIPLAYER", mp_server = "Server", mp_create = "Create", mp_code = "Join by code",
        mp_soon = "Coming soon.", mp_code_label = "Insert session code", mp_pass_label = "Room password",
        mp_join = "Join", mp_close = "Close", mp_joining = "Joining...",
        mp_confirm = "Joining ends your session. Press Join again to go ahead.",
        mp_short = "A room code has 6 characters, like ABC-DEF.",
        mp_no_level = "Load a library first.", mp_timeout = "The host did not answer. Try again." },
    fr = { mp_title = "MULTIJOUEUR", mp_server = "Serveur", mp_create = "Créer", mp_code = "Rejoindre par code",
        mp_soon = "Bientôt disponible.", mp_code_label = "Entrez le code de la session", mp_pass_label = "Mot de passe de la salle",
        mp_join = "Rejoindre", mp_close = "Fermer", mp_joining = "Connexion...",
        mp_confirm = "Rejoindre met fin à votre session. Appuyez encore sur Rejoindre pour continuer.",
        mp_short = "Un code de salle a 6 caractères, comme ABC-DEF.",
        mp_no_level = "Chargez d'abord une bibliothèque.", mp_timeout = "L'hôte n'a pas répondu. Réessayez." },
}) do
    for k, v in pairs(t) do STRINGS[lang][k] = v end
end

MENU = { open = false, tab = "code", w = nil, raw = "", shown = "", msg = "", joining = false, join_t = 0 }
MENU_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789" -- the relay's: no 0/O, 1/I/L (relay/coord.go)

-- What a player typed, as a code: upper case, only the alphabet, 6 characters at most. Returns the
-- text to show ("ABC-DEF": the dash comes by itself) and the bare code.
function menu_code(s)
    local out = {}
    for ch in tostring(s or ""):upper():gmatch(".") do
        if MENU_ALPHABET:find(ch, 1, true) and #out < 6 then out[#out + 1] = ch end
    end
    local raw = table.concat(out)
    if #raw > 3 then return raw:sub(1, 3) .. "-" .. raw:sub(4), raw end
    return raw, raw
end

function menu_field_text(f, s)
    pcall(function() f.Input:SetText(FText(s)) end)
end

function menu_set_msg(s)
    MENU.msg = s or ""
    if MENU.w then ui_text(MENU.w.msg, MENU.msg); ui_vis(MENU.w.msg, MENU.msg ~= "" and VIS.visible or VIS.collapsed) end
end

function menu_show_tab()
    local W = MENU.w; if not W then return end
    local code = MENU.tab == "code"
    for _, k in ipairs({ "code_label", "code_field", "join" }) do ui_vis(W[k], code and VIS.visible or VIS.collapsed) end
    ui_vis(W.pass_label, (code and MENU.need_pass) and VIS.visible or VIS.collapsed)
    ui_vis(W.pass_field, (code and MENU.need_pass) and VIS.visible or VIS.collapsed)
    ui_vis(W.soon, code and VIS.collapsed or VIS.visible)
    for name, b in pairs(W.tabs) do ui_text(b, (name == MENU.tab and "> " or "") .. tr("mp_" .. name)) end
end

function menu_join()
    if #MENU.raw ~= 6 then menu_set_msg(tr("mp_short")); return end
    local pass = MENU.pass ~= "" and MENU.pass or nil
    MENU.join_t = S.clock or 0
    join_game(nil, MENU.raw, pass)
    if S.join_confirm_until and (S.clock or 0) <= S.join_confirm_until then
        menu_set_msg(tr("mp_confirm")) -- the first press only asked; the second goes ahead
    else
        MENU.joining = true
        menu_set_msg(tr("mp_joining"))
    end
end

function menu_build()
    local W = { tabs = {} }
    local function make(kind, on)
        local w = ui_create(kind, on); if not w then error("could not create a " .. kind) end
        return w
    end
    W.backdrop, W.panel = make("backdrop"), make("panel")
    W.title, W.tab_row, W.msg = make("text"), make("row"), make("text")
    ui_text(W.title, tr("mp_title"))
    ui_add(W.panel, W.title); ui_add(W.panel, W.tab_row)
    for _, name in ipairs({ "server", "create", "code" }) do
        local b = make("button", function(ev) if ev == "click" then MENU.tab = name; menu_show_tab() end end)
        W.tabs[name] = b; ui_add(W.tab_row, b)
    end
    W.soon = make("text"); ui_text(W.soon, tr("mp_soon"))
    W.code_label = make("text"); ui_text(W.code_label, tr("mp_code_label"))
    W.code_field = make("field", function(ev, v)
        if ev == "change" then
            local shown, raw = menu_code(v)
            MENU.raw = raw
            if shown ~= v then MENU.shown = shown; menu_field_text(W.code_field, shown) end
        elseif ev == "commit" then
            MENU.raw = select(2, menu_code(v)); menu_join()
        end
    end)
    W.pass_label = make("text"); ui_text(W.pass_label, tr("mp_pass_label"))
    W.pass_field = make("field", function(ev, v) if ev == "change" or ev == "commit" then MENU.pass = v end end)
    W.join = make("button", function(ev) if ev == "click" then menu_join() end end)
    ui_text(W.join, tr("mp_join"))
    W.close = make("button", function(ev) if ev == "click" then menu_close() end end)
    ui_text(W.close, tr("mp_close"))
    for _, k in ipairs({ "soon", "code_label", "code_field", "pass_label", "pass_field", "msg", "join", "close" }) do
        ui_add(W.panel, W[k])
    end
    pcall(function()
        W.backdrop:AddToViewport(59)
        W.panel:AddToViewport(60)
        W.panel:SetPositionInViewport({ X = 0, Y = 0 }, false) -- before the anchors, which it resets
        W.panel:SetAnchorsInViewport({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
        W.panel:SetAlignmentInViewport({ X = 0.5, Y = 0.5 })
    end)
    return W
end

-- The mouse comes up and the keyboard goes to the menu (so typing a code doesn't move the player).
function menu_input(on)
    pcall(function()
        local pc = FindFirstOf("PlayerController")
        if not valid(pc) then return end
        pc:SetShowMouseCursor(on)
        local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        if not valid(lib) then return end
        if on then lib:SetInputMode_UIOnlyEx(pc, MENU.w.code_field, 0, false)
        else lib:SetInputMode_GameOnly(pc, false) end
    end)
end

function menu_open()
    if MENU.open then return end
    if not (S.world_key ~= nil and valid(S.pawn)) then notice(tr("mp_no_level"), 3, true); return end
    if not (UI.ok and valid(UI.actor)) then notice("the menus are not loaded (see UE4SS.log)", 4); return end
    local ok, W = pcall(menu_build)
    if not ok then log("menu: " .. tostring(W)); return end
    MENU.w, MENU.open, MENU.joining, MENU.need_pass, MENU.pass = W, true, false, false, ""
    MENU.raw, MENU.shown = "", ""
    menu_show_tab(); menu_set_msg("")
    menu_input(true)
    log("menu: open")
end

function menu_close()
    if not MENU.open then return end
    menu_input(false)
    local W = MENU.w
    MENU.open, MENU.w, MENU.joining = false, nil, false
    for _, k in ipairs({ "panel", "backdrop" }) do pcall(function() W[k]:RemoveFromParent() end) end
    log("menu: closed")
end

-- Every frame (cheap: it only reads what the network already knows).
function menu_tick(now)
    if S.want_menu then S.want_menu = false; if MENU.open then menu_close() else menu_open() end end
    if not MENU.open then return end
    if not valid(MENU.w.panel) or S.world_key == nil then MENU.w, MENU.open = nil, false; return end -- a new world
    if S.role == "client" and S.joined then menu_close(); return end
    if not MENU.joining then return end
    local n = S.last_notice
    local said = n and n.t >= MENU.join_t and n.text or ""
    if said:find("could not") or said:find("no open") or said:find("needs the") or said:find("room code is") then
        MENU.joining = false
        MENU.need_pass = said:find("password") ~= nil
        menu_set_msg((said:gsub("^%l", string.upper)))
        menu_show_tab()
    elseif (S.clock or 0) - MENU.join_t > 20 then
        MENU.joining = false; menu_set_msg(tr("mp_timeout"))
    end
end

pcall(function() RegisterKeyBind(Key.F2, { ModifierKey.CONTROL }, function() S.want_menu = true end) end)
