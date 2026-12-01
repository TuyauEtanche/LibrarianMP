-- Minimal JSON encode/decode for LibrarianMP (objects, arrays, strings, numbers, booleans, null).
local M = {}

local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
                  ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function enc_str(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        return escapes[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function is_array(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
        n = n + 1
    end
    return n == #t
end

local encode
encode = function(v)
    local tv = type(v)
    if tv == "nil" then return "null"
    elseif tv == "boolean" then return v and "true" or "false"
    elseif tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        if v % 1 == 0 and v > -1e15 and v < 1e15 then return string.format("%d", v) end
        return string.format("%.3f", v)
    elseif tv == "string" then return enc_str(v)
    elseif tv == "table" then
        local out = {}
        if next(v) ~= nil and is_array(v) then
            for i = 1, #v do out[i] = encode(v[i]) end
            return "[" .. table.concat(out, ",") .. "]"
        end
        for k, val in pairs(v) do
            if type(val) ~= "function" and type(val) ~= "userdata" then
                out[#out + 1] = enc_str(tostring(k)) .. ":" .. encode(val)
            end
        end
        return "{" .. table.concat(out, ",") .. "}"
    end
    return "null"
end
M.encode = encode

local function decode_err(s, i, msg) error(("json: %s at %d"):format(msg, i), 0) end

local decode_value
local function skip(s, i)
    local _, e = s:find("^[ \t\r\n]*", i)
    return e + 1
end

local function decode_string(s, i)
    local out, j = {}, i + 1
    while true do
        local c = s:sub(j, j)
        if c == "" then decode_err(s, j, "unterminated string") end
        if c == '"' then return table.concat(out), j + 1 end
        if c == "\\" then
            local n = s:sub(j + 1, j + 1)
            local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
            if map[n] then out[#out + 1] = map[n]; j = j + 2
            elseif n == "u" then
                local cp = tonumber(s:sub(j + 2, j + 5), 16) or 63
                if cp < 0x80 then out[#out + 1] = string.char(cp)
                elseif cp < 0x800 then out[#out + 1] = string.char(0xC0 | (cp >> 6), 0x80 | (cp & 0x3F))
                else out[#out + 1] = string.char(0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F)) end
                j = j + 6
            else decode_err(s, j, "bad escape") end
        else
            local k = s:find('["\\]', j)
            if not k then decode_err(s, j, "unterminated string") end
            out[#out + 1] = s:sub(j, k - 1)
            j = k
        end
    end
end

decode_value = function(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
        local obj = {}
        i = skip(s, i + 1)
        if s:sub(i, i) == "}" then return obj, i + 1 end
        while true do
            i = skip(s, i)
            if s:sub(i, i) ~= '"' then decode_err(s, i, "expected key") end
            local k; k, i = decode_string(s, i)
            i = skip(s, i)
            if s:sub(i, i) ~= ":" then decode_err(s, i, "expected :") end
            obj[k], i = decode_value(s, i + 1)
            i = skip(s, i)
            local d = s:sub(i, i)
            if d == "}" then return obj, i + 1 end
            if d ~= "," then decode_err(s, i, "expected , or }") end
            i = i + 1
        end
    elseif c == "[" then
        local arr = {}
        i = skip(s, i + 1)
        if s:sub(i, i) == "]" then return arr, i + 1 end
        while true do
            arr[#arr + 1], i = decode_value(s, i)
            i = skip(s, i)
            local d = s:sub(i, i)
            if d == "]" then return arr, i + 1 end
            if d ~= "," then decode_err(s, i, "expected , or ]") end
            i = i + 1
        end
    elseif c == '"' then return decode_string(s, i)
    elseif s:sub(i, i + 3) == "true" then return true, i + 4
    elseif s:sub(i, i + 4) == "false" then return false, i + 5
    elseif s:sub(i, i + 3) == "null" then return nil, i + 4
    else
        local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
        if not num or num == "" then decode_err(s, i, "unexpected character") end
        return tonumber(num), i + #num
    end
end

function M.decode(s)
    local ok, v = pcall(decode_value, s, 1)
    if ok then return v end
    return nil, v
end

return M
