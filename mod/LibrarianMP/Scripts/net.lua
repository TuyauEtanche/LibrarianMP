-- LibrarianMP: The network: starting the bridge DLL, connecting, and handling messages from the others.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ bridge start
-- Windows paths for the bridge (left alone off Windows, in tests).
function native(path)
    if package.config:sub(1, 1) ~= "\\" then return path end
    return (path:gsub("/", "\\"))
end

-- The bridge DLL as a Lua function lmp(op, ...) (see bridge/dll.go), loaded once; nil, why when it
-- is missing or Windows refuses it (Smart App Control).
net_lib_fn, net_lib_err = nil, nil
function net_lib()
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

function start_bridge()
    math.randomseed(os.time())
    local session = ("%d-%06d"):format(os.time(), math.random(0, 999999))
    S.net = "starting"
    local ok, err = ipc.init(ROOT .. "/ipc", session)
    if not ok then log("IPC init failed: " .. tostring(err)); S.net = "error"; return end
    if cfg.dev_mode and cfg.mode == "relay" and (cfg.server or "") == "" and type(cfg.servers) ~= "table" then
        S.net, S.net_msg = "error", "set \"servers\" in Mods/LibrarianMP/config.json"
        log(S.net_msg); return
    end
    local vf = io.open(ROOT .. "/ipc/mod_version.txt", "w") -- the relay lists the mod's version
    if vf then vf:write(VERSION); vf:close() end
    local ipc_dir, cfg_path = native(ROOT .. "/ipc"), native(ROOT .. "/config.json")
    local how, launched = "dll " .. NET_VERSION, false
    -- Versioned name: a running game keeps the loaded DLL locked, so updates never overwrite it.
    local open, lerr = net_lib()
    if open then
        local ok, r = pcall(open, "start", ipc_dir, session, cfg_path)
        launched = ok and r == 0
        if not launched then log("bridge DLL did not start: " .. tostring(r)) end
    else
        -- Smart App Control or an antivirus refusing the DLL ends up here.
        log("bridge DLL " .. tostring(lerr))
        S.net_msg = "the network DLL " .. tostring(lerr)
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

-- ------------------------------------------------------------------ messages
function peer(id, name)
    local p = S.peers[id]
    if not p then
        p = { name = name or ("Player " .. tostring(id)) }
        S.peers[id] = p
    elseif name then
        p.name = name
    end
    return p
end

function handle(pawn, m)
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

-- Start the network (when a level loads, or Ctrl+F5 in dev_mode). No game objects are touched.
function connect_now()
    if S.started then return true end
    S.save.phase, S.save.tries = nil, 0
    start_bridge()
    return S.started
end

-- Change how this game reaches the host while playing (Mod Settings → Connection will call it):
-- route is "auto", "steam" (prefer Steam) or "relay" (relay only); allow_relay (host) turns the
-- relay route off or on. Either may be nil. The bridge switches in the background, losing nothing.
function net_set(route, allow_relay)
    if route ~= nil then cfg.route = route end
    if allow_relay ~= nil then cfg.allow_relay = allow_relay end
    ipc.send({ t = "net_set", route = route, allow_relay = allow_relay })
end

function status_report()
    local names = {}
    for id, p in pairs(S.peers) do
        names[#names + 1] = ("#%s %s%s"):format(tostring(id), tostring(p.name),
            (p.map and p.map ~= S.map) and " (other map)" or "")
    end
    log(("status v%s (bridge %s): %s %s | me #%s | map %s | peers: %s"):format(VERSION, tostring(S.bridge), S.net, S.net_msg,
        tostring(S.my_id), S.map, #names > 0 and table.concat(names, ", ") or "none"))
end
