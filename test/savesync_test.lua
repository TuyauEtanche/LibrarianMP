-- Unit test for savesync.lua: round-trips a save through chunks, base64 and checksums.
-- Usage: luatex --luaonly test/savesync_test.lua <Scripts dir> [file]
local dir, file = arg[1], arg[2]
package.path = dir .. "/?.lua;" .. package.path
local ss = require("savesync")
local data
if file then local f = io.open(file, "rb"); data = f:read("a"); f:close() end
if not data then
    local t = {}
    for i = 1, 300000 do t[i] = string.char((i * 7919 + (i >> 3)) % 256) end
    data = table.concat(t)
end
for _, s in ipairs({ "", "a", "ab", "abc", "abcd", "\0\255\128" }) do
    assert(ss.b64dec(ss.b64enc(s)) == s, "b64 " .. s)
end
assert(ss.b64enc("Man") == "TWFu" and ss.b64enc("Ma") == "TWE=")
local slot = { { name = "GameData.sav", data = data }, { name = "SlotData.sav", data = data:sub(1, 2139) } }
local t0 = os.clock()
ss.queue(5, slot)
local msgs = {}
while ss.sending() do ss.tick(function(m) msgs[#msgs + 1] = m end) end
local maxlen = 0
for _, m in ipairs(msgs) do maxlen = math.max(maxlen, #m.d) end
assert(maxlen < 60000, "chunk too big " .. maxlen)
-- Deliver out of order and with a duplicate.
msgs[#msgs + 1] = msgs[2]
msgs[1], msgs[3] = msgs[3], msgs[1]
local done, files
for _, m in ipairs(msgs) do
    local d, f = ss.receive(m)
    if d ~= nil then done, files = d, f end
end
assert(done == true, "not done: " .. tostring(files))
assert(files[1].data == data and files[2].data == data:sub(1, 2139), "data differs")
-- A damaged chunk is caught.
ss.queue(5, slot); msgs = {}
while ss.sending() do ss.tick(function(m) msgs[#msgs + 1] = m end) end
msgs[2].d = ss.b64enc(("x"):rep(ss.CHUNK))
done = nil
for _, m in ipairs(msgs) do local d, f = ss.receive(m); if d ~= nil then done, files = d, f end end
assert(done == false, "damage not caught")
print(("savesync: OK (%d bytes, %d chunks, %.2f s)"):format(#data, #msgs, os.clock() - t0))
