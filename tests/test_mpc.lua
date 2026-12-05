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
local function qscenario(qlinkspecs, ntracks)
  local phys = {}
  for slot, spec in pairs(qlinkspecs) do
    phys[M.QROT[slot + 1]] = M.qlink(spec)
  end
  local m = M.new{ qlinks = phys, ntracks = ntracks }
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
  H.eq(m.textstr(0), "On  ", "the turn tick itself pushes the fresh 4-char text")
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
  H.eq(m.textstr(0), "On  ", "value text 'On'")
  m.ticks(2)                       -- the push's text push occupied the wire, the streams
                                    -- pend and flush LONE over the next two ticks
  H.eq(m.fullvalue(0), "On          ", "full value stream 'On' + padding")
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

H.test("a wide enum with the grid taught never goes absolute: the ladder is bounded", function()
  -- the 08:44 field log: one click on Osc Range jumped 16' -> 2'. The MPC
  -- reports an enum's new position late (or drops the detent while its state
  -- is mid-update), pollQ's +5-tick verification saw "no movement" and
  -- tripled the step -- and on an enum one detent IS one whole value, so
  -- the next click turned THREE values at once. qsnap (the smallest ring
  -- travel a real value change ever moved) recognises the snapping
  -- parameter: while the knob rests, the ring-follow branch (every 5th
  -- tick) anchors qlastp at the resting position, so the first APPLIED
  -- move already measures the full item travel and teaches qsnap the
  -- 25.4 grid. From there a swallowed detent climbs the WIDE-ITEM LADDER
  -- (bounded at 3.6x, exactly one item boundary per retry) -- never the
  -- unbounded escalation, never the absolute mode. grid = 6 values,
  -- stuckAfter = 2: the first two twists apply (teaching the grid), the
  -- device then drops every later one
  local m = qscenario({
    [0] = { name = "Osc 3 Range", pos = 50.8, grid = 6,
            texts = { "LFO", "32'", "16'", "8'", "4'", "2'" }, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)            -- click 1: 16' -> 8' (anchors qlastp, d = 0)
  m.ticks(10)
  m.pair(0, 8192 + 8)            -- click 2: 8' -> 4' (teaches qsnap the 25.4 grid)
  m.ticks(10)
  H.eq(#q.twists, 2, "both healthy clicks twisted once")
  for k = 1, 2 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true, "twist " .. k .. " is one detent")
  end
  -- the device now drops every detent: the first retry is still one detent
  -- (its eval then climbs the ladder), the next retries ride the ladder
  -- 1x -> 3.0x -> 3.6x cap -- never the absolute mode
  for _ = 1, 3 do
    m.ticks(16)                  -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
  end
  H.eq(#q.twists, 5, "every click twisted, none went to the absolute mode")
  local one = 127 / 36
  H.eq(math.abs(q.twists[3] - one) < 0.01, true,
       "the first swallowed click still twists one detent")
  H.eq(math.abs(q.twists[4] - 3 * one) < 0.01, true,
       "the second retry climbs the ladder to 3.0x")
  H.eq(math.abs(q.twists[5] - 3.6 * one) < 0.01, true,
       "twist 5 stays at the 3.6x ladder cap")
  H.eq(q.setps, nil, "the absolute mode never engaged")
end)

H.test("a fine grid (CurT-style) never escalates: a dead window is readback lag", function()
  -- the 18:37 field log: Cur TRACK on the MPC main screen is 32 tracks on
  -- a 4-position lattice (positions 3, 7,  11, ...), one detent always
  -- crosses one bucket, and GetPosition trailed FOUR events behind -- the
  -- dead evals escalated (three tracks per click) and latched the
  -- absolute mode whose 1-position steps then needed four detents per
  -- track. Three consecutive observations on one lattice confirm the
  -- grid (qfine); from there a dead window is readback lag and the step
  -- stays at one detent, no matter how many detents the device appears
  -- to swallow
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 3 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks: the lattice confirms
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  H.eq(#q.twists, 3, "three healthy clicks twisted")
  for k = 1, 3 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true, "twist " .. k .. " is one detent")
  end
  -- the device now drops every detent: on a fine grid that is readback
  -- lag until proven otherwise -- no escalation ladder, no absolute mode
  for _ = 1, 3 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
  end
  H.eq(#q.twists, 6, "every click twisted")
  for k = 4, 6 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true,
         "twist " .. k .. " is still one detent, not the escalated step")
  end
  H.eq(q.setps, nil, "the absolute mode never engaged")
end)

H.test("a fine grid the readback never confirms keeps the grid: a frozen read gets a SetPosition nudge", function()
  -- the 18:46 field log: the MPC refused every twist on Cur TRACK
  -- ("Ganzes Stuck") -- the position froze for ten-plus clicks while the
  -- fine-grid assumption ("a dead window is readback lag") kept the step
  -- at one detent. V93 recovered by dropping the grid and escalating --
  -- the 18:56 field log rejected that: transient freezes trip the four-
  -- window threshold constantly, the 3x twists jumped values, and the
  -- recovery path reached the absolute mode, whose SetValue does not
  -- even have position semantics on Cur TRACK (SetValue(32) jumped to
  -- Out 31/32 = track 32). Sets apply while twists are dropped (the
  -- 18:46 and 18:56:21 probes moved it instantly), so V94 keeps the
  -- grid forever and nudges ONE value via SetPosition instead:
  -- read-anchored, idempotent, and the absolute mode can never engage
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 3 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks: the lattice confirms
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- eleven dropped clicks: the step never leaves one detent (no
  -- escalation, no absolute mode), and the frozen read trips the nudge
  -- every fourth window -- read-anchored, so every nudge is identical
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 14, "every click twisted")
  for k = 4, 14 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is still one detent, the grid is never dropped")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (22 * 127 / 31 + 1)) < 0.15, true,
       "the nudge restores all four lost values plus one position up")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages on a fine grid")
end)

H.test("a narrow value without a confirmed grid freezes from the first measured value on", function()
  -- the 19:09 field log: Cur TRACK's whole descent NEVER confirmed the
  -- lattice -- the read stalls kept breaking the 3-observation run --
  -- and V94's protection hung solely on that confirm: the dead evals
  -- ran the raw machinery, the step escalated, and the absolute mode
  -- engaged on a parameter whose SetValue is the 1-based TRACK INDEX
  -- (SetValue(39) -> track 32 = "Out 31/32" within three clicks).
  -- V95 measures the value travel itself: the SECOND observed text
  -- change feeds qsnap (the first has no partner, the mock's instant
  -- text cancels the eval feed), and from there the narrow freeze
  -- holds the step at one detent, confirmed or not. Two healthy
  -- clicks teach qsnap = 528 ring units, the 3-observation confirm
  -- never fires (only two observations), and eleven dropped clicks
  -- must still twist one detent each with only SetPosition nudges
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks: the second observation
    m.pair(0, 8192 + 8)        -- feeds qsnap; the confirm needs a third
    m.ticks(10)
  end
  local one = 127 / 36
  local confirmed = false
  for _, s in ipairs(m.logs) do
    if s:find("confirmed", 1, true) then confirmed = true end
  end
  H.eq(confirmed, false, "the lattice never confirms with only two observations")
  -- eleven dropped clicks: the protection is the measured value travel,
  -- not the confirm -- one detent each, nudges instead of escalation
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 13, "every click twisted")
  for k = 1, 13 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is one detent, the freeze held without the confirm")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (21 * 127 / 31 + 1)) < 0.15, true,
       "the nudge restores all four lost values plus one position up")
  local escalated = false
  for _, s in ipairs(m.logs) do
    if s:find("step escalation", 1, true) then escalated = true end
  end
  H.eq(escalated, false, "an unconfirmed narrow value never escalates")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "an unconfirmed narrow value never takes the absolute mode")
end)

H.test("a dead write path escalates its nudges, then pauses with one hint instead of spamming", function()
  -- the 19:25 field log: Cur TRACK drops EVERY upward write -- Twist of
  -- any size and SetPosition alike -- while downward ones apply in-
  -- stantly. V94/V95 nudged the same read-anchored target every four
  -- frozen windows forever. V96 keeps the first two nudges idempotent
  -- (a transient freeze still heals with one value, 18:46), escalates
  -- the target one value per failure up to four (an undershooting
  -- compressed lattice still crosses, 19:18: qsnap 387 vs interior
  -- 516), and after SIX failed nudges pauses with a single hint --
  -- the native knob remains the only lever there. Any real move
  -- re-arms the ladder
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks teach qsnap = 528
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- 32 dropped clicks: eight nudge windows -- six escalating SetPositions,
  -- then the pause. The step never leaves one detent throughout
  for _ = 1, 32 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 34, "every click twisted")
  for k = 1, 34 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is one detent, the freeze held all the way")
  end
  H.eq(#q.setps, 6, "two idempotent nudges, then 2x, 3x, clamped, clamped -- then no more")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the first two nudges stay read-anchored and idempotent (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (21 * 127 / 31 + 1)) < 0.15, true,
       "nudge 1 restores all four lost values plus one position up")
  H.eq(math.abs(q.setps[3] - (25 * 127 / 31 + 1)) < 0.15, true,
       "nudge 3 doubles the four lost values")
  H.eq(math.abs(q.setps[4] - (29 * 127 / 31 + 1)) < 0.15, true,
       "nudge 4 triples the four lost values")
  H.eq(math.abs(q.setps[5] - 127) < 0.01, true,
       "nudge 5 clamps at the top of the range")
  H.eq(math.abs(q.setps[6] - q.setps[5]) < 0.01, true,
       "the ladder caps there")
  local hints = 0
  for _, s in ipairs(m.logs) do
    if s:find("nudging paused", 1, true) then hints = hints + 1 end
  end
  H.eq(hints, 1, "the pause hint logs exactly once, not per window")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "a dead write path never takes the absolute mode")
end)

H.test("a multi-detent stuck window scales its nudge with the lost detents", function()
  -- the 19:36 field log: fast turning coalesces into multi-detent
  -- windows (d=16..32) while the Cur TRACK read stays frozen, and a
  -- one-value nudge crawls -- one value per four windows at best, too
  -- slow to climb in practice. V100 scales the nudge with ALL the
  -- detents the frozen run lost: eight lost detents set eight values
  -- plus the one-position overshoot, so a turn reaches one value per
  -- click at any pace
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks teach qsnap = 528
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- four dropped multi-detent clicks: the fourth window trips the
  -- threshold and the eight lost detents scale the set eightfold
  for _ = 1, 4 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 16)       -- two detents in one window
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 6, "every click twisted, the healthy ones included")
  for k = 3, 6 do
    H.eq(math.abs(q.twists[k] - 2 * 127 / 36) < 0.01, true,
         "twist " .. k .. " is still the raw two-detent step")
  end
  H.eq(#q.setps, 1, "one scaled nudge after four frozen windows")
  H.eq(math.abs(q.setps[1] - (25 * 127 / 31 + 1)) < 0.15, true,
       "the nudge carries all eight lost values past the frozen read (got "
         .. tostring(q.setps[1]) .. ", expected around " .. tostring(25 * 127 / 31 + 1) .. ")")
  local escalated = false
  for _, s in ipairs(m.logs) do
    if s:find("step escalation", 1, true) then escalated = true end
  end
  H.eq(escalated, false, "a scaled nudge never escalates the twist step")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages")
end)

H.test("a frozen fine grid nudges DOWN one value -- never two", function()
  -- the 19:40:33 field log: a down click on Cur TRACK from track 3
  -- (pos 7) landed, but the lagging read still said 7 -- the frozen
  -- counter fired its nudge, and the V97 down target x - gr - 129
  -- wrote 3.00, which floors into "Nouvel reg", TWO values down: a
  -- single down click jumped straight to track 1. The reads sit one
  -- position UNDER their cell start, so UP must overshoot the next
  -- read but DOWN must stop one position SHORT of the previous one:
  -- x - gr + 129 stays inside the target cell from any read, and it
  -- stays a harmless no-op when the twist had already landed behind
  -- the lagging read
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy DOWN clicks teach qsnap = 528
    m.pair(0, 8192 - 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- eleven dropped down clicks: one detent each, the nudge fires every
  -- fourth window -- read-anchored, so both nudges are identical
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 - 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 13, "every click twisted")
  for k = 1, 13 do
    H.eq(math.abs(q.twists[k] + one) < 0.01, true,
         "twist " .. k .. " is one detent down, the freeze held")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the down nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (9 * 127 / 31 + 1)) < 0.15, true,
       "the down nudge carries all four lost values, never past the target cell")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages on a fine grid")
end)

H.test("the CURRENT TRACK selector walks the whole mixer channel list", function()
  -- V113: the lattice is the mixer's WHOLE channel list -- the
  -- sequence's tracks (here 14; the empty normalTracks slots do not
  -- count, only the NAMED ones do), then 8 submixes, 4 returns, 16
  -- masters and ONE main out pair on top = 43 channels; value N =
  -- mixer channel N+1, read = v * 127 / cmax with cmax = tracks + 28
  -- (the old "4 positions per value, clamp at 32" was this top cell
  -- of the V94 project's 4-track list). ONE detent = ONE channel, the
  -- title names the channel (a track is "n name" with its REAL name,
  -- V115; submix/return/master the class label), the encoder slot
  -- carries the compact TOKEN ("T10", "Sub1", "Ret2", "Out1", "O10",
  -- "Main"), ONE SetValue lands after the settle, cell 0 = channel 1 =
  -- track 1 goes through SetPosition. Open loop: no escalation, no
  -- absolute mode, no nudge
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = {} },
  }, 14)
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- one detent up: cell 9 = channel 10 = a track, ONE SetValue -- the
  -- FIRST turn also anchors the shadow (the anchor log and the step
  -- ride the same detent: the anchor derives the count from the NAMED
  -- tracks, 14 + 29 = 43, read 24 -> cell 8, exactly the expected
  -- 12:01 field numbers)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(seen("43 mixer channels, cell 8 from read 24"), true,
      "the anchor counts the named tracks and lands cell 8")
  H.eq(#(q.twists or {}), 0, "no twist is forwarded for the selector")
  H.eq(#(q.setvs or {}), 1, "one detent = one channel = one SetValue")
  H.eq(q.setvs[1], 9, "cell 9 is the 0-based lattice index (mixer channel 10)")
  H.eq(#(q.setps or {}), 0, "no SetPosition while the cell is 1 and up")
  H.eq(seen("cell 9 [10 TrkJ]"), true, "V115: the title reads \"n name\" -- channel number and the track's REAL name")
  H.eq(m.textstr(0), "T10 ", "the encoder slot carries the compact track token")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "10 TrkJ", "the full value keeps the whole \"n name\"")
  -- five channels up: cell 14 = the FIRST SUBMIX (the 11:50 field law:
  -- SetValue(14) = "Submix 1" at 14 tracks)
  m.ticks(16)
  m.pair(0, 8192 + 8 * 5)
  m.ticks(12)
  H.eq(#q.setvs, 2, "one SetValue per settle, however fast the turn")
  H.eq(q.setvs[2], 14, "five detents = five channels: cell 14")
  H.eq(seen("cell 14 [Submix 1]"), true, "channel 15 is Submix 1, not \"Trk 15\"")
  -- V115: the 4-char slot carries the compact TOKEN ("Sub1"), never
  -- valtext's number squeeze ("Submix 1" -> "1"). The token is a
  -- compact form, not a prefix of the label -- the E16 (V115) waives
  -- its prefix-agreement guard for selector slots (empty full name),
  -- so the title keeps the whole class label
  H.eq(m.textstr(0), "Sub1", "the slot text is the class token, not the squeezed number")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Submix 1", "the full value keeps the whole class label")
  -- nine more: cell 23 = Return 2
  m.ticks(16)
  m.pair(0, 8192 + 8 * 9)
  m.ticks(12)
  H.eq(q.setvs[3], 23, "cell 23")
  H.eq(seen("cell 23 [Return 2]"), true, "channel 24 is Return 2")
  H.eq(m.textstr(0), "Ret2", "the return token")
  -- three more: cell 26 = Master 1/2, the first master pair
  m.ticks(16)
  m.pair(0, 8192 + 8 * 3)
  m.ticks(12)
  H.eq(q.setvs[4], 26, "cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true, "channel 27 is the first master pair")
  H.eq(m.textstr(0), "Out1", "the master token is \"Out\" + the pair number")
  -- nine more: cell 35 = Master 10, the first pair whose token no
  -- longer fits 4 characters ("Out10" is 5): "O10"
  m.ticks(16)
  m.pair(0, 8192 + 8 * 9)
  m.ticks(12)
  H.eq(q.setvs[5], 35, "cell 35")
  H.eq(seen("cell 35 [Master 19/20]"), true, "channel 36 is Master 19/20")
  H.eq(m.textstr(0), "O10 ", "master 10 compacts to \"O10\"")
  -- a big burst clamps at the top: cell 42 = the MAIN out pair
  m.ticks(16)
  m.pair(0, 8192 + 8 * 30)
  m.ticks(12)
  H.eq(q.setvs[6], 42, "a 30-detent burst clamps at the top cell")
  H.eq(seen("cell 42 [Out 31/32]"), true, "the top cell is the main out pair")
  H.eq(m.textstr(0), "Main", "the main out pair's token")
  H.eq(seen("settled -> SetValue 42"), true, "the top lands through SetValue")
  -- a big down burst walks to the floor and lands cell 0 = channel 1 =
  -- track 1 through SetPosition: SetValue(0) is unprobed
  m.ticks(16)
  m.pair(0, 8192 - 8 * 45)
  m.ticks(12)
  H.eq(#q.setvs, 6, "cell 0 does not send a SetValue")
  H.eq(#q.setps, 1, "the bottom cell lands via SetPosition")
  H.eq(q.setps[1], 0, "SetPosition 0 for cell 0 = mixer channel 1")
  H.eq(seen("cell 0 [1 TrkA]"), true, "the floor is channel 1 with its real name, never \"Trk 0\" or \"Trk -1\"")
  -- a dead detent at the wall writes nothing
  m.ticks(16)
  m.pair(0, 8192 - 8)
  m.ticks(12)
  H.eq(#q.setvs, 6, "a stray detent at the wall moves nothing")
  H.eq(#q.setps, 1, "no second SetPosition at the wall")
  -- one up detent steps straight off the floor: the shadow is the
  -- base, never the lagging read
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs, 7, "one up detent at the floor steps the cell, no banking")
  H.eq(q.setvs[7], 1, "the shadow is the base, not the lagging read")
  H.eq(seen("cell 1 [2 TrkB]"), true, "channel 2 is \"2 TrkB\"")
  -- the two-detent carry is gone, and the escalation never engages
  H.eq(seen("half step"), false, "no carry: the V111 half steps are gone")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the selector never runs the escalation machinery")
end)

H.test("the selector recalibrates its channel count from the MPC's own texts", function()
  -- the 12:01 field log: the empty normalTracks slots EXIST as objects
  -- (the mock keeps all 16 NAMED), so the name-counted prior says 45
  -- channels while the device lattice really has the 14-track
  -- mixer's 43. The MPC's own settled text names the class and its
  -- number; with the quiet read it pins the track count exactly
  -- (tracks = (28r - 127d) / (127 - r)), the shadow re-anchors and
  -- every later label is right again
  local texts = {}
  for j = 1, 14 do texts[j] = "Track" .. j end
  for j = 1, 8 do texts[14 + j] = string.format("Submix %d", j) end
  for j = 1, 4 do texts[22 + j] = string.format("Return %d", j) end
  for j = 1, 16 do texts[26 + j] = string.format("USBOut%d/%d", j * 2 - 1, j * 2) end
  texts[43] = "Out 31/32 <none>"
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = texts },
  })
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- walk to the first submix cell per the WRONG prior: the title
  -- claims "Submix 1" while the device really sits on channel 17 =
  -- Submix 3 (exactly the user's 12:01 report: tracks right, classes
  -- off). The FIRST turn also anchors the shadow: 16 named slots +
  -- 29 = a WRONG 45-channel prior (the anchor log rides the same
  -- detent)
  m.pair(0, 8192 + 8 * 8)
  m.ticks(12)
  H.eq(seen("45 mixer channels, cell 8 from read 24"), true,
      "16 named slots anchor a 45-channel prior")
  H.eq(#(q.setvs or {}), 1, "the burst settles")
  H.eq(q.setvs[1], 16, "the burst lands cell 16")
  H.eq(seen("cell 16 [Submix 1]"), true, "the wrong prior calls channel 17 \"Submix 1\"")
  -- 5 s of quiet: the settled text "Submix 3" at read 48 pins 14
  -- tracks = 43 channels, and the shadow re-anchors onto the same cell.
  -- The E16 keeps its heartbeat up through the rest: the link timeout
  -- is 150 ticks without a message from the device, and a heartbeat-free
  -- m.ticks(210) would mark the link gone mid-rest, so pollQ would never
  -- reach the quiet re-anchor (found by the first real CI run)
  m.ticks(105)
  m.connect()
  m.ticks(105)
  H.eq(seen("recalibrated 43 mixer channels (Submix 3 at read 48)"), true,
      "the MPC's own class text recalibrates the channel count")
  -- the next detent labels with the CORRECTED model: channel 18 =
  -- Submix 4 (the stale prior would have said "Submix 2")
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs, 2, "the shadow steps on the corrected lattice")
  H.eq(q.setvs[2], 17, "the corrected model keeps the cells aligned")
  H.eq(seen("cell 17 [Submix 4]"), true, "channel 18 is Submix 4 after the recalibration")
end)

H.test("the MPC's own master text never poisons the selector's display", function()
  -- V114, the 12:11 field log: the MPC's own value texts for the
  -- master pairs are "Out 1/2"/"USBOut21/22" -- correct for the MPC,
  -- but NOT the class label ("Master 1/2"). Two poison paths existed:
  -- the sweep's text adoption (one second after every detent the
  -- display flipped onto the MPC's text) and the quiet re-anchor's
  -- name cache (the MPC's text became the cell's display name at the
  -- next detent; V115 removed that cache entirely -- a track's real
  -- name is read from the mixer's track list itself). A selector slot
  -- shows its OWN label everywhere: the adoption is inert, and the
  -- MPC's text feeds only the recalibration
  local texts = {}
  texts[27] = "Out 1/2"                 -- cell 26 = master pair 1: the MPC's own text
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = texts },
  }, 14)
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- walk straight to cell 26 = the first master pair
  m.pair(0, 8192 + 8 * 18)
  m.ticks(12)
  H.eq(q.setvs[#q.setvs], 26, "the burst lands cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true, "the class label names the master pair")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Master 1/2", "the full value carries the class label")
  -- 5 s of quiet: the settled MPC text is "Out 1/2" -- the adoption
  -- must not flip the display onto it, and the quiet re-anchor must
  -- not pick it up either (its class parses as nothing, so
  -- it calibrates nothing either). The E16 heartbeats through the
  -- rest like on the device -- 150 link-timeout ticks would otherwise
  -- mark the link gone and the later detents would be ignored
  m.ticks(105)
  m.connect()
  m.ticks(105)
  H.eq(seen("recalibrated"), false, "the MPC's master text calibrates nothing")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Master 1/2",
      "the display keeps the class label through the quiet re-anchor")
  -- leave the cell and come back: a poisoned adoption would show the
  -- MPC's text ("Out 1/2") as the cell's name at the next detent
  m.pair(0, 8192 - 8)
  m.ticks(12)
  -- the 14-track lattice: returns sit on cells 22..25, so one down from
  -- the first master pair is Return 4 (the old expectation said
  -- "Return 2", the 16-track prior's numbering -- found by the first
  -- real CI run)
  H.eq(seen("cell 25 [Return 4]"), true, "one down: the return class")
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(q.setvs[#q.setvs], 26, "back on cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true,
      "the class label survived the quiet stay on the master cell")
end)

H.test("the playhead never takes the fine-grid nudge", function()
  -- the 09:32 field log: the PLAYHEAD read creeps one position behind
  -- its own clock while every write lands, and the creep confirmed a
  -- bogus "fine grid" of 129 ring units off slow turning -- the first
  -- fast coalesced burst then stalled the read long enough for the
  -- accumulated nudge to throw the playhead bars past the knob while
  -- its twists were delivering fine. A PLAYHEAD slot never counts a
  -- frozen window at all, and a text change re-arms the run everywhere
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 15, grid = 128,
            texts = texts, stuckAfter = 3, seqBars = 126 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- six dropped clicks: the read stays frozen (the mid-burst stall),
  -- far past the old four-window threshold -- and still no nudge ever
  for _ = 1, 6 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 9, "every click twisted, the healthy ones included")
  H.eq(#(q.setps or {}), 0, "no SetPosition nudge on the playhead, ever")
  local lagged = false
  for _, s in ipairs(m.logs) do
    if s:find("lags its own clock", 1, true) then lagged = true end
  end
  H.eq(lagged, true, "the lag hint logs once instead of nudging")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages")
end)

H.test("the playhead twist stays raw at the sequence floor", function()
  -- the 09:47 field log: the read-clamped target (pos + step, clamped
  -- to [0, mx]) shrank the down twist near the floor (-3.53 -> -3.0 ->
  -- -2.0 -> -1.0 -> 0.0) because the playhead's read counts BARS while
  -- the twist scale is 3.53 units per bar -- the scrub decelerated and
  -- died mid-bar while the knob kept turning. The raw twist goes
  -- through instead and the MPC's own handler clamps at the ends (the
  -- step is ceil(S*16/nst) integer units per detent since V109)
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 12, grid = 128, texts = texts,
            seqBars = 126 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy up clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- eight down clicks: the read walks to value 0 and grinds there --
  -- every twist is still the full raw one-detent step, the MPC clamps
  for _ = 1, 8 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 - 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 11, "every click twisted, the floor ones included")
  for k, tw in ipairs(q.twists) do
    H.eq(math.abs(math.abs(tw) - 56) < 0.01, true,
         "twist " .. k .. " stays the raw one-detent step at the floor")
  end
end)

H.test("BARS at a long sequence climbs past Bar 127 (V118)", function()
  -- the 13:47 field log: at Bar 1489 the BARS engage capped its scale
  -- at 127 -- the very FIRST detent clamped its target from 1488 down
  -- to 127 and the knob stayed caged there, every upward detent a
  -- silent noop. The bar scale runs to the SEQUENCE length: an anchor
  -- beyond 128 lifts the cap to the MPC's 999-bar ceiling (floored by
  -- the anchor so a longer project can never re-cage it)
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 300" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the first upward detent sets the bar")
  H.eq(q.setvs[1], 301, "target Bar 301 -- NOT the old 127 cage")
  -- the static mock text makes the settle recalibrate the off-by-one
  -- (the real MPC text follows the set), so the second detent's exact
  -- value wobbles -- but it must stay past the cage either way
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs >= 2, true, "the second detent sets again")
  H.eq(q.setvs[2] > 127, true, "the target keeps climbing, still past 127")
end)

H.test("BARS grows past a short anchor too (V118 day-2)", function()
  -- the 08:51 field log, day two: at a SHORT Bar 126 anchor the 127 cap
  -- let the knob climb to Bar 127 and noop'd right there -- one bar
  -- short of growing the sequence. The cap must never depend on the
  -- anchor: the anchor itself is the boundary, the MPC's own clamp is
  -- the ceiling, the in-flight credit is the leash
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the first upward detent sets the bar")
  H.eq(q.setvs[1], 127, "the target climbs past the short anchor to Bar 127")
  -- the second detent must set AGAIN -- the capped code clamped its
  -- target back to 127 and went noop, the knob was caged one bar short
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs >= 2, true, "past Bar 127 the knob still sets -- no cage")
  H.eq(q.setvs[2] > 125, true, "the second target keeps climbing")
end)

H.test("BARS fast windows go coarse, one revolution spans the length (V118 day-3)", function()
  -- the 08:54 field log: winding a long sequence ONE bar per detent is
  -- useless ("runter nur super langsam"). A single slow detent stays
  -- ONE bar (fine -- see the day-2 test), but a two-detent-or-faster
  -- window goes COARSE: ceil(L/36) bars per detent, so one revolution
  -- spans the whole current length, shrinking as L shrinks
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 300" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 16)     -- two detents inside one account window
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the fast window sets")
  H.eq(q.setvs[1], 318, "ceil(300/36) = 9 bars per detent, two detents = +18")
end)

H.test("the BARS ring shows the absolute share of 12600 (V118 day-3)", function()
  -- the user, 09:51: "einfach immer den absolutprozentwert anzeigen" --
  -- at Bar 126/127 the ring must sit at ~1% of the 12600 maximum, not
  -- at the ~98% the old (b-1)/127 share flashed right after the bank
  -- sweep, and not at GetPosition (its scale is the MPC's own, the ring
  -- jumped around during a turn)
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(5)
  H.eq(#(q.setvs or {}) >= 1, true, "the detent set the bar")
  H.eq(m.value(0), math.floor(127 / 12600 * 16383 + 0.5),
      "the ring share is Bar 127 of 12600 -- about one percent")
end)

H.test("the BARS ring sweeps in at its absolute share, not 100% (V118 day-3)", function()
  -- the user, 09:00 field log: after the bank sweep the ring still showed
  -- 100% at the very start -- the SWEEP path (readQ's full pass, a
  -- "Bar: n" text positioning the ring at page entry) still used the
  -- old (tb-1)/127 share: Bar 126 -> 125/127 ~= 98%. The sweep must
  -- show the same absolute share as the detent and the settle
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  m.ticks(5)                -- no detent at all: this is pure page entry
  H.eq(m.value(0), math.floor(126 / 12600 * 16383 + 0.5),
      "the sweep ring is Bar 126 of 12600 -- about one percent, not 98%")
end)

H.test("the BARS title never flashes the Bar: prefix, turn and settle agree (V118 day-3)", function()
  -- the user: "beim drehen blinkt im titel immer mal wieder bar: 126 auf
  -- statt einfach nur 126" -- the full value stream (the title's source)
  -- carried the whole display text "Bar: 126" while the 4-char text
  -- showed "126", so the title flipped between the two on every detent
  -- and settled on the bare number. The stream now strips the prefix:
  -- one text during the turn AND after it
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(5)
  H.eq(#(q.setvs or {}) >= 1, true, "the detent set the bar")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "127",
      "the full value stream carries the bare number, not \"Bar: 127\"")
  -- and the settled read-back shows the same bare number too
  m.ticks(20)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "126",
      "the settle streams the bare number as well -- no prefix flicker")
end)

H.test("a detent's full value streams immediately, the title never lags (V118 day-3)", function()
  -- the user: "geht es irgendwie dass wir generell den titel text nicht dem
  -- encoder text hinterherhinken haben?" -- the full value stream (the
  -- E16 title's source) was rate-limited to one send per 200 ms while
  -- the 4-char text rode every detent: mid-turn the title kept the OLD
  -- value until the limit opened. OUR OWN display texts bypass the rate
  -- limit now; the stream still rides a LONE drip-free tick, it just
  -- no longer waits. The second detent here sits INSIDE the first's
  -- old 200 ms window -- under the old code the stream stayed at "127"
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  m.pair(0, 8192 + 8)
  m.ticks(2)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "127",
      "the first detent's stream flushed without waiting for the rate limit")
  m.ticks(4)                 -- six ticks on: still inside the old 200 ms window
  m.pair(0, 8192 + 8)
  m.ticks(2)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "128",
      "the second detent's stream flushed too -- the title tracks the knob")
end)

H.test("one revolution spans the whole playhead read at any sequence length", function()
  -- the 10:50/10:51 field logs: ONE UNIT = 24 TICKS = 1/16 BAR AT ANY
  -- SEQUENCE LENGTH (the S-scaled unit and the 163-bar cap of V104-V108
  -- were analysis artifacts: at BARS 126 the 43.9012 coarse moved 1,056
  -- ticks = 44 units, at BARS 1489 the 661.78 moved 15,888 = 662), and
  -- the READ spans the SEQUENCE (position 127 = [S:4:72] at BARS 126
  -- too), not the 128-bar timeline. So the step counts sequence bars:
  -- ceil(S*16/nst) INTEGER units per detent -- the device rounds to
  -- whole units, an integer step never gets rounded -- and one
  -- revolution = the whole sequence at EVERY length, the 36th detent
  -- clamps at the end (BARS 36 = 16 units = one bar per detent, the
  -- original V104 feel)
  local m = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 126,
            ticks0 = 0 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 36, "every detent twisted")
  H.eq(math.abs(math.abs(q.twists[1]) - 56) < 0.01, true,
       "BARS 126: ceil(126*16/36) = 56 integer units per detent")
  H.eq(q.GetPosition(), 127,
       "one revolution crossed the whole 126-bar sequence, the last detent clamps")
  -- the same knob on a 36-bar sequence: one bar per detent, the V104 feel
  local m2 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 36,
            ticks0 = 0 },
  })
  m2.env.mpc.sequencer.GetEndOrLoop = function() return 36 * 3840 end
  local q2 = m2.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m2.ticks(16)               -- past the account reset so each pair is one click
    m2.pair(0, 8192 + 8)
    m2.ticks(10)               -- the window eval runs here
  end
  H.eq(math.abs(math.abs(q2.twists[1]) - 16) < 0.01, true,
       "a 36-bar sequence steps exactly 16 units = one bar per detent")
  H.eq(q2.GetPosition(), 127,
       "and one revolution still spans the whole sequence")
  -- and on the 1489-bar sequence of the 10:51 log: the read spans the
  -- WHOLE sequence, ceil(1489*16/36) = 662 units, one revolution covers
  local m3 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 1489,
            ticks0 = 0 },
  })
  m3.env.mpc.sequencer.GetEndOrLoop = function() return 1489 * 3840 end
  local q3 = m3.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m3.ticks(16)               -- past the account reset so each pair is one click
    m3.pair(0, 8192 + 8)
    m3.ticks(10)               -- the window eval runs here
  end
  H.eq(math.abs(math.abs(q3.twists[1]) - 662) < 0.01, true,
       "a 1489-bar sequence steps ceil(1489*16/36) = 662 integer units per detent")
  H.eq(q3.GetPosition(), 127,
       "one revolution spans the whole 1489-bar sequence")
end)

H.test("the playhead ring shows its true bar from the first poll", function()
  -- 09:54: with the scale undetected (mx = 1) qposition mapped the
  -- playhead's second bar (p = 1) onto the ring's far end (FULL) -- the
  -- ring flashed 100% until the detector saw p = 2. The bank-change
  -- sweep sets the playhead's scale (its read IS 0..127) before any
  -- poll can mis-map it
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 1, grid = 128, texts = texts },
  })
  m.ticks(30)                 -- idle polls: two agreeing reads push the ring
  local flashed, truetx = false, false
  for _, c in ipairs(m.out) do
    if c.ch == 0 and c.num == 10 then
      if c.val == 127 then flashed = true end
      if c.val == 1 then truetx = true end
    end
  end
  H.eq(flashed, false, "the ring never renders bar 2 as 100%")
  H.eq(truetx, true, "the ring shows bar 2 at its true position (hi byte 1)")
end)

H.test("playhead fine detents stop on whole beats", function()
  -- the 10:04 field request: the fixed step/8 walked the playhead in
  -- 48-tick half-beat steps, so a scrub that landed mid-beat (the device
  -- text only ever shows 24-tick steps) could never reach a beat
  -- boundary again. One fine detent moves exactly ONE BEAT in the turn
  -- direction, and a start mid-beat first snaps to the boundary -- the
  -- tick offset from the settled value text, the twist from the FLAT
  -- 24-tick unit (the 10:50 log: the S-scaled V108 beat 3.0868 landed
  -- on 3 device units = 72 ticks and the fine detents stuck on x:y:24;
  -- the 10:51 log confirmed 4 units = one exact beat at BARS 1489):
  -- dtk/24 is always an INTEGER 1..4 at any length, the device never
  -- rounds the snap again. Three full detents teach the lattice first,
  -- exactly like the nudge test: their read travels feed qsnap
  -- (narrow), which keeps the dead fine windows on the narrow branch --
  -- without it two dead windows would escalate the generic ladder into
  -- the absolute mode
  local m = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 126,
            ticks0 = 2 * 384 + 96 + 24 },
  })
  local q = m.qlinks[M.QROT[1]]
  H.eq(q.GetValueString(), "3 : 2 : 24", "the scenario starts mid-beat")
  for _ = 1, 3 do              -- three healthy clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- a full detent spans S/36 bars: here it lands mid-beat on :24
  H.eq(q.GetValueString(), "13 : 4 : 24", "eleven and a half bars up, mid-beat on the grid")
  m.pair(0, 8192 + 8)          -- a full detent lands mid-beat again
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 24", "the full detent keeps the whole-sequence step")
  H.eq(math.abs(math.abs(q.twists[4]) - 56) < 0.01, true,
       "the full detent twists ceil(126*16/36) = 56 units")
  m.pair(0, 8192 - 1)          -- mid-beat: snap onto the beat
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 00", "a mid-beat start snaps down onto the beat")
  H.eq(math.abs(q.twists[5] + 1) < 0.01, true,
       "the 24-tick snap is exactly 1 integer unit")
  m.pair(0, 8192 - 1)          -- on the beat: one full beat down
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 1 : 00", "on a beat, one fine detent crosses exactly one beat")
  H.eq(math.abs(q.twists[6] + 4) < 0.01, true,
       "a whole beat = exactly 4 integer units")
  m.pair(0, 8192 + 1)          -- and back up onto the next beat
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 00", "up snaps symmetrically")
  H.eq(math.abs(q.twists[7] - 4) < 0.01, true,
       "the up twist covers the same whole beat")
  m.pair(0, 8192 + 8)          -- a full detent again: this one lands ON a beat
  m.ticks(10)
  H.eq(q.GetValueString(), "20 : 4 : 00", "the full detent lands on a beat by grid luck")
  H.eq(math.abs(math.abs(q.twists[8]) - 56) < 0.01, true,
       "still the whole-sequence step")
  m.pair(0, 8192 - 1)          -- on the beat: one full beat down
  m.ticks(10)
  H.eq(q.GetValueString(), "20 : 3 : 00", "and one beat per fine detent, never a half")
  H.eq(math.abs(q.twists[9] + 4) < 0.01, true,
       "still a whole beat, never a half")
  H.eq(#(q.setps or {}), 0, "and no SetPosition ever fired on the playhead")
  -- the same snap on the 1489-bar sequence of the 10:51 log: the read
  -- spans the WHOLE sequence, the unit is still 24 ticks, and the snap
  -- detents exercise the 3- and 2-unit variants
  local m2 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 1489,
            ticks0 = 100 * 384 + 96 + 24 },
  })
  m2.env.mpc.sequencer.GetEndOrLoop = function() return 1489 * 3840 end
  local q2 = m2.qlinks[M.QROT[1]]
  H.eq(q2.GetValueString(), "101 : 2 : 24", "the long scenario starts mid-beat too")
  for _ = 1, 3 do              -- teaching again: ~41 bars per detent
    m2.pair(0, 8192 + 8)
    m2.ticks(10)
  end
  H.eq(q2.GetValueString(), "225 : 2 : 72", "three detents scrubbed ~124 bars, landing mid-beat")
  m2.pair(0, 8192 - 1)          -- mid-beat on :72: a 3-unit snap down
  m2.ticks(10)
  H.eq(q2.GetValueString(), "225 : 2 : 00", "a 72-tick offset snaps down with 3 units")
  H.eq(math.abs(q2.twists[4] + 3) < 0.01, true,
       "the snap is exactly 3 integer units on the long read")
  m2.pair(0, 8192 - 1)
  m2.ticks(10)
  H.eq(q2.GetValueString(), "225 : 1 : 00", "and again: one beat per fine detent, never mid-bar")
  H.eq(math.abs(q2.twists[5] + 4) < 0.01, true,
       "still exactly 4 units")
  m2.pair(0, 8192 + 8)          -- a full detent lands mid-beat again
  m2.ticks(10)
  H.eq(q2.GetValueString(), "266 : 2 : 48", "the full detent lands mid-beat on the long read too")
  H.eq(math.abs(math.abs(q2.twists[6]) - 662) < 0.01, true,
       "the full detent keeps the whole-sequence step: ceil(1489*16/36)")
  m2.pair(0, 8192 - 1)          -- mid-beat on :48: a 2-unit snap down
  m2.ticks(10)
  H.eq(q2.GetValueString(), "266 : 2 : 00", "a 48-tick offset snaps down with 2 units")
  H.eq(math.abs(q2.twists[7] + 2) < 0.01, true,
       "the 48-tick snap is exactly 2 integer units")
  H.eq(#(q2.setps or {}), 0, "no SetPosition on the long read either")
end)

H.run()
