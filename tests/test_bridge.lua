-- test_bridge.lua -- oxie16_read of tools/oxie16bridge.c against a real Lua 5.4:
--   gcc -shared -fPIC -O2 -o /tmp/bridge.so tools/oxie16bridge.c && lua5.4 tests/test_bridge.lua /tmp/bridge.so
local fn = assert(package.loadlib(arg[1], "oxie16_read"))
local PATH, MARK = os.tmpname(), 987654321
local function call(path, off) return { fn(path, off, MARK, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) } end
local function slurp(path)
  local r = call(path, 0)
  assert(r[1] == path and r[3] and r[3] ~= MARK, "refused")
  if r[2] < 0 then return nil end
  local size, hash, t = r[2], r[3], {}
  for off = 0, size - 1, 128 do
    if off > 0 then r = call(path, off) end
    assert(r[3] == hash)
    t[#t + 1] = string.pack("<" .. ("i8"):rep(16), table.unpack(r, 4, 19))
  end
  return table.concat(t):sub(1, size), hash
end
local function put(s) local f = assert(io.open(PATH, "wb")); f:write(s); f:close() end
local all = {}
for i = 0, 255 do all[#all + 1] = string.char(i) end
all = table.concat(all)
for _, s in ipairs({ "", "x", ("a"):rep(127), ("b"):rep(128), all, all:rep(100) .. "end", ("z"):rep(65536) }) do
  put(s)
  for _ = 1, 3 do assert(slurp(PATH) == s, "content, " .. #s .. " bytes") end
end
put(("z"):rep(65537)); assert(slurp(PATH) == nil, "too big")
put("one"); local _, h1 = slurp(PATH); put("two"); local _, h2 = slurp(PATH); assert(h1 ~= h2, "hash follows the content")
os.remove(PATH); assert(slurp(PATH) == nil, "missing file")
local function no(r) return r[3] == nil or r[3] == MARK end   -- stock Lua returns nothing, the device the untouched arguments
assert(no(call(42, 0)) and no(call(PATH, -1)), "bad arguments are refused")
assert(no({ fn(PATH, 0, MARK) }), "wrong number of arguments is refused")
for i = 1, 20000 do call(PATH, 0) end; collectgarbage()
print("bridge ok")
