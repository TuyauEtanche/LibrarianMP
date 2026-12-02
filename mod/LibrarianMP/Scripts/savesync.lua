-- Save sync: the host sends its save files to a joining player, who backs up their own saves and
-- writes the host's into a dedicated co-op slot. Pure Lua, no game objects: the tick in main.lua
-- decides when to send, receive and load.
--
-- Wire format (ordinary mod messages, passed through by the hub and relay unchanged):
--   {t="savereq", to=<host id>}                                  joiner asks for the save
--   {t="save", to=<joiner>, x=<transfer>, f=<file#>, nf=<files>, name=<file name>,
--    i=<chunk#>, n=<chunks>, size=<bytes>, sum=<adler32>, d=<base64>}
--   {t="savefail", to=<joiner>, msg=<why>}                       host has nothing to send
-- Chunks are CHUNK raw bytes (48 KB as base64): the relay drops lines over 64 KB.
local M = {}

M.CHUNK = 36 * 1024
M.PER_TICK = 2 -- chunks sent per game tick (about 4 MB/s at 60 fps)

-- ------------------------------------------------------------------ helpers
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local ENC, DEC = {}, {}
for i = 1, 64 do
    local c = B64:sub(i, i)
    ENC[i - 1] = c
    DEC[c:byte()] = i - 1
end

function M.b64enc(s)
    local out, n = {}, #s
    for i = 1, n, 3 do
        local a, b, c = s:byte(i, i + 2)
        local v = (a << 16) | ((b or 0) << 8) | (c or 0)
        out[#out + 1] = ENC[(v >> 18) & 63] .. ENC[(v >> 12) & 63]
            .. (b and ENC[(v >> 6) & 63] or "=") .. (c and ENC[v & 63] or "=")
    end
    return table.concat(out)
end

function M.b64dec(s)
    local out = {}
    s = s:gsub("[^%w%+/=]", "")
    for i = 1, #s, 4 do
        local a, b, c, d = s:byte(i, i + 3)
        local va, vb = DEC[a], DEC[b]
        if not va or not vb then return nil end
        local vc, vd = c and DEC[c], d and DEC[d]
        local v = (va << 18) | (vb << 12) | ((vc or 0) << 6) | (vd or 0)
        if vc and vd then
            out[#out + 1] = string.char((v >> 16) & 255, (v >> 8) & 255, v & 255)
        elseif vc then
            out[#out + 1] = string.char((v >> 16) & 255, (v >> 8) & 255)
        else
            out[#out + 1] = string.char((v >> 16) & 255)
        end
    end
    return table.concat(out)
end

function M.adler32(s)
    local a, b = 1, 0
    for i = 1, #s, 4096 do
        local bytes = { s:byte(i, math.min(i + 4095, #s)) }
        for j = 1, #bytes do
            a = a + bytes[j]
            b = b + a
        end
        a, b = a % 65521, b % 65521
    end
    return (b << 16) | a
end

function M.read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local d = f:read("a"); f:close()
    return d
end

function M.write_file(path, data)
    local f = io.open(path, "wb")
    if not f then return false end
    local ok = f:write(data); f:close()
    return ok ~= nil
end

-- ------------------------------------------------------------------ sending (host)
local outgoing = {} -- list of { to, x, files = { {name, data, sum} }, f, i }
local xfer_seq = 0

--- Queue files for a player. files: list of { name = "GameData.sav", data = <bytes> }.
--- meta: extra fields sent with every chunk (e.g. the map index).
function M.queue(to, files, meta)
    xfer_seq = xfer_seq + 1
    local list = {}
    for _, fl in ipairs(files) do
        list[#list + 1] = { name = fl.name, data = fl.data, sum = M.adler32(fl.data) }
    end
    -- A newer request from the same player replaces an unfinished one.
    for k = #outgoing, 1, -1 do
        if outgoing[k].to == to then table.remove(outgoing, k) end
    end
    outgoing[#outgoing + 1] = { to = to, x = ("%d-%d"):format(os.time(), xfer_seq), files = list, f = 1, i = 1,
                               meta = meta }
    return outgoing[#outgoing].x
end

function M.sending() return #outgoing > 0 end

--- Send up to PER_TICK chunks through send(msg).
function M.tick(send)
    local budget = M.PER_TICK
    while budget > 0 and outgoing[1] do
        local o = outgoing[1]
        local fl = o.files[o.f]
        if not fl then
            table.remove(outgoing, 1)
        else
            local n = math.max(1, math.ceil(#fl.data / M.CHUNK))
            local part = fl.data:sub((o.i - 1) * M.CHUNK + 1, o.i * M.CHUNK)
            local m = { t = "save", to = o.to, x = o.x, f = o.f, nf = #o.files, name = fl.name,
                        i = o.i, n = n, size = #fl.data, sum = fl.sum, d = M.b64enc(part) }
            for k, v in pairs(o.meta or {}) do if m[k] == nil then m[k] = v end end
            send(m)
            budget = budget - 1
            o.i = o.i + 1
            if o.i > n then o.f, o.i = o.f + 1, 1 end
        end
    end
end

function M.cancel(to)
    for k = #outgoing, 1, -1 do
        if to == nil or outgoing[k].to == to then table.remove(outgoing, k) end
    end
end

-- ------------------------------------------------------------------ receiving (joiner)
local incoming = nil -- { x, nf, files = { [f] = {name, n, size, sum, parts, got} } }

--- Feed one "save" message. Returns (done, files_or_error, progress 0..1).
--- done=true with a list of { name, data } once every file arrived and checked out;
--- done=false with an error string if a file failed its check.
function M.receive(m)
    if type(m.x) ~= "string" or type(m.f) ~= "number" or type(m.i) ~= "number" or type(m.n) ~= "number"
        or type(m.d) ~= "string" or type(m.name) ~= "string" then
        return nil
    end
    if not incoming or incoming.x ~= m.x then
        incoming = { x = m.x, nf = m.nf or 1, files = {} }
    end
    local fl = incoming.files[m.f]
    if not fl then
        fl = { name = m.name, n = m.n, size = m.size, sum = m.sum, parts = {}, got = 0 }
        incoming.files[m.f] = fl
    end
    if not fl.parts[m.i] then
        local raw = M.b64dec(m.d)
        if not raw then incoming = nil; return false, "bad chunk" end
        fl.parts[m.i] = raw
        fl.got = fl.got + 1
    end
    -- Progress over all chunks seen so far.
    local got, total, complete = 0, 0, true
    for f = 1, incoming.nf do
        local x = incoming.files[f]
        if not x or x.got < x.n then complete = false end
        if x then got, total = got + x.got, total + x.n end
    end
    if not complete then return nil, nil, total > 0 and got / total or 0 end
    local out = {}
    for f = 1, incoming.nf do
        local x = incoming.files[f]
        local data = table.concat(x.parts)
        if (x.size and #data ~= x.size) or (x.sum and M.adler32(data) ~= x.sum) then
            incoming = nil
            return false, ("%s arrived damaged"):format(x.name)
        end
        out[#out + 1] = { name = x.name, data = data }
    end
    incoming = nil
    return true, out, 1
end

function M.reset_incoming() incoming = nil end

-- ------------------------------------------------------------------ backup and install (joiner)
--- Make directories (one shell call, so at most one console flash).
local function mkdirs(dirs)
    if #dirs == 0 then return end
    local parts = {}
    for _, d in ipairs(dirs) do parts[#parts + 1] = ('if not exist "%s" mkdir "%s"'):format(d, d) end
    pcall(function() os.execute(table.concat(parts, " & ")) end)
end
M.mkdirs = mkdirs

local function win(p) return (p:gsub("/", "\\")) end

--- Delete all but the newest `keep` folders in dir (names sort by date). One shell call.
function M.prune(dir, keep)
    local d = win(dir)
    pcall(function()
        os.execute(('for /f "skip=%d delims=" %%d in (\'dir /b /ad /o-n "%s" 2^>nul\') do rmdir /s /q "%s\\%%d"')
            :format(keep, d, d))
    end)
end

--- Copy every save file that exists under saves_dir into backup_dir, keeping the layout.
--- slot_dirs: relative slot folders to look in (e.g. "Map01/Save01"). Returns files copied.
function M.backup(saves_dir, backup_dir, slot_dirs, top_files)
    local found = {}
    for _, name in ipairs(top_files or {}) do
        local d = M.read_file(saves_dir .. "/" .. name)
        if d then found[#found + 1] = { rel = name, data = d } end
    end
    for _, sd in ipairs(slot_dirs) do
        for _, name in ipairs({ "GameData.sav", "SlotData.sav" }) do
            local d = M.read_file(saves_dir .. "/" .. sd .. "/" .. name)
            if d then found[#found + 1] = { rel = sd .. "/" .. name, data = d } end
        end
    end
    local dirs, seen = { win(backup_dir) }, {}
    for _, e in ipairs(found) do
        local dir = e.rel:match("^(.*)/[^/]+$")
        if dir and not seen[dir] then
            seen[dir] = true
            dirs[#dirs + 1] = win(backup_dir .. "/" .. dir)
        end
    end
    mkdirs(dirs)
    local n = 0
    for _, e in ipairs(found) do
        if M.write_file(backup_dir .. "/" .. e.rel, e.data) then n = n + 1 end
    end
    return n, #found
end

--- Write the received files into slot_dir (created if missing). Returns true or false, why.
function M.install(slot_dir, files)
    mkdirs({ win(slot_dir) })
    for _, fl in ipairs(files) do
        if not fl.name:match("^[%w_%-]+%.sav$") then return false, "bad file name " .. tostring(fl.name) end
        if not M.write_file(slot_dir .. "/" .. fl.name, fl.data) then
            return false, "cannot write " .. slot_dir .. "/" .. fl.name
        end
    end
    return true
end

return M
