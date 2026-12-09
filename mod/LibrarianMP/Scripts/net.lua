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
    if (cfg.server or "") == "" and type(cfg.servers) ~= "table" then -- every session goes through a relay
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
    local list = {}
    for _, e in ipairs(type(cfg.servers) == "table" and cfg.servers or {}) do list[#list + 1] = tostring(e.server) end
    if #list == 0 then list[1] = tostring(cfg.server) end
    log(("v%s: bridge %s %s (session %s, hosting %s, relay %s, room %s, name %s)")
        :format(VERSION, tostring(how), launched and "started" or "FAILED to start", session,
            tostring(cfg.hosting ~= false), table.concat(list, ", "), cfg.room, cfg.name))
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
            S.peers, S.my_id, S.role, S.joined, S.in_replay = {}, nil, nil, false, false
            S.room_code, S.room_privacy = nil, nil
            release_held(pawn, nil)
        end
    elseif t == "notice" then
        notice_message(m)
    elseif t == "capacity" then
        -- requested (my max_players), relay (the relay's ceiling, 0 = unknown), ceiling (safety),
        -- effective (the lowest of the three: the one value to show and to size anything by) and
        -- limited_by ("relay", "safety" or "": what lowered the request).
        S.capacity = { requested = m.requested, relay = m.relay, ceiling = m.ceiling, effective = m.effective,
            limited_by = (m.limited_by ~= "" and m.limited_by) or nil }
    elseif t == "room" then
        -- The room this game hosts: its code (XXXXXX, shown as XXX-XXX) and privacy.
        S.room_code, S.room_privacy = m.code, m.privacy
    elseif t == "lag" and m.from and m.from ~= S.my_id then
        perf_peer_lag(m)
    elseif t == "welcome" then
        S.my_id, S.net = m.id, "connected"
        S.last_sent = nil
        for _, p in ipairs(m.peers or {}) do peer(p.id, p.name) end
        -- Re-announce what I am carrying so the session knows.
        S.bag, S.sent_state = {}, {}
        if m.host then
            -- My own session: my world is the shared one.
            S.role, S.joined, S.host_id = "host", true, m.id
            S.save.phase = "done"
            log(("hosting as #%s: others can join this library"):format(tostring(m.id)))
        else
            -- Someone else's session: their world replaces mine (savegame.lua), and nothing of theirs
            -- is applied here until the hub replays it once their save has loaded ("ready").
            S.role, S.joined, S.host_id = "client", false, m.host_id or 1
            S.save = { phase = nil, asked_t = nil, tries = 0, host = nil, pct = 0, out = nil, wanted = true }
            S.dropped_while_joining = 0
            local host = S.peers[S.host_id]
            S.host_name = host and host.name or "the host"
            log(("joined %s's session as #%s, %d other player(s) in it"):format(S.host_name, tostring(m.id), #(m.peers or {})))
        end
    elseif t == "error" then
        S.net, S.net_msg = "error", m.msg or ""
        log("relay refused: " .. tostring(m.msg))
    elseif t == "savereq" or t == "save" or t == "savefail" then
        save_message(pawn, m)
    elseif t == "replay" then
        -- The host's world as it is now, after the save I loaded: the latest state of every book.
        S.joined, S.in_replay = true, true
        log(("joined: the latest state of %s's library follows (%s lines; %d events skipped while loading)")
            :format(tostring(S.host_name), tostring(m.n), S.dropped_while_joining or 0))
    elseif t == "replay_end" then
        S.in_replay = false
        notify_net("you joined " .. tostring(S.host_name) .. "'s library")
    elseif t == "join" then
        peer(m.id, m.name)
        log(tostring(m.name) .. " joined")
        notify_net(tostring(m.name) .. " joined")
    elseif t == "leave" then
        local p = S.peers[m.id]
        if p then destroy_avatar(p) end
        S.peers[m.id] = nil
        release_held(pawn, m.id)
        log(tostring(m.name) .. " left")
        notify_net(tostring(m.name) .. " left")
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
        -- Joining: the world here is about to be replaced; the replay brings these books' state.
        if not S.joined then S.dropped_while_joining = (S.dropped_while_joining or 0) + 1; return end
        -- A book that was falling when the replay was taken has landed since: its "placed" follows.
        -- Same for a spell's flight: its "shelved" follows when it lands (0.3.61).
        if S.in_replay and (m.st == "fly" or m.st == "throw" or m.st == "spell") then return end
        if pawn then apply_book(pawn, m) else S.pending[#S.pending + 1] = m end
    end
end

-- A short message from the bridge (a join that could not happen...).
function notice_message(m)
    notify_net(tostring(m.msg or ""))
end

-- Join a game (Ctrl+F3 until the Lobby Browser): lobby is a relay lobby id, or nil for any open
-- game on the relay. Joining
-- disconnects the players of my own session, or leaves the game I am in: the first press says
-- so, a second press within 10 s goes ahead.
-- lobby: a relay lobby id; code: a room code (private rooms are joined this way); pass: the room's
-- password. With none of them the bridge joins any open game.
function join_game(lobby, code, pass)
    local others = 0
    for _ in pairs(S.peers) do others = others + 1 end
    local leaving = (S.role == "host" and others > 0) or S.role == "client"
    if leaving and not (S.join_confirm_until and S.clock <= S.join_confirm_until) then
        S.join_confirm_until = S.clock + 10
        if S.role == "host" then
            notify_net(("joining another game ends your session: %d player(s) will be disconnected. Press Ctrl+F3 again to go ahead"):format(others))
        else
            notify_net(("you are in %s's game: press Ctrl+F3 again to leave it and join another"):format(tostring(S.host_name)))
        end
        return
    end
    S.join_confirm_until = nil
    if not S.started then connect_now() end -- hosting is off: the network starts only to join
    if not S.started then notify_net("could not start the network (see UE4SS.log)"); return end
    notify_net("looking for a game to join...")
    ipc.send({ t = "net_join", lobby = lobby, code = code, pass = pass })
end

-- Leave the game I joined (the pause menu's Leave session will call it); my own library is then
-- open to others again (with hosting on).
function leave_game()
    if S.role ~= "client" then return end
    ipc.send({ t = "net_leave" })
end

-- Start the network (when a level loads, or Ctrl+F5 in dev_mode). No game objects are touched.
function connect_now()
    if S.started then return true end
    S.save.phase, S.save.tries = nil, 0
    start_bridge()
    return S.started
end

-- The host changes max_players (2 or more; lowering it removes no one, it only stops new joins) or
-- accepting (false closes the door without ending the session) at any time. Either may be nil.
-- What is allowed comes back as S.capacity (the bridge works out the effective value).
function net_set(max_players, accepting)
    if max_players ~= nil then max_players = valid_max_players(max_players); cfg.max_players = max_players end
    ipc.send({ t = "net_set", max_players = max_players, accepting = accepting })
end

function status_report()
    local names = {}
    for id, p in pairs(S.peers) do
        names[#names + 1] = ("#%s %s%s"):format(tostring(id), tostring(p.name),
            (p.map and p.map ~= S.map) and " (other map)" or "")
    end
    log(("status v%s (bridge %s): %s %s | me #%s (%s) | map %s | peers: %s"):format(VERSION, tostring(S.bridge), S.net, S.net_msg,
        tostring(S.my_id), tostring(S.role or "no session"), S.map, #names > 0 and table.concat(names, ", ") or "none"))
    if perf_status then log("frames: " .. perf_status()) end
end
