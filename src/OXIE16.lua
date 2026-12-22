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
  miProbe = false,         -- dev probe (per-track VU groundwork, device-green):
  -- flip to true to re-run the one-shot form/sweep/preset discovery; the production TRACK METER block below it is independent of this flag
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
local function pgd(p) return PAGES[p] or {} end  -- the page descriptor ({} = a dark page)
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

-- v1.5.1 VOL A mirror (V142): modular config seed. The free cells of HYBRID.page mirror the
-- Q-Link slots of HYBRID.srcPage at the same encoder position. This block is where the
-- planned .json layout files plug in: which encoder controls what, what is on which page,
-- Q-Link placement and names, and whether/what free slots on a page get filled.
-- HARD RULES (Jonas, 13.12.2026 field findings):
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
  srcPage = 12,   -- PROJECT 2 (v1.5.2/V157: was 11 = PROJECT 1; Jonas prefers the P2 slots on VOL A)
}
local tick, seen, cur, connected, loaded = 0, 0, 13, false, false  -- boots showing VOLUME A (page 13, the picker's bottom-left cell)
local nsweep, nsweepAt = {}, -1000                  -- ROTATION METER: decoded Q-page deltas per encoder
local pv = {}                                            -- MASTER METER: smoothed peak per device pair 0..14 (attack instant, release ~120 ms)
local pc = {}                                            -- MASTER METER: last-sent 7-bit VU per VOL B cell 0..15 (hysteresis)
local lastBlocks = -1                                    -- MASTER METER: stream-liveness (stale blocks = decay only, no attack)
local meterLoaded, meterPairs = false, nil               -- MASTER METER: lazy-loaded meter.so bridge (oxie16_getPairs)
local clipAt = {}                                        -- MASTER METER: tick of the last 0 dBFS clip per device pair (flash arm window)
local lastFb, fbAt = -1, -1000                           -- MASTER METER: last-sent clip bitmap + its tick (change-triggered, 10-tick heal while clipping)
local tpv, tpc, tclip = {}, {}, {}                       -- TRACK METER (v1.7.0): smoothed PRE-fader insert peak / last-sent 7-bit VU / clip-arm tick, per VOL A cell 0..15 (= normalTracks index)
local tmut = {}                                          -- TRACK METER: per-track mute cache (refreshed twice a second on VOL A; the VOL pages carry no per-tick Mute reads)
local spv, spc, smut = {}, {}, {}                         -- TRACK METER (v1.7.0): submix/return insert VU on VOL B cells 0..11: smoothed PRE-fader peak / last-sent 7-bit / mute cache
local tvol, smvol = {}, {}                                -- TRACK METER: fader-position caches 0..1 (tvol 0..15 normalTracks, smvol 0..11 submix/return),
-- refreshed twice a second page-independently (last[] only carries Volume on the VOL pages)
local tcol = {}                                           -- TRACK METER: normal-track colour snapshot (feeds the new-track hint, see the candidate build)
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

local function log(s) if print then pcall(print, "[" .. NAME .. "] " .. s) end end

-- v1.5.0 MODE SYNC: switching the E16 page also switches the MPC's Q-Link
-- mode. The Lua API can neither read nor switch the mode (Sidekick's device
-- finding, ours too), so the command travels as one line in the Sidekick
-- add-in's shared folder: "<seq> qlink mode <n>" appended to
-- /dev/shm/mpc-sidekick/panel-cmd through oxie16bridge.so (tools/, a fork of
-- Sidekick's bridge.c, MIT, credited there). The add-in inside the MPC app
-- reads the file and injects the panel MIDI itself; without it the append
-- fails, we log once and the mode simply stays manual -- the mixer never
-- breaks. Mode numbers are the add-in's overlay tiles (Sidekick
-- API-CONTRACT): 4 Project 1, 5 Track, 12 Project 2, 15 Screen. The
-- "Project" panel note 0x3b CYCLES Project 1 -> Project 2 (QEMU
-- finding), so the add-in anchors its Project switch on the non-cycling
-- Track note first -- our side only states the target.
local QMODE = { [11] = 4, [12] = 12, [15] = 5, [16] = 15 }
local SYNC_DIR = "/dev/shm/mpc-sidekick"   -- the add-in's tmpfs folder (installed with Sidekick)
local syncFn, syncMiss = nil, nil          -- the bridge append fn (loaded lazily), the last failure note
local function sendMode(m)
  if not syncFn then
    local ok, fn = pcall(function()
      return package and package.loadlib and package.loadlib("/data/mpc-addins/oxie16/oxie16bridge.so", "oxie16_cmd")
    end)
    if ok and type(fn) == "function" then syncFn = fn else syncFn = nil end
  end
  if not syncFn then
    if syncMiss ~= "bridge" then syncMiss = "bridge"; log("mode sync: bridge not found (oxie16bridge.so), the mode stays manual") end
    return
  end
  local ok, first = pcall(syncFn, SYNC_DIR, "qlink mode " .. m)
  log(string.format("V143 diag: sendMode qlink mode %s (page %d, tick %d, bridge ok=%s)", tostring(m), cur, tick, tostring(ok and first ~= nil)))
  if ok and first ~= nil then
    if syncMiss ~= nil then log("mode sync: available again"); syncMiss = nil end
  elseif syncMiss ~= "cmd" then
    syncMiss = "cmd"
    log("mode sync: panel-cmd append failed (Sidekick add-in installed?), the mode stays manual")
  end
end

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
  if (#SUBS + #RETS) > 0 or bTries >= 120 then bDone = true end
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
-- the track object behind E16 channel k (0-based) on the CURRENT page
local function slot(k)
  local d = pgd(cur)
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
  "qen2", "qen2p", "qen2t", "qen2o", "qen2x", "qcolv", "qasg", "qlastp" }) do Q[f] = {} end
local hyb = {}               -- v1.5.1: per channel 0..15, true = this VOL A cell mirrors its srcPage (PROJECT 2 since V157) Q-Link slot (VOL A only, cleared on page leave)
local rawTapId = -1           -- V144 diag: encoder id of the last raw-tap CC 94 (paired with CC 95)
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
  local toks, raws = {}, {}
  for i = 0, 15 do
    local q = ql(i)
    local nm = getv(q and q.TargetName)
    if nm == nil or nm == "" then nm = select(2, callm(q, "GetTargetName")) end
    nm = qnrm(nm)                                 -- track scope off: "Audio 004 (Model)" -> "Model"
    raws[i] = tostring(nm or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- assigned iff either name source answers OR a value text exists (the
    -- empty-API-name case, see sendFullName's diagnostic): an unassigned
    -- Q-Link is fully ignored, no turns and no pushes. nil
    -- (before the first read) behaves as assigned, no page-entry races
    Q.qasg[i] = raws[i] ~= "" or (Q.qtxt[i] or ""):match("%S") ~= nil
    toks[i] = qtokens(nm)
  end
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
    Q.qkey[i] = key
  end
  -- one colour per group, POSITIONAL: the groups take the palette STRICTLY
  -- in first-appearance order from slot 2: group 1 LIGHT BLUE, 2 yellow,
  -- 3 red, 4 light green, then anything (6..12, wrap to 1 past 12).
  -- Tradeoff: the same family can show a different colour on a different
  -- page. Unassigned slots keep the plain QPAL[1] fallback.
  local kmap, nextslot = {}, 2
  for i = 0, 15 do
    local k = Q.qkey[i]
    if k and kmap[k] == nil then
      kmap[k] = nextslot
      nextslot = nextslot % #QPAL + 1
    end
    Q.qcolv[i] = QPAL[kmap[Q.qkey[i]] or 1]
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
    local l = qlabel(pfx and cutPrefix(qraw[i], pfx) or qraw[i])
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
        Q.qp[i] = boolpos(Q.qtxt[i], qposition(i))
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

-- RECORDER TEST (v1.7.1): VOL B, encoder press on an OUTPUT cell (12..15 = Out 1/2 .. 7/8,
-- device pairs 0..3) starts/stops oxie16_rec on that pair (24-bit WAV, see meter.so).
-- All state lives in S.rec (no new top-level locals: this file is close to Lua's 200-local limit).
S.rec = S.rec or { active = false, cell = nil, pair = nil, fn = nil, miss = false }
function S.recLabel(i)                               -- the cell's label while it records (VOL B only)
  local r = S.rec
  if r.active and r.cell == i and cur == 14 then return "REC " end
  return nil
end

local function sendState()                           -- the current page, as CC value/name/colour/text
  if isQ(cur) then sendQState() return end
  if emptyPage(cur) then return end   -- a placeholder or free page: nothing to show
  local isVol = pgd(cur).prop == "Volume"  -- v1.4.5: a muted channel prints "MUTE", not its name
  for i = 0, 15 do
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
    if on then ok = callm(q, "AddInfiniteCCToQLink", ch, CCLO, ch)  -- one space: channel ch = Q-Link ch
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
local modeIsSrc = false                      -- bookkeeping: the MPC mode is QMODE[HYBRID.srcPage] (boot = Screen, so false)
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
    modeIsSrc = false
    log("V159: project (re)loaded (" .. s .. ") -- VOL A demand re-armed")
  end
  projSig = s
end

local function bindHybCh(i, on)              -- the hybrid cell's native turn path, one channel only
  local q = qlinkMappings()
  if not q then return false end
  if on then return callm(q, "AddInfiniteCCToQLink", i, CCLO, i) end
  return callm(q, "RemoveInfiniteCCToQLink", i, CCLO)
end
local function hybOff(i)
  if not hyb[i] then return end
  hyb[i] = nil
  cc(i, CCHYB, 0)
  bindHybCh(i, false)
  if lastTurn == i then lastTurn = nil end
end
local function updateHyb()                     -- VOL A only, twice a second
  if cur ~= HYBRID.page then return end
  if not projReady then return end             -- V159: never demand or mirror into a booting UI
  local free = {}
  local anyFree = false
  for i = 0, 15 do
    local r = getv(prop(i, "Name"))
    if r == nil or r == "" then free[i] = true; anyFree = true end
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
    modeIsSrc = true
    if CFG.hybSkipRedundantMode and hybPrevPage == HYBRID.srcPage then
      -- V160: page 12's entry handler ALWAYS sends its mode (HARD RULE), so
      -- entering VOL A straight from it means mode 12 is guaranteed active --
      -- no redundant re-switch onto the page we are already on. Unlike the
      -- old modeIsSrc bookkeeping this is safe: it tracks only the IMMEDIATE
      -- transition and is cleared on boot/project reload.
      log("VOL A mirror: already in qlink mode " .. tostring(QMODE[HYBRID.srcPage]) .. " (entered from page " .. tostring(HYBRID.srcPage) .. "), demand skipped")
      hybModeSet = true
    else
      sendMode(QMODE[HYBRID.srcPage])
      hybModeSet = true
      log("VOL A mirror: mode demand sent (page-entry context, qlink mode " .. tostring(QMODE[HYBRID.srcPage]) .. ")")
    end
  end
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
  bindNative(isQ(cur))                            -- the native binding follows the page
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
function S.recToggle(k)                              -- encoder press on VOL B output cell k (12..15)
  local R = S.rec
  if popupOpen() then return end
  local pr = METERPAIR[k + 1]
  if not pr then return end
  local s = S.recCall(0, 0, 0)
  if not s then return end
  if s[1] ~= 0 then
    if s[1] == 1 and (R.pair == nil or R.pair == pr) then
      log(string.format("recorder: STOP requested (pair %d)", pr))
      S.recCall(2, 0, 0)
    else
      log("recorder: busy (state " .. tostring(s[1]) .. ") -- press the recording output to stop it")
    end
    return
  end
  local r = S.recCall(1, pr, -1)
  if not r then return end
  if r[1] == 1 then
    R.active, R.cell, R.pair = true, k, pr
    log(string.format("recorder: STARTED output %d (pair %d = device channels %d/%d)", k - 11, pr, pr * 2, pr * 2 + 1))
    sendName(k, "REC ")
  else
    log(string.format("recorder: start FAILED, err=%s (%s)", tostring(r[5]), tostring(R.errs[r[5]] or "?")))
  end
end
function S.recPoll()                                 -- twice a second: notice the end of a recording, restore the label
  local R = S.rec
  if not R.active then return end
  local r = S.recCall(0, 0, 0)
  if not r then return end
  if r[1] == 0 then
    local k = R.cell
    R.active, R.cell, R.pair = false, nil, nil
    log(string.format("recorder: FINISHED %d s, %d KiB, %d dropped frames, err=%d%s", r[2], r[3], r[4], r[5],
      r[5] ~= 0 and (" (" .. tostring(R.errs[r[5]] or "?") .. ")") or ""))
    if connected and cur == 14 and k then sendName(k, mutd[k] and "MUTE" or names[k] or "    ") end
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
          local newPage = page ~= cur
          local oldPage = cur
          cur = page
          if newPage then
            hybPrevPage = oldPage               -- V160: where we came from (page 12 guarantees mode 12 for VOL A)
            log(string.format("V143 diag: page entry %d (was %d)%s", page, oldPage, QMODE[page] and (" mode demand " .. QMODE[page]) or " no mode demand"))
            if page ~= HYBRID.page then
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
            if QMODE[page] then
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
              modeIsSrc = (page == HYBRID.srcPage)
            end
          end
        end
        return
      elseif ccnum == CCBEAT then
        if value ~= 1 then   -- V150 diag: raw encoder tap from the scene (value = 64 + d, d clamped to +-62; the heartbeat itself sends 1) -- raw e.increment, before any accumulation/chunking
          log(string.format("V150 diag: raw encoder event increment=%+d (page %d, tick %d)", value - 64, cur, tick))
        end
        if not connected then
          connected = true
          -- v1.5.1: a rebooted E16 lost its hybrid flags -- drop ours too, so
          -- updateHyb re-flags (and re-paints) the mirror cells; the native
          -- bindings survive (the page never left VOL A on this side)
          if cur == HYBRID.page then for i = 0, 15 do hyb[i] = nil end end
          refresh()
          log("E16 connected, page " .. cur)
        end
        return
      elseif ccnum == 94 then
        rawTapId = value                                   -- V150 diag: raw encoder-id tap (paired with CC 95)
        log(string.format("V150 diag: raw tap CC94 enc=%d (page %d, tick %d)", rawTapId + 1, cur, tick))   -- unconditional: proves CC 94 arrives at all
      elseif ccnum == 95 then
        -- V150 diag: the E16 scene's RAW e.increment for the turned encoder, before any
        -- accumulation/chunking -- this is where a sign alternation would be born
        local dd = value < 64 and value or value > 64 and value - 128 or 0
        log(string.format("V150 diag: raw encoder event enc=%d increment=%+d (page %d, tick %d)", rawTapId + 1, dd, cur, tick))   -- unconditional
      elseif ccnum == 97 then
        rawTapId = value                                   -- V150 diag: raw encoder-id tap (paired with CC 98; CC 97/98 = the flash CCs, proven to pass on ch 15)
        log(string.format("V150 diag: raw tap CC97 enc=%d (page %d, tick %d)", rawTapId + 1, cur, tick))   -- unconditional: proves CC 97 arrives at all
      elseif ccnum == 98 then
        -- V150 diag: the E16 scene's RAW e.increment for the turned encoder, before any accumulation/chunking
        local dd = value < 64 and value or value > 64 and value - 128 or 0
        log(string.format("V150 diag: raw encoder event enc=%d increment=%+d (page %d, tick %d)", rawTapId + 1, dd, cur, tick))   -- unconditional
      elseif ccnum == 96 then
        -- V150 diag: scene version marker, UNCONDITIONAL log -- value 50 proves the V150 scene is executing on the E16 (45 = V145..V148, 48 = V150)
        log(string.format("V150 diag: SCENE VERSION MARKER value=%d (page %d, tick %d)", value, cur, tick))
      elseif ccnum == CCPRESS then
        -- v1.5.1: a hybrid cell presses like a Q cell (applyMute dies by itself:
        -- a free cell has no track behind it)
        if isQ(cur) or (cur == HYBRID.page and hyb[value]) then applyToggle(value) end
        local d = pgd(cur)              -- v1.4.5/8: the press acts on the value pages too
        if d.prop == "Pan" then applyCenter(value)
        elseif d.prop == "Volume" then
          if d.master and value == 11 then S.stemToggle()
          elseif d.master and value >= 12 and METERPAIR[value + 1] then S.recToggle(value)
          else applyMute(value) end
        elseif d.prop and d.prop:sub(1, 4) == "Send" then applySendToggle(value) end
        return
      end
    end
    if not connected then return end
    if ccnum == 9 and ch < 15 then
      -- V150 diag: raw e.increment tap sent by the scene on the encoder's OWN channel (CC 9) -- same channel the turn chunks (CC 10/11) use, and that path is proven to arrive
      local dd = value < 64 and value or value > 64 and value - 128 or 0
      log(string.format("V150 diag: raw encoder event enc=%d increment=%+d (page %d, tick %d)", ch + 1, dd, cur, tick))
      return
    end
    if (isQ(cur) or (cur == HYBRID.page and hyb[ch])) and (ccnum == CCHI or ccnum == CCLO) then
      -- a bound Q-page turn: the MPC engine already applied it natively, the
      -- software path is gone (v1.1.1) -- only the meter and the ring-follow
      -- freshness marker consume it
      if ccnum == CCLO then
        local d = value < 64 and value or value > 64 and value - 128 or 0
        if CFG.debug then                        -- ROTATION METER: sum the decoded deltas per encoder
          nsweep[ch] = (nsweep[ch] or 0) + d
          nsweepAt = tick
        end
        if d ~= 0 then Q.qevAt[ch] = tick end     -- pollQ: the ring follows without the agreement gate
        if d ~= 0 then lastTurn = ch end          -- the title shows this Q-Link's name + value
        if d ~= 0 and CFG.debug then log(string.format("V143 diag: turn enc %d d=%+d page=%d tick=%d (native-bound, not applied in software)", ch + 1, d, cur, tick)) end
      end
      return
    end
    if ccnum == CCHI then
      vhi[ch] = value
    elseif ccnum == CCLO then
      local x = ((vhi[ch] or 0) << 7) | value
      applySet(ch, x)
    end
  end)
  if not ok then log("ERROR: HandleMIDICC failed: " .. tostring(err)) end
end

-- STEM RECORDER (insert side): control from OXIE16.lua. Paste before "function S.HandleTimer()".
-- fmt: 0 = float32 WAV (no clipping above 0 dBFS, recommended for pre-fader stems), 1 = 24-bit WAV, 2 = 24-bit FLAC
S.stem = S.stem or { active = false, fmt = 0, fn = nil }
S.stem.errs = { [1] = "no mapped meter instance", [2] = "cannot write to the target folder", [3] = "out of memory",
  [4] = "thread start failed", [5] = "write error (disk full?)", [6] = "busy (still finalising)", [7] = "bad format" }
function S.stemCall(cmd, mask, fmt)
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
function S.stemToggle()
  local R = S.stem
  if popupOpen() then return end
  local s = S.stemCall(0, 0, 0)
  if not s then return end
  if s[1] == 0 then
    if S.tmi and S.tmi.w then log("stems: the auto-sync sweep is running, try again in a moment") return end
    local r = S.stemCall(1, 0, R.fmt)
    if not r then return end
    if r[1] == 1 or r[1] == 2 then
      R.active = true
      log(string.format("stems: STARTED (%s), all mapped instances begin in the same host cycle",
        R.fmt == 0 and "float32 WAV" or (R.fmt == 1 and "24-bit WAV" or "24-bit FLAC")))
    else
      log(string.format("stems: start FAILED err=%s (%s)", tostring(r[6]), tostring(R.errs[r[6]] or "?")))
    end
  elseif s[1] == 1 or s[1] == 2 then
    log("stems: STOP requested")
    S.stemCall(2, 0, 0)
  else
    log("stems: busy (finalising), state " .. tostring(s[1]))
  end
end
function S.stemPoll()                                 -- twice a second: report progress, notice the end
  local R = S.stem
  if not R.active then return end
  local r = S.stemCall(0, 0, 0)
  if not r then return end
  if r[1] == 0 then
    R.active = false
    log(string.format("stems: FINISHED %d s, %d KiB, %d silence frames inserted (host skips/dropped blocks), err=%d%s",
      r[3], r[4], r[5], r[6], r[6] ~= 0 and (" (" .. tostring(R.errs[r[6]] or "?") .. ")") or ""))
  elseif tick % 250 == 7 then
    log(string.format("stems: running, %d tracks, %d s, %d KiB, %d silence frames", r[2], r[3], r[4], r[5]))
  end
end

-- Dumps what the host said to the meter instances: tick 400 (the project load, captured since the library
-- was loaded), then every 30 s (tick 1500, 3000, ...): the capture is cleared after each dump, so do ONE
-- thing per 30 s window and write down the order (add a track with the meter, delete a track, move a
-- track up/down, duplicate a track, save+reload). Files: /data/tmp/oxie16-vst-1.csv, -2.csv, ...
function S.vstDiagTick()
  if not (tick == 400 or (tick > 400 and tick % 1500 == 0 and tick <= 9000)) then return end
  local paths = {
    "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
    "/media/sda1/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
  }
  for _, pth in ipairs(paths) do
    local ok, f = pcall(package.loadlib, pth, "oxie16_meter_vst")
    if ok and type(f) == "function" then
            local r = { f(2, 0, 0, 0, 0) }                    -- host traffic since the last dump
      pcall(f, 3, 0, 0, 0, 0)                            -- snapshot of the host object behind resvd1/resvd2 of every instance
      log("vstdiag: dump " .. tostring(r[2]) .. " (+ hostobj) written at tick " .. tick)
      return
    end
  end
  log("vstdiag: oxie16_meter_vst not found")
end

function S.HandleTimer()
  tick = tick + 1
  if not bDone and tick % 250 == 0 then pcall(resolveB) end   -- bank B retry driver: the VOL B names need bank B even without meter instances (cold-start race, see resolveB)
  if tick % 250 == 0 then pcall(projectTick) end
  if tick % 25 == 7 then pcall(S.recPoll); pcall(S.stemPoll) end                  -- recorder test: end-of-recording watcher               -- V159: project-ready gate + reload detection (re-arms the VOL A demand on a project switch)
  pcall(S.vstDiagTick)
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
      elseif ok then
        log("meter: getPairs export missing: " .. tostring(f))
      else
            log(string.format("recorder: start FAILED raw=%s,%s,%s,%s,%s (before: state %s)",
      tostring(r[1]), tostring(r[2]), tostring(r[3]), tostring(r[4]), tostring(r[5]), tostring(s[1])))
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
          -- VU sends skip the 25-tick resync bursts (32 value CCs + names):
          -- the E16's midi-in drops burst tails, VU can wait one tick
          if CFG.meterVU and connected and cur == 14 and tick % 25 ~= 0 then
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
              if k <= 11 and spv[k] ~= nil and tick - (tclip[k + 16] or -1000) < 25 then fb = fb | (1 << k) end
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
    -- METERINSERT PROBE (CFG.miProbe, dev): groundwork for per-track VU via the
    -- "OXIE16 Meter" VST2 insert (tools/meterinsert in the repo). Reads the
    -- plugin's shared registry via package.loadlib on the plugin .so (the same
    -- in-place bridge contract as meter.so), then ONE-SHOT answers the open
    -- device questions in a single deploy:
    --   * loadlib on the plugin path + the magic contract,
    --   * 2 instances -> 2 registry ids (the host dlopens the .so once,
    --     all instances share the globals),
    --   * call-form discovery: the flat mpc.tracks functions take the track
    --     NAME, not an index (open-mpc COMMUNITY C13; the bindings throw the
    --     offending argument: SetInsertEnabled(0,false) -> error(false)),
    --     SetCurrentTrack takes the global index (C7). The forms phase tries
    --     name/index/obj forms and keeps only those a Get round-trip or
    --     currentTrack.Index verifies,
    --   * the per-track sweep: FROZEN (process() stops) or SILENCED (blocks
    --     tick but the signal stops) maps registry id -> track; insert bypass
    --     via SetInsertEnabled(name,...) if a form validates, else a
    --     SetMute fallback (peak-based: it holds for audio, 30 s cap),
    --   * oxie16_meter_assign round-trip,
    --   * the preset-name scan fallback (SetCurrentTrack + GetPluginPresetName;
    --     visibly flickers the track selection, hence probe-only),
    --   * and independently of all Lua APIs: a "Meter N" preset selected on
    --     the instance in track N makes the plugin write its registry slot
    --     itself (see tools/meterinsert -- the manual fallback marker).
    -- A wrong magic (e.g. the arm32 build on a 32-bit MPC) leaves the slots
    -- untouched and shows up as "read bad" -- the registry is then simply
    -- unavailable. Keep the sequence PLAYING during the sweep: an idle or
    -- stopped track's inserts stop processing and look frozen either way,
    -- so it cannot be mapped. The VOL A production integration follows
    -- once this probe is green.
    if CFG.miProbe then
      local M = S.mi or { reg = {}, phase = "load", swT = 0 }
      S.mi = M
      if not M.read and tick % 25 == 0 then
        M.pi = (M.pi or 0) + 1
        local paths = {
          "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
          "/media/sda1/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
          "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm32.so",
        }
        local pth = paths[M.pi]
        if pth then
          local ok, f = pcall(package.loadlib, pth, "oxie16_meter_read")
          if ok and type(f) == "function" then
            M.read = f
            local okA, fa = pcall(package.loadlib, pth, "oxie16_meter_assign")
            M.assign = (okA and type(fa) == "function") and fa or nil
            log("mi probe: loaded " .. pth .. (M.assign and " (+assign)" or " (NO assign export)"))
          else
            log("mi probe: " .. pth .. " -> " .. tostring(f))
          end
        elseif not M.gaveUp then
          M.gaveUp = true
          log("mi probe: no candidate path worked -- copy 'JoeKays - VST - OXIE16 Meter' into a drive's 'VST2 Plugins' folder and check the real device path")
        end
      end
      local function miread()
        -- 82 int slots (2 + 16*5): magic, count, then per instance
        -- id, blocks, peak x1e6 (max since last read), slot, reserved
        local ok, p = pcall(function() return {
          M.read(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        } end)
        if not ok or type(p) ~= "table" then return nil, tostring(p) end
        if p[1] == 0x4F584D31 then return p end
        -- p1=nil means NO results came back (return-count bug); p1=0 means
        -- the C frame validation refused and the args came back verbatim
        return nil, ("p1=" .. tostring(p[1]) .. " p2=" .. tostring(p[2]) .. " p3=" .. tostring(p[3]))
      end
      local function mistatus(p)
        local n = p[2] or 0
        local parts = {}
        for i = 0, 15 do
          local id = p[3 + i * 5]
          if type(id) == "number" and id > 0 then
            local blocks = p[4 + i * 5] or 0
            local d = blocks - (M.reg[id] or blocks)
            M.reg[id] = blocks
            parts[#parts + 1] = string.format("id%d b%d(d%d) pk%.2f s%d", id, blocks, d, (p[5 + i * 5] or 0) / 1e6, p[6 + i * 5] or -1)
          end
        end
        return n, table.concat(parts, " | ")
      end
      if M.read and M.phase == "load" then
        M.phase = "watch"
        log("mi probe: watching the registry; insert OXIE16 Meter on 1-2 tracks and play audio (sweep starts 15 s after the first instance appears)")
      end
      if (M.phase == "watch" or M.phase == "done") and tick % 25 == 0 then
        local p, why = miread()
        if p then
          local n, line = mistatus(p)
          for i = 0, 15 do
            local q = p[5 + i * 5] or 0
            if q > 50000 then M.sigAt = tick end   -- signal seen (feeds the mute-sweep gate)
          end
          if tick % 125 == 0 then log("mi probe: n=" .. n .. " " .. line) end
          if M.phase == "watch" then
            if n > 0 and not M.seenAt then
              M.seenAt = tick
              log("mi probe: first instance seen -- sweep in 15 s, KEEP AUDIO RUNNING on the metered track(s)")
            end
            if M.seenAt and tick - M.seenAt >= 750 then
              M.phase = "forms"
              log("mi probe: call-form discovery next (Help, Get/SetInsertEnabled variants, SetCurrentTrack variants)")
            end
          end
        elseif tick % 125 == 0 then
          log("mi probe: read bad: " .. tostring(why))
        end
      elseif M.phase == "forms" then
        -- One-tick call-form discovery, v4. open-mpc/COMMUNITY C13 is the
        -- key: the flat mpc.tracks Get*/Set* functions take the track NAME,
        -- not an index -- a binding handed a wrong argument THROWS that
        -- argument (our device-proven error(false)/error(0) were the name
        -- slots receiving a number/boolean). SetCurrentTrack takes the
        -- GLOBAL index and returns nothing (C7). Name forms first, index
        -- forms as long shots; a Set form counts only when a Get reads the
        -- flipped state back. Everything lands as "forms:" lines.
        M.phase = "sweep"
        local TT = (type(mpc) == "table" and type(mpc.tracks) == "table") and mpc.tracks or {}
        local function tl(desc, f)
          local ok, r1, r2, r3 = pcall(f)
          log("mi probe: forms: " .. desc .. " -> ok=" .. tostring(ok)
            .. " r1=" .. tostring(r1) .. "/" .. type(r1)
            .. " r2=" .. tostring(r2) .. "/" .. type(r2)
            .. " r3=" .. tostring(r3) .. "/" .. type(r3))
          return ok, r1, r2, r3
        end
        local function trkName(i)
          -- the Name property is a PROPERTY OBJECT (the string lives at
          -- .value, open-mpc C13 "currentTrack.Name.value"); plain .Name
          -- reads nil-ish on device. GetName() is the method fallback.
          local ok, r = pcall(function()
            return TT.normalTracks and TT.normalTracks[i] and TT.normalTracks[i].Name and TT.normalTracks[i].Name.value
          end)
          if ok and type(r) == "string" then return r end
          local t = TT.normalTracks and TT.normalTracks[i]
          if type(t) == "table" then
            local okg, g = callm(t, "GetName")
            if okg and type(g) == "string" then return g end
          end
          return nil
        end
        local function setTrkName(i, n)
          local t = TT.normalTracks and TT.normalTracks[i]
          if type(t) ~= "table" then return false end
          local ok = callm(t, "SetName", n)
          if not ok then pcall(function() TT.normalTracks[i].Name = n end) end
          return ok
        end
        M.trkName, M.setTrkName = trkName, setTrkName
        local function curIdx()
          local ok, r = pcall(function() return TT.currentTrack and TT.currentTrack.Index end)
          if ok and type(r) == "number" then return r end
          return nil
        end
        tl("GetCurrentTrackName()", function() return TT.GetCurrentTrackName() end)
        -- SetName round-trip on track 0 (the name forms need addressable
        -- tracks; a fully unnamed project gets a temporary name here)
        local n0old = trkName(0) or ""
        tl("SetName(0,\"OX16F\")", function() return setTrkName(0, "OX16F") end)
        tl("track0 Name after SetName", function() return trkName(0) end)
        local nm0, nm0i = trkName(0), 0
        if not nm0 or #nm0 == 0 then
          for i = 0, 15 do
            local n = trkName(i)
            if n and #n > 0 then nm0, nm0i = n, i break end
          end
        end
        if not nm0 or #nm0 == 0 then
          setTrkName(1, "OX16 t2")                  -- last resort: name track 2
          nm0, nm0i = trkName(1), 1
        end
        log("mi probe: forms: name source track " .. (nm0i + 1) .. " = " .. tostring(nm0))
        local nl = {}
        for i = 0, 15 do nl[#nl + 1] = trkName(i) or "?" end
        log("mi probe: forms: names: " .. table.concat(nl, " | "))
        M.TT = TT

        -- SetInsertEnabled ladder, name forms first (C13): nm2 (name,en),
        -- nm3 (name,slot,en), then the index long shots. A form is kept
        -- ONLY if the Get side reads false then true back.
        local function insForm(kind, ti, nm, slot)
          local function sf(t, en)
            if kind == "nm2" then return TT.SetInsertEnabled((trkName(t) or ""), en) end
            if kind == "nm3" then return TT.SetInsertEnabled((trkName(t) or ""), slot, en) end
            if kind == "idx3" then return TT.SetInsertEnabled(t, slot, en) end
            return TT.SetInsertEnabled(t, en)
          end
          local function gf()
            if kind == "nm2" then return TT.GetInsertEnabled(nm) end
            if kind == "nm3" then return TT.GetInsertEnabled(nm, slot) end
            if kind == "idx3" then return TT.GetInsertEnabled(ti, slot) end
            return TT.GetInsertEnabled(ti)
          end
          local okD, dErr = pcall(function() return sf(ti, false) end)
          local okG1, g1 = pcall(gf)
          local okE, eErr = pcall(function() return sf(ti, true) end)
          local okG2, g2 = pcall(gf)
          local kd = (kind == "nm3" or kind == "idx3") and (kind .. "(" .. slot .. ")") or kind
          log("mi probe: forms: ins " .. kd
            .. " setOff=" .. tostring(okD)
            .. (okD and "" or (" err=" .. tostring(dErr) .. "/" .. type(dErr)))
            .. " get=" .. (okG1 and tostring(g1) or "ERR")
            .. " setOn=" .. tostring(okE)
            .. (okE and "" or (" err=" .. tostring(eErr) .. "/" .. type(eErr)))
            .. " get=" .. (okG2 and tostring(g2) or "ERR"))
          if okD and okE and okG1 and okG2 and g1 == false and g2 == true then
            M.setInsKind = kind
            if kind == "nm2" or kind == "idx2" then
              M.setIns = sf                    -- whole-chain toggle, any slot covered
            else
              -- per-slot form: the meter can sit in ANY of the 4 insert
              -- slots, so the sweep toggles all four per window (each
              -- pcall-guarded; only the validated slot is guaranteed real)
              M.setIns = function(t, en)
                for s = 0, 3 do
                  if kind == "nm3" then
                    pcall(TT.SetInsertEnabled, (trkName(t) or ""), s, en)
                  else
                    pcall(TT.SetInsertEnabled, t, s, en)
                  end
                end
              end
            end
            return true
          end
          return false
        end
        local insOK = (nm0 and #nm0 > 0) and insForm("nm2", nm0i, nm0)
        if not insOK and nm0 and #nm0 > 0 then insOK = insForm("nm3", nm0i, nm0, 0) end
        if not insOK and nm0 and #nm0 > 0 then insOK = insForm("nm3", nm0i, nm0, 1) end
        if not insOK then insOK = insForm("idx3", 0, nil, 0) end
        if not insOK then insOK = insForm("idx3", 0, nil, 1) end
        if not insOK then insOK = insForm("idx2", 0, nil) end
        if not insOK then
          -- every form failed: at least undo whatever a garbage-args call
          -- may have switched off on track 0 (both arities, best effort)
          pcall(function() return TT.SetInsertEnabled(0, 0, true) end)
          pcall(function() return TT.SetInsertEnabled(0, true) end)
        end
        -- SetCurrentTrack: the C7 global-index form threw tostring(arg) on
        -- device, so like every flat tracks function it may want the NAME
        -- here after all. Name form first, num (C7) and obj as fallbacks;
        -- GetCurrentTrackName() is the validator (device-proven, the
        -- currentTrack.Index property read nil)
        local i0 = curIdx()
        M.homeIdx = i0
        local function curName()
          local ok, r = pcall(function() return TT.GetCurrentTrackName() end)
          if ok and type(r) == "string" then return r end
          return nil
        end
        local c0 = curName()
        M.homeName = c0
        log("mi probe: forms: currentTrack.Index=" .. tostring(i0) .. " Name=" .. tostring(c0))
        if M.homeName and TT.SetCurrentTrack then
          pcall(function() return TT.SetCurrentTrack(M.homeName) end)
        end
        -- the preset reader for the scan (bound-method vs self form)
        local ct = TT.currentTrack
        if type(ct) == "table" and type(ct.GetPluginPresetName) == "function" then
          local okP, rP = tl("ct.GetPluginPresetName()", function() return TT.currentTrack.GetPluginPresetName() end)
          if okP and type(rP) == "string" then
            M.preset = function()
              local o, r = pcall(TT.currentTrack.GetPluginPresetName)
              return o and r or ("ERR " .. tostring(r))
            end
          else
            local okP2, rP2 = tl("ct.GetPluginPresetName(ct)", function() return TT.currentTrack.GetPluginPresetName(TT.currentTrack) end)
            if okP2 and type(rP2) == "string" then
              M.preset = function()
                local o, r = pcall(TT.currentTrack.GetPluginPresetName, TT.currentTrack)
                return o and r or ("ERR " .. tostring(r))
              end
            end
          end
        end
        tl("currentTrack.Next()", function() return TT.currentTrack and TT.currentTrack.Next() end)
        if M.homeName and TT.SetCurrentTrack then
          pcall(function() return TT.SetCurrentTrack(M.homeName) end)
        end
        -- undo the forms-phase renames (the sweep re-names per track as needed)
        if trkName(0) ~= n0old then setTrkName(0, n0old) end
        if nm0i == 1 and trkName(1) == "OX16 t2" then setTrkName(1, "") end
        log("mi probe: forms done: setIns=" .. (M.setIns and (M.setInsKind or "?") or "NO")
          .. " setCur=" .. (M.setCur and "yes" or "NO")
          .. " preset=" .. (M.preset and "yes" or "NO"))
      elseif M.phase == "sweep" then
        if not M.sweepMode then
          M.sweepMode = M.setIns and "insert" or "mute"
          log("mi probe: SWEEP start (16 tracks, ~0.5 s each) via "
            .. (M.sweepMode == "insert" and "insert bypass (FROZEN = process() stops or trickles: d<=20 vs ~190/500 ms healthy; " ..
            "SILENCED = blocks tick but the signal stops; keep the sequence PLAYING, an idle track freezes either way)"
              or "SetMute FALLBACK (no SetInsertEnabled form worked) -- PLAY AUDIO on the metered tracks, verdicts are peak-based"))
        end
        if M.sweepMode == "mute" and not M.sigAt then
          -- peak-based verdicts need signal: hold the sweep until some
          -- instance peaks (the watch phase feeds M.sigAt too), 30 s cap
          if not M.sigWait then
            M.sigWait = tick + 1500
            log("mi probe: SetMute sweep holds for audio -- PLAY something on the metered tracks (up to 30 s)")
          end
          if tick % 25 == 0 then
            local p = miread()
            if p then
              for i = 0, 15 do
                if (p[5 + i * 5] or 0) > 50000 then M.sigAt = tick end
              end
            end
          end
          if tick >= (M.sigWait or 0) then
            M.sigAt = tick
            log("mi probe: no audio for 30 s -- sweep runs anyway, verdicts may all stay 'ticking'")
          end
        elseif M.swWait == nil then
          -- "before" snapshot, then take the track out of the chain
          local p = miread()
          M.swBefore = {}
          if p then
            for i = 0, 15 do
              local id = p[3 + i * 5]
              if type(id) == "number" and id > 0 then
                M.swBefore[id] = { b = p[4 + i * 5] or 0, pk = (p[5 + i * 5] or 0) / 1e6 }
              end
            end
          end
          local ok = false
          if M.sweepMode == "insert" then
            M.swTempName = false
            if (M.setInsKind == "nm2" or M.setInsKind == "nm3")
              and #((M.trkName and M.trkName(M.swT)) or "") == 0 then
              M.swTempName = true                 -- name-based API: give this
              if M.setTrkName then M.setTrkName(M.swT, "OX16 t" .. (M.swT + 1)) end
            end
            local okX, errX = pcall(M.setIns, M.swT, false)
            ok = okX
            if not okX then log("mi probe: setIns(" .. M.swT .. ",false) failed: " .. tostring(errX)) end
          else
            local tobj
            pcall(function() tobj = mpc.tracks.normalTracks and mpc.tracks.normalTracks[M.swT] end)
            M.swMute = nil
            if type(tobj) == "table" then
              local okM, m0 = callm(tobj, "GetMute")
              if okM then M.swMute = m0 end
              ok = callm(tobj, "SetMute", true)
            end
            if not ok then log("mi probe: SetMute(" .. M.swT .. ") failed") end
          end
          if ok then
            M.swWait = 25                 -- 500 ms measurement window
          else
            if M.swTempName and M.setTrkName then M.setTrkName(M.swT, "") end
            M.swT = M.swT + 1
            if M.swT > 15 then M.phase = "scan" end
          end
        elseif M.swWait > 0 then
          M.swWait = M.swWait - 1
          if M.swWait == 0 then
            M.swWait = nil
            local p = miread()
            local parts = {}
            if p then
              for i = 0, 15 do
                local id = p[3 + i * 5]
                if type(id) == "number" and id > 0 then
                  local b = p[4 + i * 5] or 0
                  local pk = (p[5 + i * 5] or 0) / 1e6
                  local bf = M.swBefore[id]
                  local d = bf and (b - bf.b) or -1
                  local verdict
                  if bf and d <= 20 then
                    -- d0 = full stop; small d = the host trickles the
                    -- bypassed chain (device: d4 per 500 ms vs ~190
                    -- healthy). An idle/stopped sequence looks the same,
                    -- hence the "keep PLAYING" rule and the other ids as
                    -- the baseline in the same log line.
                    verdict = "FROZEN(d" .. d .. ")"
                  elseif bf and bf.pk > 0.05 and pk <= 0.01 then
                    verdict = "SILENCED"                  -- still processing, but no signal reaches it
                  else
                    verdict = "ticking"
                  end
                  if verdict ~= "ticking" and M.assign then
                    -- 3 args required: the bridge validates top-func ==
                    -- 16*(3+1) and refuses (nil,nil,nil, the 12.12. d5 run)
                    -- with fewer arg slots than result slots.
                    local _, s1, s2, s3 = pcall(M.assign, id, M.swT, 0)
                    parts[#parts + 1] = string.format("id%d %s b=%d pk%.2f assign(%d)->%s,%s,%s",
                      id, verdict, b, pk, M.swT, tostring(s1), tostring(s2), tostring(s3))
                  else
                    parts[#parts + 1] = string.format("id%d %s d%d pk%.2f", id, verdict, d, pk)
                  end
                end
              end
            end
            log("mi probe: track " .. (M.swT + 1) .. ": " .. (#parts > 0 and table.concat(parts, " | ") or "no instance"))
            if M.sweepMode == "insert" then
              pcall(M.setIns, M.swT, true)
              if M.swTempName and M.setTrkName then M.setTrkName(M.swT, "") end
            else
              pcall(function()
                local tobj = mpc.tracks.normalTracks and mpc.tracks.normalTracks[M.swT]
                if type(tobj) == "table" then callm(tobj, "SetMute", M.swMute == true) end
              end)
            end
            M.swT = M.swT + 1
            if M.swT > 15 then
              M.phase = "scan"
              log("mi probe: sweep done; preset scan next" .. (M.setCur and "" or " (SKIPPED: no working SetCurrentTrack form)"))
            end
          end
        end
      elseif M.phase == "scan" then
        M.phase = "done"
        if not M.setCur or not M.preset then
          log("mi probe: preset scan skipped (" .. (M.setCur and "no preset reader" or "no working SetCurrentTrack form") .. ")")
        else
          for i = 0, 15 do
            local tn = (M.trkName and M.trkName(i)) or ""
            local tempN = #tn == 0
            if tempN and M.setTrkName then M.setTrkName(i, "OX16 t" .. (i + 1)) end
            local okS = pcall(M.setCur, i)
            local pn = okS and M.preset() or "SWITCH ERR"
            if tempN and M.setTrkName then M.setTrkName(i, "") end
            log(string.format("mi probe: track %d [%s] preset=%q", i + 1, tn ~= "" and tn or ("t" .. (i + 1)), tostring(pn)))
          end
          if M.homeName and M.TT then
            pcall(function() return M.TT.SetCurrentTrack(M.homeName) end)
          end
        end
        log("mi probe: FINISHED (registry watch continues below the VU status lines)")
      end
    end
    -- TRACK METER (v1.7.0): per-track VU on VOL A via the "OXIE16 Meter" VST2
    -- insert (tools/meterinsert), the production pay-off of the probe above.
    -- The plugin feeds a shared registry (id, blocks, peak x1e6 = max since
    -- the last read, assigned track slot); this block
    --   * reads it every tick (the same in-place bridge contract as
    --     meter.so: 82 integer args ARE the result slots; a frame refusal
    --     hands the args back verbatim, p[1] = 0 = wrong magic),
    --   * AUTO-SYNC: an instance with slot -1 is unmapped. When one appears
    --     AND audio flowed through any instance in the last 10 s, a
    --     16-window insert-bypass sweep runs (the probe's device-proven
    --     method: SetInsertEnabled(name, slot, false) dries process() from
    --     ~220 to <=20 blocks per 500 ms) and confirms each id with
    --     oxie16_meter_assign(id, track, 0) -- the third arg is a MANDATORY
    --     placeholder: results are the arg slots, 2 args = frame refusal =
    --     nil,nil,nil. The meter is a passthrough, so
    --     bypassing IT is inaudible -- but the sweep toggles insert slots
    --     0..3 blindly, so any OTHER insert effect on a swept track blips
    --     for 500 ms, once per project load (the mapping lives in the
    --     plugin's RAM registry and does not survive a reload; a
    --     setProgram-based variant could make it durable, tools/meterinsert).
    --   * sends per-track VU as CC 9 on the track's channel while the E16
    --     shows VOL A (page 13), with the VOL B ring scale (v1.6.1: -60 dB
    --     floor, 0 dBFS = the full ring) and clip flash (CC 96..98). The
    --     insert peak is PRE-fader: the effective level folds in the track's
    --     Volume via faderGain (the MPC fader law: dB = 40 log10(v) + 6,
    --     gain ~ 2*v*v) from the page-independent fader cache (refreshed
    --     twice a second); clip arms POST-fader; a Mute reads 0 (cached
    --     twice a second).
    --   * MASTER TRACKS (v1.7.0): the sweep extends to submixes (sweep
    --     index 16..23 = VOL B cells 0..7) and returns (24..27 = cells
    --     8..11) IFF the name-based SetInsertEnabled form round-trips on a
    --     submix/return too (only normalTracks are device-proven; a
    --     refusal leaves the VOL B cells 0-11 dark, nothing degrades).
    --     Master tracks are never temp-named -- an unnamed one is skipped.
    --     The assign slot IS the sweep index; on VOL B the outputs (cells
    --     12-15) keep their master meter.so pair VU, submixes/returns get
    --     their insert VU, one clip bitmap for both sources.
    -- A window only assigns when EXACTLY ONE unmapped id froze AND it was
    -- healthy before the bypass (>= 50 blocks in the previous 500 ms) -- an
    -- idle track's inserts freeze anyway and must never win a mapping. No
    -- registry, no assign export or no validated SetInsertEnabled form just
    -- means no track VU; nothing else degrades. Keep the sequence playing
    -- while inserting meters: an idle track cannot be mapped, it stays
    -- unmapped (and the sweep keeps retrying, 5 rounds then quiet) until it
    -- makes sound.
    local T = S.tmi or {}
    S.tmi = T
    if not T.prepped then
      T.prepped = true
      -- T.seenAt (V127 frozen-insert diagnosis) MUST be in this tuple: the
      -- new-id write indexes it unguarded, and an uninitialized table threw
      -- a one-shot "timer error: attempt to index a nil value (field
      -- 'seenAt')" per fresh instance on the device --
      -- skipping the burst debounce and the re-arm for that generation.
      -- T.advAt (V131 instant verdict) likewise.
      T.seen, T.b, T.h, T.dh, T.seenAt, T.advAt = {}, {}, {}, {}, {}, {}
      T.sig, T.chgSet = {}, {}                       -- V162: colour|name signature per normal track, slots whose track changed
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
      T.setTrkName = function(i, n)
        local t = TT.normalTracks and TT.normalTracks[i]
        if type(t) ~= "table" then return false end
        local ok = callm(t, "SetName", n)
        if not ok then pcall(function() TT.normalTracks[i].Name = n end) end
        return ok
      end
    end
    if not T.read and tick % 50 == 0 then
      T.pi = (T.pi or 0) + 1
      local paths = {
        "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
        "/media/sda1/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so",
        "/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm32.so",
      }
      local pth = paths[T.pi]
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
        for k = 0, 15 do
          cc(k, 9, 0)
          tpc[k], pc[k], spc[k] = nil, nil, nil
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
          tvol[i] = ex and v or nil
          -- NEW-TRACK HINT, V129 rework (small-project device test:
          -- track 2 was CREATED and still no hint fired --
          -- "(27 of 28)" instead of "(1 of 28)"): the old Volume-existence
          -- marker was dead code on the device, which hands ALL 16
          -- normal-track slots a valid Volume, empty ones included, so a
          -- false->true flip never happened. The live marker is the
          -- COLOUR: empty slots read #000000 (boot log) and a track gets
          -- its colour the moment it is created (device-verified).
          -- tcol starts nil: the first pass just records the layout; a
          -- 0 -> colour flip marks a JUST-ADDED track -- a fresh meter
          -- instance almost surely went there.
          local okc, cv = pcall(function()
            local tr = T.TT.normalTracks and T.TT.normalTracks[i]
            return tr and tr.Colour and tr.Colour.value
          end)
          cv = (okc and type(cv) == "number") and cv or nil
          if cv and cv ~= 0 and tcol[i] == 0 then
            T.newTrk = T.newTrk or {}
            T.newTrk[#T.newTrk + 1] = i
          end
          if cv then tcol[i] = cv end
          -- V162 RE-VERIFY: the host does not tell the plugin that a track moved, was deleted or renamed, so a change
          -- of colour/name at a slot is the only signal. Collected here, processed below once the registry is read.
          if cv ~= nil then
            local nmv = T.trkName(i)
            if nmv ~= nil then                         -- a failed read is never a change
              local sg = tostring(cv) .. "|" .. nmv
              if T.sig[i] ~= nil and T.sig[i] ~= sg then T.chgSet[i] = true; T.sigLast = tick end
              T.sig[i] = sg
            end
          end
          if cv == nil and not T.colNo then
            T.colNo = true
            log("track meter: normalTracks Colour probe unavailable -- the new-track hint stays off (regular candidate pass)")
          end
        end
        pcall(resolveB)
        for i = 0, 11 do
          local o = (i < 8 and SUBS[i + 1]) or RETS[i - 7]
          local ok, v = pcall(function() return o and o.Volume and o.Volume.value end)
          smvol[i] = (ok and type(v) == "number") and v or nil
        end
      end
      local okR, pr = pcall(function()
        return { T.read(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0) }
      end)
      local p = (okR and type(pr) == "table" and pr[1] == 0x4F584D31) and pr or nil
      if not p and not T.badLogged and tick % 125 == 0 then
        T.badLogged = true
        log("track meter: registry unavailable (" .. tostring(pr) .. ") -- no track VU")
      end
      if p then
        local unmapped, unmappedIds, msMap = 0, {}, {}
        for i = 0, 15 do
          local id = p[3 + i * 5]
          if type(id) == "number" and id > 0 then
            local b = p[4 + i * 5] or 0
            local pk = (p[5 + i * 5] or 0) / 1e6
            local s = p[6 + i * 5] or -1
            local db = b - (T.b[id] or b)
            T.b[id] = b
            -- V131: last tick at which THIS instance's blocks advanced --
            -- the instant-verdict freshness witness (see the snap below)
            if db > 0 then T.advAt[id] = tick end
            -- health baseline: the blocks advance over the last <=500 ms,
            -- sampled on the 25-tick grid (the window-open guard reads it)
            local dh = b - (T.h[id] or b)
            if tick % 25 == 0 then T.h[id] = b end
            -- V128 (field case "takes very long"): arm the gate on
            -- BLOCKS ADVANCING (dh >= 50) too, not only on a peak -- an
            -- insert processes silence, so a silent-but-ENABLED track can
            -- be swept and mapped right at load: the VU then shows life
            -- the moment the track plays instead of after a whole sweep.
            -- The verdict needs healthy (dh >= 50) anyway, so this admits
            -- no round that could not produce a valid verdict. Frozen
            -- instances (disabled insert) still arm nothing and keep the
            -- PLAY advice / the frozen-insert diagnosis.
            if pk > 0.05 or dh >= 50 then T.sigAt = tick end
            if s >= 0 and s <= 27 then
              msMap[s] = true                -- occupancy for the candidate sweep (see round start)
              -- mapped: smoothing like the master meter (attack instant,
              -- release ~120 ms); frozen blocks = stale: decay only. The
              -- slot IS the sweep index: 0..15 = normalTracks (VOL A cell =
              -- the track), 16..23 = submixes (VOL B cell 0..7), 24..27 =
              -- returns (VOL B cell 8..11); tclip is indexed by slot.
              local x = (db > 0) and pk or 0
              if s <= 15 then
                tpv[s] = math.max(x, (tpv[s] or 0) * 0.94)
              else
                spv[s - 16] = math.max(x, (spv[s - 16] or 0) * 0.94)
              end
              -- CLIP arms POST-fader (pre-fader
              -- arming flashed at full-scale samples even with the fader
              -- far down -- the channel output was nowhere near
              -- clipping). Unknown fader -> assume unity (fail-loud).
              local fv = (s <= 15) and tvol[s] or smvol[s - 16]
              if x * faderGain(fv or 1) >= CFG.clipAt then tclip[s] = tick end
            else
              unmapped = unmapped + 1
              unmappedIds[#unmappedIds + 1] = id
              T.dh[id] = dh
            end
          end
        end
        T.ms = msMap
        -- V162 RE-VERIFY: ~1 s after the last change (a drag produces many), un-map every instance whose slot changed
        -- and give the sweep those slots as its first guess. Never during a sweep round or a stem recording.
        if next(T.chgSet) ~= nil and tick - (T.sigLast or tick) >= 50 and T.w == nil and not (S.stem and S.stem.active) then
          local hint, n = {}, 0
          for sl in pairs(T.chgSet) do hint[#hint + 1] = sl end
          table.sort(hint)
          for k = 0, 15 do
            local rid = p[3 + k * 5]
            local rs = p[6 + k * 5] or -1
            if type(rid) == "number" and rid > 0 and rs >= 0 and rs <= 15 and T.chgSet[rs] then
              if pcall(T.assign, rid, -1, 0) then
                n = n + 1
                tpv[rs], tpc[rs], tclip[rs] = nil, nil, nil        -- no stale VU on the old slot
                if connected and cur == 13 then cc(rs, 9, 0) end
                log(string.format("track meter: track %d changed (colour/name) -- instance %d un-mapped, re-checking", rs + 1, rid))
              end
            end
          end
          T.chgSet = {}
          if n > 0 then
            T.newTrk = hint
            T.off, T.rounds, T.cool, T.waitLogged, T.frzLogged, T.forceFull = nil, 0, 0, nil, nil, nil
          end
        end
        -- a NEW unmapped id re-arms the machine: round budget and give-up
        -- state are per-id-generation, a fresh insert always gets 5 rounds.
        -- Never mid-sweep: a new instance appearing while a round runs
        -- must not reset the running round's counter (the "round 0"
        -- journal lesson); the next round picks it up.
        for _, id in ipairs(unmappedIds) do
          if not T.seen[id] then
            T.seen[id] = true
            T.seenAt[id] = tick               -- V127: ages the frozen-insert diagnosis (a fresh id needs ~1 s for its first dh sample)
            -- LOAD DEBOUNCE bookkeeping: a BURST of new ids
            -- (2+ within 8 s = the project is still loading its inserts)
            -- defers the round until ~3 s after the LAST arrival, so the
            -- sweep runs once over a stable registry instead of interleaving
            -- with VST initialisation (each track then blips exactly once).
            -- A single fresh insert (the hot path) keeps its instant round.
            if tick - (T.lastNew or -999999) <= 400 then
              T.newCnt = (T.newCnt or 0) + 1
            else
              T.newCnt = 1
            end
            T.lastNew = tick
            if (T.newCnt or 0) == 2 then
              log("track meter: instance burst -- project loading? the sweep waits ~3 s after the last new instance")
            end
            if (T.off or (T.rounds or 0) > 0) and T.w == nil then
              T.off, T.rounds, T.cool, T.waitLogged, T.frzLogged = nil, 0, 0, nil, nil
            end
          end
        end
        if T.w then
          local function roundEnd()
            T.w, T.wEnd, T.snap, T.temp = nil, nil, nil, nil
            local still = math.max(0, unmapped - (T.mappedThis or 0))
            if still > 0 then
              T.cool = tick + 750
              -- a round that mapped NOTHING while candidates were filtered
              -- means the leftover instance hides on an already-occupied
              -- (or unprobed) track: the next round sweeps everything.
              -- V130 EXCEPT the health miss: the candidate FROZE -- the
              -- sweep was right, only the fresh instance lacked its dh
              -- baseline; the candidate pass is retried fast, not full.
              if (T.mappedThis or 0) == 0 and not T.hMiss then T.forceFull = true
              else T.forceFull = nil end
              -- V127 (field case): a FULL round swept every slot
              -- 0..wMax and mapped nothing, yet every unmapped instance
              -- PLAYS (dh >= 50: its blocks advance, so its hosting slot
              -- WOULD have frozen -- the freeze test is signal-independent).
              -- That is final: the instance sits on no displayable slot --
              -- bank A covers tracks 1-16, 16..27 are submix/return; the
              -- usual case is a meter insert on track 17+. Retrying 4 more
              -- rounds would only blip every insert for nothing.
              if T.fullRound and #unmappedIds > 0 then
                local allPlay = true
                for _, id in ipairs(unmappedIds) do
                  if (T.dh[id] or 0) < 50 then allPlay = false break end
                end
                if allPlay then
                  T.off = true
                  log("track meter: full sweep froze nothing while the unmapped instance(s) PLAY" ..
                  "-- they sit outside the swept 28 slots: a track beyond 16, an Output master (never swept; bank B shows submixes/returns), " ..
                  "or an unnamed track whose bypass refused (see the temp-name/SetName lines above) -- relocate the insert to a track 1-16, a submix or a return")
                  T.fullRound = nil
                  return
                end
              end
              if (T.rounds or 0) >= 5 then
                T.off = true
                log("track meter: auto-sync gave up after 5 rounds (the metered tracks never played?) -- toggle the insert for a new id and retry")
              elseif T.hMiss then
                -- V130 (field case "track 1 took forever"): the round
                -- verdict skipped a FROZEN candidate only because the fresh
                -- instance had no health baseline yet (dh >= 50 needs ~1 s
                -- of blocks) -- not a sweep failure: retry in ~1 s.
                T.cool = tick + 50
                log("track meter: round " .. tostring(T.rounds) .. " mapped " .. tostring(T.mappedThis) .. ", " .. still .. " left -- the fresh instance needed its health baseline, retry in ~1 s")
                T.hMiss = nil
              else
                log("track meter: round " .. tostring(T.rounds) .. " mapped " .. tostring(T.mappedThis) .. ", " .. still .. " left -- retry in 15 s, PLAY the metered tracks")
              end
            else
              T.rounds, T.cool, T.hMiss = 0, 0, nil
              if (T.mappedThis or 0) > 0 then log("track meter: all instances mapped") end
            end
          end
          local function advanceWin()             -- close the window: re-enable, temp-name restore, next candidate (or round end)
            local wslot = (T.cand and T.cand[T.w + 1]) or T.w
            if wslot <= 15 then
              T.setIns(wslot, true)
            elseif type(T.setInsM) == "function" then
              T.setInsM(wslot - 16, true)
            end
            if T.temp then T.setTrkName(wslot, "") end
            T.w, T.wEnd, T.snap, T.temp, T.tempWait = T.w + 1, nil, nil, nil, nil
            if T.w >= #T.cand then roundEnd() end
          end
          if T.wEnd == nil then
            if unmapped == 0 then
              roundEnd()                             -- nothing left to map: stop sweeping
            elseif tick % 5 == 0 then
              -- FAST SWEEP: the registry
              -- read above runs EVERY tick, so the old 25-tick lockstep
              -- wasted 400 ms per candidate. Windows now open on a 5-tick
              -- grid and last 200 ms; the verdict threshold (delta <= 20)
              -- still splits cleanly (device: ~44 blocks/100 ms running vs
              -- ~4/500 ms bypassed -- an instant freeze, V123-proven).
              T.snap = {}
              for _, id in ipairs(unmappedIds) do
                -- V131 FRESH WITNESS: a young instance (no %25 dh sample
                -- yet, so snap.healthy is false) that ALREADY processed
                -- blocks (b > 0) and was STILL advancing within the last
                -- 500 ms freezes ONLY because this window's bypass stopped
                -- it -- the host runs enabled insert chains even on silent
                -- tracks (device-verified), so nothing else freezes a
                -- processing instance. The verdict below assigns it
                -- immediately instead of burning a whole round + the 1 s
                -- retry on the missing health baseline (field case:
                -- insert on a live track, 9 s until mapped).
                T.snap[id] = { b = T.b[id] or 0, healthy = (T.dh[id] or 0) >= 50,
                  fresh = (tick - (T.seenAt[id] or 0)) <= 100
                    and (T.b[id] or 0) > 0
                    and (tick - ((T.advAt or {})[id] or 0)) <= 25 }
              end
              -- the bypass form is NAME-based: an unnamed NORMAL track
              -- gets a temporary name, restored when the window closes.
              -- Master tracks (submixes 16..23, returns 24..27) are never
              -- temp-named: SetName is unproven there and a stuck rename
              -- would be visible in the project; an unnamed master track
              -- is simply skipped.
              -- V129 (small-project device test): the meter insert on
              -- the freshly created UNNAMED track 2 played (healthy blocks),
              -- two full sweeps froze nothing and the give-up fired --
              -- yet the insert sat on a bank-A track. The V127 flow renamed
              -- and bypassed in the SAME tick: if SetName silently fails
              -- (an unvalidated form) setIns refuses, okX goes false and
              -- the slot was skipped in 0 ms WITHOUT any log -- invisible.
              -- Now: rename first, bypass a full grid step later (the
              -- rename gets >= 100 ms to commit), VERIFY the name stuck
              -- and LOG every refusal. The temp-name lines are the first
              -- thing to read in the journal when a meter will not map.
              local wslot = (T.cand and T.cand[T.w + 1]) or T.w
              local okX = false
              local skipMsg = nil
              if wslot <= 15 then
                local nm = T.trkName(wslot) or ""
                if #nm == 0 then
                  if T.temp == nil then
                    T.temp = "OX16 t" .. (wslot + 1)
                    T.setTrkName(wslot, T.temp)
                    T.tempWait = tick + 3
                    if not T.tempLogged then
                      T.tempLogged = true
                      log("track meter: temp-named track " .. (wslot + 1) .. " for the bypass window (unnamed track)")
                    end
                  elseif (T.trkName(wslot) or "") ~= T.temp then
                    T.setTrkName(wslot, "")
                    T.temp, T.tempWait = nil, nil
                    if not T.tempFailLogged then
                      -- V130: deduped per round -- an empty project has 14
                      -- unnamed slots and V129 logged one line per slot.
                      T.tempFailLogged = true
                      log("track meter: SetName did not stick on track " .. (wslot + 1)
                        .. " -- the temp-name bypass cannot reach unnamed slots (empty slots are normal); further unnamed slots skipped silently this round")
                    end
                    T.w = T.w + 1
                    if T.w >= #T.cand then roundEnd() end
                  else
                    okX = T.setIns(wslot, false)
                    if not okX then skipMsg = "track meter: bypass refused on track " .. (wslot + 1) .. " -- slot skipped" end
                  end
                else
                  okX = T.setIns(wslot, false)
                  if not okX then skipMsg = "track meter: bypass refused on track " .. (wslot + 1) .. " -- slot skipped" end
                end
              else
                okX = (type(T.setInsM) == "function") and T.setInsM(wslot - 16, false) or false
                if not okX then skipMsg = "track meter: bypass refused on master slot " .. (wslot - 15) .. " -- slot skipped" end
              end
              if skipMsg then
                log(skipMsg)
                if T.temp then T.setTrkName(wslot, "") end
                T.temp, T.tempWait = nil, nil
                T.w = T.w + 1
                if T.w >= #T.cand then roundEnd() end
              elseif okX then
                T.wEnd = tick + 10
              end
            end
          elseif tick >= T.wEnd then
            -- verdict: blocks delta over the window; d<=20 = FROZEN
            -- (device: ~220 healthy vs ~4 bypassed per 500 ms)
            local wslot = (T.cand and T.cand[T.w + 1]) or T.w
            local frozen = {}
            for _, id in ipairs(unmappedIds) do
              local sn = T.snap[id]
              if sn and (T.b[id] or 0) - sn.b <= 20 then frozen[#frozen + 1] = id end
            end
            -- V131: healthy OR fresh (see the snap): the health gate only
            -- guards against idle-track freezes, and idle ENABLED tracks
            -- do not freeze on this device (they process silence) -- a
            -- frozen instance that was advancing 500 ms ago is hosted HERE.
            if #frozen == 1 and (T.snap[frozen[1]].healthy or T.snap[frozen[1]].fresh) then
              local id = frozen[1]
              local okA, st = pcall(T.assign, id, wslot, 0)
              if okA and st == 1 then
                T.mappedThis = (T.mappedThis or 0) + 1
                local lbl
                if wslot <= 15 then lbl = "track " .. (wslot + 1)
                elseif wslot <= 23 then lbl = "submix " .. (wslot - 15)
                else lbl = "return " .. (wslot - 23) end
                log("track meter: instance " .. id .. " = " .. lbl)
              else
                log("track meter: assign(" .. id .. "," .. wslot .. ",0) -> " .. tostring(st) .. " -- not mapped, retried")
              end
            elseif #frozen > 1 then
              log("track meter: sweep slot " .. wslot .. ": " .. #frozen .. " instances froze -- ambiguous, skipped")
            elseif #frozen == 1 then
              -- V130: frozen but NOT healthy -- the instance is FRESH (no
              -- dh baseline yet: an insert added to a live track starts
              -- processing in the same second as the round). Flag it: the
              -- roundEnd fast retry then takes ~1 s instead of 15.
              T.hMiss = true
            end
            advanceWin()
          else
            -- EARLY SKIP: a candidate
            -- hosting NO unmapped meter instance proves it in 100 ms -- every
            -- unmapped instance's blocks still advance (delta > 8; a frozen
            -- counter never advances). Full 200 ms only on suspicion: any
            -- instance stalling, or one without a snap (appeared mid-window),
            -- keeps the window to the regular verdict whose frozen/healthy/
            -- exactly-one rules are unchanged -- this only shortens the
            -- candidates that CANNOT hold the instance. The probe cannot tell
            -- a Recorder from a meter, so dense-insert projects still list
            -- ~19 candidates, but they now fall through in 100 ms each.
            if T.wEnd - tick <= 5 then
              local allAdv = #unmappedIds > 0
              for _, id in ipairs(unmappedIds) do
                local sn = T.snap[id]
                if not sn or (T.b[id] or 0) - sn.b <= 8 then allAdv = false break end
              end
              if allAdv then advanceWin() end
            end
          end
        elseif unmapped > 0 and not T.off and not (S.stem and S.stem.active) then
          if not T.assign then
            T.off = true
            log("track meter: plugin has no assign export -- rebuild/deploy tools/meterinsert")
          elseif T.sigAt and tick - T.sigAt < 500 and (T.cool or 0) <= tick
            and ((T.newCnt or 0) < 2 or tick - (T.lastNew or 0) >= 150) then
            -- the second clause is the LOAD DEBOUNCE (see the re-arm block):
            -- during a burst the round waits for ~3 s of registry stability
            if T.setIns == nil then
              -- validate the nm3 form once, Get round-trip gate (the ONLY
              -- trustworthy validation: silently-accepted calls do nothing)
              local vi, vn = 0, nil
              for i = 0, 15 do
                local nm = T.trkName(i)
                if nm and #nm > 0 then vi, vn = i, nm break end
              end
              local tempd = false
              if not vn then
                tempd = true
                T.setTrkName(0, "OX16 t1")
                vn = T.trkName(0) or ""
              end
              local okD = pcall(T.TT.SetInsertEnabled, vn, 0, false)
              local okG1, g1 = pcall(T.TT.GetInsertEnabled, vn, 0)
              local okE = pcall(T.TT.SetInsertEnabled, vn, 0, true)
              local okG2, g2 = pcall(T.TT.GetInsertEnabled, vn, 0)
              if tempd then T.setTrkName(0, "") end
              if okD and okE and okG1 and okG2 and g1 == false and g2 == true then
                T.setIns = function(t, en)
                  -- the meter can sit in ANY of the 4 insert slots: toggle
                  -- all four, each pcall-guarded (only the validated form
                  -- is real, the others throw harmlessly)
                  local nm2 = T.trkName(t) or ""
                  if #nm2 == 0 then return false end
                  local o = true
                  for s2 = 0, 3 do
                    if not pcall(T.TT.SetInsertEnabled, nm2, s2, en) then o = false end
                  end
                  return o
                end
                log("track meter: SetInsertEnabled(name,slot,en) validated on track " .. (vi + 1))
              else
                T.setIns = false
              end
            end
            if T.setIns then
              -- master (submix/return) bypass form: validated once,
              -- lazily, on the first named submix/return. The flat
              -- name-based API is only device-proven for normalTracks,
              -- so a refusal here just caps the sweep at 16 tracks and
              -- leaves the VOL B cells 0-11 dark -- nothing degrades.
              if T.setInsM == nil then
                pcall(resolveB)
                local mn
                for j = 0, 11 do
                  local o = (j < 8 and SUBS[j + 1]) or RETS[j - 7]
                  local nm2 = T.objName(o)
                  if nm2 and #nm2 > 0 then mn = nm2 break end
                end
                if mn then
                  local okD = pcall(T.TT.SetInsertEnabled, mn, 0, false)
                  local okG1, g1 = pcall(T.TT.GetInsertEnabled, mn, 0)
                  local okE = pcall(T.TT.SetInsertEnabled, mn, 0, true)
                  local okG2, g2 = pcall(T.TT.GetInsertEnabled, mn, 0)
                  if okD and okE and okG1 and okG2 and g1 == false and g2 == true then
                    T.setInsM = function(mj, en)
                      local o = (mj < 8 and SUBS[mj + 1]) or RETS[mj - 7]
                      local nm2 = T.objName(o) or ""
                      if #nm2 == 0 then return false end
                      local o2 = true
                      for s2 = 0, 3 do
                        if not pcall(T.TT.SetInsertEnabled, nm2, s2, en) then o2 = false end
                      end
                      return o2
                    end
                    log("track meter: SetInsertEnabled validated on master track " .. mn .. " -- submix/return VU enabled")
                  else
                    T.setInsM = false               -- the form itself failed: definitive, do not re-probe the master track every round
                    log("track meter: no working master (submix/return) bypass form -- VOL B cells 0-11 stay dark")
                  end
                else
                  -- latch false only once the resolve settled (bDone); on
                  -- the cold-start race setInsM stays nil so the next
                  -- round revalidates after the late project load and the
                  -- sweep then widens to 28
                  if bDone then
                    T.setInsM = false
                    log("track meter: no named submix/return found -- VOL B cells 0-11 stay dark")
                  end
                end
              end
              T.wMax = (type(T.setInsM) == "function") and 27 or 15
              -- CANDIDATE WINDOWS: a round only opens
              -- windows that can host an UNMAPPED instance: slots with a
              -- mapped instance are skipped (T.ms from the registry scan)
              -- and so are named tracks hosting no insert at all, probed
              -- via the set(true)+Get round-trip (the only trustworthy
              -- form; the write itself is what every swept window does
              -- anyway). One new insert -> ONE 500 ms window instead of
              -- up to 28. forceFull (a round that mapped nothing) or a
              -- project without submix resolution falls back to the full
              -- sweep, so nothing the old full sweep found is lost.
              T.cand = {}
              T.fullRound = (T.forceFull ~= nil)    -- V127: was THIS round a full sweep? (roundEnd checks it)
              if not T.forceFull then
                local oc = T.ms or {}
                local function insThere(nm)
                  for s2 = 0, 3 do
                    if pcall(T.TT.SetInsertEnabled, nm, s2, true) then
                      local okG, g = pcall(T.TT.GetInsertEnabled, nm, s2)
                      if okG and g == true then return true end
                    end
                  end
                  return false
                end
                -- NEW-TRACK HINT: the fader cache watches which
                -- normal-track slots fill; a fresh instance almost surely
                -- landed on a JUST-ADDED track -- sweep ONLY those. A wrong
                -- guess costs one round (it maps nothing and forceFull sweeps
                -- everything next); a right guess skips the whole candidate
                -- pass. Consumed here either way.
                local hint = T.newTrk
                T.newTrk = nil
                if hint then
                  for _, h in ipairs(hint) do
                    if h <= T.wMax and not oc[h] then
                      local hn = T.trkName(h) or ""
                      if #hn == 0 or insThere(hn) then T.cand[#T.cand + 1] = h end
                    end
                  end  -- (hint empty: the regular candidate pass ran)
                end
                if #T.cand == 0 then
                for w2 = 0, T.wMax do
                  if not oc[w2] then
                    local cand2 = true      -- conservative: unnamed/unprobed stays a candidate (a failing bypass form skips it in 0 ms)
                    if w2 <= 15 then
                      local nm2 = T.trkName(w2) or ""
                      if #nm2 > 0 then cand2 = insThere(nm2) end
                    elseif type(T.setInsM) == "function" then
                      local o2 = (w2 < 24 and SUBS[w2 - 15]) or RETS[w2 - 23]
                      local nm2 = (o2 and T.objName(o2)) or ""
                      if #nm2 > 0 then cand2 = insThere(nm2) end
                    end
                    if cand2 then T.cand[#T.cand + 1] = w2 end
                  end
                end
                end                                -- (hint empty: the regular candidate pass ran)
              end
              if #T.cand == 0 then
                for w2 = 0, T.wMax do T.cand[#T.cand + 1] = w2 end
                T.fullRound = true                    -- the fallback sweeps everything: counts as full
              end
              T.rounds = (T.rounds or 0) + 1
              T.mappedThis = 0
              T.w = 0
              T.waitLogged = nil
              T.tempLogged = nil
              T.tempFailLogged, T.hMiss = nil, nil
              local rl = #T.cand .. " of " .. (T.wMax + 1) .. " x 200 ms insert bypass"
              log("track meter: auto-sync round " .. T.rounds .. " (" .. rl .. "; any other insert on a swept track blips briefly)")
            else
              T.off = true
              log("track meter: no working SetInsertEnabled form -- no auto-sync (manual preset mapping, see tools/meterinsert)")
            end
          elseif not T.waitLogged and tick % 125 == 0 then
            T.waitLogged = true
            log("track meter: unmapped instance(s) -- PLAY the metered tracks to trigger the auto-sync")
          end
          -- V127 (field case "no metering at all"): an unmapped
          -- instance whose blocks do NOT advance (dh < 20 vs ~220 healthy
          -- per 500 ms) sits behind a DISABLED insert slot -- a bypassed
          -- insert passes dry audio but stops processing (the same freeze
          -- the sweep verdict rides on), so playing can never wake it and
          -- the instance-peak signal gate above can never fire: the sync
          -- would wait forever. Silent but ENABLED tracks process silence,
          -- their blocks advance -- the PLAY advice stays right for them.
          if T.waitLogged and not T.frzLogged and tick % 125 == 0 then
            local frz, alive = 0, 0
            for _, id in ipairs(unmappedIds) do
              if (T.dh[id] or 0) < 20 and tick - ((T.seenAt or {})[id] or 0) >= 75 then frz = frz + 1
              else alive = alive + 1 end
            end
            if frz > 0 and alive == 0 then
              T.frzLogged = true
              log("track meter: the unmapped instance(s) process no audio blocks" ..
              "-- the meter insert slot is probably DISABLED (dry audio still flows; e.g. the project was saved during a sweep blip)" ..
              "-- enable the insert on the metered track, then PLAY")
            end
          end
        end
        -- VU out, part 2: VOL B cells 0-11 = submixes/returns via meter
        -- INSERTS (slots 16..27; the outputs on cells 12-15 stay with the
        -- master meter above, meter.so pairs). The effective level folds
        -- in faderGain (the MPC fader law) from the smvol cache.
        if CFG.meterVU and connected and cur == 14 and tick % 25 ~= 0 then
          if tick % 25 == 1 then
            for i = 0, 11 do
              local mv = getv(prop(i, "Mute"))
              smut[i] = (mv == true or mv == 1) or nil
            end
          end
          local cand = {}
          for k = 0, 11 do
            if spv[k] ~= nil then
              local x = 0
              if not smut[k] then
                local g = faderGain(smvol[k] or 1)
                x = math.max(0, math.min(127, math.floor((dbfs(spv[k] * g) + 60) / 60 * 127 + 0.5)))
              end
              if x ~= spc[k] then
                cand[#cand + 1] = { k, x, math.abs(x - (spc[k] or 0)) }
              end
            end
          end
          if #cand > 1 then
            table.sort(cand, function(a, b) return a[3] > b[3] end)
          end
          for n = 1, math.min(#cand, 12) do
            cc(cand[n][1], 9, cand[n][2])
            spc[cand[n][1]] = cand[n][2]
          end
        end
        -- VU out: VOL A only (page 13), same contract as the master meter:
        -- CC 9 on the cell's channel, hysteresis, loudest-change-first,
        -- 25-tick resync ticks spared, clip bitmap change-triggered with a
        -- 10-tick heal. The effective level is the PRE-fader insert peak
        -- times faderGain (the MPC fader law) from the page-independent
        -- tvol cache; a track without a mapped meter instance keeps its
        -- plain value arc.
        if CFG.meterVU and connected and cur == 13 and tick % 25 ~= 0 then
          if tick % 25 == 1 then
            for i = 0, 15 do
              local mv = getv(prop(i, "Mute"))
              tmut[i] = (mv == true or mv == 1) or nil
            end
          end
          local cand, fb = {}, 0
          for k = 0, 15 do
            if tpv[k] ~= nil then
              local x = 0
              if not tmut[k] then
                local g = faderGain(tvol[k] or 1)
                x = math.max(0, math.min(127, math.floor((dbfs(tpv[k] * g) + 60) / 60 * 127 + 0.5)))
              end
              if x ~= tpc[k] then
                cand[#cand + 1] = { k, x, math.abs(x - (tpc[k] or 0)) }
              end
              if tick - (tclip[k] or -1000) < 25 then fb = fb | (1 << k) end
            end
          end
          if #cand > 1 then
            table.sort(cand, function(a, b) return a[3] > b[3] end)
          end
          for n = 1, math.min(#cand, 16) do
            cc(cand[n][1], 9, cand[n][2])
            tpc[cand[n][1]] = cand[n][2]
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
            if tpv[k] ~= nil then
              mappedN = mappedN + 1
              local d = dbfs(tpv[k])
              if d > ldb then loudest, ldb = k, d end
            end
          end
          local smN = 0
          for k = 0, 11 do
            if spv[k] ~= nil then smN = smN + 1 end
          end
          local sw = ""
          if T.w then
            local wslot = (T.cand and T.cand[T.w + 1]) or T.w
            if wslot <= 15 then sw = " sweeping t" .. (wslot + 1)
            else sw = " sweeping m" .. (wslot - 15) end
          end
          log(string.format("track meter: instances=%d mapped=%d+%d unmapped=%d%s loudest=t%d %.1f dB pre-fader",
            p[2] or 0, mappedN, smN, unmapped, sw, loudest + 1, ldb))
        end
      end
    end
    if not connected then return end
    if tick % 50 == 0 then cc(15, CCBEAT, 1) end    -- keepalive: resets the E16's "NO MPC" idle alarm; a dead
    -- output port now shows as a permanent NO MPC instead of a healthy-looking
    -- link. On the Q page the only other idle traffic is the 2.5 s heal sweep
    -- (pollQ), which re-pushes identical slots -- nothing value-driven moves
    if isQ(cur) then
      pollQ()
      return
    end
    if emptyPage(cur) then return end
    if cur == HYBRID.page and tick % 25 == 0 then updateHyb() end   -- v1.5.1: the mirror lives on VOL A only
    local changed = readValues()
    if tick % 25 == 0 then                              -- twice a second: names and colours, and a resync of the values
      if readNames() then sendState() else sendValues() end
    elseif changed then
      sendValues()
    end
    if cur == HYBRID.page then                        -- v1.5.1: poll the mirrored slots on VOL A too
      pollQ()
    end
  end)
  if not ok then log("timer error: " .. tostring(err)) end
end

function S.OnLoad(...)
  if loaded then return end                            -- OnLoad can run more than once
  loaded = true
  local m = S.mappings and S.mappings.script
  -- only registered CCs reach HandleMIDICC: channels 0..15 for CC 0..8, 10, 11
  -- (names, colour, Q page value text, value halves), channel 15 for CC 96..100
  -- (flash, page, heartbeat). 181 native calls, about half a second at ~2.9 ms each.
  if m then
    for ch = 0, 15 do
      for _, num in ipairs({ 0, 1, 2, 3, 5, 6, 7, 8, CCHI, CCLO, CCR0, CCR0 + 1, CCR0 + 2 }) do
        callm(m, "AddCCToScript", ch, num)
      end
    end
    for _, num in ipairs({ 94, 95, CCFLASH0, CCFLASH0 + 1, CCFLASH0 + 2, CCPAGE, CCBEAT }) do   -- V150: tap CCs FIRST, a full mapping must not drop them
      callm(m, "AddCCToScript", 15, num)
    end
    for ch = 0, 14 do                          -- V150 diag: raw encoder tap CC 9 on each encoder's own channel (ch 15 excluded: VU rings)
      callm(m, "AddCCToScript", ch, 9)
    end
    for num = CCNF, CCNF + 12 do                  -- the full Q-Link name stream
      callm(m, "AddCCToScript", 15, num)
    end
    for num = CCVF, CCVF + 12 do                  -- the full Q-Link value text stream
      callm(m, "AddCCToScript", 15, num)
    end
    callm(m, "AddCCToScript", 15, CCPRESS)       -- the encoder push (boolean toggle)
    callm(m, "AddCCToScript", 15, 96)            -- V150 diag: scene version marker from the E16 scene
  end
  if S.timer then callm(S.timer, "Start", CFG.timerMs) end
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
  log("mixer v1.7.0 V161 (protocol v3, CC only; NATIVE Q-Link binding as the only turn path,"
      .. " positional colours, uniform 13-CC drips, streams ONLY on an empty wire, pages follow the picker;"
      .. " v1.5.0 Q-page mode sync via the Sidekick add-in;"
      .. " v1.6.0 VOL B VU rings via CC 9 + meter.so;"
      .. " v1.6.1 dBFS scale + clip flash;"
      .. " v1.7.0 VOL A track VU + VOL B submix/return VU via the OXIE16 Meter insert: registry read + auto-sync bypass sweep;"
      .. " V129 unnamed-track bypass: verified temp-name with a commit beat, skip reasons logged, colour-based new-track hint;"
      .. " V130 fresh-instance fast retry, once-per-round SetName-fail log;"
      .. " V131 instant verdict for fresh processing instances -- map in the first window; "
      .. " V132 L17 duplicate detector on RAW names, not the 4-char cell label;"
      .. " V144 = V143 + raw encoder-event tap (V144 diag: lines, CC 94/95 on ch 15); V150 = + scene version marker (CC 96 on ch 15, value 45);"
      .. " V150 = raw tap moved to CC 9 on the encoder's own channel + marker 48 -- FAILED: CC 9 on ch 0..14 never arrived either; the launcher forwards only CC 10/11 per encoder channel and CC 96/99/100 on ch 15;"
      .. " V150 = raw tap on the PROVEN heartbeat CC 100 ch 15 (value = 64 + d, 1 = heartbeat) + scene-side print + marker value 50: free VOL A cells"
      .. " mirror HYBRID.srcPage Q-Link slots; mode commands ONLY at page entry (Q pages re-assert their"
      .. " mode unconditionally, so no history leaks into page 16); Q pages never touched by the mirror;"
      .. " V157 = the actual feature: VOL A free cells mirror PROJECT 2 (srcPage 12, qlink mode 12) -- made"
      .. " possible by the scene V155 fix (qc closed over the global pg, every Q/hybrid turn misrouted into"
      .. " the mixer path since the V142-era declaration reorder); scene V156 = diag cleanup);"
      .. " V158 = the demand fires on EVERY VOL A visit (modeIsSrc bookkeeping unreliable on Screen-boot);"
      .. " V159 = project-ready gate + reload detection re-arms the demand on a project switch;"
      .. " CFG.hybFollowActive = mirror the ACTIVE Q-Link page instead of demanding;"
      .. " V160 = the demand-skip optimization (12->13, 13->12); V161 = it is BEHIND CFG.hybSkipRedundantMode, default OFF, because the field reported a MIDI-learn regression on V160"
      .. " loaded; waiting for the E16 (heartbeat)")
end

function S.OnUnload(...)
  if S.timer then callm(S.timer, "Stop") end
  bindNative(false)                                  -- never leave a binding behind
  for i = 0, 15 do bindHybCh(i, false) end          -- v1.5.1: and no hybrid cell bindings either
end
