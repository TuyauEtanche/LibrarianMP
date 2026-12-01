-- File IPC between the mod and LibrarianMP-Bridge.exe (see bridge/main.go for the format).
-- All calls are made from the game thread (the pawn tick); nothing here touches game objects.
local json = require("json")

local M = {}
local ROTATE_BYTES = 1024 * 1024

M.dir = nil
M.session = nil
M.out_gen, M.out_f, M.out_len = 1, nil, 0
M.in_gen, M.in_off, M.in_partial = 1, 0, ""

local function p(name) return M.dir .. "/" .. name end

function M.init(dir, session)
    M.dir, M.session = dir, session
    for g = 1, 200 do
        os.remove(p(("in.%d.jsonl"):format(g)))
        os.remove(p(("out.%d.jsonl"):format(g)))
    end
    local f = io.open(p("session.txt"), "w")
    if not f then return false, "cannot write " .. p("session.txt") end
    f:write(session); f:close()
    M.out_gen, M.out_len = 1, 0
    M.out_f = io.open(p("out.1.jsonl"), "w")
    M.in_gen, M.in_off, M.in_partial = 1, 0, ""
    return M.out_f ~= nil
end

function M.send(msg)
    if not M.out_f then return end
    local line = json.encode(msg) .. "\n"
    M.out_f:write(line)
    M.out_f:flush()
    M.out_len = M.out_len + #line
    if M.out_len > ROTATE_BYTES then
        M.out_gen = M.out_gen + 1
        M.out_f:write(json.encode({ t = "rotate", gen = M.out_gen }) .. "\n")
        M.out_f:close()
        M.out_f = io.open(p(("out.%d.jsonl"):format(M.out_gen)), "w")
        M.out_len = 0
    end
end

--- Read every complete new line from the inbox; returns a list of decoded messages.
function M.poll(max_bytes)
    local msgs = {}
    for _ = 1, 4 do -- follow at most a few rotations per poll
        local f = io.open(p(("in.%d.jsonl"):format(M.in_gen)), "rb")
        if not f then return msgs end
        f:seek("set", M.in_off)
        local data = f:read(max_bytes or 262144)
        f:close()
        if not data or data == "" then return msgs end
        local buf = M.in_partial .. data
        local last = 0
        local rotated = false
        for line, e in buf:gmatch("([^\n]*)\n()") do
            last = e - 1
            if line ~= "" then
                local m = json.decode(line)
                if type(m) == "table" then
                    if m.t == "rotate" and tonumber(m.gen) then
                        os.remove(p(("in.%d.jsonl"):format(M.in_gen)))
                        M.in_gen, M.in_off, M.in_partial = math.floor(m.gen), 0, ""
                        rotated = true
                        break
                    end
                    msgs[#msgs + 1] = m
                end
            end
        end
        if not rotated then
            M.in_off = M.in_off + #data
            M.in_partial = buf:sub(last + 1)
            return msgs
        end
    end
    return msgs
end

function M.close()
    if M.out_f then
        pcall(function() M.out_f:write(json.encode({ t = "quit" }) .. "\n"); M.out_f:flush() end)
        M.out_f:close(); M.out_f = nil
    end
end

return M
