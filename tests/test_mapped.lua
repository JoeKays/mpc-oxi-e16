-- test_mapped.lua -- mapped pages end to end: the real src/OXIE16.lua and the real script/e16mixer.lua talk to
-- each other over a wire that behaves like the device (delay, the launcher's 128-message queue, 16 messages per
-- pass, optional loss). Every text the E16 ever draws is recorded: a guess in another format, half a label or a
-- label of the page before must never appear, not even for one tick.
-- Run from the repo root: lua5.4 tests/test_mapped.lua
local H = dofile("tests/harness.lua")
local MM = (assert(loadfile("tests/mock_mpc.lua")))(H)
local ME = (assert(loadfile("tests/mock_e16.lua")))(H)
local J = dofile("modular_track_name_matching/qjson.lua")
local FLIP = { 13, 14, 15, 16, 9, 10, 11, 12, 5, 6, 7, 8, 1, 2, 3, 4 }

local function slot(e16, typ, index, param, more)
  local s = { e16 = e16, source = { type = typ, index = index }, turn = { param = param } }
  for k, v in pairs(more or {}) do s[k] = v end
  return s
end
local function row(first, typ, start, param, more, n)
  local t = {}
  for i = 0, (n or 4) - 1 do t[#t + 1] = slot(first + i, typ, start + i, param, more) end
  return t
end
local function join(...)
  local t = {}
  for _, l in ipairs({ ... }) do for _, s in ipairs(l) do t[#t + 1] = s end end
  return t
end
local MUTE, MINMAX, NEXT = { action = "toggleMute" }, { action = "toggleMinMax" }, { action = "cycleSend" }
local function map(more)
  local m = { format = "oxie16-mapping", version = 1, meta = { name = "Test" }, titleBar = { mixer = "turning", seconds = 1 }, pages = {
    { id = "p1", e16page = 13, title = "VOLUME 1-16", slots = row(0, "track", 1, "volume", { press = MUTE, hold = { action = "toggleSolo" } }, 16),
      fallback = { type = "qlink", mode = "project2" } },
    { id = "p2", e16page = 9, title = "PAN 1-16", slots = row(0, "track", 1, "pan", { press = { action = "setValue", value = 0.5 }, label = "{name}{param}" }, 16) },
    { id = "p3", e16page = 5, title = "SEND {send}", sends = { 1, 3 }, slots = row(0, "track", 1, "activeSend", { press = NEXT, hold = MINMAX, label = "{name}S{send}", color = "param" }, 16) },
    { id = "p4", e16page = 6, title = "MIX", titleBar = { mixer = "stay", format = "{short_name} {short_param} {value}", align = "center", recMaster = "REC", recPlace = "after" }, slots = join(
      row(0, "track", 1, "volume", { press = MUTE, hold = { action = "gotoPage", page = "p2" } }), row(4, "track", 1, "send2", { press = MINMAX, label = "{name}S{send}" }),
      row(8, "submix", 1, "volume"), row(12, "output", 5, "volume", { hold = { action = "recMaster" } }, 3)) },
  } }
  for k, v in pairs(more or {}) do m[k] = v end
  return m
end

-- ---------------------------------------------------------------- the pair
local function pair(cfg)
  cfg = cfg or {}
  local tracks = {}
  for i = 1, cfg.ntracks or 16 do tracks[i] = MM.track("Track " .. i, 0.5, 0x4080C0); tracks[i].Solo = { value = false } end
  local m = MM.new({ tracks = tracks, ntracks = cfg.ntracks or 16, qlinks = cfg.qlinks, default = cfg.default })
  if cfg.lib then m.env.package = { loadlib = cfg.lib } end
  m.loadscript("src/OXIE16.lua")
  local e = ME.new({ page = 1 })
  local w = { m = m, e = e, texts = {}, titles = {}, t = 0, dropped = 0, qmax = 0, maxtick = 0, down = {}, up = {}, queue = {} }
  local S = m.env.OXIE16
  w.S = S
  local up, ti = e.env.slots.update, e.env.page.setTitle
  e.env.slots.update = function(i, s) w.texts[#w.texts + 1] = { t = w.t, cell = i, s = s }; return up(i, s) end
  e.env.page.setTitle = function(s) w.titles[#w.titles + 1] = { t = w.t, s = s }; return ti(s) end
  e.loadscript("script/e16mixer.lua")
  m.onload()
  local out, back, delay, seed = 0, 0, cfg.delay or 1, 7
  local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
  local function collect()                                  -- what each side sent since the last look goes on the wire
    if #m.out - out > w.maxtick then w.maxtick = #m.out - out end
    for i = out + 1, #m.out do if rnd() >= (w.loss or 0) then w.down[#w.down + 1] = { at = w.t + delay, c = m.out[i] } end end
    out = #m.out
    for i = back + 1, #e.sendccs do w.up[#w.up + 1] = { at = w.t + delay, c = e.sendccs[i] } end
    back = #e.sendccs
  end
  function w.ticks(n)
    for _ = 1, n do
      w.t = w.t + 1
      while w.down[1] and w.down[1].at <= w.t do            -- the launcher's queue: full = lost
        local c = table.remove(w.down, 1).c
        if #w.queue >= (cfg.queue or 128) then w.dropped = w.dropped + 1 else w.queue[#w.queue + 1] = c end
      end
      if #w.queue > w.qmax then w.qmax = #w.queue end
      for _ = 1, 5 * 16 do                                  -- five passes per 20 ms
        local c = table.remove(w.queue, 1)
        if not c then break end
        e.oncc(c.ch, c.num, c.val)
      end
      e.env.system.update()
      collect()
      while w.up[1] and w.up[1].at <= w.t do
        local c = table.remove(w.up, 1).c
        if c.cc == 11 and m.bound[c.ch] ~= nil then m.qlinks[m.bound[c.ch]].nat(c.val < 64 and c.val or c.val - 128) end
        m.cc(c.ch, c.cc, c.val)
        collect()
      end
      if not m.stopped then S.HandleTimer() end
      collect()
    end
  end
  function w.load(mp) local a, b = S.mp.parse(require_json(mp)); assert(a, b); S.mp.apply(a, b); collect() end
  function w.page(p) e.showpage(p); collect() end
  function w.turn(k, d) e.turn(FLIP[k + 1], d); collect() end
  function w.push(k, ticks) e.press(16 + FLIP[k + 1]); collect(); w.ticks(ticks or 2); e.release(16 + FLIP[k + 1]); collect() end
  function w.cell(k) return e.slots[FLIP[k + 1]] end
  function w.title() return e.title() end
  function w.mark() w.texts, w.titles = {}, {} end
  function w.errors() for _, l in ipairs(m.logs) do if l:find("%f[%a][eE]rror") then return l end end for _, l in ipairs(e.logs) do if l:find("%f[%a][eE]rror") then return l end end end
  e.oninit(); collect()
  return w
end
function require_json(v)                                    -- a small encoder, so the text really passes the decoder
  if type(v) == "table" then
    local t = {}
    if #v > 0 or next(v) == nil then for _, x in ipairs(v) do t[#t + 1] = require_json(x) end return "[" .. table.concat(t, ",") .. "]" end
    for k, x in pairs(v) do t[#t + 1] = string.format("%q:%s", k, require_json(x)) end
    return "{" .. table.concat(t, ",") .. "}"
  end
  return type(v) == "string" and '"' .. v .. '"' or tostring(v)
end
local function ready(cfg, mp)
  local w = pair(cfg)
  w.load(mp or map()); w.ticks(80)
  return w
end

local DB = function(s) return s == "-inf" or s:match("^[+-]%d%.%d$") or s:match("^[+-]%d%d+$") end
local PCT = function(s) return s:match("^%d+%%$") end
local PAN = function(s) return s == "C" or s:match("^[LR]%d+$") end
-- every text in the log must be empty, one of `names` for that cell, or a value in the cell's own format
local function only(w, names, isvalue)
  for _, x in ipairs(w.texts) do
    local k = FLIP[x.cell] - 1
    local s = x.s:gsub("%s+$", "")
    local ok = s == "" or isvalue and isvalue(s)
    for _, n in ipairs(names(k)) do ok = ok or s == n end
    if not ok then error(("tick %d, encoder %d showed [%s]"):format(x.t, k + 1, x.s), 2) end
  end
end
local function titles(w, ok)
  for _, x in ipairs(w.titles) do if not ok(x.s) then error(("tick %d, the title showed [%s]"):format(x.t, x.s), 2) end end
end

-- ---------------------------------------------------------------- tests
H.test("page changes: nothing of the page before, no half labels, no guesses", function()
  local w = ready()
  H.eq(w.title(), "VOLUME 1-16", "title"); H.eq(w.cell(11), "TR12", "label")
  for _, p in ipairs({ { 9, "PAN 1-16", function(k) return { ("TR" .. (k + 1) .. "P"):gsub("^TR(%d%d)", "T%1") .. "" } end }, { 5, "SEND 1", function(k) return { (k < 9 and "T" or "") .. (k + 1) .. "S1" } end },
    { 13, "VOLUME 1-16", function(k) return { "TR" .. (k + 1) } end } }) do
    w.mark(); w.page(p[1]); w.ticks(12)
    only(w, p[3]); titles(w, function(s) return s == "" or s == p[2] end)
    H.eq(w.title(), p[2], "title of page " .. p[1]); H.eq(w.cell(15):gsub("%s+$", ""), p[3](15)[1], "the last cell has arrived too")
  end
  H.eq(w.dropped, 0, "nothing overflowed"); H.eq(w.maxtick <= 80, true, "small portions, " .. w.maxtick); H.eq(w.errors(), nil, "no errors")
end)

H.test("turning: cell and title show the same number in the same format from the first line on", function()
  local w = ready({ delay = 3 })
  w.mark()
  for _ = 1, 30 do w.turn(2, 1); w.ticks(1) end
  only(w, function(k) return { "TR" .. (k + 1) } end, DB)
  titles(w, function(s) return s == "VOLUME 1-16" or s:match("^Track 3 Volume (.+) dB$") and DB(s:match("^Track 3 Volume (.+) dB$")) end)
  w.ticks(2)
  H.eq(w.title(), "Track 3 Volume " .. w.cell(2) .. " dB", "the same number")
  H.almost(w.m.tracks[2].Volume.value, math.min(16383, 8192 + 30 * 455) / 16383, "and it is the MPC's")
  w.ticks(60); H.eq(w.title(), "VOLUME 1-16", "after a second the page title is back"); H.eq(w.cell(2), "TR3 ", "and the name")
  w.mark(); w.turn(2, -1); w.ticks(2)
  H.eq(w.title():match("^Track 3 Volume"), "Track 3 Volume", "the line comes back at once, without waiting for the MPC")
  w.mark(); w.turn(5, -1); w.ticks(12)
  titles(w, function(s) return s:match("^Track [36] Volume .+ dB$") end)
  H.eq(w.title():match("^Track 6"), "Track 6", "from one channel to the next without a gap"); H.eq(w.errors(), nil, "no errors")
end)

H.test("a fast spin over many encoders keeps the queue small", function()
  local w = ready({ delay = 2 })
  w.mark()
  for i = 1, 100 do for k = 0, 15 do w.turn(k, i % 20 < 10 and 1 or -1) end w.ticks(1) end
  only(w, function(k) return { "TR" .. (k + 1) } end, DB); H.eq(w.dropped, 0, "nothing lost"); H.eq(w.errors(), nil, "no errors")
end)

H.test("switching the send: no old value, no turn landing on the wrong send", function()
  local w = ready({ delay = 3 })
  for i = 0, 15 do w.m.tracks[i].Send1.value, w.m.tracks[i].Send3.value = 0.25, 0.75 end
  w.page(5); w.ticks(20)
  for _ = 1, 5 do w.turn(0, 1); w.ticks(1) end
  local before = w.m.tracks[0].Send3.value
  w.mark(); w.e.press(16 + FLIP[1]); w.e.release(16 + FLIP[1]); w.turn(1, 1); w.ticks(1); w.turn(1, 1); w.ticks(30)
  H.eq(w.cell(0):gsub("%s", ""), "T1S3", "label"); H.eq(w.title(), "SEND 3", "title")
  H.almost(w.m.tracks[0].Send3.value, before, "send 3 of track 1 untouched"); H.almost(w.m.tracks[1].Send3.value, 0.75, "and of track 2, whose turns crossed the switch")
  only(w, function(k) local n = (k < 9 and "T" or "") .. (k + 1) .. "S"; return { n .. 1, n .. 3 } end, PCT)
  w.push(1, 30); w.ticks(5); H.almost(w.m.tracks[1].Send3.value, 0, "hold: 0%"); w.push(1, 30); w.ticks(5); H.almost(w.m.tracks[1].Send3.value, 1, "hold: 100%")
  H.eq(w.cell(0):gsub("%s", ""), "T1S3", "a hold is not a press"); H.eq(w.errors(), nil, "no errors")
end)

H.test("mute, solo, pan centre, open page, recording", function()
  local w = ready()
  w.push(0); w.ticks(4); H.eq(w.cell(0), "MUTE", "mute"); H.eq(w.title(), "Track 1 Mute on", "title"); H.eq(w.m.tracks[0].Mute.value, true, "on the MPC")
  w.push(0); w.ticks(4); H.eq(w.cell(0), "TR1 ", "unmute")
  w.m.tracks[1].Mute.value = true; w.ticks(30); H.eq(w.cell(1), "MUTE", "muted on the MPC itself")
  w.push(2, 30); w.ticks(4); H.eq(w.cell(2), "SOLO", "solo"); H.eq(w.m.tracks[2].Solo.value, true, "on the MPC")
  w.page(9); w.ticks(10); w.turn(3, 9); w.ticks(3); w.mark(); w.push(3); w.ticks(4)
  H.almost(w.m.tracks[3].Pan.value, 0.5, "centre", 1e-3); H.eq(w.title(), "Track 4 Pan C", "title"); only(w, function(k) return { "T" .. (k + 1) .. "P", "TR" .. (k + 1) .. "P" } end, PAN)
  w.page(6); w.ticks(10); H.eq(w.e.titleAlign, "center", "own alignment"); H.eq(w.cell(14), "O13 ", "output label"); H.eq(w.cell(15), "", "a free encoder is dark"); H.eq(#w.e.lit(FLIP[16]), 0, "its ring too")
  w.S.rec.active = true; w.S.mp.rec(); w.ticks(30); H.eq(w.title(), "MIX REC", "recording mark"); H.eq(w.cell(12), "RO9 ", "recording cell")
  w.turn(4, 1); w.ticks(10); H.eq(w.title():match("^TR1 Snd2 %d+%% REC$") ~= nil, true, "mark behind the value: " .. w.title())
  w.push(0, 30); w.ticks(12); H.eq(w.e.pg, 9, "hold opens the pan page"); H.eq(w.title(), "M PAN 1-16", "with its own mark"); H.eq(w.e.titleAlign, "left", "and alignment")
  H.eq(w.errors(), nil, "no errors")
end)

H.test("free encoders show the Q-Links, with the MPC's own text only", function()
  local ql = {}
  for i = 14, 15 do
    ql[i] = MM.qlink({ name = i == 14 and "Reverb Mix" or "Delay Time", text = "50 %", pos = 64, natext = function(q, o) q.ValueString.value = math.floor(o.pos) .. (i == 14 and " %" or " ms") end })
  end
  local w = pair({ ntracks = 14, qlinks = ql, delay = 2 }); w.load(map()); w.ticks(560)
  H.eq(w.cell(13), "TR14", "tracks stay"); H.eq(w.cell(14), "Reve", "Q-Link label")
  w.mark(); for _ = 1, 12 do w.turn(14, 1); w.ticks(2) end w.ticks(8)
  only(w, function(k) return k == 14 and { "Reve" } or k == 15 and { "Dela" } or { "TR" .. (k + 1) } end, function(s) return s:match("^%d+$") end)
  titles(w, function(s) return s == "VOLUME 1-16" or s:match("^Reverb Mix %d+ %%$") end)
  H.eq(w.title(), "Reverb Mix " .. w.m.qlinks[14].ValueString.value, "title")
  w.mark(); w.page(9); w.ticks(20); only(w, function(k) return { "T" .. (k + 1) .. "P", "TR" .. (k + 1) .. "P" } end); H.eq(w.m.boundat(14), nil, "unbound after leaving")
  w.page(13); w.ticks(60); w.m.tracks[14] = MM.track("New", 0.5, 0xFF0000); w.ticks(40); H.eq(w.cell(14), "New ", "a new track takes its encoder"); H.eq(w.m.boundat(14), nil, "and its turns")
  w.mark(); w.turn(14, 2); w.ticks(6); H.almost(w.m.tracks[14].Volume.value, (8192 + 910) / 16383, "it drives the track", 1e-3); H.eq(w.errors(), nil, "no errors")
end)

H.test("built-in pages next to mapped ones, and a mapping that comes and goes", function()
  local w = pair(); w.ticks(60)
  H.eq(w.title() == "VOLUME 1-16", true, "no file: the built-in page"); H.eq(w.m.count(16) + w.m.count(20) + w.m.count(24), 0, "and not one new message")
  w.load(map()); w.ticks(20); H.eq(w.title(), "VOLUME 1-16", "loaded: the page changes by itself")
  w.page(10); w.ticks(40); H.eq(w.title() == "PAN MASTER", true, "a page the file does not name"); H.eq(w.cell(0), "S1  ", "with its content"); H.eq(w.e.titleAlign, "left", "alignment")
  w.page(16); w.ticks(40); w.mark(); w.page(5); w.ticks(12); H.eq(w.title(), "SEND 1", "from a Q page to a mapped one")
  w.page(13); w.ticks(20); w.S.mp.apply(nil, {}); w.ticks(60); H.eq(w.title() == "VOLUME 1-16", true, "file gone: built-in again"); H.eq(w.cell(0), "T1  ", "with its labels")
  w.load(map()); w.ticks(20); w.page(13); w.ticks(20); H.eq(w.cell(0), "TR1 ", "choosing the same page again redraws it"); H.eq(w.errors(), nil, "no errors")
end)

H.test("an E16 that restarts and a wire that loses 5 % of everything still never show rubbish", function()
  local w = ready({ delay = 2 })
  w.loss = 0.05; w.mark()
  for r = 1, 12 do
    w.page(({ 9, 5, 13 })[r % 3 + 1])
    for i = 1, 40 do w.turn(i % 16, 1); w.ticks(2) end
    if r % 4 == 0 then w.push(r) end
  end
  only(w, function(k) local n = k + 1; local s = (n < 10 and "T" or "") .. n .. "S"; return { "TR" .. n, n < 10 and "TR" .. n .. "P" or "T" .. n .. "P", s .. 1, s .. 3, "MUTE" } end, function(s) return DB(s) or PCT(s) or PAN(s) end)
  titles(w, function(s) return s == "" or s == "VOLUME 1-16" or s == "PAN 1-16" or s:match("^SEND [13]$") or s:match("^Track %d+ Volume [+-][%d.inf]+ dB$") or s:match("^Track %d+ Pan [CLR]%d*$") or s:match("^Track %d+ Send [13] %d+%%$") or s:match("^Track %d+ Mute o[nf]+$") end)
  w.loss = 0; w.page(13); w.ticks(200); for k = 0, 15 do local l = w.cell(k); H.eq(l == "MUTE" or l:gsub("%s", "") == "TR" .. (k + 1), true, "healed, " .. l) end
  H.eq(w.errors(), nil, "no errors")
end)

H.test("chosen Q-Links on chosen encoders, next to volumes and the hybrid filling", function()
  local ql, w = {}, nil
  local function rename(suffix) for i = 0, 15 do ql[i].TargetName.value = string.char(65 + i) .. suffix end end
  for i = 0, 15 do ql[i] = MM.qlink({ name = "-", text = i .. " %", pos = 64, natext = function(q, o) q.ValueString.value = math.floor(o.pos) .. " %" end }) end
  rename("old")
  local modes, due = {}, nil
  local function lib(_, sym)
    return MM.lib({ write = function(_, t) local line = t:match("%d+ ([^\n]*)\n$"); modes[#modes + 1] = line; due = { at = w.t + 18, s = line:match("4$") and "one" or "two" } return true end })(_, sym)
  end
  w = pair({ ntracks = 12, qlinks = ql, lib = lib, delay = 2 })
  local function run(n) for _ = 1, n do if due and w.t >= due.at then rename(due.s); due = nil end w.ticks(1) end end
  local four = {}
  for i = 0, 3 do four[#four + 1] = { e16 = 8 + i, source = { type = "qlink", index = 5 + i } } end
  four[4].hold = { action = "gotoPage", page = "b" }
  four[3].hold = { action = "newTrack", kind = "Audio" }
  local all = {}
  for i = 0, 15 do all[#all + 1] = { e16 = i, source = { type = "qlink", index = 16 - i } } end
  w.load({ format = "oxie16-mapping", version = 1, pages = {
    { id = "a", e16page = 13, title = "MIXED", qlinkMode = "project1", fallback = { type = "qlink", mode = "project1" }, titleBar = { mixer = "turning", seconds = 1 },
      slots = join(row(0, "track", 1, "volume", nil, 8), four, row(12, "track", 13, "volume", { hold = { action = "newTrack", kind = "Plugin" } }, 4)) },
    { id = "b", e16page = 9, title = "PROJECT 2", qlinkMode = "project2", slots = all } } })
  run(560)
  local function label(k) return (w.cell(k):gsub("%s", "")) end
  H.eq(label(7), "TR8", "a volume"); H.eq(label(8), "Eone", "Q-Link 5 on encoder 9"); H.eq(label(11), "Hone", "Q-Link 8 on encoder 12")
  H.eq(label(12), "Mone", "a missing track is filled with the Q-Link of the same place"); H.eq(label(15), "Pone", "up to the last one")
  H.eq(w.m.boundat(8), 4, "the turn goes to Q-Link 5"); H.eq(w.m.boundat(13), 13, "the filling to its own"); H.eq(w.m.boundat(0), nil, "a volume is not bound")
  w.turn(8, 3); run(12); H.eq(w.title(), "Eone " .. ql[4].ValueString.value, "title"); H.ne(ql[4].ValueString.value, "4 %", "Q-Link 5 moved"); H.eq(ql[8].ValueString.value, "8 %", "Q-Link 9 did not")
  w.m.tracks[12] = MM.track("Track 13", 0.5, 0xFF0000); run(80); H.eq(label(12), "TR13", "a new track takes its filled encoder back"); H.eq(label(8), "Eone", "a chosen Q-Link stays")
  local made = {}; w.S.newTrack = function(k) made[#made + 1] = k end
  w.push(10, 30); run(40); w.push(14, 30); run(40); H.eq(table.concat(made, " "), "Audio Plugin", "a new track, from a Q-Link and from an empty place")
  w.mark(); w.push(11, 30); run(70)
  H.eq(w.e.pg, 9, "hold opens a page"); H.eq(modes[#modes], "qlink mode 12", "its mode"); H.eq(label(0), "Ptwo", "Q-Link 16 on encoder 1"); H.eq(label(15), "Atwo", "Q-Link 1 on encoder 16"); H.eq(w.m.boundat(3), 12, "bound to Q-Link 13")
  only(w, function(k) return { string.char(65 + 15 - k) .. "two" } end, function(s) return w.t > 0 and s:match("^%d+$") or s:match("^%u%l+$") and s:match("one$") or s:match("^TR%d+$") end)
  w.mark(); w.page(13); run(70); only(w, function(k) return k < 8 and { "TR" .. (k + 1) } or k < 12 and { string.char(65 + k - 4) .. "one" } or { string.char(65 + k) .. "one", "TR13" } end)
  w.mark(); w.page(9); run(70); only(w, function(k) return { string.char(65 + 15 - k) .. "two" } end)
  w.page(16); run(80); H.eq(w.m.boundat(3), 3, "a built-in Q page is not rearranged"); H.eq(w.errors(), nil, "no errors")
end)

H.test("the live view for the editor shows what the E16 shows", function()
  local ql, watched, pic, n, started, page = {}, false, nil, 0, 0, nil
  for i = 0, 15 do ql[i] = MM.qlink({ name = i < 12 and "Param \"" .. string.char(65 + i) .. "\\" or "", text = i .. " %", pos = i * 8, natext = function(q, o) q.ValueString.value = math.floor(o.pos) .. " %" end }) end
  local function lib(_, sym)
    page = page or MM.page(function(t) n = n + 1; pic = J.decode(t) end, nil, { watched = function() return watched end, start = function() started = started + 1 return 0 end })
    return page(_, sym)
  end
  local w = pair({ ntracks = 12, qlinks = ql, lib = lib })
  local mp = map(); mp.pages[#mp.pages + 1] = { id = "q", e16page = 2, title = "Q", qlinkMode = "track", slots = { { e16 = 4, source = { type = "qlink", index = 9 } }, slot(5, "track", 2, "volume") } }
  w.load(mp); w.ticks(300)
  H.eq(started, 1, "the server is started once"); H.eq(n, 0, "nobody looks: nothing is made")
  watched = true; w.ticks(60)
  H.eq(pic.ms, "none", "no file yet"); w.S.mp.sig, w.S.mp.bad = "9:1", "why"; w.ticks(6); H.eq(pic.ms .. pic.mb, "9:1why", "the file in use"); w.S.mp.sig, w.S.mp.bad = nil, nil
  local seen = {}
  local function same(what)
    H.eq(pic.page, w.e.pg, what .. ": page"); H.eq(pic.on, true, what .. ": connected")
    for k = 0, 15 do
      local c, e = pic.cells[k + 1], w.cell(k) or ""
      seen[c.k] = true
      if not c.m and not (c.k == "q" and w.e.pg == 0) then H.eq((c.l or ""):gsub("%s+$", ""), (e:gsub("%s+$", "")), what .. ": encoder " .. k + 1) end
    end
    if pic.map then
      local t = pic.t
      if pic.tk then local x = w.cell(pic.tk); t = t:gsub("\1", function() return (x:gsub("%s+$", "")) end) end
      H.eq(t, w.title(), what .. ": title")
    end
  end
  for _, p in ipairs({ 13, 9, 5, 6, 2, 14, 10, 1, 16, 11, 13 }) do w.page(p); w.ticks(260); same("page " .. p) end
  H.eq(seen.ch and seen.q and seen.dark, true, "all kinds were there")
  w.page(6); w.ticks(100); w.page(14); w.ticks(60); same("built-in after mapped, a second later")
  H.eq(pic.q[1][1], "Param \"A\\", "the full Q-Link name"); H.eq(pic.q[3][2], "2 %", "its text"); H.eq(pic.q[13][1], "", "an unused one")
  w.page(2); w.ticks(100); H.eq(pic.cells[5].q, 9, "which Q-Link is on the encoder"); H.eq(pic.cells[1].k, "dark", "nothing there")
  w.page(13); w.ticks(100)
  w.turn(1, 4); w.ticks(12); H.eq(pic.cells[2].m, 1, "a turn is marked"); H.eq(pic.tk, 1, "the title follows it"); same("turning")
  w.ticks(80); H.eq(pic.cells[2].m, nil, "and over again"); same("after the turn")
  w.turn(14, 4); w.ticks(12); H.eq(pic.page, 13); w.ticks(100)
  w.push(2); w.ticks(80); H.eq(pic.cells[3].l, "MUTE", "mute"); same("muted")
  local a = n; w.ticks(500); H.eq(n - a <= 14, true, "an idle mixer costs one picture a second, not ten: " .. n - a)
  watched = false; w.ticks(30); a = n; w.ticks(200); H.eq(n, a, "nobody looks any more")
  H.eq(w.errors(), nil, "no errors")
end)

H.test("turning and pressing in the live view reaches the MPC and the E16", function()
  local ql, todo = {}, nil
  for i = 0, 15 do
    local pos = i * 8
    ql[i] = MM.qlink({ name = "Par " .. string.char(65 + i), text = "" })
    ql[i].ValueString = { value = tostring(pos) }
    ql[i].GetPosition = function() return pos end
    ql[i].Twist = function(d) assert(pos + d >= 0 and pos + d <= 127, "would wrap around"); pos = pos + d; ql[i].ValueString.value = string.format("%.0f", pos); ql[i].n = (ql[i].n or 0) + 1 return true end
  end
  local flag = MM.qlink({ name = "Sync", text = "Off" }); flag.GetPosition = function() return flag.ValueString.value == "On" and 127 or 0 end
  flag.Twist = function(d) flag.ValueString.value = d > 60 and "On" or d < -60 and "Off" or flag.ValueString.value return true end
  ql[9] = flag
  local pic
  local lib = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end)
  local w = pair({ ntracks = 12, qlinks = ql, lib = lib })
  w.load(map()); w.ticks(330)
  local function make(turns, fine, acts)
    local b = {}
    for k, n in pairs(turns or {}) do b[#b + 1] = "+t" .. k .. " " .. n end
    for k, n in pairs(fine or {}) do b[#b + 1] = "+f" .. k .. " " .. n end
    for _, a in ipairs(acts or {}) do b[#b + 1] = "!" .. a[1] .. " " .. a[2] end
    todo = table.concat(b, "\n") .. "\n"
  end
  local function e16(k) return w.e.env and w.S and w.m.value(k) end
  local v0 = w.m.tracks[2].Volume.value
  make({ [2] = 4 }); w.ticks(12)
  H.eq(math.abs(w.m.tracks[2].Volume.value - v0 - 4 * 455 / 16383) < 0.001, true, "volume of track 3")
  H.eq(w.title(), "Track 3 Volume " .. pic.t:match("(%S+) dB$"):gsub("\1", function() return w.title():match("(%S+) dB$") end) .. " dB", "the title on the E16")
  H.eq(e16(2), math.floor(w.m.tracks[2].Volume.value * 16383 + 0.5), "the ring on the E16"); H.eq(pic.cells[3].m, 1, "and the picture")
  make({ [2] = -127 }); w.ticks(12); H.eq(w.m.tracks[2].Volume.value, 0, "down to the end"); H.eq(e16(2), 0, "the ring too")
  make(nil, { [2] = 1 }); w.ticks(12); H.eq(e16(2), 56, "fine")
  make(nil, nil, { { "p", 4 } }); w.ticks(40); H.eq(w.m.tracks[4].Mute.value, true, "press mutes"); H.eq(w.cell(4), "MUTE", "on the E16")
  make(nil, nil, { { "h", 4 } }); w.ticks(40); H.eq(w.m.tracks[4].Solo.value, true, "hold solos")
  make({ [13] = 9 }); w.ticks(40); H.eq(ql[13].GetPosition() > 126.9, true, "a hybrid Q-Link, stopped at its end"); H.eq(w.title(), "Par N 127", "title")
  make({ [13] = 9 }); w.ticks(20); H.eq(ql[13].GetPosition() <= 127, true, "no wrap")
  make(nil, nil, { { "g", 9 } }); w.ticks(60); H.eq(w.e.pg, 9, "the E16 opens another page"); H.eq(pic.page, 9, "and reports it")
  make({ [0] = 3 }); w.ticks(12); H.eq(w.m.tracks[0].Pan.value > 0.55, true, "pan"); H.eq(e16(0), math.floor(w.m.tracks[0].Pan.value * 16383 + 0.5), "ring")
  make(nil, nil, { { "g", 11 } }); w.ticks(60); H.eq(w.e.pg, 11, "a built-in Q page")
  local n0 = ql[1].n or 0
  for _ = 1, 10 do make({ [1] = 1 }); w.ticks(1) end
  w.ticks(20); H.eq(math.floor(ql[1].GetPosition() + 0.5), math.floor(8 + 10 * 127 / 36 + 0.5), "ten detents, none lost"); H.eq(ql[1].n - n0 <= 5, true, "in few calls")
  make({ [9] = 2 }); w.ticks(20); H.eq(flag.ValueString.value, "On", "a switch turns on"); make({ [9] = 2 }); w.ticks(20); H.eq(flag.ValueString.value, "On", "and stays"); make({ [9] = -1 }); w.ticks(20); H.eq(flag.ValueString.value, "Off", "off")
  make(nil, nil, { { "g", 14 } }); w.ticks(60); local s0 = w.m.masters[0].Volume.value
  make({ [0] = 5 }); w.ticks(12); H.eq(w.m.masters[0].Volume.value > s0, true, "a built-in mixer page"); H.eq(e16(0), math.floor(w.m.masters[0].Volume.value * 16383 + 0.5), "ring")
  w.turn(0, 2); w.ticks(30); H.eq(e16(0) ~= nil, true); H.eq(w.errors(), nil, "no errors")
end)

H.test("the E16 shows the level of a track without the meter insert", function()
  local asked = 0
  local function lib(_, sym)
    if sym == "mpclib_call" then return function(cmd, page, b) if cmd == 0 then return 1, 2, 0, 0, 0 end
      if cmd == 11 and page < 0 then asked = asked + 1; return asked < 3 and -1 or 1, 0, 0, 0, 0 end
      if cmd == 11 then
        local a, c = 2166136261, 5381
        for i = 1, #"Track 3" do local x = ("Track 3"):byte(i); a, c = ((a ~ x) * 16777619) & 0xffffffff, (c * 33 + x) & 0xffffffff end
        return 1, 0, a, c, page == 0 and 1 or 0
      end
      if cmd == 29 then return 1, page == 0 and 10000 | 100000 << 20 | 1 << 48 or 0, b == 0 and 10000 | 100000 << 20 | 1 << 48 or 0, 0, 0 end
      return 0, 0, 0, 0, 0
    end end
    if sym == "oxie16_meter_read" then return function() local v = { 0x4F584D31, 0 } for i = 3, 242 do v[i] = 0 end return table.unpack(v, 1, 242) end end
  end
  local w = pair({ ntracks = 8, lib = lib }); w.ticks(60); w.page(13); w.ticks(500)
  H.eq(w.m.last(9, 2), 127, "track 3: the louder side, 0 dB, without the page and without an insert"); H.eq(w.m.last(9, 1) or 0, 0); H.eq(w.errors(), nil, "no errors")
  local n = asked; w.ticks(1500); H.eq(asked, n, "no search again and again")
end)

H.test("the mixer of the web page: all channels, with and without an E16", function()
  local pic, todo, sides
  local stem, busy, outs, armed = 0, 0, 0, {}
  local tpl, tpl2, ch
  local blocks = 0
  local opened, noWin, own = {}, nil, nil
  local wrote, deaf, sends, back, fxs, asked
  local routes, scans, waiting = {}, 0, 0                  -- { track name, output }
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end)
  local function lib(_, sym)
    if sym == "mpclib_call" then return function(cmd, page, x, h1, h2) if cmd == 0 then return 1, 2, 0, 0, 0 end
      if cmd >= 12 and cmd <= 14 then
        if page < 0 then return 1, 2, 24, 2, 0 end
        wrote = { page, x, h1, h2 }; if not deaf then routes[page + 1][cmd - 10] = x end
        return 1, x, 0, 0, 0
      end
      local function sums(s)
        local a, b = 2166136261, 5381
        for i = 1, #s do local c = s:byte(i); a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff end
        return a, b
      end
      if cmd == 16 then
        local to = sends and routes[page + 1] and sends[routes[page + 1][1]]
        if not to then return #routes, 0, 0, 0, 0 end
        if to == "" then return #routes, 1, 0, 0, 1 end
        local a, b = sums(to); return #routes, 2, a, b, 1
      end
      if cmd == 23 and noWin then return 0, 0, 0, 0, 0 end
      if cmd == 23 then local r = routes[page + 1]; local f = r and sums(r[1]) == h1 and fxs[r[1]]; if not f or not f[x + 1] then return -2, 0, 0, 0, 0 end opened[#opened + 1] = r[1] .. "/" .. x return 1, 1, 1, 1, 0 end
      if cmd == 22 then
        local r = routes[page + 1]
        if not (fxs and r and fxs[r[1]] and sums(r[1]) == h1 and select(2, sums(r[1])) == h2) then return 0, 0, 0, 0, 0 end
        asked = (asked or 0) + 1
        local f = fxs[r[1]][x + 1]
        local a, b, c, d = string.unpack("<i8i8i8i8", ((f and f[1] or "") .. ("\0"):rep(32)):sub(1, 32))
        return 4 | (f and 0x200 | (f[2] and 0x100 or 0) or 0), a, b, c, d
      end
      if cmd == 15 then
        wrote = { page, x, h1, h2 }
        if back then return -3, 0, 0, 0, 0 end
        local t = routes[x & 0xFFFF]
        assert(x == 0 or sums(t[1]) == x >> 16, "the target goes along"); assert(sums(routes[page + 1][1]) == h1)
        if not deaf then sends[routes[page + 1][1]] = t and t[1] or "" end
        return 1, 0, 0, 0, 0
      end
      if cmd == 29 and own then
        local v = {}
        for i, p in ipairs({ page, x, h1, h2 }) do local r = p >= 0 and routes[(p & 0xFFFF) + 1]; if p >> 16 & 1 == 1 and p >= 0 then own.quiet = true end; v[i] = r and own[r[1]] or 0 end
        return 1, v[1], v[2], v[3], v[4]
      end
      if cmd ~= 11 then return 0, 0, 0, 0, 0 end
      if page < 0 then
        if waiting == 0 then scans, waiting = scans + 1, 3 return -1, 0, 0, 0, 0 end
        waiting = waiting - 1
        return waiting > 0 and -1 or #routes, 0, 0, 0, 0
      end
      local r = routes[page + 1]
      if not r or not r[1] then return #routes, 0, 0, 0, 0 end
      local a, b = 2166136261, 5381
      for i = 1, #r[1] do local c = r[1]:byte(i); a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff end
      return #routes, r[2] | (r[3] and r[3] + 1 or 0) << 16 | (r[4] and r[4] + 1 or 0) << 24, a, b, 1
    end end
    if sym == "oxie16_meter_read" then return function()
      blocks = blocks + 1
      local v = { 0x4F584D31, 1, sides and 7 or 0, blocks, 1000000, sides and 4 or -1, sides or 0 }
      for i = 8, 242 do v[i] = (i - 3) % 5 == 3 and -1 or 0 end
      return table.unpack(v, 1, 242)
    end end
    if sym == "oxie16_rec" then return function(cmd) if cmd == 1 then outs = 1 elseif cmd == 2 then outs = 0 end return outs, 9, 0, 0, 0 end end
    if sym == "oxie16_meter_rec" then return function(cmd, a, b)
      if cmd == 3 then stem = b; armed[#armed + 1] = a elseif cmd == 1 then if stem == 9 then return 0, 0, 0, 0, 0, 8 end busy = 2 elseif cmd == 2 then busy = 0 end
      return busy, 1, 65, 0, 0, 0
    end end
    return page(_, sym)
  end
  for _, gone in ipairs({ false, true }) do
    sides = nil; routes, scans, waiting = { { "Track 1", 1 }, { "Track 2", 9 }, { "Track 7", 2 }, { "Track 7", 3 } }, 0, 0
    local w = pair({ ntracks = 20, lib = lib, default = true })
    local m, E = w.m, w.m.env.mpc
    for i = 0, 19 do m.tracks[i].RecArm = { value = false } end
    E.tracks.currentTrack = { Index = { value = 2 } }
    E.tracks.SetCurrentTrack = function(n)                 -- like the MPC: the name counts
      for i = 0, 20 do local t = m.tracks[i]; if t and t.Name.value == n then E.tracks.currentTrack.Index.value = i return end end
      error("no such track")
    end
    local auto, mon, went, held = {}, {}, nil, 0
    E.sequencer = E.sequencer or {}
    E.sequencer.IsPlaying = function() return went ~= nil and went ~= "Stop" end
    E.sequencer.RecordState, E.sequencer.OverdubState = { value = 0 }, { value = 0 }
    local saved, loaded
    m.tracks[2].Type = { value = "Plugin" }
    E.project = E.project or {}
    E.project.SaveTrack = function(n, p) assert(type(n) == "string" and type(p) == "string"); saved = n .. "|" .. p return true end
    local stuck, asks
    E.tracks.CreateTrack = function(kind)                  -- one argument, the kind; throws like the MPC
      if kind ~= "Plugin" then error("Failed to create Track") end
      local t = MM.track("Plugin 021", 0.5, 1, "Plugin"); t.SetName = function(n) t.Name.value = n end
      m.tracks[20] = t
    end
    E.project.LoadTrack = function(p, c, a)                -- like the MPC: replaces the current track, named after the file
      loaded = { p, c, a, E.tracks.currentTrack.Index.value }
      m.tracks[loaded[4]].Name.value = "track-template"
      if asks then E.engineMode.CurrentPopup.value = "Rename" end                   -- the name is taken: the MPC asks for another one
      return true
    end
    tpl = function(go)
      local function run(n, ...) go(8, ...); for _ = 1, n // 40 do go(40) end end   -- the page keeps asking
      local cur, select = E.tracks.currentTrack.Index, E.tracks.SetCurrentTrack
      run(8, { 14, 0, 7 }); H.eq(saved, "Track 3|/nvme/MPC Documents/Devices/OXIE16/track-template.xtp", "the selected track, the ending says its kind"); H.eq(pic.mix.say[2], "Plugin template saved: Track 3")
      run(8, { 14, 0, 8 }); H.eq(pic.mix.say[2], "The MPC could not create a Drum track."); H.eq(loaded, nil, "no track of its own: nothing is loaded")
      E.tracks.SetCurrentTrack = function() stuck = true end
      run(220, { 14, 0, 10 }); H.eq(stuck, true); H.eq(loaded, nil, "the new one is not selected: the other track stays as it is")
      H.eq(pic.mix.say[2], "Could not select Plugin 021, it is empty and nothing was loaded.")
      E.tracks.SetCurrentTrack = select; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
      run(150, { 14, 0, 10 }); H.eq(loaded[4], 20, "into the new track"); H.eq(loaded[2] or loaded[3], false, "without clips")
      H.eq(m.tracks[20].Name.value, "Plugin 021", "its own name, not the one of the file"); H.eq(m.tracks[2].Name.value, "Track 3")
      H.eq(pic.mix.say[2], "New track 21: Plugin 021"); H.eq(pic.mix.say[1], 4)
      asks = true
      for _, own in ipairs({ false, "My Synth" }) do       -- started by an encoder; the window stays open for a while
        cur.value = 2; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
        w.S.newTrack("Plugin"); run(400); H.eq(w.S.web.mix.made ~= nil, true, "waits for the window")
        if own then m.tracks[20].Name.value = own end
        E.engineMode.CurrentPopup.value = nil; run(80)
        H.eq(m.tracks[20].Name.value, own or "Plugin 021"); H.eq(pic.mix.say[2], "New track 21: " .. (own or "Plugin 021"))
      end
      local gone                                           -- deleting
      E.tracks.Remove = function(n) assert(type(n) == "string"); for i, t in pairs(m.tracks) do if t.Name.value == n then t.Name.value = ""; gone = i end end end
      local a, b = 7321, 7138                               -- the sums of "Plugin 021" and "Track 3" as in mixer.js
      m.tracks[20].Name.value = "Plugin 021"
      run(8, { 21, 20, b }); H.eq(gone, nil, "not the track the user saw"); H.eq(pic.mix.say[2]:match("nothing was done") ~= nil, true)
      m.tracks[2].Name.value = "Plugin 021"; run(8, { 21, 20, a }); H.eq(gone, nil, "two of one name"); m.tracks[2].Name.value = "Track 3"
      run(8, { 21, 130, a }); H.eq(gone, nil, "tracks only")
      local function name(id, was, new, len)               -- as mixer.js sends it
        local n = 0
        for i = 1, #new do n = (n * 31 + new:byte(i)) % 16381 end
        for i = 1, #new, 3 do
          local o = {}
          for j = i, math.min(#new, i + 2) do o[#o + 1] = { 22, j - 1, new:byte(j) } end
          go(2, table.unpack(o))
        end
        go(8, { 24, len or #new, n }, { 23, id, was })
      end
      name(20, b, "Bass"); H.eq(m.tracks[20].Name.value, "Plugin 021", "not the track the user saw")
      name(20, a, "Track 3"); H.eq(m.tracks[20].Name.value, "Plugin 021"); H.eq(pic.mix.say[2], "There is a channel called Track 3 already.")
      name(20, a, "Bass", 5); H.eq(m.tracks[20].Name.value, "Plugin 021", "never half a name")
      name(20, a, "B\195\164ss 1"); H.eq(m.tracks[20].Name.value, "B\195\164ss 1"); H.eq(pic.mix.say[2], "Renamed: Plugin 021 to B\195\164ss 1")
      m.tracks[20].Name.value = "Plugin 021"
      run(8, { 21, 20, a }); H.eq(gone, 20); H.eq(pic.mix.say[2], "Deleted: Plugin 021"); H.eq(m.tracks[2].Name.value, "Track 3")
      w.S.mp.missing = function(p) return p:find("xtp$") ~= nil end
      w.S.newTrack("Plugin"); run(40); H.eq(pic.mix.say[2], "There is no Plugin template yet, save one in the mixer."); H.eq(w.S.web.mix.made, nil, "no empty track")
      cur.value = 2; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
    end
    tpl2 = function(go)
      local function run(n) for _ = 1, n // 40 do go(40) end end
      run(800)
      H.eq(ch(0)[14], 1, "Sub 1"); H.eq(ch(6)[14], nil, "two of one name: nothing is said")
      -- the meters of the MPC itself: no insert needed, after the fader, with the velocity of the notes
      local function nt(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return pic.mix.nt:sub(2 * i - 1, 2 * i) end end end
      H.eq(#pic.mix.nt, 2 * #pic.mix.ch); H.eq(nt(0), "--", "nothing known"); H.eq(select(2, ch(0)), "----")
      own = { ["Track 1"] = 100000 | 10000 << 20 | 102 << 40 | 3 << 48, ["Track 2"] = 64 << 40 | 2 << 48 }
      run(80); H.eq(select(2, ch(0)), "7f55", "0 dB and -20 dB, whatever the fader says"); H.eq(nt(0), "66", "velocity 102")
      H.eq(select(2, ch(1)), "----", "notes only"); H.eq(nt(1), "40"); H.eq(own.quiet, nil)
      E.engineMode.CurrentPopup.value = "Something"; run(40); H.eq(own.quiet, true, "a window is open: only read"); E.engineMode.CurrentPopup.value = nil; run(40)
      own = nil; run(200); H.eq(nt(0), "--", "gone"); H.eq(select(2, ch(0)), "----")
      local n = scans
      routes[1][2] = 10; run(400); H.eq(ch(0)[14], 10, "a new output shows"); H.eq(scans, n, "without a scan")
      H.eq(pic.mix.out, 1, "they can be set")
      go(8, { 25, 0, 3 }); run(200); H.eq(wrote[1] .. " " .. wrote[2], "0 3"); H.eq(math.type(wrote[3]) .. math.type(wrote[4]), "integerinteger"); H.eq(ch(0)[14], 3, "Sub 3")
      H.eq(pic.mix["in"][1] .. " " .. pic.mix["in"][2], "2 24"); H.eq(ch(0)[15], nil, "no audio track: no input")
      wrote = nil; go(8, { 26, 0, 3 }); H.eq(wrote, nil, "and none to be set")
      routes[1][3] = 0; run(400); H.eq(ch(0)[15], 0, "Input 1,2"); H.eq(ch(0)[14], 3, "the output is still there")
      go(8, { 26, 0, 16 }); H.eq(ch(0)[15], 16, "at once"); run(400); H.eq(wrote[2], 16); H.eq(ch(0)[15], 16, "Input 1"); H.eq(ch(0)[14], 3)
      deaf = true; go(8, { 26, 0, 5 }); run(800); H.eq(ch(0)[15], 16, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the input of Track 1."); deaf = nil
      local was = E.tracks.IsTrackAudio; E.tracks.IsTrackAudio = function(n) return n == "Track 1" or was(n) end; run(2000)
      wrote = nil; H.eq(ch(0)[13], nil, "no monitor"); go(8, { 13, 0, 1 }); H.eq(wrote, nil)
      routes[1][4] = 2; run(400); H.eq(ch(0)[13][1], 2, "audio monitor: auto"); H.eq(ch(0)[13][2], nil, "no MIDI routing"); H.eq(ch(0)[15], 16); H.eq(ch(0)[14], 3)
      for x = 0, 3 do go(8, { 13, 0, x }); H.eq(ch(0)[13][1], x, "at once"); run(400); H.eq(wrote[2], x); H.eq(ch(0)[13][1], x) end
      H.eq(ch(0)[15], 16, "the input is still there"); H.eq(ch(0)[14], 3); wrote = nil; go(8, { 13, 0, 4 }); H.eq(wrote, nil, "nonsense does nothing")
      deaf = true; go(8, { 13, 0, 1 }); run(800); H.eq(ch(0)[13][1], 3, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the monitor of Track 1."); deaf = nil; E.tracks.IsTrackAudio = was; run(2000)
      H.eq(ch(1)[13][6], nil, "Send To: not known"); wrote = nil; go(8, { 27, 1, 1 }); H.eq(wrote, nil)
      routes[1][3], routes[1][4] = nil, nil
      sends = { ["Track 1"] = "", ["Track 2"] = "", ["Track 7"] = "" }; run(800); H.eq(ch(1)[13][6], 0, "Send To: none"); H.eq(ch(0)[13][6], 0)
      go(8, { 27, 1, 1 }); H.eq(ch(1)[13][6], 1, "at once"); run(400); H.eq(sends["Track 2"], "Track 1"); H.eq(ch(1)[13][6], 1); H.eq(ch(1)[14], 9, "the output is still there")
      sends["Track 1"] = "Track 7"; run(400); H.eq(ch(0)[13][6], -1, "two of that name"); wrote = nil; go(8, { 27, 1, 7 }, { 27, 0, 200 }, { 27, 1, 128 }); H.eq(wrote, nil, "only one that is clear")
      sends["Track 1"] = ""; back = true; go(8, { 27, 0, 2 }); H.eq(pic.mix.say[2], "Track 1 cannot send to Track 2: it would come back to itself."); back = nil
      deaf = true; go(8, { 27, 1, 0 }); run(800); H.eq(ch(1)[13][6], 1, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the Send To of Track 2."); deaf = nil
      go(8, { 27, 1, 0 }); run(400); H.eq(sends["Track 2"], ""); H.eq(ch(1)[13][6], 0, "off"); sends = nil; routes[1][3] = 16; run(400)
      local function ins(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return pic.mix.ins[i] end end end
      local function fx(id) local t = {}; for i, x in ipairs(ins(id)) do t[i] = x == 0 and "-" or (x < 0 and "!" or "") .. pic.mix.fx[math.abs(x)] end return table.concat(t, ",") end
      H.eq(#pic.mix.ins, #pic.mix.ch); H.eq(ins(0), 0, "inserts: not known")
      fxs = { ["Track 1"] = { { "AIR Reverb", true }, false, { "", true }, { "OXIE16 Meter", false } }, ["Track 2"] = { { "A name that has 31 letters or so\195\164", true }, { "AIR Reverb", false } } }
      run(400); H.eq(fx(0), "AIR Reverb,-,,!OXIE16 Meter", "the inserts"); H.eq(fx(1), "A name that has 31 letters or so,!AIR Reverb,-,-"); H.eq(#pic.mix.fx, 4, "each name once"); H.eq(ins(6), 0, "two of one name")
      local set = {}
      E.tracks.SetInsertEnabled = function(n, slot, on) assert(type(n) == "string" and math.type(slot) == "integer" and type(on) == "boolean"); if n == "Track 3" then error("no") end fxs[n][slot + 1][2] = on; set[#set + 1] = n .. slot end
      go(4, { 35, 0, 0 }); H.eq(table.concat(set), "Track 10"); H.eq(fx(0), "!AIR Reverb,-,,!OXIE16 Meter", "off, at once"); go(4, { 35, 0, 7 }); H.eq(fx(0), "!AIR Reverb,-,,OXIE16 Meter", "slot 4 on")
      go(8, { 35, 0, 16 }, { 35, 60, 1 }); H.eq(#set, 2, "nonsense does nothing"); go(8, { 35, 2, 1 }); H.eq(pic.mix.say[2], "The MPC could not switch insert 1 of Track 3.")
      local win, mode, cur = {}, E.engineMode.RequestModeChange, E.tracks.currentTrack.Index
      E.engineMode.RequestModeChange = function(n) win[#win + 1] = cur.value .. n end
      go(20, { 36, 1, 1 }); H.eq(table.concat(win, "|"), "1Track Settings", "the track is selected first"); opened = {}; E.controlSurface.trackFx = { Press = function() win[#win + 1] = cur.value .. "FX" end, Release = function() win[#win] = win[#win] .. "." end }
      go(20, { 36, 0, 0 }); H.eq(win[2], "0FX.", "the list: the button, for the selected track")
      go(20, { 36, 1, 3 }); H.eq(table.concat(opened, "|") .. cur.value, "Track 2/11", "one effect, the track is selected"); H.eq(#win, 2)
      go(20, { 36, 1, 4 }); H.eq(#opened + #win, 3); H.eq(pic.mix.say[2], "There is no effect in insert 3.")
      noWin = true; go(20, { 36, 1, 2 }); H.eq(win[3], "1FX.", "a firmware without it: the list"); noWin = nil; win[3] = nil
      go(20, { 36, 130, 0 }, { 36, 0, 10 }); H.eq(#win + #opened, 3, "tracks only")
      E.engineMode.CurrentPopup.value = "Rename"; go(20, { 36, 1, 0 }); H.eq(#win, 2, "not over another window"); H.eq(pic.mix.say[2], "Close the window on the MPC first."); E.engineMode.CurrentPopup.value = nil
      local select = E.tracks.SetCurrentTrack; E.tracks.SetCurrentTrack = function() end; go(40, { 36, 0, 0 }); go(30); H.eq(#win, 2, "never for another track"); H.eq(pic.mix.say[2], "The MPC did not select the track."); E.tracks.SetCurrentTrack = select
      E.engineMode.RequestModeChange, fxs, cur.value = mode, nil, 2; run(400); H.eq(ins(0), 0)
      wrote = nil
      go(8, { 25, 6, 3 }); H.eq(wrote, nil, "two of one name: not touched"); go(8, { 25, 0, 25 }, { 25, 0, 0 }, { 25, 128, 2 }); go(8, { 25, 0, 100 }, { 25, 1, 105 }); H.eq(wrote, nil, "only what there is")
      H.eq(pic.mix.mono, 2); go(8, { 25, 0, 102 }); H.eq(ch(0)[14], 102, "Out 2"); run(400); H.eq(wrote[2], 102); H.eq(ch(0)[14], 102); go(8, { 25, 0, 3 }); run(400); wrote = nil
      routes[2][1] = nil; run(600); H.eq(scans > n, true, "a track is gone: scan again")
    end
    E.sequencer.Overdub = function() E.sequencer.OverdubState.value = 1 - E.sequencer.OverdubState.value end
    E.controlSurface.record = { Press = function() held = held + 1; E.sequencer.RecordState.value = 1 - E.sequencer.RecordState.value end, Release = function() held = held - 1 end }
    for _, n in ipairs({ "Play", "PlayStart", "Stop" }) do E.sequencer[n] = function(...) assert(select("#", ...) == 0); went = n end end
    E.tracks.IsTrackAudio = function(n) assert(type(n) == "string"); return n == "Track 6" end
    for n, v in pairs({ InputPort = 0x7FFFFFFD, InputChannel = 0, OutputPort = -5, OutputChannel = 4 }) do E.tracks["GetTrack" .. n] = function(t) assert(type(t) == "string"); return v end; E.tracks["SetTrack" .. n] = function(t, x) assert(math.type(x) == "integer"); assert(t == "Track 5"); v = x end end
    E.tracks.GetTrackMonitorState = function(n) assert(type(n) == "string"); return mon[n] or 2 end
    E.tracks.SetTrackMonitorState = function(n, v) assert(type(n) == "string" and math.type(v) == "integer"); mon[n] = v end
    E.tracks.GetAutomationFilterType = function(n) assert(type(n) == "string"); if n:match("^Out") then error("does not exist") end return auto[n] or "Read" end
    E.tracks.SetAutomationFilterType = function(n, v) assert(v == "Off" or v == "Read" or v == "Write"); auto[n] = v end
    local function run(n) if gone then for _ = 1, n do w.S.HandleTimer() end else w.ticks(n) end end
    local function make(...)
      todo = MM.mixops(...)
    end
    local function go(n, ...) make({ 1, 0, 8 }, ...); run(n) end
    function ch(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return c, pic.mix.u:sub(4 * i - 3, 4 * i) end end end
    run(400); H.eq(w.S.web.mix.done, nil, "nobody asked: nothing is read"); H.eq(pic.mix, nil)
    go(100); go(60)
    H.eq(#pic.mix.ch, 20 + 8 + 4 + 16, "every channel once"); H.eq(pic.mix.done, true); H.eq(pic.mix.sel, 2, "the selected one")
    local ids = {}; for _, c in ipairs(pic.mix.ch) do ids[#ids + 1] = c[1] end
    H.eq(table.concat(ids, " ", 19, 22), "18 19 128 129", "in order"); H.eq(#pic.mix.u, 192, "two meters each"); H.eq(select(2, ch(4)), "----", "no insert, no meter")
    tpl(go); tpl2(go); H.eq(ch(4)[2], "Track 5"); H.eq(ch(4)[3], 0x40E080, "colour"); H.eq(ch(4)[5], 8192, "volume"); H.eq(ch(4)[11], 56, "mute, solo and arm are there, all off")
    H.eq(ch(136)[7], -1, "a return has no sends"); H.eq(ch(140)[2], "Out 1/2")
    go(4, { 2, 4, 4000 }, { 3, 4, 0 }, { 6, 4, 16383 })
    H.almost(m.tracks[4].Volume.value, 4000 / 16383, "volume set", 1e-6); H.eq(m.tracks[4].Pan.value, 0, "pan"); H.eq(m.tracks[4].Send3.value, 1, "send 3"); H.eq(m.tracks[4].lastsend3, 1, "through the setter")
    run(4); H.eq(ch(4)[5], 4000, "the picture follows at once")
    go(8, { 8, 4, 1 }, { 9, 4, 1 }, { 10, 4, 1 }); H.eq(m.tracks[4].Mute.value and m.tracks[4].Solo.value and m.tracks[4].RecArm.value, true, "mute, solo, arm"); H.eq(ch(4)[11], 63)
    go(8, { 8, 4, 0 }, { 9, 4, 0 }, { 10, 4, 0 }); H.eq(ch(4)[11], 56, "and off")
    go(8, { 11, 7, 0 }, { 2, 155, 0 }, { 2, 130, 16383 }); H.eq(pic.mix.sel, 7, "select a track"); go(60); H.eq(pic.mix.sel, 7, "the MPC says so too"); H.eq(m.masters[27].Volume.value, 0, "the last output"); H.eq(m.masters[2].Volume.value, 1, "a submix")
    go(8, { 4, 136, 5000 }, { 2, 60, 5000 }, { 10, 140, 1 }); H.eq(m.masters[8].Send1, nil, "nothing is invented")
    H.eq(pic.mix.play, false); go(8, { 14, 0, 1 }); H.eq(went, "Play"); H.eq(pic.mix.play, true, "it plays"); go(8, { 14, 0, 2 }); H.eq(went, "PlayStart"); go(8, { 14, 0, 0 }, { 14, 1, 9 }); H.eq(went, "Stop"); go(8, { 14, 0, 3 }); H.eq(pic.mix.rec, true, "armed"); H.eq(held, 0, "the button is let go"); H.eq(pic.mix.dub, false); go(8, { 14, 0, 3 }); go(8, { 14, 0, 4 }); H.eq(pic.mix.rec, false); H.eq(pic.mix.dub, true, "overdub"); go(8, { 14, 0, 4 }); H.eq(pic.mix.play, false)
    H.eq(ch(4)[12], 1, "automation: read"); H.eq(ch(140)[12], -1, "an output has none"); H.eq(table.concat(ch(4)[13], " "), "2 2147483645 0 -5 4", "MIDI monitor and routing"); H.eq(ch(5)[13], nil, "not on an audio track");
    go(8, { 15, 4, 3 }, { 16, 4, 16 }, { 15, 5, 3 }, { 16, 4, 17 }); go(8, { 17, 4, 0x7FFFFFFD & 16383 }, { 18, 4, 0x7FFFFFFD >> 14 & 16383 }, { 19, 4, 7 | 16 }); H.eq(table.concat(ch(4)[13], " "), "2 2147483645 3 2147483645 16", "channels and the output port")
    go(8, { 17, 4, -7 & 16383 }, { 18, 4, -7 >> 14 & 16383 }, { 19, 4, 15 }, { 19, 6, 1 }); H.eq(ch(4)[13][2], -7, "a device as input"); E.tracks.SetTrackInputPort("Track 5", 11); go(40); H.eq(ch(4)[13][2], 11, "changed on the MPC: here soon")
    E.tracks.SetTrackInputPort("Track 5", 0x7FFFFFFD); E.tracks.SetTrackInputChannel("Track 5", 0); E.tracks.SetTrackOutputPort("Track 5", -5); E.tracks.SetTrackOutputChannel("Track 5", 4); go(40) H.eq(ch(128)[13], nil); go(8, { 13, 4, 3 }, { 13, 5, 1 }, { 13, 6, 4 }); H.eq(ch(4)[13][1], 3, "merge"); H.eq(mon["Track 6"] or mon["Track 7"], nil, "nonsense does nothing"); go(8, { 12, 4, 2 }); H.eq(auto["Track 5"], "Write"); H.eq(ch(4)[12], 2, "write"); go(8, { 12, 4, 0 }, { 12, 140, 2 }, { 12, 5, 3 }); H.eq(ch(4)[12], 0, "off"); H.eq(auto["Track 6"], nil, "nonsense does nothing")
    -- the meters: left and right from the insert, before fader and pan; an older plugin gives one
    sides = 1 << 48 | 1000000 << 24 | 100000
    m.tracks[4].Volume.value, m.tracks[4].Pan.value = 10 ^ (-6 / 40), 0.5
    go(90); H.eq(pic.mix.st, ("-"):rep(48), "a plugin without the switch: no button"); go(8, { 20, 4, 1 }); H.eq(#armed, 0)
    sides = 7 << 48 | 1000000 << 24 | 100000; go(20); H.eq(pic.mix.st:sub(1, 6), "----1-", "armed for stems"); H.eq(#pic.mix.st, 48)
    go(8, { 20, 4, 0 }, { 20, 5, 0 }); H.eq(armed[1], 7, "the instance of that track"); H.eq(#armed, 1, "a track without the insert has none"); H.eq(stem, 0, "switched off")
    sides = 3 << 48 | 1000000 << 24 | 100000; go(20); H.eq(pic.mix.st:sub(5, 5), "0", "and the page shows it")
    go(8, { 14, 0, 5 }); go(40, { 20, 4, 1 }); H.eq(#armed, 1, "not while it records"); H.eq(pic.rec, 2, "started from here"); H.eq(table.concat(pic.mix.stems, " "), "65 1 0 0", "seconds, channels, no error")
    go(8, { 14, 0, 5 }); go(60); H.eq(pic.rec, 0, "and stopped")
    sides = (7 | 2 << 3) << 48; run(1); sides = 7 << 48; go(20); H.eq(pic.rec, 2, "started in the plugin"); sides = (7 | 1 << 3) << 48; run(1); sides = 7 << 48; go(60); H.eq(pic.rec, 0, "stopped in the plugin")
    go(8, { 14, 0, 6 }); go(40); H.eq(pic.rec, 1, "the outputs"); H.eq(table.concat(pic.mix.master, " "), "9 0 0 0"); go(8, { 14, 0, 6 }); go(60); H.eq(pic.rec, 0)
    stem = 9; go(40, { 14, 0, 5 }); H.eq(pic.rec, 0); H.eq(pic.mix.stems[3], 8, "nothing is armed"); H.eq(pic.mix.stems[4], 1, "one failure"); armed, stem = {}, 0; w.S.stem.fails, w.S.stem.err = nil, nil
    sides = 7 << 48 | 1000000 << 24 | 100000
    go(90); H.eq(select(2, ch(4)), "7f55", "left 0 dB, right -20 dB")
    m.tracks[4].Pan.value = 0; go(100); go(100); H.eq(select(2, ch(4)), "7f00", "panned to the left"); m.tracks[4].Pan.value = 0.5
    m.tracks[4].Mute.value = true; go(20); H.eq(select(2, ch(4)), "0000", "muted"); m.tracks[4].Mute.value = false
    sides = 0; m.tracks[4].Volume.value = 4000 / 16383
    m.tracks[3].Volume.value = 0.25; go(20); H.eq(ch(3)[5], 4096, "moved on the MPC, on the screen here: soon")
    m.tracks[17].Volume.value = 0.25; go(110); H.eq(ch(17)[5], 4096, "elsewhere: a bit later")
    m.tracks[20] = MM.track("New", 0.5, 1); m.tracks[1].Name.value = "Renamed \"x\""; go(140); H.eq(ch(20)[2], "New", "a new track"); H.eq(ch(1)[2], "Renamed \"x\"", "a new name")
    m.tracks[20].Name.value = ""; go(140); H.eq(ch(20), nil, "a deleted one")
    E.engineMode.CurrentPopup.value = "Something"; go(40, { 2, 4, 9000 }); H.eq(pic.mix.pop, true, "a window is open"); H.almost(m.tracks[4].Volume.value, 4000 / 16383, "hands off", 1e-6)
    E.engineMode.CurrentPopup.value = nil; go(40, { 2, 4, 9000 }); H.eq(pic.mix.pop, false); H.eq(ch(4)[5], 9000, "and on again")
    if not gone then w.page(13); w.ticks(80); H.eq(w.m.value(4), 9000, "the E16 shows it too") end
    run(200); H.eq(pic.mix, nil, "nobody looks any more"); H.eq(w.errors(), nil, "no errors"); H.eq(w.S.web.err, nil, "none in the live part")
  end
end)

H.test("the clip matrix of the web page: slots, launching, rows, settings that stay", function()
  local pic, todo
  -- the settings of the MPC: `now` is what counts, `disk` what was saved last. SetUserSetting loads everything from there.
  local KEYS = { "fixedLengthRecording", "NewClip.DefaultLengthBars", "clipRecordLaunch", "clipRecordTo", "recArmMode", "ClipMatrix.tapSlotSelects", "ClipMatrix.showArrangementInMatrix", "metronomePlay" }
  local now, disk, saves, plugin, states, quant = {}, {}, 0, true, nil, 5
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end)
  local function lib(_, sym)
    if sym == "mpclib_call" then return function(cmd, c, r) if cmd == 0 then return 1, 2, 0, 0, 0 end
      if cmd == 19 and states then
        local v = { 0, 0, 0, 0 }
        for i = 0, 3 do for k = 0, 15 do v[i + 1] = v[i + 1] | states.slot(c + k, r + i) << 4 * k end end
        return 1, table.unpack(v)
      elseif cmd == 20 and states then
        local v = { 0, 0, 0, 0 }
        for k = 0, 15 do v[1] = v[1] | states.row(r + k) << 4 * k end
        for k = 0, 23 do v[k // 8 + 2] = v[k // 8 + 2] | (states.pos[c + k] or 255) << 8 * (k % 8) end
        return 1, table.unpack(v)
      elseif cmd == 17 and plugin then
        return 1, now[KEYS[1]] | now[KEYS[3]] << 4 | now[KEYS[4]] << 8 | now[KEYS[5]] << 12 | now[KEYS[6]] << 16 | now[KEYS[7]] << 20, now[KEYS[2]], now.metronomePlay, quant + 1
      elseif cmd == 21 and plugin == true then if c < 1 or c > 9 or c == 6 then return -2, 0, 0, 0, 0 end quant = c; return 1, 0, 0, 0, 0
      elseif cmd == 18 and plugin == true then saves = saves + 1; for _, k in ipairs(KEYS) do disk[k] = now[k] end return 1, 0, 0, 0, 0 end
      return 0, 0, 0, 0, 0
    end end
    return page(_, sym)
  end
  for _, kind in ipairs({ "plugin", "no plugin" }) do
    for i, k in ipairs(KEYS) do now[k], disk[k] = i == 2 and 4 or 0, i == 2 and 4 or 0 end
    now.clipRecordLaunch, now.metronomePlay, saves, plugin = 3, 1, 0, true     -- changed on the MPC, not saved yet
    local w = pair({ ntracks = 24, lib = lib, default = true })
    local m, E = w.m, w.m.env.mpc
    E.tracks.currentTrack = { Index = { value = 2 } }
    local rows, clips, log, sel = 21, {}, {}, { 0, 1 }                -- the arrangement and 20 rows
    local function at(c, r) assert(math.type(c) == "integer" and math.type(r) == "integer"); return clips[c * 1000 + r] end
    local function did(...) log[#log + 1] = table.concat({ ... }, " ") end
    clips[2001] = { "Beat", 0xFF2038FF, 2 }; clips[2003] = { 'Say "hi"', 0xFFFF0000, 4 }; clips[20018] = { "Far", 0xFF00FF00, 7 }; clips[0] = { "", 0xFF111111, 4 }
    E.clipMatrix = {
      GetRows = function() return rows end, GetSelectedClipColumn = function() return sel[1] end, GetSelectedClipRow = function() return sel[2] end,
      HasClip = function(c, r) return at(c, r) ~= nil end, GetClipName = function(c, r) return at(c, r)[1] end, GetClipColour = function(c, r) return at(c, r)[2] end,
      ClipIsPlaying = function(c, r) return at(c, r)[3] == 4 end, ClipIsRecording = function(c, r) return at(c, r)[3] == 7 end, ClipIsStopped = function(c, r) return at(c, r)[3] == 2 end,
      TriggerClip = function(c, r) did("trigger", c, r); at(c, r)[3] = 3 end, SelectClip = function(c, r) did("select", c, r); sel = { c, r } end, TriggerArrangeTrack = function(c) did("arrange", c) end,
      CreateClip = function(c, r) assert(not at(c, r)); did("create", c, r); clips[c * 1000 + r] = { "New", 0xFFFFFFFF, 2 } end, DeleteClip = function(c, r) did("delete", c, r); clips[c * 1000 + r] = nil end,
      CopyClip = function(a, b, c, d) did("copy", a, b, c, d); clips[c * 1000 + d] = { at(a, b)[1], at(a, b)[2], 2 } end, SetClipName = function(c, r, n) did("name", c, r, n); at(c, r)[1] = n end,
      StopTrackClips = function(c) did("stop", c) end, StopAllClips = function() did("stop all") end, TriggerRow = function(r) did("row", r) end,
      InsertRows = function(r, n) did("insert", r, n); rows = rows + n end, InsertRowAndCapture = function(r) did("capture", r) end, ClearRow = function(r) did("clear", r) end,
      DeleteRow = function(r) did("remove", r); rows = rows - 1 end, CopyRow = function(a, b) did("copy row", a, b) end }
    E.clipMatrixAperture = { OriginX = { value = 5 }, OriginY = { value = 1 } }
    E.sequencer = E.sequencer or {}
    local bpm, cnt = 128, false
    E.sequencer.IsPlaying = function() return true end
    E.sequencer.GetBPM = function() return bpm end; E.sequencer.SetBPM = function(x) bpm = x end
    E.sequencer.GetMetronomeEnabled = function() return now.metronomePlay ~= 0 end; E.sequencer.SetMetronomeEnabled = function(x) now.metronomePlay = x and 1 or 0 end
    E.sequencer.GetCountInEnable = function() return cnt end; E.sequencer.SetCountInEnable = function(x) assert(type(x) == "boolean"); cnt = x end
    E.engine = { SetUserSetting = function(k, x) assert(math.type(x) == "integer" and disk[k], "a key the MPC knows"); disk[k] = x; for _, n in ipairs(KEYS) do now[n] = disk[n] end end }
    w.S.clipMatrixAperture = setmetatable({}, { __index = function(_, k) error("the window on the MPC is not touched: " .. tostring(k)) end })
    states = kind == "plugin" and { slot = function(c, r) local x = clips[c * 1000 + r]; return x and x[3] or c < 24 and r < rows and 1 or 0 end, row = function(r) return r == 3 and 4 or r < rows and 2 or 0 end, pos = { [2] = 125, [20] = 0, [23] = 250 } } or nil
    local function run(n) if w.e then w.ticks(n) end end
    local first, count, top, high = 0, 24, 0, 21
    local function go(n, ...)
      local list = { { 1, first, count }, { 28, top, high }, ... }
      while #list > 0 do
        local b = {}
        for i = 1, math.min(4, #list) do b[i] = table.remove(list, 1) end
        todo = MM.mixops(table.unpack(b)); run(4)
      end
      run(n)
    end
    local function slot(c, r) local k = pic.mix.clip; return tonumber(k.s:sub((r - k.y) * k.w + c - k.x + 1, (r - k.y) * k.w + c - k.x + 1), 16) end
    local function info(c, r) for _, x in ipairs(pic.mix.clip.i) do if x[1] == c and x[2] == r then return x end end end
    local function last() local x = log[#log]; return x end
    run(200); todo = MM.mixops({ 1, 0, 8 }); run(60); H.eq(pic.mix ~= nil, true); H.eq(pic.mix.clip, nil, "only when the page asks")
    go(100); go(100); go(100)
    do                                                             -- the window Clip Settings, only for the clip that was meant
      local win, was, pick = {}, E.engineMode.RequestModeChange, E.clipMatrix.SelectClip
      E.tracks.SetCurrentTrack = function(n) E.tracks.currentTrack.Index.value = type(n) == "string" and tonumber(n:match("%d+")) - 1 or n end
      E.engineMode.RequestModeChange = function(n) win[#win + 1] = sel[1] .. "/" .. sel[2] .. n end
      go(20, { 29, 0, 7 * 256 }); go(20, { 29, 2, 7 * 256 + 2 }); H.eq(#win, 0, "no clip, no window")
      go(20, { 29, 2, 7 * 256 + 3 }); H.eq(table.concat(win), "2/3Clip Settings")
      E.clipMatrix.SelectClip = function() end; go(20, { 29, 2, 7 * 256 + 1 }); H.eq(#win, 1, "never for another clip"); H.eq(pic.mix.say[2], "The MPC did not select the clip.")
      E.clipMatrix.SelectClip, E.engineMode.RequestModeChange = pick, was; sel = { 0, 1 }; go(100)
      for i = #log, 1, -1 do log[i] = nil end
    end
    local k = pic.mix.clip
    H.eq(k.w .. "x" .. k.h .. " " .. #k.s .. " " .. #k.r, "24x21 504 21", kind .. ": every slot"); H.eq(k.rows, 21)
    H.eq(slot(2, 1), 2, kind .. ": stopped"); H.eq(slot(2, 3), 4, "playing"); H.eq(slot(20, 18), 7, "recording, far away"); H.eq(slot(2, 2), 1, "empty"); H.eq(slot(0, 0), 4, "the arrangement")
    H.eq(k.p, kind == "plugin" and "ffff7d" .. ("ff"):rep(17) .. "00ffff" .. "fa" or ("ff"):rep(24), "how far they are")
    H.eq(info(2, 1)[4], "Beat"); H.eq(info(2, 1)[3], 0x2038FF); H.eq(info(2, 3)[4], 'Say "hi"'); H.eq(info(20, 18)[4], "Far"); H.eq(info(2, 2), nil)
    H.eq(k.sel[1] .. " " .. k.sel[2] .. " " .. k.org[1] .. " " .. k.org[2], "0 1 5 1", "the selection and what the MPC shows"); H.eq(k.bpm, 128); H.eq(k.met, true); H.eq(k.cnt, false)
    H.eq(k.r:sub(1, 4), kind == "plugin" and "2224" or "0000", "the rows")
    H.eq(table.concat(k.set, " "), "0 4 3 0 0 0 0", "the settings as they are, not as they were saved")
    first, count, top, high = 16, 8, 16, 6; go(100); H.eq(pic.mix.clip.x .. " " .. pic.mix.clip.y .. " " .. #pic.mix.clip.s, "16 16 48", "scrolled"); H.eq(slot(20, 18), 7); H.eq(slot(20, 21), 0, "below the last row")
    first, count, top, high = 0, 8, 0, 8; go(100)
    clips[2001][3] = 4; go(20); H.eq(slot(2, 1), 4, "changes show at once"); clips[2001] = { "Other", 0xFF123456, 2 }; go(60); H.eq(info(2, 1)[4], "Other"); H.eq(info(2, 1)[3], 0x123456)
    -- launching
    go(20, { 29, 2, 1 }); H.eq(last(), "trigger 2 1"); H.eq(#log, 1, "not selected: the MPC does not want it"); H.eq(slot(2, 1), 3, "it waits")
    now["ClipMatrix.tapSlotSelects"] = 1; go(40); go(8, { 29, 2, 1 }); H.eq(log[2] .. ", " .. log[3], "select 2 1, trigger 2 1", "as set on the MPC")
    go(8, { 29, 2, 0 }); H.eq(last(), "arrange 2"); go(8, { 29, 3, 1 << 8 | 2 }); H.eq(last(), "select 3 2"); go(8, { 29, 3, 6 << 8 | 2 }); H.eq(last(), "stop 3")
    go(20, { 29, 3, 2 << 8 | 2 }); H.eq(last(), "create 3 2"); H.eq(slot(3, 2), 2); local n = #log; go(8, { 29, 3, 2 << 8 | 2 }, { 29, 60, 1 }, { 29, 3, 2 << 8 }); H.eq(#log, n, "one is there, no such track, not in the arrangement")
    go(8, { 34, 2, 3 }, { 29, 4, 4 << 8 | 5 }); H.eq(last(), "copy 2 3 4 5"); n = #log; go(8, { 34, 2, 3 }, { 29, 2, 4 << 8 | 1 }); H.eq(#log, n, "never over another clip"); go(8, { 34, 7, 7 }, { 29, 5, 4 << 8 | 1 }); H.eq(#log, n); H.eq(pic.mix.say[2], "The copied clip is gone.")
    local function sum(t) local s = 0; for i = 1, #t do s = (s * 31 + t:byte(i)) % 16381 end return s end
    go(8, { 33, 2, sum("Beat") }, { 29, 2, 3 << 8 | 1 }); H.eq(#log, n, "another clip than the one on the screen"); H.eq(pic.mix.say[2], "The clips have changed, nothing was done. Please try again.")
    go(8, { 29, 2, 3 << 8 | 1 }); H.eq(#log, n, "nor without the name")
    go(8, { 22, 0, 72 }, { 22, 1, 105 }, { 24, 2, sum("Hi") }, { 33, 2, sum("Other") }, { 29, 2, 5 << 8 | 1 }); H.eq(last(), "name 2 1 Hi"); go(20); H.eq(info(2, 1)[4], "Hi"); go(8, { 33, 2, sum("Hi") }, { 29, 2, 5 << 8 | 1 }); H.eq(clips[2001][1], "Hi", "no text, no name")
    go(20, { 33, 2, sum("Hi") }, { 29, 2, 3 << 8 | 1 }); H.eq(last(), "delete 2 1"); H.eq(slot(2, 1), 1); H.eq(info(2, 1), nil)
    -- rows
    go(8, { 30, 3, 0 }); H.eq(last(), "row 3"); go(8, { 30, 0, 7 }); H.eq(last(), "stop all"); go(8, { 30, 3, 1 }); H.eq(last(), "insert 3 1"); go(8, { 30, 3, 1 | 8 << 4 }); H.eq(last(), "insert 3 8"); go(8, { 30, 3, 3 }); H.eq(last(), "capture 3"); go(8, { 30, 3, 6 | 5 << 4 }); H.eq(last(), "copy row 5 3"); go(8, { 30, 3, 6 }); H.eq(last(), "copy row 0 3", "from the arrangement")
    n = #log; go(8, { 30, 3, 5 | 21 << 4 }, { 30, 3, 4 }); H.eq(#log, n, "the rows have changed since"); go(8, { 30, 0, 5 | 30 << 4 }, { 30, 0, 1 }, { 30, 0, 3 }); H.eq(#log, n, "the arrangement stays"); go(8, { 30, 3, 5 | 30 << 4 }); H.eq(last(), "remove 3"); go(8, { 30, 3, 4 | 29 << 4 }); H.eq(last(), "clear 3")
    go(60); H.eq(pic.mix.clip.rows, 29)
    -- the settings: one changes, all others stay
    now.clipRecordLaunch, now.metronomePlay, now.recArmMode, saves = 2, 1, 1, 0
    go(60, { 31, 0, 1 }); H.eq(saves, 1, "saved first"); H.eq(table.concat(pic.mix.clip.set, " "), "1 4 2 0 1 1 0", "fixed length on, nothing else moved"); H.eq(pic.mix.clip.met, true, "nor the metronome")
    go(60, { 31, 1, 8 }, { 31, 3, 1 }); H.eq(table.concat(pic.mix.clip.set, " "), "1 8 2 1 1 1 0"); n = saves; go(8, { 31, 1, 8 }, { 31, 1, 0 }, { 31, 2, 4 }, { 31, 10, 1 }); H.eq(saves, n, "nothing to do, nonsense")
    go(60, { 31, 7, 0 }, { 31, 8, 1 }); H.eq(pic.mix.clip.met, false); H.eq(pic.mix.clip.cnt, true); H.eq(saves, n, "these have functions of their own")
    H.eq(pic.mix.clip.q, 5, "launch quantization"); go(20, { 31, 9, 8 }); H.eq(quant, 8); H.eq(pic.mix.clip.q, 8); quant = 2; go(40); H.eq(pic.mix.clip.q, 2, "changed on the MPC"); go(8, { 31, 9, 6 }); H.eq(quant, 2, "no such value"); quant = 5; H.eq(saves, n)
    go(8, { 32, 0, 6425 }); H.eq(bpm, 128.5); go(8, { 32, 0, 100 }); H.eq(bpm, 128.5)
    plugin = "reads"; go(60, { 31, 0, 0 }); H.eq(now.fixedLengthRecording, 1, "cannot save: hands off"); H.eq(pic.mix.say[2], "The MPC could not save its settings first, so nothing was changed.")
    plugin = false; go(60, { 31, 0, 0 }); H.eq(now.fixedLengthRecording, 1); H.eq(pic.mix.clip.set, nil, "an older plugin: no settings"); H.eq(pic.mix.clip.q, nil)
    n = #log; E.engineMode.CurrentPopup.value = "Something"; go(8, { 29, 2, 3 }, { 30, 3, 0 }, { 31, 7, 1 }, { 32, 0, 5000 }); H.eq(#log, n, "a window is open: hands off"); H.eq(bpm, 128.5); E.engineMode.CurrentPopup.value = nil
    run(200); todo = MM.mixops({ 1, 0, 8 }); run(60); H.eq(pic.mix.clip, nil, "nobody looks any more"); H.eq(w.errors(), nil, "no errors"); H.eq(w.S.web.err, nil, "none in the live part")
  end
end)

H.test("the panel beside the clips: a clip, its row, the arrangement", function()
  local pic, todo, sent, old = nil, nil, {}, false
  local clip = { 0, 7680, 0, 3840, 1, 0, 1, 0, 0xFF40E080 }                    -- start, end, loop start and end, loop, legato, mode, quantization, colour
  local rows = {}; for r = 1, 9 do rows[r] = { act = 0, pos = 0, bpm = 0, snap = 0, color = nil } end
  local arr = { 0, 15360, 1, { 2, 1, 30 }, { 6, 0, 0 } }
  local function vst(cmd, a, b, c, d)
    if cmd == 0 then return 1, 2, 0, 0, 0 end
    for _, x in ipairs({ a, b, c, d }) do assert(math.type(x) == "integer", "integers only") end
    if old then return 0, 0, 0, 0, 0 end
    if cmd == 24 then
      if a ~= 2 or b ~= 3 then return -2, 0, 0, 0, 0 end
      return 1, clip[1] | clip[2] << 32, clip[3] | clip[4] << 32, clip[9] | clip[8] << 32 | clip[7] << 40 | clip[5] << 44 | clip[6] << 45 | 127 << 48, 3 | 960 << 16
    elseif cmd == 25 then
      local r = rows[a]; if not r then return -2, 0, 0, 0, 0 end
      return 1, r.color and r.color | 1 << 32 or 0, r.act > 0 and r.pos | r.act << 32 or 0, (r.bpm > 0 and string.unpack("<I4", string.pack("<f", r.bpm)) | 1 << 32 or 0) | r.snap << 33, 0
    elseif cmd == 26 then local p, q, s, t = string.unpack("<i8i8i8i8", (((a == 5 and ("x"):rep(31) .. "\xC3" or a == 6 and "Stra\xC3\x9Fe \xC3\xA4" or "Row \"" .. a .. "\" ")) .. ("\0"):rep(32)):sub(1, 32)); return 1, p, q, s, t
    elseif cmd == 27 then local p, q = arr[4], arr[5]; return 1, arr[1] | arr[2] << 32, p[1] | p[2] << 20 | p[3] << 32 | arr[3] << 62, q[1] | q[2] << 20 | q[3] << 32, 0
    elseif cmd == 28 then
      sent[#sent + 1] = table.concat({ a, b & 0xFFFF, b >> 16, c, d }, " ")
      if a == 16 then rows[b >> 16].act = c + 1; rows[b >> 16].pos = d elseif a == 17 or a == 18 then rows[b >> 16].snap = 18 - a elseif a == 19 then rows[b >> 16].bpm = 0
      elseif a < 5 then clip[({ [0] = 7, 8, 9, 6, 5 })[a]] = c elseif a < 7 then arr[a - 4] = c end
      return 1, 0, 0, 0, 0
    end
    return 0, 0, 0, 0, 0
  end
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end)
  local function lib(_, sym)
    if sym == "mpclib_call" then return vst end
    return page(_, sym)
  end
  local w = pair({ ntracks = 24, lib = lib, default = true })
  local E, log, sel, win = w.m.env.mpc, {}, { 0, 1 }, {}
  local function did(...) log[#log + 1] = table.concat({ ... }, " ") end
  E.clipMatrix = { GetRows = function() return 10 end, HasClip = function(c, r) return c == 2 and r == 3 or c == 5 and r == 3 end, GetClipName = function() return "Beat" end, GetClipColour = function() return clip[9] end,
    ClipIsStopped = function() return true end, ClipIsPlaying = function() return false end, ClipIsRecording = function() return false end, GetSelectedClipColumn = function() return sel[1] end, GetSelectedClipRow = function() return sel[2] end,
    SelectClip = function(c, r) sel = { c, r } end, FlattenClip = function(c, r) did("flatten", c, r) end, FlattenClipElastique = function(c, r) did("elastique", c, r) end, EditClip = function(c, r) did("edit", c, r) end,
    SetRowColour = function(r, x) did("row colour", r, x); rows[r].color = x end, SetRowTempoTrigger = function(r, x) did("tempo", r, x); rows[r].bpm = x end }
  for i, n in ipairs({ "SetClipStart", "SetClipEnd", "SetClipLoopStart", "SetClipLoopEnd" }) do E.clipMatrix[n] = function(c, r, x) assert(math.type(x) == "integer"); did(n, c, r, x); clip[i] = x end end
  E.sequencer = E.sequencer or {}
  local loop = false
  E.sequencer.GetLoop = function() return loop end; E.sequencer.SetLoop = function(x) assert(type(x) == "boolean"); loop = x end
  E.sequencer.recorderProperties = { EnablePunchIn = function(x) arr[3] = x and 1 or 0 end, SetPunchInStartBBP = function(...) did("in", ...) end, SetPunchInEndBBP = function(...) did("out", ...) end }
  E.tracks.currentTrack = { Index = { value = 2 } }; E.tracks.SetCurrentTrack = function(n) E.tracks.currentTrack.Index.value = type(n) == "string" and tonumber(n:match("%d+")) - 1 or n end
  E.engineMode.RequestModeChange = function(n) win[#win + 1] = sel[1] .. "/" .. sel[2] .. n end
  local at = { 2, 3 }
  local function go(n, ...)
    local list = { { 1, 0, 24 }, { 28, 0, 10 }, at and { 37, at[1], at[2] }, ... }
    while #list > 0 do
      local b = {}
      for i = 1, math.min(4, #list) do b[i] = table.remove(list, 1) end
      todo = MM.mixops(table.unpack(b)); w.ticks(4)
    end
    w.ticks(n)
  end
  local function set(f, x, c, r)                           -- as clips.js sends it
    local lo = x & 0x3FFF
    go(16, { 38, f, x >> 14 | ((lo ~ lo >> 4 ~ lo >> 8 ~ lo >> 12) & 15) << 10 }, { 39, f, lo }, { 40, f, (c or at[1] % 128) << 7 | (r or at[2]) })
  end
  local function one(k) return pic.mix.clip.one[k] and table.concat((function() local t = {} for i, x in ipairs(pic.mix.clip.one[k]) do t[i] = tostring(x) end return t end)(), " ") end
  w.ticks(200); go(100); go(100); go(100)
  H.eq(one("clip"), "0 7680 0 3840 1 0 1 0 " .. 0x40E080 .. " 127 3 960 0"); H.eq(one("row"):match('^%-1 0 0 0%.0 0 Row "3" $') ~= nil, true, one("row")); H.eq(one("arr"), nil)
  set(0, 0); H.eq(sent[1], "0 2 3 0 0", "launch mode"); H.eq(pic.mix.clip.one.clip[7], 0); set(1, 5); H.eq(sent[2], "1 2 3 5 0"); set(3, 1); set(4, 0); H.eq(clip[6] .. clip[5], "10", "legato, loop")
  set(2, 0x102030); H.eq(clip[9], 0xFF102030, "colour"); set(11, 0); H.eq(clip[9], 0); H.eq(pic.mix.clip.one.clip[9], -1, "as the track")
  set(8, 200000); H.eq(log[#log], "SetClipEnd 2 3 200000", "more than 16 bits"); set(7, 200000); H.eq(#log, 1, "the start stays before the end"); set(9, 3840); H.eq(#log, 1); set(10, 100000); set(9, 3840); H.eq(log[#log], "SetClipLoopStart 2 3 3840"); set(7, 960); H.eq(clip[1], 960)
  local n = #sent + #log
  go(16, { 38, 0, 1 }, { 39, 0, 5 }, { 40, 0, 2 << 7 | 3 }); go(16, { 40, 0, 2 << 7 | 3 }); H.eq(#sent + #log, n, "half of a number does nothing"); set(0, 1, 4, 3); set(0, 1, 2, 12); H.eq(#sent + #log, n, "no clip, no row")
  set(26, 0); set(27, 0); set(28, 0); H.eq(table.concat(log, ",", #log - 2), "flatten 2 3,elastique 2 3,edit 2 3"); set(29, 0); go(20); H.eq(win[1], "2/3Copy Clip To Arrangment"); set(30, 0); go(20); H.eq(win[2], "2/3Grid View")
  -- the row
  set(24, 0x334455); H.eq(log[#log], "row colour 3 " .. 0xFF334455); H.eq(pic.mix.clip.one.row[1], 0x334455); set(25, 0); H.eq(sent[#sent - 1] .. "," .. sent[#sent], "2 2 3 " .. 0xFF334455 .. " 0,2 5 3 " .. 0xFF334455 .. " 0", "for every clip in it")
  set(23, 5025); H.eq(log[#log], "tempo 3 100.5"); H.eq(pic.mix.clip.one.row[4], 100.5); set(23, 0); H.eq(pic.mix.clip.one.row[4], 0.0); n = #log; set(23, 100); H.eq(#log, n)
  set(17, 960); H.eq(rows[3].act, 0, "no action, no time"); set(16, 5); H.eq(rows[3].act .. " " .. rows[3].pos, "5 15360", "to next"); set(17, 1920); H.eq(rows[3].act .. " " .. rows[3].pos, "5 1920"); set(16, 12); H.eq(rows[3].act .. " " .. rows[3].pos, "12 1920", "the time stays"); H.eq(pic.mix.clip.one.row[2] .. " " .. pic.mix.clip.one.row[3], "12 1920")
  set(19, 0); H.eq(rows[1].act .. " " .. rows[9].act .. " " .. rows[9].pos, "12 12 1920", "all rows"); set(20, 0); H.eq(rows[1].act + rows[3].act + rows[9].act, 0)
  set(21, 0); H.eq(rows[3].snap, 1); H.eq(pic.mix.clip.one.row[5], 1); set(22, 0); H.eq(rows[3].snap, 0)
  at = { 155, 4 }; go(40); H.eq(one("clip"), nil, "a row alone"); H.eq(pic.mix.clip.one.r, 4); set(21, 0, 0); H.eq(rows[4].snap, 1)
  at = { 155, 5 }; go(40); H.eq(pic.mix.clip.one.row[6], ("x"):rep(31), "a name cut in the middle of a character"); at = { 155, 6 }; go(40); H.eq(pic.mix.clip.one.row[6], "Stra\xC3\x9Fe \xC3\xA4")
  -- the arrangement
  at = { 0, 0 }; go(40); H.eq(one("arr"), "0 0 15360 1 8670 23040 4 960", "loop and punch in pulses"); set(12, 1); H.eq(loop, true); H.eq(pic.mix.clip.one.arr[1], 1); set(6, 3840); set(5, 960); H.eq(arr[1] .. " " .. arr[2], "960 3840"); set(5, 3840); H.eq(arr[1], 960)
  set(13, 0); H.eq(arr[3], 0); set(14, 3840 + 960 + 5); H.eq(log[#log], "in 2 2 5"); set(15, 7680); H.eq(log[#log], "in 2 2 5", "not before punch in"); H.eq(pic.mix.say[2], "Punch in has to be before punch out."); set(15, 11520); H.eq(log[#log], "out 4 1 0")
  n = #sent + #log; set(0, 1); set(24, 5); H.eq(#sent + #log, n, "neither a clip nor a row"); at = { 2, 3 }; go(20); set(12, 0); H.eq(loop, true, "and the other way round")
  E.engineMode.CurrentPopup.value = "Something"; set(0, 1); H.eq(#sent + #log, n, "a window is open: hands off"); E.engineMode.CurrentPopup.value = nil
  old = true; go(100); H.eq(one("clip") or one("row"), nil, "an older plugin"); set(0, 1); old = false; at = nil; for _ = 1, 4 do go(50) end H.eq(pic.mix.clip.one, nil, "nobody looks at it")
  H.eq(w.S.qjson.decode('["A\\u0041\\u00e4\\u20ac\\ud83d\\ude00"]')[1], "AA\xC3\xA4\xE2\x82\xAC\xF0\x9F\x98\x80", "escaped letters, without the library utf8")
  H.eq(w.S.web.mix.clip.bad, nil, "none in the panel"); H.eq(w.errors(), nil, "no errors"); H.eq(w.S.web.err, nil, "none in the live part")
end)

H.test("Q-Link layouts: the names tell the screen, order, labels and turns follow", function()
  local ql, pic = {}, nil
  local SCREENS = { a = { "Cutoff", "Reso", "Env", "Drive", "Atk", "Dec" }, b = { "Zoom", "Scroll", "Swing", "Snap" }, c = { "Cutoff", "Width" }, none = {} }
  for i = 0, 15 do ql[i] = MM.qlink({ name = "", text = "", pos = 10 + i, follow = true, natext = function(q, o) q.ValueString.value = math.floor(o.pos) .. " ms" end }) end
  local function screen(s) for i = 0, 15 do local n = SCREENS[s][i + 1] or ""; ql[i].TargetName.value = n; ql[i].ValueString.value = n ~= "" and (10 + i) .. " ms" or "" end end
  local lib = MM.page(function(t) pic = J.decode(t) end)
  local w = pair({ ntracks = 14, qlinks = ql, lib = lib })
  local function at(i, name) return { name = name, at = i } end
  local L = { format = "oxie16-qlayout", version = 1, pages = {
    { id = "A", match = { anchors = { at(0, "Cutoff"), at(1, "Reso") } }, names = { "Cutoff", "Reso", "Env", "Drive", "Atk", "Dec" },
      slots = { { e16 = 0, from = { index = 3 }, label = "DRV", color = "#FF0000" }, { e16 = 3, from = { index = 0 } }, { e16 = 4, from = { index = 4 }, hidden = true } } },
    { id = "B", match = { anchors = { at(0, "Zoom"), at(1, "Scroll") } }, slots = { { e16 = 12, from = { index = 0 } }, { e16 = 0, from = { index = 12 } } } },
    { id = "P", mode = "project2", match = { anchors = {} }, slots = { { e16 = 14, from = { index = 0 } }, { e16 = 0, from = { index = 14 } }, { e16 = 15, from = { index = 5 } }, { e16 = 5, from = { index = 15 } } } },
  } }
  screen("a"); w.page(16); w.ticks(330)
  H.eq(w.cell(0), "Cut ", "without a file: as before"); local before = {}; for _, c in ipairs(pic.cells) do before[c.q] = c.c end
  w.S.mp.layouts(require_json(L)); w.ticks(60)
  H.eq(w.cell(0), "DRV ", "moved, own label"); H.eq(w.cell(3), "Cut ", "swapped"); H.eq(w.cell(1), "Reso", "stays"); H.eq(w.cell(4):match("%S"), nil, "left dark"); H.eq(w.cell(5), "Dec ", "the rest stays")
  H.eq(w.m.boundat(0), 3, "turns go there too"); H.eq(w.m.boundat(3), 0); H.eq(w.m.boundat(4), nil, "dark: no turns"); H.eq(w.m.boundat(1), 1)
  w.turn(0, 2); w.ticks(30); H.eq(ql[3].ValueString.value ~= "13 ms", true, "the turned one"); H.eq(w.title(), "DRV " .. ql[3].ValueString.value, "title"); H.eq(ql[0].ValueString.value, "10 ms", "not the other")
  H.eq(pic.lay, "A", "the editor hears it"); H.eq(pic.cells[1].q, 4, "live picture"); H.eq(pic.cells[1].c, 0xFF0000, "own colour"); H.eq(pic.cells[5].k, "dark"); for _, c in ipairs(pic.cells) do if c.q and c.q ~= 4 and c.l:match("%S") then H.eq(c.c, before[c.q], "colour of Q-Link " .. c.q .. " moved along") end end; H.eq(pic.q[4][3], "Driv", "automatic label for the editor"); H.eq(pic.q[4][1], "Drive")
  screen("none"); w.ticks(4); screen("b"); w.ticks(24); w.mark(); w.ticks(90)
  H.eq(w.cell(12), "Zoom", "another screen, another layout"); H.eq(w.cell(0):match("%S"), nil); H.eq(w.cell(1), "Scro"); H.eq(w.m.boundat(12), 0); H.eq(w.m.boundat(0), 12); H.eq(w.m.boundat(4), 4, "turns are back"); H.eq(pic.lay, "B")
  for _, x in ipairs(w.texts) do H.eq(x.s:match("DRV"), nil, "no label of the screen before") end
  screen("c"); w.ticks(120); H.eq(w.cell(0), "Cut ", "a screen nobody arranged: the MPC's order"); H.eq(w.cell(1), "Widt"); H.eq(w.m.boundat(0), 0); H.eq(pic.lay, "")
  SCREENS.a[4] = "Other"; screen("a"); w.ticks(120); H.eq(w.cell(0), "Othe", "a label belongs to its parameter"); H.eq(w.cell(3), "Cut ")
  SCREENS.a[4] = "Drive"; screen("a"); w.ticks(120); H.eq(w.cell(0), "DRV ")
  -- one Q page after the other: another mode, another layout, the bindings follow
  w.page(12); w.ticks(120); H.eq(w.cell(14), "Cut ", "Project 2 has its own"); H.eq(w.m.boundat(14), 0); H.eq(w.m.boundat(0), 14); H.eq(w.m.boundat(3), 3)
  w.page(15); w.ticks(120); H.eq(w.cell(0), "Cut ", "Track has none"); H.eq(w.m.boundat(14), 14)
  H.eq(w.dropped, 0, "nothing lost on the wire")
  -- hybrid cells: tracks 1-14, encoders 15 and 16 show places 15 and 16 of the Project 2 layout
  w.page(13); w.ticks(120); H.eq(w.cell(13), "T14 "); H.eq(w.cell(14), "Cut ", "mirror cell"); H.eq(w.cell(15), "Dec "); H.eq(w.m.boundat(15), 5); H.eq(w.m.boundat(0), nil)
  w.m.tracks[14] = MM.track("New", 0.5, 0xFF0000); w.ticks(120); H.eq(w.cell(14), "New ", "a track comes first"); H.eq(w.m.boundat(14), nil); w.m.tracks[14] = nil
  -- a mapped page: "Q-Link 1" is place 1
  local mp = map(); mp.pages[#mp.pages + 1] = { id = "q", e16page = 2, title = "Q", qlinkMode = "screen", slots = { { e16 = 8, source = { type = "qlink", index = 1 } }, { e16 = 9, source = { type = "qlink", index = 5 } }, slot(5, "track", 2, "volume") } }
  w.load(mp); w.page(2); w.ticks(120); H.eq(w.cell(8), "DRV ", "place 1 of the layout"); H.eq(w.m.boundat(8), 3); H.eq(w.cell(9):match("%S"), nil, "place 5 is dark"); H.eq(w.m.boundat(9), nil); H.eq(w.cell(5), "TR2 ")
  screen("b"); w.ticks(120); H.eq(w.cell(8):match("%S"), nil, "place 1 is empty there")
  screen("a"); w.ticks(120); H.eq(w.cell(8), "DRV "); w.turn(8, 1); w.ticks(20); H.eq(w.title():match("^Drive %d+ ms$") ~= nil, true, "title")
  -- files
  w.page(16); w.ticks(120); w.S.mp.layouts("{ nonsense"); w.ticks(120); H.eq(w.cell(0), "DRV ", "a broken file changes nothing"); H.eq(pic.qb ~= "", true, "but the editor hears it")
  L.pages[1].slots = { { e16 = 1, from = { index = 0 } }, { e16 = 0, from = { index = 1 } } }; w.S.mp.layouts(require_json(L)); w.ticks(120); H.eq(w.cell(1), "Cut ", "a new file counts at once"); H.eq(w.cell(4), "Atk "); H.eq(w.m.boundat(4), 4); H.eq(pic.qb, "")
  w.S.mp.layouts('{"format":"oxie16-qlayout","version":1,"pages":[]}'); w.ticks(120); H.eq(w.cell(0), "Cut ", "no layouts"); H.eq(w.m.boundat(0), 0)
  w.S.mp.layouts(nil); w.ticks(20); H.eq(w.cell(0), "Cut ", "no file"); H.eq(w.errors(), nil, "no errors")
end)

H.test("the page picker shows the names of the mapping", function()
  local m = map(); m.pages[1].short = "VOL"; m.pages[4].short = "MIX 1"
  local w = pair(); w.ticks(60); w.load(m); w.ticks(60)
  H.eq(table.concat({ w.e.pageNames[13], w.e.pageNames[9], w.e.pageNames[5], w.e.pageNames[6] }, ","), "VOL,PAN 1-16,SEND 1,MIX 1", "short name, else the title")
  m.pages[4].short = "NEW"; w.page(16); w.load(m); w.ticks(60); H.eq(w.e.pageNames[6], "NEW", "a change arrives on a built-in page too")
  w.e.pageNames = {}; w.ticks(820); H.eq(w.e.pageNames[13], "VOL", "repeated, so a lost one heals")
  w.S.mp.apply(nil, {}); w.ticks(60); H.eq(next(w.e.pageNames), nil, "without a mapping the built-in names are back"); H.eq(w.errors(), nil, "no errors")
end)

H.test("meters: tracks past 16, submixes and outputs on one page", function()
  local w = pair({ ntracks = 20 })
  w.load(map({ pages = { { id = "a", e16page = 13, title = "M", slots = { slot(0, "track", 18, "volume"), slot(1, "output", 1, "volume"), slot(2, "submix", 1, "volume"), slot(3, "track", 18, "pan", { meter = false }) } } } }))
  w.ticks(20)
  local e = w.e
  local lit = #e.lit(13)
  w.m.cc(15, 100, 1)
  -- the meter sources are the caches of the built-in code: feed one through a fake registry
  local blocks, old = 0, package.loadlib
  w.m.env.package = { loadlib = function(_, sym) if sym == "oxie16_meter_read" then return function()
    blocks = blocks + 1
    local v = { 0x4F584D31, 1, 7, blocks, 500000, 17, 0 }
    for i = 8, 242 do v[i] = (i - 3) % 5 == 3 and -1 or 0 end
    return table.unpack(v, 1, 242)
  end end end }
  w.ticks(80); package.loadlib = old
  H.eq(w.m.last(9, 0) and w.m.last(9, 0) > 60, true, "track 18 meters"); H.eq(w.m.last(9, 3) or 0, 0, "a cell without a meter gets none")
  H.eq(#e.lit(13) > lit, true, "and the ring shows it"); w.turn(0, 2); w.ticks(4); H.almost(w.m.tracks[17].Volume.value, 9102 / 16383, "track 18 is driven", 1e-3); H.eq(w.errors(), nil, "no errors")
end)

H.test("the file comes through the bridge, a change is noticed, a broken file changes nothing", function()
  local file
  local lib = MM.lib({ read = function() return file end })
  local w = pair({ lib = lib }); w.ticks(120)
  H.eq(next(w.S.mp.pages), nil, "no file")
  file = require_json(map()); w.ticks(120); H.eq(w.title(), "VOLUME 1-16", "appears within two seconds")
  file = require_json(map()):gsub("VOLUME 1%-16", "MY FADERS"); w.ticks(120); H.eq(w.title(), "MY FADERS", "and follows a change")
  file = file:sub(1, 200); w.ticks(120); H.eq(w.title(), "MY FADERS", "half a file: the last good one stays")
  file = require_json(map()):gsub('"index":1,', '"index":999,'):gsub('"index":1}', '"index":999}'); w.ticks(120)
  H.eq(next(w.S.mp.pages), nil, "impossible channels: those pages are skipped"); H.eq(w.title() == "VOLUME 1-16", true, "the built-in page works")
  file = nil; w.ticks(120); H.eq(w.errors(), nil, "no errors")
end)

H.test("the starter mapping of the editor loads completely", function()
  local f = assert(io.open("tests/mapping_vectors.json", "rb")); local v = J.decode(f:read("a")); f:close()
  local w = pair(); w.load(v.map); w.ticks(60)
  local n = 0
  for p in pairs(w.S.mp.pages) do n = n + 1; w.page(p); w.ticks(20); H.ne(w.title(), "", "page " .. p) end
  H.eq(n, #v.map.pages, "every page"); H.eq(w.dropped, 0, "nothing lost"); H.eq(w.errors(), nil, "no errors")
end)

-- ---------------------------------------------------------------- quick learn
-- An MPC with the Sidekick add-in: its commands take effect 3 ticks later, panel.json shows the state after that.
-- order "touch": LEARN waits for a control after the Q-Link was touched; order "control": it takes the control moved
-- last when a Q-Link is touched. With Add off a touch clears the Q-Link, as on the device.
-- DIRECT: the meter plugin asks the MPC itself (cmd 30-32), no add-in there. Every test of it runs both ways.
local DIRECT = false
local function both(name, fn)
  for _, direct in ipairs({ false, true }) do
    H.test(name .. (direct and " (without Sidekick)" or ""), function() DIRECT = direct; fn(); DIRECT = false end)
  end
end
local function learner(o)
  o = o or {}
  local direct = DIRECT and not o.old and not o.none
  local d = { learn = false, add = false, range = true, beh = "toggle", mode = 0, q = nil, slots = {}, todo = {}, cmds = {} }
  local ql, w = {}, nil
  local EMPTY = { track = "", name = "", id = 2147483647 }
  for i = 0, 15 do
    ql[i] = MM.qlink({ name = "", text = "5 %", pos = 64 })
    d.slots[i] = i < 12 and { { track = "T" .. i, name = "Param " .. string.char(65 + i), id = 100 + i } } or { EMPTY }
  end
  local function names()
    for i = 0, 15 do
      local n = {}
      for _, a in ipairs(d.slots[i]) do if a ~= EMPTY then n[#n + 1] = a.name end end
      ql[i].TargetName.value = #n > 1 and n[1] .. " +" .. #n - 1 or n[1] or ""
    end
  end
  local function assign(i, a)
    if d.slots[i][1] == EMPTY then d.slots[i] = {} end
    table.insert(d.slots[i], a); names()
  end
  for i = 0, 15 do
    ql[i].Touch = function()
      d.touches = (d.touches or 0) + 1
      if not d.learn then return end
      d.sel = i
      if not d.add then d.slots[i] = { EMPTY }; names() end
      if o.order == "control" and d.moved then assign(i, d.moved); d.moved = nil end
    end
  end
  function d.move(name, id)
    local a = { track = "Synth", name = name, id = id }
    if not d.learn then return end
    if o.order == "control" then d.moved = a elseif d.sel then assign(d.sel, a) end
  end
  local function run(c)
    local a, b = c:match("^qlink learn (%S+) ?(.*)$")
    if c:match("^qlink mode ") then d.mode = tonumber(c:match("%d+"))
    elseif a == "on" or a == "off" then d.learn = a == "on"; d.sel, d.moved = nil, nil
    elseif a == "add" then d.add = b == "on"
    elseif a == "range" then d.range = b == "on"
    elseif a == "behaviour" then d.beh = b
    elseif a == "select" then d.q = tonumber(b) > 0 and tonumber(b) - 1 or nil
    elseif a == "remove" then
      local i, t = b:match("(%d+) (%d+)"); i, t = tonumber(i) - 1, tonumber(t)
      assert(d.slots[i][t], "no such assignment"); table.remove(d.slots[i], t); names()
      if #d.slots[i] == 0 then d.slots[i] = { EMPTY } end
    else error("unknown command " .. c) end
  end
  local function panel()
    local t = {}
    for _, a in ipairs(d.q and d.slots[d.q] or {}) do t[#t + 1] = string.format('{"track":"%s","name":"%s","param":%d,"type":257,"in":[0,1],"range":[0,1],"curve":1,"flip":0,"toggle":0}', a.track, a.name, a.id) end
    return string.format('{"version":"1","bank":1,"mode":%d,"mode_exact":true,"learn":%s,"learn_add":%s,"learn_range":%s,"learn_behaviour":"%s","learn_clear":%s,"qmode_enum":1,"momentary":[0,0],"assign":%s,"t":%d}\n',
      d.mode, tostring(d.learn), tostring(d.add), tostring(d.range), d.beh, o.old and "null" or "true", d.q and '{"q":' .. d.q .. ',"targets":[' .. table.concat(t, ",") .. "]}" or "null", w.t)
  end
  names(); d.assignNames = names
  local ENUM, MODES = { [15] = 0, [4] = 1, [12] = 2, [5] = 3 }, { [0] = 15, 4, 12, 5 }
  local BEH = { none = 0, toggle = 1, trigger = 2, [0] = "none", "toggle", "trigger" }
  local function vst(cmd, a, b, c, e)
    if cmd == 0 then return 1, 2, 0, 0, 0 end
    if cmd == 30 then
      d.asked = (d.asked or 0) + 1
      if d.asked < 4 then return -2, 0, 0, 0, 0 end
      local x = (ENUM[d.mode] or 8) | (d.learn and 256 or 0) | (d.add and 512 or 0) | (d.range and 1024 or 0) | BEH[d.beh] << 12
      return 1, x, a >= 0 and (ENUM[d.mode] or 0) > 0 and #d.slots[a] or -1, 0, 0
    elseif cmd == 31 then
      local t = d.slots[a][b + 1]
      if t then return 1, t.id, 257, #t.track * 4096, 0 end
      return -3, 0, 0, 0, 0
    elseif cmd == 32 then
      if a == 0 then d.cmds[#d.cmds + 1] = "qlink mode " .. MODES[b]; run(d.cmds[#d.cmds])
      elseif a == 5 then assert(d.slots[b][c + 1].id == e, "another assignment"); run("qlink learn remove " .. b + 1 .. " " .. c + 1)
      else d.cmds[#d.cmds + 1] = "qlink learn " .. (a == 4 and "behaviour " .. BEH[b] or (({ "", "add ", "range " })[a] .. (b == 1 and "on" or "off"))); run(d.cmds[#d.cmds]) end
      return 1, 0, 0, 0, 0
    end
  end
  local lib = MM.lib({ call = direct and vst or nil,
    read = function(path) if path:find("panel.json", 1, true) and not o.none then return panel() end end,
    write = function(_, t) local line = t:match("%d+ ([^\n]*)\n$"); d.cmds[#d.cmds + 1] = line; d.todo[#d.todo + 1] = { at = w.t + 3, c = line } return true end })
  w = pair({ ntracks = o.ntracks or 16, qlinks = ql, lib = lib, delay = 2 })
  function d.run(n) for _ = 1, n do while d.todo[1] and d.todo[1].at <= w.t do run(table.remove(d.todo, 1).c) end w.ticks(1) end end
  function d.down(k) w.e.press(16 + FLIP[k + 1]) end
  function d.up(k) w.e.release(16 + FLIP[k + 1]) end
  function d.is(i) local t = {}; for _, a in ipairs(d.slots[i]) do t[#t + 1] = a.name end return table.concat(t, ",") end
  function d.clean(what) H.eq(d.learn, false, what .. ": LEARN is off"); H.eq(d.add, false, what .. ": Add as before"); H.eq(d.range, true, what .. ": Range as before"); H.eq(d.beh, "toggle", what .. ": Toggle as before"); H.eq(w.errors(), nil, "no errors") end
  d.run(60)
  return d, w
end
local function label(w, k) return (w.cell(k):gsub("%s", "")) end

for _, order in ipairs({ "touch", "control" }) do
  both("quick learn, " .. order .. " first: hold, move a control, let go", function()
    local d, w = learner({ order = order })
    w.page(11); d.run(120)
    d.down(2); d.run(60)
    H.eq(d.learn, true, "LEARN is on"); H.eq(w.title(), "LEARN: MOVE A CONTROL", "the E16 says so"); H.eq(d.is(2), "Param C", "holding alone changes nothing")
    w.turn(2, 3); w.turn(5, 3); d.run(10); H.eq(d.learn, true, "a slip on the knob does no harm")
    d.move("Shimmer Amount", 7); d.run(20); if order == "touch" then H.ne(w.title(), "LEARN: MOVE A CONTROL", "the MPC has it: the E16 says so") end
    d.up(2); d.run(200)
    H.eq(d.is(2), "Shimmer Amount", "one encoder, one parameter"); H.eq(label(w, 2), "Shim", "its label"); H.eq(w.title():match("^Shimmer Amo") ~= nil, true, "its title: " .. w.title()); d.clean("after")
    d.down(13); d.run(60); d.move("Reso", 8); d.run(5); d.up(13); d.run(120)
    H.eq(d.is(13), "Reso", "an empty one, let go quickly"); H.eq(label(w, 13), "Reso"); d.clean("empty")
    d.down(3); d.run(60); d.up(3); d.run(120); H.eq(d.is(3), "Param D", "held by accident: nothing lost"); d.clean("accident")
    d.down(4); d.run(60); d.move("One", 9); d.run(10); if order == "touch" then d.move("Two", 10); d.run(10); d.up(4); d.run(160); H.eq(d.is(4), "Two", "two controls moved: the last one counts") else d.up(4); d.run(160); H.eq(d.is(4), "One") end
    d.clean("two")
  end)
end

both("quick learn stays out of the way", function()
  local d, w = learner()
  local function learned() for _, c in ipairs(d.cmds) do if c == "qlink learn on" then return true end end return false end
  w.page(16); d.run(120); d.down(2); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "Screen has no LEARN")
  w.page(9); d.run(60); d.down(2); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "nor has a pan page")
  w.page(11); d.run(120); d.down(2); d.run(10); w.turn(2, 1); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "push and turn is fine, not LEARN")
  d.down(2); d.run(5); d.up(2); d.run(60); H.eq(learned(), false, "a short press is a press")
  d.learn = true; d.down(2); d.run(120); d.up(2); d.run(60); H.eq(learned(), false, "somebody is learning on the MPC: hands off"); H.eq(d.learn, true); d.learn = false
  d.down(2); d.run(26); w.turn(2, 1); d.run(3); w.turn(2, 1); d.run(60); d.up(2); d.run(120); H.eq(d.is(2), "Param C", "turned while LEARN was coming on"); d.clean("turned")
  for _, o in ipairs({ { old = true }, { none = true } }) do
    d, w = learner(o); w.page(11); d.run(120); d.down(2); d.run(200); H.ne(w.title(), "LEARN: MOVE A CONTROL"); d.up(2); d.run(60); H.eq(learned(), false, "add-in too old or not there"); H.eq(w.errors(), nil, "no errors")
  end
end)

both("quick learn always ends: other page, E16 gone, script stopped, lossy wire", function()
  local d, w = learner()
  w.page(11); d.run(120); d.down(2); d.run(60); d.move("Cutoff", 7); d.run(3); w.page(9); d.run(120); d.clean("page"); d.up(2); d.run(60)
  w.page(11); d.run(120); d.down(3); d.run(60); H.eq(d.learn, true)
  local up = w.up; w.up = setmetatable({}, { __newindex = function() end }); d.run(150); d.clean("E16 gone"); w.up = up; d.up(3); d.run(120)
  d.down(3); d.run(60); H.eq(d.learn, true); w.S.OnUnload(); for _ = 1, 5 do w.t = w.t + 1 end; d.run(1); d.clean("unload")
  d, w = learner(); w.page(11); d.run(120); w.loss = 0.2
  for r = 1, 8 do d.down(r); d.run(70); d.move("New " .. r, 200 + r); d.run(20); d.up(r); d.run(160); H.eq(#d.slots[r], 1, "one assignment"); H.eq(d.learn, false, "off") end
  w.loss = 0; d.run(60); d.clean("loss")
end)

both("quick learn on mapped pages, in the hybrid filling and with a layout", function()
  local d, w = learner({ ntracks = 12 })
  w.load({ format = "oxie16-mapping", version = 1, pages = { { id = "a", e16page = 13, title = "MIXED", qlinkMode = "project1", fallback = { type = "qlink", mode = "project1" },
    slots = join(row(0, "track", 1, "volume", { hold = { action = "toggleSolo" } }, 8), { { e16 = 8, source = { type = "qlink", index = 1 } }, { e16 = 9, source = { type = "qlink", index = 2 }, hold = { action = "gotoPage", page = "b" } } }, row(12, "track", 13, "volume", nil, 4)) },
    { id = "b", e16page = 9, title = "PAN", slots = row(0, "track", 1, "pan", nil, 8) } } })
  d.run(400)
  H.eq(label(w, 8), "A", "Q-Link 1"); d.down(8); d.run(60); H.eq(w.title(), "LEARN: MOVE A CONTROL"); d.move("Drive", 7); d.run(10); d.up(8); d.run(160)
  H.eq(d.is(0), "Drive"); H.eq(label(w, 8), "Driv"); d.clean("chosen Q-Link")
  d.down(13); d.run(60); d.move("Delay", 8); d.run(10); d.up(13); d.run(160); H.eq(d.is(13), "Delay", "a missing track's empty place"); H.eq(label(w, 13), "Dela"); d.clean("filling")
  d.down(1); d.run(60); d.up(1); d.run(60); H.eq(d.learn, false); H.eq(w.m.tracks[1].Solo.value, true, "a channel keeps its hold")
  d.down(9); d.run(60); d.up(9); d.run(60); H.eq(w.e.pg, 9, "a hold action goes first"); H.eq(d.is(1), "Param B")
  d, w = learner({ ntracks = 12 }); d.run(300); w.page(13); d.run(120)                      -- the built-in VOL A mirror
  d.down(14); d.run(60); d.move("Echo", 9); d.run(10); d.up(14); d.run(200); H.eq(d.is(14), "Echo"); H.eq(label(w, 14), "Echo"); d.clean("VOL A")
  d, w = learner(); w.S.mp.layouts(require_json({ format = "oxie16-qlayout", version = 1, pages = { { id = "p", mode = "project1", slots = { { e16 = 0, from = { index = 5 } }, { e16 = 5, from = { index = 0 } } } } } }))
  w.page(11); d.run(160); H.eq(label(w, 0), "F", "swapped by the layout"); d.down(0); d.run(60); d.move("Wet", 11); d.run(10); d.up(0); d.run(160); H.eq(d.is(5), "Wet", "the Q-Link behind the encoder"); H.eq(d.is(0), "Param A"); H.eq(label(w, 0), "Wet"); d.clean("layout")
end)

both("another mode chosen on the MPC takes the E16 to the page of that mode", function()
  local d, w = learner()
  local function modes() local n = 0; for _, c in ipairs(d.cmds) do if c:match("^qlink mode") then n = n + 1 end end return n end
  w.page(11); d.run(200)
  for _, x in ipairs({ { 5, 15, "TRACK" }, { 12, 12, "PROJECT 2" }, { 15, 16, "SCREEN" }, { 4, 11, "PROJECT 1" } }) do
    d.mode = x[1]; d.run(200); H.eq(w.e.pg, x[2], "page of mode " .. x[1]); H.eq(w.title(), x[3]); H.eq(d.mode, x[1], "and the MPC stays there")
  end
  d.down(2); d.run(60); d.move("Drive", 7); d.run(10); d.up(2); d.run(200); H.eq(d.is(2), "Drive", "quick learn works there"); d.clean("learn")
  d.mode = 1; d.run(200); H.eq(w.e.pg, 11, "a mode without a page: nothing moves")
  w.page(9); d.run(60); d.mode = 5; d.run(200); H.eq(w.e.pg, 9, "nor on a page without Q-Links"); w.page(12); d.run(200); H.eq(w.e.pg, 12, "a page chosen on the E16 stays"); H.eq(d.mode, 12)
  w.loss = 0.3; d.mode = 5; d.run(300); w.loss = 0; H.eq(w.e.pg, 15, "lossy wire")
  local n = modes(); d.run(500); H.eq(modes(), n, "no ping-pong"); H.eq(w.errors(), nil, "no errors")
  -- the same with pages of a mapping, on other numbers
  local pages = {}
  for p, x in pairs({ [3] = "project1", [7] = "project2", [2] = "track", [8] = "screen" }) do
    local s = {}
    for i = 0, 15 do s[#s + 1] = { e16 = i, source = { type = "qlink", index = i + 1 } } end
    pages[#pages + 1] = { id = "q" .. p, e16page = p, title = "MY " .. x:upper(), qlinkMode = x, slots = s }
  end
  pages[#pages + 1] = { id = "mix", e16page = 13, title = "MIXED", slots = row(0, "track", 1, "volume", nil, 16), fallback = { type = "qlink", mode = "project2" } }
  for _, p in ipairs({ 11, 12, 15, 16 }) do pages[#pages + 1] = { id = "x" .. p, e16page = p, title = "X", slots = row(0, "track", 1, "pan", nil, 16) } end
  d, w = learner({ ntracks = 12 }); w.load({ format = "oxie16-mapping", version = 1, pages = pages }); d.run(300)
  w.page(3); d.run(200); H.eq(d.mode, 4)
  for _, x in ipairs({ { 5, 2, "MY TRACK" }, { 12, 7, "MY PROJECT2" }, { 15, 8, "MY SCREEN" }, { 4, 3, "MY PROJECT1" }, { 5, 2, "MY TRACK" } }) do
    d.mode = x[1]; d.run(200); H.eq(w.e.pg, x[2], "mapped page of mode " .. x[1]); H.eq(w.title(), x[3]); H.eq(d.mode, x[1])
  end
  d.down(3); d.run(60); H.eq(w.title(), "LEARN: MOVE A CONTROL"); d.move("Wet", 7); d.run(10); d.up(3); d.run(200); H.eq(d.is(3), "Wet", "quick learn right after"); d.clean("mapped")
  n = modes(); d.run(500); H.eq(modes(), n, "no ping-pong here either")
  w.page(13); d.run(200); d.mode = 4; d.run(200); H.eq(w.e.pg, 13, "a mixed page stays"); H.eq(w.errors(), nil, "no errors")
end)

H.test("a Q-Link's ring looks the same on every page, built-in or mapped, whatever the page number", function()
  local function rings(w, k)
    local t = {}
    for led = 1, 16 do local c = w.e.ring[FLIP[k + 1]][led]; t[led] = c and table.concat({ c[1], c[2], c[3] }, ",") or "0,0,0" end
    return table.concat(t, " ")
  end
  for _, pos in ipairs({ 0, 30, 64, 127 }) do
    local ql = {}
    for i = 0, 15 do ql[i] = MM.qlink({ name = "Reverb Mix", text = "5 %", pos = pos }) end
    local w = pair({ ntracks = 12, qlinks = ql }); w.ticks(400); w.page(12); w.ticks(150)
    local want = rings(w, 13)
    w.page(13); w.ticks(150); H.eq(w.cell(13), w.cell(14)); H.eq(rings(w, 13), want, "built-in VOL A, value " .. pos)
    local pages = {}
    for _, p in ipairs({ 13, 14, 9, 10, 5 }) do pages[#pages + 1] = { id = "p" .. p, e16page = p, title = "P", slots = row(0, "track", 1, "volume", nil, 16), fallback = { type = "qlink", mode = "project2" } } end
    w.load(map({ pages = pages }))
    for _, p in ipairs({ 13, 14, 9, 10, 5 }) do w.page(p); w.ticks(150); H.eq(rings(w, 13), want, "mapped page " .. p .. ", value " .. pos) end
    H.eq(w.errors(), nil, "no errors")
  end
end)

both("a hybrid page can keep the Q-Links opened last instead of a fixed mode", function()
  local d, w = learner({ ntracks = 12 })
  local function hybrid(id, p, mode) return { id = id, e16page = p, title = id, fallback = { type = "qlink", mode = mode }, slots = row(0, "track", 1, "volume", nil, 16) } end
  w.load({ format = "oxie16-mapping", version = 1, pages = { hybrid("LAST", 13, "last"), hybrid("FIXED", 14, "project2"), { id = "s", e16page = 5, title = "PAN", slots = row(0, "track", 1, "pan", nil, 8) } } })
  d.slots[12] = { { track = "a", name = "Wobble", id = 5 } }; d.assignNames()
  local function modes() local n, last = 0, nil; for _, c in ipairs(d.cmds) do if c:match("^qlink mode") then n = n + 1; last = c end end return n, last end
  d.run(300)
  for _, p in ipairs({ { 15, 5 }, { 11, 4 }, { 14, 12 } }) do                                -- Track, Project 1, another hybrid page
    w.page(p[1]); d.run(120); local n = modes(); H.eq(d.mode, p[2], "mode of page " .. p[1])
    w.page(5); d.run(60); w.page(13); d.run(160)
    H.eq(modes(), n, "opening the page sends no mode"); H.eq(d.mode, p[2], "the MPC stays there"); H.eq(w.title(), "LAST"); H.eq(label(w, 12), "Wobb", "and its Q-Links show"); H.eq(w.m.boundat(12), 12, "and turn"); H.eq(w.S.mp.hybMode(), p[2])
  end
  d.mode = 4; d.run(160); H.eq(w.S.mp.hybMode(), 4, "changed on the MPC itself: noticed")
  d.down(12); d.run(60); d.move("Drive", 7); d.run(10); d.up(12); d.run(200); H.eq(d.is(12), "Drive", "quick learn works there"); d.clean("last")
  d.mode = 15; d.run(160); d.down(12); d.run(60); H.eq(d.learn, false, "but not in Screen"); d.up(12); d.run(30)
  w.page(14); d.run(120); H.eq(d.mode, 12, "a fixed page still switches")
  d.mode = 5; d.run(120); H.eq(w.e.pg, 14, "a mapped page stays when the MPC switches"); d.down(13); d.run(60); d.move("Decay", 9); d.run(10); d.up(13); d.run(200); H.eq(d.is(13), "Decay", "and learns what it shows"); d.clean("switched")
  w.page(5); d.run(60); w.page(14); d.run(120); H.eq(d.mode, 12)
  w.page(13); w.ticks(5); w.page(11); d.run(5); w.page(13); d.run(160); H.eq(d.mode, 4, "quick page changes"); H.eq(w.S.mp.hybMode(), 4); H.eq(w.errors(), nil, "no errors")
  d, w = learner({ ntracks = 12, none = true })                                              -- no add-in: the mode is unknown
  w.load({ format = "oxie16-mapping", version = 1, pages = { hybrid("LAST", 13, "last") } }); d.run(400); H.eq(label(w, 11), "TR12"); d.slots[12] = { { track = "a", name = "Wobble", id = 5 } }; d.assignNames(); d.run(120); H.eq(label(w, 12), "Wobb", "the Q-Links show anyway"); H.eq(w.errors(), nil, "no errors")
end)

H.test("without a file the default mapping counts: rings and turns as before, titles from the template", function()
  local ql = {}
  for i = 0, 15 do ql[i] = MM.qlink({ name = i < 9 and "Par " .. string.char(65 + i) or "", text = i .. " %", pos = i * 8 }) end
  local file
  local lib = MM.lib({ read = function(path) return not path:find("qlinks") and file or nil end })
  local old, new = pair({ ntracks = 12, qlinks = ql, queue = 1000 }),   -- the old code overruns the real queue
    pair({ ntracks = 12, qlinks = ql, lib = lib, default = true })
  local function ring(w, k) local t = {}; for led = 1, 16 do t[led] = table.concat(w.e.ring[FLIP[k + 1]][led], ",") end return table.concat(t, " ") end
  old.ticks(400); new.mark(); new.ticks(400)
  titles(new, function(s) return s == "VOLUME 1-16" or s == "" end)
  local f = assert(io.open("templates/default.json", "rb")); local T = J.decode(f:read("a")); f:close()
  for _, p in ipairs(T.pages) do
    old.page(p.e16page); new.page(p.e16page); old.ticks(200); new.ticks(200)
    H.eq(new.title(), p.title, "title"); H.eq(old.title(), p.title, "the same without the mapping code"); for k = 0, 15 do H.eq(ring(new, k), old.cell(k):match("%S") and ring(old, k) or ("0,0,0 "):rep(15) .. "0,0,0", "ring " .. k + 1 .. " of " .. p.title) end   -- nothing there = dark, the old code left a mark
    for k = 0, 15 do if new.cell(k):match("%S") then H.eq(new.m.boundat(k), old.m.boundat(k), "binding") end; H.eq(new.cell(k):match("%S") ~= nil, old.cell(k):match("%S") ~= nil, p.title .. ": the same encoders in use, " .. k + 1) end
  end
  for _, w in ipairs({ old, new }) do
    w.page(13); w.ticks(80); w.push(0); w.ticks(10); H.eq(w.m.tracks[0].Mute.value, true, "press mutes")
    w.page(9); w.ticks(80); w.turn(1, 5); w.ticks(5); H.ne(w.m.tracks[1].Pan.value, 0.5); w.push(1); w.ticks(10); H.almost(w.m.tracks[1].Pan.value, 0.5, "press centres", 1e-3)
    w.page(6); w.ticks(80); w.m.tracks[2].Send2.value = 0.3; w.ticks(30); w.push(2); w.ticks(10); H.almost(w.m.tracks[2].Send2.value, 0, "press 0%"); w.push(2); w.ticks(10); H.almost(w.m.tracks[2].Send2.value, 1, "press 100%")
    w.page(1); w.ticks(80); w.turn(3, 2); w.ticks(5); w.page(14); w.ticks(80); w.turn(12, -2); w.ticks(5); H.eq(w.errors(), nil, "no errors")
  end
  for i = 0, 15 do for _, n in ipairs({ "Volume", "Pan", "Send1" }) do H.eq(new.m.masters[i][n] and new.m.masters[i][n].value, old.m.masters[i][n] and old.m.masters[i][n].value, "bus " .. i .. " " .. n) end end
  -- a file: its pages count, the rest stays the default; without the file everything is the default again
  file = require_json(map()); new.ticks(120); new.page(13); new.ticks(60); new.push(2, 30); new.ticks(5); H.eq(new.m.tracks[2].Solo.value, true, "the file's page")
  new.page(14); new.ticks(80); H.eq(new.title(), "VOLUME MASTER", "a page it leaves out"); new.page(6); new.ticks(80); H.eq(new.title(), "MIX")
  file = nil; new.ticks(120); H.eq(new.title(), "SEND 2", "file gone"); H.eq(new.errors(), nil, "no errors"); H.eq(new.dropped, 0, "nothing lost")
end)

H.test("without an E16 the second script runs the web page, and only then", function()
  local beat, pic, n, started, todo = 0, nil, 0, 0, nil
  local tracks = {}
  for i = 1, 16 do tracks[i] = MM.track("Track " .. i, 0.5, 0x4080C0); tracks[i].Solo = { value = false } end
  local m = MM.new({ tracks = tracks, ntracks = 16 })
  local o = { beat = true, start = function() started = started + 1 return 3 end }
  local page = MM.page(function(t) pic = J.decode(t); n = n + 1 end, function() local b = todo; todo = nil return b end, o)
  local read = o.read
  o.read = function(path) if path == "/dev/shm/oxie16-script" then return beat and tostring(beat) or nil end return read(path) end
  m.env.package = { loadlib = page }
  m.loadscript("src/OXIE16.lua", true)
  m.onload(); H.eq(m.timerms, 20, "the timer runs")
  for _ = 1, 40 do beat = beat + 50; m.ticks(50) end
  H.eq(started + n, 0, "the script of the E16 lives: nothing is done")
  todo = "=m2.3 9000\n"; m.ticks(200); H.eq(n, 0); H.eq(todo ~= nil, true, "a change is left to the other one")
  m.ticks(900)                                             -- it is gone
  H.eq(started, 1, "the server is started"); H.eq(n > 0, true, "the page gets its picture"); H.eq(pic.on, false, "no E16")
  todo = MM.mixops({ 1, 0, 8 }); m.ticks(100); H.eq(#pic.mix.ch > 0, true, "the mixer has its channels")
  todo = "=m2.3 9000\n"; m.ticks(30); H.almost(m.tracks[3].Volume.value, 9000 / 16383, "the fader moves", 1e-3)
  H.eq(#m.out, 0, "no MIDI"); H.eq(#m.bindops, 0, "the Q-Links stay as they are")
  local was = n
  for _ = 1, 20 do beat = beat + 50; m.ticks(50) end
  H.eq(n - was < 60, true, "the other one is back: it stops"); was = n
  beat = beat + 50; m.ticks(50); H.eq(n, was)
  beat = nil; m.ticks(500); H.eq(n > was, true, "and takes over again"); H.eq(started, 1)
  -- the script of the E16 gives the sign
  local sign, w = {}, nil
  w = pair({ lib = MM.lib({ beat = true, write = function(path, t) if path == "/dev/shm/oxie16-script" then sign[#sign + 1] = t end return true end }) })
  w.ticks(200); H.eq(#sign, 4); H.eq(sign[1] ~= sign[2], true)
end)

H.test("the E16 is unplugged and plugged in again: everything goes on", function()
  for _, how in ipairs({ "loaded again", "only its messages" }) do
    local beats = 0
    local w = pair({ lib = MM.lib({ beat = true, write = function(path) if path == "/dev/shm/oxie16-script" then beats = beats + 1 end return true end }) })
    w.page(16); w.ticks(300)
    local function bound() local n = 0 for ch = 0, 15 do if w.m.boundat(ch) then n = n + 1 end end return n end
    H.eq(bound(), 16, "the Q-Links are bound")
    w.m.unplug(); H.eq(bound(), 0, "nothing is left behind"); H.eq(w.m.stopped, true)
    local b = beats
    if how == "loaded again" then w.m.onload(); H.eq(w.m.stopped, nil, "the timer runs again") end
    w.ticks(600)
    H.eq(w.m.stopped, nil, how); H.eq(beats > b, true, "the sign of life for the second script")
    H.eq(bound(), 16, "bound again, " .. how)
    local out = #w.m.out
    w.page(1); w.ticks(100); H.eq(#w.m.out > out, true, "the E16 gets its page")
  end
end)

H.test("a new layout for the open page leaves nothing of the old one", function()
  local function layout(first)                             -- three tracks from this encoder on
    local slots = {}
    for i = 0, 15 do slots[i + 1] = { e16 = (first + i) % 16, source = { type = "track", index = i + 1 }, turn = { param = "volume" } } end
    return { format = "oxie16-mapping", version = 1, pages = { { id = "a", e16page = 13, title = "VOL", slots = slots } } }
  end
  local w = pair({ ntracks = 3 })
  w.load(layout(0)); w.page(13); w.ticks(200)
  for k = 0, 15 do H.eq(w.cell(k):match("%S") ~= nil, k < 3, "before, encoder " .. k) end
  w.load(layout(12)); w.ticks(200)
  for k = 0, 15 do
    local there = k >= 12 and k < 15
    H.eq(w.cell(k):match("%S") ~= nil, there, "after, encoder " .. k)
    if not there then H.eq(#w.e.lit(FLIP[k + 1]), 0, "its ring, encoder " .. k) end
  end
  w.m.tracks[2] = nil; w.ticks(200); H.eq(w.cell(14):match("%S"), nil, "a deleted track goes too"); H.eq(w.cell(13):match("%S") ~= nil, true)
  H.eq(w.errors(), nil)
end)

H.run()
