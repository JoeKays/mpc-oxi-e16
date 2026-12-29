-- test_files.lua -- the files of live-library.lua against a real Lua 5.4. Run by tools/live-library/test.sh: lua5.4 test_files.lua <live-library.so> <folder>
local so, dir = arg[1], arg[2]
local M = dofile((arg[0]:gsub("tests/test_files.lua$", "live-library.lua")))
M.PATHS = { so }
assert(M.read(dir .. "/a") == nil and select("#", M.read(dir .. "/a")) == 1, "nothing before open")
assert(M.open())
local function same(a, b, what) if a ~= b then error((what or "") .. ": got " .. tostring(a) .. ", expected " .. tostring(b), 2) end end
same(select(2, M.read(dir .. "/a")), "none")
for _, n in ipairs({ 0, 1, 40, 41, 127, 128, 129, 32000, 65536 }) do
  local t = {}
  for i = 1, n do t[i] = string.char((i * 7 + i // 251) % 256) end
  t = table.concat(t)
  same(M.write(dir .. "/a", t), true, "write " .. n)
  local h = 2166136261
  for i = 1, n do h = ((h ~ t:byte(i)) * 16777619) & 0xFFFFFFFF end
  local s, sig = M.read(dir .. "/a")
  same(s, t, "read " .. n); same(sig, n .. ":" .. h, "signature")
  local again, now = M.read(dir .. "/a", sig)
  same(again, nil); same(now, sig)
end
same(M.write(dir .. "/a", ("x"):rep(65537)), false, "too big to write"); same(#M.read(dir .. "/a"), 65536, "the old one stays")
local f = io.open(dir .. "/a", "ab"); f:write("x"); f:close()
same(select(2, M.read(dir .. "/a")), "big")
same(M.exists(dir .. "/a.new"), false, "no leftovers")
same(M.write(dir .. "/x/y/b", "b"), false, "no folder"); same(M.write(dir .. "/x/y/b", "b", true), true, "with its folder"); same(M.read(dir .. "/x/y/b"), "b")
same(M.exists(dir .. "/x/y/b"), true); same(M.remove(dir .. "/x/y/b"), true); same(M.exists(dir .. "/x/y/b"), false); same(M.remove(dir .. "/x/y/b"), false)
same(M.start("/bin/sh", "-c", 'echo "$1$LD_PRELOAD" > ' .. dir .. "/c; exit 3", "sh", "two words"), 3); same(M.read(dir .. "/c"), "two words\n")
same(M.start(dir .. "/nothing"), 1002); same(M.start("/bin/sh", "-c", "kill -9 $$"), 2009)
local g = package.loadlib(so, "live_library_file")
same(select("#", g(1, dir .. "/a", "", 0)), 0, "too few"); same(select("#", g(1, 5, "", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), 0, "no path")
same(select("#", g(9, dir, "", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), 0, "no such op"); same(M.exists(dir .. "/c\0d"), false, "a zero in the name")
print("livelib files: ok")
