-- OXIE16.lua v2 : the OXI E16 as a 16-track mixer surface for the MPC Live III (3.10.1.x). Lua 5.3.
-- Pairs with the E16 scene "OXIE16 Mixer" on the e16-launcher custom firmware
-- (https://github.com/charlesvestal/e16-sdk-examples). The global table is named after this file (OXIE16).
--
-- Protocol v3 (CC only, both ways; the launcher has neither SysEx in for scripts nor midi.sendSysex,
-- and MPC scripts get no pitch bend, so v1's SysEx is gone entirely):
--   per channel k (0..15) = encoder k+1, on the current page:
--     CC 10 = value hi (value >> 7), CC 11 = value lo (value & 127),
--     applied when CC 11 arrives (lo is sent last); on the Q page (4) the value is
--     a Q-Link turn in 1/8 steps, offset 8192 (the old QDELTA)
--     CC 0..3 = name chars 1..4 (value pages: track name, Q page: Q-Link target name)
--     CC 12..14 = track colour RGB (each channel >> 1), CC 5..8 = Q page value text chars
--   on channel 15 additionally:
--     CC 96,97,98 = flash bit bytes m0 m1 m2, CC 99 = page (0..15),
--     CC 100 = heartbeat (the old HELLO)
--   Every CC this script must hear is registered with AddCCToScript at load
--   (only registered CCs reach HandleMIDICC).
-- Tracks: mpc.tracks.normalTracks[0..15] (bank 0): E16 channel i drives track
-- i+1 -- ONE coordinate space since v1.4.0 (channel 0 = the bottom-left
-- knob, its display cell and its ring; the stock launcher drives encoders
-- and rings bottom-up, the scene mirrors the display cells), so the old
-- EROT mirror table is gone.

local NAME = "OXIE16"
_G[NAME] = _G[NAME] or {}
local S = _G[NAME]

local CFG = {
  timeout = 150,          -- ticks without a message from the E16 before it counts as gone (about 3 s)
  port = 0,               -- index of the E16's output= line in the .ini
  timerMs = 20,
  meterVU = true,          -- M2: send per-cell VU as CC 9 on the cell's channel while the E16 shows a VOL page (v1.7.0: VOL A track VU too; the scene draws the meter bar)
  clipAt = 0.999,          -- M2: a pair peak at/above this reads 0 dBFS -> arm the cell's red clip flash (CC 96..98, 500 ms)
  -- "Insert Effect Parameter Edit" is not a transient modal but the plugin's
  -- own parameter view: it STAYS open while the user edits, and with it
  -- blocked every E16 turn on a plugin page was dead (journal:
  -- "Q turn arrived" then "blocked: popup owns the UI"). Reads through it
  -- are proven safe (QWATCH baselines all 16 slots inside it), and the
  -- native Q-Link knobs write these parameters in exactly this state.
  noPopup = { [""] = true, ["No Popup"] = true, ["Insert Effect Parameter Edit"] = true },
  hybFollowActive = false, -- V159: false = VOL A always demands HYBRID.srcPage (PROJECT 2).
  -- true = NO demand at all: the VOL A free cells mirror whatever Q-Link page is currently active
  -- (Screen = idle cells until a Q page is touched)
  hybSkipRedundantMode = false, -- V161: the V160 demand-skip optimization (12->13 and 13->12 send no redundant mode).
  -- DEFAULT OFF = V159 behaviour (always send): the field reported a MIDI-learn regression on V160; flip this back to true only after that is understood
  colMap = {},            -- exact overrides: [0xRRGGBB track colour] = [0xRRGGBB sent to the E16]
  debug = true,           -- log the first 12 pan/send writes with what the MPC reports back
}
-- the E16 page numbers follow the PICKER (v1.4.7): the stock launcher
-- prints page N at the top-down picker cell N, which sits exactly at the
-- knob e.id N (top-down ids, v1.4.6), so the knob UNDER a printed label
-- opens exactly that label -- no redirect anywhere. The MPC only ever
-- sees FINAL page numbers: the CC 99 it receives and its own PAGES table
-- are both the picker's order.
-- v1.4.7 picker layout (the comfort order, read from the BOTTOM-left):
-- 13-16 = the bottom row (13 VOL A, 14 VOL B, 15 dark, 16 the Q-Links),
-- 9-12 = PAN A, PAN B, dark, dark, 5-8 = SND A1-4 (tracks 1-16), 1-4 =
-- SND B1-4 (the 8 submixes only: returns and outputs have no sends,
-- those channels stay dark). VOL B additionally shows the first 4 of the
-- 16 outputs on its top row (the MPC builds Out 1/2..31/32).
-- Bank B is RESOLVED from masterTracks BY TYPE -- the submixes, returns
-- ("Send") and outputs ("Output") land on their channels wherever the
-- project's track count puts them (resolveB()).
-- Boot: page 13 (VOL A).
local PAGES = {
  { prop = "Send1", bank = 2 }, { prop = "Send2", bank = 2 },   -- 1-4: SND B (the picker's top row)
  { prop = "Send3", bank = 2 }, { prop = "Send4", bank = 2 },
  { prop = "Send1", bank = 1 }, { prop = "Send2", bank = 1 },   -- 5-8: SND A
  { prop = "Send3", bank = 1 }, { prop = "Send4", bank = 1 },
  { prop = "Pan", bank = 1 }, { prop = "Pan", bank = 2 },       -- 9-10: PAN A, PAN B
  { prop = "Q", q = true }, { prop = "Q", q = true },           -- 11-12: PROJECT 1 / PROJECT 2 (v1.4.9)
  { prop = "Volume", bank = 1 }, { prop = "Volume", bank = 2, master = true },  -- 13-14: VOL A, VOL B
  { prop = "Q", q = true },                                     -- 15: TRACK (v1.4.9)
  { prop = "Q", q = true },                                    -- 16: the MPC's 16 Q-Links (the picker's bottom-right cell)
}
-- v1.4.9: pages 11 (PROJECT 1), 12 (PROJECT 2) and 15 (TRACK) are Q pages too:
-- every Q page drives the 16 Q-Link slots of the mode the MPC is currently in
-- (Screen on page 16, Project 1/2 and Track on the new pages, switched BY HAND
-- on the MPC -- the Lua API can neither read nor switch the Q-Link mode).
S.mp = { qof = {}, place = {}, look = {}, pages = {}, namePend = {}, cells = {}, st = {}, sends = {}, desc = { prop = "Map", map = true } }   -- the mapping file's pages, see MAPPED PAGES
local function pgd(p) return S.mp.pages[p] and S.mp.desc or PAGES[p] or {} end  -- the page descriptor ({} = a dark page)
local function isQ(p) return pgd(p).q == true end  -- v1.4.9: every page whose 16 slots are the current mode's Q-Links
local function emptyPage(p) return pgd(p).prop == nil end  -- spares + free: dark
local FULL = 16383
local DEFCOL = 0x00FF33   -- 0xRRGGBB when a track colour is unknown

local CCHI, CCLO = 10, 11        -- value halves
local CCR0 = 12                  -- track colour RGB as CC 12..14, each channel >> 1 (7-bit CC values)
local CCFLASH0 = 96              -- CC 96..98: flash bits
local CCPAGE = 99                -- page (0..15)
local CCBEAT = 100               -- heartbeat
local CCNF = 101                 -- CC 101..113 on channel 15: the full name of the Q-Link just turned
                                 -- (CC 101 = encoder index 0..15, CC 102..113 = name chars 1..12, space-padded)
local CCVF = 81                  -- CC 81..93 on channel 15: the full value text of the Q-Link just turned
                                 -- (CC 81 = encoder index 0..15, CC 82..93 = text chars 1..12, space-padded).
                                 -- NOT CC 114..126: CC 120..127 are MIDI channel-mode messages, the chain
                                 -- swallows them before the script sees them -- the terminator CC 126 never
                                 -- arrives, so valfull would never be set and the title would fall back to
                                 -- the 4-char cut
local CCPRESS = 127              -- E16 -> MPC: an encoder push (value = encoder index 0..15): Q page = toggle a boolean,
                                 -- PAN pages = pan to the center, VOL pages = toggle the mute (v1.4.5),
                                 -- SND pages = toggle the send 0 <-> 100% (v1.4.8)

local CCHYB = 4                  -- MPC -> E16 (v1.5.1): per channel, 1 = this VOL A cell mirrors its srcPage slot (PROJECT 2 since V157)
local CCREC = 15                 -- MPC -> E16 (ch 15): recording bitfield (bit0 = master, bit1 = stem)
local CCLPRESS = 126             -- E16 -> MPC (ch 15): long press (encoder index 0..15)

-- v1.5.1 VOL A mirror (V142): modular config seed. The free cells of HYBRID.page mirror the
-- Q-Link slots of HYBRID.srcPage at the same encoder position. This block is where the
-- planned .json layout files plug in: which encoder controls what, what is on which page,
-- Q-Link placement and names, and whether/what free slots on a page get filled.
-- HARD RULES (13.12.2026 field findings):
--  (1) Mode commands are sent ONLY inside the page-change handler, once per page entry.
--      Nothing in this feature ever sends a mode command while a page is shown, so the
--      MPC's mode-change message can only ever appear at a page switch, never while turning.
--  (2) Every Q-page entry unconditionally re-sends its own mode (QMODE[page], v1.5.0
--      behaviour, untouched): whatever mode was left over from minutes ago (e.g. a VOL A
--      mirror demand) is overridden the instant a Q page is entered. Page 16 always starts
--      in Screen mode; no earlier mode change can leak into it.
--  (3) Q pages are never touched by the mirror: hyb[] lives on HYBRID.page only and is
--      cleared when the page is left.
local HYBRID = {
  page    = 13,   -- VOL A
  srcPage = 12,   -- PROJECT 2 (v1.5.2/V157: was 11 = PROJECT 1; P2 slots on VOL A preferred)
}
local tick, seen, cur, connected, loaded = 0, 0, 13, false, false  -- boots showing VOLUME A (page 13, the picker's bottom-left cell)
function S.bp() return S.mp.pages[cur] and 0 or cur end   -- the BUILT-IN page showing, 0 on a mapped one
local nsweep, nsweepAt = {}, -1000                  -- ROTATION METER: decoded Q-page deltas per encoder
local pv = {}                                            -- MASTER METER: smoothed peak per device pair 0..14 (attack instant, release ~120 ms)
local pc = {}                                            -- MASTER METER: last-sent 7-bit VU per VOL B cell 0..15 (hysteresis)
local lastBlocks = -1                                    -- MASTER METER: stream-liveness (stale blocks = decay only, no attack)
local meterLoaded, meterPairs = false, nil               -- MASTER METER: lazy-loaded meter.so bridge (oxie16_getPairs)
local clipAt = {}                                        -- MASTER METER: tick of the last 0 dBFS clip per device pair (flash arm window)
local lastFb, fbAt = -1, -1000                           -- MASTER METER: last-sent clip bitmap + its tick (change-triggered, 10-tick heal while clipping)
-- TRACK METER: group per-slot VU, mute and fader caches under one local to stay below the MPC chunk-local limit.
local TVU = { nat = {}, side = {}, tpv = {}, tpc = {}, tclip = {}, tmut = {}, spv = {}, spc = {}, smut = {}, tvol = {}, smvol = {} }
local function faderGain(v)                               -- TRACK METER: MPC fader law = the scene text() twin: dB = 40 log10(v) + 6,
-- so the linear gain is ~ 2*v*v (0 dB at ~71 % fader, +6 dB at the top).
-- v is the FADER POSITION, not a linear gain -- reading it as a linear gain runs up to 6 dB too quiet (device-verified)
  return 2 * v * v
end
local tlastFb, tfbAt = -1, -1000                         -- TRACK METER: own clip-bitmap state (never entangled with the master's, page switches resend the right one)
local function dbfs(x)                                   -- MASTER METER: linear peak 0..1(+) -> dBFS, floored at -60 (0 dBFS = the full ring)
  return math.max(-60.0, 20 * math.log((x or 0) + 1e-9, 10))
end
-- MASTER METER: VOL B cell k (0..15, bottom-up = wire channel) -> device pair.
-- Cells 12-15 = the first four outputs (Out 1/2 = MAIN, 3/4, 5/6, 7/8) =
-- device pairs 0-3 (the VERIFIED 2n-2/2n-1 matrix). The submix/return buses
-- have NO device pairs (field-verified: a track routed to Submix 1
-- ONLY lights MAIN, channels 2-29 stay silent) -- they exist inside the
-- engine and sum into their output, so cells 0-11 stay nil forever: the E16
-- keeps drawing their value arcs, the meter never overrides them.
local METERPAIR = { nil, nil, nil, nil, nil, nil, nil, nil,
                    nil, nil, nil, nil, 0, 1, 2, 3 }
local last, names, cols, vhi = {}, {}, {}, {}
local mutd = {}                                       -- v1.4.5: the VOL pages' per-channel mute flags; a muted channel's cell prints "MUTE" instead of its name
local dupSig = nil                                   -- the L17 corruption warning: the duplicate-label
                                                    -- signature already logged (nil = none yet); the labels are 4
                                                    -- chars, so two tracks sharing a prefix look the same -- the
                                                    -- log says "suspected", never "is"

-- the libraries, copied in by tools/embed-libs.py: edit the source files, not this
-- BEGIN tools/mpclib/mpclib.lua (do not edit here: tools/embed-libs.py)
S.lib = (function()
  local M = { INTERFACE = 2, PATHS = { "/data/mpc-addins/mpclib/mpclib.so", "/data/mpc-addins/oxie16/mpclib.so" } }
  local fn, file
  local function low(v) return v & 0xFFFFFFFF end
  local function ask(f, cmd, a, b, c, d)
    local ok, r = pcall(function() return { f(cmd, a or 0, b or 0, c or 0, d or 0) } end)
    return ok and #r == 5 and math.type(r[1]) == "integer" and r or nil
  end
  local function raw(cmd, a, b, c, d) return fn and ask(fn, cmd, a, b, c, d) or { 0, 0, 0, 0, 0 } end
  local function halves(key)
    local a, b = tostring(key):match("^(%d+):(%d+)$")
    return math.tointeger(tonumber(a)) or -1, math.tointeger(tonumber(b)) or -1
  end
  local function text(r)                                   -- 32 bytes; never half a UTF-8 character
    local s = string.pack("<i8i8i8i8", r[2], r[3], r[4], r[5]):match("^%Z*")
    if #s > 31 then s = s:gsub("[\xC0-\xFF][\x80-\xBF]*$", "") end
    return s
  end

  -- Loads the library. -> true, or false and the reason. Asked once, the answer stays.
  function M.open()
    if fn or M.why then return fn ~= nil, M.why end
    for _, path in ipairs(M.PATHS) do
      local ok, f = pcall(function() return package.loadlib(path, "mpclib_call") end)
      if ok and type(f) == "function" then
        local r = ask(f, 0)
        if r and r[1] == 1 and r[2] >= M.INTERFACE then
          fn, file, M.path, M.why = f, select(2, pcall(package.loadlib, path, "mpclib_file")), path, nil
          return true
        end
        M.why = "mpclib.so has an older version"
      end
    end
    M.why = M.why or "mpclib.so is not installed"
    return false, M.why
  end

  -- ---------- files and programs (up to 64 KB, paths up to 299 bytes)
  local function disk(op, path, s, a)
    if type(file) ~= "function" then return nil end
    local ok, r = pcall(function() return { file(op, path, s or "", a or 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) } end)
    return ok and #r == 21 and r or nil
  end
  -- -> text, signature; nil, signature = it still has the signature you know; nil, "none" = no such file; nil, "big"; nil = no library
  function M.read(path, known)
    local r = disk(1, path)
    if not r then return nil end
    if r[4] < 0 then return nil, r[5] == 1 and "big" or "none" end
    local size, sig, t = r[4], r[4] .. ":" .. r[5], {}
    if sig == known then return nil, sig end
    for off = 0, size - 1, 128 do
      if off > 0 then r = disk(1, path, "", off) end
      if not r then return nil end
      t[#t + 1] = string.pack("<" .. ("i8"):rep(16), table.unpack(r, 6, 21))
    end
    return table.concat(t):sub(1, size), sig
  end
  function M.write(path, s, folder)                        -- all or nothing -> true or false. folder: make its folder too
    local r = disk(2, path, s, folder and 1 or 0)
    return r ~= nil and r[4] == 1
  end
  function M.exists(path)
    local r = disk(3, path)
    return r ~= nil and r[4] == 1
  end
  function M.remove(path)
    local r = disk(4, path)
    return r ~= nil and r[4] == 1
  end
  -- A program as a process of its own; it has to detach itself at once -> what it returned, 1000 + errno, 2000 + signal, nil = no library
  function M.start(program, ...)
    local r = disk(5, program, table.concat({ ... }, "\n"))
    return r and r[4]
  end

  -- ---------- tracks
  function M.key(name)
    local a, b = 2166136261, 5381
    for i = 1, #name do
      local c = name:byte(i)
      a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff
    end
    return a .. ":" .. b
  end
  -- Looks for the tracks in the background. -> nil while it runs (call again), then how many rows there are.
  function M.scan()
    local r = raw(11, -1)
    if r[1] >= 0 then return r[1] end
  end
  -- What can be set here -> status, hardware inputs, USB inputs, output pairs (0 = not known)
  function M.routing() return table.unpack(raw(12, -1), 1, 4) end
  -- One row -> key, route; nil = the track is gone, scan again. route = output | input + 1 << 16 | monitor + 1 << 24.
  --   output: 1-8 submix, 9-24 output pair, 101-132 one output, 0 none of these. Input and monitor are 0 except on audio tracks.
  --   input: first the stereo pairs, then the single channels, hardware before USB. monitor: 0 off, 1 in, 2 auto, 3 merge
  function M.track(row)
    local r = raw(11, row)
    if r[5] == 1 then return r[3] .. ":" .. r[4], r[2] end
  end
  -- what = "output", "input" or "monitor" -> status. The MPC does it a moment later, look at the route then.
  function M.setRoute(what, row, key, value) return raw(what == "output" and 12 or what == "input" and 13 or 14, row, value, halves(key))[1] end
  -- "Send To" of a MIDI track -> the key of the other track, "" = none, nil = it cannot send, or not known
  function M.sendTo(row)
    local r = raw(16, row)
    if r[2] > 0 then return r[2] == 1 and "" or r[3] .. ":" .. r[4] end
  end
  -- target = row and key of the other track, nil = none -> status, -3 = it would send to itself in the end
  function M.setSendTo(row, key, target, targetKey)
    return raw(15, row, target and target + 1 | halves(targetKey) << 16 or 0, halves(key))[1]
  end
  -- The levels of up to four rows, after the fader, 1.0 = 0 dB -> status, { [i] = { left, right, velocity } } for what is known. Left and
  -- right are nil without audio, velocity (0-127) without notes. quiet: read only, switch no meter of the MPC on (a window is open).
  function M.meters(rows, quiet)
    local p, out = {}, {}
    for i = 1, 4 do p[i] = (rows[i] or -1) < 0 and -1 or rows[i] | (quiet and 1 << 16 or 0) end
    local r = raw(29, table.unpack(p))
    for i = 1, r[1] == 1 and 4 or 0 do
      local v = r[i + 1]
      if p[i] >= 0 and v ~= 0 then
        local audio, notes = v >> 48 & 1 == 1, v >> 49 & 1 == 1
        out[i] = { audio and (v & 0xFFFFF) / 1e5 or nil, audio and (v >> 20 & 0xFFFFF) / 1e5 or nil, notes and v >> 40 & 0xFF or nil }
      end
    end
    return r[1], out
  end

  -- ---------- insert effects, slot 0 = the first
  -- -> how many slots there are (0 = not known, or another track), name ("" = no name known, nil = empty), is it on
  function M.insert(row, slot, key)
    local r = raw(22, row, slot, halves(key))
    if r[1] & 0x200 == 0 then return math.min(r[1] & 0xFF, 8) end
    return math.min(r[1] & 0xFF, 8), text(r), r[1] & 0x100 ~= 0
  end
  -- The MPC opens the window of the effect. -> status, and three numbers that say what was found
  function M.openInsert(row, slot, key) return table.unpack(raw(23, row, slot, halves(key)), 1, 4) end

  -- ---------- settings
  -- -> { fixed, launch, to, arm, tap, arrange, bars, metronome, quantise }, or nil, reason (1-3, see mpclib.h; 0 = no library), engines found.
  --    quantise: 1 off, 2-5 8 4 2 1 bars, 7-9 1/4 1/8 1/16; 0 or less = not known, and why
  function M.settings()
    local r = raw(17)
    if r[1] ~= 1 then return nil, r[2], r[3] end
    local v = r[2]
    return { fixed = v & 15, launch = v >> 4 & 15, to = v >> 8 & 15, arm = v >> 12 & 15, tap = v >> 16 & 15, arrange = v >> 20 & 15,
      bars = r[3], metronome = r[4], quantise = r[5] > 0 and r[5] - 1 or r[5] }
  end
  -- Call this before engine.SetUserSetting: that loads all settings as they were saved last. -> status
  function M.saveSettings() return raw(18)[1] end
  function M.setQuantise(x) return raw(21, x)[1] end

  -- ---------- clip matrix: column = track (0 = the first), row 0 = the arrangement
  -- w columns from x and h rows from y -> clip states [column << 8 | row], row states [row], positions [column] (0-250 of the clip's
  -- length, 255 = nothing plays); nil = not in this MPC OS. The states are the numbers of the MPC, docs/PROTOCOL.md has the list.
  function M.states(x, y, w, h)
    if not fn then return nil end
    local st, row, pos = {}, {}, {}
    for r = y, y + h - 1, 4 do
      for c = x, x + w - 1, 16 do
        local ok, on, a, b, d, e = pcall(fn, 19, c, r, 0, 0)
        if not ok or on ~= 1 then return nil end
        for i, v in ipairs({ a, b, d, e }) do
          for k = 0, 15 do st[c + k << 8 | r + i - 1] = v >> 4 * k & 15 end
        end
      end
    end
    for i = 0, math.max((w - 1) // 24, (h - 1) // 16) do
      local ok, on, v, a, b, d = pcall(fn, 20, x + 24 * i, y + 16 * i, 0, 0)
      if not ok or on ~= 1 then return nil end
      for k = 0, 15 do row[y + 16 * i + k] = v >> 4 * k & 15 end
      for n, p in ipairs({ a, b, d }) do
        for k = 0, 7 do pos[x + 24 * i + 8 * (n - 1) + k] = p >> 8 * k & 255 end
      end
    end
    return st, row, pos
  end
  local function signature(v) if v == 0 then return 4, 960 end return v & 0xFFFF, v >> 16 & 0xFFFF end    -- beats of a bar, pulses of a beat
  -- One clip, all positions in pulses -> { from, to, ls, le (loop), color, q (launch quantisation), mode, loop, legato, can (what can be
  -- set, a bit each), n (beats of a bar), p (pulses of a beat) }, or nil, status
  function M.clip(c, r)
    local v = raw(24, c, r)
    if v[1] ~= 1 then return nil, v[1] end
    local n, p = signature(v[5])
    return { from = low(v[2]), to = v[2] >> 32, ls = low(v[3]), le = v[3] >> 32, color = low(v[4]), q = v[4] >> 32 & 255, mode = v[4] >> 40 & 15,
      loop = v[4] >> 44 & 1, legato = v[4] >> 45 & 1, can = v[4] >> 48 & 127, n = n, p = p }
  end
  -- One row -> { color (-1 = none), act (follow action + 1, 0 = none), pos (when, pulses), bpm (0 = none), snap (1 = has a snapshot) }, or nil, status
  function M.row(r)
    local v = raw(25, r)
    if v[1] ~= 1 then return nil, v[1] end
    local bpm = v[4] >> 32 & 1 == 1 and string.unpack("<f", string.pack("<I4", low(v[4]))) or 0
    if not (bpm >= 20 and bpm <= 1000) then bpm = 0 end
    return { color = v[2] >> 32 & 1 == 1 and v[2] & 0xFFFFFF or -1, act = v[3] >> 32, pos = low(v[3]), bpm = bpm, snap = v[4] >> 33 & 1 }
  end
  function M.rowName(r)                                    -- at most 32 bytes, nil = not known
    local v = raw(26, r)
    return v[1] == 1 and text(v) or nil
  end
  -- The arrangement -> { ls, le (loop), punch (-1 = not known), pin, out, n, p }, or nil, status
  function M.arrangement()
    local v = raw(27)
    if v[1] ~= 1 then return nil, v[1] end
    local n, p = signature(v[5])
    local function at(x) return ((x & 0xFFFFF) * n + (x >> 20 & 0xFFF)) * p + (x >> 32 & 0xFFFF) end
    local no = v[3] < 0
    return { ls = low(v[2]), le = v[2] >> 32, punch = no and -1 or v[3] >> 62 & 1, pin = no and 0 or at(v[3]), out = no and 0 or at(v[4]), n = n, p = p }
  end
  -- -> status; Undo on the MPC knows it. Clip: "mode", "quantise", "colour" (0xAARRGGBB), "legato", "loop"
  local CLIP, ROW = { mode = 0, quantise = 1, colour = 2, legato = 3, loop = 4 }, { snapshot = 17, clearSnapshot = 18, clearTempo = 19 }
  function M.setClip(what, c, r, value) return raw(28, CLIP[what], c | r << 16, value)[1] end
  function M.setArrangementLoop(startOrEnd, pulses) return raw(28, startOrEnd == "start" and 5 or 6, 0, pulses)[1] end
  function M.setFollow(r, action, pulses) return raw(28, 16, r << 16, (action or 0) - 1, pulses)[1] end     -- action as in M.row, 0 = none
  function M.doRow(what, r) return raw(28, ROW[what], r << 16)[1] end                     -- "snapshot", "clearSnapshot", "clearTempo"

  -- ---------- Q-Link mode and LEARN
  M.MODES = { [0] = "screen", "project1", "project2", "track", "padScene", "padParameter", "trackFx", "midi", "volume", "pan", "send1", "send2",
    "send3", "send4", "stepSequencer" }
  M.BEHAVIOUR = { [0] = "none", "toggle", "trigger" }
  local EMPTY = 2147483647                                 -- the parameter of an empty assignment
  local MODE, BEH = {}, {}
  for i, n in pairs(M.MODES) do MODE[n] = i end
  for i, n in pairs(M.BEHAVIOUR) do BEH[n] = i end
  -- q = a Q-Link (0-15) or nil -> { mode, learn, add, range, behaviour, targets }, or nil, status, reason. Status -2 = still looking, ask again.
  --   targets (nil = this mode has none) = { { id, param } or false for an empty one, ... }: id stays the same as long as the project is open
  function M.qlinks(q)
    local r = raw(30, q or -1)
    if r[1] ~= 1 then return nil, r[1], r[2] end
    local x = r[2]
    local st = { mode = M.MODES[x & 0xFF], learn = x & 0x100 ~= 0, add = x & 0x200 ~= 0, range = x & 0x400 ~= 0, behaviour = M.BEHAVIOUR[x >> 12 & 3] }
    if r[3] < 0 then return st end
    st.targets = {}
    for n = 1, math.min(r[3], 16) do
      local t = raw(31, q, n - 1)
      st.targets[n] = t[1] == 1 and t[2] ~= EMPTY and { id = string.format("%x|%d|%d", t[4], t[2], t[3]), param = t[2] } or false
    end
    return st
  end
  function M.setMode(name) return MODE[name] and raw(32, 0, MODE[name])[1] or -2 end      -- all of these -> status
  function M.setLearn(on) return raw(32, 1, on and 1 or 0)[1] end
  function M.setAdd(on) return raw(32, 2, on and 1 or 0)[1] end
  function M.setRange(on) return raw(32, 3, on and 1 or 0)[1] end
  function M.setBehaviour(name) return BEH[name] and raw(32, 4, BEH[name])[1] or -2 end
  function M.removeTarget(q, n, param) return raw(32, 5, q, n - 1, param or EMPTY)[1] end -- the n-th of M.qlinks, -3 = it is another one now
  return M
end)()
-- END tools/mpclib/mpclib.lua
-- BEGIN tools/mpcweb/mpcweb.lua (do not edit here: tools/embed-libs.py)
S.host = (function()
  return function(lib, id)
    local W = { PROGRAMS = { "/data/mpc-addins/mpcweb/mpcweb", "/data/mpc-addins/oxie16/mpcweb" }, DIR = "/dev/shm/mpcweb/" .. id }
    -- Starts the server, or finds it running. -> true or false, a text for the log. Not in OnLoad: the MPC waits a moment for it.
    function W.start()
      for _, p in ipairs(W.PROGRAMS) do
        if lib.exists(p) then
          local r = lib.start(p)
          if r == 0 or r == 3 then return true, r == 0 and "server started, port 8616" or "server is running already, port 8616" end
          return false, "server not started (" .. tostring(r) .. ")"
        end
      end
      return false, "no server installed, everything else works without it"
    end
    function W.watched() return lib.exists(W.DIR .. "/watch") end                          -- is somebody looking at the page?
    function W.send(json) return lib.write(W.DIR .. "/live.json", json, true) end          -- one line of JSON, at most 32000 bytes
    -- What the page wants, in order: a list of { kind, key, value }.
    --   "+", key, the sum of the numbers | "=", key, the newest text | "!", the text
    function W.take()
      local path, out = W.DIR .. "/do", {}
      local s = lib.read(path)
      if not s then return out end
      lib.remove(path)                                     -- the server leaves the next one only when this is gone
      for l in s:gmatch("[^\n]+") do
        local kind, rest = l:sub(1, 1), l:sub(2)
        local key, value = rest:match("^(%S+) (.*)$")
        if kind == "!" then out[#out + 1] = { kind, rest }
        elseif key then out[#out + 1] = { kind, key, kind == "+" and math.tointeger(tonumber(value)) or value } end
      end
      return out
    end
    return W
  end
end)()
-- END tools/mpcweb/mpcweb.lua
-- BEGIN src/mapping.lua (rules shared with the web editor)
S.map = (function()
  local M = {}
  local function isSend(p) return p == "activeSend" or p:match("^send[1-4]$") ~= nil end

  local function pick(slot, page, map, k, dflt)
    local v = slot[k]
    if v == nil and page.defaults then v = page.defaults[k] end
    if v == nil and map.defaults then v = map.defaults[k] end
    if v == nil then return dflt end
    return v
  end

  function M.resolve(map, page, slot)
    local function get(k, d) return pick(slot, page, map, k, d) end
    local param = get("turn", { param = "none" }).param
    local display = get("display", "auto")
    if display == "auto" then
      display = param == "volume" and "db" or param == "pan" and "pan" or isSend(param) and "pct" or "none"
    end
    return {
      e16 = slot.e16, source = slot.source, param = param, display = display,
      press = get("press", { action = "none" }), hold = get("hold", { action = "none" }),
      valueLed = get("valueLed", param == "volume"), meter = get("meter", param == "volume"),
      label = get("label", "{name}"), color = get("color", "track"),
      sendGroup = get("sendGroup", "page"), fallback = get("fallback", true) ~= false,
    }
  end

  function M.slots(map, page)
    local t = {}
    for _, s in ipairs(page.slots) do t[s.e16] = M.resolve(map, page, s) end
    return t
  end

  local ABBR = { track = "TR", submix = "Sub", ["return"] = "Ret", output = "O", record = "RO" }
  function M.abbr(map)
    local t = {}
    for k, d in pairs(ABBR) do t[k] = map.names and map.names[k] or d end
    return t
  end

  function M.short(name, room, abbr)                        -- "Track 12" -> TR12, "Out 11/12" -> O11, "Plugin 001" -> P1; the number survives every cut
    name, abbr = tostring(name or ""), abbr or ABBR
    local low = name:lower()
    local kind, n = low:match("^(%a+)%s+(%d+)$")
    if not (kind == "track" or kind == "submix" or kind == "return") then kind = nil end
    if not kind then
      n = low:match("^out%s+(%d+)/?%d*$") or low:match("^output%s+(%d+)/?%d*$")
      if n then kind = "output" end
    end
    local w = kind and abbr[kind]:gsub("[^\32-\126]", "?")
    if not kind then w, n = name:match("^(%a)%a*%s+(%d+)$") end
    if w then n = tostring(math.tointeger(tonumber(n)))
    else
      local s = name:gsub("%s", ""):gsub("[^\32-\126]", "?"):sub(1, 4)
      w, n = s:match("^(%a+)(%d+)$")
      if not w then return s:sub(1, room) end
    end
    local k = room - #n
    if #w <= k or k < 0 then return (w .. n):sub(1, room) end
    if kind == "submix" and k == 1 and w:sub(1, 1) == "S" then return "M" .. n end   -- S1 would read as send 1
    return w:sub(1, k) .. n
  end

  function M.label(r, name, send, abbr)
    local p = r.param
    local rest = r.label:gsub("{(%w+)}", function(k)
      if k == "name" then return "\0"
      elseif k == "send" then return send and tostring(send) or ""
      elseif k == "param" then return p == "volume" and "V" or p == "pan" and "P" or isSend(p) and "S" or ""
      elseif k == "index" then return tostring(math.tointeger(r.source.type == "output" and 2 * r.source.index - 1 or r.source.index)) end
      return ""
    end)
    local _, names = rest:gsub("%z", "")
    local room = math.max(0, 4 - (#rest - names))
    local first = true
    rest = rest:gsub("%z", function()
      if not first then return "" end
      first = false
      return M.short(name, room, abbr)
    end)
    return (rest:gsub("[^\32-\126]", "?")):sub(1, 4)
  end

  local ALL = { 1, 2, 3, 4 }
  local function list(page) return page.sends and #page.sends > 0 and page.sends or ALL end
  local function key(page, r) return page.id .. "/" .. (r.sendGroup == "encoder" and "e" .. math.tointeger(r.e16) or r.sendGroup) end
  local function active(page, k, sends) return math.tointeger(sends[k] or list(page)[1]) end

  M.key = key

  function M.sendOf(page, r, sends)
    if r.param == "activeSend" then return active(page, key(page, r), sends) end
    return tonumber(r.param:match("^send([1-4])$"))
  end

  function M.param(page, r, sends)
    if r.param == "activeSend" then return "send" .. M.sendOf(page, r, sends) end
    return r.param
  end

  function M.cycle(page, r, sends)
    local k, l = key(page, r), list(page)
    local cur, at = active(page, k, sends), 0
    for i, n in ipairs(l) do if n == cur then at = i end end
    sends[k] = math.tointeger(l[at % #l + 1])
    return sends[k]
  end

  local PCOL = { volume = "#00FF33", pan = "#FFD500", send1 = "#00F7FF", send2 = "#4D7CFF", send3 = "#C05CFF", send4 = "#FF4DA6" }
  function M.color(map, r, param)
    local t, c = map.colors or {}, r.color
    if c == "param" then c = t[param] or PCOL[param] or "" else c = t[c] or c end
    return tonumber(c:match("^#(%x%x%x%x%x%x)$") or "", 16)
  end

  local BAR = { align = "left", recMaster = "M", recStems = "T", recBoth = "TM", recPlace = "before",
    mixer = "off", qlink = "stay", seconds = 2, format = "{name} {param} {value}" }
  local TITLE_MAX = 24
  local function ascii(s) return (tostring(s or ""):gsub("[^\32-\126]", "?")) end
  local function trim(s) return (s:gsub("^ +", ""):gsub(" +$", "")) end

  function M.titleBar(map, page)
    local t = {}
    for k, d in pairs(BAR) do
      local v = page.titleBar and page.titleBar[k]
      if v == nil and map.titleBar then v = map.titleBar[k] end
      if v == nil then v = d end
      t[k] = v
    end
    return t
  end

  local function cutName(name, len)                         -- "Submix 1" in 5 characters is "Subm1"
    local w, n = name:match("^(.-)%s*(%d+/?%d*)$")
    if #name > len and w and #n < len then return trim(w:sub(1, len - #n)) .. n end
    return trim(name:sub(1, math.max(0, len)))
  end

  local PSHORT = { volume = "Vol", pan = "Pan", send = "Snd", mute = "Mute", solo = "Solo" }
  function M.paramShort(map, key)
    local n = key:match("^send(%d)$")
    local k = n and "send" or key
    return (map.params and map.params[k] or PSHORT[k] or "") .. (n or "")
  end

  function M.titleValue(tb, room, v)                        -- a long name gives way to the value
    local function size(s) return #s + select(2, s:gsub("\1", "")) * ((v.max or 1) - 1) end
    local function make(n)
      local s = tb.format:gsub("{([%w_]+)}", function(k) return k == "name" and n or tostring(v[k] or "") end)
      return trim((s:gsub("[^\1\32-\126]", "?"):gsub(" +", " ")))
    end
    local name = ascii(v.name)
    local s = make(name)
    if size(s) > room then s = make(cutName(name, #name - (size(s) - room))) end
    while size(s) > room do s = s:sub(1, -2) end
    return s
  end

  function M.recTag(tb, stems, master)
    return ascii(stems and master and tb.recBoth or stems and tb.recStems or master and tb.recMaster or "")
  end

  function M.titleLine(tb, text, tag)
    if tag == "" then return text:sub(1, TITLE_MAX) end
    if tb.recPlace == "after" then return text:sub(1, TITLE_MAX - #tag - 1) .. " " .. tag end
    return (tag .. " " .. text):sub(1, TITLE_MAX)
  end

  function M.recLabel(source, abbr)
    local w = ascii((abbr or ABBR).record)
    local n = source.type == "output" and tostring(math.tointeger(2 * source.index - 1)) or ""
    return w:sub(1, 4 - #n) .. n
  end

  function M.title(page, sends)
    return (page.title:gsub("{send}", tostring(active(page, page.id .. "/page", sends))):gsub("[^\32-\126]", "?"))
  end

  function M.default()
    local pages = {}
    local function page(n, title, short, param, ...)        -- ... = { type, first encoder, how many }
      local p, a = { id = "d" .. n, e16page = n, title = title, short = short, slots = {} }, { action = "toggleMinMax" }
      if param == "volume" then a = { action = "toggleMute" } elseif param == "pan" then a = { action = "setValue", value = 0.5 } end
      for _, c in ipairs({ ... }) do
        for i = 1, c[3] do
          local s = { e16 = c[2] + i - 1, source = { type = c[1], index = i } }
          if param then
            local rec = param == "volume" and (c[1] == "output" and "recMaster" or c[1] == "return" and i == 4 and "recStems")
            s.turn, s.press, s.hold = { param = param }, a, { action = rec or "none" }
          end
          p.slots[#p.slots + 1] = s
        end
      end
      pages[#pages + 1] = p
      return p
    end
    local t, s, r, o = { "track", 0, 16 }, { "submix", 0, 8 }, { "return", 8, 4 }, { "output", 12, 4 }
    page(13, "VOLUME 1-16", "VOL A", "volume", t).fallback = { type = "qlink", mode = "project2" }
    page(14, "VOLUME MASTER", "VOL M", "volume", s, r, o)
    page(9, "PAN 1-16", "PAN", "pan", t)
    page(10, "PAN MASTER", "PAN M", "pan", s, r, o)
    for n = 1, 4 do page(4 + n, "SEND " .. n, "SND" .. n, "send" .. n, t) end
    for n = 1, 4 do page(n, "SUBMIX SEND " .. n, "SNDB" .. n, "send" .. n, s) end
    for _, q in ipairs({ { 11, "PROJECT 1", "PROJ1", "project1" }, { 12, "PROJECT 2", "PROJ2", "project2" }, { 15, "TRACK", "TRACK", "track" }, { 16, "SCREEN", "SCREEN", "screen" } }) do
      page(q[1], q[2], q[3], nil, { "qlink", 0, 16 }).qlinkMode = q[4]
    end
    return { format = "oxie16-mapping", version = 1, meta = { name = "Default" }, titleBar = { mixer = "turning" }, defaults = {}, colors = {}, pages = pages }
  end

  return M
end)()
-- END src/mapping.lua
-- BEGIN modular_track_name_matching/qjson.lua (JSON decoder)
S.qjson = (function()
  local J = {}
  local ESC = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

  local function fail(s, i, msg) error(string.format("json: %s at position %d", msg, i), 0) end
  local function skip(s, i) return s:find("[^ \t\r\n]", i) or (#s + 1) end

  local parse

  local function parse_string(s, i)
    local out, j = {}, i + 1
    while true do
      local c = s:sub(j, j)
      if c == "" then fail(s, i, "unterminated string") end
      if c == '"' then return table.concat(out), j + 1 end
      if c == "\\" then
        local e = s:sub(j + 1, j + 1)
        if ESC[e] then out[#out + 1] = ESC[e]; j = j + 2
        elseif e == "u" then
          local hex = s:sub(j + 2, j + 5)
          if not hex:match("^%x%x%x%x$") then fail(s, j, "bad \\u escape") end
          local cp = tonumber(hex, 16)
          j = j + 6
          if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j, j + 1) == "\\u" then
            local lo = tonumber(s:sub(j + 2, j + 5), 16)
            if lo and lo >= 0xDC00 and lo <= 0xDFFF then
              cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00); j = j + 6
            end
          end
          if cp < 0x80 then out[#out + 1] = string.char(cp)     -- the scripts of the MPC have no library utf8
          elseif cp < 0x800 then out[#out + 1] = string.char(0xC0 | cp >> 6, 0x80 | cp & 63)
          elseif cp < 0x10000 then out[#out + 1] = string.char(0xE0 | cp >> 12, 0x80 | cp >> 6 & 63, 0x80 | cp & 63)
          else out[#out + 1] = string.char(0xF0 | cp >> 18, 0x80 | cp >> 12 & 63, 0x80 | cp >> 6 & 63, 0x80 | cp & 63) end
        else fail(s, j, "bad escape") end
      else out[#out + 1] = c; j = j + 1 end
    end
  end

  parse = function(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
      local t = {}
      i = skip(s, i + 1)
      if s:sub(i, i) == "}" then return t, i + 1 end
      while true do
        i = skip(s, i)
        if s:sub(i, i) ~= '"' then fail(s, i, "object key expected") end
        local k; k, i = parse_string(s, i)
        i = skip(s, i)
        if s:sub(i, i) ~= ":" then fail(s, i, "':' expected") end
        t[k], i = parse(s, i + 1)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "}" then return t, i + 1 end
        if d ~= "," then fail(s, i, "',' or '}' expected") end
        i = i + 1
      end
    elseif c == "[" then
      local t, n = {}, 0
      i = skip(s, i + 1)
      if s:sub(i, i) == "]" then return t, i + 1 end
      while true do
        n = n + 1
        t[n], i = parse(s, i)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "]" then return t, i + 1 end
        if d ~= "," then fail(s, i, "',' or ']' expected") end
        i = i + 1
      end
    elseif c == '"' then return parse_string(s, i)
    elseif s:sub(i, i + 3) == "true" then return true, i + 4
    elseif s:sub(i, i + 4) == "false" then return false, i + 5
    elseif s:sub(i, i + 3) == "null" then return nil, i + 4
    else
      local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
      if not num or num == "" then fail(s, i, "unexpected character") end
      return tonumber(num), i + #num
    end
  end

  function J.decode(s)
    local v, i = parse(tostring(s), 1)
    i = skip(s, i)
    if i <= #s then fail(s, i, "trailing characters") end
    return v
  end
  return J
end)()
-- END modular_track_name_matching/qjson.lua
-- BEGIN modular_track_name_matching/qmatch.lua (Q-Link layouts)
S.qm = (function()
  local QM = {}

  local MODES = { screen = true, project1 = true, project2 = true, track = true }

  ---------------------------------------------------------------------------- names
  local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

  -- strip a track scope: "Audio 004 (Model)" -> "Model" (same rule as qnrm() in OXIE16.lua; idempotent)
  local function unscope(s)
    s = trim(s)
    local pre, grp = s:match("^(.-)%s*(%b())$")
    if pre and grp and pre:match("%a") and grp:match("%a") then
      return trim(grp:sub(2, -2))
    end
    return s
  end

  -- comparison key: the file may have lost its spaces (mpc.filesystem.Read), so spaces, case,
  -- punctuation and underscores never matter
  function QM.norm(raw)
    return (unscope(raw):upper():gsub("[^A-Z0-9]", ""))
  end
  local norm = QM.norm

  ---------------------------------------------------------------------------- validation
  local function is_int(v, lo, hi) return math.type(v) == "integer" and v >= lo and v <= hi end
  local function is_hex(s) return type(s) == "string" and s:match("^#%x%x%x%x%x%x$") ~= nil end

  function QM.validate(layout)
    local errs = {}
    local function e(path, msg) errs[#errs + 1] = { path = path, msg = msg } end
    if type(layout) ~= "table" then e("", "layout must be an object") return errs end
    if layout.format ~= "oxie16-qlayout" then e("format", 'must be "oxie16-qlayout"') end
    if layout.version ~= 1 then e("version", "must be 1") end
    local groups = layout.colors or {}
    if type(groups) ~= "table" then e("colors", "must be an object") groups = {} end
    for k, v in pairs(groups) do if not is_hex(v) then e("colors." .. tostring(k), "must be #RRGGBB") end end
    if layout.abbreviations ~= nil and type(layout.abbreviations) ~= "table" then e("abbreviations", "must be an object") end
    if type(layout.pages) ~= "table" then e("pages", "must be an array") return errs end
    local seen = {}
    for pi, p in ipairs(layout.pages) do
      local pp = "pages[" .. (pi - 1) .. "]"
      if type(p) ~= "table" then e(pp, "must be an object") goto continue end
      if type(p.id) ~= "string" or p.id == "" then e(pp .. ".id", "required string")
      elseif seen[p.id] then e(pp .. ".id", 'duplicate id "' .. p.id .. '"')
      else seen[p.id] = true end
      if not MODES[p.mode or "screen"] then e(pp .. ".mode", "must be screen, project1, project2 or track") end
      local m = p.match
      local mode = p.mode or "screen"
      if mode == "screen" then
        if type(m) ~= "table" or type(m.anchors) ~= "table" or #m.anchors < 1 or #m.anchors > 4 then
          e(pp .. ".match.anchors", "screen pages need 1 to 4 anchors")
        else
          for ai, a in ipairs(m.anchors) do
            local ap = pp .. ".match.anchors[" .. (ai - 1) .. "]"
            if type(a) ~= "table" or type(a.name) ~= "string" or norm(a.name) == "" then e(ap .. ".name", "required, must contain letters or digits")
            elseif a.at ~= nil and not is_int(a.at, 0, 15) then e(ap .. ".at", "must be an integer 0..15") end
          end
          if m.require ~= nil and m.require ~= "all" and m.require ~= "any" then e(pp .. ".match.require", 'must be "all" or "any"') end
          if m.exclude ~= nil and type(m.exclude) ~= "table" then e(pp .. ".match.exclude", "must be an array of names") end
          if m.min_assigned ~= nil and not is_int(m.min_assigned, 0, 16) then e(pp .. ".match.min_assigned", "must be 0..16") end
        end
      elseif m ~= nil and type(m) ~= "table" then e(pp .. ".match", "must be an object") end
      if p.names ~= nil and type(p.names) ~= "table" then e(pp .. ".names", "must be an array") end
      if p.slots ~= nil and type(p.slots) ~= "table" then e(pp .. ".slots", "must be an array") goto continue end
      local claimed, used = {}, {}
      for si, s in ipairs(p.slots or {}) do
        local sp = pp .. ".slots[" .. (si - 1) .. "]"
        if type(s) ~= "table" then e(sp, "must be an object") goto next_slot end
        local ch = s.e16 ~= nil and s.e16 or (si - 1)
        if not is_int(ch, 0, 15) then e(sp .. ".e16", "must be an integer 0..15")
        elseif used[ch] then e(sp .. ".e16", "E16 slot " .. ch .. " is used twice")
        else used[ch] = true end
        local f = s.from
        if f ~= nil then
          if type(f) ~= "table" then e(sp .. ".from", "must be an object")
          elseif f.index ~= nil then
            if not is_int(f.index, 0, 15) then e(sp .. ".from.index", "must be an integer 0..15")
            elseif claimed[f.index] then e(sp .. ".from.index", "Q-Link " .. f.index .. " is used by two slots")
            else claimed[f.index] = true end
          elseif f.name ~= nil then
            if type(f.name) ~= "string" or norm(f.name) == "" then e(sp .. ".from.name", "must contain letters or digits") end
            if f.nth ~= nil and not is_int(f.nth, 1, 16) then e(sp .. ".from.nth", "must be 1..16") end
          elseif f.dark ~= true then e(sp .. ".from", "needs index, name or dark:true") end
        end
        if s.label ~= nil and (type(s.label) ~= "string" or #s.label > 4) then e(sp .. ".label", "at most 4 characters") end
        if s.color ~= nil then
          if not (is_hex(s.color) or (type(s.color) == "string" and groups[s.color])) then e(sp .. ".color", "#RRGGBB or the name of an entry in colors") end
        end
        ::next_slot::
      end
      ::continue::
    end
    return errs
  end

  ---------------------------------------------------------------------------- compile
  local function hex(s) return tonumber(s:sub(2), 16) end

  function QM.compile(layout)
    local errs = QM.validate(layout)
    local bad = {}
    for _, er in ipairs(errs) do
      local pi = er.path:match("^pages%[(%d+)%]")
      if pi then bad[tonumber(pi) + 1] = true end
    end
    local C = { pages = {}, abbr = {}, groups = {}, settings = layout and layout.settings or {} }
    if type(layout) ~= "table" or type(layout.pages) ~= "table" then return C, errs end
    for g, v in pairs(layout.colors or {}) do if is_hex(v) then C.groups[g] = hex(v) end end
    for k, v in pairs(layout.abbreviations or {}) do if type(v) == "string" then C.abbr[norm(k)] = v end end
    for pi, p in ipairs(layout.pages) do
      if not bad[pi] and type(p) == "table" then
        local cp = { id = p.id, title = p.title, mode = p.mode or "screen", priority = p.priority or 0, order = pi,
                     anchors = {}, exclude = {}, slots = {}, names = {}, seen = {} }
        for i, n in ipairs(p.names or {}) do cp.seen[i - 1] = norm(n) end   -- the 16 names when the layout was made
        local m = p.match or {}
        cp.require = m.require or "all"
        cp.min_assigned = m.min_assigned or 0
        for _, a in ipairs(m.anchors or {}) do cp.anchors[#cp.anchors + 1] = { key = norm(a.name), at = a.at } end
        for _, x in ipairs(m.exclude or {}) do cp.exclude[#cp.exclude + 1] = norm(x) end
        for si, s in ipairs(p.slots or {}) do
          local cs = { e16 = s.e16 ~= nil and s.e16 or (si - 1), label = s.label, hidden = s.hidden == true }
          local f = s.from
          if f == nil then cs.from = { index = cs.e16 }
          elseif f.index ~= nil then cs.from = { index = f.index }
          elseif f.name ~= nil then cs.from = { key = norm(f.name), nth = f.nth or 1 }; cp.names[#cp.names + 1] = cs.from.key
          else cs.from = { dark = true } end
          if s.color ~= nil then cs.color = is_hex(s.color) and hex(s.color) or C.groups[s.color] end
          cp.slots[#cp.slots + 1] = cs
        end
        C.pages[#C.pages + 1] = cp
      end
    end
    return C, errs
  end

  ---------------------------------------------------------------------------- reading + scoring
  -- names[0..15]: raw TargetNames as returned by the API ("" = unassigned)
  function QM.read(names)
    local rd = { keys = {}, by = {}, assigned = 0 }
    for i = 0, 15 do
      local k = norm(names[i] or "")
      rd.keys[i] = k
      if k ~= "" then
        rd.assigned = rd.assigned + 1
        rd.by[k] = rd.by[k] or {}
        rd.by[k][#rd.by[k] + 1] = i
      end
    end
    return rd
  end

  local function score(p, rd)
    if rd.assigned < p.min_assigned then return nil end
    for _, x in ipairs(p.exclude) do if rd.by[x] then return nil end end
    local found = 0
    for _, a in ipairs(p.anchors) do
      local ok
      if a.at ~= nil then ok = rd.keys[a.at] == a.key else ok = rd.by[a.key] ~= nil end
      if ok then found = found + 1 end
    end
    if p.require == "all" and found < #p.anchors then return nil end
    if #p.anchors == 0 and p.mode ~= "screen" then found = 1 elseif found == 0 then return nil end   -- without anchors: for the whole mode
    local cov, tot = 0, #p.names
    for _, k in ipairs(p.names) do if rd.by[k] then cov = cov + 1 end end
    return { ratio = found / math.max(1, #p.anchors), specific = #p.anchors, priority = p.priority,
             coverage = tot > 0 and cov / tot or 0, order = p.order }
  end

  local function better(a, b)                         -- is score a better than score b?
    if not b then return true end
    if a.ratio ~= b.ratio then return a.ratio > b.ratio end
    if a.specific ~= b.specific then return a.specific > b.specific end
    if a.priority ~= b.priority then return a.priority > b.priority end
    if a.coverage ~= b.coverage then return a.coverage > b.coverage end
    return a.order < b.order
  end

  function QM.best(C, rd, mode)
    local bp, bs
    for _, p in ipairs(C.pages) do
      if p.mode == (mode or "screen") then
        local s = score(p, rd)
        if s and better(s, bs) then bp, bs = p, s end
      end
    end
    return bp, bs
  end

  ---------------------------------------------------------------------------- stabiliser
  -- The MPC reports empty or half-loaded names while a bank loads (field log: 16 x "-> (empty)").
  -- A page switch therefore needs the SAME new best page on `stable_reads` consecutive reads, an
  -- all-empty reading never changes anything, and "no page matches" needs `unmatch_reads` reads
  -- with at least `unmatch_min` assigned names.
  function QM.new(C, opts)
    opts = opts or {}
    local st = C.settings or {}
    local M = { C = C, current = nil, cand = nil, n = 0, unm = 0,
                stable = opts.stable_reads or st.stable_reads or 2,
                unmatch = opts.unmatch_reads or st.unmatch_reads or 4,
                unmatch_min = opts.unmatch_min or st.unmatch_min or 4 }
    function M:update(names, mode)
      local rd = QM.read(names)
      self.reading = rd
      if rd.assigned == 0 then return self.current, false end
      local best = QM.best(self.C, rd, mode)
      if best == self.current then self.cand, self.n, self.unm = nil, 0, 0 return self.current, false end
      if best then
        self.unm = 0
        if best == self.cand then self.n = self.n + 1 else self.cand, self.n = best, 1 end
        if self.n >= self.stable then self.current, self.cand, self.n = best, nil, 0 return best, true end
        return self.current, false
      end
      self.cand, self.n = nil, 0
      if rd.assigned >= self.unmatch_min then self.unm = self.unm + 1 end
      if self.unm >= self.unmatch and self.current ~= nil then self.current, self.unm = nil, 0 return nil, true end
      return self.current, false
    end
    function M:reset() self.current, self.cand, self.n, self.unm = nil, nil, 0, 0 end
    return M
  end

  ---------------------------------------------------------------------------- resolve
  -- Result: slots[ch] for every E16 channel 0..15:
  --   src    = MPC Q-Link index to bind the encoder to (nil = dark channel)
  --   label  = fixed label from the layout or nil (use the automatic abbreviation)
  --   color  = 0xRRGGBB or nil (use the automatic group colour)
  -- A Q-Link claimed by an explicit slot is withdrawn from the identity defaults of the other channels.
  function QM.resolve(C, page, rd)
    local out = { slots = {}, claimed = {}, missing = {} }
    local explicit = {}
    for _, s in ipairs(page.slots) do
      local src
      if s.from.index ~= nil then src = s.from.index
      elseif s.from.key ~= nil then
        local list = rd.by[s.from.key]
        src = list and list[s.from.nth] or nil
        if src == nil then out.missing[#out.missing + 1] = s.from.key end
      end
      -- label and colour belong to the parameter: another one at the same place keeps its automatic look
      local was = src and page.seen[src] or ""
      local same = was == "" or was == rd.keys[src]
      explicit[s.e16] = { src = (not s.hidden) and src or nil, label = same and s.label or nil, color = same and s.color or nil, hidden = s.hidden }
      if src ~= nil then out.claimed[src] = true end
    end
    for ch = 0, 15 do
      if explicit[ch] then out.slots[ch] = explicit[ch]
      elseif out.claimed[ch] then out.slots[ch] = { src = nil }          -- its Q-Link now lives on another channel
      else out.slots[ch] = { src = ch } end
    end
    return out
  end

  function QM.label(C, raw) return C.abbr[norm(raw)] end

  return QM
end)()
-- END modular_track_name_matching/qmatch.lua

local function log(s) if print then pcall(print, "[" .. NAME .. "] " .. s) end end

-- v1.5.0 MODE SYNC: switching the E16 page also switches the MPC's Q-Link
-- mode. The Lua API can neither read nor switch the mode (Sidekick's device
-- finding, ours too). S.link asks the MPC itself through the library
-- (tools/mpclib). Only where that does not work (an MPC OS
-- the library does not know) the command travels as one line in the Sidekick
-- add-in's shared folder: "<seq> qlink mode <n>" appended to
-- /dev/shm/mpc-sidekick/panel-cmd (S.side). The add-in inside the MPC app
-- reads the file and injects the panel MIDI itself; without it the append
-- fails, we log once and the mode simply stays manual -- the mixer never
-- breaks. Mode numbers are the add-in's overlay tiles (Sidekick
-- API-CONTRACT): 4 Project 1, 5 Track, 12 Project 2, 15 Screen. The
-- "Project" panel note 0x3b CYCLES Project 1 -> Project 2 (QEMU
-- finding), so the add-in anchors its Project switch on the non-cycling
-- Track note first -- our side only states the target.
local QMODE = { [11] = 4, [12] = 12, [15] = 5, [16] = 15 }
local SYNC_DIR = "/dev/shm/mpc-sidekick"   -- the add-in's tmpfs folder (installed with Sidekick)
local syncMiss = nil                       -- the last failure note
do
  local K = { sel = -1, tries = 0, at = 0, ids = {} }      -- K.on = the MPC can be asked directly, K.off = it cannot, neither = not known yet
  S.link = K
  -- the names of the library -> the numbers of QMODE and the add-in
  local MODE = { screen = 15, project1 = 4, project2 = 12, track = 5, padScene = 6, padParameter = 14, trackFx = 13, midi = 7,
    volume = 1, pan = 9, send1 = 2, send2 = 10, send3 = 3, send4 = 11, stepSequencer = 8 }
  local NAME, WHAT = {}, { [""] = "setLearn", add = "setAdd", range = "setRange" }
  for n, m in pairs(MODE) do NAME[m] = n end
  local todo = {}
  local function change(c) return S.lib[c[1]](c[2], c[3], c[4]) end
  function K.mode()                                        -- the Q-Link mode of the MPC (the numbers of QMODE), nil = not known
    local st = K.on and S.lib.qlinks()
    return st and MODE[st.mode] or nil
  end
  function K.status()                                      -- LEARN and the assignments of the selected Q-Link, nil = not known
    local l = S.lib.qlinks(K.sel)
    if not l then return nil end
    local t = l.targets
    local st = { mode = MODE[l.mode], learn = l.learn, add = l.add, range = l.range, beh = l.behaviour, clear = t ~= nil, q = t and K.sel or nil, all = {}, n = 0, sig = "" }
    K.ids = t or {}
    for n, x in ipairs(t or {}) do
      st.all[n] = x and x.id
      if x then st.n = st.n + 1 end
      st.sig = st.sig .. (x and x.id or "-") .. "\n"
    end
    return st
  end
  function K.run(line)                                     -- the commands of the add-in; done one a tick, from the timer
    local m = tonumber(line:match("^qlink mode (%d+)$"))
    if m then
      m = NAME[math.tointeger(m)]
      if m then todo[#todo + 1] = { "setMode", m } end
      return m ~= nil
    end
    local a, b = line:match("^qlink learn (%S+) ?(.*)$")
    if a == "on" or a == "off" then a, b = "", a end
    if WHAT[a] then todo[#todo + 1] = { WHAT[a], b == "on" }
    elseif a == "behaviour" then todo[#todo + 1] = { "setBehaviour", b }
    elseif a == "select" then K.sel = tonumber(b) - 1
    elseif a == "remove" then
      local q, t = b:match("^(%d+) (%d+)$")
      q, t = math.tointeger(q), math.tointeger(t)
      if K.ids[t] ~= nil then todo[#todo + 1] = { "removeTarget", q - 1, t, K.ids[t] and K.ids[t].param } end
    else return false end
    return true
  end
  function K.flush() while todo[1] do change(table.remove(todo, 1)) end end
  function K.step()
    if K.off then return end
    if K.on then
      local c = table.remove(todo, 1)
      local r = c and change(c)
      if c and r ~= 1 then log(string.format("Q-Links: %s %s refused (%s)", c[1], tostring(c[2]), tostring(r))) end
      return
    end
    if tick < K.at or tick % 5 ~= 0 then return end
    local there, no = S.lib.open()
    local l, r, why = S.lib.qlinks()
    if r == -2 then return end                             -- it is still looking for the engine
    if l then
      K.on = true
      log("Q-Links: mode and LEARN work without Sidekick, the MPC is in mode " .. tostring(l.mode))
      if K.pend then S.sendMode(K.pend) end
    else
      K.tries, K.at = K.tries + 1, tick + 500              -- the engine may not be ready yet
      K.off = not there or r == 0 and why == 2 or K.tries > 5
      if K.off then log("Q-Links: only with the Sidekick add-in (" .. (no or "reason " .. r .. "/" .. why) .. ")") end
    end
    K.pend = nil
  end
end
function S.side(line)                                -- one line for the add-in, true = written
  if S.link.on then return line ~= nil and S.link.run(line) end
  if not S.lib.open() or not line then return false end
  -- <seq> <line>, the add-in runs what is above the highest number it had; it looks at 32 lines
  local path, t, seq = SYNC_DIR .. "/panel-cmd", {}, 0
  for l in (S.lib.read(path) or ""):gmatch("[^\n]+") do
    t[#t + 1] = l
    seq = math.max(seq, math.tointeger(tonumber(l:match("^%d+"))) or 0)
  end
  t[#t + 1] = seq + 1 .. " " .. line
  return S.lib.write(path, table.concat(t, "\n", math.max(1, #t - 31)) .. "\n")
end
local function sendMode(m)
  S.side()
  S.link.pend = m                                          -- if it cannot be sent yet
  if not S.link.on and not S.lib.open() then
    if syncMiss ~= "lib" then syncMiss = "lib"; log("mode sync: " .. S.lib.why .. ", the mode stays manual") end
    return
  end
  local ok = S.side("qlink mode " .. m)
  if ok then S.link.pend = nil end
  S.mp.qmode, S.mp.modeAt = m, tick
  log(string.format("V143 diag: sendMode qlink mode %s (page %d, tick %d, %s ok=%s)", tostring(m), cur, tick, S.link.on and "direct" or "Sidekick", tostring(ok)))
  if ok then
    if syncMiss ~= nil then log("mode sync: available again"); syncMiss = nil end
  elseif syncMiss ~= "cmd" then
    syncMiss = "cmd"
    log("mode sync: panel-cmd append failed (Sidekick add-in installed?), the mode stays manual")
  end
end
S.sendMode = sendMode

local function callm(t, name, ...)
  if t == nil then return false end
  local okf, f = pcall(function() return t[name] end)
  if not okf or type(f) ~= "function" then return false end
  local ok, r = pcall(f, ...)
  if ok then return true, r end
  local ok2, r2 = pcall(f, t, ...)
  if ok2 then return true, r2 end
  return false, r
end

local function getv(p)
  if p == nil then return nil end
  local ok, v = pcall(function() return p.value end)
  if ok then return v end
  return nil
end

local function setv(p, v)
  if p == nil then return false end
  return (pcall(function() p.value = v end))
end

-- v1.4.0: ONE coordinate space, counted from the BOTTOM-left -- E16 channel
-- k IS API index k (channel 0 = the bottom-left knob = its display cell and
-- its ring; the stock launcher drives encoders and rings bottom-up like its
-- encoder ids, the scene mirrors the cells). The old EROT mirror table (the v1.3.x display
-- calibration) is gone. The API still enumerates its pages BOTTOM-UP
-- (field-probed post-v1.1.1: index 0..3 = the bottom row, the next four
-- above, reading left to right), which now matches the channel order
-- exactly, so ql(), prop(), track() and trackColour() all use the channel
-- index directly.
-- bank B (v1.4.3): the resolved submix / return / master slots. ONE resolve
-- per session (lazy, at the first bank-B access), straight from masterTracks
-- -- but the slots are IDENTIFIED BY TYPE, never by index: the v1.4.1 fixed
-- layout (0..7 submixes, 8..11 returns, 12..15 outputs) came from ONE probe
-- and turned out PROJECT-DEPENDENT: with 27 normal tracks the outputs were
-- not where the probe said (a field finding: the last two normal tracks sat
-- in their place -- no fixed track count can hold).
-- The types hold instead: returns = "Send", outputs = "Output" (both
-- field-probed), submixes = "Submix" (assumed; IsTrackMaster() as the
-- pcall-guarded fallback for unknown types). Normal tracks that spill into
-- the table match nothing and are skipped, so ANY track count resolves.
-- The counts are fixed on the device (field-probed: 8 submixes,
-- 4 returns, 16 master/output tracks, Out 1/2..31/32): the scan keeps up
-- to 16 outputs, the top row on VOL B shows the first four. Returns and
-- outputs carry no sends (field-probed): slot() keeps their SND B
-- channels dark, like the outputs' pan/sends everywhere.
-- One compact layout dump rides along in the log -- if the counts ever come
-- out wrong again it holds the exact indices, types and names.
-- masterTracks is 0..127 (open-mpc api-reference); count it via
-- GetCount()/SizeMasterTracks()/Count when the API offers them, else scan
-- to the first empty slot (the table is an array)
local SUBS, RETS, MASTS, bDone = {}, {}, {}, false
local bTries, bLast = 0, -100000
local function resolveB(force)
  if bDone and not force then return end
  -- COLD-START RACE (device-verified): a resolve that runs before the
  -- project finished loading sees only placeholder tracks (all
  -- "Drum[sol.]", 0 submixes); latching that empty result kept the VOL B
  -- names and the submix/return VU dead for the whole session (wMax
  -- capped at 15, mapped=x+0). An empty resolve no longer latches: it
  -- retries at most every 250 ticks (~5 s; the timer drives it) and
  -- latches only on a usable result (#SUBS + #RETS > 0) or after 120
  -- tries (~10 min), so a genuinely submix-less project still settles.
  if not force and tick - bLast < 250 then return end
  bLast, bTries = tick, bTries + 1
  SUBS, RETS, MASTS = {}, {}, {}
  local n = nil
  pcall(function() n = mpc.tracks.masterTracks.GetCount() end)
  if type(n) ~= "number" or n <= 0 then
    pcall(function() n = mpc.tracks.SizeMasterTracks() end)
  end
  if type(n) ~= "number" or n <= 0 then
    pcall(function() n = mpc.tracks.masterTracks.Count end)
  end
  if type(n) ~= "number" or n <= 0 then n = 128 end
  if n > 128 then n = 128 end
  local dump, seen = {}, false
  for i = 0, n - 1 do
    local ok, mt = pcall(function()
      return mpc.tracks.masterTracks and mpc.tracks.masterTracks[i]
    end)
    if not ok or mt == nil then
      if seen then break end          -- the array ended: nothing lives past the first hole
    else
      seen = true
      local ty = nil
      pcall(function() ty = mt.GetType and mt.GetType() or mt.Type end)
      if type(ty) == "table" then ty = getv(ty) end
      ty = tostring(ty or "?")
      local nm = nil
      pcall(function() nm = mt.Name end)
      nm = tostring((type(nm) == "table" and getv(nm)) or nm or "?")
      if #dump < 40 then
        dump[#dump + 1] = i .. "=" .. ty .. "[" .. nm:gsub("%s", ""):sub(1, 4) .. "]"
      end
      if ty == "Send" and #RETS < 4 then RETS[#RETS + 1] = mt
      elseif ty == "Output" and #MASTS < 16 then MASTS[#MASTS + 1] = mt
      elseif ty == "Submix" and #SUBS < 8 then SUBS[#SUBS + 1] = mt
      elseif ty ~= "Send" and ty ~= "Output" and #SUBS < 8 then
        local isM = false              -- unknown type: ask the API before giving up
        pcall(function()
          isM = mpc.tracks.IsTrackMaster and mpc.tracks.IsTrackMaster(nm)
        end)
        if isM == true then SUBS[#SUBS + 1] = mt end
      end
    end
  end
  -- The submixes can be there before the outputs: then the mixer had no outputs to choose until the next start. So all of
  -- them have to be there, or two scans in a row have to find the same.
  local found = #SUBS .. " " .. #RETS .. " " .. #MASTS
  local whole = #SUBS + #RETS > 0 and #MASTS > 0
  if whole and (#SUBS == 8 and #RETS == 4 and #MASTS == 16 or found == S.foundB) or bTries >= 120 then bDone = true end
  S.foundB = found
  -- quiet retries: the full dump only on try 1, on the deciding try and
  -- every 24th try in between
  if bTries == 1 or bDone or bTries % 24 == 0 then
    log("bank B masterTracks (" .. n .. " slots): " .. table.concat(dump, " "))
    log(string.format("bank B: %d submixes, %d returns, %d masters resolved",
      #SUBS, #RETS, #MASTS))
    if #MASTS > 4 then
      log(string.format("bank B: %d outputs resolved -- the top row shows the first 4", #MASTS))
    end
    if #SUBS == 0 then
      log("bank B: no submix resolved -- send the layout line above")
    elseif bTries > 1 then
      log("bank B: submixes resolved on retry " .. bTries .. " (the project loaded late)")
    end
  end
end
-- every 250 ticks: are they still what we found? Another project may have them in other places
function S.checkB()
  local function is(o, want)
    local ok, ty = pcall(function() return o.GetType and o.GetType() or o.Type end)
    local okN, nm = pcall(function() return getv(o.Name) end)
    return ok and tostring(type(ty) == "table" and getv(ty) or ty) == want and okN and tostring(nm or "") ~= ""
  end
  if not bDone or bTries >= 120 then return end
  if is(MASTS[1], "Output") and is(MASTS[#MASTS], "Output") and (not RETS[1] or is(RETS[1], "Send")) then return end
  bDone, S.foundB = false, nil
  log("bank B: the outputs are not where they were, looking again")
end
-- the track object behind E16 channel k (0-based) on the CURRENT page
local function slot(k)
  local d = pgd(cur)
  if d.map then return S.mp.obj(k) end
  local j = k                             -- one space: channel k = API index k (bottom-up)
  if d.bank ~= 2 then
    local ok, t = pcall(function() return mpc.tracks.normalTracks[j] end)
    return ok and t or nil
  end
  resolveB()
  if j < 8 then return SUBS[j + 1]         -- the bottom two rows: the submixes
  elseif j < 12 then
    -- returns have volume and pan but NO sends (field-probed): the
    -- SND B pages leave the third row dark, like the outputs
    if d.prop and d.prop:sub(1, 4) == "Send" then return nil end
    return RETS[j - 7]                       -- the third row: the returns
  end
  -- the top row: the first 4 outputs, on VOLUME B (volume) and PAN B (pan;
  -- v1.4.4 field request: the master outs were missing on PAN B while VOL B
  -- had them -- the v1.3.1 "masters have no pan" was an
  -- assumption, never probed; the pcall-guarded write stays safe either
  -- way). SEND B keeps them dark: outputs carry no sends (field-probed).
  if d.master or d.prop == "Pan" then return MASTS[j - 11] end
  return nil                                 -- SEND B: the output channels stay dark
end
local function prop(i, name)
  local t = slot(i)
  if t == nil then return nil end
  local ok, p = pcall(function() return t[name] end)
  if ok then return p end
  return nil
end

local function popupOpen()
  local v
  pcall(function() v = mpc.engineMode.CurrentPopup.value end)
  return v ~= nil and not CFG.noPopup[tostring(v)]
end

local function q(v)                                  -- property value 0..1 -> 0..16383
  if type(v) ~= "number" then return 0 end
  local x = math.floor(v * FULL + 0.5)
  if x < 0 then return 0 elseif x > FULL then return FULL end
  return x
end

local function label(name)                           -- 4 characters: "Plugin 001" -> "P1", otherwise the first 4
  name = tostring(name or "")
  local w, n = name:match("^(%a+)%s+(%d+)$")
  local s
  if w then
    s = w:sub(1, 1) .. tostring(tonumber(n))
  else
    s = name:gsub("%s", "")
    s = s:gsub("[^\32-\126]", "?")
  end
  s = s:sub(1, 4)
  return s .. string.rep(" ", 4 - #s)
end

-- Track colour: the RGB goes to the E16 directly (CC 12..14, channels >> 1);
-- no palette mapping, so the ring shows exactly the MPC's track colour.
-- The Colour *property* does not follow runtime colour changes, but
-- mpc.tracks.GetTrackColour(trackName) does (open-mpc COMMUNITY C13); the
-- property stays as a fallback. Called with the track name, not an index.
local function trackColour(i)
  local c
  if slot(i) == nil then return 0 end      -- no object behind this channel (a bank-B slot that did not resolve): dark
  local n = getv(prop(i, "Name"))
  if type(n) == "string" and n ~= "" then
    local ok, tc = callm(mpc.tracks, "GetTrackColour", n)
    if ok and type(tc) == "number" then c = tc end
  end
  if type(c) ~= "number" then c = getv(prop(i, "Colour")) end
  if type(c) ~= "number" then c = DEFCOL end
  if CFG.colMap[c] then c = CFG.colMap[c] end
  return c
end


local sent, sentFail = 0, 0                    -- diagnostics: CCs sent / SendMIDICC calls that failed
local wireCC = 0                              -- CCs sent since the current tick / MIDI callback began: a
                                              -- 13-CC stream may only leave on an EMPTY wire
                                              -- (a text push riding a stream tick dies: the E16 would keep
                                              -- the stale matched pair "=DADSR" while the engine stands at
                                              -- ONE-SHOT)

local function cc(ch, num, val)
  wireCC = wireCC + 1                         -- every send attempt occupies the wire for this tick
  local m = S.midiOut
  if not m then sentFail = sentFail + 1 return end
  local ok = callm(m, "SendMIDICC", ch, num, val, CFG.port)     -- verified signature: (channel, cc, value, outputIndex)
  if ok then sent = sent + 1 else sentFail = sentFail + 1 end
end

local function sendRecState()
  local bits = 0
  if S.rec and S.rec.active then bits = bits | 1 end
  if S.stem and S.stem.active then bits = bits | 2 end
  cc(15, CCREC, bits)
  if S.mp.pages[cur] and S.mp.page then S.mp.rec() end   -- there the title carries the mark
end

local function sendVal(ch, x)                        -- 14-bit value as a CC pair, lo last
  cc(ch, 10, x >> 7)
  cc(ch, 11, x & 127)
end

local function sendName(ch, s)                       -- 4 chars as CC 0..3
  s = tostring(s or "    ")
  for k = 1, 4 do cc(ch, k - 1, s:byte(k) or 32) end
end

local function sendText(ch, s)                       -- Q page value text as CC 5..8
  s = tostring(s or "    ")
  for k = 1, 4 do cc(ch, 4 + k, s:byte(k) or 32) end
end

-- ---------------------------------------------------------------- Q-Links (Q page)
-- qlinks[0..15]: TargetName and ValueString are properties; GetPosition/Touch/Twist are functions. Twist wraps at the
-- ends and GetPosition lags one change (open-mpc FINDINGS 26), so every turn is clamped: delta = target - GetPosition().
-- The unit of a position is not documented: values above 1.5 are taken as 0..127, otherwise as 0..1 (see the log).
local qdbg = 0
local Q = {}                                     -- ALL per-Q-Link state, one field per former parallel array
for _, f in ipairs({ "qp", "qtxt", "qname", "qkey", "qmax", "lastTog",
  "qenum", "qbcAt", "qhold", "qevAt", "qdbgl", "qbsend", "qvsrc",
  "qfullAt", "qvalAt", "qvalPend", "qvalFresh", "qtextPend", "qnamePend",
  "qen2", "qen2p", "qen2t", "qen2o", "qen2x", "qcolv", "qasg", "qlastp", "src" }) do Q[f] = {} end
local hyb = {}               -- v1.5.1: per channel 0..15, true = this VOL A cell mirrors its srcPage (PROJECT 2 since V157) Q-Link slot (VOL A only, cleared on page leave)
-- Field docs, all per Q-Link (Q.<name>[k], k = 0..15); the native binding
-- applies every turn, so what remains is READBACK and PUSH state only:
--   qp/qtxt/qname = the cached positions / value texts / target names
--   qkey = the name word its colour group is keyed on, qcolv = its resolved colour
--   qmax = detected scale (applyToggle's whole-range twist), qlastp = two-poll ring agreement
--   lastTog = last push/turn toggle (debounce), qhold = keep the lagged MPC text off the display
--   qenum = a settled text other than on/off marks a multi-value parameter (no push toggle)
--   qbcAt = bank change tick (guards the enum detection), qevAt = last bound turn (ring follows while fresh)
--   qdbgl = last debug sentinel, qbsend = re-push the ring past the E16 echo window
--   qvsrc = how the value string was read ("prop"/"func")
--   qfullAt/qvalAt = last tick a full name / a full value text was sent (rate limit)
--   qvalPend/qvalFresh/qtextPend/qnamePend = the LONE stream flushes after a sweep end
--   qen2 = the AUTO SCROLL enum is active, qen2p = a set is pending, qen2t = its verify
--   tick, qen2x = the expected text, qen2o = the old state (rollback on an inert set)
--   qasg = true/false whether the Q-Link is assigned at all; nil before the first read
--   behaves as assigned. applyToggle ignores unassigned Q-Links.
local lastTurn = nil        -- the last turned Q-Link: the E16 title shows its value, the sweep refreshes the full text
local qdbg2At = -100        -- log throttle: the full-value diagnostic of the title slot

local function ql(i)
  i = S.mp.qof[i] or i                       -- a mapped page or a Q-Link layout may put any Q-Link on encoder i
  if i < 0 then return nil end               -- a place the layout leaves empty
  local ok, q = pcall(function() return mpc.controlSurface.qlinks[i] end)  -- one space: channel = API index
  if ok then return q end
  return nil
end

local qsN, qsNext = 0, 0    -- pending re-pushes of the Q-page state (after a page entry) and the next tick of one

-- Name abbreviations: HORIZONTAL->H, VERTICAL->V, PLUGIN->P,
-- MACRO->M, CURRENT->CUR, TRACK->T, VOLUME->Vol, INSTRUMENT->Ins, TIME CORRECT->Tc,
-- TIME DIVISION->TD, START->ST, END->E, ATTACK->ATK, DECAY->DEC, SUSTAIN->SUS,
-- RELEASE->REL, CUTOFF->CUT, RESONANCE->RES, FILTER->FLT, EFFECT->FX, SEQUENCE->SEQ,
-- PROGRAM->PRG. NEVER abbreviated: ZOOM, SCROLL, PLAYHEAD,
-- SWING, SEND, LEVEL, PAN and LOOP (labels keep "8", the title keeps LOOP spelled
-- out). Applied to the 4-character slot labels and the title name; matched
-- case-insensitively on word boundaries, glued CamelCase names are split
-- (ChorusI -> Chorus I). No "-" joiners. Abbreviations are
-- CamelCase themselves (Ch I, ChDr, Vol); CHORUS (like LOOP)
-- stays spelled out in the title. By-name matching and the
-- journal keep the RAW TargetName.
local SUBST = {
  { "time correct", "Tc" }, { "time division", "Td" },
  { "vertical", "V" }, { "horizontal", "H" }, { "loop", "8" }, { "time", "T" },
  { "start", "St" }, { "end", "E" }, { "plugin", "P" }, { "macro", "M" },
  { "current", "Cur" }, { "track", "T" }, { "volume", "Vol" },
  { "instrument", "Ins" }, { "sample", "Spl" }, { "osc", "~" }, { "attack", "Atk" }, { "decay", "Dec" },
  { "sustain", "Sus" }, { "release", "Rel" }, { "cutoff", "Cut" },
  { "resonance", "Res" }, { "filter", "Flt" }, { "effect", "Fx" },
  { "sequence", "Seq" }, { "program", "Prg" },
  -- Ev not Env (env reads badly), compounds included
  -- (Env1 -> Ev1, the boundary check treats digits as word end);
  -- arpeggiator before arpeggio like time correct before time. Every
  -- abbreviation is CAMEL CASE (Ch I, ChDr, Vol). Words of 4 letters or
  -- less never get a sub: they
  -- fit anyway.
  { "envelope", "Ev" }, { "env", "Ev" }, { "chorus", "Ch" },
  { "noise", "Noi" }, { "glide", "Gli" }, { "unison", "Uni" },
  { "arpeggiator", "Arp" }, { "arpeggio", "Arp" }, { "pitch", "Pit" },
  { "global", "Glb" },
}
local TITLES = {}                                    -- same words, but LOOP, CHORUS, TRACK and OSC stay spelled out
for _, kv in ipairs(SUBST) do
  if kv[1] ~= "loop" and kv[1] ~= "chorus" and kv[1] ~= "track" and kv[1] ~= "osc" then TITLES[#TITLES + 1] = kv end
end
local function shortname(s, sub)
  s = tostring(s or "")
  -- a lower-case letter followed by an upper-case one is a word
  -- break (ChorusI -> Chorus I, EnvMod -> Env Mod), so the display gets its
  -- spaces even when the plugin names are glued together
  s = s:gsub("(%l)(%u)", "%1 %2")
  local out, i, n = {}, 1, #s
  while i <= n do
    local m = nil
    for _, kv in ipairs(sub) do
      local kw, ab = kv[1], kv[2]
      local before = i == 1 or not s:sub(i - 1, i - 1):lower():match("%a")
      local after = (i + #kw > n) or not s:sub(i + #kw, i + #kw):lower():match("%a")
      if before and after and s:sub(i, i + #kw - 1):lower() == kw then
        m = ab
        i = i + #kw
        break
      end
    end
    if not m then m = s:sub(i, i); i = i + 1 end
    out[#out + 1] = m
  end
  return table.concat(out)
end
local function subname(s) return shortname(s, SUBST) end   -- compact slot labels
local function titlename(s) return shortname(s, TITLES) end -- title: spaces kept, LOOP stays

-- Track-scoped parameters report their TargetName as "Track Name (Param)"
-- -- the parenthesised tail is the parameter, the prefix is the track it
-- sits on (Amp insert on track "Audio 004": "Audio 004 (Model)"). The display
-- paths (labels, theme keys, title) strip to the parameter; by-name matching
-- and the journal keep the RAW name, as ever. The strip needs a
-- letter in prefix and group (a name that is only "(%)" is a unit, not a
-- track scope) and takes the LAST balanced group, so track names that carry
-- parentheses of their own ("Pad (Lead) (Tune)" -> "Tune") stay correct.
local function qnrm(s)
  s = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local pre, grp = s:match("^(.-)%s*(%b())$")
  if pre and grp and pre:match("%a") and grp:match("%a") then
    return (grp:gsub("^%(", ""):gsub("%)$", ""):gsub("^%s+", ""):gsub("%s+$", ""))
  end
  return s
end

local function qlabel(name)
  -- keep the spaces while the words fit into the 4 characters
  -- (Ch I, 8 St, Ev 1); only compact when the spaced form would overflow
  local s = subname(name)
  if #s > 4 then s = s:gsub("%s", "") end
  s = s:gsub("[^\32-\126]", "?"):sub(1, 4)
  return s .. string.rep(" ", 4 - #s)
end

-- a page whose names ALL start with the same word (the sampler
-- page: SAMPLE DECAY, SAMPLE RELEASE, ...) cuts that word off the ENCODER
-- LABELS -- the shared word is the page's identity, the slot shows what the
-- parameter IS. The TITLE keeps the full name. The word boundary is the same
-- CamelCase split shortname uses; a name that consists of the prefix alone
-- keeps its label
local function cutPrefix(s, pw)                     -- pw: the lower-cased prefix word
  local sp = tostring(s or ""):gsub("(%l)(%u)", "%1 %2")
  local w = sp:match("^%s*(%S+)")
  if w and w:lower() == pw then
    local rest = sp:sub(#sp - #(sp:gsub("^%s+", "")) + #w + 1):gsub("^%s+", "")
    if rest ~= "" then return rest end
  end
  return s
end

-- thematic Q-Link colours: fixed row colours are
-- meaningless on plugin pages, every plugin lays its parameters out
-- differently. Parameters that belong together share a word of their raw
-- name, and the word is FOUND, not stored: all 16 raw names are tokenised
-- (CamelCase and letter/digit boundaries count as word breaks). A DIGIT in a
-- name is the sibling index, and the ORTHOGRAPHY identifies the group.
-- If EVERY digit-bearing name of the page ends on the SAME
-- digit, that digit is the page's CONTEXT (OPX-4 envelope pages: every name
-- ends on the envelope's number, and every envelope page works the same)
-- and gets STRIPPED: the family is the name before it, the words up to the
-- first digit (Attack Curve4 -> "attack", like Attack4; Decay1 Curve4 ->
-- "decay1", like Decay14 -- the two-digit families stay distinct from the
-- one-digit ones; Sustain4 keeps its own colour, distinct from attack and
-- release). Otherwise:
-- a digit with words AFTER it is part of the family name
-- (Env1 Attack -> "env1", OSC 1 Shape -> "osc1", also when the family is
-- alone on the page). A digit at the END is an index: GLUED to its word
-- (OPX-4: Cut1, Filter1) it forms a compound -- shared families key
-- word+digit (Env1 next to Env1 Attack), lone compounds group by the BARE
-- NUMBER (the 1s one column, the 2s another); a trailing MULTI-digit number
-- is parameter index + page context (OPX-4 envelope page: Decay14 = Decay 1
-- of envelope 4, the whole page IS envelope 4), so the family
-- is the word plus all but the LAST digit, and Decay14 shares its colour
-- with its Decay1Curve4/Decay1Level4 sub-parameters; a SPACED trailing digit
-- (PLUGIN MACRO 1..4) is a member index of the preceding family word, every
-- member shares one colour. Digit-less names key on their most-shared word,
-- counted over digit-less names only (VCF CUTOFF/VCF RES/VCF ENV AMOUNT ->
-- "vcf", Horizontal Zoom/Horizontal Scroll -> "horizontal"). The key is
-- assigned to the groups in FIRST-APPEARANCE order from slot 2 (see
-- qthemeKeys), so group 1 is LIGHT BLUE, group 2 yellow, group 3 red,
-- group 4 LIGHT GREEN, then anything (6..12, wrap to 1 past 12). The same
-- family may show a different colour on a different page. No word list,
-- no AI.
local QPAL = {
  0x00FFFF, 0x0080FF, 0xFFFF00, 0xFF0000,
  0x00FF80, 0x0000FF, 0xFF8000, 0xFF0080,
  0x80FF00, 0x00FF00, 0xFF00FF, 0xFFFFFF,
}
local function qtokens(s)
  local t = {}
  -- CamelCase and letter/digit boundaries are word breaks, a digit splits
  -- off its word (Env1 -> "env","1", Cut1 -> "cut","1"): the group-key logic
  -- re-joins word+digit as the family name, so the digit stays visible here
  s = tostring(s or ""):gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"):gsub("(%d)(%a)", "%1 %2")
  for w in s:gmatch("%S+") do t[#t + 1] = w:lower() end
  return t
end
local function qthemeKeys()                        -- recompute the 16 group keys from the raw names
  -- everything here counts in the MPC's own order, i = Q-Link: a parameter keeps its colour wherever a layout puts it
  local toks, raws, keys = {}, {}, {}
  for i = 0, 15 do
    local okq, q = pcall(function() return mpc.controlSurface.qlinks[i] end)
    if not okq then q = nil end
    local nm = getv(q and q.TargetName)
    if nm == nil or nm == "" then nm = select(2, callm(q, "GetTargetName")) end
    nm = qnrm(nm)                                 -- track scope off: "Audio 004 (Model)" -> "Model"
    raws[i] = tostring(nm or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- assigned iff either name source answers OR a value text exists (the
    -- empty-API-name case, see sendFullName's diagnostic): an unassigned
    -- Q-Link is fully ignored, no turns and no pushes. nil
    -- (before the first read) behaves as assigned, no page-entry races
    toks[i] = qtokens(nm)
  end
  for k = 0, 15 do Q.qasg[k] = (raws[S.mp.qof[k] or k] or "") ~= "" or (Q.qtxt[k] or ""):match("%S") ~= nil end
  -- the page's context digit: when EVERY digit-bearing name ends on the same
  -- digit, it identifies the page itself (OPX-4 envelope page: every name
  -- ends on the envelope's number) and all of them key it
  local ctx = nil
  for i = 0, 15 do
    local d = raws[i]:match("(%d)[^%d]*$")
    if d then
      if ctx == nil then ctx = d elseif ctx ~= d then ctx = false end
    end
  end
  -- a digit is the sibling index: digit names key on word+digit
  -- and NEVER compete on words -- otherwise the shared "shape" of OSC 1/2/3
  -- SHAPE would out-score every number, and the "env" of the Env1 family
  -- would capture VCF ENV AMOUNT
  local kcnt, wcnt = {}, {}
  for i = 0, 15 do
    local di = nil
    for j, w in ipairs(toks[i]) do
      if w:match("^%d+$") then
        di = j
        break
      end
    end
    if di then
      local d = toks[i][di]
      -- count the family the key logic below will choose: a GLUED trailing
      -- multi-digit number strips its LAST digit (page context)
      if di == #toks[i] and #d > 1 and raws[i]:match("%a%d+$") then d = d:sub(1, -2) end
      local k = (di > 1 and toks[i][di - 1] or "") .. d
      kcnt[k] = (kcnt[k] or 0) + 1
    else
      for _, w in ipairs(toks[i]) do wcnt[w] = (wcnt[w] or 0) + 1 end
    end
  end
  for i = 0, 15 do
    local di, key = nil, "?"
    for j, w in ipairs(toks[i]) do
      if w:match("^%d+$") then
        di = j
        break
      end
    end
    if di and ctx then
      -- envelope page: every name ends on the envelope's
      -- number, and that digit is CONTEXT, not the group. Strip it and key
      -- the family: the words up to the first digit of the remainder
      -- (Attack Curve4 -> "attack" like Attack4, Decay1 Curve4 -> "decay1"
      -- like Decay14); a remainder without digits keys its first word
      -- (Sustain4 -> "sustain", its own colour, distinct from attack and
      -- release)
      local bt = {}
      for j, w in ipairs(toks[i]) do
        if j == #toks[i] and w:match("^%d+$") then
          if w ~= ctx then
            if w:sub(-1) == ctx then
              bt[#bt + 1] = w:sub(1, -2)             -- "14" -> "1"
            else
              bt[#bt + 1] = w
            end
          end
          -- the pure context digit drops away entirely (Attack4 -> attack)
        else
          bt[#bt + 1] = w
        end
      end
      key = bt[1] or "?"
      for j, w in ipairs(bt) do
        if w:match("%d") then
          key = (j > 1 and bt[j - 1] or "") .. w
          break
        end
      end
    elseif di then
      if di < #toks[i] then
        -- words FOLLOW the digit: it belongs to the family name, even when
        -- the family is alone on the page (OSC 1 Shape -> "osc1")
        key = (di > 1 and toks[i][di - 1] or "") .. toks[i][di]
      elseif raws[i]:match("%a%d+$") then
        -- a GLUED trailing digit is part of a compound name (OPX-4: Cut1,
        -- Filter1 -- no space between word and digit). A TRAILING MULTI-digit
        -- number is parameter index + page context (OPX-4 envelope page:
        -- Decay14 = Decay 1 of envelope 4, the whole page IS envelope 4), so
        -- the family is the word plus all but the LAST digit,
        -- so Decay14 keys "decay1" exactly like its sub-parameters
        -- Decay1Curve4/Decay1Level4. A shared family keys it, a compound
        -- alone on the page groups by its FULL number
        local d = toks[i][di]
        if #d > 1 then d = d:sub(1, -2) end
        local k = (di > 1 and toks[i][di - 1] or "") .. d
        key = (kcnt[k] or 0) >= 2 and k or toks[i][di]
      else
        -- a SPACED trailing digit is a member index of the preceding family
        -- word (PLUGIN MACRO 1..4): every member of the family shares one
        -- colour, the number only tells the members apart inside it
        key = di > 1 and toks[i][di - 1] or toks[i][di]
      end
    else
      local bn = 0
      for _, w in ipairs(toks[i]) do
        if (wcnt[w] or 0) > bn then key, bn = w, wcnt[w] end
      end
    end
    keys[i] = key
  end
  -- one colour per group, POSITIONAL: the groups take the palette STRICTLY
  -- in first-appearance order from slot 2: group 1 LIGHT BLUE, 2 yellow,
  -- 3 red, 4 light green, then anything (6..12, wrap to 1 past 12).
  -- Tradeoff: the same family can show a different colour on a different
  -- page. Unassigned slots keep the plain QPAL[1] fallback.
  local kmap, nextslot = {}, 2
  for i = 0, 15 do
    local k = keys[i]
    if k and kmap[k] == nil then
      kmap[k] = nextslot
      nextslot = nextslot % #QPAL + 1
    end
  end
  for k = 0, 15 do                                 -- k = encoder
    Q.qkey[k] = keys[S.mp.qof[k] or k]
    Q.qcolv[k] = S.mp.look[k] and S.mp.look[k].color or QPAL[kmap[Q.qkey[k]] or 1]
  end
end
local function qthemeColor(i)                      -- the slot's colour: qthemeKeys resolves the page
  if Q.qcolv[i] ~= nil then return Q.qcolv[i] end  -- collision-free per-page assignment
  local s = Q.qkey[i] or "?"                       -- no keys yet: the plain hash
  local h = 0
  for j = 1, #s do h = (h * 31 + s:byte(j)) % 1000003 end
  return QPAL[(h % #QPAL) + 1]
end

local function qval(q, i)                             -- the Q-Link's value string: property, or GetValueString()
  local v = getv(q.ValueString)
  if v ~= nil and v ~= "" then
    if Q.qvsrc[i] ~= "prop" then Q.qvsrc[i] = "prop" end
    return tostring(v)
  end
  local okf, r = callm(q, "GetValueString")
  if okf and r ~= nil and r ~= "" then
    if Q.qvsrc[i] ~= "func" then
      Q.qvsrc[i] = "func"
      log(string.format("Q-Link %d value string via GetValueString()", i + 1))
    end
    return tostring(r)
  end
  return ""
end

local function valtext(vs)                              -- the number of a value string, at most 4 characters
  vs = tostring(vs or "")
  -- WHICH number: if the text ENDS with a number, that trailing number is
  -- the distinguishing one ("VOX AC30 BLUE 1" vs "BLUE 2", "Brl 2" vs "Brl 4",
  -- "RR AC30 NRM 160" -- the shared AC30 prefix noise "30" said nothing).
  -- Otherwise the FIRST number stands ("SLAMMIN_..._T10_CRANKED_S" ends on
  -- "_S": several entries shared the trailing 10, the first number is the
  -- stable old behaviour; the last-number rule broke Model)
  local n
  if vs:match("[-+]?%d+%.?%d*%s*$") and vs:match("%a%a%a") then
    n = vs:match("([-+]?%d+%.?%d*)%s*$")
  else
    n = vs:match("[-+]?%d+%.?%d*")
  end
  -- 5+ digits cannot fit 4 characters: "10000.00 ms" would cut to "1000",
  -- which reads as a tenth of the truth. Compact to thousands instead:
  -- milliseconds become seconds (1000 ms = 1 s), everything else gets the
  -- SI kilo suffix (Dec2 caps at "10s", not at "1000")
  if n then
    local num = tonumber(n)
    if num and (num >= 10000 or num <= -10000) then
      local unit = vs:match("%a+")
      local suf = unit == "ms" and "s" or "k"
      local v = num / 1000
      local c = (v >= 100 or v <= -100) and string.format("%d", v) or string.format("%.1f", v)
      c = c:sub(1, 3):gsub("%.$", "")
      local s = c .. suf
      return s .. string.rep(" ", 4 - #s)
    end
  end
  local s = n or vs:gsub("%s", "")
  s = s:sub(1, 4)
  return s .. string.rep(" ", 4 - #s)
end

local function qposition(i)                             -- 0..16383
  local q = ql(i)
  local ok, p = callm(q, "GetPosition")
  if not ok or type(p) ~= "number" then return Q.qp[i] or 0 end
  local mx = Q.qmax[i] or 1                              -- the scale is per Q-Link, not global
  if p > 1.5 and mx == 1 then
    Q.qmax[i] = 127; mx = 127
    log(string.format("Q-Link %d positions look like 0..127 (saw %s)", i + 1, tostring(p)))
  end
  local x = math.floor(p / mx * FULL + 0.5)
  if x < 0 then return 0 elseif x > FULL then return FULL end
  return x
end

local function sendFullName(k)                        -- the full target name of Q-Link k, while it is turned
  if pgd(cur).map then Q.qnamePend[k] = nil; S.mp.qline(k) return true end   -- a mapped page gets the finished line
  if wireCC > 0 or tick - (Q.qfullAt[k] or -1000) < 100 then -- ONLY on an empty wire, at most once every 2 s
    Q.qnamePend[k] = true                         -- self-pend: the qsweepTick flush retries until it really goes out
    return false
  end
  Q.qfullAt[k] = tick
  local q = ql(k)
  local nm = getv(q and q.TargetName)
  if nm == nil or nm == "" then nm = select(2, callm(q, "GetTargetName")) end
  -- diagnostic:
  -- when BOTH name sources yield nothing the title has no name part at all --
  -- log once per parameter what the API answers, so the log proves WHICH
  -- source is empty (the MPC's own screen reads its names elsewhere)
  if tostring(nm or ""):gsub("^%s+", ""):gsub("%s+$", "") == "" and (Q.qdbgl[k] or 0) ~= -2 then
    Q.qdbgl[k] = -2
    log(string.format("Q-Link %d: no target name from the API (property=%q, GetTargetName=%q) -- title has no name part",
        k + 1, tostring(getv(q and q.TargetName)), tostring(select(2, callm(q, "GetTargetName")))))
  end
  -- the abbreviated name: more room for the value in the title
  nm = titlename(qnrm(tostring(nm or ""))):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 12)
  nm = nm .. string.rep(" ", 12 - #nm)
  cc(15, CCNF, k)
  for j = 1, 12 do
    local b = nm:byte(j) or 32
    if b < 32 or b > 126 then b = 63 end           -- CCs are 7-bit ASCII only
    cc(15, CCNF + j, b)
  end
  if CFG.debug and k == lastTurn and tick - qdbg2At > 20 then
    qdbg2At = tick
    log(string.format("Q-Link %d: full name SENT [%s] (tick %d)", k + 1, nm:gsub("%s+$", ""), tick))
  end
  return true                                         -- a 13-CC stream went out this tick
end

local function sendFullValue(k, fresh)                  -- the full value text (e.g. "1:1:00"), not the 4-char cut
  -- fresh (V118, day-3): OUR OWN display text from a detent or a settle.
  -- The 200 ms rate limit exists for the MPC's lagging polled texts (a
  -- stream storm mid-turn), but it is exactly what made the TITLE lag
  -- the encoder text: the 4-char cut rides every detent, the stream
  -- came 200 ms later at best, and the E16's anti-flutter hold bridged
  -- the gap with the OLD value (a field report: the title must never
  -- lag behind the encoder text). A fresh send bypasses the rate
  -- limit -- the wire rules stay: the stream rides a LONE drip-free
  -- tick, the pend flush picks it up within a tick or two
  if pgd(cur).map then Q.qvalPend[k], Q.qvalFresh[k] = nil, nil; S.mp.qline(k) return true end
  if wireCC > 0 or (not fresh and tick - (Q.qvalAt[k] or -1000) < 10) then -- ONLY on an empty wire, at most once every 200 ms (a fresh text goes out as soon as the wire is free)
    -- a suppressed send LOSES the text: the E16 drops its cached full value
    -- whenever the 4-char one changes, and the 4-char text rides every
    -- sweep -- so after a turn burst the title fell back to the 4-char cut
    -- for good ("ONE-" instead of "ONE-SHOT"). Remember
    -- it; the tick flush in qsweepTick sends it as soon as the wire is empty
    -- and the rate limit allows
    Q.qvalPend[k] = true
    Q.qvalFresh[k] = fresh or nil    -- a suppressed fresh text keeps its bypass in the flush
    if CFG.debug and k == lastTurn and tick - qdbg2At > 20 then
      qdbg2At = tick
      log(string.format("Q-Link %d: full value queued (busy wire or rate limit) [%s] (tick %d)", k + 1, tostring(Q.qtxt[k]), tick))
    end
    return false                                      -- suppressed, no stream went out
  end
  Q.qvalPend[k] = nil
  Q.qvalFresh[k] = nil
  Q.qvalAt[k] = tick
  local vs
  if Q.qtxt[k] ~= nil and Q.qtxt[k] ~= "" then
    -- our own fresh text (boolean toggle, loop parameter): not the lagged MPC one
    vs = tostring(Q.qtxt[k])
  else
    local q = ql(k)
    vs = tostring(q and qval(q, k) or "")
  end
  vs = vs:gsub("^%s+", ""):gsub("%s+$", "")
  -- V118 (the user, day-3): a "Bar: n" display text goes to the title as the
  -- BARE number -- the 4-char text already shows "126" (valtext strips
  -- the prefix), and the E16 title prioritises this stream, so during a
  -- turn the title flashed "Bar: 126" and fell back to "126" on settle.
  -- One text everywhere: no flicker
  local nb = vs:match("^Bar:%s*(%d+)$")
  if nb then vs = nb end
  -- SLOT KOSMETIK: the full-value slot is 12 chars and the plugin names are
  -- longer. Order: as-is when it fits; with the spaces squeezed out when
  -- THAT fits ("VOX AC30 BLUE 1" -> "VOXAC30BLUE1", the distinguishing 1/2
  -- survives instead of dying in "VOX AC30 BLU"); otherwise the FIRST 12
  -- characters of the squeezed text -- Model names differ at the FRONT
  -- ("Jcm800", "Fender DRRI", "VOX_AC30_CLEAN"), and the last-12 rule broke
  -- them all into shared tails like "_out_of_tune"
  if #vs > 12 then
    vs = vs:gsub("%s", "")
    if #vs > 12 then vs = vs:sub(1, 12) end
  end
  vs = vs .. string.rep(" ", 12 - #vs)
  cc(15, CCVF, k)
  for j = 1, 12 do
    local b = vs:byte(j) or 32
    if b < 32 or b > 126 then b = 63 end             -- CCs are 7-bit ASCII only
    if b == 45 then b = 95 end                       -- '-' goes out as '_': ONE-SHOT, the only value with a
                                                     -- hyphen, never completes on the E16 while DADSR/LOOP
                                                     -- did; the E16 maps 95 back to '-'
    cc(15, CCVF + j, b)
  end
  if CFG.debug and k == lastTurn and tick - qdbg2At > 20 then
    qdbg2At = tick
    -- the WIRE text ('-' escaped as '_'): the log then proves at a glance
    -- which build runs and what actually went out
    log(string.format("Q-Link %d: full value SENT [%s] (tick %d)", k + 1, vs:gsub("%s+$", ""):gsub("-", "_"), tick))
  end
  return true                                         -- a 13-CC stream went out this tick
end
local function boolpos(vs, x)                          -- a boolean/enum ring shows the state, not the raw position
  local lv = tostring(vs or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if lv == "on" or lv == "page" then return FULL end
  if lv == "follow" then return math.floor(FULL / 2) end
  if lv == "off" then return 0 end
  return x
end

local function sendBoolState(k, nv)               -- nv any case of on/off/follow/page: the new state at once
  local lv = tostring(nv):lower()
  Q.qtxt[k] = nv
  Q.qp[k] = (lv == "on" or lv == "page") and FULL or (lv == "follow" and math.floor(FULL / 2) or 0)
  Q.qlastp[k] = Q.qp[k]
  -- ignore the MPC's lagged value text for a moment: right after the toggle
  -- it still reports the OLD state, and pollQ would take that for a change
  -- and flip the display back until the real text lands (off-on-off-on)
  Q.qhold[k] = tick + 20
  sendText(k, valtext(nv))
  sendFullValue(k, true)
  sendVal(k, Q.qp[k])
  -- the E16 ignores ring values for OWN (15) ticks after a turn: keep
  -- re-pushing until its echo window is over, so the ring cannot stick one
  -- toggle behind
  Q.qbsend[k] = tick + 60
end

-- AUTO SCROLL (arrangement view): a THREE-value enum (Off/Follow/Page).
-- A big Twist on it CLAMPS like on a continuous param
-- (+127 = jump to the maximum = Page, -127 = jump to the minimum = Off), so
-- twisting can NEVER reach the middle value Follow, and the step twists stay
-- inside the Follow bucket (pos frozen at 42). SetPosition however is
-- deterministic: 0 -> Off, 127 -> Page, 64 -> still Page (the Follow bucket
-- ends below), and the position observed at the bank change while the text
-- was Follow was 42. So this param is driven EXCLUSIVELY by SetPosition over
-- the fixed bucket map: a deliberate turn (two clicks) cycles
-- Off -> Follow -> Page -> Off (turn direction picks forward/backward), a
-- press toggles the two main states Follow <-> Page (from Off it goes to
-- Follow). Every action is verified against the value text 25
-- ticks later: a mismatch is ADOPTED and logged (the cycle continues from the
-- actual state, the display never lies for long), an inert set rolls the
-- display back to the old state and logs the drift evidence.
local EN2P = { off = 0, follow = 42, page = 127 }     -- the SetPosition bucket map
local EN2F = { off = "follow", follow = "page" }      -- forward, clamped at Page (no wrap)
local EN2B = { follow = "off", page = "follow" }      -- backward, clamped at Off (no wrap)
local function en2Action(k, q, vs, dir)
  -- dir: 1 = forward, -1 = backward, 0 = press. Off and Page are hard stops:
  -- turning past them is ignored, the cycle never wraps.
  -- A press ALWAYS selects Follow, even when the text already says Follow:
  -- scrolling on the touchscreen silently drops the follow behaviour while
  -- the Q-Link value stays "Follow" -- the press re-asserts it
  local nxt
  if dir == 0 then
    nxt = "follow"
  else
    nxt = (dir < 0 and EN2B or EN2F)[vs]
  end
  if not nxt then
    if CFG.debug and qdbg < 300 then
      qdbg = qdbg + 1
      log(string.format("Q-Link %d (AUTO SCROLL): at range end ([%s]), twist ignored", k + 1, vs))
    end
    return
  end
  local tp = EN2P[nxt]
  local nvc = nxt == "off" and "Off" or (nxt == "page" and "Page" or "Follow")
  Q.qen2[k] = true
  Q.qen2p[k] = 0
  Q.qen2o[k] = vs
  Q.qen2x[k] = nxt
  Q.qen2t[k] = tick + 25
  callm(q, "Touch")
  callm(q, "SetPosition", tp)
  sendBoolState(k, nvc)
  Q.qhold[k] = tick + 30     -- keep the MPC's lagged text off the display past the verify tick
  log(string.format("Q-Link %d (AUTO SCROLL): %s -> %s (SetPosition %d)", k + 1, vs, nxt, tp))
end


-- the Q-page state as a drip, never one burst: 16 slots x (value + name +
-- text) = 160 CCs at once overflow the E16's midi-in, which drops the tail of
-- the burst -- Q15/Q16 (TIME CORRECT) arrived only seconds later, with the
-- next periodic re-push. One slot (10 CCs) per 20 ms tick instead: the full
-- sweep takes 320 ms, invisible, and nothing is lost.
local qsSweep = nil        -- the next slot to push, nil = idle
local qsRefill = false     -- the running sweep may re-arm the title slot's refill pends at its
                           -- completion -- set by the REAL state pushes only (page entry, bank
                           -- change, the E16-restart heal, a readQ diff). The constant 125-tick
                           -- heal must NOT set it: its re-arm kept re-sending the last turn's
                           -- full streams forever ("full value SENT" every 2.5 s in idle,
                           -- observed in the journal)
-- NO qsName alternation: the full NAME/VALUE stream
-- riding the lastTurn slot's drip made it 26 CCs, and the field showed the
-- E16's midi-in drops far more than the burst tail: a stream riding a
-- drip makes the last turned slot's label and text pushes get lost too,
-- and the title falls back to the page name for good. 13 CCs
-- per drip (below) is the field-proven size; the title slot's full streams
-- go out as LONE pend flushes instead (qsweepTick)

local function sendQSlot(i)                          -- one slot: value, name, value text, colour
  if not (isQ(cur) or hyb[i]) then return end
  sendVal(i, Q.qp[i] or 0)
  sendName(i, Q.qname[i] or "    ")
  -- the value text too: a Q-Link is not always a percentage (dB, absolute
  -- values), so the E16 must never fall back to its own "%" formatting.
  if Q.qtxt[i] ~= nil and Q.qtxt[i] ~= "" then
    sendText(i, valtext(Q.qtxt[i]))
  end
  -- the thematic colour rides along in the drip: 13 CCs per slot instead of
  -- 10, still one slot per tick, so the E16's midi-in stays safe
  local c = qthemeColor(i)
  cc(i, CCR0,     ((c >> 16) & 255) >> 1)
  cc(i, CCR0 + 1, ((c >> 8)  & 255) >> 1)
  cc(i, CCR0 + 2, (c & 255) >> 1)
end

local function startQSweep()
  if qsSweep == nil then qsSweep = 0 end             -- a running sweep picks up fresh data anyway
end

local function qsweepTick()                          -- called from pollQ, once per tick
  -- the sweep slot first, so a rate-limited-off full value can never stay
  -- behind the fresher 4-char one (it would show the cut forever)
  local swept = false                     -- a slot's 13-CC drip went out THIS tick
  if qsSweep ~= nil then
    local k = qsSweep
    if isQ(cur) or hyb[k] then
      sendQSlot(k)
      swept = true          -- only a real 13-CC drip blocks the flush slot
    end
    qsSweep = qsSweep + 1
    if qsSweep > 15 then
      qsSweep = nil
      -- the sweep's completion re-arms the title slot's three refills when it
      -- belongs to a REAL state push (qsRefill): the 4-char text (the E16's
      -- qt wipe), the full value and the full name. All three flush LONE
      -- below, one per drip-free tick -- nothing rides a drip tick any more
      -- (a 26-CC drip loses not only the stream tail but its label/text
      -- pushes as well, and the title falls back to the page name for good).
      -- The constant heal's sweep re-arms NOTHING: in idle nothing changed,
      -- and the re-arm repeated the last turn's full streams every 2.5 s
      -- forever ("full value SENT" in idle)
      if qsRefill then
        qsRefill = false
        if lastTurn ~= nil then
          Q.qvalPend[lastTurn] = true
          Q.qnamePend[lastTurn] = true
          if Q.qtxt[lastTurn] ~= nil and Q.qtxt[lastTurn] ~= "" then
            Q.qtextPend[lastTurn] = true
          end
        end
      end
    end
  end
  -- flush at most ONE pend per tick, text before value before name, and NEVER
  -- inside a drip tick: every flush leaves the wire LONE (4 text CCs or one
  -- 13-CC stream). The E16's midi-in drops burst tails and anything riding
  -- a drip tick. Drip-free ticks are the only proven-safe send slots
  if not swept then
    for k = 0, 15 do
      if Q.qtextPend[k] then
        Q.qtextPend[k] = nil
        if Q.qtxt[k] ~= nil and Q.qtxt[k] ~= "" then
          sendText(k, valtext(Q.qtxt[k]))
        end
        return
      end
    end
    for k = 0, 15 do
      if Q.qvalPend[k] and (Q.qvalFresh[k] or tick - (Q.qvalAt[k] or -1000) >= 10) then sendFullValue(k, Q.qvalFresh[k]) return end
    end
    for k = 0, 15 do
      -- the name pend stays armed until the send really goes out:
      -- sendFullName is rate-limited to 100 ticks (the sweep cycle is 125,
      -- so the window is normally open) and has no pend of its own, a
      -- suppressed send would otherwise be lost
      if Q.qnamePend[k] and sendFullName(k) then Q.qnamePend[k] = nil end
    end
  end
end

local function sendQState()
  qsRefill = true    -- a real state push: the sweep's completion refills the title slot
  startQSweep()
end

local function resendQState()                         -- same push, without a fresh-push marker
  -- a restarted E16 boots with empty name and text slots, and the one state
  -- push at its page switch can be lost (USB re-enumeration, a message gap).
  -- Nothing else would ever fill them: the E16 would fall back to its own
  -- "%" formatting. Re-push the state a few times after a page entry.
  qsRefill = true
  startQSweep()
end

local function readQ(full)                              -- full: positions, names and texts of all 16
  local namesChanged = false
  -- the page prefix (see cutPrefix): every named slot's first
  -- word, lower-cased; only a page that shares ONE word on ALL named slots
  -- (at least two) strips it off the encoder labels
  local qraw, pfx, named = {}, nil, 0
  for i = 0, 15 do
    if isQ(cur) or hyb[i] then
        local q = ql(i)
      -- the property only, no GetTargetName fallback here: a flaky fallback
      -- source would make labels alternate and flood the bank-change log
      -- (sendFullName/qthemeKeys keep their fallback, the diagnostic decides);
      -- qnrm strips the track scope first: the shared "Audio 004" would key
      -- one theme family and leave "(Model)" as the label
      qraw[i] = qnrm(getv(q and q.TargetName))
      if qraw[i] ~= "" then
        named = named + 1
        local w = (qraw[i]:gsub("(%l)(%u)", "%1 %2"):match("^%s*(%S+)") or ""):lower()
        if pfx == nil then pfx = w elseif pfx ~= w then pfx = false end
      end
    end
  end
  if named < 2 or pfx == nil or pfx == false then pfx = nil end
  for i = 0, 15 do
    local q = ql(i)                                  -- keep the local: a bare q hits the GLOBAL q (a
    -- function on the MPC, truthy!) and qval would crash indexing it on
    -- every FULL read
    local l = S.mp.look[i] and S.mp.look[i].label or qlabel(pfx and cutPrefix(qraw[i], pfx) or qraw[i])
    if l ~= Q.qname[i] then
      Q.qname[i] = l
      if isQ(cur) or hyb[i] then namesChanged = true end   -- was: namesChanged = true
      -- the state resets below (qmax, qlastp, qhold, ... = nil) stay unconditional
      log(string.format("Q-Link %d -> %s (bank change, display state reset)", i + 1, l))
      Q.qmax[i] = nil; Q.qlastp[i] = nil; Q.qhold[i] = nil
      Q.qen2[i] = nil; Q.qen2p[i] = nil; Q.qen2t[i] = nil; Q.qen2o[i] = nil; Q.qen2x[i] = nil
      Q.qenum[i] = nil; Q.qbcAt[i] = tick
      Q.qkey[i] = nil; Q.qcolv[i] = nil
    end
    if full then
      Q.qtxt[i] = q and qval(q, i) or ""
      -- a bar text positions the ring too: GetPosition is unreliable for these
      -- (a stale position from the previous bank, or 0)
      local tb = tonumber(tostring(Q.qtxt[i]):match("Bar:%s*(%d+)"))
      if tb then
        -- V118: the ring ALWAYS shows the ABSOLUTE share of
        -- the bar against the MPC's real BARS maximum 12600 -- the old
        -- (tb-1)/127 share flashed ~100% right at the sweep (Bar: 126)
        Q.qp[i] = math.floor(tb / 12600 * FULL + 0.5)
      else
        Q.qp[i] = q and boolpos(Q.qtxt[i], qposition(i)) or 0
      end
    end
  end
  -- recompute the colour groups whenever the page's names changed (bank
  -- switch, plugin swap, page entry); the sweep then pushes the new colours
  if namesChanged or full then qthemeKeys() end
  return namesChanged
end

local function qslotLive(i)                     -- 16 slots on a Q page; on VOL A only the hybrid cells (v1.5.1)
  return isQ(cur) or hyb[i] == true
end
local function pollQ()
  if tick % 3 == 0 or tick % 25 == 0 then S.mp.follow() end        -- another screen on the MPC: its Q-Link layout
  for i = 0, 15 do
    if qslotLive(i) then
      local q = ql(i)
      local vs = q and qval(q, i) or ""
      -- multi-value enum detection: a parameter that ever shows a settled value
      -- text OTHER than on/off is not a boolean, even if one of its values IS
      -- "off" or "on" (the division enum: "16 ... 8/4, Off"). The boolean
      -- paths (push and deliberate turn) must not touch such a channel: their
      -- big twist clamps the enum to a range end (the observed jumps to "16").
      -- Guarded by 10 ticks after a bank change so a lagged text of the OLD
      -- parameter cannot mislabel a fresh boolean channel.
      if not Q.qenum[i] and vs ~= "" and tick - (Q.qbcAt[i] or -100) > 10 then
        local vsl = tostring(vs):gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if vsl ~= "on" and vsl ~= "off" then Q.qenum[i] = true end
      end
      -- a boolean was toggled: keep pushing its ring until the E16's echo
      -- window (OWN ticks after a turn) is over
      if (Q.qbsend[i] or 0) > tick and tick % 5 == 0 then
        sendVal(i, Q.qp[i] or 0)
      end
      -- AUTO SCROLL verification: the SetPosition bucket map is fixed, so
      -- every action is judged against the value text 25 ticks after it was
      -- sent. A match confirms the optimistic push (debug log only); a
      -- mismatch is ADOPTED, logged and pushed as the actual state; an inert
      -- set (text unchanged, still the old state) rolls the optimistic push
      -- back to the old state and logs the drift evidence -- the display
      -- never keeps a fake value.
      if Q.qen2[i] and Q.qen2p[i] == 0 and tick >= (Q.qen2t[i] or 0) then
        Q.qen2p[i] = nil
        local ev = tostring(vs):gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if ev == (Q.qen2x[i] or ev) then
          if CFG.debug and qdbg < 300 then
            qdbg = qdbg + 1
            log(string.format("Q-Link %d (AUTO SCROLL): %s verified", i + 1, ev))
          end
        elseif ev == "follow" or ev == "page" or ev == "off" then
          -- the set landed on a different state: adopt it (bucket map drift)
          log(string.format("Q-Link %d (AUTO SCROLL): went to [%s] instead of [%s] (adopted)", i + 1, ev, Q.qen2x[i] or "?"))
          Q.qp[i] = ev == "page" and FULL or (ev == "follow" and math.floor(FULL / 2) or 0)
          Q.qlastp[i] = Q.qp[i]
          Q.qtxt[i] = tostring(vs)
          sendText(i, valtext(tostring(vs)))
          sendFullValue(i, true)
          sendVal(i, Q.qp[i])
          Q.qbsend[i] = tick + 60
        else
          -- the set changed nothing: roll the display back to the old state
          local old = Q.qen2o[i] or "off"
          log(string.format("Q-Link %d (AUTO SCROLL): SetPosition %d inert (text still [%s])", i + 1, EN2P[Q.qen2x[i] or ""] or -1, old))
          local ovc = old == "off" and "Off" or (old == "page" and "Page" or "Follow")
          Q.qp[i] = old == "page" and FULL or (old == "follow" and math.floor(FULL / 2) or 0)
          Q.qlastp[i] = Q.qp[i]
          Q.qtxt[i] = ovc
          sendText(i, valtext(ovc))
          sendFullValue(i, true)
          sendVal(i, Q.qp[i])
          Q.qbsend[i] = tick + 60
        end
      end
      -- continuous parameters: after a turn the E16's OWN window swallows the
      -- ring values, and without another text change nothing would ever push
      -- the settled position again -- the ring stays one turn behind (TC
      -- strength). Refresh it every 5 ticks: two consecutive reads must
      -- agree (GetPosition can briefly report a wrong value), then it is
      -- re-pushed until it sticks. Loop, bar and boolean parameters drive
      -- their rings themselves.
      local lv = tostring(vs):gsub("^%s+", ""):gsub("%s+$", ""):lower()
      -- (a "Bar: n" text positions the ring from the text (below), never from
      -- GetPosition -- for those it is stale junk the text must not consult)
      if tick % 5 == 0 and lv ~= "on" and lv ~= "off"
        and lv ~= "follow" and lv ~= "page"
        and not tostring(vs):match("^Bar:") then
        local x = qposition(i)
        -- while the knob turns GetPosition lags a couple of changes, but the
        -- values are real: push them WITHOUT the two-poll agreement so the ring
        -- follows the knob at the parameter's own scale -- a local ramp in the
        -- E16 cannot know that scale (TC strength moves ~2.8 positions per
        -- detent, not 1). When idle the agreement check stays: it filters
        -- GetPosition's single-poll glitches.
        local moving = tick - (Q.qevAt[i] or -100) < 15
        if x ~= Q.qp[i] and (moving or x == Q.qlastp[i]) then
          if CFG.debug and i == lastTurn then log(string.format("V143 diag: qlink %d GetPosition -> ring %d (tick %d, moving=%s)", i + 1, x, tick, tostring(moving))) end
          Q.qp[i] = x
          sendVal(i, x)
          if not moving then Q.qbsend[i] = tick + 20 end
        end
        Q.qlastp[i] = x
      end
      -- our own fresh set may be on the display (qhold): the MPC's value text
      -- still catches up behind it and would briefly push the display the wrong
      -- way -- nothing below may run in that window
      local hold = (Q.qhold[i] or 0) > tick
      if not hold and Q.qtxt[i] == nil then
        Q.qtxt[i] = vs
      elseif not hold and vs ~= Q.qtxt[i] then
        Q.qtxt[i] = vs
        if CFG.debug and i == lastTurn then log(string.format("V143 diag: qlink %d value text -> [%s] (tick %d)", i + 1, tostring(vs), tick)) end
        sendText(i, valtext(vs))
        sendFullValue(i, true)
        -- ring: GetPosition can lag or briefly report a wrong value; only push a
        -- position that two consecutive polls agree on. Booleans are the
        -- exception: their ring value comes from the value text itself (no
        -- GetPosition involved), and that text changes exactly once per toggle,
        -- so the agreement check would leave the ring one toggle behind forever.
        local lv = tostring(vs):gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if lv == "on" or lv == "off" or lv == "follow" or lv == "page" then
          Q.qp[i] = (lv == "on" or lv == "page") and FULL or (lv == "follow" and math.floor(FULL / 2) or 0)
          Q.qlastp[i] = Q.qp[i]
          Q.qbsend[i] = tick + 60
        else
          -- a bar text positions the ring from the text, never from GetPosition
          -- (a "Bar: n" parameter before its first detent lands here: its
          -- GetPosition is stale junk from the previous bank). Like a boolean,
          -- the text is a single-change source: the two-poll agreement would
          -- leave the ring one change behind forever, so push it directly.
          local tb = tonumber(tostring(vs):match("^Bar:%s*(%d+)"))
          local x
          if tb then
            -- V118: the ring ALWAYS shows the ABSOLUTE
            -- share of the bar value against the MPC's real BARS maximum
            -- 12600 -- at Bar 126 that is 1%, not the ~98% the old
            -- (b-1)/127 share flashed right after the bank sweep
            x = math.floor(tb / 12600 * FULL + 0.5)
            if x ~= Q.qp[i] then
              Q.qp[i] = x
              sendVal(i, x)
            end
          else
            x = boolpos(vs, qposition(i))
            if x == Q.qlastp[i] and x ~= Q.qp[i] then
              Q.qp[i] = x
              sendVal(i, x)
            end
          end
          Q.qlastp[i] = x
        end
      end
    end
  end
  if tick % 25 == 0 and readQ(false) then
    readQ(true)
    sendQState()
  end
  if qsN > 0 and tick >= qsNext then            -- heal a lost state push (restarted E16)
    qsN = qsN - 1
    qsNext = tick + 100
    resendQState()
  end
  if tick % 125 == 0 then                       -- constant heal: the slot drip re-pushes names, texts and rings
    startQSweep()                               -- every 2.5 s, so a lost burst self-repairs (invisible:
  end                                           -- identical texts do not flash). Deliberately NO qsRefill:
                                                -- the title's full streams belong to real pushes only
                                                -- (the re-arm here repeated them in idle forever)
  qsweepTick()                                  -- the state drip: one slot per tick
end

local function applyToggle(k)                           -- an E16 encoder push on the Q page: toggle a boolean
  if popupOpen() then return end
  if type(k) ~= "number" or k < 0 or k > 15 then return end
  if Q.qasg[k] == false then return end               -- an unassigned Q-Link: a push is meaningless too
  local q = ql(k)
  if not q then return end
  local vs = qval(q, k):gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if vs ~= "on" and vs ~= "off"
      and not ((vs == "follow" or vs == "page")
        and tostring(getv(q.TargetName) or ""):upper():find("AUTO SCROLL", 1, true)) then
    return                                             -- only booleans and AUTO SCROLL toggle on a push
  end
  if tick - (Q.lastTog[k] or -1000) < 10 then return end
  Q.lastTog[k] = tick
  if (vs == "follow" or vs == "page" or vs == "off")
      and tostring(getv(q.TargetName) or ""):upper():find("AUTO SCROLL", 1, true) then
    en2Action(k, q, vs, 0)                            -- AUTO SCROLL: press always selects Follow (re-assert)
    sendFullName(k)
    return
  end
  -- a multi-value enum with "off"/"on" among its values must not be pushed
  -- through the boolean toggle: the big twist clamps it to a range end
  -- (division enum). Push is a no-op on such parameters.
  if Q.qenum[k] then
    if CFG.debug and qdbg < 300 then
      qdbg = qdbg + 1
      log(string.format("Q-Link %d: push ignored (multi-value parameter)", k + 1))
    end
    return
  end
  -- Q.qmax can be nil right after a bank change, and a Twist of just 1
  -- cannot cross a boolean's value bucket -- only a whole-range twist
  -- reliably clamps at the far end and flips it, surviving the one-change
  -- GetPosition lag.
  local mx = Q.qmax[k] or 127
  callm(q, "Touch")
  callm(q, "Twist", vs == "on" and -mx or mx)
  -- show the new state at once instead of waiting for the MPC's lagged value
  -- text: slot, title and ring come from the state we just set
  sendBoolState(k, vs == "on" and "Off" or "On")
  if CFG.debug and qdbg < 300 then
    qdbg = qdbg + 1
    log(string.format("Q-Link %d: push toggles boolean %s -> %s", k + 1, vs, vs == "on" and "off" or "on"))
  end
  sendFullName(k)
end

local function readValues()                          -- true if any of the 16 values changed
  if isQ(cur) then return false end
  local changed = false
  local d = pgd(cur)
  if not d.prop then return false end
  local name = d.prop
  for i = 0, 15 do
    local x = q(getv(prop(i, name)))
    if x ~= last[i] then last[i] = x; changed = true end
  end
  return changed
end

local function readNames()
  local changed = false
  local isVol = pgd(cur).prop == "Volume"  -- v1.4.5: the VOL pages carry the mute state in their labels
  local raws = {}                          -- V132: raw names -- the L17 detector keys on them
  for i = 0, 15 do
    local r = getv(prop(i, "Name"))
    local l = label(r)
    raws[i] = r
    local c = trackColour(i)
    if isVol then
      -- the Mute property is boolean (api dump); an externally changed mute
      -- must repaint the label, so it participates in the change detection
      local mv = getv(prop(i, "Mute"))
      local mm = mv == true or mv == 1
      if mm ~= (mutd[i] == true) then
        mutd[i] = mm or nil
        changed = true
      end
    end
    if l ~= names[i] or c ~= cols[i] then
      if c ~= cols[i] then
        log(string.format("track %d colour #%06X", i + 1, c))
      end
      names[i], cols[i] = l, c
      changed = true
    end
  end
  -- L17 detector: after a cross-page track move the MPC engine can
  -- hand the SAME track to two slots (duplicate label) -- the corruption
  -- signature of the field finding (after 3 -> 9 channels 3 AND 4 both drove
  -- track 3). The slot table cannot be rebuilt from Lua, so the best we can
  -- do is SAY it: one warning when the duplicate set changes, with the
  -- channels involved and the healing rule. Legit duplicates (two tracks
  -- with the same name) look the same -- hence "suspected"
  -- V132: keyed on RAW names, not the 4-char cell label -- "Main Out" and
  -- "Main Submix" both abbreviate to "Main" and used to false-positive here
  local seenAt = {}
  for i = 0, 15 do
    local r = raws[i]
    if r and r ~= "" then
      seenAt[r] = seenAt[r] and (seenAt[r] .. "," .. (i + 1)) or tostring(i + 1)
    end
  end
  local dups = {}
  for r, at in pairs(seenAt) do
    if at:find(",", 1, true) then dups[#dups + 1] = "[" .. r .. "] on channels " .. at end
  end
  table.sort(dups)
  local sig = table.concat(dups, "; ")
  if sig ~= dupSig then
    if sig ~= "" then
      log("WARNING: suspected MPC track-table corruption (LIMITATIONS L17): duplicate names "
        .. sig .. " -- after a cross-page track move reload the project; "
        .. "two tracks you named alike would look the same")
    end
    dupSig = sig
  end
  return changed
end

-- RECORDER (v1.7.1 → v1.8): VOL B long press on an OUTPUT cell (12..15) records ALL
-- output pairs as FLAC. Long press on cell 11 records per-track stems (also FLAC).
-- All state lives in S.rec / S.stem (no new top-level locals: 200-local limit).
S.rec = S.rec or { active = false, cell = nil, pair = nil, fn = nil, miss = false }


function S.recLabel(i)                               -- the cell's label while it records (VOL B only)
  local r = S.rec
  if r.active and i >= 12 and S.bp() == 14 then
    local n = names[i] or "    "
    return "REC" .. n:sub(4, 4)
  end
  return nil
end

local function sendState(a, b)                       -- the current page, as CC value/name/colour/text (cells a..b, default all)
  if isQ(cur) then sendQState() return end
  if pgd(cur).map then S.mp.enter() return end
  if emptyPage(cur) then return end   -- a placeholder or free page: nothing to show
  local isVol = pgd(cur).prop == "Volume"  -- v1.4.5: a muted channel prints "MUTE", not its name
  for i = a or 0, b or 15 do
    sendVal(i, last[i] or 0)
    sendName(i, (isVol and S.recLabel(i)) or (isVol and mutd[i] and "MUTE") or names[i] or "    ")
    local c = cols[i] or DEFCOL
    cc(i, CCR0,     ((c >> 16) & 255) >> 1)
    cc(i, CCR0 + 1, ((c >> 8)  & 255) >> 1)
    cc(i, CCR0 + 2, (c & 255) >> 1)
  end
end

-- NATIVE Q-LINK CC BINDING (v1.1.1): the ONLY turn path. AddInfiniteCCToQLink
-- binds encoder k's value-lo CC (channel k, CC 11) to Q-Link slot k (one
-- coordinate space since v1.4.0: the channel IS the API index), and the MPC decodes the byte as a signed delta (1..63 cw,
-- 65..127 ccw, 64 neutral, 1:1 on the slot scale). Field-proven: (a)
-- defaults only, NO SetQLinkFineAdjust / SetInfiniteCCMagnitude calls anywhere
-- (they broke ccw), (b) a bound CC still reaches HandleMIDICC, so it must not be
-- applied a second time in software (the old applyQ path is REMOVED, v1.1.1),
-- (c) the E16 firmware has to send turns in chunks of at most 63 (the V118+ qd
-- clamp), (d) the binding follows the page: bound on entering the Q page,
-- unbound on leaving it and on unload; the track pages keep their software path.
local nativeBound = false

local function qlinkMappings()
  local ok, q = pcall(function() return S.mappings.controlSurface.qlinks end)
  if ok and type(q) == "table" then return q end
  return nil
end

local function bindNative(on)
  if on == nativeBound then return end
  local q = qlinkMappings()
  if not q then
    if on then log("native Q-Link binding unavailable (no mappings.controlSurface.qlinks)") end
    return
  end
  local okAll = true
  for ch = 0, 15 do
    local ok
    if on then
      local src = S.mp.qof[ch] or ch            -- one space: channel ch = Q-Link ch, unless a layout says otherwise
      Q.src[ch] = src
      ok = src < 0 or callm(q, "AddInfiniteCCToQLink", ch, CCLO, src)
    else ok = callm(q, "RemoveInfiniteCCToQLink", ch, CCLO) end
    if not ok then okAll = false end
  end
  if not okAll then
    log("native Q-Link binding: a mapping call failed, rolling back")
    if on then
      for ch = 0, 15 do callm(q, "RemoveInfiniteCCToQLink", ch, CCLO) end
      return
    end
  end
  nativeBound = on
  log("native Q-Link binding " .. (on and "ON (16 slots)" or "OFF"))
end

-- ---------------------------------------------------------------- VOL A mirror (v1.5.1, V142)
-- A free cell on HYBRID.page mirrors the Q-Link slot at the same encoder position of
-- HYBRID.srcPage (default PROJECT 1): label, value text, ring, colour, turns and presses
-- like on the Q page. Volume has priority: a track taking the cell pushes the parameter
-- out, a freed cell gets it back. Mode handling is pure bookkeeping and obeys the HARD
-- RULES at the HYBRID block: boot is always Screen; entering a Q page tells us the mode
-- because its entry unconditionally sent the press itself; entering VOL A sends ONE mode
-- demand per visit unless we already are on the mirror source; NO readback, NO settle,
-- NO re-demand loop, and never any mode command outside the page-change handler.
local hybDemanded = false                  -- this VOL A visit already sent its mode demand
local hybPrevPage = nil                    -- V160: the page we entered VOL A from (nil = boot / after a project reload)
local hybModeSet = false                   -- V160b: true = the CURRENT mode is srcPage's (set by our demand or a srcPage entry); cleared whenever we send any other mode
-- V159: project-ready gate + reload detection. The MPC UI cannot accept mode
-- anchor presses while it is still booting / a project is still loading
-- (field log 14.12.2026 08:16: the tick-25 demand landed in a booting UI and
-- died -- the mirror stayed empty until a manual Project 2 visit). projReady
-- flips true on the first successful masterTracks read; when the project
-- signature changes afterwards (a project was loaded/switched), the demand is
-- re-armed so the next VOL A visit re-asserts the mode for the NEW project.
local projReady = false
local projSig = nil
local function projectSig()
  local n = nil
  pcall(function() n = mpc.tracks.masterTracks.GetCount() end)
  if type(n) ~= "number" or n <= 0 then return nil end
  local nm = nil
  pcall(function()
    local mt = mpc.tracks.masterTracks and mpc.tracks.masterTracks[0]
    if mt then nm = tostring((type(mt.Name) == "table" and getv(mt.Name)) or mt.Name or "") end
  end)
  if nm == nil then return nil end
  return tostring(n) .. "|" .. nm
end
local function projectTick()                 -- V159: called every 250 ticks from the driver below
  local s = projectSig()
  if s == nil then return end                -- nothing readable yet: stay unready
  if not projReady then
    projReady = true
    log("V159: project ready (" .. s .. ")")
  elseif s ~= projSig then
    hybDemanded = false                      -- project (re)loaded: re-arm the VOL A demand
    hybPrevPage = nil                        -- V160: the "came from page 12" guarantee died with the old project
    hybModeSet = false                       -- V160b: and the mode knowledge with it
    bDone, bTries, S.foundB = false, 0, nil  -- its submixes, returns and outputs may be in other places
    log("V159: project (re)loaded (" .. s .. ") -- VOL A demand re-armed")
  end
  projSig = s
end

local function bindHybCh(i, on)              -- the hybrid cell's native turn path, one channel only
  local q = qlinkMappings()
  if not q then return false end
  if on then Q.src[i] = S.mp.qof[i] or i; return callm(q, "AddInfiniteCCToQLink", i, CCLO, Q.src[i]) end
  return callm(q, "RemoveInfiniteCCToQLink", i, CCLO)
end
local function hybOff(i)
  if not hyb[i] then return end
  hyb[i] = nil
  cc(i, CCHYB, 0)
  bindHybCh(i, false)
  names[i] = nil                              -- readNames then sends the track's name again: the E16 has just dropped it
  if lastTurn == i then lastTurn = nil end
end
local function updateHyb()                     -- VOL A and mapped pages with a fallback, twice a second
  local mode, own = S.mp.hybMode(), pgd(cur).map
  if not mode then return end
  if not projReady then return end             -- V159: never demand or mirror into a booting UI
  local free = {}
  local anyFree = false
  for i = 0, 15 do
    local r = getv(prop(i, "Name"))
    if own then free[i] = S.mp.free(i) or nil else free[i] = (r == nil or r == "") or nil end
    if free[i] then anyFree = true end
  end
  if not anyFree then
    for i = 0, 15 do hybOff(i) end
    hybDemanded = false
    return
  end
  -- ONE mode demand per VOL A visit, sent from page context only, never mid-page.
  -- V159: skipped entirely in follow mode (CFG.hybFollowActive: mirror whatever
  -- Q-Link page is active, the MPC is never switched). Otherwise demand every
  -- VOL A visit after the project is ready; the demand is idempotent.
  if not CFG.hybFollowActive and not hybDemanded then
    hybDemanded = true
    if own and S.mp.lastMode() then                        -- "last opened": the MPC stays where it is
      S.mp.seeMode()
      if tick - (S.mp.modeAt or -1000) < 40 then S.mp.demanded(nil) end   -- it is still switching to the page before
    elseif CFG.hybSkipRedundantMode and not own and hybPrevPage == HYBRID.srcPage then
      -- V160: page 12's entry handler ALWAYS sends its mode (HARD RULE), so
      -- entering VOL A straight from it means mode 12 is guaranteed active --
      -- no redundant re-switch onto the page we are already on. This tracks
      -- only the IMMEDIATE transition and is cleared on boot/project reload.
      log("VOL A mirror: already in qlink mode " .. tostring(QMODE[HYBRID.srcPage]) .. " (entered from page " .. tostring(HYBRID.srcPage) .. "), demand skipped")
      hybModeSet = true
    else
      if own then S.mp.demanded(mode) end
      sendMode(mode)
      hybModeSet = mode == QMODE[HYBRID.srcPage]
      log("VOL A mirror: mode demand sent (page-entry context, qlink mode " .. tostring(mode) .. ")")
    end
  end
  if own and S.mp.qwait() then return end      -- the names are still those of the mode before
  local changed = false
  for i = 0, 15 do
    local q = ql(i)
    local asg = free[i] and q ~= nil and (getv(q.TargetName) or "") ~= ""
    if hyb[i] then
      if not asg then hybOff(i); changed = true end
    elseif asg then
      hyb[i] = true
      changed = true
      cc(i, CCHYB, 1)
      bindHybCh(i, true)
    end
  end
  if changed then
    readQ(true)
    sendQState()
  end
end
local function refresh()                             -- read everything the current page shows and send it
  S.mp.recognize(true)
  S.mp.route()
  bindNative(isQ(cur))                            -- the native binding follows the page
  S.mp.rebind()                                   -- from one Q page to the next only the order may change
  if pgd(cur).map then S.mp.enter() return end
  if isQ(cur) then
    readQ(true)
    if CFG.debug then
      for i = 0, 15 do
        local q = ql(i)
        if q then log(string.format("Q-Link %d target: [%s]", i + 1, tostring(getv(q.TargetName)))) end
      end
    end
  else
    readValues(); readNames()
  end
  sendState()
  if isQ(cur) then qsN, qsNext = 3, tick + 100 end   -- re-push the Q-page state a few times
end

local function sendValues()
  if isQ(cur) then return end
  for i = 0, 15 do
    if not (cur == HYBRID.page and hyb[i]) then sendVal(i, last[i] or 0) end
  end
end
local SETTER = { Pan = "SetPan", Send1 = "SetSend1", Send2 = "SetSend2", Send3 = "SetSend3", Send4 = "SetSend4" }
local dbg, dbgMsg = 0, 0

local function track(k)
  return slot(k)                    -- bank-aware since v1.3.0: bank A slots come from normalTracks, bank B from the resolved submix/return/master slots
end

-- Volume works through the property. For pan and the sends the property write did not reach the engine on the MPC:
-- use the track's setter function, and write the property as well.
local function write(k, name, x)
  local how = "property"
  local sn = SETTER[name]
  if sn then
    local okf = callm(track(k), sn, x)
    how = okf and (sn .. "()") or "property (setter failed)"
  end
  local pr = prop(k, name)
  setv(pr, x)
  if CFG.debug and sn and dbg < 12 then
    dbg = dbg + 1
    local _, g = callm(track(k), "Get" .. name)
    log(string.format("write %s[%d] = %.4f via %s: property reads %s, Get%s() reads %s",
        name, k + 1, x, how, tostring(getv(pr)), name, tostring(g)))
  end
  return pr
end

local function applySet(k, x)
  if popupOpen() then
    if CFG.debug and dbgMsg < 40 then dbgMsg = dbgMsg + 1; log("SET ignored: a popup is open") end
    return
  end
  local d = pgd(cur)
  if not d.prop or d.q then return end     -- empty entries: placeholder/free pages
  if d.bank == 2 and not d.master and d.prop ~= "Pan" and k >= 12 then return end  -- the outputs sit on the TOP row (channels 13-16): volume on VOL B, pan on PAN B (v1.4.4), SEND B stays dark
  local pr = write(k, d.prop, x / FULL)
  if pr then last[k] = q(getv(pr)) end   -- the read-back is what the MPC really holds: no echo
end

-- v1.4.5, the encoder PRESS on the value pages (field request, 09.12.: a
-- pan press snaps that channel's pan to the center, a volume press
-- toggles its mute):
--   * PAN A / PAN B: the pressed channel's pan snaps to the center. The ring
--     follows at once (the value push lands while the E16's own echo window
--     is idle: a press sends no turn). An unassigned channel simply does
--     nothing -- write() is fully pcall-guarded either way.
--   * VOL A / VOL B: the pressed channel's mute TOGGLES (press again
--     unmutes; the first press is the activating one, a one-way mute would
--     leave no way back from the E16). A muted channel's cell prints "MUTE"
--     instead of its 4-char name, so the state is visible on the grid; the
--     real name stays in names[] (the L17 duplicate detector reads that).
--     Mute is boolean on the API (dump: Mute type=boolean, SetMute/GetMute
--     exist on every normal AND master track); the setter takes the boolean
--     like SetPan takes its number, and the property write rides along as
--     the fallback -- the same two-path write the pan/sends already use.
local function applyCenter(k)                     -- a PAN-page press: pan to the center
  if popupOpen() then return end
  if type(k) ~= "number" or k < 0 or k > 15 then return end
  local d = pgd(cur)
  if not d.prop or d.q or d.prop ~= "Pan" then return end
  local pr = write(k, "Pan", 0.5)
  if pr then
    last[k] = q(getv(pr))
    sendVal(k, last[k])               -- snap the E16's ring to the center
  end
  if CFG.debug and dbg < 300 then
    dbg = dbg + 1
    log(string.format("press centers pan, channel %d (page %d)", k + 1, cur))
  end
end

local function applyMute(k)                       -- a VOL-page press: toggle the channel's mute
  if popupOpen() then return end
  if type(k) ~= "number" or k < 0 or k > 15 then return end
  local d = pgd(cur)
  if not d.prop or d.q or d.prop ~= "Volume" then return end
  local t = track(k)
  if t == nil then return end          -- a dark channel (unresolved slot): nothing to mute
  local mv = getv(prop(k, "Mute"))     -- the property first, like every other read here
  if mv ~= true and mv ~= 1 then
    local okg, g = callm(t, "GetMute")
    if okg then mv = g end
  end
  local nm2 = not (mv == true or mv == 1)   -- unreadable state: the press still mutes (it must do something)
  callm(t, "SetMute", nm2)
  setv(prop(k, "Mute"), nm2)
  mutd[k] = nm2 or nil
  sendName(k, nm2 and "MUTE" or (names[k] or "    "))   -- the cell shows the state at once
  if CFG.debug and dbg < 300 then
    dbg = dbg + 1
    log(string.format("press toggles mute, channel %d -> %s (page %d)", k + 1, nm2 and "on" or "off", cur))
  end
end

-- v1.4.8, field request, 09.12.: a send press toggles between 0% and 100%;
-- any value above 0 goes to 0 first, and from 0 the press bounces to 100%
-- and back:
--   * SND A / SND B: the pressed channel's send TOGGLES between 0% and 100%.
--     Any value above 0 goes to 0; from 0 the press goes to 100%; press
--     again and it is back at 0 -- there is NO memory of the old value, the
--     pair 0 <-> 100% is the whole state, exactly the requested toggle. The
--     ring snaps at once, like the pan press (a press sends no turn, so the
--     E16's echo window is idle). Dark channels (the returns on SND B's
--     third row, the outputs on its top row) have no slot behind them:
--     track(k) is nil and the press dies right here without a send.
local function applySendToggle(k)                -- an SND-page press: toggle the send 0 <-> 100%
  if popupOpen() then return end
  if type(k) ~= "number" or k < 0 or k > 15 then return end
  local d = pgd(cur)
  if not d.prop or d.q or d.prop:sub(1, 4) ~= "Send" then return end
  if track(k) == nil then return end           -- a dark channel (a return/output has no sends)
  local v = getv(prop(k, d.prop))              -- the property first, like every other read here
  if type(v) ~= "number" then                  -- unreadable: the getter is the fallback, like applyMute's mute read
    local okg, g = callm(track(k), "Get" .. d.prop)
    if okg then v = g end
  end
  local nv = q(v) > 0 and 0 or FULL            -- >0 -> 0%, 0 -> 100%
  local pr = write(k, d.prop, nv / FULL)
  if pr then
    last[k] = q(getv(pr))                      -- the read-back is what the MPC really holds: no echo
    sendVal(k, last[k])                        -- snap the E16's ring to the new value
  end
  if CFG.debug and dbg < 300 then
    dbg = dbg + 1
    log(string.format("press toggles send, channel %d -> %d%% (page %d)",
        k + 1, math.floor((last[k] or nv) / FULL * 100 + 0.5), cur))
  end
end

-- ---------------------------------------------------------------- MAPPED PAGES (a mapping file, docs/PROTOCOL.md)
-- S.mp drives the E16 pages a mapping file describes: every encoder has its own channel, parameter, label and
-- actions. Pages the file does not name never get here. The rules live in S.map (src/mapping.lua, shared with
-- the web editor), this is the wiring to the MPC objects and the wire:
--   * the MPC writes every label and title, the E16 only fills in the live number, so nothing on the display is
--     ever a guess in another format;
--   * the E16 queues 128 messages and drops the rest, so everything goes through flush() in small portions.
do
  local mp, M = S.mp, S.map
  local PROP = { volume = "Volume", pan = "Pan", send1 = "Send1", send2 = "Send2", send3 = "Send3", send4 = "Send4" }
  local PNAME = { volume = "Volume", pan = "Pan", send1 = "Send 1", send2 = "Send 2", send3 = "Send 3", send4 = "Send 4",
    mute = "Mute", solo = "Solo" }
  local SCALE = { pct = 0, db = 1, pan = 2, none = 3 }
  local QNUM = { project1 = 4, project2 = 12, track = 5, screen = 15, last = 0 }   -- last = whatever the MPC is in
  local ALIGN = { left = 0, center = 1, right = 2 }
  local MAXN = { track = 128, submix = 8, ["return"] = 4, output = 16, qlink = 16 }
  local ACTIONS = { none = true, toggleMute = true, toggleSolo = true, toggleMinMax = true, setValue = true,
    cycleSend = true, gotoPage = true, recStems = true, recMaster = true, newTrack = true }
  local PATH, QPATH = "/nvme/MPC Documents/Devices/OXIE16/mapping.json", "/nvme/MPC Documents/Devices/OXIE16/qlinks.json"
  local CCSTYLE, CCRESET, CCPAGES, CCSTREAM, CCGOTO = 16, 17, 20, 24, 30

  local function yes(v) return v == true or v == 1 end
  local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
  local function uses(r, a) return r.press.action == a or r.hold.action == a end

  -- ---------- the channels
  function mp.route()                                      -- which Q-Link sits on which encoder of the current page
    local p, new = mp.pages[cur], {}
    for _, s in ipairs(p and p.slots or {}) do
      if s.source.type == "qlink" then new[s.e16] = s.source.index - 1 end
    end
    for i = 0, 15 do new[i] = mp.place[new[i] or i] or new[i] end   -- "Q-Link 3" of a page is place 3 of the layout
    for i = 0, 15 do
      if (new[i] or i) ~= (mp.qof[i] or i) then Q.qname[i] = nil end   -- readQ then drops everything it knew about this encoder
    end
    mp.qof, mp.look = new, {}
    for i = 0, 15 do                                       -- the look goes with the place
      local w = i
      for _, s in ipairs(p and p.slots or {}) do if s.e16 == i and s.source.type == "qlink" then w = s.source.index - 1 end end
      mp.look[i] = mp.at and mp.at[w] or nil
    end
  end
  -- After the mode demand the Q-Links stay hidden until the MPC has switched: their names change, or, if it
  -- was in that mode already, a moment has passed.
  local function qsig()
    local t = {}
    for i = 0, 15 do t[#t + 1] = mp.rawName(i) end
    return table.concat(t, "|")
  end
  function mp.rawName(i)                                   -- the name of MPC Q-Link i, wherever it is shown
    local ok, o = pcall(function() return mpc.controlSurface.qlinks[i] end)
    return tostring(ok and o and getv(o.TargetName) or "")
  end

  -- ---------- Q-Link layouts (qlinks.json): the names tell which screen the MPC shows, the layout says what goes where
  -- mp.ly = { c = compiled file, m = matcher, page = id in use }, mp.place[i] = Q-Link at place i (-1 = empty),
  -- mp.look[encoder] = { label, color } where the layout has its own. All empty without a layout.
  local QNAME = { [4] = "project1", [12] = "project2", [5] = "track", [15] = "screen" }
  function mp.recognize(entry)                             -- true = another order or look than before
    local ly, place, at = mp.ly, {}, {}
    local mode = QNAME[isQ(cur) and QMODE[cur] or mp.hybMode() or 0]
    if ly and mode then
      local names = {}
      for i = 0, 15 do names[i] = mp.rawName(i) end
      local sig = mode .. "|" .. table.concat(names, "|", 0, 15)
      if not entry and sig == ly.sig and ly.m.unm == 0 then return false end
      if entry then ly.m:reset() end
      ly.sig = sig
      local page = ly.m:update(names, mode)
      if not entry and ly.m.reading.assigned == 0 then return false end   -- still loading
      ly.page = page and page.id
      if page then
        for i, s in pairs(S.qm.resolve(ly.c, page, ly.m.reading).slots) do
          place[i] = s.src or -1
          if s.src and (s.label or s.color) then at[i] = { color = s.color, label = s.label and s.label .. string.rep(" ", 4 - #s.label) } end
        end
      end
    elseif ly then ly.page = nil end
    local t = {}
    for i = 0, 15 do t[#t + 1] = (place[i] or i) .. ":" .. (at[i] and (at[i].label or "") .. (at[i].color or "") or "") end
    local key = table.concat(t, "|")
    if key == mp.placeKey then return false end
    mp.placeKey, mp.place, mp.at = key, place, at
    return true
  end
  function mp.rebind()                                     -- the MPC's own turn path follows the order
    local m = qlinkMappings()
    if not m then return end
    for ch = 0, 15 do
      local want = mp.qof[ch] or ch
      if (nativeBound and isQ(cur) or hyb[ch]) and Q.src[ch] ~= want then
        if (Q.src[ch] or 0) >= 0 then callm(m, "RemoveInfiniteCCToQLink", ch, CCLO) end
        if want >= 0 then callm(m, "AddInfiniteCCToQLink", ch, CCLO, want) end
        Q.src[ch] = want
      end
    end
  end
  function mp.follow(entry)
    if not mp.recognize(entry) then return end
    log("Q-Link layout: " .. tostring(mp.ly and mp.ly.page or "none"))
    mp.route()
    mp.rebind()
    if not (isQ(cur) or mp.hybMode()) then return end
    if mp.hybMode() then updateHyb() end
    readQ(true)
    sendQState()
    qsSweep = 0                                            -- from the start: a running one has sent the old order already
  end
  function mp.qwait()
    if not mp.qdue then return false end
    if not mp.qseen and qsig() ~= mp.qsig then mp.qseen = true; mp.qdue = math.min(mp.qdue, tick + 5) end
    if tick < mp.qdue then return true end
    mp.qdue = nil
    return false
  end
  function mp.demanded(mode)                               -- the page's mode demand goes out now
    mp.qsig, mp.qseen, mp.qdue = qsig(), false, tick + (mode == mp.qmode and 10 or 40)
  end
  function mp.obj(k)                                       -- the MPC object encoder k names, whether or not it is in use
    local r = mp.cells[k]
    if not r then return nil end
    local s = r.source
    if s.type == "track" then
      local ok, t = pcall(function() return mpc.tracks.normalTracks[s.index - 1] end)
      return ok and t or nil
    end
    if s.type == "qlink" then return nil end
    resolveB()
    return (s.type == "submix" and SUBS or s.type == "return" and RETS or MASTS)[s.index]
  end
  function mp.free(k)                                      -- no channel behind it, and it may show the Q-Link
    local r = mp.cells[k]
    if r == nil then return false end
    return r.source.type == "qlink" or mp.page.fallback ~= nil and r.fallback and trim(getv(prop(k, "Name"))) == ""
  end
  function mp.lastMode()                                   -- the page takes the Q-Link mode as it finds it
    local p = mp.pages[cur]
    return p ~= nil and QNUM[p.qlinkMode or p.fallback and p.fallback.mode] == 0
  end
  function mp.seeMode()                                    -- the mode may have been changed on the MPC itself
    if tick - (mp.modeAt or -1000) < (S.link.on and 10 or 100) then return end   -- our own command is still on its way
    local t = not S.link.on and mp.read(SYNC_DIR .. "/panel.json")
    local m = S.link.mode() or t and tonumber(t:match('"mode":(%d+)'))
    if m and m ~= mp.qmode then mp.qmode = m; log("mode sync: the MPC is in qlink mode " .. m) end
    return m
  end
  local function pageMode(n)                               -- the mode of a page that shows nothing but the Q-Links of one mode, else nil
    local p = mp.pages[n]
    if not p then return isQ(n) and QMODE[n] or nil end
    for _, s in ipairs(p.slots) do if s.source.type ~= "qlink" then return nil end end
    local m = #p.slots > 0 and QNUM[p.qlinkMode or p.fallback and p.fallback.mode]
    return m and m > 0 and m or nil
  end
  -- The way back of the mode sync: another mode chosen on the MPC takes the E16 from a page of Q-Links to the one of that mode,
  -- built-in or mapped. Only a change counts: a mode the MPC refused must not send the E16 back.
  function mp.followMode()
    if tick % (S.link.on and 10 or 25) ~= 0 or S.learn.k then return end
    local here = pageMode(cur)
    if not here then mp.saw, mp.go = nil, nil return end
    local m = mp.seeMode()
    if not m then return end
    if mp.go and (mp.go.from ~= cur or mp.go.mode ~= m or mp.go.n > 3) then mp.go = nil end
    if mp.saw and m ~= mp.saw and m ~= here then
      hybModeSet = false
      for p = 16, 1, -1 do if pageMode(p) == m then mp.go = { page = p, from = cur, mode = m, n = 0 } end end
    end
    mp.saw = m
    if mp.go then
      if mp.go.n == 0 then log("mode sync: the E16 goes to page " .. mp.go.page) end
      mp.go.n = mp.go.n + 1                                -- again until it is there: a message can get lost
      cc(0, CCGOTO, mp.go.page - 1)
    end
  end
  function mp.hybMode()                                    -- the Q-Link mode of the current page's hybrid cells, nil = none
    local p = mp.pages[cur]
    if p then
      local n = QNUM[p.qlinkMode or p.fallback and p.fallback.mode]
      return n == 0 and mp.qmode or n                      -- 0 = not known (yet): the Q-Links show anyway, without a layout
    end
    return cur == HYBRID.page and QMODE[HYBRID.srcPage] or nil
  end

  local function value(k)
    local n = PROP[mp.st[k].param]
    return n and q(getv(prop(k, n))) or 0
  end
  function mp.scan(k)                                      -- read encoder k's channel; true = its cell looks different now
    local r, c = mp.cells[k], mp.st[k]
    local name = r and trim(getv(prop(k, "Name"))) or ""
    local kind = name ~= "" and "ch" or hyb[k] and "q" or "dark"
    local sig = kind
    if kind == "ch" then
      c.name, c.param = name, M.param(mp.page, r, mp.sends)
      c.mute, c.solo = yes(getv(prop(k, "Mute"))), yes(getv(prop(k, "Solo")))
      c.label = M.label(r, name, M.sendOf(mp.page, r, mp.sends), mp.abbr)
      if S.rec.active and uses(r, "recMaster") then c.label = M.recLabel(r.source, mp.abbr)
      elseif c.mute and (r.param == "volume" or uses(r, "toggleMute")) then c.label = "MUTE"
      elseif c.solo and uses(r, "toggleSolo") then c.label = "SOLO" end
      c.colour = M.color(mp.map, r, c.param) or trackColour(k)
      c.style = SCALE[r.display] | (r.valueLed and 4 or 0) | (r.meter and 8 or 0) | (PROP[c.param] and 0 or 16)
      sig = c.label .. "|" .. c.colour .. "|" .. c.style .. "|" .. c.param
    end
    c.kind = kind
    if sig == c.sig then return false end
    c.sig, c.val = sig, value(k)
    return true
  end

  -- ---------- to the E16
  function mp.sendPages()                                  -- which pages are mapped, and: from here on the data is for page cur
    local b = 0
    for p in pairs(mp.pages) do b = b | 1 << (p - 1) end
    for i = 0, 2 do cc(0, CCPAGES + i, b >> (7 * i) & 127) end
    cc(0, CCPAGES + 3, cur - 1)
  end
  local function stream(kind, a, b, s)                     -- a title: whole or not at all, see stream() in e16mixer.lua
    local bytes = { a, b }
    for i = 1, math.min(#s, 24) do
      local x = s:byte(i)
      bytes[#bytes + 1] = x == 45 and 2 or x               -- '-' once got lost on this wire (see sendFullValue)
    end
    local sum = kind + #bytes
    cc(0, CCSTREAM, kind)
    for _, x in ipairs(bytes) do sum = sum + x; cc(0, CCSTREAM + 1, x) end
    cc(0, CCSTREAM + 3, #bytes)                            -- the exact count: lost bytes can cancel out in a 7-bit sum
    cc(0, CCSTREAM + 2, sum & 127)
  end
  local function tag() return M.recTag(mp.tb, S.stem and S.stem.active, S.rec.active) end
  local function record(k)                                 -- one cell: 10 messages, the last one makes it count
    local c = mp.st[k]
    if mp.force[k] then
      cc(k, CCRESET, 1)
      mp.force[k] = nil
      mp.ign[k] = tick + 5                                 -- turns already on their way still mean the old value
    end
    if c.kind == "q" then cc(k, CCHYB, 1) return end       -- its content comes with the Q-Link sweep
    -- The E16 takes a style only for the cell whose CC 10 came last. While that is the last cell it also takes what else comes on
    -- channel 15 (LEARN, names, REC) for a part of the cell and drops it, so a CC 10 of the first cell ends it.
    local function finish(style)
      cc(k, CCSTYLE, style)
      if k == 15 then cc(0, CCHI, 0) end
    end
    if c.kind == "dark" then cc(k, CCHI, 0) finish(64) return end
    sendVal(k, c.val)
    c.sentv = c.val
    sendName(k, c.label .. string.rep(" ", 4 - #c.label))
    cc(k, CCR0, ((c.colour >> 16) & 255) >> 1)
    cc(k, CCR0 + 1, ((c.colour >> 8) & 255) >> 1)
    cc(k, CCR0 + 2, (c.colour & 255) >> 1)
    finish(c.style)
  end
  local function lineText()
    local t = tag()
    local v = mp.lineV
    if mp.line:sub(1, 1) == "q" then
      local k, qo = mp.lineK, ql(mp.lineK)
      local vs = trim(Q.qtxt[k])
      v = { name = trim(qnrm(getv(qo and qo.TargetName))), short_name = trim(Q.qname[k]), value = vs:match("^Bar:%s*(%d+)$") or vs,
        title = M.title(mp.page, mp.sends) }
    end
    return M.titleLine(mp.tb, M.titleValue(mp.tb, 24 - (#t > 0 and #t + 1 or 0), v), t)
  end
  function mp.names()                                      -- the page picker's names, one per call; then the slow repeat
    if tick % 50 == 0 then
      mp.nameHeal = (mp.nameHeal or 0) % 16 + 1
      mp.namePend[mp.nameHeal] = true
    end
    if tick % 4 ~= 2 then return end
    for n = 1, 16 do
      if mp.namePend[n] then
        mp.namePend[n] = nil
        local p = mp.pages[n]
        if p then
          local s = type(p.short) == "string" and p.short ~= "" and p.short or M.title(p, mp.sends)
          stream(3, n - 1, 0, (s:gsub("[^\32-\126]", "?"):sub(1, 11)))
          return
        end
      end
    end
  end
  function mp.allNames() for n = 1, 16 do mp.namePend[n] = true end end
  function mp.flush()
    if mp.titlePend and wireCC <= 24 then
      mp.titlePend = nil
      stream(0, 0, ALIGN[mp.tb.align] or 0, M.titleLine(mp.tb, M.title(mp.page, mp.sends), tag()))
    end
    if mp.linePend and wireCC <= 24 and tick - mp.lineAt >= (mp.linePend == 2 and 3 or 0) then
      local kind = mp.linePend
      mp.linePend = nil
      if not mp.line then stream(1, 0, 0, "")
      else
        local s = lineText()
        if kind == 1 or s ~= mp.lineText or mp.again then
          stream(kind, mp.lineK, mp.tb[mp.line:sub(1, 1) == "q" and "qlink" or "mixer"] == "turning" and mp.tb.seconds or 0, s)
        end
        if kind == 1 then mp.repeatAt = tick + 15 end      -- once more, in case it got lost
        mp.lineText, mp.lineAt, mp.again = s, tick, nil
      end
    end
    for k = 0, 15 do
      if wireCC > 40 then return end
      if mp.dirty[k] or mp.force[k] then mp.dirty[k] = nil; record(k) end
    end
    for k = 0, 15 do
      local c = mp.st[k]
      if wireCC > 60 then return end
      if c.kind == "ch" and c.val ~= c.sentv then sendVal(k, c.val); c.sentv = c.val end
    end
  end

  -- ---------- the title follows the control moved last
  local function unline()
    if mp.line then mp.line, mp.linePend = nil, 1 end
  end
  function mp.touch(k, key, lit, fresh)                    -- lit: a finished value ("on"), else the live number
    if mp.tb.mixer == "off" then unline() return end
    local id = "m" .. k .. key
    if id == mp.line and not fresh and tick - mp.lineAt < 50 then return end
    local r, c = mp.cells[k], mp.st[k]
    local v = { name = c.name, short_name = M.short(c.name, 4, mp.abbr), param = PNAME[key], short_param = M.paramShort(mp.map, key),
      title = M.title(mp.page, mp.sends), value = lit or "" }
    if not lit and r.display ~= "none" then
      v.value, v.max = r.display == "db" and "\1 dB" or "\1", r.display == "pan" and 3 or 4
    end
    mp.line, mp.lineK, mp.lineV, mp.linePend, mp.lineT = id, k, v, 1, tick
  end
  function mp.touchQ(k, fresh)
    if mp.tb.qlink == "off" then unline() return end
    if "q" .. k == mp.line and not fresh and tick - mp.lineAt < 50 then return end
    mp.line, mp.lineK, mp.linePend, mp.lineT = "q" .. k, k, 1, tick
  end
  function mp.shown()                                      -- the title as the E16 has it: text, encoder whose number goes in at mark 1, alignment
    local al = ALIGN[mp.tb.align] or 0
    if mp.line then
      local h = mp.tb[mp.line:sub(1, 1) == "q" and "qlink" or "mixer"] == "turning" and mp.tb.seconds or 0
      if h == 0 or tick - math.max(mp.lineT or 0, S.web.at[mp.lineK] or -1000) < h * 50 then return lineText(), mp.lineK, al end
    end
    return M.titleLine(mp.tb, M.title(mp.page, mp.sends), tag()), nil, al
  end
  function mp.qline(k)                                     -- a Q-Link's text changed (sendFullValue / sendFullName)
    if mp.line == "q" .. k and not mp.linePend then mp.linePend = 2 end
  end

  -- ---------- from the E16
  function mp.enter()                                      -- the E16 landed on a mapped page (or came back): it shows nothing yet
    mp.page = mp.pages[cur]
    mp.cells = M.slots(mp.map, mp.page)
    mp.tb, mp.abbr = M.titleBar(mp.map, mp.page), M.abbr(mp.map)
    mp.st, mp.dirty, mp.force, mp.ign, mp.drop, mp.vu = {}, {}, {}, {}, {}, {}
    mp.line, mp.linePend, mp.repeatAt, mp.titlePend, mp.fb, mp.lineAt = nil, nil, nil, true, 0, -1000
    for k = 0, 15 do
      mp.st[k] = {}
      mp.scan(k)
      mp.dirty[k] = true
    end
    mp.flush()
    if mp.hybMode() then updateHyb() end                   -- its mode demand belongs to the page entry
  end
  local function rescan()
    for k = 0, 15 do if mp.scan(k) then mp.dirty[k] = true end end
  end
  function mp.rec()                                        -- a recording started or ended
    mp.titlePend = true
    if mp.line then mp.linePend, mp.again = 2, true end
    rescan()
  end
  function mp.turn(k, x)
    local c = mp.st[k]
    local n = c and c.kind == "ch" and PROP[c.param]
    if not n then return end
    if popupOpen() or mp.force[k] or tick < (mp.ign[k] or 0) then mp.drop[k] = true return end
    local pr = write(k, n, x / FULL)
    if not pr then return end
    c.val = q(getv(pr))
    c.sentv = c.val                                        -- the read-back is what the MPC holds: no echo
    mp.touch(k, c.param)
  end
  local function set(k, x)
    local c = mp.st[k]
    local n = PROP[c.param]
    local pr = n and write(k, n, x)
    if not pr then return end
    c.val, mp.force[k] = q(getv(pr)), true
    mp.touch(k, c.param, nil, true)
  end
  local function toggle(k, name)                           -- "Mute" / "Solo", both ways like applyMute
    local t, p = slot(k), prop(k, name)
    local v = getv(p)
    if v == nil then v = select(2, callm(t, "Get" .. name)) end
    local on = not yes(v)
    callm(t, "Set" .. name, on)
    setv(p, on)
    mp.touch(k, name:lower(), on and "on" or "off", true)
    rescan()
  end
  function mp.act(k, which)                                -- which = "press" | "hold"
    local r, c = mp.cells[k], mp.st[k]
    if not r or not c or popupOpen() then return end
    if r[which].action == "newTrack" then S.newTrack(r[which].kind) return end   -- on a place without a channel too
    if r.source.type == "qlink" and (r[which].action == "gotoPage" or r[which].action == "recStems") then
      mp.run(k, r[which])
      return
    end
    if c.kind == "q" then
      if which == "press" then mp.touchQ(k, true); applyToggle(k) end
      return
    end
    if c.kind ~= "ch" then return end
    mp.run(k, r[which])
  end
  function mp.run(k, a)
    local r = mp.cells[k]
    if a.action == "toggleMute" then toggle(k, "Mute")
    elseif a.action == "toggleSolo" then toggle(k, "Solo")
    elseif a.action == "toggleMinMax" then set(k, value(k) > 0 and 0 or 1)
    elseif a.action == "setValue" then set(k, a.value)
    elseif a.action == "cycleSend" then
      local key = M.key(mp.page, r)
      M.cycle(mp.page, r, mp.sends)
      for i = 0, 15 do
        local o = mp.cells[i]
        if o and o.param == "activeSend" and M.key(mp.page, o) == key then mp.force[i] = true end
      end
      rescan()
      unline()
      mp.titlePend = true
    elseif a.action == "gotoPage" then
      for n, p in pairs(mp.pages) do if p.id == a.page then cc(0, CCGOTO, n - 1) end end
    elseif a.action == "recStems" then S.stemToggle()
    elseif a.action == "recMaster" then S.recToggle(k) end
    mp.flush()
  end

  -- ---------- 20 ms
  function mp.tick()
    if tick % 25 == 0 then
      if mp.lastMode() then mp.seeMode() end
      if mp.hybMode() then updateHyb() end
      rescan()
    elseif mp.qdue and tick % 3 == 0 then
      updateHyb()                                          -- the MPC is switching: do not wait for the half second
      if not mp.qdue then rescan() end
    end
    for k = 0, 15 do
      local c = mp.st[k]
      if c.kind == "ch" then c.val = value(k) end
      if mp.drop[k] and not mp.force[k] and tick >= (mp.ign[k] or 0) then
        mp.drop[k], mp.force[k] = nil, true                -- the E16 believes in a turn that never happened
      end
    end
    if tick % 8 == 0 then                                  -- the constant repeat, one cell at a time: a lost message heals
      mp.heal = ((mp.heal or 0) + 1) % 16
      mp.dirty[mp.heal] = true
    end
    if tick % 125 == 0 then mp.titlePend = true end
    if mp.repeatAt and tick >= mp.repeatAt then
      mp.repeatAt = nil
      if mp.line and not mp.linePend then mp.linePend, mp.again = 2, true end
    end
    mp.flush()
    if mp.hybMode() then pollQ() end
  end
  function mp.meters()                                     -- VU and clip flash for every cell with a meter, whatever its page
    if not (CFG.meterVU and connected and mp.pages[cur]) or tick % 25 == 0 then return end
    local cand, fb = {}, 0
    for k = 0, 15 do
      local r, c = mp.cells[k], mp.st[k]
      if r and r.meter and c.kind == "ch" then
        local s = r.source
        local lv, clip
        if s.type == "output" then
          lv, clip = pv[s.index - 1], clipAt[s.index - 1]
        else
          local f = getv(prop(k, "Volume"))
          local i = s.type == "return" and s.index + 7 or s.index - 1
          if s.type == "track" then lv, clip, TVU.tvol[i] = TVU.tpv[i], TVU.tclip[i], f
          else lv, clip = TVU.spv[i], TVU.tclip[i + 128] end
          local own = TVU.own(s.type == "track" and i or i + 128)
          if own then lv = math.max(own[1], own[2])        -- the MPC measures after the fader
          elseif lv then lv = c.mute and 0 or lv * faderGain(type(f) == "number" and f or 1) end
        end
        if lv then
          local x = math.max(0, math.min(127, math.floor((dbfs(lv) + 60) / 60 * 127 + 0.5)))
          if x ~= mp.vu[k] then cand[#cand + 1] = { k, x, math.abs(x - (mp.vu[k] or 0)) } end
          if tick - (clip or -1000) < 25 then fb = fb | 1 << k end
        end
      end
    end
    table.sort(cand, function(a, b) return a[3] > b[3] end)
    for _, e in ipairs(cand) do cc(e[1], 9, e[2]); mp.vu[e[1]] = e[2] end
    if fb ~= mp.fb or (fb > 0 and tick - (mp.fbAt or 0) >= 10) then
      mp.fb, mp.fbAt = fb, tick
      for i = 0, 2 do cc(15, CCFLASH0 + i, fb >> (7 * i) & 127) end
    end
  end

  -- ---------- the file
  function mp.missing(path)                                -- true only when that is certain
    return select(2, S.lib.read(path)) == "none"
  end
  local function read(path, known)                         -- -> text, signature | nil, signature ("none" = no file) | nil
    local ok, why = S.lib.open()
    if not ok then
      if not mp.said then mp.said = true log("mapping: " .. why .. ", mapped pages are off") end
      return nil
    end
    return S.lib.read(path, known)
  end
  mp.read = read
  local function int(x, a, b)
    x = type(x) == "number" and math.tointeger(x)
    return x and x >= a and x <= b and x or nil
  end
  local function goodLook(o)                               -- the fields a page, its defaults and its slots share
    if o == nil then return true end
    if type(o) ~= "table" then return false end
    local t = o.turn
    if t ~= nil and not (type(t) == "table" and (PROP[t.param] or t.param == "none" or t.param == "activeSend")) then return false end
    for _, w in ipairs({ "press", "hold" }) do
      local a = o[w]
      if a ~= nil and not (type(a) == "table" and ACTIONS[a.action] and (a.action ~= "setValue" or type(a.value) == "number" and a.value >= 0 and a.value <= 1)) then return false end
    end
    for _, w in ipairs({ "label", "color", "sendGroup" }) do if o[w] ~= nil and type(o[w]) ~= "string" then return false end end
    return o.display == nil or o.display == "auto" or SCALE[o.display] ~= nil
  end
  local function goodPage(p)
    if type(p) ~= "table" or not int(p.e16page, 1, 16) or type(p.id) ~= "string" or type(p.title) ~= "string"
      or type(p.slots) ~= "table" or not goodLook(p.defaults) then return false end
    if p.fallback and not (type(p.fallback) == "table" and QNUM[p.fallback.mode]) then return false end
    if p.qlinkMode ~= nil and not QNUM[p.qlinkMode] then return false end
    for _, n in ipairs(type(p.sends) == "table" and p.sends or {}) do if not int(n, 1, 4) then return false end end
    for _, s in ipairs(p.slots) do
      if not goodLook(s) or not int(s.e16, 0, 15) or type(s.source) ~= "table" or not MAXN[s.source.type]
        or not int(s.source.index, 1, MAXN[s.source.type]) then return false end
      if s.source.type == "qlink" and not (p.qlinkMode or p.fallback) then return false end
      s.e16, s.source.index = math.tointeger(s.e16), math.tointeger(s.source.index)
    end
    return true
  end
  function mp.parse(text)                                  -- -> map, pages | nil, why
    local ok, map = pcall(S.qjson.decode, text)
    if not ok then return nil, tostring(map) end
    if type(map) ~= "table" or map.format ~= "oxie16-mapping" or map.version ~= 1 or type(map.pages) ~= "table" then
      return nil, "not a mapping file this version knows"
    end
    if not goodLook(map.defaults) then return nil, "defaults" end
    local pages = {}
    for i, p in ipairs(map.pages) do
      local okp, good = pcall(goodPage, p)
      if okp and good and not pages[math.tointeger(p.e16page)] then
        pages[math.tointeger(p.e16page)] = p
        local okt, why = pcall(function()                  -- one dry run: a broken page must not reach the timer
          for _, r in pairs(M.slots(map, p)) do M.label(r, "Track 1", 1, M.abbr(map)); M.color(map, r, "volume") end
          local tb = M.titleBar(map, p)
          M.titleLine(tb, M.titleValue(tb, 24, { name = "Track 1", param = "Volume", value = "\1 dB", max = 4, short_param = M.paramShort(map, "volume") }), M.recTag(tb, true, true) .. M.title(p, {}))
          return 1 + tb.seconds
        end)
        if not okt then pages[math.tointeger(p.e16page)] = nil; log("mapping: page " .. i .. " skipped: " .. tostring(why)) end
      else log("mapping: page " .. i .. " skipped: something in it is not valid") end
    end
    return map, pages
  end
  function mp.apply(map, pages)
    for i = 0, 15 do hybOff(i) end
    hybDemanded = false                                    -- the new file may want another Q-Link mode
    mp.map, mp.pages = map, pages
    mp.on = mp.on or next(pages) ~= nil                    -- once a mapping ran, the E16 also has to hear that it is gone
    if not connected then return end
    if mp.on then mp.sendPages(); mp.allNames(); stream(1, 0, 0, "") end
    refresh()
  end
  -- Without a file the default mapping counts, and a page a file leaves out comes from it too: what works without a file
  -- and what templates/default.json says is one and the same. S.builtin (tests only) = the code from before the mappings.
  function mp.use(map, pages)                              -- map = nil: no file
    mp.isDef = not map
    if S.builtin then mp.apply(map, pages or {}) return end
    local dflt = M.default()
    map, pages = map or dflt, pages or {}
    for _, p in ipairs(dflt.pages) do
      if not pages[p.e16page] then
        if map ~= dflt then p.id = "#" .. p.e16page end    -- the file may use the same names elsewhere
        pages[p.e16page] = p
      end
    end
    mp.apply(map, pages)
  end
  function mp.poll()                                       -- at load and every 2 s: a new file takes effect by itself
    local text, sig = read(PATH, mp.sig)
    if not sig or sig == mp.sig then return end
    mp.sig, mp.bad = sig, nil
    if not text then
      if not mp.isDef then log("mapping: the file is gone, back to the default mapping"); mp.use() end
      return
    end
    local map, pages = mp.parse(text)
    if not map then mp.bad = tostring(pages); log("mapping: file not used: " .. tostring(pages)) return end
    local n = 0
    for _ in pairs(pages) do n = n + 1 end
    log(string.format("mapping: loaded [%s], %d pages, %d bytes", tostring(type(map.meta) == "table" and map.meta.name or "?"), n, #text))
    mp.use(map, pages)
  end
  function mp.layouts(text)                                -- text of qlinks.json, nil = there is none
    if not text then mp.ly, mp.lybad = nil, nil
    else
      local ok, c, errs = pcall(function() return S.qm.compile(S.qjson.decode(text)) end)
      local why = not ok and tostring(c) or errs[1] and errs[1].path .. ": " .. errs[1].msg or nil
      mp.lybad = why
      if why then log("Q-Link layouts: " .. why) end
      if not ok or #c.pages == 0 and why then return end   -- a broken file changes nothing
      -- a new screen counts at once: a half-loaded one does not fit any layout, and an empty reading changes nothing
      mp.ly = { c = c, m = S.qm.new(c, { stable_reads = 1, unmatch_reads = 2, unmatch_min = 1 }) }
      log("Q-Link layouts: loaded, " .. #c.pages)
    end
    if connected then mp.follow(true) end
  end
  function mp.pollLayouts()
    local text, sig = read(QPATH, mp.lysig)
    if not sig or sig == mp.lysig then return end
    local had = mp.lysig ~= nil and mp.lysig ~= "none"
    mp.lysig = sig
    if text or had then mp.layouts(text) end
  end
  function mp.watch()
    local ok, err = pcall(mp.poll)
    if ok then ok, err = pcall(mp.pollLayouts) end
    if not ok and err ~= mp.err then mp.err = err; log("mapping: " .. tostring(err)) end
  end
end

-- ---------------------------------------------------------------- QUICK LEARN
-- Hold an encoder that shows a Q-Link of Project 1, Project 2 or Track, move a control on the MPC, let go: the Q-Link
-- now moves that control. The MPC's own LEARN does the work, switched by S.link, or by the Sidekick add-in where that does
-- not work (the commands in tools/sidekick-addin/panel.c, its state in panel.json; an MPC OS neither knows = nothing happens).
-- With LEARN on and its Add box off, a touch of the Q-Link clears it at once, so a hold by accident would cost the
-- assignment. So Add is on while learning, and the old assignment goes only after a new one has arrived. LEARN's
-- boxes are put back afterwards. The E16 repeats CC 95 five times a second while the encoder is down: when it falls
-- silent, LEARN goes off by itself.
do
  local L = {}                                             -- L.k = the encoder that is learning, nil = none
  S.learn = L
  local MODES, NONE = { [4] = true, [5] = true, [12] = true }, "2147483647"   -- the parameter id of an empty assignment
  local function status()
    if S.link.on then return S.link.status() end
    local t = S.mp.read and S.mp.read(SYNC_DIR .. "/panel.json")
    if not t then return nil end
    local function flag(n) local v = t:match('"' .. n .. '":(%a+)'); if v == "true" then return true elseif v == "false" then return false end end
    local st = { learn = flag("learn"), add = flag("learn_add"), range = flag("learn_range"), clear = flag("learn_clear"),
      beh = t:match('"learn_behaviour":"(%a+)"'), mode = tonumber(t:match('"mode":(%d+)')), all = {}, n = 0 }
    local qn, list = t:match('"assign":{"q":(%d+),"targets":%[(.-)%]}')
    st.q = tonumber(qn)
    for track, param, typ in (list or ""):gmatch('{"track":"(.-)","name":".-","param":(%-?%d+),"type":(%-?%d+)') do
      st.all[#st.all + 1] = param ~= NONE and track .. "|" .. param .. "|" .. typ or false
      if param ~= NONE then st.n = st.n + 1 end
    end
    st.sig = ""
    for _, x in ipairs(st.all) do st.sig = st.sig .. (x or "-") .. "\n" end
    return st
  end
  local function target(k)                                 -- -> the MPC Q-Link (0..15) behind encoder k and its mode
    local mode = isQ(cur) and QMODE[cur] or S.mp.hybMode()
    mode = mode and S.mp.seeMode() or mode                 -- the encoders show what the MPC is in, also when it was switched there
    if not MODES[mode] then return nil end
    if not isQ(cur) then
      if pgd(cur).map then
        if not S.mp.free(k) then return nil end
        local r = S.mp.cells[k]
        if r.hold.action == "newTrack" then return nil end
        if r.source.type == "qlink" and (r.hold.action == "gotoPage" or r.hold.action == "recStems") then return nil end
      elseif not hyb[k] and (getv(prop(k, "Name")) or "") ~= "" then return nil end
    end
    local i = S.mp.qof[k] or k
    if i < 0 then                                          -- an empty place of a layout: the first Q-Link nobody uses
      for n = 0, 15 do if S.mp.rawName(n) == "" then return n, mode end end
      return nil
    end
    return i, mode
  end
  local function go(state) L.state, L.at = state, tick end
  local function tell(v) L.told, L.toldAt = v, tick; cc(15, 95, v) end
  local function restore()
    if not L.old then return end
    if not L.old.add then S.side("qlink learn add off") end
    if L.old.range then S.side("qlink learn range on") end
    if L.old.beh and L.old.beh ~= "none" then S.side("qlink learn behaviour " .. L.old.beh) end
    L.old = nil
  end
  local function close(why)
    if L.on then S.side("qlink learn off") end
    restore()
    S.side("qlink learn select 0")
    log(string.format("learn: encoder %d, Q-Link %d: %s", L.k + 1, L.i + 1, why))
    if L.told then tell(0) end
    if L.got then L.due = tick + 5 end
    L.k, L.on, L.told, L.fin, L.got = nil, nil, nil, nil, nil
  end
  function L.stop()
    if L.k then close("script stopped") end
    if S.link.on then S.link.flush() end                   -- no timer comes any more
  end
  function L.hold(v)                                       -- CC 95: 1..16 = this encoder is down, 0 = let go
    if tick - (L.seen or -1000) > 40 then L.no = nil end   -- that hold is over, its 0 got lost
    L.seen = tick
    if v == 0 then
      L.no = nil
      if L.k then L.fin = L.fin or "released" end
      return
    end
    local k = v - 1
    if L.k and k ~= L.k then L.fin = L.fin or "released" end
    if L.k or L.no == k or k > 15 then return end
    L.no = k                                               -- once per hold
    if popupOpen() then return end
    local i, mode = target(k)
    if not i or not S.side("qlink learn select " .. i + 1) then return end
    L.k, L.i, L.mode, L.page, L.again, L.removed, L.due = k, i, mode, cur, nil, nil, nil
    go("select")
  end
  function L.turned(k) if k == L.k and not L.told then L.fin = "turned" end end   -- push and turn = fine: LEARN goes off again

  local function touch()
    local ok, o = pcall(function() return mpc.controlSurface.qlinks[L.i] end)
    if ok then callm(o, "Touch") end
  end
  local function show()                                    -- the new parameter on its encoder and in the title
    if S.mp.hybMode() then updateHyb() end
    S.mp.follow()
    readQ(true)
    sendQState()
    for k = 0, 15 do
      if (S.mp.qof[k] or k) == L.i and (isQ(cur) or hyb[k]) then
        lastTurn = k
        Q.qfullAt[k] = nil                                 -- a new name: the end of the sweep sends it at once
        if pgd(cur).map then S.mp.touchQ(k, true) end
      end
    end
  end
  function L.step()
    if L.due and tick >= L.due and connected and not popupOpen() then
      L.due = nil
      if cur == L.page then show() end
    end
    if not L.k then return end
    if L.told and tick - L.toldAt >= 25 then tell(L.told) end
    if not connected or tick - L.seen > 50 then L.fin = L.fin or "connection lost" end
    if cur ~= L.page then L.fin = "page changed" end
    if tick % 3 ~= 0 then return end
    local st, age = status(), tick - L.at
    if L.state == "select" then
      if L.fin then return close(L.fin) end
      if st and age >= 6 and st.q == L.i and st.mode == L.mode and st.learn == false and st.clear and st.add ~= nil and st.n < 7 then
        L.base, L.known = st.sig, {}
        for _, x in ipairs(st.all) do if x then L.known[x] = true end end
        L.old = { add = st.add, range = st.range, beh = st.beh }
        if not st.add then S.side("qlink learn add on") end
        if st.range then S.side("qlink learn range off") end
        if st.beh and st.beh ~= "none" then S.side("qlink learn behaviour none") end
        S.side("qlink learn on")
        L.on = true
        go("arm")
      elseif age > 60 then
        close(not st and "the MPC does not answer, and the Sidekick add-in is not running" or string.format("not possible (LEARN %s, mode %s instead of %d, Q-Link %s, %d assignments)",
          tostring(st.learn), tostring(st.mode), L.mode, tostring(st.q), st.n))
      end
    elseif L.state == "arm" then
      if L.fin then return close(L.fin) end
      if st and st.learn and st.add and not st.range and (st.beh or "none") == "none" and not popupOpen() then
        touch()
        tell(L.k + 1)
        go("listen")
      elseif age > 60 then close("LEARN did not switch on") end
    elseif L.state == "listen" then
      if st and st.q == L.i and st.mode == L.mode and st.sig ~= L.base then
        if not L.got then log("learn: got " .. st.sig:gsub("\n", " ")); tell(L.k + 17) end
        if L.got ~= st.sig then L.got, L.due = st.sig, tick + 5 end
      end
      if age > 3000 then L.fin = L.fin or "time is up" end
      if not L.fin then return end
      if L.fin == "released" and not L.got then            -- a last look, then the other order: control first, Q-Link second
        L.last = L.last or tick
        if tick - L.last < 9 then return end
        if not L.again then
          L.again, L.last = true, tick + 12
          if not popupOpen() then touch() end
          return
        end
      end
      L.last = nil
      S.side("qlink learn off")
      go("tidy")
    elseif L.state == "tidy" then                          -- one Q-Link, one parameter: the newest stays
      if not st or st.learn ~= false then
        if age > 60 then close(L.fin .. ", LEARN did not confirm it is off") end
        return
      end
      if not L.got then return close(L.fin .. ", nothing learned") end
      if cur ~= L.page or st.mode ~= L.mode or st.q ~= L.i then return close(L.fin .. ", learned, the old assignment stays as well") end
      if L.removed and #st.all >= L.removed and st.sig == L.left then
        if age > 60 then close("learned, but the old assignment could not be removed") end
        return
      end
      local out, first                                     -- an old one if there is any left, else the first of several new ones
      for n = #st.all, 1, -1 do
        if st.all[n] then
          first = n
          if L.known[st.all[n]] then out = n end
        end
      end
      out = st.n > 1 and (out or first) or nil
      if not out then return close("learned " .. st.sig:gsub("\n", " ")) end
      L.removed, L.left = #st.all, st.sig
      S.side(string.format("qlink learn remove %d %d", L.i + 1, out))
      go("tidy")
    end
  end
end

-- ---------------------------------------------------------------- LIVE VIEW
-- The picture of the E16 for the web editor, a small JSON text for the web server (tools/mpcweb, a program of its own; without it
-- all the rest works the same), only while somebody looks. Everything here comes from what this
-- script knows anyway, plus the 16 Q-Link names and texts, two per tick. W.hands is the way back: what somebody turns
-- or presses in the live view goes through the same doors as the E16's own messages, then the E16 is told.
do
  local W = { at = {}, qn = {}, qt = {}, ql = {}, qx = {}, mx = {}, k = 0 }           -- at[ch] = tick of the last turn
  S.web = W
  for k = 0, 15 do W.qn[k], W.mx[k] = "", 1 end
  local host = S.host(S.lib, "oxie16")
  function W.start()
    local ok, why = S.lib.open()
    if ok then why = select(2, host.start()) end
    log("web: " .. why)
  end
  local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
  local function str(s)
    return '"' .. tostring(s or ""):gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
  end
  local function cell(k)
    local moved = tick - (W.at[k] or -1000) < 50 and ',"m":1' or ""
    local d = pgd(cur)
    if isQ(cur) or hyb[k] then
      if (S.mp.qof[k] or k) < 0 then return '{"k":"dark"}' end
      return string.format('{"k":"q","q":%d,"l":%s,"t":%s,"x":%d,"c":%d%s}', (S.mp.qof[k] or k) + 1, str(Q.qname[k]), str(Q.qtxt[k] and Q.qtxt[k] ~= "" and valtext(Q.qtxt[k])),
        Q.qp[k] or 0, qthemeColor(k) or 0, moved)
    end
    if d.map then
      local c = S.mp.st[k]
      if not c or c.kind ~= "ch" then return '{"k":"dark"}' end
      return string.format('{"k":"ch","l":%s,"x":%d,"c":%d,"s":%d,"u":%d%s}', str(c.label), c.val or 0, c.colour or 0, c.style or 0, S.mp.vu[k] or 0, moved)
    end
    if not d.prop then return '{"k":"dark"}' end
    local vol = d.prop == "Volume"
    local vu = not vol and 0 or d.bank == 1 and TVU.tpc[k] or d.bank == 2 and (k >= 12 and pc[k] or k < 12 and TVU.spc[k]) or 0
    return string.format('{"k":"ch","l":%s,"x":%d,"c":%d,"s":%d,"u":%d%s}', str(vol and (S.recLabel(k) or mutd[k] and "MUTE") or names[k]), last[k] or 0, cols[k] or 0,
      vol and 13 or d.prop == "Pan" and 2 or 0, vu, moved)
  end
  -- MIXER of the web page: all channels, not only what the E16 shows. The page asks for it every second (op 1 with the
  -- part it shows); without that nothing here runs. The reads are spread out: what is on the screen first, the rest and
  -- colours slowly. Channel ids: tracks 0-127, submixes 128-135, returns 136-139, outputs 140-155.
  local X = { ch = {}, order = {}, at = -1000, first = 1, count = 8, sel = -1, find = 0, slow = 0, near = 0 }
  W.mix = X
  local VALS = { "Volume", "Pan", "Send1", "Send2", "Send3", "Send4" }
  local FLAGS = { [8] = "Mute", [9] = "Solo", [10] = "RecArm" }
  local function strip(id)
    if id < 128 then
      local ok, t = pcall(function() return mpc.tracks.normalTracks[id] end)
      return ok and t or nil
    end
    resolveB()
    if id < 136 then return SUBS[id - 127] elseif id < 140 then return RETS[id - 135] end
    return MASTS[id - 139]
  end
  local function get(o, name)                              -- false stays false, nil = there is no such thing
    local ok, p = pcall(function() return o[name] end)
    if ok then return getv(p) end
  end
  function X.on() return tick - X.at < 150 end
  function TVU.sides(id, l, r)
    local s = TVU.side[id] or { 0, 0 }
    TVU.side[id] = s
    s[1], s[2] = math.max(l, s[1] * 0.94), math.max(r, s[2] * 0.94)
  end
  local AUTO = { "Off", "Read", "Write" }                  -- the names the MPC itself uses
  local ROUTE = { "MonitorState", "InputPort", "InputChannel", "OutputPort", "OutputChannel" }
  function X.route(c, raw)
    for i, n in ipairs(ROUTE) do
      local ok, v = callm(mpc.tracks, "GetTrack" .. n, raw)
      c.midi[i] = ok and math.type(v) == "integer" and v or "null"
    end
    if c.midi[1] == "null" then c.midi = nil end           -- a firmware without it
  end
  -- The audio output of the tracks: no script function knows it, but the library does (tools/mpclib). A scan finds the tracks once, after that a few of them are read per tick.
  X.o = { map = {}, new = {}, page = {}, newPage = {}, dest = {}, newDest = {}, want = {}, set = 0, hw = 0, usb = 0, pairs = 0, n = 0, k = 0, last = -1e9 }
  function X.outs()
    local o = X.o
    if o.off then return end
    if not o.on then
      local ok, why = S.lib.open()
      o.on, o.off = ok, not ok
      if not ok then log("mixer: no outputs, inserts, meters and clip settings: " .. why) return end
    end
    if o.scan or o.due and tick >= math.max(o.due, o.last + 250) then
      if o.scan and tick % 5 ~= 0 then return end
      if not o.scan then o.due, o.last = nil, tick end
      local n = S.lib.scan()
      o.scan = n == nil
      if n then
        o.n, o.k, o.new, o.page, o.newPage, o.newDest = n, 0, {}, {}, {}, {}
        o.set, o.hw, o.usb, o.pairs = S.lib.routing()      -- can this firmware set them too?
        if o.n ~= o.said then
          o.said = o.n
          log(string.format("mixer: outputs of %d channels found, setting %s, inputs %d+%d, %d output pairs", o.n, o.set == 1 and "works" or "is off (" .. o.set .. ")", o.hw, o.usb, o.pairs))
        end
      end
      return
    end
    for _ = 1, math.min(4, o.n) do
      local key, x = S.lib.track(o.k)
      if key then
        if o.new[key] and o.new[key] ~= x then o.new[key] = -1 else o.new[key] = x end   -- two of one name: say nothing
        o.newPage[key] = o.newPage[key] and -1 or o.k
        local to = x >> 16 & 0xFF == 0 and S.lib.sendTo(o.k)    -- the key of the other track, "" = none, false = not known
        if to then o.newDest[key] = o.newDest[key] == nil and to end
      else o.due = o.due or tick + 25 end
      o.k = o.k + 1
      if o.k >= o.n then
        for key, x in pairs(o.new) do if x < 0 then o.new[key] = nil end end
        o.map, o.new, o.page, o.newPage, o.k = o.new, {}, o.newPage, {}, 0
        o.dest, o.newDest = o.newDest, {}
        for k, w in pairs(o.want) do                       -- what was set from here: did the MPC take it?
          local now = o.map[w.key]
          if w.to then now = o.dest[w.key] else now = now and now >> w.at & w.mask end
          if now == (w.to or w.x) then
            if tick >= w.due - 40 then o.want[k] = nil end
          elseif tick >= w.due then
            o.want[k] = nil
            log("mixer: " .. w.what .. " of " .. w.name .. " is " .. tostring(now) .. ", not " .. (w.to or w.x))
            X.tell("The MPC did not take the " .. w.what .. " of " .. w.name .. ".")
          else o.put(w) end                                -- the audio thread of the MPC does it a moment later
        end
        return
      end
    end
  end
  -- The insert effects of the channels on the screen, one channel a time: c.ins = per slot 0 empty, else the place of its name in
  -- X.fx, negative = off. The names come from the library, no script function has them.
  X.fx, X.fxAt = {}, {}
  function X.inserts(id)
    local o, c = X.o, X.ch[id]
    local page = c and c.key and o.page[c.key]
    if not o.on or not page or page < 0 then return end
    local ins, slot, n = {}, 0, 1
    while slot < n do
      local s, on; local x = 0
      n, s, on = S.lib.insert(page, slot, c.key)
      if n == 0 then c.ins = nil return end
      if s then
        s = trim(s)
        x = X.fxAt[s]
        if not x then x = #X.fx + 1; X.fx[x], X.fxAt[s] = str(s), x end
        if not on then x = -x end
      end
      slot = slot + 1
      ins[slot] = x
    end
    c.ins = "[" .. table.concat(ins, ",") .. "]"
  end
  function X.insert(id, slot, on)                          -- an insert on or off, with the function of the scripts
    local c = X.ch[id]
    if not c then return end
    local ok, why = pcall(function() return mpc.tracks.SetInsertEnabled(c.raw, slot, on) end)
    log("mixer: insert " .. (slot + 1) .. " of " .. c.name .. (on and " on " or " off ") .. tostring(ok) .. " " .. tostring(why))
    if not ok then X.tell("The MPC could not switch insert " .. (slot + 1) .. " of " .. c.name .. ".") end
    X.inserts(id)
  end
  -- A window on the MPC for one track. RequestModeChange takes the names of windows too, not only those of modes.
  function X.mode(name)
    local ok, why = pcall(function() return mpc.engineMode.RequestModeChange(name) end)
    log("mixer: window " .. name .. " " .. tostring(ok) .. " " .. tostring(why))
    if not ok then X.tell("The MPC did not open the window.") end
  end
  -- The list of inserts: RequestModeChange would show it for the track it had last. The button Track FX takes the selected one.
  function X.effects()
    local ok, why = pcall(function() mpc.controlSurface.trackFx.Press() end)
    pcall(function() mpc.controlSurface.trackFx.Release() end)
    log("mixer: Track FX " .. tostring(ok) .. " " .. tostring(why))
    if not ok then X.tell("The MPC did not open the window.") end
  end
  function X.effect(id, slot)                              -- the window of one effect, with the library, else the list
    local o, c, r = X.o, X.ch[id], nil
    local page = c and c.key and o.page[c.key]
    if o.on and page and page >= 0 then r = { S.lib.openInsert(page, slot, c.key) } end
    log("mixer: window of insert " .. (slot + 1) .. ": " .. (r and table.concat(r, " ") or "not known"))
    if r and r[1] == 1 then return end
    if r and r[1] == -2 then X.tell("There is no effect in insert " .. (slot + 1) .. ".") return end
    X.effects()
  end
  function X.open(id, go)                                  -- selects the track, then go()
    if popupOpen() then X.tell("Close the window on the MPC first.") return end
    if X.current() ~= id then callm(mpc.tracks, "SetCurrentTrack", X.ch[id].raw) end
    X.jump = { id = id, go = go, at = tick + 5, stop = tick + 50 }
  end
  function X.window(id, x)                                 -- 0 list of inserts, 1 track settings, 2-9 the effect in slot 1-8
    if not X.ch[id] or x > 9 then return end
    X.open(id, function() if x == 0 then X.effects() elseif x == 1 then X.mode("Track Settings") else X.effect(id, x - 2) end end)
  end
  function X.jumped()                                      -- once the track is the selected one
    local j = X.jump
    if tick < j.at then return end
    if X.current() ~= j.id then
      if tick >= j.stop then X.jump = nil; X.tell("The MPC did not select the track.") end
      return
    end
    X.jump = nil
    j.go()
  end
  local function look(id, all)                             -- read one channel; false = there is none
    local o = strip(id)
    local raw = o and get(o, "Name")
    local name, c = trim(raw), X.ch[id]
    if name == "" then
      if c then X.ch[id], X.sorted = nil, false end
      return false
    end
    if not c then
      c, all = { v = {} }, true
      X.ch[id], X.sorted = c, false
    end
    if all or name ~= c.name then
      local ok, col = callm(mpc.tracks, "GetTrackColour", name)
      if not ok or type(col) ~= "number" then col = get(o, "Colour") end
      c.colour = type(col) == "number" and math.floor(col) & 0xFFFFFF or 0
      c.key = nil
      c.type, c.raw, c.auto = tostring(get(o, "Type") or ""), raw, -1
      if (X.miss or 0) < 8 then                            -- not every firmware may have it
        local okA, a = callm(mpc.tracks, "GetAutomationFilterType", raw)
        for i, n in ipairs(AUTO) do if okA and tostring(a) == n then c.auto = i - 1 end end
        if id < 128 then X.miss = c.auto < 0 and (X.miss or 0) + 1 or -1e9 end
      end
      if name ~= c.name then X.o.due = X.o.due or tick + 25 end   -- a new one: where does it go? See X.outs
      c.midi = nil                                         -- MIDI monitor and routing: tracks that are no audio tracks
      if id < 128 then
        local okI, audio = callm(mpc.tracks, "IsTrackAudio", raw)
        if okI and audio == false then c.midi = {}; X.route(c, raw) end
      end
      if #name > 40 then name = name:sub(1, 40):gsub("[\xC0-\xFF][\x80-\xBF]*$", "") end
      c.name, c.head = trim(get(o, "Name")), id .. "," .. str(name) .. "," .. c.colour .. "," .. str(c.type:sub(1, 12))
    end
    for i, n in ipairs(VALS) do
      local v = get(o, n)
      c.v[i] = type(v) == "number" and q(v) or -1
    end
    local m, s, a = get(o, "Mute"), get(o, "Solo"), get(o, "RecArm")
    c.mute = m == true or m == 1
    local f = (c.mute and 1 or 0) + ((s == true or s == 1) and 2 or 0) + ((a == true or a == 1) and 4 or 0)
      + (m ~= nil and 8 or 0) + (s ~= nil and 16 or 0) + (a ~= nil and 32 or 0)
    c.key = c.key or S.lib.key(raw)
    local out = id < 140 and X.o.map[c.key]
    local mon = out and out >> 24 or 0                     -- of an audio track
    c.json = "[" .. c.head .. "," .. table.concat(c.v, ",") .. "," .. f .. "," .. c.auto .. (c.midi and ",[" .. table.concat(c.midi, ",") .. "," .. X.sendId(X.o.dest[c.key]) .. "]"
        or mon > 0 and ",[" .. mon - 1 .. ",null,null,null,null]" or out and ",null" or "")
      .. (out and "," .. (out & 0xFFFF) or "") .. (out and out >> 16 & 0xFF > 0 and "," .. (out >> 16 & 0xFF) - 1 or "") .. "]"
    return true
  end
  local function sorted()
    if not X.sorted then
      X.order, X.sorted = {}, true
      for id in pairs(X.ch) do X.order[#X.order + 1] = id end
      table.sort(X.order)
    end
    return X.order
  end
  function X.current()
    local ok, i = pcall(function() return mpc.tracks.currentTrack.Index.value end)
    return ok and type(i) == "number" and math.floor(i) or -1
  end
  local GO = { [0] = "Stop", "Play", "PlayStart" }
  function X.playing()
    local ok, p = callm(mpc.sequencer, "IsPlaying")
    X.play = ok and p == true
    for _, n in ipairs({ "Record", "Overdub" }) do
      local v = get(mpc.sequencer, n .. "State")
      if v == nil then v = select(2, callm(mpc.sequencer, "Get" .. n .. "State")) end
      X[n] = v == true or type(v) == "number" and v ~= 0
    end
  end
  -- A track as a template: the file of a track holds its output and its inserts, which no script function can set.
  -- One per kind of track, because the MPC tells the kind from the ending (field log: a plugin track as .xtk = "Track load failed").
  local TPL = "/nvme/MPC Documents/Devices/OXIE16/track-template."
  local KINDS = { { "Drum", "xtd" }, { "Keygroup", "xty" }, { "Plugin", "xtp" }, { "MIDI", "xtm" }, { "CV", "xtc" }, { "Audio", "xta" } }
  local function tell(s) X.said, X.says = (X.said or 0) + 1, s; log("mixer: " .. s) end
  X.tell = tell
  local function names()                                   -- the counts of the API stay 0 on the device, so look
    local t, n, gap = {}, {}, 0
    for id = 0, 127 do
      local s = trim(get(strip(id) or {}, "Name"))
      gap = s == "" and gap + 1 or 0
      if gap > 2 then break end
      if s ~= "" then t[#t + 1] = { id, s }; n[s] = (n[s] or 0) + 1 end
    end
    return t, n
  end
  function X.template(k)                                   -- 0 = save the selected track, else a new one of KINDS[k]
    if popupOpen() then tell("Close the window on the MPC first.") return end
    if X.made then return end                              -- still busy with the last one
    if k == 0 then
      local id = X.current()
      local o = strip(id)
      local raw, kind = o and get(o, "Name"), o and tostring(get(o, "Type") or ""):lower() or ""
      if id < 0 or trim(raw) == "" then tell("Select a track first.") return end
      for _, x in ipairs(KINDS) do
        if kind:find(x[1]:lower(), 1, true) then
          local ok, r = pcall(function() return mpc.project.SaveTrack(raw, TPL .. x[2]) end)
          log("template: SaveTrack " .. x[2] .. " -> " .. tostring(ok) .. " " .. tostring(r))
          tell(ok and r ~= false and x[1] .. " template saved: " .. trim(raw) or "The template could not be saved.")
          return
        end
      end
      tell("No template from this kind of track (" .. kind .. ").")
    elseif KINDS[k] then
      if S.mp.missing(TPL .. KINDS[k][2]) then tell("There is no " .. KINDS[k][1] .. " template yet, save one in the mixer.") return end
      -- LoadTrack replaces the CURRENT track (field log 27.12.), so: make an empty one, select it, look, then load.
      local _, before = names()
      local ok, r = pcall(function() return mpc.tracks.CreateTrack(KINDS[k][1]) end)
      log("template: CreateTrack " .. KINDS[k][1] .. " -> " .. tostring(ok) .. " " .. tostring(r))
      if ok and r ~= false then X.made = { kind = KINDS[k], at = tick + 10, stop = tick + 150, before = before }
      else tell("The MPC could not create a " .. KINDS[k][1] .. " track.") end
    end
  end
  local function made()                                    -- the steps after CreateTrack; loads only into the track it made
    local q = X.made
    q.at = tick + 10
    local function over(text) X.made, X.find, X.done = nil, 0, false; tell(text) end
    if popupOpen() then                                    -- wait: it may be the window that asks for a name
      if tick < q.stop then return end
      return over(q.loaded and "Track " .. (q.id + 1) .. " is there, please check its name." or "A window is open on the MPC, nothing was loaded.")
    end
    if not q.id then                                       -- 1. which one is new?
      local t, n = names()
      for i = #t, 1, -1 do
        local id, s = t[i][1], t[i][2]
        if n[s] == 1 and not q.before[s] then q.id, q.name, q.raw = id, s, get(strip(id), "Name") break end
      end
      if not q.id then
        if tick >= q.stop then over("The new track did not appear, nothing was loaded.") end
        return
      end
    elseif not q.loaded then                               -- 2. is it selected, and still the empty one?
      local o = strip(q.id) or {}
      if trim(get(o, "Name")) == q.name and tostring(get(o, "Type") or ""):lower():find(q.kind[1]:lower(), 1, true) and X.current() == q.id then
        local ok, r = pcall(function() return mpc.project.LoadTrack(TPL .. q.kind[2], false, false) end)
        log("template: LoadTrack " .. q.kind[2] .. " into track " .. (q.id + 1) .. " -> " .. tostring(ok) .. " " .. tostring(r))
        if not ok or r == false then return over("The MPC could not load the template, " .. q.name .. " is empty.") end
        q.loaded, q.at, q.wait, q.stop = true, tick + 25, tick + 100, tick + 6000
        return
      end
      if tick >= q.stop then return over("Could not select " .. q.name .. ", it is empty and nothing was loaded.") end
    else                                                   -- 3. it is called like the file now: give it its own name back
      local o = strip(q.id)
      local s = trim(get(o or {}, "Name"))
      if s == q.name and tick < q.wait then return end     -- the MPC is still loading
      if s:find("^track%-template") then
        local ok, why = callm(o, "SetName", q.name)
        log("template: name " .. s .. " -> " .. q.name .. " " .. tostring(ok) .. " " .. tostring(why))
      elseif s ~= "" then q.name = s end                   -- the user gave it a name in the window of the MPC
      return over("New track " .. (q.id + 1) .. ": " .. q.name)
    end
    if X.current() ~= q.id then callm(mpc.tracks, "SetCurrentTrack", q.raw) end
  end
  local function sum(t)
    local n = 0
    for i = 1, #t do n = (n * 31 + t:byte(i)) % 16381 end
    return n
  end
  local function seen(id, was)                             -- -> raw name, name; was = sum of the name the user saw: tracks move up when one goes
    if popupOpen() then tell("Close the window on the MPC first.") return end
    if X.made then tell("A new track is being made, try again in a moment.") return end
    if S.stem.active then tell("Stop the stem recorder first.") return end
    local raw = get(strip(id) or {}, "Name")
    local name = trim(raw)
    local shown = name
    if #shown > 40 then shown = shown:sub(1, 40):gsub("[\xC0-\xFF][\x80-\xBF]*$", "") end
    if name == "" or sum(shown) ~= was then tell("The tracks have changed, nothing was done. Please try again.") return end
    return raw, name
  end
  local function called(name)                              -- how many channels have this name
    local n = 0
    for i = 0, 139 do if trim(get(strip(i) or {}, "Name")) == name then n = n + 1 end end
    return n
  end
  function X.o.put(w)
    local now = X.o.map[w.key]
    if w.to then
      if X.o.dest[w.key] then X.o.dest[w.key] = w.to end
    elseif now then X.o.map[w.key] = now & ~(w.mask << w.at) | w.x << w.at end
  end
  function X.output(id, code, cmd)                         -- 12 output: 1-8 submix, 9-24 output pair, 101-132 one output; 13 input, 14 monitor of an audio track
    local c, o = X.ch[id], X.o
    local page, what = c and c.key and o.page[c.key], cmd == 14 and "monitor" or cmd == 13 and "input" or "output"
    if not c or popupOpen() or o.set ~= 1 or o.scan then return end
    if cmd == 14 then
      if (o.map[c.key] or 0) >> 24 == 0 or code > 3 then return end
    elseif cmd == 13 then
      if (o.map[c.key] or 0) >> 16 & 0xFF == 0 or o.hw * o.usb == 0 then return end
    elseif code > 100 then
      if code > 100 + 2 * o.pairs or not X.ch[140 + (code - 101) // 2] then return end
    elseif code < (id < 128 and 1 or 9) or code > 24 or not X.ch[code < 9 and 127 + code or 131 + code] then return end
    if not page or page < 0 then tell("The " .. what .. " of " .. c.name .. " cannot be changed: another channel has the same name.") return end
    local r = S.lib.setRoute(what, page, c.key, code)
    log("mixer: " .. what .. " of " .. c.name .. " -> " .. code .. ": " .. r)
    if r == 1 then
      local w = { key = c.key, at = cmd == 12 and 0 or cmd * 8 - 88, mask = cmd == 12 and 0xFFFF or 0xFF, x = cmd == 12 and code or code + 1, due = tick + 75, name = c.name, what = what }
      o.want[what .. c.key] = w; o.put(w); look(id)
    else tell("The MPC did not take the " .. what .. " of " .. c.name .. "."); o.due = o.due or tick + 25 end
  end
  function X.sendId(key)                                   -- for the picture: 0 none, the track + 1, -1 one that is not clear
    if not key then return "null" end
    if key == "" then return 0 end
    for i, c in pairs(X.ch) do if i < 128 and c.key == key and (X.o.page[key] or -1) >= 0 then return i + 1 end end
    return -1
  end
  function X.sendTo(id, x)                                 -- Send To: 0 none, else the track + 1
    local c, o, t = X.ch[id], X.o, X.ch[x - 1]
    if not (c and c.midi and o.dest[c.key]) or popupOpen() or o.scan or x > 128 or x > 0 and not (t and t.midi and t.key) then return end
    local page, to = o.page[c.key] or -1, x > 0 and (o.page[t.key] or -1) or 0
    if page < 0 or to < 0 then tell("Send To cannot be changed: two channels have the same name.") return end
    local r = S.lib.setSendTo(page, c.key, x > 0 and to or nil, t and t.key)
    log("mixer: " .. c.name .. " sends to " .. (t and t.name or "none") .. ": " .. r)
    if r == 1 then
      local w = { key = c.key, to = x > 0 and t.key or "", due = tick + 75, name = c.name, what = "Send To" }
      o.want["send" .. c.key] = w; o.put(w); look(id)
    elseif r == -3 then tell(c.name .. " cannot send to " .. t.name .. ": it would come back to itself.")
    else tell("The MPC did not take the Send To of " .. c.name .. "."); o.due = o.due or tick + 25 end
  end
  function X.rename(id, was)                               -- the new name came before, one character a time (22), then its length and sum (24)
    local t, q, new = X.text or {}, X.textEnd, ""
    X.text, X.textEnd = nil, nil
    for i = 0, (q and q[1] or 0) - 1 do new = new .. string.char(t[i] or 0) end
    if new == "" or sum(new) ~= q[2] or new:find("%c") or trim(new) ~= new then tell("The new name did not arrive, please try again.") return end
    local raw, name = seen(id, was)
    if not raw or new == name then return end
    if called(new) > 0 then tell("There is a channel called " .. new .. " already.") return end   -- names tell the meter inserts apart
    local ok, why = callm(strip(id), "SetName", new)
    log("mixer: rename track " .. (id + 1) .. " " .. name .. " -> " .. new .. " " .. tostring(ok) .. " " .. tostring(why))
    tell(ok and "Renamed: " .. name .. " to " .. new or "The MPC could not rename " .. name .. ".")
    look(id, true)
  end
  function X.remove(id, was)
    local raw, name = seen(id, was)
    if not raw then return end
    local same = called(name)                              -- Remove() goes by the name, so it has to be the only one
    if same ~= 1 then tell("There are " .. same .. " channels called " .. name .. ". Rename one first, nothing was deleted.") return end
    local ok, why = pcall(function() return mpc.tracks.Remove(raw) end)
    log("mixer: Remove track " .. (id + 1) .. " " .. name .. " -> " .. tostring(ok) .. " " .. tostring(why))
    tell(ok and why ~= false and "Deleted: " .. name or "The MPC could not delete " .. name .. ".")
    X.find, X.done = 0, false
    look(id, true)
  end
  -- CLIP MATRIX of the web page: only while it asks (op 28 with the rows it shows, op 1 has the columns). A column is a
  -- track (0-127), row 0 the arrangement. The states come from the library, all at once.
  -- Without it the matrix itself is asked, slot by slot. Not the aperture: the MPC shows that window on its screen.
  local K = { at = -1000, y = 0, h = 8, st = {}, info = {}, row = {}, pos = {}, rows = 0, i = 0, turn = 0, near = 0, sel = { -1, -1 }, org = { 0, 0 }, big = {}, small = {}, lines = {} }
  X.clip = K
  local function cm(name, ...)
    local ok, v = callm(mpc.clipMatrix, name, ...)
    if ok then return v end
  end
  local function int(v) return type(v) == "number" and math.floor(v) or nil end
  local function safe(f, ...)                              -- an error in the panel must not stop the mixer and the clips
    local ok, why = pcall(f, ...)
    if not ok and why ~= K.bad then K.bad = why; log("clip panel: " .. tostring(why)) end
  end
  function K.on() return tick - K.at < 150 and X.on() end
  function K.view()                                        -- first column and how many
    local o, a, b = sorted(), nil, nil
    for i = X.first, X.first + X.count - 1 do
      local id = o[i]
      if id and id < 128 then a, b = a or id, id end
    end
    return a or 0, a and math.min(48, b - a + 1) or 0
  end
  function K.settings()                                    -- no script function knows them, the library does
    local s, r, n = S.lib.settings()
    if not s then
      local why = "reason " .. r .. ", engines " .. n
      if why ~= K.why then K.why = why; log("clips: the settings are not known: " .. why) end
      K.set, K.q, K.no = nil, nil, r > 0 and (n > 0 and 2 or 3) or 1       -- for the page: 1 no library, 2 it does not know this MPC, 3 still looking
      return
    end
    K.why, K.no = nil, 0
    K.set = { [0] = s.fixed, s.bars, s.launch, s.to, s.arm, s.tap, s.arrange }     -- in the order of KEYS
    local q = s.quantise                                   -- 1 off, 2-5 8 4 2 1 bars, 7-9 1/4 1/8 1/16
    if q < 1 and q ~= K.whyQ then log("clips: the launch quantization is not known: reason " .. q) end
    K.whyQ, K.q = q, q > 0 and q or nil
  end
  function K.head()
    K.turn = (K.turn + 1) % 5
    if K.turn == 0 then K.rows = int(cm("GetRows")) or 0
    elseif K.turn == 1 then K.sel = { int(cm("GetSelectedClipColumn")) or -1, int(cm("GetSelectedClipRow")) or -1 }
    elseif K.turn == 2 then                                -- what the MPC itself shows, for "Follow"
      local ok, a = pcall(function() return mpc.clipMatrixAperture end)
      a = ok and a or {}
      K.org = { int(get(a, "OriginX")) or 0, int(get(a, "OriginY")) or 0 }
    elseif K.turn == 3 then
      local ok, b = callm(mpc.sequencer, "GetBPM")
      K.bpm = ok and type(b) == "number" and b or nil
      local okM, m = callm(mpc.sequencer, "GetMetronomeEnabled")
      local okC, c = callm(mpc.sequencer, "GetCountInEnable")
      K.met, K.cnt = okM and m, okC and c
    else K.settings() end
  end
  local function slot(c, r)                                -- without the plugin: what the matrix itself tells
    if not cm("HasClip", c, r) then return r < K.rows and 1 or 0 end
    return cm("ClipIsRecording", c, r) and 7 or cm("ClipIsPlaying", c, r) and 4 or cm("ClipIsStopped", c, r) and 2 or 3
  end
  local function name(c, r)
    local s = trim(cm("GetClipName", c, r)):gsub("%c", " ")
    if #s > 40 then s = s:sub(1, 40):gsub("[\xC0-\xFF][\x80-\xBF]*$", "") end
    return s
  end
  local function tag(c, r)
    local col = int(cm("GetClipColour", c, r))
    K.info[c << 8 | r] = string.format("[%d,%d,%d,%s]", c, r, col and col & 0xFFFFFF or 0, str(name(c, r)))
  end
  local function put(c, r, v)
    local k = c << 8 | r
    K.st[k] = v
    if v < 2 then K.info[k] = nil
    elseif not K.info[k] and K.new > 0 then K.new = K.new - 1; tag(c, r) end
  end
  function K.all(x, w)                                     -- everything on the page at once
    local st, row, pos = S.lib.states(x, K.y, w, K.h)
    if not st then return end
    K.row, K.pos = row, pos
    for r = K.y, K.y + K.h - 1 do
      for c = x, x + w - 1 do put(c, r, st[c << 8 | r]) end
    end
    return true
  end
  function K.step()
    if not K.on() then return end
    safe(K.panel)
    safe(K.deco)
    if tick % 5 == 0 or not K.first then K.head(); K.first = K.turn == 4 or K.first end
    local x, w = K.view()
    if w == 0 then return end
    K.new = 4
    local all = K.all(x, w)
    if all ~= K.had then
      K.had = all
      log("clips: " .. (all and "all states at once" or "slot by slot") .. ", " .. tostring(cm("GetRows")) .. " rows")
    end
    if not all then
      K.row, K.pos = {}, {}
      for _ = 1, 24 do
        K.i = K.i % (w * K.h) + 1
        local c, r = x + (K.i - 1) % w, K.y + (K.i - 1) // w
        put(c, r, slot(c, r))
      end
    end
    for _ = 1, 64 do                                       -- names and colours again, slowly
      K.near = K.near % (w * K.h) + 1
      local c, r = x + (K.near - 1) % w, K.y + (K.near - 1) // w
      if K.info[c << 8 | r] then tag(c, r) break end
    end
  end
  function K.json()
    if not K.on() then return "" end
    local x, w = K.view()
    local s, info, rows, pos, signs = {}, {}, {}, {}, {}
    for c = x, x + w - 1 do pos[#pos + 1] = string.format("%02x", K.pos[c] or 255) end
    for r = K.y, K.y + K.h - 1 do
      rows[#rows + 1] = string.format("%x", math.min(15, K.row[r] or 0))
      signs[#signs + 1] = K.lines[r]
      for c = x, x + w - 1 do
        local k = c << 8 | r
        s[#s + 1] = string.format("%x", math.min(15, K.st[k] or 0))
        info[#info + 1] = K.info[k]
      end
    end
    local n = K.set
    return string.format(',"clip":{"rows":%d,"x":%d,"y":%d,"w":%d,"h":%d,"s":"%s","r":"%s","p":"%s","i":[%s],"sel":[%d,%d],"org":[%d,%d],"bpm":%s,"met":%s,"cnt":%s,"no":%d,"q":%s,"set":%s,'
      .. '"l":[%s],"one":%s}',
      K.rows, x, K.y, w, K.h, table.concat(s), table.concat(rows), table.concat(pos), table.concat(info, ","), K.sel[1], K.sel[2], K.org[1], K.org[2],
      K.bpm and string.format("%.2f", K.bpm) or "null", tostring(K.met == true or type(K.met) == "number" and K.met > 0),
      tostring(K.cnt == true or type(K.cnt) == "number" and K.cnt > 0), K.no or 3, K.q or "null",
      n and "[" .. table.concat(n, ",", 0, 6) .. "]" or "null", table.concat(signs, ","), K.one or "null")
  end
  local function act(what, ok, why)
    log("clips: " .. what .. " " .. tostring(ok) .. (why ~= nil and " " .. tostring(why) or ""))
    if not ok then tell("The MPC did not do that: " .. what) end
  end
  function K.window(c, r, what)                            -- a window of the MPC for one clip
    if not cm("HasClip", c, r) then return end
    act("SelectClip track " .. (c + 1) .. " row " .. r, callm(mpc.clipMatrix, "SelectClip", c, r))
    X.open(c, function()
      if int(cm("GetSelectedClipColumn")) ~= c or int(cm("GetSelectedClipRow")) ~= r then tell("The MPC did not select the clip.") return end
      X.mode(what)
    end)
  end
  function K.clip(c, x)                                    -- x = row + action * 256
    local a, r = x >> 8, x & 255
    if not X.ch[c] or c > 127 then return end
    if popupOpen() then tell("Close the window on the MPC first.") return end
    local at = " track " .. (c + 1) .. " row " .. r
    local function go(f, ...) act(f .. at, callm(mpc.clipMatrix, f, ...)) end
    if a == 0 then
      if r == 0 then return go("TriggerArrangeTrack", c) end
      if K.set and K.set[5] == 1 then callm(mpc.clipMatrix, "SelectClip", c, r) end   -- "Tapping a clip selects it", as on the MPC
      go("TriggerClip", c, r)
    elseif a == 1 then go("SelectClip", c, r)
    elseif a == 6 then go("StopTrackClips", c)
    elseif r == 0 then return
    elseif a == 2 then
      if not cm("HasClip", c, r) then go("CreateClip", c, r) end
    elseif a == 7 then K.window(c, r, "Clip Settings")
    elseif a == 4 then
      local f = K.from
      if not f or not cm("HasClip", f[1], f[2]) then tell("The copied clip is gone.") return end
      if cm("HasClip", c, r) then tell("There is a clip already, nothing was copied.") return end
      act("CopyClip from track " .. (f[1] + 1) .. " row " .. f[2] .. " to" .. at, callm(mpc.clipMatrix, "CopyClip", f[1], f[2], c, r))
    elseif a == 3 or a == 5 then                           -- only the clip the user saw: the sum of its name came before (33)
      local was, text, q, new = K.sum, X.text or {}, X.textEnd, ""
      K.sum = nil
      if not cm("HasClip", c, r) or sum(name(c, r)) ~= was then tell("The clips have changed, nothing was done. Please try again.") return end
      if a == 3 then return go("DeleteClip", c, r) end
      X.text, X.textEnd = nil, nil
      for i = 0, (q and q[1] or 0) - 1 do new = new .. string.char(text[i] or 0) end
      if new == "" or sum(new) ~= q[2] or new:find("%c") then tell("The new name did not arrive, please try again.") return end
      go("SetClipName", c, r, new)
      tag(c, r)
    end
  end
  function K.line(r, x)                                    -- a whole row; x = action + 16 * the row to copy, or the count of rows the user saw
    local a, n = x & 15, x >> 4
    if popupOpen() then tell("Close the window on the MPC first.") return end
    local function go(f, ...) act(f .. " row " .. r, callm(mpc.clipMatrix, f, ...)) end
    if a == 0 then go("TriggerRow", r)
    elseif a == 7 then go("StopAllClips")
    elseif a == 1 and r > 0 then go("InsertRows", r, n == 8 and 8 or 1)
    elseif a == 3 and r > 0 then go("InsertRowAndCapture", r)
    elseif a == 6 and r > 0 and n ~= r then act("CopyRow " .. n .. " to row " .. r, callm(mpc.clipMatrix, "CopyRow", n, r))
    elseif a == 4 or a == 5 and r > 0 then
      if n ~= int(cm("GetRows")) then tell("The rows have changed, nothing was done. Please try again.") return end
      go(a == 4 and "ClearRow" or "DeleteRow", r)
    end
    K.info = {}
  end
  -- THE PANEL beside the matrix: one clip, its row or the arrangement (op 37 says which, every second). All positions are in
  -- pulses. Reading is up to the library, setting to a script function if there is one, else to the library.
  function K.readArr()
    local a, why = S.lib.arrangement()
    if not a then return nil, why end
    local ok, on = callm(mpc.sequencer, "GetLoop")
    a.loop = ok and (on == true or on == 1) and 1 or 0
    return a
  end
  function K.deco()                                        -- what the launch buttons of the rows show, one row a time
    K.at2 = ((K.at2 or 0) + 1) % math.max(1, K.h)
    local r = K.y + K.at2
    local line = X.o.on and r < K.rows and S.lib.row(r)
    K.lines[r] = line and (line.color >= 0 or line.act > 0 or line.snap > 0) and string.format("[%d,%d,%d,%d]", r, line.color, line.act, line.snap) or nil
  end
  function K.panel()
    local l = K.look
    if not l or tick - l.at > 149 then K.one = nil return end
    if tick % 10 ~= 0 and l.new ~= true then return end
    l.new = nil
    local c, r, clip, why = l.c, l.r, nil, nil
    local a, line, n
    if r == 0 then a, why = K.readArr()
    else
      if c < 128 and X.ch[c] then clip, why = S.lib.clip(c, r) end
      line, n = S.lib.row(r)
      why = n or why
    end
    if (clip or line or a) == nil and why ~= K.whyOne then log("clips: the panel stays empty, reason " .. tostring(why)) end
    K.whyOne = (clip or line or a) == nil and why or nil
    local t = { string.format('"c":%d,"r":%d', c, r) }
    if clip then
      local ok, audio = callm(mpc.tracks, "IsTrackAudio", X.ch[c].raw)
      t[#t + 1] = string.format('"clip":[%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d]', clip.from, clip.to, clip.ls, clip.le, clip.loop, clip.legato, clip.mode, clip.q,
        clip.color == 0 and -1 or clip.color & 0xFFFFFF, clip.can, clip.n, clip.p, ok and audio and 1 or 0)
    end
    if line then
      local s = (S.lib.rowName(r) or ""):gsub("%c", " ")
      t[#t + 1] = string.format('"row":[%d,%d,%d,%.2f,%d,%s]', line.color, line.act, line.pos, line.bpm, line.snap, str(s))
    end
    if a then t[#t + 1] = string.format('"arr":[%d,%d,%d,%d,%d,%d,%d,%d]', a.loop, a.ls, a.le, a.punch, a.pin, a.out, a.n, a.p) end
    K.one = "{" .. table.concat(t, ",") .. "}"
  end
  local MARGIN = { [7] = "SetClipStart", [8] = "SetClipEnd", [9] = "SetClipLoopStart", [10] = "SetClipLoopEnd" }
  local OPENS = { [29] = "Copy Clip To Arrangment", [30] = "Grid View" }                 -- the names of the MPC, with its typo
  function K.change(f, c, r, x)                            -- docs/PROTOCOL.md, op 40
    if popupOpen() then tell("Close the window on the MPC first.") return end
    local at = r == 0 and " arrangement" or (c < 128 and f < 16 or f > 25) and " track " .. (c + 1) .. " row " .. r or " row " .. r
    local function set(what, v, got)                       -- the library did it, got = its status
      act(what .. at .. " = " .. v, got == 1, got)
    end
    local function matrix(name, ...) act(name .. at, callm(mpc.clipMatrix, name, ...)) end
    if K.look then K.look.new = true end
    if f == 5 or f == 6 or f >= 12 and f <= 15 then        -- the arrangement
      local a = K.readArr()
      if r ~= 0 or not a then return end
      if f == 5 and x < a.le or f == 6 and x > a.ls then set(f == 5 and "loop start" or "loop end", x, S.lib.setArrangementLoop(f == 5 and "start" or "end", x))
      elseif f == 12 then act("SetLoop", callm(mpc.sequencer, "SetLoop", x == 1))
      elseif f > 12 then
        local ok, p = pcall(function() return mpc.sequencer.recorderProperties end)
        if not ok or a.punch < 0 then return end
        if f == 13 then act("EnablePunchIn", callm(p, "EnablePunchIn", x == 1)) return end
        if f == 14 and x >= a.out or f == 15 and x <= a.pin then tell("Punch in has to be before punch out.") return end
        local bar = a.n * a.p
        act("punch " .. (f == 14 and "in " or "out ") .. x, callm(p, f == 14 and "SetPunchInStartBBP" or "SetPunchInEndBBP", x // bar + 1, x % bar // a.p + 1, x % a.p))
      end
      return
    end
    if r < 1 or r >= (int(cm("GetRows")) or 0) then return end
    if f < 12 or f > 25 then                               -- a clip
      if c > 127 or not X.ch[c] or not cm("HasClip", c, r) then return end
      if f < 5 then
        local what = ({ [0] = "mode", "quantise", "colour", "legato", "loop" })[f]
        x = f == 2 and 0xFF000000 | x or x
        set("clip " .. what, x, S.lib.setClip(what, c, r, x))
      elseif f == 11 then set("colour as track", 0, S.lib.setClip("colour", c, r, 0))
      elseif f < 11 then
        local v = S.lib.clip(c, r)
        if not v then return end
        if f == 7 and x >= v.to or f == 8 and x <= v.from or f == 9 and x >= v.le or f == 10 and x <= v.ls then return end
        matrix(MARGIN[f], c, r, x)
      elseif f == 26 or f == 27 then matrix(f == 26 and "FlattenClip" or "FlattenClipElastique", c, r)
      elseif f == 28 then matrix("EditClip", c, r)
      elseif OPENS[f] then K.window(c, r, OPENS[f]) end
      if f == 2 or f == 11 then K.info[c << 8 | r] = nil end
      return
    end
    if f == 21 or f == 22 then set(f == 21 and "take snapshot" or "clear snapshot", 0, S.lib.doRow(f == 21 and "snapshot" or "clearSnapshot", r)) return end
    if f == 23 then
      if x == 0 then set("no tempo", 0, S.lib.doRow("clearTempo", r))
      elseif x >= 1500 and x <= 15000 then matrix("SetRowTempoTrigger", r, x / 50) end
      return
    end
    if f == 24 then matrix("SetRowColour", r, 0xFF000000 | x) return end
    local line = S.lib.row(r)
    if not line then return end
    if f == 25 then                                        -- the colour of the row for all its clips
      if line.color < 0 then return end
      for i = 0, 127 do
        if X.ch[i] and cm("HasClip", i, r) and S.lib.setClip("colour", i, r, 0xFF000000 | line.color) ~= 1 then tell("The MPC did not do that: colour of the clips") break end
      end
      log("clips: colour of row " .. r .. " for its clips")
      K.info = {}
      return
    end
    local follow = S.lib.setFollow
    if f == 16 then
      local got = follow(r, x, line.act > 0 and line.pos or 15360)
      act("follow action" .. at .. " = " .. (x - 1), got == 1, got)
    elseif f == 17 then
      if line.act > 0 and x >= 120 then local got = follow(r, line.act, x); act("action time" .. at .. " = " .. x, got == 1, got) end
    elseif f == 19 or f == 20 then                         -- all rows like this one, or none
      local bad
      for n = 1, (int(cm("GetRows")) or 1) - 1 do if follow(n, f == 19 and line.act or 0, line.pos) ~= 1 then bad = n end end
      act(f == 19 and "follow action for all rows" or "no follow actions", not bad, bad)
    end
  end
  local KEYS = { [0] = "fixedLengthRecording", "NewClip.DefaultLengthBars", "clipRecordLaunch", "clipRecordTo", "recArmMode", "ClipMatrix.tapSlotSelects", "ClipMatrix.showArrangementInMatrix" }
  local MOST = { [0] = 1, 128, 3, 1, 1, 1, 1 }
  function K.setting(k, x)
    if popupOpen() then tell("Close the window on the MPC first.") return end
    if k == 7 then return act("SetMetronomeEnabled", callm(mpc.sequencer, "SetMetronomeEnabled", x ~= 0)) end
    if k == 8 then
      local _, now = callm(mpc.sequencer, "GetCountInEnable")
      if type(now) == "number" then return act("SetCountInEnable", callm(mpc.sequencer, "SetCountInEnable", x)) end
      return act("SetCountInEnable", callm(mpc.sequencer, "SetCountInEnable", x ~= 0))
    end
    if k == 9 then
      local r = S.lib.setQuantise(x)
      act("launch quantization " .. x, r == 1, r)
      return K.settings()
    end
    K.settings()
    local was = K.set
    if not KEYS[k] or not was or x > MOST[k] or k == 1 and x < 1 or was[k] == x then return end
    -- SetUserSetting makes the MPC load ALL its settings again, as they were saved last: what was changed since would jump
    -- back (record launch, metronome...). So it has to save them first.
    local _, met = callm(mpc.sequencer, "GetMetronomeEnabled")
    local r = S.lib.saveSettings()
    if r ~= 1 then
      log("clips: saving the settings: " .. r)
      tell("The MPC could not save its settings first, so nothing was changed.")
      return
    end
    act(KEYS[k] .. " = " .. x, callm(mpc.engine, "SetUserSetting", KEYS[k], x))
    K.settings()
    for i = 0, 6 do
      if K.set and i ~= k and K.set[i] ~= was[i] then log("clips: " .. KEYS[i] .. " went from " .. was[i] .. " to " .. K.set[i]) end
    end
    local _, m = callm(mpc.sequencer, "GetMetronomeEnabled")
    if m ~= met then log("clips: the metronome went from " .. tostring(met) .. " to " .. tostring(m)) end
    if K.set and K.set[k] ~= x then log("clips: " .. KEYS[k] .. " is " .. K.set[k]) end
  end
  function K.tempo(x)                                      -- in 1/50 BPM
    if popupOpen() or x < 1500 or x > 15000 then return end
    act("SetBPM " .. x / 50, callm(mpc.sequencer, "SetBPM", x / 50))
    K.bpm = x / 50
  end
  function K.op(op, id, x)
    if op == 28 then K.at, K.y, K.h = tick, id, math.max(1, math.min(48, x))
    elseif op == 29 then K.clip(id, x)
    elseif op == 30 then K.line(id, x)
    elseif op == 31 then K.setting(id, x)
    elseif op == 32 then K.tempo(x)
    elseif op == 33 then K.sum = x
    elseif op == 34 then K.from = { id, x }
    elseif op == 37 then
      local l = K.look
      K.look = { c = id, r = x, at = tick, new = not l or l.c ~= id or l.r ~= x or l.new }
    elseif op == 38 then K.big[id] = x
    elseif op == 39 then K.small[id] = x
    elseif op == 40 then                                   -- a number of 24 bits came in two parts, the first with four bits to check them
      local a, b = K.big[id], K.small[id]
      K.big[id], K.small[id] = nil, nil
      if a and b and (b ~ b >> 4 ~ b >> 8 ~ b >> 12) & 15 == a >> 10 then safe(K.change, id, x >> 7, x & 127, (a & 1023) << 14 | b) end
    end
  end
  function X.run()                                         -- always, an encoder can start it too
    if X.made and tick >= X.made.at then made() end
    if X.jump then X.jumped() end
  end
  function S.newTrack(kind)
    for k, x in ipairs(KINDS) do if x[1] == kind then X.template(k) end end
  end
  function X.step()
    if tick % 5 == 0 then X.playing() end
    if tick % 5 == 1 or X.pop == nil then X.pop = popupOpen() end      -- the page locks its controls meanwhile
    if tick % (X.pop and 5 or 25) == 1 or X.sel == nil or X.sel < 0 then X.sel = X.current() end
    if X.pop then return end                               -- a window is open on the MPC: hands off (LIMITATIONS L8)
    K.step()
    X.outs()
    if not X.done or tick % 2 == 1 then                    -- are there new ones?
      for _ = 1, 6 do
        local id = X.find
        X.find = id + 1
        if X.find > 155 then X.find, X.done = 0, true end
        if not X.ch[id] and look(id, true) then break end
      end
      if not X.done then return end
      if tick % 2 == 1 then return end
    end
    local o = sorted()
    if #o == 0 then return end
    if tick % 4 == 0 then
      X.fxNear = ((X.fxNear or 0) + 1) % math.max(1, X.count)
      if o[X.first + X.fxNear] then X.inserts(o[X.first + X.fxNear]) end
    end
    for _ = 1, 2 do
      X.near = (X.near + 1) % math.max(1, X.count)
      local id = o[X.first + X.near]
      if id then look(id) end
    end
    for _ = 1, 40 do                                       -- MIDI monitor and routing of what is on the screen, one a time
      X.mid = ((X.mid or 0) + 1) % math.max(1, X.count)
      local id = o[X.first + X.mid]
      if id and X.ch[id].midi then X.route(X.ch[id], X.ch[id].raw); look(id) break end
    end
    X.slow = X.slow % #o + 1
    look(o[X.slow], true)
  end
  -- The meters of the MPC itself, after the fader, and the velocity of the notes: the library reads them for any channel,
  -- no insert needed. TVU.nat[id] = { left, right, velocity 0-127, tick }. Only what somebody sees is read.
  local M = { key = {}, asked = {}, had = {}, rest = 0 }
  local function onE16()                                   -- the channels whose level the E16 shows
    local t, at = {}, S.mp.pages and S.mp.pages[cur]
    if not (CFG.meterVU and connected) then return t end
    for k = 0, 15 do
      if at then
        local r = S.mp.cells[k]
        local s = r and r.meter and r.source
        local base = s and (s.type == "track" and -1 or s.type == "submix" and 127 or s.type == "return" and 135)
        if base and type(s.index) == "number" then t[#t + 1] = s.index + base end
      elseif S.bp() == 13 then t[#t + 1] = k
      elseif S.bp() == 14 and k < 12 then t[#t + 1] = 128 + k end
    end
    return t
  end
  local function pageOf(id, web)
    local key = web and X.ch[id] and X.ch[id].key
    if not key then
      if M.key[id] == nil or tick % 25 == id % 25 then
        local o = strip(id)
        local raw = o and get(o, "Name")
        M.key[id] = type(raw) == "string" and raw ~= "" and S.lib.key(raw)
      end
      key = M.key[id]
    end
    if not key then return -1 end
    local p = X.o.page[key]
    if not p and not M.asked[key] then M.asked[key], M.walk, X.o.due = true, true, X.o.due or tick + 25 end
    return p or -1
  end
  local function readMeters(ids, web)
    local o = X.o
    for i = 1, #ids, 4 do
      local p, any = {}, false
      for j = 1, 4 do
        local x = ids[i + j - 1] and pageOf(ids[i + j - 1], web) or -1
        p[j], any = x, any or x >= 0
      end
      if any and o.on then
        local r, got = S.lib.meters(p, M.pop)              -- a window is open: read, but switch nothing on
        for j = 1, r == 1 and 4 or 0 do
          local id, v = ids[i + j - 1], got[j]
          if v then
            local n, l, s = TVU.nat[id] or {}, v[1] or 0, v[2] or 0
            TVU.nat[id], M.had[id] = n, true
            n[1], n[2], n[3], n[4] = v[1], v[2], v[3], tick
            if math.max(l, s) >= CFG.clipAt then TVU.tclip[id] = tick end
            if not TVU.heard and math.max(l, s) > 0.001 then TVU.heard = true log("mixer: the meters of the MPC work, first on channel " .. id) end
            if not M.notes and (n[3] or 0) > 0 then M.notes = true log("mixer: notes are seen, first on channel " .. id .. ", velocity " .. n[3]) end
          elseif p[j] >= 0 and M.had[id] then              -- the track is another one now: look again
            M.had[id], M.asked, M.walk, o.due = nil, {}, true, o.due or tick + 25
          end
        end
      end
    end
  end
  function TVU.own(id)                                     -- the insert is still better as long as nothing was heard here
    local n = TVU.nat[id]
    if n and n[1] and tick - n[4] < 100 and (TVU.heard or (id < 128 and TVU.tpv[id] or TVU.spv[id - 128]) == nil) then return n end
  end
  function X.meters()
    local o, web = X.o, X.on()
    if o.off then return end
    local e, ids = onE16(), {}
    if not web and #e == 0 then return end
    if M.pop == nil or tick % 5 == 0 then M.pop = popupOpen() == true end
    if not web and M.walk and not M.pop then               -- else X.step does it
      local was = o.page
      X.outs()
      if o.page ~= was and next(o.page) then M.walk = nil end
    end
    for i = 1 + tick % 2, #e, 2 do ids[#ids + 1] = e[i] end
    if web then
      local all = sorted()
      for _ = 1, math.min(12, X.count) do                  -- what the page shows first, the rest slowly
        M.near = ((M.near or 0) + 1) % math.max(1, X.count)
        local id = all[X.first + M.near]
        if id and id < 140 then ids[#ids + 1] = id end
      end
      for _ = 1, math.min(4, #all) do
        M.rest = M.rest % #all + 1
        if all[M.rest] < 140 then ids[#ids + 1] = all[M.rest] end
      end
    end
    readMeters(ids, web)
  end
  function X.set(op, id, x)
    if op == 1 then
      if not X.on() then X.find, X.pop = 0, nil end
      X.at, X.first, X.count = tick, id + 1, math.max(1, math.min(40, x))
      return
    end
    if op == 14 then
      if GO[x] then callm(mpc.sequencer, GO[x])
      elseif x == 3 then                                   -- the button itself: it arms, and takes that back
        local ok, b = pcall(function() return mpc.controlSurface.record end)
        if ok and callm(b, "Press") then callm(b, "Release") else callm(mpc.sequencer, X.Record and "RecordOff" or "Record") end
      elseif x == 4 then callm(mpc.sequencer, "Overdub")
      elseif x == 5 then S.stemToggle()
      elseif x == 6 then S.recToggle()
      elseif x >= 7 then X.template(x - 7) end
      X.playing()
      return
    end
    if op == 35 then
      if x < 16 then X.insert(id, x >> 1, x & 1 == 1) end
      return
    elseif op == 36 then
      if id < 128 then X.window(id, x) end
      return
    end
    if op > 27 then return K.op(op, id, x) end
    if op > 20 then                                        -- 22: id = the place in the text, 24: its length
      if op == 21 and id < 128 then X.remove(id, x)
      elseif op == 22 and id < 40 and x < 256 then X.text = X.text or {}; X.text[id] = x
      elseif op == 23 and id < 128 then X.rename(id, x)
      elseif op == 25 and id < 140 then X.output(id, x, 12)
      elseif op == 26 and id < 128 then X.output(id, x, 13)
      elseif op == 27 and id < 128 then X.sendTo(id, x)
      elseif op == 24 and id <= 40 then X.textEnd = { id, x } end
      return
    end
    if op == 20 then                                       -- stem recording of this channel: a switch in our own insert
      local s = TVU.stem and TVU.stem[id]
      if s and not S.stem.active then S.stemCall(3, s[1], x ~= 0 and 1 or 0) end
      return
    end
    if not X.ch[id] or popupOpen() then return end
    local o = strip(id)
    if not o then return end
    if VALS[op - 1] then
      local n = VALS[op - 1]
      if type(get(o, n)) ~= "number" then return end
      x = math.min(FULL, x) / FULL
      if SETTER[n] then callm(o, SETTER[n], x) end         -- as in write()
      setv(o[n], x)
    elseif FLAGS[op] then
      local n = FLAGS[op]
      if get(o, n) == nil then return end
      callm(o, "Set" .. n, x ~= 0)
      setv(o[n], x ~= 0)
    elseif op == 11 and id < 128 then
      callm(mpc.tracks, "SetCurrentTrack", X.ch[id].raw)   -- it wants the name; the number is for a firmware that sees it differently
      if X.current() ~= id then callm(mpc.tracks, "SetCurrentTrack", id) end
      X.sel = id                                           -- step() looks again
    elseif op == 12 and X.ch[id].auto >= 0 and AUTO[x + 1] then
      callm(mpc.tracks, "SetAutomationFilterType", X.ch[id].raw, AUTO[x + 1])
    elseif op == 13 and id < 128 and not X.ch[id].midi then X.output(id, x, 14)   -- SetTrackMonitorState takes audio tracks too, but that is not what one hears
    elseif op == 13 and X.ch[id].midi and x < 4 then       -- 0 off, 1 in, 2 auto, 3 merge
      callm(mpc.tracks, "SetTrackMonitorState", X.ch[id].raw, x)
    elseif op > 14 and X.ch[id].midi then                  -- 15, 16 channel in, out; 17-19 a port number in three parts, the last one says which
      local n = op == 15 and "InputChannel" or op == 16 and "OutputChannel" or op == 19 and (x & 16 ~= 0 and "OutputPort" or "InputPort")
      if op < 17 and x > 16 then return end
      if op == 17 or op == 18 then
        if X.pid ~= id then X.pid, X.part = id, {} end
        X.part[op] = x
      elseif op == 19 then
        local p = X.pid == id and X.part or {}
        if not (p[17] and p[18]) then return end
        x = string.unpack("<i4", string.pack("<I4", p[17] | p[18] << 14 | (x & 15) << 28))
      end
      if n then
        local ok, why = callm(mpc.tracks, "SetTrack" .. n, X.ch[id].raw, x)
        if not ok then log("mixer: SetTrack" .. n .. " " .. x .. ": " .. tostring(why)) end
      end
    end
    look(id, op > 11)
  end
  function X.json()                                        -- u = the meters, left and right, two hex digits each, -60..0 dBFS after the fader; nt = velocity
    local ch, u, st, ins, nt = {}, {}, {}, {}, {}
    local function hex(lv) return lv and string.format("%02x", math.max(0, math.min(127, math.floor((dbfs(lv) + 60) / 60 * 127 + 0.5)))) or "--" end
    for i, id in ipairs(sorted()) do
      local c = X.ch[id]
      local s, l, r = TVU.side[id]
      if id < 128 then l = TVU.tpv[id] elseif id < 140 then l = TVU.spv[id - 128] else l = pv[id - 140] end
      if l and s then l, r = s[1], s[2] end
      local own, n = id < 140 and TVU.own(id), TVU.nat[id]
      nt[i] = n and n[3] and tick - n[4] < 100 and string.format("%02x", math.min(127, n[3])) or "--"
      if own then l, r = own[1], own[2]
      elseif l and id < 140 then                           -- the insert hears the channel before fader and pan
        local g, pan = c.mute and 0 or faderGain(math.max(0, c.v[1]) / FULL), c.v[2] < 0 and 0.5 or c.v[2] / FULL
        l, r = l * g * (r and math.min(1, 2 - 2 * pan) or 1), r and r * g * math.min(1, 2 * pan)
      end
      local sw = TVU.stem and TVU.stem[id]
      ch[i], u[i], st[i], ins[i] = c.json, hex(l) .. hex(r), sw and sw[2] or "-", c.ins or "0"
    end
    return string.format(',"mix":{"pop":%s,"play":%s,"rec":%s,"dub":%s,"done":%s,"sel":%d,"ch":[%s],"u":"%s","nt":"%s","st":"%s","stems":[%d,%d,%d,%d],"master":[%d,0,%d,%d],"say":[%d,%s],'
      .. '"out":%d,"in":[%d,%d],"mono":%d,"fx":[%s],"ins":[%s]%s}',
      tostring(X.pop == true), tostring(X.play == true), tostring(X.Record == true), tostring(X.Overdub == true), tostring(X.done == true),
      X.sel, table.concat(ch, ","), table.concat(u), table.concat(nt), table.concat(st),
      S.stem.secs or 0, S.stem.count or 0, S.stem.err or 0, S.stem.fails or 0, S.rec.secs or 0, S.rec.err or 0, S.rec.fails or 0, X.said or 0, str(X.says or ""),
      X.o.set == 1 and 1 or 0, X.o.hw, X.o.usb, X.o.pairs, table.concat(X.fx, ","), table.concat(ins, ","), K.json())
  end
  function W.json()
    local cells, qs = {}, {}
    local all = table.concat(W.qn, "|", 0, 15)
    if all ~= W.all then                                   -- the labels the 16 would get by themselves, as in readQ
      W.all = all
      local pre, n = nil, 0
      for k = 0, 15 do
        local s = qnrm(W.qn[k])
        if s ~= "" then
          n = n + 1
          local w = (s:gsub("(%l)(%u)", "%1 %2"):match("^%s*(%S+)") or ""):lower()
          if pre == nil then pre = w elseif pre ~= w then pre = false end
        end
      end
      for k = 0, 15 do local s = qnrm(W.qn[k]); W.ql[k] = qlabel(n > 1 and pre and cutPrefix(s, pre) or s) end
    end
    for k = 0, 15 do
      cells[k + 1] = cell(k)
      qs[k + 1] = "[" .. str(W.qn[k]) .. "," .. str(W.qt[k]) .. "," .. str(W.ql[k]) .. "," .. (W.qx[k] or 0) .. "]"
    end
    local d, t, tk, al = pgd(cur), nil, nil, 0
    if d.map then if S.mp.tb then t, tk, al = S.mp.shown() end   -- nothing before the E16 was there
    elseif lastTurn and (isQ(cur) or hyb[lastTurn]) then
      local o = ql(lastTurn)
      local vs = tostring(Q.qtxt[lastTurn] or ""):gsub("^%s+", ""):gsub("%s+$", "")
      t = titlename(qnrm(getv(o and o.TargetName))):gsub("^%s+", ""):gsub("%s+$", "") .. " " .. (vs:match("^Bar:%s*(%d+)$") or vs)
    end
    return string.format('{"v":1,"n":%d,"on":%s,"page":%d,"map":%s,"mode":%d,"ms":%s,"mb":%s,"qs":%s,"qb":%s,"lay":%s,"rec":%d,"t":%s,"tk":%s,"al":%d,"cells":[%s],"q":[%s]%s}',
      tick // 50, tostring(connected), cur,
      tostring(d.map == true), S.mp.qmode or 0, str(S.mp.sig), str(S.mp.bad), str(S.mp.lysig), str(S.mp.lybad), str(S.mp.ly and S.mp.ly.page),
      (S.rec.active and 1 or 0) + (S.stem and S.stem.active and 2 or 0), str(t), tk and tostring(tk) or "null", al,
      table.concat(cells, ","), table.concat(qs, ","), X.on() and X.json() or "")
  end
  -- A Q-Link turned from here: the MPC's own binding only hears real MIDI, so this is a Twist, on its scale of 0..127.
  -- Twist wraps around at the ends and GetPosition lags a little, so the room is what both of them and our own count leave.
  local tw = {}                                             -- [k] = { due = units, at = tick of the last twist, pos = where it should be }
  local function twist(k)
    local t, o = tw[k], ql(k)
    if tick - t.at < 3 then return end                     -- time to settle
    if not o or trim(getv(o.TargetName)) == "" or popupOpen() then tw[k] = nil return end
    local vs = trim(qval(o, k)):lower()
    if (vs == "on" or vs == "off") and not Q.qenum[k] then
      if (vs == "off") == (t.due > 0) then applyToggle(k) end
    else
      local _, p = callm(o, "GetPosition")
      p = type(p) == "number" and p or 0
      if t.pos and tick - t.at < 25 then if t.due > 0 then p = math.max(p, t.pos) else p = math.min(p, t.pos) end end
      local d = math.max(-p, math.min(127 - p, t.due))
      if math.abs(d) > 0.01 then
        callm(o, "Touch")
        pcall(function() o.Twist(d) end)                   -- the dot form only (LIMITATIONS L7), so not callm
      end
      t.pos = p + d
    end
    t.due, t.at = 0, tick
    S.HandleMIDICC(k, CCLO, 1)                              -- the marks of a turn: the ring follows, the title shows it
  end
  local function hands(turns, fine, acts)
    local beat = seen                                      -- this is no sign of life from the E16
    for k = 0, 15 do
      local n, f = turns[k] or 0, fine[k] or 0
      if n ~= 0 or f ~= 0 then
        local c = pgd(cur).map and S.mp.st[k]
        if isQ(cur) or hyb[k] then
          tw[k] = tw[k] or { due = 0, at = -1000 }
          tw[k].due = math.max(-127, math.min(127, tw[k].due + n * 127 / 36 + f))
        elseif not pgd(cur).map and pgd(cur).prop or c and c.kind == "ch" and c.style & 16 == 0 then
          local x = math.max(0, math.min(FULL, (c and c.val or last[k] or 0) + n * 455 + f * 56))   -- GAIN and GAIN // FINE of the scene
          S.HandleMIDICC(k, CCHI, x >> 7)
          S.HandleMIDICC(k, CCLO, x & 127)
          if c then c.sentv = nil else sendVal(k, last[k] or 0) end
        end
      end
    end
    for _, a in ipairs(acts) do
      if a[1] == "p" then S.HandleMIDICC(15, CCPRESS, a[2])
      elseif a[1] == "h" then S.HandleMIDICC(15, CCLPRESS, a[2])
      elseif a[2] > 0 then cc(0, 30, a[2] - 1) end         -- g: the E16 opens the page and reports it
    end
    seen, W.hot = beat, tick
  end
  local function number(s, a, b)
    local x = math.tointeger(tonumber(s))
    return x and x >= a and x <= b and x or nil
  end
  -- What the page sends (web/live.js): "+t<encoder> <detents>", "+f<encoder> <fine ones>", "!p <encoder>" press, "!h <encoder>" hold,
  -- "!g <page>", and for the mixer "=m<what>.<channel> <value>", "=m1 <channel> <value>"
  function W.hand()
    if S.learn.k then tw = {} return end                   -- a touch from here would confuse LEARN
    local turns, fine, acts, mixed = {}, {}, {}, {}
    for _, l in ipairs(host.take()) do
      local kind, key, v = l[1], l[2], l[3]
      if kind == "+" then
        local w, k = key:match("^([tf])(%d+)$")
        k = number(k, 0, 15)
        if k and v then (w == "t" and turns or fine)[k] = math.max(-127, math.min(127, v)) end
      elseif kind == "!" then
        local w, k = key:match("^([phg]) (%d+)$")
        k = number(k, 0, w == "g" and 16 or 15)
        if k then acts[#acts + 1] = { w, k } end
      else
        local op, id, x = (key .. " " .. v):match("^m(%d+)[. ](%d+) (%d+)$")
        op, id, x = number(op, 1, 40), number(id, 0, 155), number(x, 0, 16383)
        if op and id and x then mixed[#mixed + 1] = { op, id, x } end
      end
    end
    if connected and (next(turns) or next(fine) or acts[1]) then hands(turns, fine, acts) end
    for _, m in ipairs(mixed) do X.set(m[1], m[2], m[3]) end   -- the mixer works without an E16 too
    if not connected then tw = {} return end
    if W.page ~= cur then W.page, tw = cur, {} end
    for k in pairs(tw) do if tw[k].due ~= 0 then twist(k) end end
  end
  function W.tick()
    X.run()
    if tick == 150 then W.start() end
    if tick % 25 == 3 then W.on = S.lib.open() and host.watched() end
    if not W.on then return end
    W.hand()
    local mix = X.on()
    if mix then X.step() end
    for _ = 1, mix and tick % 2 or 2 do                    -- the mixer needs the time more
      local k = W.k
      W.k = (k + 1) % 16
      local ok, o = pcall(function() return mpc.controlSurface.qlinks[k] end)
      o = ok and o or {}
      local n = tostring(getv(o.TargetName) or "")
      if n ~= W.qn[k] then W.qn[k], W.mx[k] = n, 1 end
      local v = getv(o.ValueString)
      if v == nil or v == "" then v = select(2, callm(o, "GetValueString")) end
      W.qt[k] = n ~= "" and tostring(v or "") or ""
      local _, p = callm(o, "GetPosition")
      p = type(p) == "number" and p or 0
      if p > 1.5 then W.mx[k] = 127 end                    -- the scale is not documented, see qposition
      W.qx[k] = boolpos(W.qt[k], math.max(0, math.min(FULL, math.floor(p / W.mx[k] * FULL + 0.5))))
    end
    if tick % (tick - (W.hot or -1000) < 25 and 2 or mix and 3 or 5) ~= 0 then return end   -- quicker while somebody turns here; else ten pictures a second; "n" makes one a second a sign of life
    local s = W.json()
    if s ~= W.sent and #s <= 32000 then W.sent = s; host.send(s) end
  end
end

-- ---------------------------------------------------------------- receive

-- RECORDER TEST (v1.7.1): control side, see S.recLabel above.
S.rec.so = "/data/mpc-addins/oxie16-meter/meter.so"
S.rec.mark = 123456789                               -- a refused bridge frame returns the args verbatim: slot 4 gives it away
S.rec.errs = { [1] = "no playback stream seen yet", [2] = "unsupported sample format", [3] = "pair not available",
  [4] = "out of memory", [5] = "cannot create file (OXIE16_REC_DIR?)", [6] = "thread start failed",
  [7] = "write error (disk full?)", [9] = "playback stream closed" }
-- rec(cmd, pairA, pairB, mark, 0) -> { state, secs, kib, drops, err }
--   cmd 0 = status, 1 = start (pairB -1 = single pair), 2 = stop; state 0 idle, 1 recording, 2 finalizing
function S.recCall(cmd, a, b)
  local R = S.rec
  if not R.fn then
    local ok, f, why = pcall(package.loadlib, R.so, "oxie16_rec")
    if ok and type(f) == "function" then
      R.fn = f
    else
      if not R.miss then
        R.miss = true
        log("recorder: oxie16_rec not found in meter.so (" .. tostring(why or f) .. ") -- rebuild meter.so with oxie16_rec.h")
      end
      return nil
    end
  end
  local ok, r = pcall(function() return { R.fn(cmd, a, b, R.mark, 0) } end)
  if not ok then log("recorder: call error: " .. tostring(r)) return nil end
  if type(r) ~= "table" or r[1] == nil or r[4] == R.mark then
    log("recorder: bridge call refused (no results)")
    return nil
  end
  return r
end
function S.recToggle(k)                              -- long press on VOL B output cell: record ALL outputs as FLAC
  local R = S.rec
  local s = S.recCall(0, 0, 0)
  if not s then R.err, R.fails = 0, (R.fails or 0) + 1 return end
  if s[1] ~= 0 then
    if s[1] == 1 then
      log("recorder: STOP requested (all outputs)")
      S.recCall(2, 0, 0)
      sendRecState()
    else
      log("recorder: busy (state " .. tostring(s[1]) .. ")")
    end
    return
  end
  local r = S.recCall(1, 0, -1)
  if not r then return end
  if r[1] == 1 then
    R.active, R.cell, R.pair, R.secs = true, k, nil, 0
    log("recorder: STARTED all output pairs as FLAC")
    for i = 12, 15 do if connected and S.bp() == 14 then sendName(i, S.recLabel(i) or "REC ") end end
    sendRecState()
  else
    R.err, R.fails = r[5], (R.fails or 0) + 1
    log(string.format("recorder: start FAILED, err=%s (%s)", tostring(r[5]), tostring(R.errs[r[5]] or "?")))
  end
end
function S.recPoll()                                 -- twice a second: notice the end of a recording, restore the label
  local R = S.rec
  if not R.active then return end
  local r = S.recCall(0, 0, 0)
  if not r then return end
  R.secs = r[2]
  if r[1] == 0 then
    if r[5] ~= 0 then R.err, R.fails = r[5], (R.fails or 0) + 1 end
    R.active, R.cell, R.pair = false, nil, nil
    sendRecState()
    log(string.format("recorder: FINISHED %d s, %d KiB, %d dropped frames, err=%d%s", r[2], r[3], r[4], r[5],
      r[5] ~= 0 and (" (" .. tostring(R.errs[r[5]] or "?") .. ")") or ""))
    if connected and S.bp() == 14 then
      for i = 12, 15 do sendName(i, mutd[i] and "MUTE" or names[i] or "    ") end
    end
  elseif tick % 250 == 7 then
    log(string.format("recorder: running %d s, %d KiB, %d dropped frames", r[2], r[3], r[4]))
  end
end

function S.HandleMIDICC(ch, ccnum, value)          -- verified signature: (channel, cc, value)
  -- pcall-guarded like HandleTimer (v1.2.1). Field finding, 08.12.: a track
  -- position move ACROSS a mixer page boundary (e.g. 3 -> 9, not 3 -> 7)
  -- corrupts the engine's runtime normalTracks slot table (encoders 3 AND 4
  -- both drove track 3, 5 drove track 4, track 8 dropped out entirely; the
  -- runtime table only -- save + reload heals it, the project file stays
  -- correct) and could even freeze project loading or kill this script. In
  -- that poisoned state a callback error must not take the whole script
  -- down: a dead script stops the CC 100 keepalive and the E16 shows NO MPC
  local ok, err = pcall(function()
    if type(ch) ~= "number" or type(ccnum) ~= "number" or type(value) ~= "number" then return end
    if ch < 0 or ch > 15 or ccnum < 0 or ccnum > 127 then return end
    wireCC = 0                                   -- each MIDI callback is its own wire window: the
                                                 -- E16's input sees the replies of one callback as one burst
    seen = tick
    if ch == 15 then
      -- channel 15 is both encoder 16 and the control channel: only the
      -- control CCs are handled here, encoder 16's CC 10/11 fall through
      if ccnum == CCPAGE then
        local page = value + 1
        if page <= #PAGES then
          local newPage = page ~= cur or pgd(page).map   -- the E16 starts a mapped page empty, even on the same one
          local oldPage = cur
          cur = page
          S.mp.half = nil
          if S.mp.on then S.mp.sendPages() end   -- first: the E16 drops everything until it hears its page confirmed
          if not newPage and S.mp.on then S.mp.resend = tick + 1 end   -- it asked again: what came before was dropped
          if newPage then
            hybPrevPage = oldPage               -- V160: where we came from (page 12 guarantees mode 12 for VOL A)
            log(string.format("V143 diag: page entry %d (was %d)%s", page, oldPage, QMODE[page] and (" mode demand " .. QMODE[page]) or " no mode demand"))
            if S.mp.on and not pgd(page).map then S.mp.resend = tick + 15 end   -- the E16 may have dropped its labels: no gap may stay
            if page ~= HYBRID.page or pgd(page).map or S.mp.pages[oldPage] then
              -- v1.5.1: leaving VOL A -- SILENT: the scene clears its own
              -- hybrid flags on every page change (enterPage), so no CC 4
              -- traffic is needed, and the page-switch burst must stay at
              -- its pre-hybrid size (the E16 drops burst tails)
              for i = 0, 15 do
                if hyb[i] then
                  hyb[i] = nil
                  bindHybCh(i, false)
                end
              end
              hybDemanded = false               -- a pending demand's settle clock must not survive the visit
            end
            refresh()
            -- v1.5.0: the E16 page change also switches the Q-Link mode through
            -- the Sidekick add-in (log-only on failure, the mode then stays manual).
            -- HARD RULE (V142): Q pages re-assert their mode UNCONDITIONALLY on every
            -- entry, so no mode left over from earlier (e.g. a VOL A mirror demand)
            -- can leak into a Q page. This handler is the ONLY place mode commands
            -- are ever sent.
            -- the Sidekick add-in (log-only on failure, the mode then stays manual)
            if QMODE[page] and not pgd(page).map then
              -- V160b: entering the srcPage straight from VOL A does not need its mode
              -- either -- the mirror demand (or the immediate 12 -> 13 -> 12 round trip
              -- through a page whose entry handler set it unconditionally) already put the
              -- MPC in srcPage's mode. hybModeSet is true ONLY while the currently set mode
              -- IS srcPage's (cleared by any other mode send and by project reloads).
              if CFG.hybSkipRedundantMode and page == HYBRID.srcPage and hybModeSet and not CFG.hybFollowActive then
                log("V160: page " .. tostring(HYBRID.srcPage) .. " entry: mode already " .. tostring(QMODE[HYBRID.srcPage]) .. " (set by the VOL A mirror), demand skipped")
              else
                sendMode(QMODE[page])
                hybModeSet = (QMODE[page] == QMODE[HYBRID.srcPage])
              end
              -- v1.5.1: a Q page's switch tells us the mode (VOL A's fast path)
            end
          end
        end
        return
      elseif ccnum == CCBEAT then
        if not connected then
          connected = true
          -- v1.5.1: a rebooted E16 lost its hybrid flags -- drop ours too, so
          -- updateHyb re-flags (and re-paints) the mirror cells; the native
          -- bindings survive (the page never left VOL A on this side)
          if S.mp.hybMode() then for i = 0, 15 do hyb[i] = nil end end
          if S.mp.on then S.mp.sendPages(); S.mp.allNames() end
          refresh()
          sendRecState()
          log("E16 connected, page " .. cur)
        end
        return
      elseif ccnum == 95 then S.learn.hold(value) return
      elseif (ccnum == CCPRESS or ccnum == CCLPRESS) and S.learn.k then return
      elseif ccnum == CCPRESS then
        if pgd(cur).map then S.mp.act(value, "press") return end
        if isQ(cur) or (cur == HYBRID.page and hyb[value]) then applyToggle(value) end
        local d = pgd(cur)
        if d.prop == "Pan" then applyCenter(value)
        elseif d.prop == "Volume" then applyMute(value)
        elseif d.prop and d.prop:sub(1, 4) == "Send" then applySendToggle(value) end
        return
      elseif ccnum == CCLPRESS then
        local d = pgd(cur)
        if d.map then S.mp.act(value, "hold") return end
        if d.prop == "Volume" then
          if d.master and value == 11 then S.stemToggle()
          elseif d.master and value >= 12 and METERPAIR[value + 1] then S.recToggle(value)
          end
        end
        return
      end
    end
    if not connected then return end
    if ccnum == CCLO then S.web.at[ch] = tick end
    if (isQ(cur) or hyb[ch]) and (ccnum == CCHI or ccnum == CCLO) then
      -- a bound Q-page turn: the MPC engine already applied it natively, the
      -- software path is gone (v1.1.1) -- only the meter and the ring-follow
      -- freshness marker consume it
      if ccnum == CCLO then
        local d = value < 64 and value or value > 64 and value - 128 or 0
        if CFG.debug then                        -- ROTATION METER: sum the decoded deltas per encoder
          nsweep[ch] = (nsweep[ch] or 0) + d
          nsweepAt = tick
        end
        if d ~= 0 then S.learn.turned(ch) end
        if d ~= 0 then Q.qevAt[ch] = tick end     -- pollQ: the ring follows without the agreement gate
        if d ~= 0 and pgd(cur).map then S.mp.touchQ(ch) end
        if d ~= 0 then lastTurn = ch end          -- the title shows this Q-Link's name + value
        if d ~= 0 and CFG.debug then log(string.format("V143 diag: turn enc %d d=%+d page=%d tick=%d (native-bound, not applied in software)", ch + 1, d, cur, tick)) end
      end
      return
    end
    if ccnum == CCHI then
      vhi[ch] = value
    elseif ccnum == CCLO then
      local x = ((vhi[ch] or 0) << 7) | value
      if pgd(cur).map then S.mp.turn(ch, x) else applySet(ch, x) end
    end
  end)
  if not ok then log("ERROR: HandleMIDICC failed: " .. tostring(err)) end
end

-- STEM RECORDER (insert side): control from OXIE16.lua. Paste before "function S.HandleTimer()".
-- fmt: 0 = float32 WAV (no clipping above 0 dBFS, recommended for pre-fader stems), 1 = 24-bit WAV, 2 = 24-bit FLAC
S.stem = S.stem or { active = false, fmt = 2, fn = nil }
S.stem.errs = { [1] = "no mapped meter instance", [2] = "cannot write to the target folder", [3] = "out of memory",
  [4] = "thread start failed", [5] = "write error (disk full?)", [6] = "busy (still finalising)", [7] = "bad format",
  [8] = "no track is armed for stem recording" }
function S.stemCall(cmd, mask, fmt)                    -- 0 status, 1 start, 2 stop, 3 arm (instance id, 1 or 0)
  local R = S.stem
  if not S.stemPath then log("stems: plugin path unknown yet (track meter registry not loaded)") return nil end
  if not R.fn then
    local ok, f, why = pcall(package.loadlib, S.stemPath, "oxie16_meter_rec")
    if ok and type(f) == "function" then
      R.fn = f
    else
      log("stems: oxie16_meter_rec not found (" .. tostring(why or f) .. ") -- rebuild the OXIE16 Meter plugin with oxie16_stem.h")
      return nil
    end
  end
  local MARK = 123456789                               -- a refused bridge frame returns the args verbatim: slot 6 gives it away
  local ok, r = pcall(function() return { R.fn(cmd, mask, fmt, 0, 0, MARK) } end)
  if not ok then log("stems: call error: " .. tostring(r)) return nil end
  if type(r) ~= "table" or r[1] == nil or r[6] == MARK then log("stems: bridge call refused (no results)") return nil end
  return r                                            -- { state, n, secs, kib, gapframes, err }
end
function S.stemFail(err) S.stem.err, S.stem.fails = err, (S.stem.fails or 0) + 1 end   -- for the mixer of the web page
function S.stemToggle()
  local R = S.stem
  local s = S.stemCall(0, 0, 0)
  if not s then S.stemFail(1) return end
  if s[1] == 0 then
    local r = S.stemCall(1, 0, R.fmt)
    if not r then return end
    if r[1] == 1 or r[1] == 2 then
      R.active, R.secs, R.count = true, 0, 0
      sendRecState()
      log(string.format("stems: STARTED (%s), all armed tracks begin in the same host cycle",
        R.fmt == 0 and "float32 WAV" or (R.fmt == 1 and "24-bit WAV" or "24-bit FLAC")))
    else
      S.stemFail(r[6])
      log(string.format("stems: start FAILED err=%s (%s)", tostring(r[6]), tostring(R.errs[r[6]] or "?")))
    end
  elseif s[1] == 1 or s[1] == 2 then
    log("stems: STOP requested")
    S.stemCall(2, 0, 0)
    sendRecState()
  else
    log("stems: busy (finalising), state " .. tostring(s[1]))
  end
end
function S.stemPoll()                                 -- twice a second: report progress, notice the end
  local R = S.stem
  if not R.active then return end
  local r = S.stemCall(0, 0, 0)
  if not r then return end
  R.secs, R.count = r[3], r[2]
  if r[1] == 0 then
    R.active = false
    if r[6] ~= 0 then S.stemFail(r[6]) end
    sendRecState()
    log(string.format("stems: FINISHED %d s, %d KiB, %d silence frames inserted (host skips/dropped blocks), err=%d%s",
      r[3], r[4], r[5], r[6], r[6] ~= 0 and (" (" .. tostring(R.errs[r[6]] or "?") .. ")") or ""))
  elseif tick % 250 == 7 then
    log(string.format("stems: running, %d tracks, %d s, %d KiB, %d silence frames", r[2], r[3], r[4], r[5]))
  end
end

function S.HandleTimer()
  tick = tick + 1
  if tick % 250 == 0 then pcall(S.checkB) end
  if not bDone and tick % 250 == 0 then pcall(resolveB) end   -- bank B retry driver: the VOL B names need bank B even without meter instances (cold-start race, see resolveB)
  if tick % 250 == 0 then pcall(projectTick) end
  if tick % 100 == 50 then S.mp.watch() end
  if tick % 25 == 7 then pcall(S.recPoll); pcall(S.stemPoll) end
  wireCC = 0                                   -- a new timer callback: the wire is empty again
  local ok, err = pcall(function()
    if CFG.debug and nsweepAt > -1000 and tick - nsweepAt > 50 then
      for i = 0, 15 do                               -- ROTATION METER: flush after the turn stops
        local n = nsweep[i]
        if n and n ~= 0 then
          log(string.format("encoder %d sweep: %+d units of 128 (one FULL rotation should be 128)", i + 1, n))
        end
        nsweep[i] = nil
      end
      nsweepAt = -1000
    end
    if connected and tick - seen > CFG.timeout then
      connected = false
      log("E16 gone")
    end
    if CFG.debug and tick % 500 == 0 then              -- log diet: heartbeat only every 10 s
      log(string.format("link: connected=%s page=%d sent=%d failed=%d", tostring(connected), cur, sent, sentFail))
    end
    local mOk, mErr = pcall(S.web.mix.meters)              -- the meters of the MPC itself, for the E16 and the web page
    if not mOk and mErr ~= S.web.mix.mErr then S.web.mix.mErr = mErr; log("meters: " .. tostring(mErr)) end
    -- MASTER METER (oxie16-meter M2): per-pair peaks from the interposer.
    -- getPairs returns all 15 device channel pairs (each = max of the pair's
    -- two channels, scaled 1e6) plus the raw block counter, all integers via
    -- the in-place bridge contract. VOL B's cells are submixes 1-8, returns
    -- 1-4 and the first four outputs (Out 1/2 = MAIN = pair 0); VU goes out
    -- as CC 9 on the cell's channel (the same channel space as the CC 10/11
    -- value pairs) ONLY while the E16 shows VOL B and CFG.meterVU is set --
    -- the E16 scene draws the meter bar over the value arc. Cell->pair map:
    -- the four outputs are the VERIFIED device pairs 0-3 (2n-2/2n-1 matrix);
    -- the submix/return buses have NO device pairs (verified: Submix 1 only
    -- lights MAIN), their cells keep the value arc.
    if not meterLoaded then
      meterLoaded = true
      local ok, f = pcall(package.loadlib, "/data/mpc-addins/oxie16-meter/meter.so", "oxie16_getPairs")
      if ok and type(f) == "function" then
        meterPairs = f
        log("meter: getPairs loaded")
        local ok2, f2 = pcall(package.loadlib, "/data/mpc-addins/oxie16-meter/meter.so", "oxie16_getSides")
        TVU.outs = ok2 and type(f2) == "function" and f2 or nil
      elseif ok then
        log("meter: getPairs export missing: " .. tostring(f))
      else
        log("meter: getPairs load failed: " .. tostring(f))
      end
    end
    if meterPairs then
      local mok, err = pcall(function()
        -- In-place bridge contract (device-proven 12.2026): the 16 integer
        -- args ARE the output slots; the interpreter reads the results from
        -- the unmoved arg slots, typed by our integer literals. A validation
        -- fail comes back as the args themselves: all-zero peaks with
        -- blocks == 0, the guard below skips it.
        local p = { meterPairs(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
        local blocks = p[16]
        if type(blocks) == "number" and blocks > 0 then
          local fresh = blocks ~= lastBlocks         -- frozen blocks = stopped stream: decay, no attack
          lastBlocks = blocks
          for i = 0, 14 do
            local x = (type(p[i + 1]) == "number" and p[i + 1] or 0) / 1e6
            pv[i] = math.max(fresh and x or 0, (pv[i] or 0) * 0.94)
            if fresh and x >= CFG.clipAt then clipAt[i] = tick end  -- 0 dBFS on the pair: arm the clip flash
          end
          if TVU.outs and S.web.mix.on() then                -- left and right, only the mixer of the web page shows them
            local o = { TVU.outs(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
            for i = 0, #o == 16 and 14 or -1 do
              local lr = fresh and o[i + 1] or 0
              TVU.sides(140 + i, (lr >> 24 & 0xFFFFFF) / 1e6, (lr & 0xFFFFFF) / 1e6)
            end
          end
          -- VU sends skip the 25-tick resync bursts (32 value CCs + names):
          -- the E16's midi-in drops burst tails, VU can wait one tick
          if CFG.meterVU and connected and S.bp() == 14 and tick % 25 ~= 0 then
            local cand, fb = {}, 0
            for k = 0, 15 do
              local pr = METERPAIR[k + 1]
              if pr then
                -- dBFS scale (v1.6.1): -60 dB floor, 0 dBFS = the full ring,
                -- 3.75 dB per LED -- the scene's colour bands become dB bands
                -- (green below -22.5 dB peaks, yellow -22.5..-10.8, red above)
                local x = math.max(0, math.min(127, math.floor((dbfs(pv[pr]) + 60) / 60 * 127 + 0.5)))
                if x ~= pc[k] then
                  cand[#cand + 1] = { k, x, math.abs(x - (pc[k] or 0)) }
                end
                if tick - (clipAt[pr] or -1000) < 25 then fb = fb | (1 << k) end  -- armed pair: bit k of the clip bitmap
              end
              -- v1.7.0: a submix/return insert clip (pre-fader, at/above
              -- CFG.clipAt) arms VOL B cell k the same way -- one bitmap,
              -- one sender, both sources
              if k <= 11 and tick - (TVU.tclip[k + 128] or -1000) < 25 then fb = fb | (1 << k) end
            end
            if #cand > 1 then                        -- biggest change first: the eye follows the loudest bus
              table.sort(cand, function(a, b) return a[3] > b[3] end)
            end
            for n = 1, math.min(#cand, 16) do
              cc(cand[n][1], 9, cand[n][2])           -- CC 9 on channel k = VU of VOL B cell k+1
              pc[cand[n][1]] = cand[n][2]
            end
            -- CLIP FLASH (v1.6.1): CC 96..98 were reserved for the overload
            -- flash since protocol v3 but the MPC never sent them; now a 0
            -- dBFS pair peak arms its VOL B cell red for 500 ms (the scene's
            -- flash wins over flash/OWN/meter, the ring goes solid red).
            -- Change-triggered, plus a 10-tick heal re-send while the bitmap
            -- stays nonzero (a lost CC 98 would otherwise eat the whole flash)
            if fb ~= lastFb or (fb > 0 and tick - fbAt >= 10) then
              lastFb, fbAt = fb, tick
              cc(15, CCFLASH0,     fb         & 127)  -- bit j of byte m = ring m*7+j+1 = cell m*7+j+1
              cc(15, CCFLASH0 + 1, (fb >> 7)  & 127)
              cc(15, CCFLASH0 + 2, (fb >> 14) & 127)
            end
          end
          if tick % 125 == 0 then                    -- 2.5 s pipeline status line (dBFS)
            log(string.format("VU main=%.1f out34=%.1f out56=%.1f out78=%.1f blocks=%d",
              dbfs(pv[0]), dbfs(pv[1]), dbfs(pv[2]), dbfs(pv[3]), blocks))
          end
        end
      end)
      if not mok and tick % 125 == 0 then log("meter error: " .. tostring(err)) end
    end
    -- TRACK METER: the VST insert publishes instance IDs and peaks in a shared
    -- registry. Lazy Cmd10 follows the host's own track objects, matches the track
    -- name against the current MPC track list, then stores the resulting
    -- instance -> track-slot relation with oxie16_meter_assign. Mapping never
    -- changes insert enable, mute or track-name state. Name changes are checked
    -- twice a second so moves/renames update the slot assignment. The VU path
    -- below remains pre-fader and sends CC 9 on VOL A (normal tracks) or VOL B
    -- (submixes/returns); output masters keep their existing meter.so path.
    local T = S.tmi or {}
    S.tmi = T
    if not T.prepped then
      T.prepped = true
      T.b, T.ids, T.lastSlot = {}, {}, {}
      T.slotNames = {}
      local TT = (type(mpc) == "table" and type(mpc.tracks) == "table") and mpc.tracks or {}
      T.TT = TT
      T.objName = function(t)
        -- the Name property is a PROPERTY OBJECT (the string lives at
        -- .value); GetName() is the method fallback (both device-proven)
        if type(t) ~= "table" then return nil end
        local ok, r = pcall(function() return t.Name and t.Name.value end)
        if ok and type(r) == "string" then return r end
        local okg, g = callm(t, "GetName")
        if okg and type(g) == "string" then return g end
        return nil
      end
      T.trkName = function(i)
        return T.objName(TT.normalTracks and TT.normalTracks[i])
      end
      -- Lazy cmd-10 name map: load only when an unmapped instance or track-layout change needs it.
      T.paths = {
        "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
        "/media/sda1/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
        "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm32.so",
      }
      T.loadNameMap = function()
        if T.nameMap then return T.nameMap end
        for _, pth in ipairs(T.paths) do
          local ok, f = pcall(package.loadlib, pth, "oxie16_meter_vst")
          if ok and type(f) == "function" then
            T.nameMap = f
            return f
          end
        end
        return nil
      end
    end
    if not T.read and tick % 50 == 0 then
      T.pi = (T.pi or 0) + 1
      local pth = T.paths[T.pi]
      if pth then
        local ok, f = pcall(package.loadlib, pth, "oxie16_meter_read")
        if ok and type(f) == "function" then
          T.read = f
          local okA, fa = pcall(package.loadlib, pth, "oxie16_meter_assign")
          T.assign = (okA and type(fa) == "function") and fa or nil
          log("track meter: registry loaded " .. pth); S.stemPath = pth
        end
      elseif not T.gaveUp then
        T.gaveUp = true
        log("track meter: plugin not found -- copy 'JoeKays - VST - OXIE16 Meter' into a drive's 'VST2 Plugins' folder (no track VU without it)")
      end
    end
    if T.read then
      -- PAGE-SWITCH GHOST CLEAR (v1.7.0): the E16 stores CC 9 values
      -- page-independently, so a VOL A track VU keeps burning on the VOL B
      -- cell that shares its channel : a static
      -- green half ring on Return 1 = track 9's stale VU, channel 8. On
      -- every page switch involving a VOL page, zero all 16 CC 9 values on
      -- the next quiet connected tick and drop every hysteresis cache:
      -- whichever meter is active re-drives its cells within one tick.
      if T.lastCur ~= cur then
        if T.lastCur == 13 or T.lastCur == 14 or cur == 13 or cur == 14 then
          T.zeroDue = tick + 1
        end
        T.lastCur = cur
      end
      if T.zeroDue and tick >= T.zeroDue and connected and tick % 25 ~= 0 then
        T.zeroDue = nil
        S.mp.vu = {}
        for k = 0, 15 do
          cc(k, 9, 0)
          TVU.tpc[k], pc[k], TVU.spc[k] = nil, nil, nil
        end
      end
      -- FADER-POSITION CACHE: refreshed twice a
      -- second, page-independent -- the send branches and the clip arm
      -- below need the fader even off the VOL pages, and last[] is
      -- page-bound. Volume.value is the fader position 0..1.
      if tick % 25 == 0 then
        for i = 0, 15 do
          local ok, v = pcall(function()
            return T.TT.normalTracks[i] and T.TT.normalTracks[i].Volume and T.TT.normalTracks[i].Volume.value
          end)
          local ex = (ok and type(v) == "number") and true or false
          TVU.tvol[i] = ex and v or nil
        end
        pcall(resolveB)
        for i = 0, 11 do
          local o = (i < 8 and SUBS[i + 1]) or RETS[i - 7]
          local ok, v = pcall(function() return o and o.Volume and o.Volume.value end)
          TVU.smvol[i] = (ok and type(v) == "number") and v or nil
        end
      end
      local okR, pr = pcall(function()
        return { T.read(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, -- luacheck: ignore 631
          0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
          0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
          0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
          0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0) }
      end)
      local p = (okR and type(pr) == "table" and pr[1] == 0x4F584D31) and pr or nil
      if not p and not T.badLogged and tick % 125 == 0 then
        T.badLogged = true
        log("track meter: registry unavailable (" .. tostring(pr) .. ") -- no track VU")
      end
      if p then
        local unmapped, msMap, slotById = 0, {}, {}
        TVU.stem = {}                                      -- by channel: { instance, armed for stem recording }
        for i = 0, 47 do
          local id = p[3 + i * 5]
          if type(id) == "number" and id > 0 then
            local b = p[4 + i * 5] or 0
            local pk = (p[5 + i * 5] or 0) / 1e6
            local slot = p[6 + i * 5] or -1
            local db = b - (T.b[id] or b)
            T.b[id] = b
            slotById[id] = slot
            if slot >= 0 and T.lastSlot[id] ~= slot then
              T.lastSlot[id] = slot
              log(string.format("track meter: instance %d already holds track slot %d (preset or earlier run)", id, slot + 1))
            end
            if not T.ids[id] and slot < 0 then T.mapDirty, T.mapRetry, T.mapAttempts = true, 0, 0 end
            T.ids[id] = true
            msMap[slot] = true
            local x = (db > 0) and pk or 0
            local lr = p[7 + i * 5]                          -- both sides, plugins before v1.8.0 have 0 here
            lr = type(lr) == "number" and math.floor(lr) or 0
            local req = lr >> 51 & 3                         -- "Record Stems" was switched in the plugin: 1 off, 2 on
            if req ~= 0 and (req == 2) ~= S.stem.active then S.stemToggle() end
            if slot >= 0 and lr > 0 then
              if lr >> 49 & 1 == 1 then TVU.stem[slot] = { id, lr >> 50 & 1 } end
              TVU.sides(slot, db > 0 and (lr >> 24 & 0xFFFFFF) / 1e6 or 0, db > 0 and (lr & 0xFFFFFF) / 1e6 or 0)
            end
            if slot >= 0 and slot <= 127 then            -- mapped pages reach past track 16
              TVU.tpv[slot] = math.max(x, (TVU.tpv[slot] or 0) * 0.94)
              local fv = TVU.tvol[slot]
              if x * faderGain(fv or 1) >= CFG.clipAt then TVU.tclip[slot] = tick end
            elseif slot >= 128 and slot <= 139 then
              local si = slot - 128
              TVU.spv[si] = math.max(x, (TVU.spv[si] or 0) * 0.94)
              local fv = TVU.smvol[si]
              if x * faderGain(fv or 1) >= CFG.clipAt then TVU.tclip[slot] = tick end
            end
            if slot < 0 then unmapped = unmapped + 1 end
          end
        end
        T.ms = msMap

        -- Lazy Cmd10 mapping: the native bridge follows the host's own objects
        -- (track -> mixer owner -> inserts -> this plugin) and returns the track
        -- name per instance. Match it against the current MPC track list, then
        -- persist id -> track slot in the meter registry. Nothing is changed.
        local names, sigParts = {}, {}
        if tick % 25 == 0 then
          local nt = 0
          pcall(function() nt = mpc.tracks.normalTracks.GetCount and mpc.tracks.normalTracks.GetCount() or 0 end)
          if type(nt) ~= "number" or nt <= 0 then nt = 16 end
          if nt > 128 then nt = 128 end
          local base = (T.trkName(0) == nil or T.trkName(0) == "") and 1 or 0
          for idx = base, base + nt - 1 do
            local slot = idx - base
            local name = T.trkName(idx)
            name = (type(name) == "string") and name or ""
            names[slot] = name
            sigParts[#sigParts + 1] = tostring(#name) .. ":" .. name
          end
          resolveB()
          for i = 1, 8 do
            local name = T.objName(SUBS[i])
            name = (type(name) == "string") and name or ""
            names[127 + i] = name
            sigParts[#sigParts + 1] = tostring(#name) .. ":" .. name
          end
          for i = 1, 4 do
            local name = T.objName(RETS[i])
            name = (type(name) == "string") and name or ""
            names[135 + i] = name
            sigParts[#sigParts + 1] = tostring(#name) .. ":" .. name
          end
          local sig = table.concat(sigParts, "|")
          if sig ~= T.nameSig then
            if T.nameSig ~= nil then T.clearNameMappings = true end
            T.nameSig, T.slotNames, T.mapDirty, T.mapRetry, T.mapAttempts = sig, names, true, 0, 0
          end
          T.slotNamesReady = true
        end

        if p[2] > 0 and T.slotNamesReady and tick >= (T.mapRetry or 0)
          and (T.mapDirty or unmapped > 0)
          and not (S.stem and S.stem.active) then
          local nameMap = T.loadNameMap()
          if not nameMap then
            if not T.nameMapMissingLogged then
              T.nameMapMissingLogged = true
              log("track meter: Cmd10 name-map export unavailable -- no automatic track mapping")
            end
            T.mapRetry = tick + 500
          elseif not T.assign then
            if not T.assignMissingLogged then
              T.assignMissingLogged = true
              log("track meter: assign export unavailable -- cannot persist the Cmd10 mapping")
            end
            T.mapRetry = tick + 500
          else
            local ok0, count, id0, h10, h20, valid0 = pcall(nameMap, 10, 0, 0, 0, 0)
            local rows = {}
            local pending = ok0 and count == -1      -- the native scan runs in the background
            local complete = ok0 and type(count) == "number" and count >= 0 and count <= 48
            if complete and count > 0 then rows[1] = { id0, h10, h20, valid0 } end
            if complete then
              for page = 1, count - 1 do
                local okp, ncount, id, h1, h2, valid = pcall(nameMap, 10, page, 0, 0, 0)
                if not okp or ncount ~= count then complete = false break end
                rows[page + 1] = { id, h1, h2, valid }
              end
            end
            if complete then
              local byName = {}
              for slot, name in pairs(T.slotNames or {}) do
                if type(name) == "string" and name ~= "" then
                  local key = S.lib.key(name)
                  if byName[key] == nil then byName[key] = slot
                  else byName[key] = false end -- duplicate track names are deliberately not guessed
                end
              end
              if T.clearNameMappings then
                for _, row in ipairs(rows) do
                  local id = row[1]
                  if type(id) == "number" and id > 0 and (slotById[id] or -1) >= 0 then
                    local okA, status = pcall(T.assign, id, -1, 0)
                    if okA and status == 1 then slotById[id] = -1 end
                  end
                end
                T.clearNameMappings = nil
              end
              local labeled, nameMatches = 0, 0
              -- one row per (instance, track): a program shared by several tracks
              -- yields several rows, the lowest matching slot wins
              local ids, desiredById = {}, {}
              for _, row in ipairs(rows) do
                local id, h1, h2, valid = row[1], row[2], row[3], row[4]
                if type(id) == "number" and id > 0 and valid == 1 then
                  ids[id] = true
                  local desired = byName[tostring(h1) .. ":" .. tostring(h2)]
                  if desired and (not desiredById[id] or desired < desiredById[id]) then
                    desiredById[id] = desired
                  end
                end
              end
              for id in pairs(ids) do
                labeled = labeled + 1
                local desired = desiredById[id]
                local current = slotById[id] or -1
                if desired then
                  nameMatches = nameMatches + 1
                  if current ~= desired then
                    local okA, status = pcall(T.assign, id, desired, 0)
                    if okA and status == 1 then
                      slotById[id] = desired
                      T.lastSlot[id] = desired
                      log("track meter: instance " .. id .. " = track slot " .. (desired + 1) .. " (host track link)")
                    end
                  end
                elseif current >= 0 then
                  -- Missing/duplicate current names are not a safe slot guess:
                  -- clear any previous slot rather than leave a stale VU behind.
                  local okA, status = pcall(T.assign, id, -1, 0)
                  if okA and status == 1 then slotById[id] = -1 end
                end
              end
              unmapped = 0
              for _, slot in pairs(slotById) do if slot < 0 then unmapped = unmapped + 1 end end
              T.mapDirty = false
              T.mapAttempts = (T.mapAttempts or 0) + 1
              local retry = unmapped > 0 and (T.mapAttempts == 1 and 250 or 1500) or 500
              T.mapRetry = tick + retry
              if unmapped > 0 then
                log(string.format("track meter: Cmd10 rows=%d linked=%d name-matches=%d; unmapped=%d, retry in %.0f s",
                  count, labeled, nameMatches, unmapped, retry * CFG.timerMs / 1000))
              end
            elseif pending then
              T.mapRetry = tick + 10
            else
              T.mapRetry = tick + 100
              if not T.nameMapErrorLogged then
                T.nameMapErrorLogged = true
                log("track meter: Cmd10 name-map call failed -- will retry")
              end
            end
          end
        end
        -- VU out, part 2: VOL B cells 0-11 = submixes/returns via meter
        -- INSERTS (slots 128..139; the outputs on cells 12-15 stay with the
        -- master meter above, meter.so pairs). The effective level folds
        -- in faderGain (the MPC fader law) from the TVU.smvol cache.
        if CFG.meterVU and connected and S.bp() == 14 and tick % 25 ~= 0 then
          if tick % 25 == 1 then
            for i = 0, 11 do
              local mv = getv(prop(i, "Mute"))
              TVU.smut[i] = (mv == true or mv == 1) or nil
            end
          end
          local cand = {}
          for k = 0, 11 do
            local own = TVU.own(128 + k)
            if own or TVU.spv[k] ~= nil then
              local x = 0
              if own then x = math.max(0, math.min(127, math.floor((dbfs(math.max(own[1], own[2])) + 60) / 60 * 127 + 0.5)))
              elseif not TVU.smut[k] then
                local g = faderGain(TVU.smvol[k] or 1)
                x = math.max(0, math.min(127, math.floor((dbfs(TVU.spv[k] * g) + 60) / 60 * 127 + 0.5)))
              end
              if x ~= TVU.spc[k] then
                cand[#cand + 1] = { k, x, math.abs(x - (TVU.spc[k] or 0)) }
              end
            end
          end
          if #cand > 1 then
            table.sort(cand, function(a, b) return a[3] > b[3] end)
          end
          for n = 1, math.min(#cand, 12) do
            cc(cand[n][1], 9, cand[n][2])
            TVU.spc[cand[n][1]] = cand[n][2]
          end
        end
        -- VU out: VOL A only (page 13), same contract as the master meter:
        -- CC 9 on the cell's channel, hysteresis, loudest-change-first,
        -- 25-tick resync ticks spared, clip bitmap change-triggered with a
        -- 10-tick heal. The effective level is the PRE-fader insert peak
        -- times faderGain (the MPC fader law) from the page-independent
        -- TVU.tvol cache; a track without a mapped meter instance keeps its
        -- plain value arc.
        if CFG.meterVU and connected and S.bp() == 13 and tick % 25 ~= 0 then
          if tick % 25 == 1 then
            for i = 0, 15 do
              local mv = getv(prop(i, "Mute"))
              TVU.tmut[i] = (mv == true or mv == 1) or nil
            end
          end
          local cand, fb = {}, 0
          for k = 0, 15 do
            local own = TVU.own(k)
            if own or TVU.tpv[k] ~= nil then
              local x = 0
              if own then x = math.max(0, math.min(127, math.floor((dbfs(math.max(own[1], own[2])) + 60) / 60 * 127 + 0.5)))
              elseif not TVU.tmut[k] then
                local g = faderGain(TVU.tvol[k] or 1)
                x = math.max(0, math.min(127, math.floor((dbfs(TVU.tpv[k] * g) + 60) / 60 * 127 + 0.5)))
              end
              if x ~= TVU.tpc[k] then
                cand[#cand + 1] = { k, x, math.abs(x - (TVU.tpc[k] or 0)) }
              end
              if tick - (TVU.tclip[k] or -1000) < 25 then fb = fb | (1 << k) end
            end
          end
          if #cand > 1 then
            table.sort(cand, function(a, b) return a[3] > b[3] end)
          end
          for n = 1, math.min(#cand, 16) do
            cc(cand[n][1], 9, cand[n][2])
            TVU.tpc[cand[n][1]] = cand[n][2]
          end
          if fb ~= tlastFb or (fb > 0 and tick - tfbAt >= 10) then
            tlastFb, tfbAt = fb, tick
            cc(15, CCFLASH0,     fb         & 127)
            cc(15, CCFLASH0 + 1, (fb >> 7)  & 127)
            cc(15, CCFLASH0 + 2, (fb >> 14) & 127)
          end
        end
        if tick % 250 == 0 and (p[2] or 0) > 0 then
          local mappedN, loudest, ldb = 0, -1, -60.0
          for k = 0, 15 do
            if TVU.tpv[k] ~= nil then
              mappedN = mappedN + 1
              local d = dbfs(TVU.tpv[k])
              if d > ldb then loudest, ldb = k, d end
            end
          end
          local smN = 0
          for k = 0, 11 do
            if TVU.spv[k] ~= nil then smN = smN + 1 end
          end
          log(string.format("track meter: instances=%d mapped=%d+%d unmapped=%d loudest=t%d %.1f dB pre-fader",
            p[2] or 0, mappedN, smN, unmapped, loudest + 1, ldb))
        end
      end
    end
    if not connected then return end
    if tick % 50 == 0 and S.mp.on then S.mp.sendPages() end
    if S.mp.on then S.mp.names() end
    if tick % 50 == 0 then cc(15, CCBEAT, 1) end    -- keepalive: resets the E16's "NO MPC" idle alarm; a dead
    -- output port now shows as a permanent NO MPC instead of a healthy-looking
    -- link. On the Q page the only other idle traffic is the 2.5 s heal sweep
    -- (pollQ), which re-pushes identical slots -- nothing value-driven moves
    if isQ(cur) then
      S.mp.followMode()
      pollQ()
      return
    end
    if pgd(cur).map then S.mp.followMode(); S.mp.meters(); S.mp.tick() return end
    if S.mp.resend and tick >= S.mp.resend then         -- in two halves: all 16 cells at once are more than the E16's 128 message queue holds
      if S.mp.half then S.mp.resend, S.mp.half = nil, nil; sendState(8, 15)
      else S.mp.resend, S.mp.half = tick + 5, true; sendState(0, 7) end
    end
    if emptyPage(cur) then return end
    if cur == HYBRID.page and tick % 25 == 0 then updateHyb() end   -- v1.5.1: the mirror lives on VOL A only
    local changed = readValues()
    if tick % 25 == 0 then                              -- twice a second: names and colours, and a resync of the values
      if readNames() then sendState(0, 7); S.mp.resend, S.mp.half = tick + 5, true   -- the other half a moment later, as above
      else sendValues() end
    elseif changed then
      sendValues()
    end
    if cur == HYBRID.page then                        -- v1.5.1: poll the mirrored slots on VOL A too
      pollQ()
    end
  end)
  if not ok then log("timer error: " .. tostring(err)) end
  ok, err = pcall(S.link.step)
  if not ok and err ~= S.link.err then S.link.err = err; log("Q-Links: " .. tostring(err)) end
  ok, err = pcall(S.learn.step)
  if not ok and err ~= S.learn.err then S.learn.err = err; log("learn error: " .. tostring(err)) end
  ok, err = pcall(S.web.tick)
  if not ok and err ~= S.web.err then S.web.err = err; log("web: " .. tostring(err)) end
end

function S.OnLoad(...)
  if loaded then return end                            -- OnLoad can run more than once
  loaded = true
  local m = S.mappings and S.mappings.script
  -- only registered CCs reach HandleMIDICC: channels 0..15 for CC 0..8, 10, 11
  -- (names, colour, Q page value text, value halves), channel 15 for CC 96..100
  -- (flash, page, heartbeat) + press + name/value streams.
  if m then
    for ch = 0, 15 do
      for _, num in ipairs({ 0, 1, 2, 3, 5, 6, 7, 8, CCHI, CCLO, CCR0, CCR0 + 1, CCR0 + 2 }) do
        callm(m, "AddCCToScript", ch, num)
      end
    end
    for _, num in ipairs({ CCFLASH0, CCFLASH0 + 1, CCFLASH0 + 2, CCPAGE, CCBEAT }) do
      callm(m, "AddCCToScript", 15, num)
    end
    for num = CCNF, CCNF + 12 do                  -- the full Q-Link name stream
      callm(m, "AddCCToScript", 15, num)
    end
    for num = CCVF, CCVF + 12 do                  -- the full Q-Link value text stream
      callm(m, "AddCCToScript", 15, num)
    end
    callm(m, "AddCCToScript", 15, 95)             -- an encoder held down (quick learn)
    callm(m, "AddCCToScript", 15, CCPRESS)
    callm(m, "AddCCToScript", 15, CCLPRESS)       -- the encoder push (boolean toggle)
  end
  S.mp.use()
  S.mp.watch()
  if S.timer and not S.spare then callm(S.timer, "Start", CFG.timerMs) end
  -- one-time state probe: the units are decoded (01.12.) - GetLoopStart and
  -- GetEndOrLoop report pulses at 960 PPQ (1 bar 4/4 = 3840), SequenceStart and
  -- SequenceEnd return nil and were dropped, GetBPM matches the project
  if CFG.debug then
    local function callAndLog(o, name)
      local ok, r = callm(o, name)
      log(string.format("probe %s -> ok=%s value=%s", name, tostring(ok), tostring(r)))
    end
    callAndLog(mpc.sequencer, "GetLoopStart")
    callAndLog(mpc.sequencer, "GetLoop")
    callAndLog(mpc.sequencer, "GetEndOrLoop")
    callAndLog(mpc.currentSequence, "GetBPM")
  end
  log("mixer v1.9.3 V162 (protocol v3, native Q-Link binding, positional colours, hybrid mirror,"
      .. " VOL B VU + track VU via OXIE16 Meter, non-invasive track mapping from host objects)")
end

function S.OnUnload(...)
  pcall(S.learn.stop)
  if S.timer then callm(S.timer, "Stop") end
  bindNative(false)                                  -- never leave a binding behind
  for i = 0, 15 do hybOff(i) end
end

-- ---------------------------------------------------------------- THE SPARE
-- The MPC loads this script when the port of the E16 appears and unloads it when that goes. So the installer puts a second one next to it,
-- OXIE16Web, the same code (scripts/spare-script.sh) with an .ini without ports, which is always loaded. It does nothing while the
-- first one lives. Without that one it runs everything, with no E16 connected: the web page works.
do
  local BEAT = "/dev/shm/oxie16-script"
  local step, begin, stop, n, last, was = S.HandleTimer, S.OnLoad, S.OnUnload, 0, 0, nil
  local midi, asleep, quiet, at = S.HandleMIDICC, false, 0, 0
  S.spare = NAME ~= "OXIE16"
  function S.HandleTimer()
    n = n + 1
    if not S.spare then
      if n % 50 == 1 then pcall(S.lib.write, BEAT, tostring(n)) end
      return step()
    end
    if n % 50 == 1 then
      local ok, s = pcall(S.lib.read, BEAT)
      if not (ok and S.lib.open()) then last = n             -- without the library there is no web page either
      elseif s ~= was then was, last = s, n end
    end
    if n - last < 300 then
      if S.active then S.active = false log("the script of the E16 runs, this one waits") end
      return
    end
    if not S.active then
      S.active = true
      log("no E16 connected, this script runs the web page")
      begin()
    end
    return step()
  end
  if S.spare then
    function S.OnLoad() if S.timer then callm(S.timer, "Start", CFG.timerMs) end end
    function S.OnUnload(...)
      if S.active then return stop(...) end
      if S.timer then callm(S.timer, "Stop") end
    end
  else
    -- An E16 that is plugged in again: the script is still the same one with all its state, only its timer stands still (OnUnload).
    local function wake()
      asleep, quiet, connected = false, 0, false           -- the next heartbeat sends it everything again
      if S.timer then callm(S.timer, "Start", CFG.timerMs) end
      log("the E16 is plugged in again")
    end
    function S.OnLoad(...) if asleep then wake() else begin(...) end end
    function S.OnUnload(...)
      stop(...)
      asleep = true
    end
    function S.HandleMIDICC(ch, num, value)
      if ch == 15 and num == CCBEAT then                   -- it sends these, but the timer stands still: nobody called OnLoad
        quiet, at = n == at and quiet + 1 or 0, n
        if quiet >= 4 then wake() end
      end
      return midi(ch, num, value)
    end
  end
end
