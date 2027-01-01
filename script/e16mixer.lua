-- E16 Mixer v2 for the e16-launcher custom firmware: the OXI E16 as a
-- 16-track mixer surface for the Akai MPC Live III (OXIE16.lua adapted to
-- protocol v2, channel messages both ways, since the launcher has neither
-- midi.sendSysex nor controller.onSysex).
--
-- The panel numbering, v1.4.6 (the model correction): the launcher's
-- encoder ids run TOP-DOWN (e.id 1..4 = the top row, e.id 13 = the
-- bottom-left knob, e.id 16 = the bottom-right one), the LED chains with
-- them (chain position k sits at the knob with e.id k) and the display
-- grid draws top-down as well (cell 1 = top-left, cell 13 = bottom-left;
-- screen.c draws y = 16 + row * 12). The mixer counts its CHANNELS from
-- the BOTTOM-left instead (field request: count from the bottom-left
-- on every page): channel 1 = the bottom-left knob = e.id
-- 13, so the scene flips every encoder id through FLIP (turn, press and
-- the ring chain target) and every label through CELL -- both the same
-- self-inverse vertical flip, and the ONE table behind them is the
-- physical truth, not a workaround. Pages need NO flip: the launcher
-- opens page N at the knob e.id N (Shift+push, a picker press) and the
-- picker prints page N at cell N, which sits exactly at that knob, so
-- the label printed above a knob is always the page that knob opens.
-- v1.4.7 picker layout (the comfort order, field request 09.12.: VOL and
-- Q-Links at the bottom, PAN above, the sends on the two TOP rows): the
-- picker prints page N at the top-down cell N, so the BOTTOM row prints
-- P.13-16 = VOL A, VOL B, TRACK, Q-LINK; the row above P.9-12 = PAN A,
-- PAN B, PROJ1, PROJ2 (the v1.4.9 Q pages); P.5-8 = SND A1-4 (the
-- project's tracks 1-16);
-- the TOP row P.1-4 = SND B1-4 (8 submixes, 4 returns and -- on VOLUME B
-- and PAN B -- the first 4 master buses; the masters carry no sends, so
-- only their SND B channels stay dark).
-- Boot: P.13 (VOL A).
-- One turn (360 degrees, 36 steps, or 72 half steps on a launcher with fineTurns)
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
--     applied when CC 11 arrives (lo is sent last); on the Q page (16, v1.4.7) the value
--     is the QDELTA turn in 1/8 steps, offset 8192
--     CC 9 = VU meter 0..127 of channel k+1 (v1.6.0 VOL B, v1.7.0 VOL A too;
--     the ring draws the meter bar while VU > 0 and the knob is not turned)
--     CC 0..3 = name chars 1..4 (value pages: track name, Q page: Q-Link
--     target name), 0..127
--     CC 12..14 = track colour RGB (each channel >> 1)
--     CC 4 = hybrid flag (v1.5.1): 1 = this VOL A free cell mirrors its
--     PROJECT 1 Q-Link slot and behaves like a Q cell until the flag drops
--     CC 5..8 = Q page value text chars 1..4 (trailing spaces trim empty)
--   mapped pages (a mapping file on the MPC, docs/PROTOCOL.md "Mapped pages"):
--     CC 16 = style and commit of a cell, CC 17 = drop the local turn state,
--     on channel 0 also CC 20..22 = which pages are mapped, CC 24..26 = title
--     streams, CC 30 = open a page. The MPC decides every text there: this
--     script only puts the live number in, and shows a label or a title once it
--     is complete, never a piece of it and never a guess.
--   on channel 15 additionally:
--     CC 96,97,98 = flash bit bytes m0 m1 m2 (bit j of mk = ring m*7+j+1)
--     CC 99 = page (0..15), CC 100 = heartbeat
--   E16 -> MPC sends CC 10/11 value pairs on every turn (one per changed
--   encoder per tick), CC 99 on page change and CC 100 once a second.
--   A press-release sends CC 127 (encoder index 0..15) on every live page
--   (v1.4.8): Q page = toggle a boolean, the PAN pages = pan to the center,
--   the VOL pages = toggle the mute (v1.4.5), the SND pages = toggle the
--   send 0 <-> 100% (v1.4.8) -- the MPC decides by page what it does. A
--   push-and-hold turn is a FINE adjust and sends no press; every page is
--   live since v1.4.9, so every press reaches the MPC.
--   CC 95 on channel 15: E16 -> MPC 1..16 = this encoder is held down (five
--   times a second from half a second on), 0 = let go. The MPC answers with
--   1..16 = learning on it, 17..32 = learned, 0 = over; meanwhile turns rest.
--@scene title="OXIE16 Mixer" pages="SNDB1,SNDB2,SNDB3,SNDB4,SND1,SND2,SND3,SND4,PAN,PAN M,PROJ1,PROJ2,VOL A,VOL M,TRACK,SCREEN" pad_pages=16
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
-- v1.4.7 page table, the pages numbered like the picker's top-down cells
-- (the knob e.id N sits exactly at the cell that prints page N, so a
-- knob opens the label printed above it, no redirect): the bottom row
-- 13-16 = VOL A, VOL B, TRACK, the Q-Links; 9-10 = PAN A, PAN B;
-- 11-12 = PROJECT 1, PROJECT 2; 5-8 = SND A1-4; 1-4 = SND B1-4 (the
-- two top rows are the sends, v1.4.7). Boot page: 13 (VOL A).
-- v1.4.9: the three former spare cells (11, 12, 15) are Q pages now --
-- PROJECT 1, PROJECT 2 and TRACK, the learnable Q-Link modes. Every Q
-- page shows and turns the 16 Q-Link slots of the mode the MPC is in
-- right now (the mode is switched BY HAND on the MPC, so the E16 page
-- and the MPC mode must be flipped together).
local P_VOL, P_PAN, PVOLB, PPANB, QPAGE = 13, 9, 14, 10, 16 -- A: VOL 13, PAN 9, SND 5-8; B: VOL 14, PAN 10, SND B 1-4; Q 16
local P1, P2, PTRK = 11, 12, 15          -- v1.4.9: PROJECT 1, PROJECT 2, TRACK
local mapped = {}                         -- [page] = true: a mapping file on the MPC describes this page
local function isq(p) return not mapped[p] and (p == QPAGE or p == P1 or p == P2 or p == PTRK) end  -- v1.4.9: every Q page behaves like page 16
-- v1.5.1: a VOL A free cell can mirror its PROJECT 1 Q-Link slot (the MPC
-- flags it with CC 4, see handleCC): the cell then behaves like a Q cell --
-- Q label, value text, thematic colour, Q turn deltas and the title -- until
-- the flag drops (a track took the cell). Volume has priority; the mirror
-- returns by itself when the cell frees up again.
local hyb = {}                            -- per channel (1..16): the MPC flagged this VOL A cell a PROJECT 1 mirror
local pg = 1                              -- must precede qc: qc's closure reads pg
local function qc(i)                      -- the cell behaves like a Q cell: on a Q page always, on VOL A when flagged
  if isq(pg) then return true end
  return (pg == P_VOL or mapped[pg] == true) and hyb[i] == true
end
-- v1.4.6: the channel space, counted from the BOTTOM-left -- channel 1
-- is the bottom-left knob, which the launcher numbers e.id 13 (its ids
-- run top-down). The scene owns the whole mapping: the encoder events
-- and the ring chain targets flip through FLIP (below), the display
-- cells through CELL -- one self-inverse table behind both. The v1.4.2
-- "ONE coordinate space" note was the regression: it equated channel
-- with e.id, which silently renumbered every knob top-down, and the
-- v1.4.4 page redirect was a patch on the wrong layer -- the page table
-- was already right, the knobs were not. The pre-v1.4.0 FLIP (data
-- mirrors) and the v1.4.4 S (page redirect) are both gone; what remains
-- is the ONE id flip that makes e.id space and channel space agree.
-- v1.4.9: the dead() spare-page guard is GONE -- the three spare cells
-- (11, 12, 15) became the PROJECT 1/2 and TRACK Q pages, all 16 cells are live.
local GAIN = 455           -- value units per encoder step: 36 steps (one turn, 360 degrees) = full range
local FINE = 8             -- push and hold + turn: GAIN / FINE
-- A launcher with fineTurns reports 72 half steps a turn instead of 36 steps: e.increment counts
-- 1/DIV steps, so a turn covers the same range twice as finely. An older launcher: DIV = 1, as before.
local DIV = launcher ~= nil and launcher.has("fineturns") and 2 or 1
local OWN = 15             -- ticks (20 ms) a turned encoder ignores the MPC
local SHOW = 50            -- ticks the dB text replaces the track name after a turn
local RED = 60
local QCOL = { { 0, 255, 255 }, { 0, 255, 0 }, { 255, 255, 0 }, { 255, 0, 255 } }  -- Q-page FALLBACK by row until the MPC's thematic colour arrives
local DEFCOL = { 0, 255, 51 }       -- RGB when the MPC has not sent one yet
local PNAME = { "SUBMIX SEND 1","SUBMIX SEND 2","SUBMIX SEND 3","SUBMIX SEND 4","SEND 1","SEND 2","SEND 3","SEND 4",
  "PAN 1-16","PAN MASTER","PROJECT 1","PROJECT 2","VOLUME 1-16","VOLUME MASTER","TRACK","SCREEN" }
local v = {}
for p = 1, NP do v[p] = {}; for i = 1, N do v[p][i] = 0 end end
local nm, col, own, show, flash, held, dirty = {}, {}, {}, {}, {}, {}, {}
local qcol = {}               -- per encoder: the MPC's THEMATIC Q-page colour (grouped by name word)
local qn, qt, qd, qf, qpt = {}, {}, {}, {}, {}
local rest = {}                               -- per encoder: what a half step left over, in 1/DIV units
local holdK, holdN = nil, 0                   -- the encoder reported as held (CC 95), ticks since
local lrn, lrnAt = nil, 0                     -- quick learn: what the MPC said last (CC 95) and when
local pushAt = {}                             -- tick when each encoder was pressed (long press detection)
for i = 1, N do
  nm[i], own[i], show[i], flash[i], held[i], dirty[i] = "", 0, 0, 0, false, false

  col[i] = { DEFCOL[1], DEFCOL[2], DEFCOL[3] }
  qn[i], qt[i], qd[i], qf[i], rest[i] = "", "", 0, 0, 0
end
local tk, alive, title, shown = 0, 0, nil, nil   -- pg is declared ABOVE qc (V155 fix: qc closed over the global pg)

local namefull, nfi, nfx, lastq = {}, nil, "", nil   -- full Q-Link names (CC 101..113), the last turned encoder
local valfull, vfi, vfx = {}, nil, ""                -- full Q-Link value texts (CC 81..93; NOT 114..126: the
                                                    -- chain-mode range CC 120..127 never reaches the script)
local valfullExp = {}                               -- V118: tick when a held valfull turns stale (anti-flutter)

-- mapped pages: st[i] = the cell's style (nil = nothing arrived yet or nothing there: dark and silent):
-- bits 0-1 scale (0 %, 1 dB, 2 pan, 3 no value), 4 white LED, 8 meter, 16 turning does nothing
local st, ptitle, line = {}, nil, nil
local function scale(i)
  if mapped[pg] then return (st[i] or 3) & 3 end
  return (pg == P_VOL or pg == PVOLB) and 1 or (pg == P_PAN or pg == PPANB) and 2 or 0
end
local function text(sc, x)                      -- value x as text, at most 4 characters
  if sc == 1 then                               -- MPC fader law: dB = 40 log10(gain) + 6
    if x <= 0 then return "-inf" end
    local t = math.floor((40 * math.log(x / FULL, 10) + 6) * 10 + 0.5)
    local a = t < 0 and -t or t
    local s = t < 0 and "-" or "+"
    if a >= 100 then return s .. a // 10 end
    return s .. a // 10 .. "." .. a % 10
  elseif sc == 2 then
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
-- symmetric around the seam instead of an arc shape). The marker saga:
-- all four field findings: linear at 5/10 washed orange (255,128,0) out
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

-- The ID FLIP (v1.4.6): the launcher's encoder ids run top-down, the
-- mixer's channels bottom-up -- both directions of the same self-inverse
-- vertical flip, so this ONE table maps either way: knob(channel c) =
-- FLIP[c], channel(knob e.id k) = FLIP[k]. Turn and press events flip
-- their id through it, paintRing flips the ring chain target (chain
-- position k sits at the knob e.id k), and CELL below is the same table
-- for the display cells.
local FLIP = { 13, 14, 15, 16, 9, 10, 11, 12, 5, 6, 7, 8, 1, 2, 3, 4 }

local vu = {}                             -- MASTER METER: VU 0..127 per channel, from CC 9 on the wire;
local recBits = 0                         -- recording indicator bits: bit0 = master, bit1 = stem (CC 15 on ch 15)
                                           -- declared BEFORE paintRing (which draws the meter bar from it):
                                           -- a local under the function would resolve to a nil GLOBAL there

local function paintRing(i)                        -- per-LED RGB, the MPC's own track colour
  local p = FLIP[i]                                -- the chain position of channel i's knob
  if qc(i) and qn[i]:match("%S") == nil and qt[i] == "" then
    for led = 1, 16 do ring.set(p, led, 0, 0, 0) end   -- an unassigned Q-Link stays completely dark
    ring.show()
    return
  end
  local f = flash[i] > 0
  local r, g, b
  if f then
    r, g, b = 255, 0, 0
  elseif qc(i) then
    r, g, b = table.unpack(qcol[i] or QCOL[(i - 1) // 4 + 1])
  else
    r, g, b = table.unpack(col[i])
  end
  local x = f and FULL or v[pg][i]
  local a, z = 1, (x * 16 + 8191) // FULL           -- lit LED window, from the stock formula
  local mk = false                                  -- the zero/centre marker: arc colour, distinguished by form (2 seam LEDs)
  if f then
    a, z = 1, 16                                  -- overload: the whole ring flashes
  elseif (pg == P_PAN or pg == PPANB) and not qc(i) then
    -- PAN is bipolar: the zero point is the TOP seam (LEDs 8|9), like a pan knob.
    -- The CENTRE MARK follows the label's own rounding (d == 0 is "C"): the
    -- label rounds a whole +-81.9-unit band to C, so the ring must show the
    -- centre mark for exactly that band too -- an 8150 showed "C" while the
    -- ring drew a 1-LED arc (field finding: "C but the zero mark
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
    a, z, mk = 0, 1, true                 -- ZERO: 1 LED each side of the bottom seam, in colour
  elseif z < 1 then
    z = 1                                         -- dead zone above 0: at least the first LED
  end
  -- TRACK/MASTER METER (VOL A and VOL B, no flash, not while the user turns
  -- this knob): while signal flows the METER BAR replaces the value arc --
  -- LEDs 1-10 in the track's OWN colour unchanged, yellow 11-13 (ORANGE
  -- when the track itself is yellow, so bar and scale stay apart),
  -- red 14-16, at the arcs' own
  -- dim() level
  -- (the same luminance scale, so the hue stays put). At silence (VU 0) and
  -- inside the OWN window the value arc returns: the fader is what the user
  -- is reading then, and a turned knob must not hide its echo. v1.7.0: VOL A
  -- too (per-track VU via the Live Track Recorder insert); VOL B cells 12-15 keep
  -- the master pair VU, cells 0-11 the submix/return insert VU.
  local isVol = (pg == P_VOL or pg == PVOLB) and not qc(i)   -- a Q-Link looks the same on every page: a plain arc
  local mtr = nil
  if isVol and not f and own[i] == 0 and (vu[i] or 0) > 0 then
    mtr = math.max(1, math.min(16, ((vu[i] or 0) * 16 + 126) // 127))
    a, z, mk = 1, mtr, false
  end
  local hasTrack = r > 0 or g > 0 or b > 0
  if isVol and not f then
    for led = 1, 16 do ring.set(p, led, 0, 0, 0) end
    if hasTrack then
      ring.set(p, 1, dim(r), dim(g), dim(b))
      ring.set(p, 16, dim(r), dim(g), dim(b))
    end
    if mtr then
      local msy = r > 150 and g > 150 and b < 80
      for led = 1, mtr do
        local mr, mg, mb
        if led >= 14 then mr, mg, mb = 255, 0, 0
        elseif led >= 11 then
          if msy then mr, mg, mb = 255, 128, 0 else mr, mg, mb = 255, 255, 0 end
        else mr, mg, mb = r, g, b end
        ring.set(p, led, dim(mr), dim(mg), dim(mb))
      end
    end
    if hasTrack then
      local vled = math.max(1, math.min(16, math.floor(v[pg][i] * 16 / FULL + 0.5)))
      ring.set(p, vled, dim(255), dim(255), dim(255))
    end
  else
    local msy = mtr and (r > 150 and g > 150 and b < 80)
    for led = 1, 16 do
      if led >= a and led <= z or led >= a + 16 and led <= z + 16 then
        if mtr then
          local mr, mg, mb
          if led >= 14 then mr, mg, mb = 255, 0, 0
          elseif led >= 11 then
            if msy then mr, mg, mb = 255, 128, 0 else mr, mg, mb = 255, 255, 0 end
          else mr, mg, mb = r, g, b end
          ring.set(p, led, dim(mr), dim(mg), dim(mb))
        elseif mk then ring.set(p, led, mdim(r), mdim(g), mdim(b))
        else ring.set(p, led, dim(r), dim(g), dim(b)) end
      else
        ring.set(p, led, 0, 0, 0)
      end
    end
  end
  ring.show()
end

-- A mapped cell's ring, the same picture as ledRing() in web/core.js of mpc-live-web-e16 (tests/test_web_core.js compares them):
-- meter AND white LED = the VOL look (seam LEDs in colour, bar, white fader LED), else the arc is the value
-- and the white LED its tip; a meter without the LED replaces the arc while it moves.
local function ringMapped(i)
  local p, s, x, c = FLIP[i], st[i] or 0, v[pg][i], col[i]
  local r, g, b, f = c[1], c[2], c[3], flash[i] > 0
  local on, led4, meter = st[i] ~= nil and (r > 0 or g > 0 or b > 0), s & 4 > 0, s & 8 > 0
  local bar = meter and own[i] == 0 and (vu[i] or 0) > 0 and math.max(1, math.min(16, (vu[i] * 16 + 126) // 127)) or 0
  local a, z, t1, t2, seam = 1, 0, 0, 0, false
  if meter and led4 then
    seam, t1 = true, math.max(1, math.min(16, math.floor(x * 16 / FULL + 0.5)))
  elseif bar == 0 or led4 then
    z = (x * 16 + 8191) // FULL
    if s & 3 == 2 then
      local d, n = math.floor((x - 8191.5) / 8191.5 * 50 + 0.5), math.max(1, math.ceil(math.abs(x - 8191.5) / 8191.5 * 8))
      if d == 0 then a, z, t1, t2 = 8, 9, 8, 9
      elseif x < 8191.5 then a, z, t1 = 9 - n, 8, 9 - n
      else a, z, t1 = 9, 8 + n, 8 + n end
    elseif x <= 0 then seam, z, t1 = true, 1, 1
    else z = math.max(1, z); t1 = z end
  end
  for l = 1, 16 do
    local lr, lg, lb = 0, 0, 0
    if f then lr = 255
    elseif on then
      if l >= a and l <= z or seam and (l == 1 or l == 16) then lr, lg, lb = r, g, b end
      if l <= bar then
        if l >= 14 then lr, lg, lb = 255, 0, 0
        elseif l >= 11 then lr, lg, lb = 255, (r > 150 and g > 150 and b < 80) and 128 or 255, 0
        else lr, lg, lb = r, g, b end
      elseif bar > 0 and not led4 then lr, lg, lb = 0, 0, 0 end
      if led4 and (l == t1 or l == t2) then lr, lg, lb = 255, 255, 255 end
    end
    ring.set(p, l, dim(lr), dim(lg), dim(lb))
  end
  ring.show()
end

-- The DISPLAY cells: the launcher grid draws top-down (cell 1 = top-left,
-- cell 13 = bottom-left), the channels count bottom-up, so channel i's
-- text goes to cell CELL[i] = FLIP[i] and the display then reads from the
-- bottom-left like the panel (v1.4.6: not a mirror trick but the honest
-- physical mapping -- each cell sits exactly at its channel's knob).
local CELL = { 13, 14, 15, 16, 9, 10, 11, 12, 5, 6, 7, 8, 1, 2, 3, 4 }

local function draw(i)
  if mapped[pg] and not qc(i) then
    if HAS_RING then ringMapped(i) end
    local sc = scale(i)
    slots.update(CELL[i], st[i] == nil and "" or show[i] > 0 and sc ~= 3 and text(sc, v[pg][i]) or nm[i])
    return
  end
  if HAS_RING then paintRing(i) else
    local f = flash[i] > 0
    local c = qc(i) and (qcol[i] or QCOL[(i - 1) // 4 + 1]) or col[i]
    -- fallback: only a colour index here, quantised to the launcher's provisional palette
    leds.updateByIndex(FLIP[i], f and FULL or v[pg][i], f and RED or ((c[1] >> 5) << 4 | (c[2] >> 5) << 2 | (c[3] >> 6)))
  end
  local l
  if show[i] > 0 then
    -- a Q-Link's own text or its label: the E16 does not know the unit and must not make up a "%"
    if qc(i) then l = qt[i] ~= "" and qt[i] or qn[i] else l = text(scale(i), v[pg][i]) end
  else
    l = qc(i) and qn[i] or nm[i]
  end
  slots.update(CELL[i], l)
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

local function blank()                          -- a mapped page starts empty: old labels would show in the wrong format
  for i = 1, N do
    st[i], hyb[i], own[i], show[i], flash[i], vu[i] = nil, nil, 0, 0, 0, 0
    qn[i], qt[i], qd[i], qf[i], dirty[i] = "", "", 0, 0, false
  end
  ptitle, line, shown = nil, nil, nil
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

-- Mapped pages, incoming. A cell record is CC 10/11, 0..3, 12..14 and then CC 16; got collects one bit per
-- message and CC 16 applies the cell only if all nine came. A lost message costs the update (the MPC repeats
-- every cell), it never shows half a label.
local bch, got, bn, bc, bits = -1, 0, {}, {}, { 0, 0 }
local sk, ss, ssum, sn = nil, {}, 0, 0         -- the running title stream: kind, bytes, checksum, announced count
local rx, talign = {}, 0                       -- the hi halves of the values; the title alignment in use
local function align(k)
  if page.setTitleAlign then pcall(page.setTitleAlign, k == 1 and "center" or k == 2 and "right" or "left") end
end
local function unmap()                         -- back to a built-in page: labels and colours of the mapped one go
  blank()
  align(0); talign = 0
  for i = 1, N do nm[i], col[i] = "", { 0, 0, 0 } end
end
local function setMapped(m)                    -- the MPC loaded, changed or lost its mapping file
  local was = mapped[pg]
  for p = 1, NP do
    local on = m >> (p - 1) & 1 == 1 or nil
    if mapped[p] and not on and page.setPageName then pcall(page.setPageName, p) end   -- the picker shows the built-in name again
    mapped[p] = on
  end
  if was ~= mapped[pg] then
    if was then unmap() else blank() end
    drawAll()
  end
end
local function stream(b)                       -- CC 24 kind, CC 25 bytes, CC 27 count, CC 26 checksum
  if not sk or #ss < 2 or #ss > 26 or sn ~= #ss or (ssum + #ss) & 127 ~= b then sk = nil return end
  local a, h, t = ss[1], ss[2], {}
  for k = 3, #ss do t[#t + 1] = string.char(ss[k] == 2 and 45 or ss[k]) end
  local s = table.concat(t)
  if sk == 3 then
    if page.setPageName and mapped[a + 1] then pcall(page.setPageName, a + 1, s ~= "" and s or nil) end   -- launcher with setPageName only
  elseif sk == 0 then
    if h ~= talign then talign = h; align(h) end
    ptitle = s
  elseif s == "" then line = nil               -- back to the page title
  elseif sk == 2 and line and line.i == a + 1 then line.s, line.h = s, h   -- an update: the clock runs on
  else line = { i = a + 1, h = h, s = s, at = tk } end
  sk = nil
end
-- While a mapping is loaded, the MPC marks where its data for a page begins (CC 23). Whatever is still on the
-- wire after a page change belongs to the page before and must not show up on the new one.
local sync, waited, quiet = true, 0, 0
local function mapCC(ch, d, b)                 -- true = consumed
  if ch == 0 and d == 23 then sync = b == pg - 1 return true end
  if d == 24 and ch == 0 and b == 3 then sk, ss, ssum, sn = 3, {}, 3, 0 return true end   -- a name for the page picker, for any page
  if not sync and next(mapped) and not (ch == 0 and (d >= 20 and d <= 22 or d == 30 or sk == 3 and d >= 25 and d <= 27)) and not (ch == 15 and d >= 99 and d <= 100) then
    sk, bch = nil, -1
    return true
  end
  if ch == 0 and d >= 20 and d <= 30 then
    if d <= 21 then bits[d - 19] = b
    elseif d == 22 then quiet = 0; setMapped(bits[1] | bits[2] << 7 | b << 14)
    elseif d == 30 then if controller.setPage then pcall(controller.setPage, b + 1) end
    elseif not mapped[pg] and sk ~= 3 then return true
    elseif d == 24 then sk, ss, ssum, sn = b, {}, b, 0
    elseif d == 27 then sn = b
    elseif d == 25 then if sk and #ss < 27 then ss[#ss + 1] = b; ssum = ssum + b end
    elseif d == 26 then stream(b) end
    return true
  end
  if not mapped[pg] then return d == 16 or d == 17 end
  local i = ch + 1
  if d == 17 then                              -- what the encoder drives changed: its own idea of the value is void
    own[i], show[i], dirty[i], st[i] = 0, 0, false, nil
    return true
  elseif d == 4 then
    if b > 0 and not hyb[i] then st[i], show[i], own[i] = nil, 0, 0 end
    return false
  elseif d == 9 then
    if vu[i] ~= b then vu[i] = b; if st[i] and st[i] & 8 > 0 and not qc(i) and HAS_RING then ringMapped(i) end end
    return true
  elseif d == 10 or d == 0 then
    if ch ~= bch or d == 10 then bch, got = ch, 0 end
  elseif d == 5 then bch = ch
  end
  if ch ~= bch then return d <= 3 or d == 11 or d >= 5 and d <= 8 or d >= 12 and d <= 16 end   -- a piece without its beginning
  if qc(i) then
    -- a Q-Link cell: the same CCs as on the Q pages, but a text counts only when all 4 characters came
    if d <= 3 or d >= 5 and d <= 8 then
      local k = d <= 3 and d or d - 5
      if k == 0 then bn = {} end
      if #bn ~= k then return true end
      bn[k + 1] = string.char(b == 0 and 32 or b)
      if k < 3 then return true end
      local s = table.concat(bn)
      if d == 3 then
        if s ~= qn[i] then qn[i] = s; if not s:match("%S") then qt[i] = "" end draw(i) end
      else
        s = s:gsub("%s+$", "")
        if s ~= qt[i] then
          if qt[i] ~= "" then show[i] = SHOW end
          qt[i] = s
          draw(i)
        end
      end
      return true
    elseif d == 16 then
      return true
    end
    return false                               -- values and colours as on the Q pages
  end
  if d == 10 then rx[i] = b; got = 1
  elseif d == 11 then
    got = got | 2
    local x = (rx[i] or 0) << 7 | b
    if own[i] == 0 and x ~= v[pg][i] then v[pg][i] = x; if st[i] then draw(i) end end
  elseif d <= 3 then bn[d + 1] = b; got = got | 4 << d
  elseif d >= 12 and d <= 14 then bc[d - 11] = b << 1; got = got | 64 << (d - 12)
  elseif d == 16 then
    if b == 64 then
      if st[i] then st[i] = nil end
      draw(i)
    elseif got == 511 then
      local s, c = string.char(bn[1], bn[2], bn[3], bn[4]), col[i]
      if st[i] ~= b or nm[i] ~= s or c[1] ~= bc[1] or c[2] ~= bc[2] or c[3] ~= bc[3] then
        st[i], nm[i], c[1], c[2], c[3] = b, s, bc[1], bc[2], bc[3]
        draw(i)
      end
    end
    got = 0
  end
  return true
end

local hi = {}                             -- value hi halves

local function handleCC(ch, ccnum, val)              -- one CC from the MPC, both callbacks route here
  alive = 0
  local d1, d2 = ccnum, val
  if mapCC(ch, d1, d2 or 0) then return end
  -- the full value text stream lives BELOW the control range (CC 81..93):
  -- not CC 114..126 -- CC 120..127 are MIDI channel-mode messages, the chain
  -- swallows them before the script sees them, so the terminator CC 126 never
  -- arrived and valfull was never set (the title always fell back to the
  -- 4-char cut). Its own guard, BEFORE the d1 >= 96 block, because 81..93 < 96
  if ch == 15 and d1 == 95 then
    lrn, lrnAt = (d2 or 0) > 0 and d2 or nil, tk
    if lrn and lrn > 16 then lastq = lrn - 16 end
    return
  end
  if ch == 15 and d1 == 15 then
    recBits = d2 or 0
    shown = nil
    return
  end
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
      if (d2 + 1) ~= pg then pg, sync = d2 + 1, true; for i = 1, N do flash[i], show[i] = 0, 0 end; if mapped[pg] then blank() end; drawAll(); shown = nil end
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
    elseif d1 == 9 then
      -- TRACK/MASTER METER: CC 9 on channel k = the VU level (0..127) of
      -- mixer channel k+1, sent by the MPC while it knows the E16 shows a
      -- VOL page. Stored page-independent; paintRing draws the meter bar on
      -- VOL A and VOL B (v1.7.0).
      vu[ch + 1] = d2 or 0
      if pg == PVOLB or pg == P_VOL then paintRing(ch + 1) end
    elseif d1 == 11 then
      local i = ch + 1
      -- on the Q page the MPC is the master: its ring values are always the
      -- (possibly lagging) truth, never an echo of the E16's own sends, so
      -- there is no reason for the OWN echo window -- it only froze the ring
      -- during a turn. Its pushes keep the ring at the parameter's own scale,
      -- which a local ramp cannot know. The value pages keep the window: there
      -- the MPC echoes the mixer read-back.
      local isb = qc(ch + 1)     -- v1.5.1: a hybrid cell's ring has no OWN echo window either
      if own[i] == 0 or isb then
        v[pg][i] = (hi[i] or 0) << 7 | d2
        draw(i)
      end
    elseif d1 == 4 then
      -- v1.5.1: the hybrid flag (MPC -> E16): this VOL A cell mirrors its
      -- PROJECT 1 slot. On the rise the cached Q state is stale by principle
      -- (the cell was a track cell until now), on the drop it must not leak
      -- into the track paint -- both clear it, the MPC's sweep and track
      -- cadence repaint right after this
      local i = ch + 1
      if (d2 or 0) > 0 then
        if not hyb[i] then
          hyb[i] = true
          qn[i], qt[i] = "", ""
          namefull[i], valfull[i], valfullExp[i] = nil, nil, nil
        end
      elseif hyb[i] then
        hyb[i] = nil
        qn[i], qt[i] = "", ""
        namefull[i], valfull[i], valfullExp[i] = nil, nil, nil
        v[pg][i] = 0
        if lastq == i then lastq = nil end
      end
      draw(i)
    elseif d1 <= 3 then
      if qc(ch + 1) then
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
      draw(ch + 1)
    elseif d1 == 12 or d1 == 13 or d1 == 14 then
      -- RGB channel >> 1 on the wire, restored here. On the Q page the colour
      -- is the MPC's THEMATIC one (grouped by name word), stored separately
      -- so the track colours of the volume/mixer pages stay untouched
      local ci = ch + 1
      if qc(ci) then
        if not qcol[ci] then qcol[ci] = { 0, 0, 0 } end
        qcol[ci][d1 - 11] = (d2 or 0) << 1
      else
        col[ci][d1 - 11] = (d2 or 0) << 1
      end
      draw(ci)
    elseif d1 >= 5 and d1 <= 8 and qc(ch + 1) then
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

-- n = units * DIV -> whole units, the rest waits for the next half step
local function whole(i, n)
  n = n + rest[i]
  rest[i] = n % DIV
  return n // DIV
end

function controller.onEncoderTurn(e)
  local i, d = e.id, e.increment
  if d == 0 or i < 1 or i > N then return end
  i = FLIP[i]      -- v1.4.6: e.id counts top-down; the CHANNEL counts from the bottom-left
  if lrn then return end                         -- learning: a finger slipping on the held knob must not move anything
  -- e.page validation: if the launcher ever reports anything unexpected here
  -- (nil, out of range), keep the page we know from onPageChange instead of
  -- crashing.
  local ep = e.page
  if type(ep) == "number" and ep >= 1 and ep <= NP then pg = ep end
  if held[i] then qpt[i] = true end               -- v1.4.5: a turn while held marks the press a FINE adjust on every page, not just the Q page -- a released fine turn must not mute or center
  if qc(i) then                                -- Q-Links (Q page or a VOL A hybrid cell, v1.5.1): one rotation = the whole 128-unit range
    lastq = i
    if held[i] then
      qd[i] = qd[i] + whole(i, d)                    -- fine turn: 1 unit per detent, the finest resolution (the wire has whole units only)
    else
      -- one rotation = 36 detents (launcher-documented, field-confirmed) = 128 units,
      -- so each detent is 128/36 units. qf counts in 1/36 units and hands the whole
      -- units to qd, so the fractional remainder is never lost and a full rotation
      -- sweeps exactly 128 units even though 128/36 is not an integer
      -- (half steps: 1/72 units)
      local per = 36 * DIV
      qf[i] = qf[i] + d * 128
      local n = qf[i] // per
      if n ~= 0 then qd[i] = qd[i] + n; qf[i] = qf[i] - n * per end
    end
    -- no local ring ramp: the E16 cannot know the parameter's positions per
    -- detent (TC strength moves ~2.8 positions per detent, not 1), so the ramp
    -- would run at the wrong scale and the MPC's settled push would snap it.
    -- The MPC pushes the lagged truth every 100 ms while the knob turns; the
    -- ring follows at the right scale.
    own[i], show[i], dirty[i] = OWN, SHOW, true    -- keep qt: the last real value text beats a wrong "%" fallback
    if line and line.i == i then line.at = tk end
    draw(i)
    return
  end
  if mapped[pg] then
    if not st[i] or st[i] & 16 > 0 then return end   -- nothing there, or its value has not arrived: a turn would start from a made-up one
    if line and line.i == i then line.at = tk end
  end
  if pg == P_VOL then lastq = nil end   -- v1.5.1: a volume turn drops a stale hybrid title
  local x = v[pg][i] + whole(i, d * (held[i] and GAIN // FINE or GAIN))
  v[pg][i] = x < 0 and 0 or x > FULL and FULL or x
  own[i], show[i], dirty[i] = OWN, SHOW, true
  draw(i)
end

function controller.onEncoderPress(e)
  if e.id > 16 and e.id <= 32 then
    local i = FLIP[e.id - 16]   -- v1.4.6: the press id is the knob's e.id, counted top-down
    held[i] = true
    pushAt[i] = tk
    qpt[i] = false  -- v1.4.5: armed on EVERY page now (a held turn below marks it a fine adjust instead)
  end
end

function controller.onEncoderRelease(e)
  if e.id > 16 and e.id <= 32 then
    local i = FLIP[e.id - 16]   -- v1.4.6: the press id is the knob's e.id, counted top-down
    held[i] = false
    -- v1.4.5: the press acts on the value pages too (field request, 09.12.: a
    -- pan press snaps the pan to the center, a volume press toggles the
    -- mute); v1.4.8 adds the sends (a send press toggles between 0% and
    -- 100%): every
    -- LIVE page sends the press now; since v1.4.9 every page is live (the
    -- three spare cells became Q pages), none stays silent. The
    -- MPC decides by page what it does. A held turn was a FINE adjust,
    -- not a press: qpt suppresses it here too.
    if not qpt[i] and pushAt[i] then
      sendCC(15, 127, i - 1)
    end
    pushAt[i] = nil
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
    if pushAt[i] and not qpt[i] and (tk - pushAt[i]) == 25 then
      sendCC(15, 126, i - 1); pushAt[i] = nil
      if not holdK then holdK, holdN = i, 0 end
    end
    if dirty[i] then                           -- one message per encoder per tick, however fast they turn
      dirty[i] = false
      if qc(i) then
        -- the native MPC infinite-CC decoder reads the lo byte as a signed delta
        -- (1..63 cw, 65..127 ccw, 64 neutral): send the accumulated turn in chunks
        -- of at most 63, the remainder goes out on the next tick (field-proven:
        -- without the clamp a fast spin wraps the byte and reverses)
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
  if holdK then
    if not held[holdK] or qpt[holdK] then sendCC(15, 95, 0); holdK = nil
    elseif holdN % 10 == 0 then sendCC(15, 95, holdK) end
    holdN = holdN + 1
  end
  if lrn and tk - lrnAt > 100 then lrn = nil end
  if tk % 50 == 1 then sendCC(15, 100, 1) end   -- heartbeat once a second
  if next(mapped) then
    if not sync then                             -- no answer to the page change: ask again
      waited = waited + 1
      if waited % 20 == 0 then sendCC(15, 99, pg - 1) end
    end
    if alive < 50 then quiet = quiet + 1 end     -- the MPC talks but names no mapped pages any more: it restarted without a file
    if quiet > 250 then quiet = 0; setMapped(0); sync = true; sendCC(15, 99, pg - 1) end
  end
  if mapped[pg] then
    if tk % 2 == 0 then                          -- the MPC writes the line, the live number (mark 1) goes in here
      local s
      if alive > 150 then s = "NO MPC"
      elseif lrn and lrn <= 16 then s = "LEARN: MOVE A CONTROL"
      elseif line and (line.h == 0 or tk - line.at < line.h * 50) then
        local i = line.i
        if not line.s:find("\1", 1, true) then s = line.s
        elseif st[i] then s = line.s:gsub("\1", (text(scale(i), v[pg][i]):gsub("%%", "%%%%"))):sub(1, 24)
        else s = shown or "" end                 -- the cell is being replaced right now: hold the picture
      else s = ptitle or "" end
      if s ~= shown and setTitleSafe(s) then shown = s end
    end
  elseif tk % 5 == 0 then
    -- the last turned Q-Link's name and value in ONE line (no alternating:
    -- "T-CO 100", "TIME COR 100"); the value stays whole, the name gets the
    -- rest of the 12 characters. Falls back to the page name until the
    -- first turn; NO MPC (dead output port) overrides everything.
    local s
    if lrn and lrn <= 16 then s = "LEARN: MOVE A CONTROL"
    elseif lastq ~= nil and qc(lastq) then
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
    -- the fallback until the first turn: the page name (or NO MPC), the same
    -- titles as the default mapping (src/mapping.lua)
    s = s or (alive > 150 and "NO MPC" or PNAME[pg])
    if recBits > 0 then
      local ri = (recBits & 3) == 3 and "TM " or (recBits & 2) > 0 and "T " or "M "
      s = ri .. s
    end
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

-- Pages, v1.4.6: NO redirect. The launcher opens page N at the knob e.id N
-- (Shift+push encoder N, and a press with the picker open runs the same
-- show_page path) and its picker prints page N at the top-down cell N,
-- which sits exactly at that knob -- so the label printed above a knob is
-- already the page that knob opens, and a landing just stays where the
-- launcher put it. The v1.4.4 S/exp hop (and its ping-pong guard) is
-- gone: it patched the page layer while the real regression was the
-- encoder numbering, fixed by FLIP above. onPageChange fires on every
-- landing (rt_show_page calls it even on a same-page press), so each one
-- repaints and tells the MPC the page it sees.
local function enterPage(p)                         -- the stay path: paint the page, tell the MPC
  if pg == P_VOL and p ~= P_VOL then              -- v1.5.1: leaving VOL A: the hybrid flags are this
    for i = 1, N do hyb[i] = nil end             -- MPC re-flags on its next VOL A pass
  end
  local was = mapped[pg]
  if holdK then sendCC(15, 95, 0) end
  holdK, lrn = nil, nil
  pg, sync, waited = p, false, 0
  for i = 1, N do flash[i], show[i] = 0, 0 end
  if was or mapped[p] then
    if mapped[p] then blank() else unmap() end
  end
  drawAll()
  sendCC(15, 99, pg - 1)
  shown = nil
end

function page.onPageChange(prev, curr)
  curr = curr > NP and NP or curr
  enterPage(curr)
end

function page.onInit()
  -- the V118 launcher centers the title by default; the mixer reads from
  -- the left edge (the title is the main display). Guarded: an older
  -- launcher has no setTitleAlign
  if page.setTitleAlign then pcall(page.setTitleAlign, "left") end
  for id = 1, N do controller.set(id, { manual = true, v = 8192 }) end
  system.setUpdateRate(20)
  if DIV == 2 then launcher.fineTurns(true) end
  -- v1.4.7: the launcher always boots/reset_state to g_page = 1 (no
  -- callback), and page 1 is a LIVE page now (SND B1), so the scene boots
  -- VOLUME A itself instead of inheriting the launcher's boot page.
  pg = P_VOL
  -- setPage (V119 firmware) also moves the launcher's own page state so
  -- the picker agrees. setPage fires onPageChange synchronously, which
  -- paints and tells the MPC; on a pre-V119 launcher the pcall is a no-op
  -- and the boot stays painted here.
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
  print("E16 mixer script (CCVF 81, hyphen decode, 20-char title, 16 pages, needs the v119+ launcher: RT_MAX_PAGES 16 + setPage; the channel numbering is scene-side, bottom-left = channel 1)")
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
