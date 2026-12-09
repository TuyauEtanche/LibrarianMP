-- LibrarianMP: config.json: defaults, the format version and migration of old files.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ config
DEFAULTS = {
    server = "", tls = false, password = "", room = "library", name = "",
    config_version = 7,      -- the config.json format (old files are migrated, see CONFIG_VERSION)
    dev_mode = false,        -- developer keys (Ctrl+F4 to Ctrl+F10), traces and dev-only keys below
    hosting = true,          -- open your library to other players when a level loads; false: play alone
                             -- (you can still join a game with Ctrl+F3)
    servers = nil,           -- list of { server = "host:port", tls = bool }, tried in order
    sync_books = true,       -- send/apply book pick-ups and put-downs
    shelve_glow = true,      -- give others' shelved books the game's placement glow (yellow / faint orange)
    avatar_anim = true,      -- give avatars the character's animation blueprint (idle pose)
    model = "3d",            -- how the others see me, if they have that model (see "player models")
    others_model = "",       -- how I see everyone else; "" = each player's own "model"
    player_models = nil,     -- { ["name"] = "model" }: how I see one player (wins over others_model)
    models = nil,            -- { ["name"] = { type = ..., ... } }: my own models, beside the built-in ones
    pose_hz = 15,
    show_carried = true,     -- show the book another player picked up in front of them (else hide it)
    interp_delay = 0.15,     -- seconds remote players and falling books are shown behind, to smooth them
    log_messages = false,    -- log every network message (debugging)
    trace = false,           -- dev_mode: write LibrarianMP-trace.log from the start (Ctrl+F9 toggles it)
    auto_update = true,      -- look for a newer release on GitHub at start and offer it (Ctrl+F11);
                             -- "test": look every 90 s and install + restart with no questions
    max_players = 4,         -- host: players in the session, host included: 2 or more (default 4); the real limit
                             -- is the lowest of this, the relay's ceiling and SAFETY_CEILING (S.capacity)
    lobby_name = "",         -- host: the name in the relay's lobby list ("" = "<name>'s Library")
    privacy = "public",      -- host: "public" (listed on the relay) or "private" (not listed: join by room code)
    lobby_password = "",     -- host: a public room's password ("" = none)
    save_sync = true,        -- joining: load the host's save (own saves backed up first); hosting: send it
    coop_slot = 30,          -- the save slot a joiner's copy of the host's save goes into
    status_panel = true,     -- the status panel at the bottom-right in a session (needs the UI pak)
    language = "en",         -- the mod's own text: "en" or "fr"
}
-- config.json format. Version 2 (mod 0.3.45): the network starts when a level loads, the bridge is
-- the DLL only, and connection switches are for development. Version 3 (mod 0.3.52): every game
-- hosts when its level loads and joins only when asked, so the join-or-host search keys go;
-- a lobby_password becomes who_can_join "password". Version 5 (mod 0.3.67): Steam is gone, every
-- session goes through the relay: "mode", "route", "allow_relay" and "steam_appid" go, and
-- who_can_join "friends" (Steam friends only) becomes "password" with a lobby_password, else
-- "anyone". Old files lose the keys that no longer do anything (dev-only ones stay while
-- "dev_mode" is on); the file is backed up first. Version 6 (mod 0.3.70): who_can_join becomes
-- privacy ("public" or "private"; a room is private only when the player chooses it). A password
-- that who_can_join "password" asked for stays as lobby_password on a public room; "anyone" with a
-- leftover lobby_password drops it, since it was not asked for. Version 7 (mod 0.3.73): max_players
-- is no longer clamped to 2 to 8: a whole number of 2 or more stays (the effective capacity is
-- worked out at run time, plan 9.1); anything else becomes 4.
CONFIG_VERSION = 7

-- Player capacity (plan 9.1). These repeat /limits.json; test/config_test.lua fails when they differ.
DEFAULT_PLAYERS = 4
SAFETY_CEILING = 8      -- provisional: not a measured limit (plan 9.1)
TESTED_PLAYERS = 4      -- sizes above this are labelled untested until a real multiplayer test at that size

--- A usable max_players: a whole number of 2 or more, else DEFAULT_PLAYERS.
function valid_max_players(v)
    if math.type(v) == "float" and v == math.floor(v) then v = math.tointeger(v) end
    if math.type(v) == "integer" and v >= 2 then return v end
    return DEFAULT_PLAYERS
end

--- The lowest of the three limits (plan 9.1): the host's request, the relay's ceiling (nil or 0:
--- none known) and the safety ceiling. Also says which one lowered it: "relay", "safety" or nil.
function effective_capacity(requested, relay)
    local eff, why = valid_max_players(requested), nil
    if eff > SAFETY_CEILING then eff, why = SAFETY_CEILING, "safety" end
    if type(relay) == "number" and relay >= 2 and eff > relay then eff, why = relay, "relay" end
    return eff, why
end
REMOVED_KEYS = { "autoconnect", "net", "join_button", "menu_delay", "menu_start", "real_shelving",
    "steam_host", "host_after", "live_drops", "landing", "mode", "route", "allow_relay", "steam_appid" }
DEV_KEYS = {} -- config keys kept only while dev_mode is on (none today)
-- Key order when the mod writes config.json (others follow, sorted).
CONFIG_ORDER = { "config_version", "name", "servers", "password", "room", "hosting", "model", "others_model",
    "player_models", "models", "sync_books", "auto_update", "dev_mode" }

function write_config(t, path)
    local keys, seen = {}, {}
    for _, k in ipairs(CONFIG_ORDER) do if t[k] ~= nil then keys[#keys + 1] = k; seen[k] = true end end
    local rest = {}
    for k in pairs(t) do if not seen[k] then rest[#rest + 1] = k end end
    table.sort(rest)
    for _, k in ipairs(rest) do keys[#keys + 1] = k end
    local lines = {}
    for i, k in ipairs(keys) do
        lines[i] = ("  %s: %s%s"):format(json.encode(k), json.encode(t[k]), i < #keys and "," or "")
    end
    local f = io.open(path, "w")
    if not f then return false end
    f:write("{\n" .. table.concat(lines, "\n") .. "\n}\n"); f:close()
    return true
end

-- Brings a parsed config.json up to CONFIG_VERSION; returns true when it changed.
function migrate_config(t)
    local from = tonumber(t.config_version) or 1
    if from >= CONFIG_VERSION then return false end
    for _, k in ipairs(REMOVED_KEYS) do t[k] = nil end
    if t.dev_mode ~= true then for _, k in ipairs(DEV_KEYS) do t[k] = nil end end
    -- Until version 3 a lobby password alone made the lobby ask for it.
    local has_pass = type(t.lobby_password) == "string" and t.lobby_password ~= ""
    if t.who_can_join == nil and has_pass then
        t.who_can_join = "password"
    end
    -- Until version 5 "friends" meant Steam friends only.
    if t.who_can_join == "friends" then t.who_can_join = has_pass and "password" or "anyone" end
    -- Until version 6 who_can_join said whether the lobby asked for its password.
    if t.who_can_join == "anyone" then t.lobby_password = nil end
    t.who_can_join = nil
    if t.privacy ~= "private" then t.privacy = "public" end
    -- Until version 7 the mod and bridge clamped max_players to 2 to 8; a valid number now stays as it is.
    if t.max_players ~= nil then t.max_players = valid_max_players(t.max_players) end
    t.config_version = CONFIG_VERSION
    return true
end

cfg = {}
do
    local path = ROOT .. "/config.json"
    local f = io.open(path, "r")
    local raw = f and f:read("a"); if f then f:close() end
    local parsed = raw and json.decode(raw) or nil
    if type(parsed) == "table" and migrate_config(parsed) then
        -- The updater never touches config.json, so old files are brought up to date here.
        local bak = ("%s/config.before-%s.json"):format(ROOT, VERSION)
        local b = io.open(bak, "r")
        if b then b:close() else b = io.open(bak, "w"); if b then b:write(raw); b:close() end end
        log(write_config(parsed, path) and ("config.json updated to format %d (old copy: %s)"):format(CONFIG_VERSION, bak)
            or "config.json could not be updated (read-only?): using it as it is")
    end
    for k, v in pairs(DEFAULTS) do cfg[k] = v end
    if type(parsed) == "table" then for k, v in pairs(parsed) do cfg[k] = v end end
    if not parsed then log("config.json missing or unreadable: using defaults") end
    cfg.max_players = valid_max_players(cfg.max_players) -- a hand-edited bad value falls back to 4
    if cfg.dev_mode ~= true then cfg.dev_mode = false; cfg.trace = false end
    if type(cfg.name) ~= "string" or cfg.name:match("^%s*$") then cfg.name = os.getenv("USERNAME") or "Librarian" end
end
