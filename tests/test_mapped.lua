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
  function w.load(mp) if mp.slotfile then S.pl.use(require_json(mp.slotfile)) end local a, b = S.mp.parse(require_json(mp)); assert(a, b); S.mp.apply(a, b); collect() end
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
  local modes, due, mode = {}, nil, 0                       -- mode: the number of the MPC
  local function lib(_, sym)
    return MM.lib({ call = function(cmd, a, b)
      if cmd == 30 then return 1, mode, -1, 0, 0 end
      if cmd ~= 32 or a ~= 0 then return 0, 1, 0, 0, 0 end
      mode = b; modes[#modes + 1] = "qlink mode " .. ({ [0] = 15, 4, 12, 5 })[b]; due = { at = w.t + 18, s = b == 1 and "one" or "two" }
      return 1, 0, 0, 0, 0
    end })(_, sym)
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
  local made = {}; w.S.new.make = function(_, k) made[#made + 1] = k end
  w.push(10, 30); run(40); w.push(14, 30); run(40); H.eq(table.concat(made, " "), "Audio Plugin", "a new track, from a Q-Link and from an empty place")
  w.mark(); w.push(11, 30); run(70)
  H.eq(w.e.pg, 9, "hold opens a page"); H.eq(modes[#modes], "qlink mode 12", "its mode"); H.eq(label(0), "Ptwo", "Q-Link 16 on encoder 1"); H.eq(label(15), "Atwo", "Q-Link 1 on encoder 16"); H.eq(w.m.boundat(3), 12, "bound to Q-Link 13")
  only(w, function(k) return { string.char(65 + 15 - k) .. "two" } end, function(s) return w.t > 0 and s:match("^%d+$") or s:match("^%u%l+$") and s:match("one$") or s:match("^TR%d+$") end)
  w.mark(); w.page(13); run(70); only(w, function(k) return k < 8 and { "TR" .. (k + 1) } or k < 12 and { string.char(65 + k - 4) .. "one" } or { string.char(65 + k) .. "one", "TR13" } end)
  w.mark(); w.page(9); run(70); only(w, function(k) return { string.char(65 + 15 - k) .. "two" } end)
  w.page(16); run(80); H.eq(w.m.boundat(3), 3, "a built-in Q page is not rearranged"); H.eq(w.errors(), nil, "no errors")
end)

H.test("without the layout editor the script starts no web server", function()
  local started, page = 0, nil
  local function lib(_, sym)
    page = page or MM.page(function() end, nil, { noeditor = true, watched = function() return false end, start = function(_, how) if how == "" then started = started + 1 end return 0 end })
    return page(_, sym)
  end
  local w = pair({ ntracks = 12, lib = lib })
  w.load(map()); w.ticks(300)
  H.eq(started, 0); H.eq(w.errors(), nil, "no errors"); H.ne((w.cell(0) or ""):gsub("%s", ""), "", "the E16 has its labels")
end)

H.test("the live view for the editor shows what the E16 shows", function()
  local ql, watched, pic, n, started, page = {}, false, nil, 0, 0, nil
  for i = 0, 15 do ql[i] = MM.qlink({ name = i < 12 and "Param \"" .. string.char(65 + i) .. "\\" or "", text = i .. " %", pos = i * 8, natext = function(q, o) q.ValueString.value = math.floor(o.pos) .. " %" end }) end
  local function lib(_, sym)
    page = page or MM.page(function(t) n = n + 1; pic = J.decode(t) end, nil, { watched = function() return watched end, start = function(_, how) if how == "" then started = started + 1 end return 0 end })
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
    if sym == "live_library_call" then return function(cmd, page, b) if cmd == 0 then return 1, 9, 0, 0, 0 end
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
-- An MPC whose library knows mode and LEARN (cmd 30-32); none = an MPC OS it does not know.
-- order "touch": LEARN waits for a control after the Q-Link was touched; order "control": it takes the control moved
-- last when a Q-Link is touched. With Add off a touch clears the Q-Link, as on the device.
local function learner(o)
  o = o or {}
  local d = { learn = false, add = false, range = true, beh = "toggle", mode = 0, q = nil, slots = {}, cmds = {} }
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
      if not d.add and not d.touched then d.slots[i] = { EMPTY }; names() end
      d.touched = true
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
    elseif a == "on" or a == "off" then d.learn = a == "on"; d.sel, d.moved, d.touched = nil, nil, nil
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
  names(); d.assignNames = names
  local ENUM, MODES = { [15] = 0, [4] = 1, [12] = 2, [5] = 3 }, { [0] = 15, 4, 12, 5 }
  local BEH = { none = 0, toggle = 1, trigger = 2, [0] = "none", "toggle", "trigger" }
  local function vst(cmd, a, b, c, e)
    if cmd == 0 then return 1, 9, 0, 0, 0 end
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
  local lib = MM.lib({ call = not o.none and vst or nil })
  w = pair({ ntracks = o.ntracks or 16, qlinks = ql, lib = lib, delay = 2 })
  function d.run(n) w.ticks(n) end
  function d.down(k) w.e.press(16 + FLIP[k + 1]) end
  function d.up(k) w.e.release(16 + FLIP[k + 1]) end
  function d.is(i) local t = {}; for _, a in ipairs(d.slots[i]) do t[#t + 1] = a.name end return table.concat(t, ",") end
  function d.clean(what) H.eq(d.learn, false, what .. ": LEARN is off"); H.eq(d.add, false, what .. ": Add as before"); H.eq(d.range, true, what .. ": Range as before"); H.eq(d.beh, "toggle", what .. ": Toggle as before"); H.eq(w.errors(), nil, "no errors") end
  d.run(60)
  return d, w
end
local function label(w, k) return (w.cell(k):gsub("%s", "")) end

for _, order in ipairs({ "touch", "control" }) do
  H.test("quick learn, " .. order .. " first: hold, move a control, let go", function()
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

H.test("a hold of 4 seconds clears the Q-Link, and LEARN goes on", function()
  for _, add in ipairs({ false, true }) do
    local d, w = learner()
    d.add = add
    local function clean(what) H.eq(d.learn, false, what .. ": LEARN off"); H.eq(d.add, add, what .. ": Add as before"); H.eq(d.range, true); H.eq(w.errors(), nil, "no errors") end
    w.page(11); d.run(120)
    d.down(2); d.run(170); H.eq(d.is(2), "Param C", "3.4 seconds: still there"); d.up(2); d.run(160); H.eq(d.is(2), "Param C", "let go in time"); clean("in time")
    d.down(2); d.run(250); H.eq(d.is(2), "", "cleared"); H.ne(label(w, 2), "C", "its name is gone"); H.ne(w.title(), "LEARN: MOVE A CONTROL", "the E16 shows that something happened")
    d.run(70); H.eq(w.title(), "LEARN: MOVE A CONTROL", "and goes on"); d.up(2); d.run(200); H.eq(d.is(2), "", "stays cleared"); clean("cleared")
    for i = 0, 15 do if i ~= 2 and i < 12 then H.eq(d.is(i), "Param " .. string.char(65 + i), "the others stay") end end
    d.down(3); d.run(450); d.move("Late", 9); d.run(10); d.up(3); d.run(200); H.eq(d.is(3), "Late", "a control found late"); H.eq(label(w, 3), "Late"); clean("late")
    d.down(4); d.run(60); d.move("Cutoff", 7); d.run(500); H.eq(d.is(4), "Param E,Cutoff", "learned: holding on clears nothing"); d.up(4); d.run(200); H.eq(d.is(4), "Cutoff"); clean("learned")
    local n = d.touches; d.down(13); d.run(450); H.eq(d.touches, n + 1, "an empty one: nothing to clear"); d.up(13); d.run(200); clean("empty")
    for t = 176, 230, 3 do d.down(5); d.run(t); d.up(5); d.run(200); clean("let go after " .. t); if d.is(5) == "" then d.slots[5] = { { track = "T", name = "Param F", id = 105 } }; d.assignNames(); d.run(30) end end
    d.slots[7] = { { track = "A", name = "One", id = 1 }, { track = "B", name = "Two", id = 2 }, { track = "C", name = "Three", id = 3 } }; d.assignNames()
    d.down(7); d.run(420); H.eq(d.is(7), "", "three assignments: all of them"); d.up(7); d.run(200); clean("three")
    d.down(6); d.run(218); w.page(9); d.run(160); clean("page changed"); d.up(6); d.run(30)
  end
  local d, w = learner()                                   -- the E16 goes silent while an encoder is down
  w.page(11); d.run(120); d.down(2); d.run(165)
  local up = w.up; w.up = setmetatable({}, { __newindex = function() end }); d.run(200); H.eq(d.is(2), "Param C", "no answer, nothing cleared"); d.clean("silent"); w.up = up
end)

H.test("select track: by name, by number, the other way, and the mixer channels", function()
  local SEL = { action = "selectTrack" }
  local w = pair({ ntracks = 12 })
  local cur, how, tr, mpc = { value = 0 }, {}, w.m.tracks, w.m.env.mpc
  local byName, byNumber = true, true
  mpc.tracks.currentTrack = { Index = cur }
  mpc.tracks.SetCurrentTrack = function(x)
    how[#how + 1] = x
    if type(x) == "number" then if byNumber then cur.value = x end
    elseif byName then for i = 0, 11 do if tr[i].Name.value == x then cur.value = i return end end end
  end
  mpc.clipMatrix = { SelectTrack = function(i) how[#how + 1] = "clip " .. i; cur.value = i end }
  mpc.masterClipMatrix = { SelectTrack = function(i) how[#how + 1] = "mix " .. i end }
  w.load(map({ pages = { { id = "a", e16page = 13, title = "SEL", slots = join(row(0, "track", 1, "volume", { press = SEL }, 8),
    { slot(8, "submix", 3, "volume", { press = SEL }), slot(9, "return", 2, "pan", { press = SEL }), slot(10, "output", 1, "volume", { press = SEL }), slot(11, "track", 14, "volume", { press = SEL }) },
    { slot(12, "track", 9, "volume", { hold = SEL }) }) } } }))
  w.ticks(400)
  local function press(k, n) how = {}; w.push(k, n); w.ticks(60); return table.concat(how, ",") end
  H.eq(press(4), "Track 5", "once, by its name"); H.eq(cur.value, 4)
  w.push(5); w.ticks(8); H.eq(w.title(), "Track 6 selected", "the title says so"); w.ticks(60)
  H.eq(press(12, 30), "Track 9", "by hold"); H.eq(cur.value, 8)
  byName = false; H.eq(press(2), "Track 3,2", "a firmware that wants the number"); H.eq(cur.value, 2)
  byNumber = false; H.eq(press(1), "Track 2,1,clip 1", "the third way"); H.eq(cur.value, 1); byName, byNumber = true, true
  tr[6].Name.value = "Track 4"; H.eq(press(6), "Track 4,6", "the same name twice"); H.eq(cur.value, 6)
  H.eq(press(8), "mix 2", "a submix"); H.eq(press(9), "mix 9", "a return"); H.eq(press(10), "mix 12", "an output")
  H.eq(press(11), "", "no such track"); mpc.engineMode.CurrentPopup.value = "New Project"; H.eq(press(4), "", "not without a project")
  mpc.engineMode.CurrentPopup.value = "Track Settings"; H.eq(press(4), "Track 5", "over a window of the MPC too")
  H.eq(w.errors(), nil, "no errors")
end)

H.test("quick learn stays out of the way", function()
  local d, w = learner()
  local function learned() for _, c in ipairs(d.cmds) do if c == "qlink learn on" then return true end end return false end
  w.page(16); d.run(120); d.down(2); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "Screen has no LEARN")
  w.page(9); d.run(60); d.down(2); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "nor has a pan page")
  w.page(11); d.run(120); d.down(2); d.run(10); w.turn(2, 1); d.run(60); d.up(2); d.run(60); H.eq(learned(), false, "push and turn is fine, not LEARN")
  d.down(2); d.run(5); d.up(2); d.run(60); H.eq(learned(), false, "a short press is a press")
  d.learn = true; d.down(2); d.run(120); d.up(2); d.run(60); H.eq(learned(), false, "somebody is learning on the MPC: hands off"); H.eq(d.learn, true); d.learn = false
  d.down(2); d.run(26); w.turn(2, 1); d.run(3); w.turn(2, 1); d.run(60); d.up(2); d.run(120); H.eq(d.is(2), "Param C", "turned while LEARN was coming on"); d.clean("turned")
  d, w = learner({ none = true }); w.page(11); d.run(120); d.down(2); d.run(200); H.ne(w.title(), "LEARN: MOVE A CONTROL"); d.up(2); d.run(60); H.eq(learned(), false, "an MPC OS nobody knows"); H.eq(w.errors(), nil, "no errors")
end)

H.test("quick learn always ends: other page, E16 gone, script stopped, lossy wire", function()
  local d, w = learner()
  w.page(11); d.run(120); d.down(2); d.run(60); d.move("Cutoff", 7); d.run(3); w.page(9); d.run(120); d.clean("page"); d.up(2); d.run(60)
  w.page(11); d.run(120); d.down(3); d.run(60); H.eq(d.learn, true)
  local up = w.up; w.up = setmetatable({}, { __newindex = function() end }); d.run(150); d.clean("E16 gone"); w.up = up; d.up(3); d.run(120)
  d.down(3); d.run(60); H.eq(d.learn, true); w.S.OnUnload(); for _ = 1, 5 do w.t = w.t + 1 end; d.run(1); d.clean("unload")
  d, w = learner(); w.page(11); d.run(120); w.loss = 0.2
  for r = 1, 8 do d.down(r); d.run(70); d.move("New " .. r, 200 + r); d.run(20); d.up(r); d.run(160); H.eq(#d.slots[r], 1, "one assignment"); H.eq(d.learn, false, "off") end
  w.loss = 0; d.run(60); d.clean("loss")
end)

H.test("quick learn on mapped pages, in the hybrid filling and with a layout", function()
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

H.test("another mode chosen on the MPC takes the E16 to the page of that mode", function()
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

H.test("a hybrid page can keep the Q-Links opened last instead of a fixed mode", function()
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
  d, w = learner({ ntracks = 12, none = true })                                              -- an MPC OS nobody knows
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

-- ---------------------------------------------------------------- plugin pages
-- The library with two tracks: tracks[name][place] = { name, id, p = { { name, value, steps, default, unit } } }, parameters from 0
local function synth(tracks)
  local L = { tracks = tracks, order = {}, set = {}, touch = {}, down = {}, due = {} }
  local function key(name) local a, b = 2166136261, 5381 for i = 1, #name do local c = name:byte(i) a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff end return a, b end
  local function four(s) local a, b, c, d = string.unpack("<i8i8i8i8", s) return a, b, c, d end
  local function str(s, part) return four((s:sub((part or 0) * 32 + 1, (part or 0) * 32 + 32) .. ("\0"):rep(32)):sub(1, 32)) end
  local function at(row, packed, a, b)
    local name = L.order[(row & 0xffff) + 1]
    if not name or not L.tracks[name] then return nil end
    local x, y = key(name)
    if x ~= a or y ~= b then return nil end
    return L.tracks[name][packed & 0xff], row >> 32
  end
  local function float(bits) return (string.unpack("<f", string.pack("<I4", bits & 0xffffffff))) end
  local function bits(f) return (string.unpack("<I4", string.pack("<f", f))) end
  function L.call(cmd, a, b, c, d)
    if cmd == 11 and a < 0 then L.scans = (L.scans or 0) + 1 return #L.order, 0, 0, 0, 0 end
    if cmd == 11 then
      local name = L.order[a + 1]
      if not name or not L.tracks[name] then return 0, 0, 0, 0, 0 end
      local x, y = key(name) return 0, 0, x, y, 1
    end
    if cmd < 33 or cmd > 42 then return 0, 2, 0, 0, 0 end
    local p, id = at(a, b, c, d)
    if not p then return -2, 0, 0, 0, 0 end
    if cmd == 33 then return 1 | #p.p << 8 | p.id << 32, str(p.name) end
    if id ~= p.id then return -3, 0, 0, 0, 0 end
    local n = b >> 8 & 0xfff
    local q = p.p[n + 1]
    if not q then return -3, 0, 0, 0, 0 end
    if cmd == 34 then local v = {} for i = 1, 8 do v[i] = p.p[n + i] and p.p[n + i][2] or 0 end return 1, four(string.pack("<ffffffff", table.unpack(v))) end
    if cmd == 35 then
      local what = b >> 20 & 15
      return 1, str(what == 0 and q[1] or what == 2 and (q[5] or "") or what == 1 and (q[3] and "Mode " .. math.floor(q[2] * (q[3] - 1) + 1.5) or string.format("%.1f", q[2] * 100)) or p.name, b >> 24 & 15)
    end
    if cmd == 36 then
      local v = float(b >> 32)
      if q[3] then v = math.floor(v * (q[3] - 1) + 0.5) / (q[3] - 1) end
      L.set[#L.set + 1] = { n, v, b >> 20 & 1 == 1 }; L.due[#L.due + 1] = { q, v }
      return 1, 0, 0, 0, 0
    end
    if cmd == 37 then return 1, q[3] or 0, q[3] and 1 or 0, bits(q[4] or 0), 0 end
    if cmd == 42 then L.down[n] = b >> 20 & 1 == 1 or nil; L.touch[#L.touch + 1] = { n, b >> 20 & 1 == 1 } return 1, 0, 0, 0, 0 end
    return 0, 0, 0, 0, 0
  end
  function L.step() for _, x in ipairs(L.due) do x[1][2] = x[2] end L.due = {} end      -- the MPC does it a moment later
  return L
end
local function plug(banks, more)                            -- the page with slot 2; more = of the page, of the slot, or what the editor changed
  local slot, page, look = { track = "Bass", place = 0, name = "Mini D" }, { slot = 2 }, {}
  for k, v in pairs(more or {}) do if k == "order" or k == "slot" then page[k] = v elseif k == "labels" or k == "colors" or k == "own" then look[k == "own" and "banks" or k] = v else slot[k] = v end end
  local m = map({ plugins = { ["Mini D"] = look }, pages = { { id = "pl", e16page = 3, title = "MINI {page}", short = "MINI", slots = {}, plugin = page }, map().pages[2] } })
  m.slotfile = { format = "oxie16-plugins", version = 1, slots = { ["2"] = slot }, banks = { ["Mini D"] = banks or { { name = "Main", params = "0 1 2 - 3" }, { name = "Env 1", short = "ENV1", params = "- - - - - - - - - - - - 4 5 6 7" } } } }
  return m
end
local function miniD() return { name = "Mini D", id = 7, p = { { "Cutoff", 0.5, nil, 0.25, "%" }, { "Resonance", 0.1, nil, 0 }, { "Osc Mode", 0, 3 }, { "Glide", 0, 2 }, { "Attack", 0.2, nil, 0.1 }, { "Decay", 0.3 }, { "Sustain", 0.4 }, { "Release", 0.5 } } } end
local function player(mp, cfg)
  local L = synth({ Bass = { [0] = miniD() }, Lead = { [1] = { name = "Reverb", id = 9, p = { { "Mix", 0.5 } } } } })
  L.order = { "Lead", "Bass" }
  cfg = cfg or {}; cfg.lib = MM.lib({ call = L.call })
  local w = pair(cfg); w.load(mp or plug())
  function w.run(n) for _ = 1, n do w.ticks(1); L.step() end end
  w.run(40); w.dropped = 0; w.page(3); w.run(80)
  return w, L
end
local function s(x) return (x:gsub("%s+$", "")) end

H.test("Q-Links of the mixer have the short names of the mapping", function()
  local ql, pic = {}, nil
  for i = 0, 15 do ql[i] = MM.qlink({ name = "", text = "", pos = 10 }) end
  local function names(t) for i = 0, 15 do ql[i].TargetName.value = t[i + 1] and "Bass (" .. t[i + 1] .. ")" or "" end end
  names({ "Volume", "Pan", "Mute", "Solo", "Send 1", "Send 2", "Send 3", "Send 4", "Send Level" })
  local w = pair({ qlinks = ql, lib = MM.page(function(t) pic = J.decode(t) end) }); w.load(map()); w.page(16); w.ticks(330)
  local function all(n) local t = {} for k = 0, n do t[#t + 1] = (w.cell(k):gsub("%s+$", "")) end return table.concat(t, " ") end
  H.eq(all(8), "Vol Pan Mute Solo Snd1 Snd2 Snd3 Snd4 Send", "a send keeps its number"); H.eq(pic.q[5][3], "Snd1", "the editor too")
  w.load(map({ params = { send = "Effect", volume = "Lev", mute = "" } })); w.ticks(120); H.eq(all(7), "Lev Pan Mute Solo Eff1 Eff2 Eff3 Eff4", "the ones of the mapping"); H.eq(pic.q[5][3], "Eff1")
  names({ "Send 1", "Send 2", "Send 3", "Send 4" }); w.load(map()); w.ticks(120); H.eq(all(3), "Snd1 Snd2 Snd3 Snd4", "only sends: not just their numbers"); H.eq(pic.q[1][3], "Snd1")
  names({ "Env Attack", "Env Decay" }); w.ticks(120); H.eq(all(1), "Atk Dec", "the word all begin with still goes"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: names, values and turns of the plugin", function()
  local w, L = player()
  H.eq(w.title(), "MINI Main", "title"); H.eq(s(w.cell(0)), "Cut", "its own short name"); H.eq(s(w.cell(2)), "~Mod"); H.eq(s(w.cell(4)), "Gli"); H.eq(w.cell(3), "", "nothing there"); H.eq(#w.e.lit(FLIP[4]), 0, "dark")
  H.eq(#w.e.lit(FLIP[1]), 8, "the ring has the value")
  w.mark(); for _ = 1, 10 do w.turn(0, 1); w.run(1) end w.run(8)
  H.almost(L.tracks.Bass[0].p[1][2], (8192 + 4550) / 16383, "turned", 1e-3); H.eq(w.title(), "Cutoff 77.8 %", "the plugin's own text")
  for _, x in ipairs(w.titles) do H.eq(x.s:match("^Cutoff [%d.]+ %%$") ~= nil or x.s == "MINI Main", true, "title: " .. x.s) end
  only(w, function(k) return k == 0 and { "Cut" } or {} end)
  H.eq(L.set[1][3], true, "as touched"); H.eq(L.down[0], true, "the finger is on it"); w.run(70); H.eq(L.down[0], nil, "and off again"); H.eq(#L.touch, 2)
  w.run(60); H.eq(w.title(), "MINI Main", "the title comes back")
  w.push(0); w.run(10); H.almost(L.tracks.Bass[0].p[1][2], 0.25, "press: the default"); H.eq(w.title(), "Cutoff 25.0 %"); H.eq(#w.e.lit(FLIP[1]), 4)
  L.tracks.Bass[0].p[1][2] = 1; w.run(30); H.eq(#w.e.lit(FLIP[1]), 16, "moved on the MPC"); w.turn(0, -1); w.run(4); H.almost(L.tracks.Bass[0].p[1][2], 1 - 455 / 16383, "a turn starts there", 1e-3)
  w.page(9); w.run(30); H.eq(w.title(), "PAN 1-16"); w.page(3); w.run(60); H.eq(w.title(), "MINI Main"); H.eq(w.dropped, 0); w.run(900); H.eq(w.e.pageNames[3], "MINI", "in the page picker"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: switches and lists go one further at a time", function()
  local w, L = player()
  local mode, glide = L.tracks.Bass[0].p[3], L.tracks.Bass[0].p[4]
  for _ = 1, 3 do w.turn(2, 1); w.run(1) end w.run(8); H.almost(mode[2], 0.5, "three detents: the next one"); H.eq(w.title(), "Osc Mode Mode 2")
  w.run(40); H.eq(#w.e.lit(FLIP[3]) >= 8, true, "its ring is right after a moment")
  for _ = 1, 3 do w.turn(2, 1); w.run(30) end H.almost(mode[2], 1, "slow detents too"); for _ = 1, 9 do w.turn(2, 1); w.run(1) end w.run(30); H.almost(mode[2], 1, "the end")
  for _ = 1, 3 do w.turn(2, -1); w.run(1) end w.run(30); H.almost(mode[2], 0.5, "back at once")
  w.push(4); w.run(4); H.eq(glide[2], 1, "press: on"); w.push(4); w.run(4); H.eq(glide[2], 0, "off"); w.push(2); w.run(4); w.push(2); w.run(4); H.eq(mode[2], 0, "a list begins again"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: hold shows the banks, a press takes one", function()
  local w, L = player()
  w.push(5, 30); w.run(30); H.eq(w.title(), "CHOOSE A PAGE"); H.eq(s(w.cell(12)), "Main", "from the top left"); H.eq(s(w.cell(13)), "ENV1"); H.eq(w.cell(0), "", "the rest is dark")
  w.turn(12, 3); w.run(5); H.eq(#L.set, 0, "nothing to turn here"); w.push(0); w.run(5); H.eq(w.title(), "CHOOSE A PAGE", "nothing there")
  w.push(13); w.run(40); H.eq(w.title(), "MINI Env 1"); H.eq(s(w.cell(12)), "Atk"); H.eq(w.cell(0), ""); w.turn(12, 1); w.run(3); H.eq(L.set[1][1], 4, "the parameter of this bank")
  w.page(9); w.run(30); w.page(3); w.run(40); H.eq(w.title(), "MINI Env 1", "it stays the one of this page")
  w.push(0, 30); w.run(10); w.push(0, 30); w.run(40); H.eq(w.title(), "MINI Env 1", "hold once more: back"); w.push(0, 30); w.run(560); H.eq(w.title(), "MINI Env 1", "or after a while")
  local many = {} for i = 1, 20 do many[i] = { name = "Page " .. i, params = tostring(i % 8) } end
  w, L = player(plug(many)); w.push(0, 30); w.run(40); H.eq(s(w.cell(2)), "Pa15", "more than 16: " .. w.cell(2)); H.eq(w.cell(3), "MORE"); w.push(3); w.run(40); H.eq(s(w.cell(12)), "Pa16"); H.eq(w.cell(1), ""); w.push(3); w.run(40); H.eq(s(w.cell(12)), "Pag1", "round"); w.push(3); w.run(40); w.push(13); w.run(40); H.eq(w.title(), "MINI Page 17"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: order from the bottom left, and a web page that follows", function()
  local many = {} for i = 1, 20 do many[i] = { name = "Page " .. i, params = tostring(i % 8) } end
  local w = player(plug(nil, { order = "up" })); H.eq(s(w.cell(12)), "Cut", "its rows are turned around"); H.eq(s(w.cell(8)), "Gli"); H.eq(w.cell(0), "")
  w = player(plug(many, { order = "up" })); w.push(0, 30); w.run(40)
  H.eq(s(w.cell(0)), "Pag1", "the first bottom left"); H.eq(s(w.cell(14)), "Pa15"); H.eq(w.cell(15), "MORE", "top right"); w.push(15); w.run(40); H.eq(s(w.cell(0)), "Pa16"); w.push(1); w.run(40); H.eq(w.title(), "MINI Page 17"); H.eq(w.errors(), nil)
  local function colours(order, params) local v = player(plug({ { name = "Main", params = params } }, { order = order })) local t = {} for k = 0, 15 do t[v.S.mp.st[k].label or ""] = v.S.mp.st[k].colour end return t end
  local own = player(plug(nil, { colors = { ["0"] = "#12AB34", ["1"] = "red", ["2"] = 5 } })).S.mp.st      -- a color of its own, and what is none
  H.eq(own[0].colour, 0x12AB34, "its own colour"); H.eq(own[1].colour ~= 0 and own[2].colour ~= 0, true, "else the automatic one")
  H.eq(player(plug(nil, { colors = "x", labels = 5, own = { { name = 1 } } })).title(), "MINI Main", "what is none is left out")
  local a, b = colours("down", "4 5 - - - - - - - - - - 0 1 - -"), colours("up", "4 5 - - - - - - - - - - 0 1 - -")      -- the same page both ways
  H.eq(a["Cut "], 0x0080FF, "the first is light blue"); for l, c in pairs(a) do H.eq(b[l], c, "turned around: the same colour for " .. l) end
  local _, pages = w.S.mp.parse(require_json(plug(nil, { order = "left" }))); H.eq(pages[3], nil, "an order nobody knows")
  local pic, lines = nil, nil
  local L = synth({ Bass = { [0] = miniD() } }); L.order = { "Bass" }
  w = pair({ lib = MM.page(function(t) pic = J.decode(t) end, function() local t = lines lines = nil return t end, { call = L.call }) }); w.load(plug()); w.page(9)
  local function run(n) for _ = 1, n do w.ticks(1); L.step() end end
  run(300); H.eq(pic.page, 9); H.eq(pic.pb, J.null, "no plugin there")
  lines = "!b 3.1\n!g 3\n"; run(60); H.eq(pic.page, 3, "sent to the page"); H.eq(pic.pb, 1, "and its bank"); H.eq(w.title(), "MINI Env 1")
  lines = "!b 3.0\n"; run(40); H.eq(pic.pb, 0); H.eq(w.title(), "MINI Main", "at once when it is open"); H.eq(s(w.cell(0)), "Cut")
  w.push(5, 30); run(30); w.push(13); run(40); H.eq(pic.pb, 1, "chosen on the E16")
  for _, bad in ipairs({ "!b 3.9", "!b 9.0", "!b 17.0", "!b 3.64", "!b 3", "!b x.1" }) do lines = bad .. "\n"; run(10) end H.eq(pic.pb, 1); H.eq(pic.page, 3); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: the plugin goes and comes, another one, a bad file", function()
  local w, L = player(plug(nil, { labels = { ["1"] = "RESO" } })); H.eq(w.cell(1), "RESO", "a label of its own")
  local was = L.tracks.Bass; L.tracks.Bass = nil; L.order[2] = nil; w.run(60); H.eq(w.title(), "Mini D NOT FOUND"); H.eq(w.cell(0), ""); w.turn(0, 1); w.push(0); w.run(5); H.eq(#L.set, 0)
  L.order = { "New", "Lead", "Bass" }; L.tracks.Bass, L.tracks.New = was, {}; w.run(400); H.eq(w.title(), "MINI Main", "back, in another row"); H.eq(s(w.cell(0)), "Cut")
  was[0] = { name = "OPx-4", id = 8, p = { { "Other", 0 } } }; w.run(60); H.eq(w.title(), "Mini D NOT FOUND", "another plugin is not touched"); w.turn(0, 1); w.run(5); H.eq(#L.set, 0); was[0] = miniD(); was[0].id = 11; w.run(60); H.eq(w.title(), "MINI Main")
  was[0].p[1][1] = "Brightness"; w.run(60); H.eq(s(w.cell(0)), "Brig", "a name that changed"); H.eq(w.errors(), nil, "no errors")
  for _, bad in ipairs({ { place = 5 }, { track = 1 }, { place = "x" }, { name = "" } }) do w = player(plug(nil, bad)); H.eq(w.title(), "PLUGIN 2 IS EMPTY"); H.eq(w.errors(), nil) end
  for _, bad in ipairs({ { slot = 0 }, { slot = 33 }, { slot = "x" }, { slot = 1.5 } }) do
    local _, pages = w.S.mp.parse(require_json(plug(nil, bad))); H.eq(pages[3], nil); H.eq(pages[9] ~= nil, true, "the other pages stay")
  end
  w = pair(); w.load(plug()); w.page(3); w.ticks(200); H.eq(w.title(), "Mini D NOT FOUND", "without the library"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: the slots, another plugin while the page is open", function()
  local w, L = player(plug(nil, { own = { { name = "Mine", params = "5" } }, labels = { ["5"] = "DCY" } })); H.eq(w.title(), "MINI Mine", "the pages of the editor win"); H.eq(w.cell(0), "DCY ")
  local m = plug(); m.pages[1].title, m.pages[1].short = "{plugin} {page}", "{plugin}"; local f = m.slotfile
  w, L = player(m); H.eq(w.title(), "Mini D Main"); w.run(900); H.eq(w.e.pageNames[3], "MINI D", "its name in the page picker")
  w.push(0, 30); w.run(10); w.push(13); w.run(40); H.eq(w.title(), "Mini D Env 1")
  w.turn(12, 1); w.run(2); H.eq(L.down[4], true)
  f.slots["2"] = { track = "Lead", place = 1, name = "Reverb" }; f.banks.Reverb = { { name = "Room", params = "0" } }; w.S.pl.use(require_json(f)); w.run(40)
  H.eq(w.title(), "Reverb Room", "at once"); H.eq(s(w.cell(0)), "Mix"); H.eq(w.cell(12), ""); w.run(60); H.eq(L.down[4], nil, "the knob of the other one is let go"); H.eq(w.e.pageNames[3], "REVERB")
  L.set = {}; w.turn(0, 1); w.run(4); H.almost(L.tracks.Lead[1].p[1][2], 0.5 + 455 / 16383, "it turns the new one", 1e-3)
  local spec = w.S.pl.spec; f.slots["9"] = f.slots["2"]; w.S.pl.use(require_json(f)); w.run(10); H.eq(w.S.pl.spec == spec, true, "another slot: nothing changes here")
  f.slots["2"] = nil; w.S.pl.use(require_json(f)); w.run(40); H.eq(w.title(), "PLUGIN 2 IS EMPTY"); H.eq(w.cell(0), ""); w.push(0, 30); w.run(5); w.push(0); w.turn(0, 1); w.run(5); H.eq(w.title(), "PLUGIN 2 IS EMPTY")
  w.S.pl.use("{"); w.S.pl.use('{"format":"x"}'); f.slots["2"] = { track = "Bass", place = 0, name = "Mini D" }; w.S.pl.use(require_json(f)); w.run(60); H.eq(w.title(), "Mini D Env 1", "the page it had last")
  w.page(9); w.run(30); f.slots["2"] = { track = "Lead", place = 1, name = "Reverb" }; w.S.pl.use(require_json(f)); w.run(20); H.eq(w.title(), "PAN 1-16"); w.page(3); w.run(40); H.eq(w.title(), "Reverb Room")
  w.S.pl.use(nil); w.run(20); H.eq(w.title(), "PLUGIN 2 IS EMPTY", "no file"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: a web page says that the slots are new", function()
  local pic, lines, file = nil, nil, nil
  local L = synth({ Bass = { [0] = miniD() }, Lead = { [1] = { name = "Reverb", id = 9, p = { { "Mix", 0.5 } } } } }); L.order = { "Lead", "Bass" }
  local o = { call = L.call }; local lib = MM.page(function(t) pic = J.decode(t) end, function() local t = lines lines = nil return t end, o)
  local old = o.read; o.read = function(path) if path:find("OXIE16/plugins.json", 1, true) then return file end return old(path) end
  local m = plug(); m.pages[1].title = "{plugin} {page}"; local f = m.slotfile; file = require_json(f)
  local w = pair({ lib = lib }); w.load(m); w.page(3); local function run(n) for _ = 1, n do w.ticks(1); L.step() end end
  run(300); H.eq(w.title(), "Mini D Main"); while w.S.pl.file == nil or w.t % 100 ~= 60 do run(1) end
  local was = pic.ps; f.slots["2"] = { track = "Lead", place = 1, name = "Reverb" }; f.banks.Reverb = { { name = "Room", params = "0" } }; file = require_json(f); lines = "!r\n"
  run(12); H.eq(w.title(), "Reverb Room", "within a quarter of a second"); H.eq(pic.ps ~= was, true, "the web page knows"); H.eq(w.errors(), nil, "no errors")
end)
H.test("plugin page: a lossy wire, and turned in the live view", function()
  local w, L = player(nil, { delay = 2 })
  w.loss = 0.05; for i = 1, 40 do w.turn(0, i % 8 < 4 and 1 or -1); w.turn(1, 1); w.run(2) end w.push(0, 30); w.run(60); w.loss = 0; w.run(300)
  if w.title() == "CHOOSE A PAGE" then w.push(12); w.run(100) end
  w.run(300); H.eq(w.title(), "MINI Main"); H.eq(s(w.cell(0)), "Cut"); H.almost(#w.e.lit(FLIP[2]), math.floor(L.tracks.Bass[0].p[2][2] * 16 + 0.5), "ring", 1); H.eq(w.errors(), nil, "no errors")
  local pic, lines = nil, nil
  L = synth({ Bass = { [0] = miniD() } }); L.order = { "Bass" }
  w = pair({ lib = MM.page(function(t) pic = J.decode(t) end, function() local t = lines lines = nil return t end, { call = L.call }) }); w.load(plug()); w.page(3)
  local function run(n) for _ = 1, n do w.ticks(1); L.step() end end
  run(300); H.eq(pic.t, "MINI Main"); H.eq(pic.cells[1].k, "ch"); H.eq(s(pic.cells[1].l), "Cut"); H.eq(pic.cells[4].k, "dark")
  lines = "1\n+t0 4\n+t2 3\n"; run(10); H.almost(L.tracks.Bass[0].p[1][2], (8192 + 4 * 455) / 16383, "turned in the browser", 1e-3); H.almost(L.tracks.Bass[0].p[3][2], 0.5, "a list too"); H.eq(w.errors(), nil, "no errors")
end)

H.test("escaped letters, without the library utf8", function()
  local w = pair({})
  H.eq(w.S.qjson.decode('["A\\u0041\\u00e4\\u20ac\\ud83d\\ude00"]')[1], "AA\xC3\xA4\xE2\x82\xAC\xF0\x9F\x98\x80", "escaped letters, without the library utf8")
end)

H.run()
