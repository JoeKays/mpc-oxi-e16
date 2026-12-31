-- test_e16.lua — black-box tests for script/e16mixer.lua through its firmware
-- callbacks (midi.onCC, controller.onEncoderTurn/Press/Release, page.onInit,
-- page.onPageChange, system.update) with a mocked e16-launcher API.
-- Ring expectations: 1 marker LED per side of the
-- bottom seam in the ARC colour (form-only distinction), bipolar PAN at the top seam, unassigned = dark.
--
-- Run: lua5.4 tests/test_e16.lua

local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
local H = dofile(here .. "/harness.lua")
local E = (assert(loadfile(here .. "/mock_e16.lua")))(H)

local function find(name)
  for _, p in ipairs({ here .. "/../script/" .. name, here .. "/../" .. name }) do
    local f = io.open(p, "rb")
    if f then f:close() return p end
  end
  error("cannot find " .. name .. " (looked next to tests/)")
end
local LUA_E16 = find("e16mixer.lua")

local function fresh(cfg)
  local m = E.new(cfg or {})
  m.loadscript(LUA_E16)
  m.oninit()
  return m
end

-- v1.4.6: the launcher's encoder ids and ring chains run TOP-down, the
-- mixer's channels BOTTOM-up (channel 1 = the bottom-left knob = e.id 13).
-- The scene flips ids through FLIP, so the tests must too: a channel c's
-- ring sits at chain position FLIP[c], and the knob e.id k works channel
-- FLIP[k]. MIDI (setvalue/name/colour/flash/CC99) stays channel-keyed.
local FLIP = { 13, 14, 15, 16, 9, 10, 11, 12, 5, 6, 7, 8, 1, 2, 3, 4 }

local function litstr(m, c)                    -- the ring of CHANNEL c (at chain FLIP[c])
  local l = m.lit(FLIP[c])
  table.sort(l)
  return table.concat(l, ",")
end

local function led(m, c, l)                    -- one LED of channel c's ring
  return m.led(FLIP[c], l)
end

-- ------------------------------------------------------------------- rings

H.test("VOL-page zero: track-colour anchors + white position LED at the bottom", function()
  local m = fresh()
  m.name(0, "TrkA")
  m.setvalue(0, 0)
  H.eq(litstr(m, 1), "1,16", "track-colour anchors at 1 and 16, white position LED at 1")
  H.triple(led(m, 1, 1), { 25, 25, 25 }, "LED 1: white position LED (overwrites track colour)")
  H.triple(led(m, 1, 16), { 0, 25, 5 }, "LED 16: track colour anchor")
end)

H.test("VOL-page value 455: white position LED at 1, track-colour anchors", function()
  local m = fresh()
  m.name(0, "TrkA")
  m.setvalue(0, 455)
  H.eq(litstr(m, 1), "1,16", "position LED at 1, anchor at 16")
  H.triple(led(m, 1, 1), { 25, 25, 25 }, "white position LED at LED 1")
  H.triple(led(m, 1, 16), { 0, 25, 5 }, "track colour anchor")
end)

H.test("PAN is bipolar at the top seam (Builds Y-Y3)", function()
  local m = fresh()
  m.page(9)
  m.setvalue(0, 8191)
  H.eq(litstr(m, 1), "8,9", "centre: first left and right of the seam")
  H.triple(led(m, 1, 8), { 0, 25, 5 }, "centre in the arc colour (form-only distinction)")
  m.setvalue(0, 8192)
  H.eq(litstr(m, 1), "8,9", "8192 is centre too")
  m.setvalue(0, 8150)
  H.eq(litstr(m, 1), "8,9", "8150 is inside the label's C band (d = 0): the centre mark")
  m.setvalue(0, 8233)
  H.eq(litstr(m, 1), "8,9", "8233 too: the ring agrees with the \"C\" label, no arc")
  m.setvalue(0, 8274)
  H.eq(litstr(m, 1), "9", "outside the band (d = 1, \"R1\"): the arc grows from the seam")
  m.setvalue(0, 0)
  H.eq(litstr(m, 1), "1,2,3,4,5,6,7,8", "hard left: the whole left half")
  m.setvalue(0, 16383)
  H.eq(litstr(m, 1), "9,10,11,12,13,14,15,16", "hard right: the whole right half")
end)

H.test("overload flash: the whole ring red, 30 ticks", function()
  local m = fresh()
  m.name(0, "TrkA")
  m.flash(1)
  for led = 1, 16 do
    H.triple(m.led(FLIP[1], led), { 25, 0, 0 }, "LED " .. led .. " red (dim 255)")   -- m.led: the loop var shadows the led() helper
  end
  m.ticks(29)
  H.triple(led(m, 1, 8), { 25, 0, 0 }, "still flashing at tick 29")
  m.ticks(2)
  H.triple(led(m, 1, 1), { 25, 25, 25 }, "back to white position LED at 1 when flash ends")
  H.triple(led(m, 1, 16), { 0, 25, 5 }, "track-colour anchor at 16")
  H.triple(led(m, 1, 8), { 0, 0, 0 }, "and LED 8 dark again")
end)

H.test("unassigned Q-Link stays completely dark", function()
  local m = fresh()
  m.page(16)
  m.name(0, "    ")           -- an all-space label: this bank has nothing here
  H.eq(litstr(m, 1), "", "all 16 LEDs off, no zero marker in a made-up colour")
  m.setvalue(0, 8000)         -- the MPC is the master on the Q page
  H.eq(litstr(m, 1), "", "a ring value does not light an unassigned slot")
end)

H.test("assigned Q slot: label, value text, thematic colour", function()
  local m = fresh()
  m.page(16)
  m.name(0, "Filt")
  m.text(0, "50% ")
  -- v1.4.6: the launcher grid draws top-down while the channels count
  -- bottom-up, so channel 1's text lands at cell 13 (the bottom-left cell)
  H.eq(m.slots[13], "50%", "the value text replaces the label after a change")
  H.triple(led(m, 1, 1), { 0, 25, 25 }, "zero marker in the QCOL fallback cyan")
  m.colour(0, 0, 255, 255)    -- the MPC's thematic colour (RGB >> 1 on the wire)
  H.triple(led(m, 1, 1), { 0, 25, 25 }, "marker follows the thematic colour")
end)

-- ------------------------------------------------------------------ titles

H.test("Q page: a fast spin is sent in chunks of at most 63", function()
  local m = fresh()
  m.page(16)
  m.turn(13, 30, 16)             -- one event of 30 detents = 106 whole units, over the clamp
  m.ticks(1)                   -- the first chunk goes out, the rest waits for its tick
  H.eq(m.value(0), 8192 + 63, "chunk 1: the delta is capped at +63")
  m.ticks(1)
  H.eq(m.value(0), 8192 + 43, "chunk 2: the remainder follows on the next tick")
  m.ticks(1)
  H.eq(m.value(0), 8192 + 43, "no third send: the wire stays quiet once the turn is through")
  m.turn(13, -30, 16)           -- and the same against the clock
  m.ticks(1)
  H.eq(m.value(0), 8192 - 63, "ccw chunk 1: capped at -63")
  m.ticks(1)
  H.eq(m.value(0), 8192 - 43, "ccw chunk 2: the negative remainder keeps its sign")
end)

H.test("Q page: one full rotation of 36 detents sweeps exactly 128 units", function()
  local m = fresh()
  m.page(16)
  local total = 0
  for _ = 1, 36 do
    m.turn(13, 1, 16)
    m.ticks(1)
    total = total + (m.value(0) - 8192)
  end
  H.eq(total, 128, "36 detents = the whole 128-unit range, remainder-free")
  total = 0
  for _ = 1, 36 do
    m.turn(13, -1, 16)
    m.ticks(1)
    total = total + (m.value(0) - 8192)
  end
  H.eq(total, -128, "and back: the negative rotation sweeps -128 exactly")
end)

H.test("Q page: a fine turn below the clamp still goes out whole", function()
  local m = fresh()
  m.page(16)
  m.press(29); m.turn(13, 5, 16); m.release(29)   -- press id 29 = knob e.id 13 = the bottom-left = channel 1
  m.ticks(1)
  H.eq(m.value(0), 8192 + 5, "a held turn of 5 is one untouched send")
  H.eq(m.cccount(127), 0, "a release after a turn is a fine turn, not a toggle")
end)

H.test("title: full name + full value of the last turned slot", function()
  local m = fresh()
  m.page(16)
  m.fullname(0, "Time Cor")   -- slot 0 on the wire = channel 1 = the bottom-left knob
  m.turn(13, 1, 16)
  m.ticks(1)                  -- the turn's own value pair goes out first
  H.eq(m.value(0), 8192 + 3, "one detent hands over 128/36 units: 3 whole units first")
  m.text(0, "100")            -- the 4-char value text, as the MPC drip pushes it
  m.fullvalue(0, "100")
  m.ticks(4)                  -- tk reaches a multiple of 5
  H.eq(m.title(), "Time Cor 100", "name and value in ONE line; the value keeps the whole text")
end)

H.test("a fresh 4-char label drops the stale full name", function()
  local m = fresh()
  m.page(16)
  m.name(0, "Filt")
  m.fullname(0, "Old Param")
  m.name(0, "NewP")           -- bank change: the label changed
  m.text(0, "100")
  m.fullvalue(0, "100")
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "NewP 100", "the stale full name must not survive the label")
end)

H.test("an EMPTY full name must not block the label fallback", function()
  local m = fresh()
  m.page(16)
  m.name(0, "Filt")
  m.fullname(0, "            ")   -- 12 spaces: the API has no name
  m.text(0, "100")
  m.fullvalue(0, "100")
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "Filt 100", "empty string is truthy in Lua; the label takes over")
end)

H.test("the title budget is 24 (V118 day-4): the launcher clips, the mixer trims the name", function()
  local m = fresh()
  m.page(16)
  m.name(0, "EvMo")
  m.fullname(0, "Ev Mode1")
  m.text(0, "ONE-")
  m.fullvalue(0, "ONE_SHOT")   -- decodes to ONE-SHOT, matches the cut
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "Ev Mode1 ONE-SHOT",
      "17 chars fit whole now -- the V115 cap trimmed the name to 15")
  -- a longer one still caps: the value keeps priority, the name is
  -- trimmed to whatever is left of the 24. Both streams carry 12 chars,
  -- so a full 12-char value leaves 24 - 12 - 1 = 11 name chars
  m.fullname(0, "Seq Env Mode One")   -- the 12-char name stream ends at "Seq Env Mode"
  m.fullvalue(0, "ONE_SHOT_LONG")     -- decodes to "ONE-SHOT-LON", the wire keeps 12
  m.ticks(5)
  H.eq(m.title(), "Seq Env Mod ONE-SHOT-LON",
      "the name is trimmed to fit, the value keeps priority, exactly 24 chars")
end)

H.test("onInit aligns the launcher title LEFT (V118 setTitleAlign)", function()
  -- the patched launcher centers by default (the stock look); the mixer
  -- opts into the left edge, its title is the main display
  local m = fresh()
  m.oninit()
  H.eq(m.titleAlign, "left", "onInit calls page.setTitleAlign('left')")
end)

H.test("a stale full value must not override the fresh 4-char cut", function()
  local m = fresh()
  m.page(16)
  m.name(0, "EvMo")
  m.text(0, "LOOP")            -- the sweep's last 4-char push
  m.fullvalue(0, "LOOP")       -- one stream completed: valfull[1] = "LOOP"
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "EvMo LOOP", "a full value that matches the cut may speak")
  m.text(0, "ONE-")            -- he turns to ONE-SHOT: the label is fresh, but its
                               -- own confirm stream is still on the wire. V118
                               -- anti-flutter: the left-aligned title must not
                               -- flash the 4-char cut for those few ticks
  m.ticks(5)
  H.eq(m.title(), "EvMo LOOP",
      "within the 40-tick hold the last full text speaks, no Cut flash")
  m.ticks(45)                  -- the confirm stream never came: the hold expires
  H.eq(m.title(), "EvMo ONE-", "after expiry the stale valfull must not override the fresh cut")
  m.fullvalue(0, "ONE_SHOT")  -- the lone retry stream (sweep-end pend): hyphen escaped on the wire
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-SHOT", "the escaped '_' decodes back to '-' and heals the title")
end)

H.test("a turn's label-then-stream pair never flashes the cut (V118)", function()
  local m = fresh()
  m.page(16)
  m.name(0, "Filt")
  m.text(0, "100")
  m.fullvalue(0, "100")        -- settled: the sweep's stream landed
  m.turn(13, 1, -16)
  m.ticks(5)
  H.eq(m.title(), "Filt 100", "settled state: the full value speaks")
  m.text(0, "90")              -- a detent: the label is fresh, its stream still on the wire
  m.ticks(5)                   -- tk reaches a multiple of 5: the title repaints INSIDE the hold
  H.eq(m.title(), "Filt 100",
      "the hold keeps the title steady -- NO flicker to the 4-char cut")
  m.fullvalue(0, "90")        -- the turn's own stream lands within the 40-tick hold
  m.ticks(5)
  H.eq(m.title(), "Filt 90", "the new full value speaks, agreement as ever")
end)

H.test("a selector slot's full value speaks without prefix agreement (V115)", function()
  local m = fresh()
  m.page(16)
  -- the MPC's CURRENT TRACK selector: an empty full name, the "CurT"
  -- parameter label, the compact channel TOKEN ("Sub1") on the 4-char
  -- slot and the channel's display name ("Submix 1") as the full
  -- value. The token is a compact form of the display name, never its
  -- prefix -- the guard waiver (empty full name + a real parameter
  -- label) must let the whole display name speak anyway
  m.name(0, "CurT")
  m.text(0, "Sub1")
  -- the wire order: the sweep sends the 4-char labels first, the full
  -- streams flush LONE at the sweep's end -- and a label CC DROPS the
  -- cached full name (the decoder's stale mirror), so the empty stream
  -- must land AFTER the label or it is never seen as the marker
  m.fullname(0, "            ")   -- 12 spaces: the selector has no parameter name
  m.fullvalue(0, "Submix 1")
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "CurT Submix 1", "the waived guard lets the full display name speak")
  H.eq(m.slots[13], "Sub1", "the encoder slot keeps its compact token")
end)

H.test("a name-less parameter keeps the stale guard (V115)", function()
  local m = fresh()
  m.page(16)
  -- an empty full name AND an empty 4-char parameter label: not a
  -- selector (a name-less parameter has neither marker), so the
  -- prefix agreement still rules -- a stale full value must not
  -- override the fresh cut
  m.fullname(0, "            ")
  m.name(0, "    ")
  m.text(0, "LOOP")
  m.fullvalue(0, "ONE_SHOT")   -- stale: not a prefix of the fresh cut
  m.turn(13, 1, 16)
  m.ticks(5)
  H.eq(m.title(), "LOOP", "no parameter label, no agreement: the fresh cut alone")
end)

H.test("a garbled full value falls back to the fresh cut (hyphen lost on the wire)", function()
  local m = fresh()
  m.page(16)
  m.name(0, "EvMo")
  m.text(0, "ONE-")
  m.turn(13, 1, 16)
  m.fullvalue(0, "ONESHOT")    -- the hyphen char never arrived on the wire
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-", "the mismatch does not match the cut, so the cut speaks")
end)

H.test("no MPC: heartbeat out, NO MPC title after 150 ticks", function()
  local m = fresh()
  m.ticks(160)
  H.eq(m.title(), "NO MPC", "the idle alarm overrides the title")
  H.eq(m.cccount(100), 4, "heartbeats at tk 1, 51, 101, 151")
end)

-- ------------------------------------------------------------------ inputs

H.test("turns drip out one value pair per encoder per tick", function()
  local m = fresh()
  m.turn(13, 1, 13)
  m.turn(13, 1, 13)             -- the bottom-left knob (e.id 13 = channel 1, wire ch 0); two detents in one tick
  m.ticks(1)
  H.eq(m.value(0), 910, "2 x GAIN 455 coalesced into ONE pair")
  H.eq(m.cccount(10, 0), 1, "exactly one CC 10")
  H.eq(m.cccount(11, 0), 1, "exactly one CC 11")
  H.eq(m.slots[13], "-44", "the dB label for 910")
end)

local function fineLauncher(f) return f == "ring" or f == "fineturns" end

H.test("fine turns: only asked for on a launcher that has them", function()
  H.eq(fresh({ has = fineLauncher }).fine, true, "switched on")
  H.eq(fresh().fine, nil, "an older launcher is not asked")
end)

H.test("fine turns: a half step is half a step, one turn of 72 the same range as 36", function()
  local m = fresh({ has = fineLauncher })
  m.turn(13, 1, 13); m.ticks(1)
  H.eq(m.value(0), 227, "half of GAIN 455, rounded down")
  m.turn(13, 1, 13); m.ticks(1)
  H.eq(m.value(0), 455, "two half steps are exactly one step")
  m.turn(13, -1, 13); m.turn(13, -1, 13); m.ticks(1)
  H.eq(m.value(0), 0, "and back to exactly 0")
  for _ = 1, 72 do m.turn(13, 1, 13); m.ticks(1) end
  H.eq(m.value(0), 36 * 455, "one turn")
  m.press(29)
  m.turn(13, -1, 13); m.ticks(1)
  H.eq(m.value(0), 36 * 455 - 28, "held: half of GAIN // FINE")
end)

H.test("fine turns: the Q page still sweeps 128 units a turn, held 1 unit a full step", function()
  local m = fresh({ has = fineLauncher })
  m.page(16)
  local function sweep(n, d)
    local sum = 0
    for _ = 1, n do
      local before = m.cccount(11, 0)
      m.turn(13, d, 16); m.ticks(1)
      if m.cccount(11, 0) > before then
        local u = m.value(0) - 8192
        H.eq(u * d > 0 and u * d <= 2, true, "1 or 2 units a half step")
        sum = sum + u
      end
    end
    return sum
  end
  H.eq(sweep(72, 1), 128, "one turn")
  H.eq(sweep(72, -1), -128, "and back")
  m.press(29)
  H.eq(sweep(72, 1), 36, "held: 36 units a turn, as before")
end)

H.test("OWN window: the value pages ignore the echo for 15 ticks", function()
  local m = fresh()
  m.page(9)
  m.setvalue(0, 4000)
  H.eq(litstr(m, 1), "4,5,6,7,8", "echo applies while idle")
  m.turn(13, 1, 9)
  m.setvalue(0, 10000)        -- the MPC's echo inside the OWN window
  H.eq(litstr(m, 1), "5,6,7,8", "the echo was swallowed, the ring keeps the turn")
  m.ticks(15)
  m.setvalue(0, 10000)
  H.eq(litstr(m, 1), "9,10", "after OWN ticks the echo applies again")
end)

H.test("push on the Q page sends CC 127, a fine turn does not", function()
  local m = fresh()
  m.page(16)
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 1, "press-release toggles")
  H.eq(m.lastcc(127), 0, "press 29 = knob e.id 13 = the bottom-left: channel index 0 (v1.4.6 id flip)")
  m.press(29)
  m.turn(13, 1, 16)             -- held + turn: fine, not a toggle
  m.release(29)
  H.eq(m.cccount(127), 1, "a fine turn must not toggle")
end)

H.test("a press on the VOL, PAN and SND pages sends CC 127, a fine turn does not (v1.4.5/v1.4.8)", function()
  local m = fresh()
  m.page(13)                  -- VOL A
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 1, "a press on VOL A sends the press CC (the MPC toggles the mute)")
  H.eq(m.lastcc(127), 0, "press 29 = knob e.id 13 = the bottom-left: channel index 0")
  m.press(29)
  m.turn(13, 1, 13)            -- held + turn: a FINE adjust, not a press
  m.release(29)
  H.eq(m.cccount(127), 1, "a fine turn on VOL A must not press")
  m.page(9)                  -- PAN A
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 2, "a press on PAN A sends the press CC too (the MPC centers the pan)")
  m.page(14)                  -- VOL B
  m.press(20)
  m.release(20)
  H.eq(m.cccount(127), 3, "VOL B presses too")
  H.eq(m.lastcc(127), 15, "press 20 = knob e.id 4 = the TOP-right: channel 16, index 15 (v1.4.6 id flip)")
  m.page(10)                  -- PAN B
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 4, "PAN B presses too")
  m.page(5)                   -- SND A1: the press goes out too (v1.4.8)
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 5, "a send page sends the press CC too (the MPC toggles 0 <-> 100%, v1.4.8)")
  m.page(11)                   -- PROJECT 1 (v1.4.9): a Q page now
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 6, "a PROJECT 1 page sends the press too (the MPC toggles the Q-Link, v1.4.9)")
end)

H.test("a page landing stays: the knob e.id N opens page N (v1.4.6/v1.4.7, no redirect)", function()
  local m = fresh()
  H.eq(m.pg, 13, "onInit boots on page 13 (VOL A): setPage moves the launcher state, no hop")
  m.showpage(13)               -- Shift+push the bottom-left knob (e.id 13): the launcher opens page 13
  H.eq(m.pg, 13, "page 13 -> 13: the bottom-left knob opens VOL A, the label printed above it")
  H.eq(m.lastcc(99), 12, "the MPC hears the landing on CC 99: 13 - 1")
  local n99 = m.cccount(99)
  m.ticks(3)
  H.eq(m.cccount(99), n99, "no ping-pong to guard anymore: the landing just stays")
  m.showpage(16)                -- the bottom-right knob (e.id 16)
  H.eq(m.pg, 16, "page 16 -> 16: the Q-Links sit at the picker's bottom-right cell (v1.4.7)")
  H.eq(m.lastcc(99), 15, "CC 99 = 16 - 1")
  m.showpage(11)                -- the knob e.id 11 (PAN's row, third cell): PROJECT 1 since v1.4.9
  H.eq(m.pg, 11, "page 11 -> 11: the cell opens the page printed above it, PROJECT 1 (v1.4.9)")
  H.eq(m.lastcc(99), 10, "CC 99 = 11 - 1")
  m.turn(13, 1, 11)
  m.ticks(1)
  H.eq(m.cccount(10, 0) > 0, true, "a turn on the PROJECT 1 page sends its QDELTA pair (v1.4.9)")
  m.showpage(11)                -- a same-page landing: the launcher fires onPageChange anyway
  H.eq(m.pg, 11, "the page stays put, exactly one repaint+announce per landing")
  m.showpage(13)               -- back to VOL A
  H.eq(m.pg, 13, "13 again: every landing paints the page it lands on")
  m.press(29)
  m.release(29)
  H.eq(m.cccount(127), 1, "a push on VOL A sends CC 127: the mute toggle (v1.4.5)")
  H.eq(m.lastcc(127), 0, "press 29 = knob e.id 13 = the bottom-left: channel index 0")
end)

H.test("a picker press opens exactly the printed page (v1.4.6/v1.4.7)", function()
  local m = fresh()
  m.showpage(13)               -- a press with the picker open runs the same show_page path
  H.eq(m.pg, 13, "the picker's bottom-left cell prints VOLUME (page 13): its knob opens it")
  H.eq(m.lastcc(99), 12, "and the MPC hears page 13")
  m.showpage(5)                -- the knob under the picker cell that prints SEND 1
  H.eq(m.pg, 5, "page 5 -> 5: the knob under the printed SEND 1 cell opens SEND 1 (v1.4.7)")
  H.eq(m.lastcc(99), 4, "CC 99 = 5 - 1")
end)

H.test("without ring.*: the leds.updateByIndex fallback with quantised colour", function()
  local m = fresh({ has = function() return false end })
  m.setvalue(0, 455)
  local found = false
  for _, c in ipairs(m.ledcalls) do
    if c.i == 13 and c.v == 455 then   -- channel 1 draws at chain 13 (the bottom-left knob)
      found = true
      -- DEFCOL {0,255,51}: (0>>5)<<4 | (255>>5)<<2 | (51>>6) = 28
      H.eq(c.c, 28, "launcher palette index for the default colour")
    end
  end
  H.eq(found, true, "the fallback path drew the value")
end)

H.run()
