-- test_mpc.lua — black-box tests for src/OXIE16.lua through its public
-- surface (OnLoad, HandleMIDICC, HandleTimer) with a mocked MPC API.
-- Every expectation was traced against the script source; see docs/TESTS.md
-- for what this covers and what only the hardware can prove.
--
-- Run: lua5.4 tests/test_mpc.lua

local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
local H = dofile(here .. "/harness.lua")
local M = (assert(loadfile(here .. "/mock_mpc.lua")))(H)

local function find(name)
  for _, p in ipairs({ here .. "/../src/" .. name, here .. "/../" .. name }) do
    local f = io.open(p, "rb")
    if f then f:close() return p end
  end
  error("cannot find " .. name .. " (looked next to tests/)")
end
local LUA_MPC = find("OXIE16.lua")

-- A fresh instance with the default 16 tracks, loaded and OnLoad'd.
local function fresh()
  local m = M.new{}
  m.loadscript(LUA_MPC)
  m.onload()
  return m
end

-- A Q-page scenario: qlinkspecs keyed by LOGICAL slot (0..15); physical
-- placement follows the script's QROT. Unlisted slots are unassigned.
local function qscenario(qlinkspecs)
  local phys = {}
  for slot, spec in pairs(qlinkspecs) do
    phys[M.QROT[slot + 1]] = M.qlink(spec)
  end
  local m = M.new{ qlinks = phys }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()               -- page 1 state push
  m.page(4)                 -- Q-page entry: readQ(full) + sweep start
  m.ticks(16)               -- the entry sweep: slots 0..15
  return m
end

-- --------------------------------------------------------------- registration

H.test("OnLoad registers exactly the protocol CC set", function()
  local m = fresh()
  local set = m.regset()
  local n = 0
  for _ in pairs(set) do n = n + 1 end
  -- channels 0..15: name/text/value/colour CCs; channel 15: control CCs
  H.eq(n, 16 * 13 + 5 + 13 + 13 + 1, "registered CC count")
  for ch = 0, 15 do
    for _, num in ipairs({ 0, 1, 2, 3, 5, 6, 7, 8, 10, 11, 12, 13, 14 }) do
      H.eq(set[ch .. ":" .. num], true, "missing registration " .. ch .. ":" .. num)
    end
  end
  for _, num in ipairs({ 96, 97, 98, 99, 100, 127 }) do
    H.eq(set["15:" .. num], true, "missing control registration 15:" .. num)
  end
  for num = 101, 113 do
    H.eq(set["15:" .. num], true, "missing name-stream registration 15:" .. num)
  end
  for num = 81, 93 do
    H.eq(set["15:" .. num], true, "missing value-stream registration 15:" .. num)
  end
  for num = 114, 126 do
    H.eq(set["15:" .. num], nil, "the channel-mode range must not be registered 15:" .. num)
  end
  H.eq(m.timerms, 20, "timer rate")
end)

H.test("heartbeat connect pushes the page-1 state exactly", function()
  local m = fresh()
  m.connect()
  H.eq(#m.out, 144, "16 tracks x (2 value + 4 name + 3 colour)")
  local exp = {
    { 0, 10, 64 }, { 0, 11, 0 },            -- 0.5 -> 8192
    { 0, 0, 84 }, { 0, 1, 114 }, { 0, 2, 107 }, { 0, 3, 65 },   -- "TrkA"
    { 0, 12, 32 }, { 0, 13, 112 }, { 0, 14, 64 },  -- 0x40E080 >> 1 per channel
  }
  for i, e in ipairs(exp) do
    H.eq(m.out[i].ch, e[1], "cc ch at " .. i)
    H.eq(m.out[i].num, e[2], "cc num at " .. i)
    H.eq(m.out[i].val, e[3], "cc val at " .. i)
  end
end)

-- ------------------------------------------------------------------- writes

H.test("a Volume pair writes the property and clamps to the read-back", function()
  local m = fresh()
  m.connect()
  m.pair(0, 12000)
  H.almost(m.tracks[0].Volume.value, 12000 / 16383, "property value")
  H.eq(m.tracks[0].nsetpan, nil, "no setter on the Volume page")
end)

H.test("a Pan pair goes through SetPan() and the property (field finding L4)", function()
  local m = fresh()
  m.connect()
  m.page(2)
  m.pair(1, 16383)
  local t = m.tracks[1]
  H.eq(t.nsetpan, 1, "SetPan called once")
  H.almost(t.lastpan, 1.0, "setter argument")
  H.almost(t.Pan.value, 1.0, "property also written")
end)

H.test("an open popup blocks writes (popup crash workaround)", function()
  local m = fresh()
  m.connect()
  m.page(2)
  m.env.mpc.engineMode.CurrentPopup.value = "Save As"
  m.pair(2, 10000)
  H.almost(m.tracks[2].Pan.value, 0.5, "property untouched")
  H.eq(m.tracks[2].nsetpan, nil, "setter not called")
  m.env.mpc.engineMode.CurrentPopup.value = nil
end)

H.test("HandleMIDICC rejects non-numeric and out-of-range input", function()
  local m = fresh()
  m.connect()
  local n = #m.out
  m.cc("0", 10, 10)
  m.cc(0, 200, 10)
  m.cc(0, 10, "x")
  m.cc(-1, 10, 10)
  H.eq(#m.out, n, "nothing was sent for invalid input")
end)

-- --------------------------------------------------------------- Q page

H.test("Q-page entry sweep: one slot per tick, no full streams before a turn", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%", pos = 0.5 },
    [1] = { name = "OSC 2 Shape", text = "50%", pos = 0.5 },
    [2] = { name = "OSC 3 Shape", text = "50%", pos = 0.5 },
    [4] = { name = "PLUGIN MACRO 1", text = "10%", pos = 0.1 },
    [5] = { name = "PLUGIN MACRO 2", text = "10%", pos = 0.1 },
    [6] = { name = "PLUGIN MACRO 3", text = "10%", pos = 0.1 },
    [7] = { name = "PLUGIN MACRO 4", text = "10%", pos = 0.1 },
  })
  H.eq(m.tickccmax, 13, "13 CCs per slot in the drip sweep (2+4+4+3)")
  for num = 101, 113 do
    H.eq(m.count(num), 0, "no full-name stream without a turn (CC " .. num .. ")")
  end
  for num = 81, 93 do
    H.eq(m.count(num), 0, "no full-value stream without a turn (CC " .. num .. ")")
  end
  H.eq(m.value(0), 8192, "assigned slot value from GetPosition 0.5")
  H.eq(m.textstr(0), "50  ", "value text '50%' -> 4 chars")
  H.eq(m.namestr(3), "    ", "unassigned slot label is 4 spaces")
  H.eq(m.value(3), 0, "unassigned slot value is 0")
end)

H.test("thematic colours: OSC 1/2/3 distinct, PLUGIN MACRO 1-4 one family", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
    [1] = { name = "OSC 2 Shape", text = "50%" },
    [2] = { name = "OSC 3 Shape", text = "50%" },
    [4] = { name = "PLUGIN MACRO 1", text = "10%" },
    [5] = { name = "PLUGIN MACRO 2", text = "10%" },
    [6] = { name = "PLUGIN MACRO 3", text = "10%" },
    [7] = { name = "PLUGIN MACRO 4", text = "10%" },
  })
  local c0, c1, c2 = m.colour(0), m.colour(1), m.colour(2)
  H.ne(c0[1] .. "," .. c0[2] .. "," .. c0[3], c1[1] .. "," .. c1[2] .. "," .. c1[3], "OSC 1 vs 2")
  H.ne(c0[1] .. "," .. c0[2] .. "," .. c0[3], c2[1] .. "," .. c2[2] .. "," .. c2[3], "OSC 1 vs 3")
  H.ne(c1[1] .. "," .. c1[2] .. "," .. c1[3], c2[1] .. "," .. c2[2] .. "," .. c2[3], "OSC 2 vs 3")
  local c4 = m.colour(4)
  for s = 5, 7 do
    local cs = m.colour(s)
    H.eq(cs[1] .. "," .. cs[2] .. "," .. cs[3], c4[1] .. "," .. c4[2] .. "," .. c4[3],
      "MACRO " .. (s - 3) .. " shares the family colour")
  end
  H.ne(c4[1] .. "," .. c4[2] .. "," .. c4[3], c0[1] .. "," .. c0[2] .. "," .. c0[3], "macro vs osc")
end)

H.test("positional colours: the FM page walks the palette from light blue", function()
  local specs = {}
  for row = 0, 3 do
    for col = 0, 3 do
      specs[row * 4 + col] = { name = "FM" .. (col + 1) .. (row + 1), text = "50%" }
    end
  end
  local m = qscenario(specs)
  -- the 4 families take the palette STRICTLY in first-appearance order
  -- from slot 2 (positional assignment)
  H.triple(m.colour(0), { 0, 64, 127 }, "fm1 = QPAL[2] light blue (RGB>>1)")
  H.triple(m.colour(1), { 127, 127, 0 }, "fm2 = QPAL[3] yellow")
  H.triple(m.colour(2), { 127, 0, 0 }, "fm3 = QPAL[4] red")
  H.triple(m.colour(3), { 0, 127, 64 }, "fm4 = QPAL[5] light green")
  H.triple(m.colour(4), { 0, 64, 127 }, "FM12 is fm1 again = light blue")
end)

H.test("OPX-4 envelope page: ctx digit stripped, families grouped", function()
  local m = qscenario({
    [0] = { name = "Decay14", text = "64" },
    [1] = { name = "Decay1Curve4", text = "64" },
    [2] = { name = "Decay1Level4", text = "64" },
    [3] = { name = "Attack4", text = "64" },
    [4] = { name = "Attack Curve4", text = "64" },
    [5] = { name = "Sustain4", text = "64" },
    [6] = { name = "Release4", text = "64" },
    [7] = { name = "Release Curve4", text = "64" },
    [8] = { name = "Decay24", text = "64" },
    [9] = { name = "Decay2Curve4", text = "64" },
    [10] = { name = "Decay2Level4", text = "64" },
  })
  local function key(s)
    local c = m.colour(s)
    return c[1] .. "," .. c[2] .. "," .. c[3]
  end
  H.eq(key(1), key(0), "Decay1Curve4 groups with Decay14")
  H.eq(key(2), key(0), "Decay1Level4 groups with Decay14")
  H.eq(key(4), key(3), "Attack Curve4 groups with Attack4")
  H.eq(key(7), key(6), "Release Curve4 groups with Release4")
  H.eq(key(9), key(8), "Decay2Curve4 groups with Decay24")
  H.eq(key(10), key(8), "Decay2Level4 groups with Decay24")
  -- 5 groups + the unassigned '?' group: all distinct (collision-free page)
  local groups = { key(0), key(3), key(5), key(6), key(8), key(11) }
  for a = 1, #groups do
    for b = a + 1, #groups do
      H.ne(groups[a], groups[b], "groups " .. a .. " and " .. b .. " must differ")
    end
  end
end)

H.test("unassigned Q-Links ignore turns: no writes, no CCs", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
  })
  local n = #m.out
  m.pair(3, 8192 + 8)          -- slot 3 is unassigned
  H.eq(#m.out, n, "turn on an unassigned slot sends nothing")
  local q = m.qlinks[M.QROT[4]]  -- physical index of slot 3
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
  H.eq(q.setps, nil, "no SetPosition")
end)

H.test("unassigned Q-Links ignore pushes", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
  })
  local n = #m.out
  m.push(3)
  H.eq(#m.out, n, "push on an unassigned slot sends nothing")
  local q = m.qlinks[M.QROT[4]]
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
end)

H.test("a value text >= 10000 compacts to thousands: Dec2 caps at 10s, not 1000", function()
  local m = qscenario({
    [0] = { name = "Decay 2", text = "5000.00 ms", pos = 0.5 },
  })
  local q = m.qlink(M.QROT[1])
  q.ValueString.value = "10000.00 ms"      -- the MPC reports the range cap
  m.ticks(3)                               -- pollQ reads all 16 slots every tick
  H.eq(m.textstr(0), "10s ", "10000 ms must not cut to a misleading 1000")
  H.eq(m.fullvalue(0), "10000.00 ms ", "the full stream keeps the exact text")
end)

H.test("a rate-limited full value is queued and flushed, never lost (the ONE- title fix)", function()
  local m = qscenario({
    [0] = { name = "Env Mode", text = "DADSR ", pos = 0.0 },
  })
  local q = m.qlink(M.QROT[1])
  q.ValueString.value = "LOOP "            -- first lagged catch: the stream pends (the empty-wire rule)
  m.ticks(1)
  q.ValueString.value = "ONE-SHOT "        -- caught 1 tick later: still pending behind its own text push
  m.ticks(1)
  H.ne(m.fullvalue(0), "ONE_SHOT    ", "the second full text has not gone out yet")
  m.ticks(12)                              -- the tick flush lands the pending text
  H.eq(m.fullvalue(0), "ONE_SHOT    ", "the final full text arrives, hyphen escaped as '_'")
  H.eq(m.textstr(0), "ONE-", "the 4-char slot text keeps the plain '-' cut")
end)

H.test("a hyphen goes out as '_' on the stream wire only", function()
  local m = qscenario({
    [0] = { name = "Env Mode", text = "DADSR", pos = 0.0 },
  })
  m.qlink(M.QROT[1]).ValueString.value = "ONE-SHOT"
  m.ticks(2)                               -- tick 1: the catch text (4 CCs); tick 2: the pended
                                            -- stream goes out LONE (never together in one tick)
  H.eq(m.fullvalue(0), "ONE_SHOT    ", "the wire carries '_' at the hyphen's place (value 45 never survived ch15)")
  H.eq(m.textstr(0), "ONE-", "the cut path CC 5..8 is NOT escaped, its '-' arrives fine")
end)

H.test("sweep end: the title slot's text, value and NAME flush LONE, one per drip-free tick", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
  })
  m.pair(0, 8192 + 16)
  m.pair(0, 8192 + 16)          -- the deliberate turn: off -> on, lastTurn = 0
  H.eq(m.textstr(0), "on  ", "the turn tick itself pushes the fresh 4-char text")
  local loneText, loneStream, loneName = 0, 0, 0
  for t = 1, 130 do             -- ticks 17..146: the qsN (100) and 125-tick sweeps complete
    local before = #m.out
    m.ticks(1)
    local d = #m.out - before
    H.eq(d <= 14, true, "tick " .. t .. ": never above the 13-CC drip size (no alternation stream riding a drip)")
    if d == 4 then
      local ok = true
      for j = 1, 4 do
        local c = m.out[before + j]
        if c.ch ~= 0 or c.num < 5 or c.num > 8 then ok = false end
      end
      H.eq(ok, true, "a 4-CC tick is the title slot's text alone, never a fragment")
      loneText = loneText + 1
    elseif d == 13 and m.out[before + 1].ch == 15 and m.out[before + 1].num == 81 then
      loneStream = loneStream + 1   -- a LONE full value stream, not a slot drip
    elseif d == 13 and m.out[before + 1].ch == 15 and m.out[before + 1].num == 101 then
      loneName = loneName + 1       -- a LONE full NAME stream: the name pend
                                    -- refills the namefull a label change killed
    end
  end
  H.eq(loneText >= 2, true, "the text re-push went out alone after EVERY sweep end in the window")
  H.eq(loneStream >= 1, true, "the pended full value went out as a lone 13-CC stream")
  H.eq(loneName >= 1, true, "the pended full name went out as a lone 13-CC stream")
end)

H.test("a text storm pends its streams and flushes ONE lone stream per drip-free tick", function()
  local spec = {}
  for i = 0, 15 do spec[i] = { name = "Param " .. string.char(65 + i), text = "1.0" } end
  local m = qscenario(spec)
  for i = 0, 15 do m.qlinks[M.QROT[i + 1]].ValueString.value = "2.0" end
  local n = #m.out
  m.ticks(1)                    -- the change tick: the 16 catch text pushes go out (64 CCs),
                                -- the value streams PEND -- the empty-wire rule killed the
                                -- old catch flood (16 texts + 16 streams at once, 272 CCs)
  H.eq(#m.out - n <= 100, true, "16 text pushes in the change tick, the streams pend (never together)")
  for i = 0, 15 do m.qlinks[M.QROT[i + 1]].ValueString.value = "3.0" end
  m.ticks(1)                    -- caught 1 tick later: all 16 pend again
  for t = 1, 25 do              -- the flush sends ONE lone 13-CC stream per drip-free tick
    local before = #m.out
    m.ticks(1)
    H.eq(#m.out - before <= 26, true, "tick " .. t .. " stayed inside the 26-CC drip budget")
  end
  for i = 0, 15 do
    H.eq(m.fullvalue(i), "3.0         ", "queued full text of slot " .. i .. " landed")
  end
end)

-- ------------------------------------------------------- booleans and enums

H.test("a push toggles a boolean: Twist, immediate state, full streams", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
    [1] = { name = "Divide", text = "16", pos = 0.5 },
  })
  m.push(0)
  local q = m.qlinks[M.QROT[1]]   -- physical index of slot 0
  H.eq(q.ntouch, 1, "Touch once")
  H.eq(#q.twists, 1, "Twist once")
  H.eq(q.twists[1], 127, "off -> on twists the whole range")
  H.eq(m.value(0), 16383, "the new state lights the full ring at once")
  H.eq(m.textstr(0), "on  ", "value text 'on'")
  m.ticks(2)                       -- the push's text push occupied the wire, the streams
                                    -- pend and flush LONE over the next two ticks
  H.eq(m.fullvalue(0), "on          ", "full value stream 'on' + padding")
  H.eq(m.fullname(0), "Quantize    ", "full name stream 'Quantize' + padding")
end)

H.test("a push on a multi-value enum is ignored (division enum, 19:53)", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
    [1] = { name = "Divide", text = "16", pos = 0.5 },
  })
  m.ticks(11)                    -- pollQ latches qenum after the bank-change guard
  local n = #m.out
  m.push(1)
  local q = m.qlinks[M.QROT[2]]   -- physical index of slot 1
  H.eq(q.twists, nil, "enum never gets the boolean twist")
  H.eq(q.ntouch, nil, "enum never gets a Touch")
  H.eq(#m.out, n, "nothing sent")
end)

H.test("a deliberate turn toggles a boolean and refills title streams", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
  })
  m.push(0)                      -- lastTog[0] set; the mock still reports "off"
  m.ticks(12)                    -- past the lastTog debounce window
  m.pair(0, 8192 + 16)           -- two clicks in one tick: d8 = 32
  m.pair(0, 8192 + 16)
  local q = m.qlinks[M.QROT[1]]
  H.eq(#q.twists, 2, "the turn twisted again (was toggled by the push before)")
  H.eq(m.value(0), 16383, "state pushed at once")
  -- the sweep-end LONE flushes (the old alternation stream rode the dropped
  -- 26-CC drip tick): after the turn BOTH streams appear
  m.ticks(230)
  H.ne(m.fullname(0), nil, "the full NAME stream was re-pushed for the turned slot")
  H.ne(m.fullvalue(0), nil, "the full VALUE stream was re-pushed too")
end)

H.test("EV MODE: three deliberate clicks step one value, swallowed clicks twist nothing", function()
  -- follow = true: the mock must move its position with the twist. The static
  -- default lets pollQ's post-twist verification see "no movement" and
  -- escalate the step 1 -> 3 -> 9 into absolute mode, where the third, left
  -- click's gate opening records no Twist (found by the first real CI run).
  local m = qscenario({
    [0] = { name = "EnvMode1", text = "LOOP", pos = 63.0, follow = true },
  })
  m.pair(0, 8192 + 8)            -- click 1: swallowed (8 < 24)
  m.pair(0, 8192 + 8)            -- click 2: swallowed (16 < 24)
  local q = m.qlinks[M.QROT[1]]
  H.eq(#(q.twists or {}), 0, "two clicks: no twist went through")
  m.pair(0, 8192 + 8)            -- click 3: the gate opens
  H.eq(#q.twists, 1, "the third click lets ONE click's worth of twist through")
  H.eq(math.abs(q.twists[1] - 127 / 36) < 0.01, true,
       "the twist is exactly one click's travel (d8 = 8, esc 1, step mx/36)")
  -- a fast pair coalesces into one 16 event, the account counts clicks
  m.ticks(12)                    -- past the 10-tick debounce
  m.pair(0, 8192 + 16)
  m.pair(0, 8192 + 8)
  H.eq(#q.twists, 2, "a coalesced 16 plus one 8 opens the gate too (24)")
  -- a rest over 300 ms resets the account: lone clicks stay swallowed
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(16)
  m.pair(0, 8192 + 8)
  H.eq(#q.twists, 2, "lone clicks seconds apart never reach the threshold")
  -- direction: the sign of the click that opens the gate, past the debounce
  -- (the 16 ticks also clear the last lone click's account)
  m.ticks(16)
  m.pair(0, 8192 - 8)
  m.pair(0, 8192 - 8)
  m.pair(0, 8192 - 8)
  H.eq(#q.twists, 3, "a left turn steps backward")
  H.eq(q.twists[3] < 0, true, "the backward twist is negative")
end)

H.test("an enum never escalates: a lost detent cannot triple the step", function()
  -- the 08:44 field log: one click on Osc Range jumped 16' -> 2'. The MPC
  -- reports an enum's new position late (or drops the detent while its state
  -- is mid-update), pollQ's +5-tick verification saw "no movement" and
  -- tripled the step -- and on an enum one detent IS one whole value, so
  -- the next click turned THREE values at once. qsnap (the smallest ring
  -- travel a real value change ever moved) recognises the snapping
  -- parameter and keeps the step at one value: the lost detent is retried,
  -- never amplified. grid = 6 values (one detent = one value), stuckAfter = 1:
  -- only the first twist applies (16' -> 8'), the device drops every later one
  local m = qscenario({
    [0] = { name = "Osc 3 Range", pos = 50.8, grid = 6,
            texts = { "LFO", "32'", "16'", "8'", "4'", "2'" }, stuckAfter = 1 },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)            -- one click: 16' -> 8', the one applied detent
  m.ticks(10)                    -- the value text change teaches qsnap the grid
  H.eq(#q.twists, 1, "the first click twisted once")
  H.eq(math.abs(q.twists[1] - 127 / 36) < 0.01, true, "the twist is exactly one detent")
  -- the device now drops every detent, but each click must STILL twist one
  -- detent -- never the tripled step, never the absolute mode
  for _ = 1, 3 do
    m.ticks(16)                  -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
  end
  H.eq(#q.twists, 4, "every click twisted, none went to the absolute mode")
  for k = 2, #q.twists do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true,
         "twist " .. k .. " is still one detent, not the tripled step")
  end
  H.eq(q.setps, nil, "the absolute mode never engaged")
end)

H.run()
