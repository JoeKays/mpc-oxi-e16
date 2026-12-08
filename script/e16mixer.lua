-- E16 Mixer v2 for the e16-launcher custom firmware: the OXI E16 as a
-- 16-track mixer surface for the Akai MPC Live III (OXIE16.lua adapted to
-- protocol v2, channel messages both ways, since the launcher has neither
-- midi.sendSysex nor controller.onSysex).
--
-- Pages, bottom-up like the encoder ids (page N sits at Shift+push encoder N,
-- the launcher enumerates the rows from the BOTTOM: pages 13-16 are the bottom
-- row, 9-12 the row above): P.13 volume, P.14 pan, P.15 FREE (unused), P.16
-- the MPC's 16 Q-Links, P.9-P.12 sends 1-4. Pages 1-8 (the top two rows) are
-- placeholder pages ("-", kept dark) so VOL/PAN/QLNK sit at the physical
-- bottom-left where the hand expects them. One turn (360 degrees, 36 steps)
-- = full range; push and hold + turn = fine (1/8).
-- The ring is an arc of the value, the label shows the track name and the
-- value for a second after a turn; overload flashes the ring red.
-- Value 0 is its own picture: 1 LED each side of the bottom seam at the full
-- arc colour (form-only distinction from the arcs); PAN is bipolar with the
-- zero point at the TOP seam, like a pan knob: centre = first left and
-- right of the seam, panned arcs grow from the seam down the panned side.
--
-- Protocol v3 (CC only, both ways; the launcher has neither SysEx in for
-- scripts nor midi.sendSysex, and MPC scripts get no pitch bend at all):
--   per channel k (0..15) = encoder k+1, on the current page:
--     CC 10 = value hi (value >> 7), CC 11 = value lo (value & 127),
--     applied when CC 11 arrives (lo is sent last); on the Q page (16) the value
--     is the QDELTA turn in 1/8 steps, offset 8192
--     CC 0..3 = name chars 1..4 (value pages: track name, Q page: Q-Link
--     target name), 0..127
--     CC 12..14 = track colour RGB (each channel >> 1)
--     CC 5..8 = Q page value text chars 1..4 (trailing spaces trim empty)
--   on channel 15 additionally:
--     CC 96,97,98 = flash bit bytes m0 m1 m2 (bit j of mk = ring m*7+j+1)
--     CC 99 = page (0..15), CC 100 = heartbeat
--   E16 -> MPC sends CC 10/11 value pairs on every turn (one per changed
--   encoder per tick), CC 99 on page change and CC 100 once a second.
--@scene title="OXIE16 Mixer" pages="-,-,-,-,-,-,-,-,SND1,SND2,SND3,SND4,VOL,PAN,FREE,QLNK" pad_pages=16
--@assign id=1  abbr="1" name="Enc 1" l=0 h=127 manual=true g=1
--@assign id=2  abbr="2" name="Enc 2" l=0 h=127 manual=true g=2
--@assign id=3  abbr="3" name="Enc 3" l=0 h=127 manual=true g=3
--@assign id=4  abbr="4" name="Enc 4" l=0 h=127 manual=true g=4
--@assign id=5  abbr="5" name="Enc 5" l=0 h=127 manual=true g=5
--@assign id=6  abbr="6" name="Enc 6" l=0 h=127 manual=true g=6
--@assign id=7  abbr="7" name="Enc 7" l=0 h=127 manual=true g=7
--@assign id=8  abbr="8" name="Enc 8" l=0 h=127 manual=true g=8
--@assign id=9  abbr="9" name="Enc 9" l=0 h=127 manual=true g=9
--@assign id=10  abbr="10" name="Enc 10" l=0 h=127 manual=true g=10
--@assign id=11  abbr="11" name="Enc 11" l=0 h=127 manual=true g=11
--@assign id=12  abbr="12" name="Enc 12" l=0 h=127 manual=true g=12
--@assign id=13  abbr="13" name="Enc 13" l=0 h=127 manual=true g=13
--@assign id=14  abbr="14" name="Enc 14" l=0 h=127 manual=true g=14
--@assign id=15  abbr="15" name="Enc 15" l=0 h=127 manual=true g=15
--@assign id=16  abbr="16" name="Enc 16" l=0 h=127 manual=true g=16
--@assign id=17 abbr="1" name="Push 1" p=true g=1
--@assign id=18 abbr="2" name="Push 2" p=true g=2
--@assign id=19 abbr="3" name="Push 3" p=true g=3
--@assign id=20 abbr="4" name="Push 4" p=true g=4
--@assign id=21 abbr="5" name="Push 5" p=true g=5
--@assign id=22 abbr="6" name="Push 6" p=true g=6
--@assign id=23 abbr="7" name="Push 7" p=true g=7
--@assign id=24 abbr="8" name="Push 8" p=true g=8
--@assign id=25 abbr="9" name="Push 9" p=true g=9
--@assign id=26 abbr="10" name="Push 10" p=true g=10
--@assign id=27 abbr="11" name="Push 11" p=true g=11
--@assign id=28 abbr="12" name="Push 12" p=true g=12
--@assign id=29 abbr="13" name="Push 13" p=true g=13
--@assign id=30 abbr="14" name="Push 14" p=true g=14
--@assign id=31 abbr="15" name="Push 15" p=true g=15
--@assign id=32 abbr="16" name="Push 16" p=true g=16

local N, FULL, NP = 16, 16383, 16
local P_SND, P_VOL, P_PAN, FREE, QPAGE = 9, 13, 14, 15, 16 -- bottom row: VOL/PAN/FREE/QLNK, above: SND1-4
local function dead(p) return p < P_SND or p == FREE end   -- the 8 placeholder pages and FREE stay dark
local GAIN = 455           -- value units per encoder step: 36 steps (one turn, 360 degrees) = full range
local FINE = 8             -- push and hold + turn: GAIN / FINE
local OWN = 15             -- ticks (20 ms) a turned encoder ignores the MPC
local SHOW = 50            -- ticks the dB text replaces the track name after a turn
local RED = 60
local QCOL = { { 0, 255, 255 }, { 0, 255, 0 }, { 255, 255, 0 }, { 255, 0, 255 } }  -- Q-page FALLBACK by row until the MPC's thematic colour arrives
local DEFCOL = { 0, 255, 51 }       -- RGB when the MPC has not sent one yet
local PNAME = { "-","-","-","-","-","-","-","-","SEND 1","SEND 2","SEND 3","SEND 4","VOLUME","PAN","-","Q-LINK" }
local v = {}
for p = 1, NP do v[p] = {}; for i = 1, N do v[p][i] = 0 end end
local nm, col, own, show, flash, held, dirty = {}, {}, {}, {}, {}, {}, {}
local qcol = {}               -- per encoder: the MPC's THEMATIC Q-page colour (grouped by name word)
local qn, qt, qd, qf, qpt = {}, {}, {}, {}, {} -- Q page: target names, value text, turns waiting to be sent (whole units), the 1/36-unit accumulator, turned-while-held
for i = 1, N do
  nm[i], own[i], show[i], flash[i], held[i], dirty[i] = "", 0, 0, 0, false, false
  col[i] = { DEFCOL[1], DEFCOL[2], DEFCOL[3] }
  qn[i], qt[i], qd[i], qf[i] = "", "", 0, 0
end
local pg, tk, alive, title, shown = 13, 0, 0, nil, nil
local namefull, nfi, nfx, lastq = {}, nil, "", nil   -- full Q-Link names (CC 101..113), the last turned encoder
local valfull, vfi, vfx = {}, nil, ""                -- full Q-Link value texts (CC 81..93; NOT 114..126: the
                                                    -- chain-mode range CC 120..127 never reaches the script)
local valfullExp = {}                               -- V118: tick when a held valfull turns stale (anti-flutter)

local function text(p, x)                       -- label text for value x on page p, at most 4 characters
  if p == P_VOL then                             -- MPC fader law: dB = 40 log10(gain) + 6
    if x <= 0 then return "-inf" end
    local t = math.floor((40 * math.log(x / FULL, 10) + 6) * 10 + 0.5)
    local a = t < 0 and -t or t
    local s = t < 0 and "-" or "+"
    if a >= 100 then return s .. a // 10 end
    return s .. a // 10 .. "." .. a % 10
  elseif p == P_PAN then
    local d = math.floor((x - 8191.5) / 8191.5 * 50 + 0.5)
    if d == 0 then return "C" end
    return d < 0 and "L" .. -d or "R" .. d
  end
  return (x * 100 // FULL) .. "%"
end

-- The launcher's built-in palette for leds.updateByIndex is provisional, so
-- with ring.* available the script draws the rings itself in per-LED RGB:
-- the MPC sends each track's colour directly as CC 12..14 (channels >> 1,
-- CCs are 7-bit), no palette mapping anywhere. Without ring.* it falls back
-- to leds.updateByIndex (and the launcher's palette).
local HAS_RING = launcher ~= nil and launcher.has("ring")

local DIM = 1                                         -- master brightness of these rings, 1..10 (10 = full)
-- the zero/centre marker in tenths of an arc LED -- now 10/10: the marker is
-- drawn in the EXACT arc colour and is distinguished by FORM alone (2 LEDs
-- symmetric around the seam instead of an arc shape). The marker saga, all
-- four field findings of 08.12.: linear at 5/10 washed orange (255,128,0) out
-- to (12,6,0) and the mark read RED (the eye loses hue at low luminance); a
-- gamma-2 curve fixed that but TANGERINE read YELLOW (curves bend the R:G
-- RATIO, 1.8:1 became 1.3:1) and outshone dark colours' small arcs; linear
-- at 8/10 kept the ratios but STILL shifted tone on the device: the bright
-- orange read YELLOWER in its arc, the dark one REDDER -- at DIM = 1 the arc
-- values are so small (max channel 25) that the eye shifts perceived hue
-- with every luminance step, so ANY brightness gap between marker and arc
-- changes the tone. Conclusion: no gap at all, identical colour, form-only
-- distinction -- the one option that cannot shift hue
local ZDIM = 10
local function dim(c) return c * DIM // 10 end        -- scale an RGB channel down before ring.set
local function mdim(c) return c * DIM * ZDIM // 100 end -- the marker level (ZDIM 10 = the arc level: hue-identical)

local function paintRing(i)                        -- per-LED RGB, the MPC's own track colour
  if pg == QPAGE and qn[i]:match("%S") == nil and qt[i] == "" then
    for led = 1, 16 do ring.set(i, led, 0, 0, 0) end   -- an unassigned Q-Link stays completely dark
    ring.show()
    return
  end
  local f = flash[i] > 0
  local r, g, b
  if f then
    r, g, b = 255, 0, 0
  elseif pg == QPAGE then
    r, g, b = table.unpack(qcol[i] or QCOL[(i - 1) // 4 + 1])
  else
    r, g, b = table.unpack(col[i])
  end
  local x = f and FULL or v[pg][i]
  local a, z = 1, (x * 16 + 8191) // FULL           -- lit LED window, from the stock formula
  local mk = false                                  -- the zero/centre marker: arc colour, distinguished by form (2 seam LEDs)
  if f then
    a, z = 1, 16                                  -- overload: the whole ring flashes
  elseif pg == P_PAN then
    -- PAN is bipolar: the zero point is the TOP seam (LEDs 8|9), like a pan knob.
    -- The CENTRE MARK follows the label's own rounding (d == 0 is "C"): the
    -- label rounds a whole +-81.9-unit band to C, so the ring must show the
    -- centre mark for exactly that band too -- an 8150 showed "C" while the
    -- ring drew a 1-LED arc (field finding, 08.12.: "C but the zero mark
    -- missing"). Outside the band the arc grows from the seam as before
    local d = math.floor((x - 8191.5) / 8191.5 * 50 + 0.5)
    if d == 0 then
      a, z, mk = 8, 9, true                       -- the label's "C": the first left and right of the seam
    else
      local n = math.max(1, math.ceil(math.abs(x - 8191.5) / 8191.5 * 8))
      if x < 8191.5 then a, z = 9 - n, 8           -- left: the arc grows from the seam down the left
      else a, z = 9, 8 + n end                     -- right: the arc grows from the seam down the right
    end
  elseif x <= 0 then
    if dead(pg) then a, z = 1, 0                    -- an unused page stays dark
    else a, z, mk = 0, 1, true end                 -- ZERO: 1 LED each side of the bottom seam, in colour
  elseif z < 1 then
    z = 1                                         -- dead zone above 0: at least the first LED
  end
  for led = 1, 16 do
    if led >= a and led <= z or led >= a + 16 and led <= z + 16 then
      if mk then ring.set(i, led, mdim(r), mdim(g), mdim(b))
      else ring.set(i, led, dim(r), dim(g), dim(b)) end
    else
      ring.set(i, led, 0, 0, 0)
    end
  end
  ring.show()
end

local function draw(i)
  if HAS_RING then paintRing(i) else
    local f = flash[i] > 0
    local c = pg == QPAGE and (qcol[i] or QCOL[(i - 1) // 4 + 1]) or col[i]
    -- fallback: only a colour index here, quantised to the launcher's provisional palette
    leds.updateByIndex(i, f and FULL or v[pg][i], f and RED or ((c[1] >> 5) << 4 | (c[2] >> 5) << 2 | (c[3] >> 6)))
  end
  local l
  if show[i] > 0 then
    l = pg == QPAGE and qt[i] ~= "" and qt[i] or text(pg, v[pg][i])
  else
    l = pg == QPAGE and qn[i] or nm[i]
  end
  slots.update(i, l)
end
local function drawAll()
  for i = 1, N do draw(i) end
  if HAS_RING then ring.show() end
end

local function showErr(err)                         -- the error text on the labels, 4 chars per slot
  err = string.sub(tostring(err), 1, 64)
  for i = 1, N do
    local s = string.sub(err, (i - 1) * 4 + 1, i * 4)
    if s ~= "" then slots.update(i, s) end
  end
  page.setTitle("ERR")
  shown = nil         -- the next %5 tick repaints the real title: the ERR paint
                      -- bypasses shown, an unchanged s would freeze the row at ERR
end

local function sendVal(ch, x)                  -- 14-bit value as a CC pair (MPC scripts get no pitch bend)
  midi.sendCC(0, ch, 10, x >> 7)
  midi.sendCC(0, ch, 11, x & 127)
end
local function sendCC(ch, cc, val)             -- out 0, channel, controller, value
  midi.sendCC(0, ch, cc, val)
end
local function setTitleSafe(s)                 -- never let a long title crash upd
  -- the V118 launcher CLIPS at 24 chars instead of throwing; the pcall is
  -- the guard for an UNPATCHED launcher (it throws at 16+, the buffer is
  -- g_title[16] there) -- a throw every upd tick would freeze the row
  local ok = pcall(page.setTitle, s)
  if not ok and tk % 100 == 0 then print("title too long: " .. s) end
  return ok
end

-- ---------- protocol v2 in: pitch bend + CC (no SysEx in on the launcher) ----------

local flashbits = { 0, 0, 0 }

local function applyFlash()
  local m = flashbits[1] | flashbits[2] << 7 | flashbits[3] << 14
  for i = 1, N do if m >> (i - 1) & 1 == 1 then flash[i] = 30 end end
  drawAll()
end

local function putChar(s, k, c)                -- set the k-th char of a 4-char name
  c = c == 0 and 32 or c
  if #s < k then s = s .. string.rep(" ", k - #s) end
  return string.sub(s, 1, k - 1) .. string.char(c) .. string.sub(s, k + 1)
end

local hi, rxcount = {}, 0                 -- value hi halves; received-CC counter (diagnostics, in the title)

local function handleCC(ch, ccnum, val)              -- one CC from the MPC, both callbacks route here
  rxcount = rxcount + 1
  alive = 0
  local d1, d2 = ccnum, val
  -- the full value text stream lives BELOW the control range (CC 81..93):
  -- not CC 114..126 -- CC 120..127 are MIDI channel-mode messages, the chain
  -- swallows them before the script sees them, so the terminator CC 126 never
  -- arrived and valfull was never set (the title always fell back to the
  -- 4-char cut). Its own guard, BEFORE the d1 >= 96 block, because 81..93 < 96
  if ch == 15 and d1 >= 81 and d1 <= 93 then
    if d1 == 81 then
      vfi, vfx = (d2 or 0) & 15, ""
    elseif vfi ~= nil then
      local vb = d2 or 32
      if vb == 95 then vb = 45 end                   -- the MPC escapes '-' as '_' (value 45 never survives
                                                     -- ch15); a genuine '_' in a value shows as '-'
      vfx = vfx .. string.char(math.max(32, math.min(126, vb)))
      if d1 == 93 then
        valfull[vfi + 1] = vfx:gsub("%s+$", "")
        valfullExp[vfi + 1] = nil                    -- V118: the stream landed, the held text is confirmed
        vfi = nil
      end
    end
    return
  end
  if ch == 15 and d1 >= 96 then
    -- channel 15 is both encoder 16 and the control channel: CC 96..98 are
    -- the flash bits, CC 99 the page, CC 100 the heartbeat (ignored here),
    -- CC 101..113 the full name of the Q-Link just turned
    if d1 <= 98 then
      flashbits[d1 - 95] = d2 or 0
      if d1 == 98 then applyFlash() end
    elseif d1 == 99 and (d2 or 0) < NP then
      if (d2 + 1) ~= pg then pg = d2 + 1; for i = 1, N do flash[i], show[i] = 0, 0 end; drawAll(); shown = nil end
    elseif d1 == 101 then
      nfi, nfx = (d2 or 0) & 15, ""
    elseif d1 >= 102 and d1 <= 113 and nfi ~= nil then
      nfx = nfx .. string.char(math.max(32, math.min(126, d2 or 32)))
      if d1 == 113 then
        namefull[nfi + 1] = nfx:gsub("%s+$", "")
        nfi = nil
      end
    end
    return
  end
  if ch < N then                                          -- track ch+1: value, name, colour, Q page value text
    if d1 == 10 then
      hi[ch + 1] = d2 or 0
    elseif d1 == 11 then
      local i = ch + 1
      -- on the Q page the MPC is the master: its ring values are always the
      -- (possibly lagging) truth, never an echo of the E16's own sends, so
      -- there is no reason for the OWN echo window -- it only froze the ring
      -- during a turn. Its pushes keep the ring at the parameter's own scale,
      -- which a local ramp cannot know. Pages 1-2 keep the window: there the
      -- MPC echoes the mixer read-back.
      local isb = pg == QPAGE
      if own[i] == 0 or isb then
        v[pg][i] = (hi[i] or 0) << 7 | d2
        if not dead(pg) then draw(i) end
      end
    elseif d1 <= 3 then
      if pg == QPAGE then
        local t = putChar(qn[ch + 1], d1 + 1, d2 or 0)
        if t ~= qn[ch + 1] then
          qn[ch + 1] = t
          -- the 4-char label is ALWAYS the fresher source (the full name
          -- rides on turns and sweeps only): drop the stale full name, the
          -- title then falls back to the fresh label instead of showing an
          -- old parameter after a bank change (mirror of the qt/valfull
          -- mechanism below). The MPC's sweep-end name pend re-pushes the
          -- full one as a LONE drip-free stream (the old alternation refill
          -- rode a dropped drip tick)
          namefull[ch + 1] = nil
          -- an all-space label means the slot is NOT assigned on this bank:
          -- no value-text push will ever come for it (the MPC only sends
          -- what it has), so its cached text is stale from the old bank.
          -- Drop it: an unassigned Q-Link stays completely dark, no zero
          -- mark in a made-up colour
          if not t:match("%S") then qt[ch + 1] = ""; valfull[ch + 1] = nil; valfullExp[ch + 1] = nil end
        end
      else nm[ch + 1] = putChar(nm[ch + 1], d1 + 1, d2 or 0) end
      if not dead(pg) then draw(ch + 1) end
    elseif d1 == 12 or d1 == 13 or d1 == 14 then
      -- RGB channel >> 1 on the wire, restored here. On the Q page the colour
      -- is the MPC's THEMATIC one (grouped by name word), stored separately
      -- so the track colours of the volume/mixer pages stay untouched
      local ci = ch + 1
      if pg == QPAGE then
        if not qcol[ci] then qcol[ci] = { 0, 0, 0 } end
        qcol[ci][d1 - 11] = (d2 or 0) << 1
      else
        col[ci][d1 - 11] = (d2 or 0) << 1
      end
      if not dead(pg) then draw(ci) end
    elseif d1 >= 5 and d1 <= 8 and pg == QPAGE then
      -- a re-pushed identical text must not flash the slot: only a text that
      -- really changed may start the value display window
      local t = putChar(qt[ch + 1], d1 - 4, d2 or 0):gsub("%s+$", "")
      if t ~= qt[ch + 1] then
        show[ch + 1] = SHOW
        -- the 4-char text is ALWAYS the fresher source (the MPC rate-limits
        -- the full one to 10 ticks) -- but DO NOT drop the full text on the
        -- spot (V118): the left-aligned title bar makes the 20-60 ms Cut
        -- flash on every single detent plainly visible (the title flickered
        -- between "Submix 1" and "Sub1" with every turn). HOLD the last full
        -- text as PROVISIONAL: the turn's own stream (sendFullValue rides
        -- every applyQ detent on the MPC side) lands within a few ticks and
        -- confirms it. If the stream never comes (lost stream, bank change)
        -- the 40-tick expiry (800 ms) demotes it to stale and the fresh cut
        -- takes over -- the old guard's job, just delayed
        valfullExp[ch + 1] = tk + 40
      end
      qt[ch + 1] = t
      draw(ch + 1)
    end
  end
end

function midi.onMessage(port, status, d1, d2)       -- launcher extension: any status byte
  local ok, err = pcall(function()
    local kind = status & 0xF0
    if kind == 0xB0 then handleCC(status & 0x0F, d1, d2) end
  end)
  if not ok then print("rx error: " .. tostring(err)); showErr("rx " .. tostring(err)) end
end

function midi.onCC(port, ch, ccnum, val)            -- OXI API 1.3.0 form, in case onMessage is absent
  local ok, err = pcall(handleCC, ch, ccnum, val)
  if not ok then print("rx error: " .. tostring(err)); showErr("rx " .. tostring(err)) end
end

-- ---------- controls ----------

function controller.onEncoderTurn(e)
  local i, d = e.id, e.increment
  if d == 0 or i < 1 or i > N then return end
  -- e.page validation: if the launcher ever reports anything unexpected here
  -- (nil, out of range), keep the page we know from onPageChange instead of
  -- crashing.
  local ep = e.page
  if type(ep) == "number" and ep >= 1 and ep <= NP then pg = ep end
  if dead(pg) then return end                     -- a placeholder page or FREE: do nothing
  if pg == QPAGE then                                -- Q-Links (Q page): one rotation = the whole 128-unit range
    lastq = i
    if held[i] then qpt[i] = true end                 -- this push was a fine turn, not a toggle
    if held[i] then
      qd[i] = qd[i] + d                              -- fine turn: 1 unit per detent, the finest resolution
    else
      -- one rotation = 36 detents (launcher-documented, field-confirmed) = 128 units,
      -- so each detent is 128/36 units. qf counts in 1/36 units and hands the whole
      -- units to qd, so the fractional remainder is never lost and a full rotation
      -- sweeps exactly 128 units even though 128/36 is not an integer
      qf[i] = qf[i] + d * 128
      local whole = qf[i] // 36
      if whole ~= 0 then qd[i] = qd[i] + whole; qf[i] = qf[i] - whole * 36 end
    end
    -- no local ring ramp: the E16 cannot know the parameter's positions per
    -- detent (TC strength moves ~2.8 positions per detent, not 1), so the ramp
    -- would run at the wrong scale and the MPC's settled push would snap it.
    -- The MPC pushes the lagged truth every 100 ms while the knob turns; the
    -- ring follows at the right scale.
    own[i], show[i], dirty[i] = OWN, SHOW, true    -- keep qt: the last real value text beats a wrong "%" fallback
    draw(i)
    return
  end
  local x = v[pg][i] + d * (held[i] and GAIN // FINE or GAIN)
  v[pg][i] = x < 0 and 0 or x > FULL and FULL or x
  own[i], show[i], dirty[i] = OWN, SHOW, true
  draw(i)
end

function controller.onEncoderPress(e)
  if e.id > 16 and e.id <= 32 then
    held[e.id - 16] = true
    if pg == QPAGE then qpt[e.id - 16] = false end  -- a push on the Q page: toggle, unless a turn follows
  end
end
function controller.onEncoderRelease(e)
  if e.id > 16 and e.id <= 32 then
    local i = e.id - 16
    held[i] = false
    if pg == QPAGE and not qpt[i] then sendCC(15, 127, i - 1) end   -- CC 127: push = toggle a boolean
  end
end

-- ---------- main loop ----------

local function upd()
  if title then setTitleSafe(title); title = nil end
  tk, alive = tk + 1, alive + 1
  for i = 1, N do
    if own[i] > 0 then own[i] = own[i] - 1 end
    if show[i] > 0 then show[i] = show[i] - 1; if show[i] == 0 then draw(i) end end
    if flash[i] > 0 then flash[i] = flash[i] - 1; if flash[i] == 0 then draw(i) end end
    if dirty[i] then                           -- one message per encoder per tick, however fast they turn
      dirty[i] = false
      if pg == QPAGE then
        -- the native MPC infinite-CC decoder reads the lo byte as a signed delta
        -- (1..63 cw, 65..127 ccw, 64 neutral): send the accumulated turn in chunks
        -- of at most 63, the remainder goes out on the next tick (field-proven
        -- 08.12.; without the clamp a fast spin wraps the byte and reverses)
        local d = qd[i]
        if d > 63 then d = 63 elseif d < -63 then d = -63 end
        qd[i] = qd[i] - d
        if qd[i] ~= 0 then dirty[i] = true end
        if d ~= 0 then sendVal(i - 1, 8192 + d) end
      else
        sendVal(i - 1, v[pg][i])
      end
    end
  end
  if tk % 50 == 1 then sendCC(15, 100, 1) end   -- heartbeat once a second
  if tk % 5 == 0 then
    local r = rxcount % 10000                   -- 4 digits: a tidy fallback title ("VOLUME 9999"); without
                                                -- the cap the receive counter would dominate the row
    -- the last turned Q-Link's name and value in ONE line (no alternating:
    -- "T-CO 100", "TIME COR 100"); the value stays whole, the name gets the
    -- rest of the 12 characters. Falls back to the page name until the
    -- first turn; NO MPC (dead output port) overrides everything.
    local s
    if pg == QPAGE and lastq ~= nil then
      -- an EMPTY full name/value must NOT block the fallback ("" is truthy in
      -- Lua): a blank full name means the API has none for this parameter,
      -- the fresh 4-char label/text takes over instead
      local n1, v1 = namefull[lastq], valfull[lastq]
      local nm = ((n1 ~= nil and n1 ~= "") and n1 or qn[lastq] or ""):gsub("^%s+", ""):gsub("%s+$", "")
      local qtc = (qt[lastq] or ""):gsub("^%s+", ""):gsub("%s+$", "")
      local v1t = ((v1 ~= nil and v1 ~= "") and v1 or ""):gsub("^%s+", ""):gsub("%s+$", "")
      -- the full text may only speak when it agrees with the fresh 4-char
      -- cut: a stale valfull (its stream never completed) would otherwise
      -- override the fresh cut forever (the title stuck at "EvMo LOOP"
      -- while the parameter sat at ONE-SHOT). Tradeoff:
      -- a full text whose 4-char cut was compacted ("65k" vs "65535") does
      -- not match and stays at the cut.
      -- V115: a SELECTOR slot's 4-char text is a compact channel TOKEN
      -- ("T1", "Sub1") while its full value is the channel's display
      -- name ("1 Drums", "Submix 1") -- a compact form, not a prefix,
      -- so the prefix agreement can never hold. A selector identifies
      -- itself with an EMPTY full name AND a real 4-char parameter
      -- label (a name-less parameter has neither): the agreement
      -- check is waived there. A stale full text then shows the old
      -- channel until the sweep re-pushes (cosmetic, the token on the
      -- encoder stays correct); every named or name-less parameter
      -- keeps the stale guard
      local qn4 = (qn[lastq] or ""):gsub("^%s+", ""):gsub("%s+$", "")
      -- V117: the waiver needs a namefull STREAM that arrived EMPTY, not a
      -- missing one. nil means the stream never arrived (a fresh turn
      -- before the sweep): a garbled full value would then override the
      -- fresh cut with no way to judge it (V117 test_e16: "ONESHOT"
      -- overrode "ONE-" because the hyphen never made it onto the wire).
      -- "" means the MPC deliberately sent an empty name -- the
      -- selector's marker (V115). Found by the first real test_e16 run
      -- V118: a provisional full text (its confirm stream is still on the
      -- wire after a turn) may speak too -- the anti-flutter hold, tk+40
      local prov = (valfullExp[lastq] or 0) > tk
      local usef = v1t ~= "" and qtc ~= "" and (v1t:sub(1, #qtc) == qtc
          or prov
          or (n1 ~= nil and (n1:gsub("^%s+", ""):gsub("%s+$", "")) == "" and qn4 ~= ""))
      local vv = usef and v1t or qtc
      -- THE LAUNCHER CLIPS AT 25+ CHARACTERS since the V118 firmware patch
      -- (rt_api_out.c len > 24, buffer g_title[25] in port_e16.c; V115's
      -- cap was 15 and its title bar drew the string CENTERED -- the
      -- patch draws it left-aligned, the title is the mixer's main
      -- display): anything past the cap is clipped, not thrown. The
      -- VALUE keeps priority, the NAME is trimmed to whatever is left of
      -- the 24. DEPLOY ORDER: this budget is only exact on the patched
      -- firmware -- on the OLD launcher the pcall swallows the throw but
      -- the row freezes at its last fitting paint (a 16+ char setTitle
      -- throws every 250 ms)
      local m = 24 - #vv - 1
      if #nm > m then nm = nm:sub(1, m < 0 and 0 or m):gsub("%s+$", "") end
      s = nm ~= "" and nm .. " " .. vv or vv
      if s == "" then s = nil else s = string.sub(s, 1, 24) end
    end
    -- the fallback until the first turn: page name (or NO MPC) + the live
    -- receive counter. No build-marker prefix: the title row is prime
    -- space, and the build shows in the CI and in the behavior alone.
    s = s or (alive > 150 and ("NO MPC " .. r) or (PNAME[pg] .. " " .. r))
    if s ~= shown then
      if setTitleSafe(s) then shown = s end
      title = nil
    end
  end
end

function system.update()
  local ok, err = pcall(upd)
  if not ok and tk % 25 == 0 then
    print("update error: " .. tostring(err))
    showErr(err)
  end
end

function page.onPageChange(prev, curr)
  pg = curr > NP and NP or curr
  for i = 1, N do flash[i], show[i] = 0, 0 end
  drawAll()
  sendCC(15, 99, pg - 1)
  shown = nil
end

function page.onInit()
  -- the V118 launcher centers the title by default; the mixer reads from
  -- the left edge (the title is the main display). Guarded: an older
  -- launcher has no setTitleAlign
  if page.setTitleAlign then pcall(page.setTitleAlign, "left") end
  for id = 1, N do controller.set(id, { manual = true, v = 8192 }) end
  system.setUpdateRate(20)
  pg = controller.getPage()
  if pg > NP or pg < P_SND then pg = P_VOL end   -- boot lands on page 1, a placeholder: start on VOL
  -- Start on the VOL page: the launcher boots every scene at page 1, one of
  -- the placeholders; setPage (V119 firmware) also moves the launcher's
  -- own page state so the picker agrees. Without it the script view alone
  -- moves and the picker highlight stays wrong (cosmetic).
  if controller.setPage then pcall(controller.setPage, pg) end
  drawAll()
  -- launcher MIDI-in: CC (values, names, colour, flash, page, value text).
  -- Diagnostics: launcher version and feature flags on labels 1..3, and the
  -- listen call's error, if any, on the labels (a failed listen would leave
  -- the script deaf: NO MPC 0 forever). No label-4 build marker: the slot
  -- shows real content.
  if launcher == nil then
    slots.update(1, "stk!"); slots.update(2, "E16?")
  else
    local v = tostring(launcher.version):sub(1, 4)
    slots.update(1, "v" .. v)
    slots.update(2, launcher.has("midiin") and "min1" or "min0")
    slots.update(3, launcher.has("ring") and "rng1" or "rng0")
  end
  print("E16 mixer script (CCVF 81, hyphen decode, 20-char title, 16 pages, needs the V119 firmware: RT_MAX_PAGES 16 + setPage)")
  local ok, err = pcall(midi.listen, { cc = true })
  if not ok then showErr("listen " .. tostring(err)) end
  sendCC(15, 99, pg - 1)
  collectgarbage()
end

-- MPC side (OXIE16.lua for the MPC, protocol v3; all SysEx goes away):
--   * HandleMIDICC(channel, cc, value) instead of HandleMIDISysex; register
--     every CC it should hear with mappings.script.AddCCToScript(ch, cc):
--     channels 0..15 for CC 0..8, 10, 11, plus channel 15 for CC 96..100;
--   * CC 10 then CC 11 on channel k = the new value of track k+1 (the
--     value pages VOL/PAN/SND1-4: apply to the mixer, no echo back) or,
--     while the Q page is active,
--     a Q-Link turn in 1/8 steps, offset 8192 (the old QDELTA);
--   * take CC 99 on channel 15 as the E16's page and CC 100 on channel 15
--     as its heartbeat (alive marker);
--   * send values as CC 10/11 pairs on channel = track - 1 (14-bit);
--     for the Q page send: CC 10/11 = Q-Link value, CC 0..3 on channel k =
--     target name chars, CC 5..8 on channel k = value text chars; for
--     the value pages send: CC 10/11 = value, CC 0..3 on channel k = track name
--     chars, CC 12..14 = track colour RGB;
--   * send overload flash as CC 96,97,98 on channel 15 (the old m0 m1 m2
--     bytes) and page changes as CC 99 on channel 15.
