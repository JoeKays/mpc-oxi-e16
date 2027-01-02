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

-- A Q-page scenario: qlinkspecs keyed by CHANNEL (0..15); physical placement
-- is the identity (v1.4.0: one coordinate space, bottom-left = 0). Unlisted
-- slots are unassigned.
local function qscenario(qlinkspecs, ntracks)
  local phys = {}
  for slot, spec in pairs(qlinkspecs) do
    phys[M.QROT[slot + 1]] = M.qlink(spec)
  end
  local m = M.new{ qlinks = phys, ntracks = ntracks }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()               -- boot-page (VOL) state push
  m.page(16)                 -- Q-page entry: readQ(full) + sweep start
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
  H.eq(n, 16 * 13 + 5 + 13 + 13 + 1 + 1 + 1, "registered CC count")
  for ch = 0, 15 do
    for _, num in ipairs({ 0, 1, 2, 3, 5, 6, 7, 8, 10, 11, 12, 13, 14 }) do
      H.eq(set[ch .. ":" .. num], true, "missing registration " .. ch .. ":" .. num)
    end
  end
  for _, num in ipairs({ 96, 97, 98, 99, 100, 126, 127 }) do
    H.eq(set["15:" .. num], true, "missing control registration 15:" .. num)
  end
  for num = 101, 113 do
    H.eq(set["15:" .. num], true, "missing name-stream registration 15:" .. num)
  end
  for num = 81, 93 do
    H.eq(set["15:" .. num], true, "missing value-stream registration 15:" .. num)
  end
  for num = 114, 125 do
    H.eq(set["15:" .. num], nil, "the channel-mode range must not be registered 15:" .. num)
  end
  H.eq(m.timerms, 20, "timer rate")
end)

H.test("heartbeat connect pushes the boot-page (VOL) state exactly", function()
  local m = fresh()
  m.connect()
  H.eq(#m.out, 145, "16 tracks x (2 value + 4 name + 3 colour) + 1 recState")
  local exp = {
    { 0, 10, 64 }, { 0, 11, 0 },            -- 0.5 -> 8192
    { 0, 0, 84 }, { 0, 1, 114 }, { 0, 2, 107 }, { 0, 3, 65 },    -- "TrkA": E1 (bottom-left) shows track 1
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
  m.pair(0, 12000)                    -- channel 0 = E1 (bottom-left) -> track 1
  H.almost(m.tracks[M.QROT[1]].Volume.value, 12000 / 16383, "property value")
  H.eq(m.tracks[M.QROT[1]].nsetpan, nil, "no setter on the Volume page")
end)

H.test("a Pan pair goes through SetPan() and the property (field finding L4)", function()
  local m = fresh()
  m.connect()
  m.page(9)
  m.pair(1, 16383)                    -- channel 1 = E2 -> track 2
  local t = m.tracks[M.QROT[2]]
  H.eq(t.nsetpan, 1, "SetPan called once")
  H.almost(t.lastpan, 1.0, "setter argument")
  H.almost(t.Pan.value, 1.0, "property also written")
end)

H.test("without a project nothing is written, over a window it is (LIMITATIONS L8)", function()
  local m = fresh()
  m.connect()
  m.page(9)
  local function untouched(what)
    m.pair(2, 10000)                  -- channel 2 = E3 -> track 3
    H.almost(m.tracks[M.QROT[3]].Pan.value, 0.5, what .. ": property untouched")
    H.eq(m.tracks[M.QROT[3]].nsetpan, nil, what .. ": setter not called")
  end
  for _, p in ipairs({ "New Project", "Progress" }) do m.env.mpc.engineMode.CurrentPopup.value = p; untouched(p) end
  local first = m.tracks[0].Name.value
  m.env.mpc.engineMode.CurrentPopup.value = "MPC Question"; m.tracks[0].Name.value = ""; untouched("a question before there is a project")
  m.tracks[0].Name.value = first; m.pair(2, 10000)
  H.almost(m.tracks[M.QROT[3]].Pan.value, 10000 / 16383, "a question over a project", 1e-3)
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

-- -------------------------------------------- L17 track-table corruption detector
-- After a cross-page track move the MPC engine can hand the SAME track to
-- two slots (field finding: after 3 -> 9 channels 3 AND 4 both drove
-- track 3). The table cannot be rebuilt from Lua, so the script at least
-- SAYS it: one warning per duplicate RAW-NAME signature (V132: the raw
-- names, not the 4-char cell label, whose abbreviations collide), with
-- the channels.

H.test("L17: a clean project never warns about corruption", function()
  local m = fresh()
  m.connect()
  m.ticks(75)                        -- three readNames passes (every 25 ticks)
  for _, l in ipairs(m.logs) do
    H.eq(l:find("corruption", 1, true), nil, "no corruption warning: " .. l)
  end
end)

H.test("L17: duplicate labels log ONE warning, with the channels", function()
  local tracks = {}
  for i = 1, 16 do
    tracks[i] = M.track("Trk" .. string.char(64 + i), 0.5, 0x40E080)
  end
  -- v1.4.0: one coordinate space -- E16 channels 1 and 2 (bottom-left and its
  -- right neighbour) read API tracks 1 and 2 (1-based mock cfg index)
  tracks[1] = M.track("Dup", 0.5, 0x40E080)
  tracks[2] = M.track("Dup", 0.5, 0x40E080)
  local m = M.new{ tracks = tracks }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.ticks(25)
  local n = 0
  for _, l in ipairs(m.logs) do
    if l:find("corruption", 1, true) then
      n = n + 1
      H.eq(l:find("channels 1,2", 1, true) ~= nil, true, "the warning names both channels")
    end
  end
  H.eq(n, 1, "exactly one warning after the first readNames pass")
  m.ticks(50)                        -- two more passes, the signature is unchanged
  n = 0
  for _, l in ipairs(m.logs) do
    if l:find("corruption", 1, true) then n = n + 1 end
  end
  H.eq(n, 1, "still one: an unchanged signature stays silent")
  tracks[1] = M.track("Solo", 0.5, 0x40E080)   -- the corruption heals (project reload)
  local n0 = #m.logs                           -- only NEW logs count now: the first
  m.ticks(25)                                  -- warning stays in the history forever
  local newWarn = 0
  for i = n0 + 1, #m.logs do
    if m.logs[i]:find("corruption", 1, true) then newWarn = newWarn + 1 end
  end
  H.eq(newWarn, 0, "healed state adds no new warning")
end)

-- ------------------------------------------------------------------ bank B
-- v1.4.7: VOL B (page 14), PAN B (10) and SND B1-4 (1-4) are the submix/return/
-- output bank. The script resolves the bank-B slots ONCE (lazily, at the
-- first bank-B access) straight from masterTracks -- IDENTIFIED BY TYPE,
-- never by index: the v1.4.1 fixed layout (0..7 submixes, 8..11 returns,
-- 12..15 outputs) came from one probe and is PROJECT-DEPENDENT (the 09.12.
-- field finding: with 27 normal tracks the last two normal tracks sat
-- where the outputs were probed -- no fixed track count holds), so
-- only the type strings hold: returns = "Send",
-- outputs = "Output" (both field-probed), submixes = "Submix" (assumed,
-- IsTrackMaster as the pcall-guarded fallback). Normal tracks that spill
-- into the table match nothing and are skipped, whatever the track count.
-- One coordinate space (bottom-left = 0; the rings and encoder ids run
-- bottom-up on the stock launcher, the scene mirrors the display cells):
-- submixes sit on channels 1-8 (the bottom two rows), returns on 9-12
-- (third row), outputs on 13-16 (the top row).

local function bscenario()
  local tracks = {}
  for i = 1, 14 do tracks[i] = M.track("Trk" .. i, 0.5, 0x40E080) end
  local m = M.new{ tracks = tracks, ntracks = 14 }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  return m
end

H.test("bank B: submixes 1-8, returns 9-12, outputs 13-16", function()
  local m = bscenario()
  m.page(14)                       -- VOLUME B: the first bank-B access triggers the resolve
  local resolved = false
  for _, l in ipairs(m.logs) do
    if l:find("bank B: 8 submixes, 4 returns, 16 masters resolved", 1, true) then resolved = true end
  end
  H.eq(resolved, true, "the one-time resolve logged its result")
  m.pair(0, 12000)                -- channel 1 (bottom-left) = submix 1
  H.almost(m.masters[0].Volume.value, 12000 / 16383, "submix 1 volume")
  m.pair(8, 12000)                -- channel 9 (third row) = return 1
  H.almost(m.masters[8].Volume.value, 12000 / 16383, "return 1 volume")
  m.pair(12, 12000)               -- channel 13 (top-left) = output 1 (Out 1/2)
  H.almost(m.masters[12].Volume.value, 12000 / 16383, "output 1 volume")
  m.pair(15, 12000)               -- channel 16 (top row, 4th) = output 4 (Out 7/8)
  H.almost(m.masters[15].Volume.value, 12000 / 16383, "output 4 volume")
  H.almost(m.masters[27].Volume.value, 0.5, "Out 31/32: resolved but past the top row")
end)

H.test("bank B: submixes, returns AND the 4 outputs pan (PAN B, v1.4.4)", function()
  local m = bscenario()
  m.page(10)                       -- PAN B
  m.pair(12, 16000)               -- channel 13: output 1 -- it pans now (the v1.3.1 "masters have no pan" was an assumption, field request v1.4.4)
  H.eq(m.masters[12].nsetpan, 1, "output 1 SetPan called")
  H.almost(m.masters[12].lastpan, 16000 / 16383, "setter argument")
  H.almost(m.masters[12].Pan.value, 16000 / 16383, "property also written")
  m.pair(0, 16000)                -- channel 1: a submix -- it pans
  H.eq(m.masters[0].nsetpan, 1, "submix 1 SetPan called")
  m.pair(8, 12000)               -- channel 9: a return -- volume and pan, no sends
  H.eq(m.masters[8].nsetpan, 1, "return 1 SetPan called (sends are the only thing it lacks)")
end)

H.test("bank B: the sends reach the submixes (page 1 = SEND B1, v1.4.7)", function()
  local m = bscenario()
  m.page(1)
  m.pair(0, 12000)
  H.almost(m.masters[0]["Send1"].value, 12000 / 16383, "submix 1 send 1")
end)

H.test("bank B: returns and outputs have no sends, SND B keeps them dark", function()
  local m = bscenario()
  m.page(1)
  H.eq(m.masters[8]["Send1"], nil, "the mock models the return without sends")
  H.eq(m.namestr(8), "    ", "the return's label goes dark on SND B")
  local n = #m.out
  m.pair(8, 12000)               -- channel 9: a return -- no sends, nothing happens
  H.eq(#m.out, n, "a turn on a return's send channel sends nothing")
  H.eq(m.masters[8].nsetpan, nil, "no setter was touched")
  H.eq(m.namestr(12), "    ", "the output's label goes dark on SND B too")
  m.pair(12, 12000)              -- channel 13: an output -- no sends either
  H.eq(#m.out, n, "a turn on an output's send channel sends nothing")
  H.eq(m.masters[12].nsetpan, nil, "no setter was touched there either")
end)

H.test("bank B: the type scan survives spilled-in tracks (09.12. field case)", function()
  local tracks = {}
  for i = 1, 27 do tracks[i] = M.track("Track " .. i, 0.5, 0x40E080) end
  local masters = {}
  for i = 17, 27 do masters[#masters + 1] = tracks[i] end
  for i = 1, 8 do
    masters[#masters + 1] = M.track("Submix " .. i, 0.5, 0x40E080, "Submix")
  end
  for i = 1, 4 do
    masters[#masters + 1] = M.track("Return " .. i, 0.5, 0x40E080, "Send")
  end
  for i = 1, 16 do
    masters[#masters + 1] = M.track("Out " .. (2 * i - 1) .. "/" .. 2 * i, 0.5, 0x40E080, "Output")
  end
  -- the 27-track project: tracks 17..27 spill into the table, submix 1 sits
  -- at slot 11, Out 1/2 at 23 (Out 31/32 at 38) -- and NO GetCount, so the
  -- scan has to find its own end (the first hole past the last slot)
  local m = M.new{ tracks = tracks, ntracks = 27, masters = masters, nocount = true }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(14)                       -- VOLUME B: the first bank-B access triggers the resolve
  local resolved = false
  for _, l in ipairs(m.logs) do
    if l:find("bank B: 8 submixes, 4 returns, 16 masters resolved", 1, true) then resolved = true end
  end
  H.eq(resolved, true, "the type scan resolved 8/4/16 through the spill")
  m.pair(0, 12000)                -- channel 1: submix 1 lives at slot 11 here
  H.almost(m.masters[11].Volume.value, 12000 / 16383, "submix 1 volume")
  m.pair(12, 12000)               -- channel 13: Out 1/2 lives at slot 23 here
  H.almost(m.masters[23].Volume.value, 12000 / 16383, "output 1 volume")
  H.almost(m.masters[0].Volume.value, 0.5, "the spilled track 17 stays untouched")
end)

H.test("bank B: outputs that come after the submixes are found, and found again when they move", function()
  local m = M.new{}
  local late = {}
  for i = 12, 27 do late[i], m.masters[i] = m.masters[i], nil end   -- the project is still loading
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(14)
  m.ticks(300)
  for i = 12, 14 do m.masters[i] = late[i] end                      -- three of them
  m.ticks(250)
  for i = 15, 27 do m.masters[i] = late[i] end
  m.ticks(800)
  m.connect(); m.page(14)
  m.pair(12, 12000)
  H.almost(late[12].Volume.value, 12000 / 16383, "output 1 volume")
  m.pair(15, 11000)
  H.almost(late[15].Volume.value, 11000 / 16383, "output 4 volume")
  local old = {}                                                    -- another project: two tracks sit in front
  for i = 0, 27 do old[i] = m.masters[i]; m.masters[i] = nil end
  for i = 0, 1 do m.masters[i] = M.track("Track " .. i, 0.5, 0x40E080) end
  for i = 0, 27 do
    local o = old[i]
    m.masters[i + 2] = M.track(o.Name.value, 0.5, 0x40E080, i < 8 and "Submix" or i < 12 and "Send" or "Output")
    o.Name.value = ""
  end
  m.ticks(1000)
  m.connect(); m.page(14)
  m.pair(12, 9000)
  H.almost(m.masters[14].Volume.value, 9000 / 16383, "output 1 of the other project")
end)

H.test("bank B: unknown types fall back to IsTrackMaster", function()
  local masters = {}
  for i = 1, 8 do masters[i] = M.track("Submix " .. i, 0.5, 0x40E080, "Foo") end
  for i = 1, 4 do masters[8 + i] = M.track("Return " .. i, 0.5, 0x40E080, "Send") end
  for i = 1, 16 do
    masters[12 + i] = M.track("Out " .. (2 * i - 1) .. "/" .. 2 * i, 0.5, 0x40E080, "Output")
  end
  local m = M.new{ masters = masters }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(10)                       -- PAN B
  local resolved = false
  for _, l in ipairs(m.logs) do
    if l:find("bank B: 8 submixes, 4 returns, 16 masters resolved", 1, true) then resolved = true end
  end
  H.eq(resolved, true, "IsTrackMaster rescued the unknown submix type")
  m.pair(0, 16000)                -- channel 1 pans submix 1 even with type "Foo"
  H.eq(m.masters[0].nsetpan, 1, "submix 1 SetPan called")
end)

-- ------------------------------------------------- v1.4.5: the value-page press
-- Field request, 09.12.: a pan press snaps the pan to the center, a volume
-- press toggles the mute. The scene
-- sends CC 127 on the VOL and PAN pages now; the MPC decides by page: VOL A/B
-- = toggle the channel's mute (the cell prints MUTE), PAN A/B = pan to the
-- center. A muted cell replaces its 4-char name with "MUTE"; names[] keeps
-- the real one, so the L17 duplicate detector stays untouched.

H.test("a VOL-page press toggles the mute and the cell prints MUTE", function()
  local m = fresh()
  m.connect()
  local t = m.tracks[0]
  m.push(0)                       -- VOL A (the boot page), channel 1 (bottom-left)
  H.eq(t.nsetmute, 1, "SetMute called once")
  H.eq(t.Mute.value, true, "muted")
  H.eq(m.namestr(0), "MUTE", "the cell prints MUTE instead of the name")
  m.push(0)                       -- the second press unmutes: a one-way mute would leave no way back
  H.eq(t.nsetmute, 2, "SetMute called again")
  H.eq(t.Mute.value, false, "unmuted")
  H.eq(m.namestr(0), "TrkA", "the real name is back")
end)

H.test("a muted channel keeps printing MUTE across a page round trip", function()
  local m = fresh()
  m.connect()
  m.push(2)                       -- mute track 3
  H.eq(m.tracks[2].Mute.value, true, "muted")
  m.page(9)                      -- PAN A
  m.page(13)                      -- back to VOL A: the refresh re-reads the mute state
  H.eq(m.namestr(2), "MUTE", "the VOL label still knows the mute")
  m.tracks[2].Mute.value = false  -- an external unmute (the MPC's own UI)
  m.ticks(25)                     -- the twice-a-second name poll repaints
  H.eq(m.namestr(2), "TrkC", "an external unmute repaints the label")
end)

H.test("a PAN-page press centers the pan and snaps the ring", function()
  local m = fresh()
  m.connect()
  m.page(9)
  m.pair(1, 16383)                -- pan hard right first
  H.eq(m.tracks[1].nsetpan, 1, "the turn panned")
  m.push(1)                       -- the press on the PAN page
  H.eq(m.tracks[1].nsetpan, 2, "SetPan called again")
  H.almost(m.tracks[1].lastpan, 0.5, "centered")
  H.almost(m.tracks[1].Pan.value, 0.5, "property also written")
  H.eq(m.last(10, 1), 64, "the ring push: 8192 >> 7")
  H.eq(m.last(11, 1), 0, "8192 & 127")
end)

H.test("VOL B presses mute the submixes and the outputs", function()
  local m = bscenario()
  m.page(14)                       -- VOLUME B
  m.push(0)                       -- channel 1 = submix 1
  H.eq(m.masters[0].Mute.value, true, "submix 1 muted")
  H.eq(m.namestr(0), "MUTE", "the submix's cell prints MUTE on VOL B")
  m.push(12)                      -- channel 13 = output 1 (Out 1/2)
  H.eq(m.masters[12].Mute.value, true, "output 1 muted")
  H.eq(m.namestr(12), "MUTE", "the output's cell prints MUTE too (v1.4.4 pan, v1.4.5 mute)")
end)

H.test("presses on dark send channels, dark VOL channels and popups do nothing", function()
  local m = bscenario()
  m.page(1)                       -- SND B1 (page 1 since v1.4.7)
  local n = #m.out
  m.push(8)                       -- a return: sends dark, and no press action either
  H.eq(m.masters[8].nsetmute, nil, "a return has no sends: the SND B press dies at the slot (v1.4.8)")
  H.eq(#m.out, n, "nothing was sent")
  m.page(13)                      -- VOL A with 14 tracks: channels 15/16 are dark
  n = #m.out                       -- the page change pushed its state; count from here
  m.push(14)                      -- no slot behind the channel
  H.eq(#m.out, n, "a dark channel sends nothing")
  m.env.mpc.engineMode.CurrentPopup.value = "New Project"
  m.push(0)
  H.eq(m.tracks[0].nsetmute, nil, "no mute press while there may be no project")
  m.env.mpc.engineMode.CurrentPopup.value = "Tempo"
  m.push(0)
  H.ne(m.tracks[0].nsetmute, nil, "over another window it mutes")
  m.env.mpc.engineMode.CurrentPopup.value = nil
end)

-- ------------------------------------------------- v1.4.8: the SND-page press
-- Field request, 09.12.: a send press toggles between 0% and 100%; any
-- value above 0 goes to 0 first, and from 0 the press bounces to 100% and
-- back. Every value above 0 goes to 0; from 0 the
-- press goes to 100%; press again -> 0. NO memory of the old value: the pair
-- 0 <-> 100% IS the state, exactly the requested toggle. Dark channels (the
-- returns and outputs have no sends) stay inert.

H.test("an SND A press toggles the send between 0 and 100%", function()
  local m = fresh()
  m.connect()
  m.page(5)                       -- SND A1 (page 5 since v1.4.7)
  local t = m.tracks[0]
  m.pair(0, 8000)                 -- the turn first: track 1 send 1 to ~49%
  H.eq(t.nsetsend1, 1, "SetSend1 called by the turn")
  H.almost(t.lastsend1, 8000 / 16383, "the turn set the send")
  m.push(0)                       -- the press: >0 -> 0
  H.eq(t.nsetsend1, 2, "SetSend1 called by the press")
  H.almost(t.Send1.value, 0, "pressed to 0%")
  H.eq(m.last(10, 0), 0, "the ring snaps: 0 >> 7")
  H.eq(m.last(11, 0), 0, "0 & 127")
  m.push(0)                       -- from 0 -> 100%
  H.eq(t.nsetsend1, 3, "SetSend1 called again")
  H.almost(t.Send1.value, 1, "pressed to 100%")
  H.eq(m.last(10, 0), 127, "16383 >> 7")
  H.eq(m.last(11, 0), 127, "16383 & 127")
  m.push(0)                       -- and back to 0
  H.eq(t.nsetsend1, 4, "SetSend1 called a last time")
  H.almost(t.Send1.value, 0, "back to 0%")
end)

H.test("an SND B press toggles the submix sends, the dark rows stay inert", function()
  local m = bscenario()
  m.page(1)                       -- SND B1 (page 1 since v1.4.7)
  m.pair(0, 12000)                -- the turn first: submix 1's send 1 to ~73% (it boots at 0)
  H.eq(m.masters[0].nsetsend1, 1, "SetSend1 called by the turn")
  m.push(0)                       -- the press: >0 -> 0
  H.eq(m.masters[0].nsetsend1, 2, "SetSend1 called by the press")
  H.almost(m.masters[0].Send1.value, 0, ">0 -> 0%")
  m.push(0)                       -- from 0 -> 100%
  H.eq(m.masters[0].nsetsend1, 3, "SetSend1 called again")
  H.almost(m.masters[0].Send1.value, 1, "pressed to 100%")
  local n = #m.out
  m.push(12)                      -- the top row (outputs): sends dark on SND B
  H.eq(m.masters[12].nsetsend1, nil, "an output has no sends: the press dies at the slot")
  H.eq(#m.out, n, "nothing was sent for the dark channel")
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

H.test("positional colours: from the top row down, and a name with -1 belongs to the 1s", function()
  local names = { "Ratio4", "Offset4", "Level4", "FM Filtering-1", "Ratio3", "Offset3", "Level3", "FM Shaping-1", "Ratio2", "Offset2", "Level2", "Formant1", "Ratio1", "Offset1", "Level1", "PW1" }
  local function look(list, want, what)
    local specs = {}
    for i, n in pairs(list) do specs[i - 1] = { name = n, text = "50%" } end
    local m = qscenario(specs)
    for i in pairs(list) do H.triple(m.colour(i - 1), want(i - 1), what .. list[i]) end
  end
  local blue, yellow, red, green = { 0, 64, 127 }, { 127, 127, 0 }, { 127, 0, 0 }, { 0, 127, 64 }
  local rows = { [0] = green, red, yellow, blue }
  look(names, function(i) return i % 4 == 3 and blue or rows[i // 4] end, "")
  names[13] = nil                                          -- nothing at the top left
  look(names, function(i) return i % 4 == 3 and blue or rows[i // 4] end, "with a gap: ")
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

H.test("after a bound turn the catch text and the full value stream flush LONE, one per drip-free tick", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%", pos = 0.0,
            natext = function(q, o) q.ValueString.value = "52%" end },   -- a neutral text change: no boolean ring, no position move, nothing rides the flush ticks
  })
  m.turn(0, 2)                 -- a bound native detent: the engine moves the parameter
  m.turn(0, 2)                 -- lastTurn = 0, the title follows the turn
  local loneText, loneStream, loneName = 0, 0, 0
  for t = 1, 130 do            -- the poll catch, the pend flushes and the idle
                                -- sweeps all land inside this window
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
      loneName = loneName + 1       -- a LONE full NAME stream
    end
  end
  H.eq(loneText >= 1, true, "the turn's catch text push went out alone (the turn tick pushes nothing itself)")
  H.eq(loneStream >= 1, true, "the pended full value went out as a lone 13-CC stream")
  H.eq(m.fullvalue(0), "52%" .. string.rep(" ", 9), "the full value stream carries the device's own text")
  H.eq(m.textstr(0), "52  ", "the 4-char slot text shows the fresh value")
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


-- ----------------------------------------------- native Q-Link binding (v1.1.1)

H.test("the binding follows the page: 16 adds on Q entry, removes on exit and unload", function()
  local m = qscenario({ [0] = { name = "OSC 1 Shape", text = "50%" } })
  for ch = 0, 15 do
    H.eq(m.boundat(ch), M.QROT[ch + 1], "channel " .. ch .. " is bound to its own slot")
  end
  H.eq(m.bindcount("add"), 16, "one AddInfiniteCCToQLink per channel on Q-page entry")
  H.eq(m.bindcount("remove"), 0, "nothing removed yet")
  m.page(13)
  H.eq(m.bindcount("remove"), 16, "leaving the Q page unbinds all 16 channels")
  for ch = 0, 15 do H.eq(m.boundat(ch), nil, "channel " .. ch .. " is unbound") end
  m.page(16)
  m.ticks(1)
  H.eq(m.bindcount("add"), 32, "re-entering the Q page rebinds all 16")
  m.env.OXIE16.OnUnload()
  H.eq(m.bindcount("remove"), 32, "OnUnload never leaves a binding behind")
  for ch = 0, 15 do H.eq(m.boundat(ch), nil, "channel " .. ch .. " is unbound after unload") end
end)

H.test("v1.4.9: pages 11, 12 and 15 are Q pages: binding, entry sweep, no software writes", function()
  for _, p in ipairs({ 11, 12, 15 }) do
    local m = qscenario({ [0] = { name = "OSC 1 Shape", text = "50%" } })
    local swept = m.count(0, 0)      -- the page-16 entry sweep already pushed slot 1's label
    m.page(p)                        -- land on the new Q page (PROJECT 1/2, TRACK)
    H.eq(m.bindcount("remove"), 0, "page " .. p .. ": switching from 16 never unbinds")
    H.eq(m.bindcount("add"), 16, "page " .. p .. ": the binding stays bound, no duplicate adds")
    m.ticks(20)                      -- the entry sweep + the qsN re-push
    H.eq(m.count(0, 0) > swept, true, "page " .. p .. ": the landing re-swept the slot state")
    local q = m.qlink(M.QROT[1])
    m.pair(3, 8192 + 8)              -- the OLD software-turn encoding
    H.eq(q.twists, nil, "page " .. p .. ": a pair turn never reaches the software path")
    H.eq(q.setvs, nil, "page " .. p .. ": the software write path stays closed")
  end
end)

H.test("v1.5.0: entering a Q page sets the Q-Link mode of the MPC, value pages set none", function()
  local m = M.new{}
  local calls, mode = {}, 0              -- the MPC's own numbers: 0 Screen, 1 Project 1, 2 Project 2, 3 Track
  m.env.package = { loadlib = M.lib({ call = function(cmd, a, b)
    if cmd == 30 then return 1, mode, -1, 0, 0 end
    if cmd == 32 and a == 0 then mode = b; calls[#calls + 1] = b return 1, 0, 0, 0, 0 end
    return 0, 1, 0, 0, 0
  end }) }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(11)                             -- PROJECT 1, before the MPC was asked for the first time
  m.ticks(10)
  H.eq(table.concat(calls, " "), "1", "PROJECT 1, sent as soon as it is possible")
  local want = "1"
  for _, p in ipairs({ { 12, 2, "PROJECT 2" }, { 15, 3, "TRACK" }, { 16, 0, "the Q-LINK page = Screen" } }) do
    m.page(p[1]); m.ticks(3); want = want .. " " .. p[2]
    H.eq(table.concat(calls, " "), want, p[3])
  end
  m.page(13); m.ticks(3)                 -- VOL A: a value page
  H.eq(table.concat(calls, " "), want, "value pages send no mode")
  m.page(11); m.ticks(3)
  H.eq(table.concat(calls, " "), want .. " 1", "a Q page opened again sets its mode again, it may have been changed by hand")
end)

H.test("v1.5.0: a missing library or an unknown MPC OS never breaks the mixer", function()
  local m = M.new{}                     -- no package override: loadlib finds no .so
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(11)                            -- the mode stays manual; the script must not throw
  local hinted, err = false, false
  for _, l in ipairs(m.logs) do
    if l:find("mode sync: live-library.so is not installed", 1, true) then hinted = true end
    if l:find("ERROR: HandleMIDICC failed", 1, true) then err = true end
  end
  H.eq(hinted, true, "the missing library logged its hint")
  H.eq(err, false, "no callback error")
  H.eq(#m.out > 0, true, "the Q-page state push still ran")
  local f = M.new{}                     -- an MPC OS the library does not know
  f.env.package = { loadlib = M.lib({}) }
  f.loadscript(LUA_MPC)
  f.onload()
  f.connect()
  f.page(12)
  f.ticks(20)
  local failed = false
  for _, l in ipairs(f.logs) do
    if l:find("the library does not know this MPC OS", 1, true) then failed = true end
    if l:find("ERROR: HandleMIDICC failed", 1, true) then err = true end
  end
  H.eq(failed, true, "the unknown MPC OS logged its hint")
  H.eq(err, false, "no callback error here either")
end)

H.test("a failed mapping call rolls the whole binding back and stays unbound", function()
  local m = M.new{ qlinks = {} }
  m.bindfail[7] = true          -- the 8th AddInfiniteCCToQLink fails
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(16)
  m.ticks(1)
  H.eq(m.bindcount("add"), 16, "all 16 adds were attempted")
  H.eq(m.bindcount("remove"), 16, "the rollback removed everything again")
  for ch = 0, 15 do H.eq(m.boundat(ch), nil, "no half-bound state survives") end
  local rolled = false
  for _, l in ipairs(m.logs) do
    if l:find("rolling back", 1, true) then rolled = true end
  end
  H.eq(rolled, true, "the rollback logged its hint")
  m.page(13)
  H.eq(m.bindcount("remove"), 16, "leaving the page does not unbind what never bound")
end)

H.test("a bound turn never calls Touch/Twist/SetValue/SetPosition, the ring and title follow", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%", pos = 64,
            natext = function(q, o) q.ValueString.value = "52%" end },
  })
  local q = m.qlink(M.QROT[1])
  local rings = m.count(11, 0)   -- ring-value CC pairs already on the wire
  m.turn(0, 2)                  -- the MPC engine applies it natively
  m.turn(0, 2)
  H.eq(q.ntouch, nil, "no Touch on a bound turn")
  H.eq(q.twists, nil, "no Twist on a bound turn")
  H.eq(q.setps, nil, "no SetPosition on a bound turn")
  H.eq(q.setvs, nil, "no SetValue on a bound turn")
  H.eq(q.GetPosition(), 68, "the native application moved the device position")
  m.ticks(12)                   -- pollQ: the text change pends, the tick flush lands it
  H.eq(m.fullvalue(0), "52%" .. string.rep(" ", 9), "the device's own new text reached the full value stream")
  H.eq(m.count(11, 0) > rings, true, "the ring value was refreshed from the native position")
end)

H.test("a turn on a channel that failed to bind is only metered, never applied in software", function()
  local m = M.new{ qlinks = {} }
  m.bindfail[7] = true          -- channel 7 stays unbound after the rollback
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(16)
  m.ticks(1)
  local q = m.qlinks[M.QROT[8]] -- the slot channel 7 would drive
  q.ValueString.value = "Saw "   -- assigned, so a software turn would write it
  local n = #m.out
  m.cc(7, 11, 5)                -- the E16 still sends its delta
  H.eq(#m.out, n, "an unbound channel's turn sends nothing")
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
end)

H.test("the rotation meter sums the decoded deltas and flushes after 50 quiet ticks", function()
  local m = qscenario({ [0] = { name = "OSC 1 Shape", text = "50%" } })
  m.turn(0, 63)                  -- the qd clamp chunk: at most 63 per CC
  m.turn(0, 2)
  m.turn(0, -63)                -- ccw: one chunk of -63 (byte 65)
  m.ticks(51)                   -- the meter flushes once the turning stops
  local seen = false
  for _, l in ipairs(m.logs) do
    if l:find("encoder 1 sweep: +2 units of 128", 1, true) then seen = true end
  end
  H.eq(seen, true, "the meter logged the exact net sweep")
  m.turn(0, -63)
  m.turn(0, -1)                 -- byte 127
  m.ticks(51)
  local ccw = false
  for _, l in ipairs(m.logs) do
    if l:find("encoder 1 sweep: -64 units of 128", 1, true) then ccw = true end
  end
  H.eq(ccw, true, "ccw deltas decode as negative units")
end)

H.test("without the qlinks API the Q page stays alive and turns are only metered", function()
  local phys = { [M.QROT[1]] = M.qlink{ name = "OSC 1 Shape", text = "50%" } }
  local m = M.new{ qlinks = phys, noqlinks = true }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()
  m.page(16)
  m.ticks(16)
  local warned = false
  for _, l in ipairs(m.logs) do
    if l:find("native Q-Link binding unavailable", 1, true) then warned = true end
  end
  H.eq(warned, true, "the missing API logged its hint")
  local n = #m.out
  m.cc(0, 11, 5)
  H.eq(#m.out, n, "a turn without any binding sends nothing")
end)

H.test("a 14-bit pair on the Q page never writes: both halves are consumed by the binding", function()
  local m = qscenario({ [0] = { name = "OSC 1 Shape", text = "50%" } })
  local q = m.qlink(M.QROT[1])
  local n = #m.out
  m.pair(3, 8192 + 8)           -- the OLD software-turn encoding: dead on the Q page
  H.eq(#m.out, n, "a pair turn sends nothing")
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
  H.eq(q.setvs, nil, "no SetValue: the 14-bit path must not fire on the Q page")
end)

H.test("track meter maps instances lazily by unique Cmd10 name and follows track moves without bypass", function()
  local m = M.new{}
  local trackName = "LushBassGit"
  m.tracks[3].Name.value = trackName
  local mappedSlot, cmdCalls, bypassCalls, blocks = -1, 0, 0, 0
  m.env.mpc.tracks.SetInsertEnabled = function() bypassCalls = bypassCalls + 1 error("insert bypass must never run") end
  local function nameHashes(name)
    local a, b = 2166136261, 5381
    for i = 1, #name do
      local c = string.byte(name, i)
      a = ((a ~ c) * 16777619) & 0xffffffff
      b = (b * 33 + c) & 0xffffffff
    end
    return a, b
  end
  local function readRegistry()
    blocks = blocks + 1
    local values = { 0x4F584D31, 1, 701, blocks, 750000, mappedSlot, 0 }
    for _ = 1, 15 do
      for _, value in ipairs({ 0, 0, 0, -1, 0 }) do values[#values + 1] = value end
    end
    return table.unpack(values, 1, 82)
  end
  local function assign(id, slot)
    if id ~= 701 then return 0, id, slot end
    mappedSlot = slot
    return 1, id, slot
  end
  local function nameMap(_, page)
    cmdCalls = cmdCalls + 1
    local h1, h2 = nameHashes(trackName)
    if page == 0 and cmdCalls <= 2 then return -1, 0, 0, 0, 0 end -- background scan still running
    if page == 0 then return 1, 701, h1, h2, 1 end
    return 1, 0, 0, 0, 0
  end
  local oldLoadlib = package.loadlib
  local ok, err = pcall(function()
    package.loadlib = function(_, symbol)
      if symbol == "oxie16_meter_read" then return readRegistry end
      if symbol == "oxie16_meter_assign" then return assign end
      if symbol == "oxie16_meter_vst" then return nameMap end
      return nil, "mock export unavailable"
    end
    m.loadscript(LUA_MPC)
    m.onload()
    m.ticks(80) -- library load, scan start and two polls
    H.eq(mappedSlot, 3, "track name maps to zero-based normal-track slot 3")
    H.eq(cmdCalls, 3, "polled until the background scan delivered, then stopped")
    m.ticks(100)
    H.eq(cmdCalls, 3, "mapped idle state does not rescan the host")
    m.tracks[3].Name.value = "Moved away"
    m.tracks[7].Name.value = trackName
    m.ticks(25) -- track-list signature changed; refresh and move the ID mapping
    H.eq(mappedSlot, 7, "the instance follows its renamed/reordered track")
    H.eq(cmdCalls, 4, "one lazy refresh after the track-list change")
    H.eq(bypassCalls, 0, "name mapping never toggles insert bypass")
  end)
  package.loadlib = oldLoadlib
  if not ok then error(err) end
end)

H.run()
