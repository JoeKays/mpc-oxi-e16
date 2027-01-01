-- test_mapping.lua -- src/mapping.lua against the vectors web/core.js of mpc-live-web-e16 produced.
-- Run from the repo root: lua5.4 tests/test_mapping.lua   (new vectors: node tests/test_web_core.js --write)
local function slurp(p) local f = assert(io.open(p, "rb")); local s = f:read("a"); f:close(); return s end
local J = dofile("modular_track_name_matching/qjson.lua")
local M = dofile("src/mapping.lua")
local V = J.decode(slurp("tests/mapping_vectors.json"))
local pass, bad = 0, 0
local function eq(a, b, what)
  if a == b then pass = pass + 1 else bad = bad + 1; print(("FAIL %s: got %s, want %s"):format(what, tostring(a), tostring(b))) end
end

local function same(a, b, at)                              -- both ways, so nothing is missing on either side
  if type(a) ~= "table" or type(b) ~= "table" then eq(a, b, at) return end
  for k in pairs(a) do same(a[k], b[k], at .. "." .. tostring(k)) end
  for k in pairs(b) do if a[k] == nil then eq(nil, b[k], at .. "." .. tostring(k)) end end
end
same(M.default(), J.decode(slurp("templates/default.json")), "default")

for _, case in ipairs(V.cases) do
  local page = V.map.pages[math.tointeger(case.page)]
  local slots, sends = M.slots(V.map, page), {}
  for _, e in ipairs(case.cycles) do M.cycle(page, slots[math.tointeger(e)], sends) end
  eq(M.title(page, sends), case.title, page.id .. " title")
  for _, w in ipairs(case.slots) do
    local e = math.tointeger(w.e16)
    local r, at = slots[e], page.id .. " encoder " .. e .. " "
    for _, k in ipairs({ "display", "valueLed", "meter", "color", "sendGroup", "fallback" }) do eq(r[k], w[k], at .. k) end
    eq(r.press.action, w.press, at .. "press")
    eq(r.hold.action, w.hold, at .. "hold")
    eq(M.param(page, r, sends), w.param, at .. "param")
    eq(M.label(r, w.name, M.sendOf(page, r, sends)), w.label, at .. "label")
  end
end
for i, t in ipairs(V.titles) do
  local tb = M.titleBar(V.map, { titleBar = t.bar })
  local tag = M.recTag(tb, t.stems, t.master)
  eq(M.titleLine(tb, M.titleValue(tb, 24 - (#tag > 0 and #tag + 1 or 0), t.v), tag), t.value, "title value " .. i)
  eq(M.titleLine(tb, t.v.title, tag), t.plain, "title " .. i)
  eq(tb.align .. tb.mixer .. tb.qlink .. math.tointeger(tb.seconds), t.rest, "title bar " .. i)
end
for _, t in ipairs(V.shorts) do
  eq(M.short(t.name, math.tointeger(t.room), M.abbr({ names = t.names })), t.short, "short " .. t.name .. " in " .. t.room)
end
for _, t in ipairs(V.recs) do
  eq(M.recLabel(t.source, M.abbr({ names = t.names })), t.label, "rec label " .. t.source.type .. t.source.index)
end
for _, t in ipairs(V.pshorts) do eq(M.paramShort({ params = t.params }, t.key), t.short, "param " .. t.key) end
for _, t in ipairs(V.colors) do eq(M.color(t.map, t, t.param) or 1, math.tointeger(t.rgb), "color " .. t.color .. " " .. t.param) end
print(pass .. " passed, " .. bad .. " failed")
os.exit(bad == 0 and pass > 0)
