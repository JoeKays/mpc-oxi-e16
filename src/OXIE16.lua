-- OXIE16.lua v2 : the OXI E16 as a 16-track mixer surface for the MPC Live III (3.10.1.x). Lua 5.3.
-- Pairs with the E16 scene "OXIE16 Mixer" on the e16-launcher custom firmware
-- (https://github.com/charlesvestal/e16-sdk-examples). The global table is named after this file (OXIE16).
--
-- Protocol v3 (CC only, both ways; the launcher has neither SysEx in for scripts nor midi.sendSysex,
-- and MPC scripts get no pitch bend, so v1's SysEx is gone entirely):
--   per channel k (0..15) = encoder k+1, on the current page:
--     CC 10 = value hi (value >> 7), CC 11 = value lo (value & 127),
--     applied when CC 11 arrives (lo is sent last); on page 4 the value is
--     a Q-Link turn in 1/8 steps, offset 8192 (the old QDELTA)
--     CC 0..3 = name chars 1..4 (track pages: track name, page 4: Q-Link target name)
--     CC 12..14 = track colour RGB (each channel >> 1), CC 5..8 = page 4 value text chars
--   on channel 15 additionally:
--     CC 96,97,98 = flash bit bytes m0 m1 m2, CC 99 = page (0..7),
--     CC 100 = heartbeat (the old HELLO)
--   Every CC this script must hear is registered with AddCCToScript at load
--   (only registered CCs reach HandleMIDICC).
-- Pages: 1 Volume, 2 Pan, 3 FREE (unused), 4 Q-Links, 5-8 Send1-4. Tracks: mpc.tracks.normalTracks[0..15] (bank 0).

local NAME = "OXIE16"
_G[NAME] = _G[NAME] or {}
local S = _G[NAME]

local CFG = {
  timeout = 150,          -- ticks without a message from the E16 before it counts as gone (about 3 s)
  port = 0,               -- index of the E16's output= line in the .ini
  timerMs = 20,
  noPopup = { [""] = true, ["No Popup"] = true },
  colMap = {},            -- exact overrides: [0xRRGGBB track colour] = [0xRRGGBB sent to the E16]
  debug = true,           -- log the first 12 pan/send writes with what the MPC reports back
  trace = false,          -- per-detent trace of the verified loop parameters (LOG-DIÄT: off)
}
local PAGES = { "Volume", "Pan", "", "Q", "Send1", "Send2", "Send3", "Send4" }   -- page 3 (index 3) is free
local QPAGE, FREEPAGE = 4, 4 - 1      -- page 4: the MPC 16 Q-Links, page 3: unused
local FULL = 16383
local DEFCOL = 0x00FF33   -- 0xRRGGBB when a track colour is unknown

local CCHI, CCLO = 10, 11        -- value halves
local CCR0 = 12                  -- track colour RGB as CC 12..14, each channel >> 1 (7-bit CC values)
local CCFLASH0 = 96              -- CC 96..98: flash bits
local CCPAGE = 99                -- page (0..7)
local CCBEAT = 100               -- heartbeat
local CCNF = 101                 -- CC 101..113 on channel 15: the full name of the Q-Link just turned
                                 -- (CC 101 = encoder index 0..15, CC 102..113 = name chars 1..12, space-padded)
local CCVF = 81                  -- CC 81..93 on channel 15: the full value text of the Q-Link just turned
                                 -- (CC 81 = encoder index 0..15, CC 82..93 = text chars 1..12, space-padded).
                                 -- NOT CC 114..126: CC 120..127 are MIDI channel-mode messages, the chain
                                 -- swallows them before the script sees them -- the terminator CC 126 never
                                 -- arrives, so valfull would never be set and the title would fall back to
                                 -- the 4-char cut
local CCPRESS = 127              -- E16 -> MPC: an encoder push on the Q page (value = encoder index 0..15): toggle a boolean

local tick, seen, cur, connected, loaded = 0, 0, 1, false, false
local last, names, cols, vhi = {}, {}, {}, {}

local function log(s) if print then pcall(print, "[" .. NAME .. "] " .. s) end end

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

local function prop(i, name)
  local ok, p = pcall(function() return mpc.tracks.normalTracks[i][name] end)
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

-- ---------------------------------------------------------------- send (CC only)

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

local function sendText(ch, s)                       -- page 4 value text as CC 5..8
  s = tostring(s or "    ")
  for k = 1, 4 do cc(ch, 4 + k, s:byte(k) or 32) end
end

-- ---------------------------------------------------------------- Q-Links (page 4)
-- qlinks[0..15]: TargetName and ValueString are properties; GetPosition/Touch/Twist are functions. Twist wraps at the
-- ends and GetPosition lags one change (open-mpc FINDINGS 26), so every turn is clamped: delta = target - GetPosition().
-- The unit of a position is not documented: values above 1.5 are taken as 0..127, otherwise as 0..1 (see the log).
local QSTEPS = 36                                       -- one E16 DETENT moves a Q-Link by 1/36 of its range: one
                                                       -- revolution = the whole range (360 degrees = 100%); one full
                                                       -- turn delivers exactly 36 single increments
local qdbg = 0
local Q = {}                                     -- ALL per-Q-Link state, one field per former parallel array
for _, f in ipairs({ "qp", "qtxt", "qname", "qkey", "qmax", "qresend", "lastTog", "qesc",
  "qpreS", "qacc", "qlastp", "qabs", "qtgt", "qhold", "qknown", "qchk", "qclamp", "qclUp",
  "qenum", "qbcAt", "qnorm", "qposp", "qsetp", "qinrt", "qtwst", "qnoop", "qkind", "qppbAt",
  "qevAt", "qkAt", "qdbgl", "qdbgt", "qbsend", "qaccAt", "qbars", "qboff", "qcap", "qsnap", "qvsrc",
  "qfullAt", "qvalAt", "qvalPend", "qtextPend", "qnamePend", "qen2", "qen2p", "qen2t", "qen2o", "qen2x", "qcolv", "qasg" }) do Q[f] = {} end
-- Field docs, all per Q-Link (Q.<name>[k], k = 0..15):
--   qp/qtxt/qname = the cached positions / value texts / target names
--   qkey = the name word its colour group is keyed on
--   qmax = scale, qresend = resend, lastTog = last toggle, qesc = escalation
--   qpreS = pre-twist pos, qacc = bool turn acc, qlastp = debounce, qabs = absolute mode
--   qtgt = target, qhold = display hold, qknown = known discrete param
--   qchk = clamp probe, qclamp = clamp boundary, qclUp = boundary is upper, qenum = multi-value enum
--   qbcAt = bank change tick
--   qnorm = ZOOM/SCROLL: SetValue is normalized 0..1, one revolution = the whole range
--   qposp = tick a SetPosition probe was sent, qsetp = SetPosition confirmed as the working set path
--   qinrt = SetPosition mode must never revert (H-SC, also Twist-inert), qtwst = SetPosition failed
--   here, stay on Twist, qnoop = consecutive frozen (noop) detents, the rejection signature
--   qkind = "start"/"end" for the LOOP START/END parameters
--   qppbAt = tick of the last pulses-per-bar check
--   qevAt/qkAt = tick of the last detent / of the last model refresh
--   qdbgl/qdbgt = last logged target / tick of it (debug rate limit)
--   qbsend = push the boolean ring until this tick (past the E16 echo window)
--   qaccAt = tick of the last turn event on a boolean
--   qbars/qboff = a "Bar: n" parameter without a model getter / its SetValue offset (bar = value + offset)
--   qcap = the last twist went into a range end and could not move
--   qsnap = the smallest ring travel a real value change ever moved this slot (>= 2 detents = a snapping/enum parameter)
--   qvsrc = how the value string was read ("prop"/"func")
--   qfullAt/qvalAt = last tick a full name / a full value text was sent (rate limit)
--   qvalPend = a rate-limited-off full value text is pending; the tick flush sends it
--   qtextPend = the sweep end re-pushes the title slot's 4-char text; its LONE flush
--   makes the E16's qt-cache wipe land (only an arriving, changed 4-char text wipes
--   valfull -- a push that rides a burst tick never arrives)
--   qnamePend = the sweep end re-pushes the title slot's full NAME the same way:
--   the E16 drops namefull whenever the 4-char label changes (bank flip), and
--   without this pend the title would fall back to the bare label forever
--   qen2 = the Off/Follow/Page enum is active here, qen2p = a set is pending, qen2t = its verify
--   tick, qen2x = the expected text, qen2o = the old state (rollback on an inert set)
--   qcolv = the slot's resolved colour VALUE (a QPAL entry): qthemeKeys assigns one colour
--   per group so two groups never share a slot on a page; nil until the keys are computed
--   qasg = true/false whether the Q-Link is assigned at all (name source answers or a value
--   text exists); nil before the first read behaves as assigned. applyQ/applyToggle ignore
--   unassigned Q-Links entirely: no inert-param probing, no escalation spam on empty slots
local lastTurn = nil        -- the last turned Q-Link: the E16 title shows its value, the sweep refreshes the full text
local qdbg2At = -100        -- log throttle: the full-value diagnostic of the title slot

local QROT = { 12, 8, 4, 0, 13, 9, 5, 1, 14, 10, 6, 2, 15, 11, 7, 3 }
-- E16 channel -> API index: the API enumerates plugin pages column-wise
-- bottom-up (byte-identical to the
-- LCXL3 QLINK_ORDER), so the E16 grid must be rotated 90 degrees against it
-- to make a plugin's UI rows lie horizontally. UNIFORM for every page,
-- including the arrangement (no exceptions, test first): the
-- arrangement appears transposed (old row 1 = new rightmost column), plugin
-- rows lie horizontally, and each E16 row = one MPC hardware page. ql() is
-- the ONLY place that touches qlinks, so every array in this script stays
-- indexed by E16 channel.
local function ql(i)
  local ai = (type(i) == "number" and i >= 0 and i <= 15) and QROT[i + 1] or i
  local ok, q = pcall(function() return mpc.controlSurface.qlinks[ai] end)
  if ok then return q end
  return nil
end

-- direct sequencer model access: GetLoopStart and GetEndOrLoop report the real
-- loop region at once, in pulses at 960 PPQ: 1 bar 4/4 = 3840 pulses (probe
-- 01.12.: set Bar 2 -> GetLoopStart 3840, loop end Bar 126 -> GetEndOrLoop
-- 483840, so start pulse = (bar-1)*3840 and end pulse = bar*3840). Unlike
-- GetPosition they do not lag behind fast turns, so for the loop parameters
-- they are the truth the clamp probe and the display follow.

local qsN, qsNext = 0, 0    -- pending re-pushes of the Q-page state (after a page entry) and the next tick of one
local qppb = 3840           -- pulses per bar (960 PPQ, 4/4); the settled MPC text calibrates other time signatures
local function seqPulse(kind)               -- kind "start"/"end": the model pulse, or nil
  local ok, r = callm(mpc.sequencer, kind == "end" and "GetEndOrLoop" or "GetLoopStart")
  if ok and type(r) == "number" then return r end
  return nil
end
local function pulsePos(kind, p)            -- the equivalent Q-Link position (0..127)
  if not p then return nil end
  local bar = math.floor(p / qppb + 0.5)    -- start pulses are 0-based, end pulses bar * ppb
  return math.max(0, math.min(127, kind == "end" and bar - 1 or bar))
end
local function pulseBar(kind, p)            -- the 1-based bar the MPC text shows
  local pos = pulsePos(kind, p)
  return pos and pos + 1
end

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
-- stays spelled out in the title. By-name matching (applyQ) and the
-- journal keep the RAW TargetName.
local SUBS = {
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
for _, kv in ipairs(SUBS) do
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
local function subname(s) return shortname(s, SUBS) end    -- compact slot labels
local function titlename(s) return shortname(s, TITLES) end -- title: spaces kept, LOOP stays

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
  local n = vs:match("[-+]?%d+%.?%d*")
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
  nm = titlename(tostring(nm or "")):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 12)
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

local function sendFullValue(k)                        -- the full value text (e.g. "1:1:00"), not the 4-char cut
  if wireCC > 0 or tick - (Q.qvalAt[k] or -1000) < 10 then -- ONLY on an empty wire, at most once every 200 ms
    -- a suppressed send LOSES the text: the E16 drops its cached full value
    -- whenever the 4-char one changes, and the 4-char text rides every
    -- sweep -- so after a turn burst the title fell back to the 4-char cut
    -- for good ("ONE-" instead of "ONE-SHOT"). Remember
    -- it; the tick flush in qsweepTick sends it as soon as the wire is empty
    -- and the rate limit allows
    Q.qvalPend[k] = true
    if CFG.debug and k == lastTurn and tick - qdbg2At > 20 then
      qdbg2At = tick
      log(string.format("Q-Link %d: full value queued (busy wire or rate limit) [%s] (tick %d)", k + 1, tostring(Q.qtxt[k]), tick))
    end
    return false                                      -- suppressed, no stream went out
  end
  Q.qvalPend[k] = nil
  Q.qvalAt[k] = tick
  local vs
  if Q.qtxt[k] ~= nil and Q.qtxt[k] ~= "" then
    -- our own fresh text (boolean toggle, loop parameter): not the lagged MPC one
    vs = tostring(Q.qtxt[k])
  else
    local q = ql(k)
    vs = tostring(q and qval(q, k) or "")
  end
  vs = vs:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 12)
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

local function sendBoolState(k, nv)               -- nv "on"/"off"/"Off"/"Follow"/"Page": the new state at once
  Q.qtxt[k] = nv
  Q.qp[k] = (nv == "on" or nv == "Page") and FULL or (nv == "Follow" and math.floor(FULL / 2) or 0)
  Q.qlastp[k] = Q.qp[k]
  -- ignore the MPC's lagged value text for a moment: right after the toggle
  -- it still reports the OLD state, and pollQ would take that for a change
  -- and flip the display back until the real text lands (off-on-off-on)
  Q.qhold[k] = tick + 20
  sendText(k, valtext(nv))
  sendFullValue(k)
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
-- NO qsName alternation: the full NAME/VALUE stream
-- riding the lastTurn slot's drip made it 26 CCs, and the field showed the
-- E16's midi-in drops far more than the burst tail: a stream riding a
-- drip makes the last turned slot's label and text pushes get lost too,
-- and the title falls back to the page name for good. 13 CCs
-- per drip (below) is the field-proven size; the title slot's full streams
-- go out as LONE pend flushes instead (qsweepTick)

local function sendQSlot(i)                          -- one slot: value, name, value text, colour
  sendVal(i, Q.qp[i] or 0)
  sendName(i, Q.qname[i] or "    ")
  -- the value text too: a Q-Link is not always a percentage (dB, absolute
  -- values), so the E16 must never fall back to its own "%" formatting.
  if Q.qtxt[i] ~= nil and Q.qtxt[i] ~= "" then sendText(i, valtext(Q.qtxt[i])) end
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
  local swept = qsSweep ~= nil                     -- a slot's 13-CC drip went out THIS tick
  if qsSweep ~= nil then
    sendQSlot(qsSweep)
    qsSweep = qsSweep + 1
    if qsSweep > 15 then
      qsSweep = nil
      -- the sweep's completion re-arms the title slot's three refills: the
      -- 4-char text (the E16's qt wipe), the full value and the full name.
      -- All three flush LONE below, one per drip-free tick -- nothing rides
      -- a drip tick any more (a 26-CC drip loses not only the stream tail
      -- but its label/text pushes as well, and the title falls back to the
      -- page name for good)
      if lastTurn ~= nil then
        Q.qvalPend[lastTurn] = true
        Q.qnamePend[lastTurn] = true
        if Q.qtxt[lastTurn] ~= nil and Q.qtxt[lastTurn] ~= "" then
          Q.qtextPend[lastTurn] = true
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
        if Q.qtxt[k] ~= nil and Q.qtxt[k] ~= "" then sendText(k, valtext(Q.qtxt[k])) end
        return
      end
    end
    for k = 0, 15 do
      if Q.qvalPend[k] and tick - (Q.qvalAt[k] or -1000) >= 10 then sendFullValue(k) return end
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
  for i = 0, 15 do
    Q.qesc[i] = 1 -- fresh page entry: normal step size, no stale escalation
  end
  startQSweep()
end

local function resendQState()                         -- sendQState without the step-escalation reset
  -- a restarted E16 boots with empty name and text slots, and the one state
  -- push at its page switch can be lost (USB re-enumeration, a message gap).
  -- Nothing else would ever fill them: the E16 would fall back to its own
  -- "%" formatting. Re-push the state a few times after a page entry; do not
  -- touch Q.qesc here, a turn may already be escalating steps.
  startQSweep()
end

local function readQ(full)                              -- full: positions, names and texts of all 16
  local namesChanged = false
  -- the page prefix (see cutPrefix): every named slot's first
  -- word, lower-cased; only a page that shares ONE word on ALL named slots
  -- (at least two) strips it off the encoder labels
  local qraw, pfx, named = {}, nil, 0
  for i = 0, 15 do
    local q = ql(i)
    -- the property only, no GetTargetName fallback here: a flaky fallback
    -- source would make labels alternate and flood the bank-change log
    -- (sendFullName/qthemeKeys keep their fallback, the diagnostic decides)
    qraw[i] = tostring(getv(q and q.TargetName) or "")
    if qraw[i] ~= "" then
      named = named + 1
      local w = (qraw[i]:gsub("(%l)(%u)", "%1 %2"):match("^%s*(%S+)") or ""):lower()
      if pfx == nil then pfx = w elseif pfx ~= w then pfx = false end
    end
  end
  if named < 2 or pfx == nil or pfx == false then pfx = nil end
  for i = 0, 15 do
    local q = ql(i)                                  -- keep the local: a bare q hits the GLOBAL q (a
    -- function on the MPC, truthy!) and qval would crash indexing it on
    -- every FULL read
    local l = qlabel(pfx and cutPrefix(qraw[i], pfx) or qraw[i])
    if l ~= Q.qname[i] then
      -- a different bank is active: this is a different parameter, so the
      -- detected scale, escalation and debounce state of the old one are wrong
      Q.qname[i] = l; namesChanged = true
      log(string.format("Q-Link %d -> %s (bank change, scale state reset)", i + 1, l))
      Q.qmax[i] = nil; Q.qesc[i] = 1; Q.qlastp[i] = nil; Q.qpreS[i] = nil; Q.qacc[i] = 0; Q.qsnap[i] = nil
      Q.qabs[i] = nil; Q.qtgt[i] = nil; Q.qhold[i] = nil; Q.qknown[i] = nil; Q.qchk[i] = nil; Q.qclamp[i] = nil; Q.qkind[i] = nil
      Q.qbars[i] = nil; Q.qboff[i] = nil; Q.qcap[i] = nil; Q.qnorm[i] = nil; Q.qposp[i] = nil; Q.qsetp[i] = nil; Q.qnoop[i] = nil
      Q.qinrt[i] = nil; Q.qtwst[i] = nil; Q.qen2[i] = nil; Q.qen2p[i] = nil; Q.qen2t[i] = nil; Q.qen2o[i] = nil; Q.qen2x[i] = nil
      Q.qenum[i] = nil; Q.qbcAt[i] = tick
      Q.qkey[i] = nil; Q.qcolv[i] = nil
    end
    if full then
      Q.qtxt[i] = q and qval(q, i) or ""
      -- a bar text positions the ring too: GetPosition is unreliable for these
      -- (a stale position from the previous bank, or 0)
      local tb = tonumber(tostring(Q.qtxt[i]):match("Bar:%s*(%d+)"))
      if tb then
        Q.qp[i] = math.floor((tb - 1) / 127 * FULL + 0.5)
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

local function pollQ()
  for i = 0, 15 do
    local q = ql(i)
    local vs = q and qval(q, i) or ""
    -- multi-value enum detection: a parameter that ever shows a settled value
    -- text OTHER than on/off is not a boolean, even if one of its values IS
    -- "off" or "on" (the division enum 19:53: "16 ... 8/4, Off"). The boolean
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
        sendFullValue(i)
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
        sendFullValue(i)
        sendVal(i, Q.qp[i])
        Q.qbsend[i] = tick + 60
      end
    end
    -- continuous parameters: after a turn the E16's OWN window swallows the
    -- ring values, and without another text change nothing would ever push
    -- the settled position again -- the ring stayed one turn behind (12:31,
    -- TC strength). Refresh it every 5 ticks: two consecutive reads must
    -- agree (GetPosition can briefly report a wrong value), then it is
    -- re-pushed until it sticks. Loop, bar and boolean parameters drive
    -- their rings themselves.
    local lv = tostring(vs):gsub("^%s+", ""):gsub("%s+$", ""):lower()
    -- (a "Bar: n" text is text-anchored before its first detent too: Q.qkind/Q.qbars
    -- are nil until then, and GetPosition for those is exactly the stale junk
    -- the text is not allowed to consult -- the ring comes from the text)
    if tick % 5 == 0 and not Q.qkind[i] and not Q.qbars[i] and lv ~= "on" and lv ~= "off"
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
        Q.qp[i] = x
        sendVal(i, x)
        if not moving then Q.qbsend[i] = tick + 20 end
      end
      Q.qlastp[i] = x
    end
    if Q.qkind[i] and Q.qabs[i] then
      -- loop parameters: the model drives the target and the display. The MPC
      -- value text lags several changes behind our sets, so it is not
      -- consulted here at all.
      if tick - (Q.qkAt[i] or 0) >= 5 then
        Q.qkAt[i] = tick
        local pl = seqPulse(Q.qkind[i])
        local rp = pulsePos(Q.qkind[i], pl)
        if rp then
          -- no detent for a moment: settle the target on the model (this also
          -- picks up external changes made on the MPC screen)
          if tick - (Q.qevAt[i] or 0) > 8 then Q.qtgt[i] = rp end
          local b = pulseBar(Q.qkind[i], pl) or 1
          local tv = string.format("Bar: %d", b)
          if tv ~= Q.qtxt[i] then
            Q.qtxt[i] = tv
            local x = math.floor((b - 1) / 127 * FULL + 0.5)
            Q.qp[i] = x
            Q.qlastp[i] = x
            sendText(i, valtext(tv))
            sendFullValue(i)
            sendVal(i, x)
          end
          -- settled and idle: calibrate the pulses per bar once from the MPC
          -- text (default 3840 = 960 PPQ in 4/4); the divisibility check
          -- rejects lagged text
          local bar = tonumber(tostring(vs):match("Bar:%s*(%d+)"))
          if bar and bar > 1 and pl and pl > 0 and tick - (Q.qevAt[i] or 0) > 25
              and tick - (Q.qppbAt[i] or -1000) > 100 and pl % (bar - 1) == 0 then
            Q.qppbAt[i] = tick
            local cand = pl / (bar - 1)
            if cand >= 480 and cand <= 7680 and math.abs(cand - qppb) > 0.5 then
              qppb = cand
              log(string.format("pulses per bar calibrated: GetLoopStart %d at Bar %d -> %d", pl, bar, cand))
            end
          end
        end
      end
    elseif Q.qbars[i] and Q.qabs[i] then
      -- a text-anchored bar parameter (e.g. BARS): the MPC value text is its
      -- only truth, and it lags one to two changes behind during turns, so
      -- re-anchor only when the knob rests -- and calibrate the SetValue
      -- mapping only then too (during a turn the lag would fake an offset)
      if tick - (Q.qkAt[i] or 0) >= 5 then
        Q.qkAt[i] = tick
        local bar = tonumber(tostring(vs):match("Bar:%s*(%d+)"))
        if bar then
          local boff = Q.qboff[i] or 0
          local rp = bar - boff
          if tick - (Q.qevAt[i] or 0) > 8 then
            -- settled: does the applied bar match the target's bar? An exact
            -- off-by-one means the SetValue mapping is the other one
            -- (Bar = value + 1 vs Bar = value)
            local exp = math.floor((Q.qtgt[i] or rp) + 0.5) + boff
            if bar ~= exp and math.abs(bar - exp) == 1 and bar > 1 and (Q.qtgt[i] or rp) > 1 then
              Q.qboff[i] = boff == 0 and 1 or 0
              rp = bar - Q.qboff[i]
              log(string.format("Q-Link %d: SetValue mapping calibrated: bar = value %s 1", i + 1, Q.qboff[i] == 1 and "+" or "-"))
            end
            Q.qtgt[i] = rp    -- re-anchor on the settled truth (also external changes)
          end
          -- show the text truth only when settled: during a turn our own
          -- synthetic display is ahead of it and they would bounce
          local tv = string.format("Bar: %d", bar)
          if tick - (Q.qevAt[i] or 0) > 8 and tv ~= Q.qtxt[i] then
            Q.qtxt[i] = tv
            local x = math.floor((bar - 1) / 127 * FULL + 0.5)
            Q.qp[i] = x
            Q.qlastp[i] = x
            sendText(i, valtext(tv))
            sendFullValue(i)
            sendVal(i, x)
          end
        end
      end
    end
    -- our own fresh set may be on the display (qhold, or a known discrete
    -- param): the MPC's value text still catches up behind it and would
    -- briefly push the display the wrong way -- nothing below may run in
    -- that window
    local hold = (Q.qhold[i] or 0) + (Q.qknown[i] and 30 or 0) > tick
    if not hold and Q.qtxt[i] == nil then
      Q.qtxt[i] = vs
    elseif not hold and vs ~= Q.qtxt[i] then
      Q.qtxt[i] = vs
      -- the value text changed, so the last turn really moved the parameter:
      -- normal step size again, and no stale resend must escalate later
      Q.qesc[i] = 1
      Q.qresend[i] = nil
      if Q.qabs[i] then
        local _, rp = callm(q, "GetPosition")
        -- resync only when IDLE and on a big difference (external change on
        -- the MPC screen). During our own turn the anchored target already
        -- tracks the truth every detent, and this resync pulled Q.qtgt back to
        -- the LAGGING position on every text change -- the in-flight credit
        -- was stolen mid-turn (13:58: t jumped 51.5 -> 50.5, 124.5 -> 120.5),
        -- each hiccup cost detents and the knob needed more than one
        -- revolution for the range
        if type(rp) == "number" and tick - (Q.qevAt[i] or 0) > 15
            and math.abs(rp - (Q.qtgt[i] or rp)) > 3 then Q.qtgt[i] = rp end
      end
      sendText(i, valtext(vs))
      sendFullValue(i)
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
          x = math.floor((tb - 1) / 127 * FULL + 0.5)
          if x ~= Q.qp[i] then
            Q.qp[i] = x
            sendVal(i, x)
          end
        else
          x = boolpos(vs, qposition(i))
          -- a real value change: measure the ring travel it moved. A
          -- snapping (enum) parameter jumps whole values, far more than
          -- the ~one detent a continuous one travels per click -- qsnap
          -- keeps the smallest ever seen (the escalation gate reads it)
          local d = math.abs(x - (Q.qlastp[i] or x))
          if d > 0 and tick - (Q.qevAt[i] or -1000) < 60
              and (Q.qsnap[i] == nil or Q.qsnap[i] > d) then
            Q.qsnap[i] = d
          end
          if x == Q.qlastp[i] and x ~= Q.qp[i] then
            Q.qp[i] = x
            sendVal(i, x)
          end
        end
        Q.qlastp[i] = x
      end
    elseif not hold and Q.qresend[i] == tick then
      -- after a twist GetPosition lags one change: send the settled position
      -- (and the ring with it) even when the value text did not change again.
      local x = boolpos(vs, qposition(i))
      if x ~= Q.qpreS[i] then
        -- the twist moved: normal step size is enough again
        Q.qesc[i] = 1
        -- the realized travel feeds the enum detector (qsnap) too
        local d = math.abs(x - Q.qpreS[i])
        if d > 0 and (Q.qsnap[i] == nil or Q.qsnap[i] > d) then Q.qsnap[i] = d end
        if x == Q.qlastp[i] and x ~= Q.qp[i] then
          Q.qp[i] = x
          sendVal(i, x)
          sendFullValue(i)
        end
        Q.qlastp[i] = x
      else
        -- the twist moved nothing: a stepped parameter, make the steps bigger
        -- (but never because the knob sits at a range end: nothing can move
        -- there -- and never for zoom/scroll: their step is fixed, one
        -- revolution is the whole range, and a lag hiccup must neither triple
        -- the step (13:58) nor push the parameter toward the absolute mode)
        if Q.qcap[i] or Q.qnorm[i] then
          -- at a range end nothing can move (Q.qcap), and a zoom/scroll hiccup
          -- is almost always read lag: no escalation, and the log says
          -- what actually happened instead of a false escalation claim.
          -- A NUMERIC sentinel: the per-detent log gates do arithmetic with
          -- Q.qdbgl (math.abs(t - (Q.qdbgl[k] or -99))) -- a string here crashed
          -- applyQ on every later detent (13:06: scroll, zoom and BARS dead
          -- after a twist against the wall)
          if CFG.debug and Q.qdbgl[i] ~= -1 and qdbg < 300 then
            Q.qdbgl[i], Q.qdbgt[i] = -1, tick
            qdbg = qdbg + 1
            log(string.format("Q-Link %d: %s", i + 1,
                Q.qcap[i] and "at range end, twist ignored"
                    or "no movement (range end or lag), twist step unchanged"))
          end
        elseif (Q.qsnap[i] or 0) >= 2 * (FULL + 1) / 36 then
          -- a snapping (enum) parameter never escalates: on it one detent IS
          -- one whole value, the MPC only reports the new position late (or
          -- drops the detent mid-update). A false "no movement" here used to
          -- triple the step, and the next click then jumped three values at
          -- once (08:44: Osc Range 16' -> 2', Shape HalfSaw -> Square). The
          -- same detent retries on the next click instead, and the value
          -- text change resets the step on its own
          if CFG.debug and Q.qdbgl[i] ~= -1 and qdbg < 300 then
            Q.qdbgl[i], Q.qdbgt[i] = -1, tick
            qdbg = qdbg + 1
            log(string.format("Q-Link %d: snapping parameter, the step stays at one value", i + 1))
          end
        else
          Q.qesc[i] = math.min((Q.qesc[i] or 1) * 3, 24)
          if Q.qabs[i] then
            -- the MPC rejected our absolute target (clamped): follow it instead
            -- of drifting away from the real value
            local _, rp = callm(q, "GetPosition")
            if type(rp) == "number" then Q.qtgt[i] = rp end
          end
          if CFG.debug and qdbg < 300
              and (Q.qdbgl[i] ~= Q.qesc[i] or tick - (Q.qdbgt[i] or 0) > 10) then
            Q.qdbgl[i], Q.qdbgt[i] = Q.qesc[i], tick
            qdbg = qdbg + 1
            log(string.format("Q-Link %d: no movement, step escalation now %.1f/72 of range", i + 1, Q.qesc[i]))
          end
        end
      end
      Q.qresend[i] = nil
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
  if tick % 125 == 0 then                       -- constant heal: names, texts and rings re-push every 2.5 s,
    resendQState()                              -- so a lost burst self-repairs (invisible: identical texts do
  end                                           -- not flash, the E16 accepts ring values on the Q page)
  qsweepTick()                                  -- the state drip: one slot per tick
end

local function applyQ(k, x)                             -- x: turn in 1/8 steps, offset 8192
  if popupOpen() then return end
  if Q.qasg[k] == false then return end               -- an unassigned Q-Link: turning is quatsch, ignore
  local q = k < 16 and ql(k)
  if not q then return end
  local d8 = x - 8192
  Q.qevAt[k] = tick        -- a detent arrived: GetPosition values are real now (just lagging)
  -- Boolean Q-Links ("on"/"off"): turning toggles too, but only after a
  -- deliberate twist; a push (CC 127) toggles immediately.
  local vs = qval(q, k):gsub("^%s+", ""):gsub("%s+$", ""):lower()
  lastTurn = k
  -- zoom/scroll parameters are a class of their own (13:30): their SetValue is
  -- NORMALIZED 0..1, and they shall span their whole range in ONE E16
  -- revolution (36 detents) instead of two
  local tn0 = tostring(getv(q.TargetName) or ""):upper()
  Q.qnorm[k] = (tn0:find("SCROLL", 1, true) or tn0:find("ZOOM", 1, true)) and true or nil
  -- undetected scale (the knob rests at 0, GetPosition reports 0 and the
  -- detection cannot fire): assume the standard 0..127 scale, NOT mx=1 --
  -- a 1/72 step of one raw unit (0.0139) moves nothing, the escalation then
  -- switches to absolute SetValue mode and SetValue(1.0) on e.g. V-SC jumps
  -- it to 100% (its SetValue is normalized 0..1). A boolean's twist
  -- toggles once regardless of the amount, so 127 is safe there too.
  local mx = Q.qmax[k] or 127
  -- AUTO SCROLL (arrangement view): a three-value enum (Off/Follow/Page),
  -- inert to the step twists. A deliberate turn (32 units,
  -- like the booleans: four slow clicks, two coalesced pairs -- the
  -- field-approved feel, do not "fix" it) cycles it forward/backward via
  -- en2Action (the SetPosition bucket map); no step logic, no escalation
  -- and no absolute
  -- mode may run for it. This MUST come BEFORE the boolean branch: its "off"
  -- state would otherwise run the boolean path. The position never touches
  -- the ring directly: the text drives it (boolpos).
  if tn0:find("AUTO SCROLL", 1, true) and (vs == "follow" or vs == "page" or vs == "off") then
    Q.qen2[k] = true
    if tick - (Q.qaccAt[k] or 0) > 15 then Q.qacc[k] = 0 end
    Q.qaccAt[k] = tick
    Q.qacc[k] = (Q.qacc[k] or 0) + math.abs(d8)
    if Q.qacc[k] >= 32 and tick - (Q.lastTog[k] or -1000) >= 10 then
      Q.qacc[k] = 0
      Q.lastTog[k] = tick
      en2Action(k, q, vs, d8 < 0 and -1 or 1)
      sendFullName(k)
    end
    return
  end
  -- EV MODE (a THREE-value enum, DADSR/LOOP/ONE-SHOT): the generic step
  -- path would walk it at ONE VALUE PER CLICK, far too fast to land on the
  -- middle value. Like AUTO SCROLL and the booleans, a deliberate turn
  -- steps it: the clicks accumulate (one click = 8 units; a fast pair can
  -- coalesce into one 16 event, the account counts clicks, not events) and
  -- only the third click (24) lets ONE click's worth of twist through
  -- (d8 = +/-8 = one value). The swallowed clicks produce no twist at all,
  -- so the escalation below cannot grow on them. The name match is
  -- space-stripped and covers BOTH spellings: the RAW target name is
  -- "EnvMode1"-style, the title's "Ev Mode1" is the ABBREVIATED name
  -- (SUBS maps env/envelope -> "Ev") -- a future "EvMode" spelling would
  -- miss the ENVMODE match, so both run. The 10-tick debounce is the same
  -- the booleans and AUTO SCROLL have: a hard spin cannot rattle through
  -- the three values faster than the display can follow. AUTO SCROLL keeps
  -- its own two-click threshold above: it is field-proven as it is.
  local tnu = tn0:gsub("%s", "")
  if tnu:find("ENVMODE", 1, true) or tnu:find("EVMODE", 1, true) then
    if tick - (Q.qaccAt[k] or 0) > 15 then Q.qacc[k] = 0 end
    Q.qaccAt[k] = tick
    Q.qacc[k] = (Q.qacc[k] or 0) + math.abs(d8)
    if Q.qacc[k] >= 24 and tick - (Q.lastTog[k] or -1000) >= 10 then
      Q.qacc[k] = 0
      Q.lastTog[k] = tick
      d8 = d8 < 0 and -8 or 8
      if CFG.debug and qdbg < 300 then
        qdbg = qdbg + 1
        log(string.format("Q-Link %d (EV MODE): deliberate turn, one value step (%s)", k + 1, d8 > 0 and "+" or "-"))
      end
    else
      return
    end
  end
  -- booleans only: a multi-value enum can have "on"/"off" among its values
  -- (e.g. the division enum), its Q.qenum latch keeps the toggle away from
  -- it and lets the generic step path below walk its values instead (one
  -- detent = one value)
  if (vs == "on" or vs == "off") and not Q.qenum[k] then
    -- one click is 8 units on the wire, a FAST pair coalesces into a
    -- single d8=16 event inside one 20 ms tick, and turns seconds apart
    -- must not add
    -- up either: the threshold is 32 (two coalesced pairs, four slow
    -- clicks -- the field-approved feel, do not "fix" it), and a rest
    -- longer than 300 ms resets the account
    if tick - (Q.qaccAt[k] or 0) > 15 then Q.qacc[k] = 0 end
    Q.qaccAt[k] = tick
    Q.qacc[k] = (Q.qacc[k] or 0) + math.abs(d8)
    if Q.qacc[k] >= 32 and tick - (Q.lastTog[k] or -1000) >= 10 then
      Q.qacc[k] = 0
      Q.lastTog[k] = tick
      -- left = off, right = on, no wrapping: a deliberate turn
      -- only ever sets the direction's end value; turning towards the end the
      -- boolean already sits on is ignored (the same hard stop the enums and
      -- AUTO SCROLL have). The twist stays inside the range, so the MPC's
      -- wrap-at-the-ends can never flip it behind our back.
      if (d8 > 0 and vs == "off") or (d8 < 0 and vs == "on") then
        local nv = d8 < 0 and "off" or "on"
        -- Twist over the whole range clamps at the end, which survives
        -- GetPosition lagging one change behind.
        callm(q, "Touch")
        callm(q, "Twist", d8 < 0 and -mx or mx)
        Q.qresend[k] = tick + 5
        sendBoolState(k, nv) -- the new state at once, not the lagged MPC text
        if CFG.debug and qdbg < 300 then
          qdbg = qdbg + 1
          log(string.format("Q-Link %d: turn sets boolean %s -> %s", k + 1, vs, nv))
        end
      elseif CFG.debug and qdbg < 300 then
        qdbg = qdbg + 1
        log(string.format("Q-Link %d: boolean at [%s], twist towards it ignored", k + 1, vs))
      end
    end
    return
  end
  local _, pos = callm(q, "GetPosition")
  pos = type(pos) == "number" and pos or 0
  -- Q.qesc: the step escalation for discrete parameters (e.g. loop start/end in
  -- bars), sticky per Q-Link. If a twist moved nothing, the next steps get
  -- 3x bigger, up to 1/3 of the range per detent.
  -- one E16 revolution is 36 detents, and QSTEPS is 36 now too: EVERY
  -- parameter spans its whole range in one turn, zoom/scroll
  -- lost their special meaning (both are 36) but keep their own mode below
  local nst = QSTEPS
  -- PLAYHEAD deliberately stays on the range mapping too -- its
  -- window IS the whole 0..127 range for the current sequence. The endless
  -- bar parameters (LOOP START/END, BARS) keep their own +1-per-detent
  -- absolute paths above. A 1-raw-unit-per-detent special case for PLAYHEAD
  -- is the known alternative if the field feel says otherwise.
  local step = mx / nst * (Q.qesc[k] or 1)
  local target = math.max(0, math.min(mx, pos + d8 / 8 * step))
  -- a twist into a range end cannot move anything by design: that is not a
  -- swallowed step, and the escalation must not grow on it (it would push a
  -- boundary into a pointless absolute mode, 12:26: TC strength at 100%)
  Q.qcap[k] = (d8 > 0 and pos >= mx - 0.001) or (d8 < 0 and pos <= 0.001) or nil
  -- escalation >= 3 means plain twists are being swallowed (e.g. loop start):
  -- switch this Q-Link to absolute SetValue mode for good. We track our own
  -- target there, because GetPosition lags one change behind.
  if not Q.qabs[k] then
    local tn = tostring(getv(q.TargetName) or ""):upper()
    if tn:find("LOOP START", 1, true) or tn:find("LOOP END", 1, true) then
      -- known discrete clamped parameters: go absolute right away, no detent lost
      Q.qabs[k] = true
      Q.qknown[k] = true -- 1 raw unit = 1 bar, we can predict the display
      Q.qkind[k] = tn:find("LOOP START", 1, true) and "start" or "end"
      Q.qmax[k] = 127 -- the loop parameters span Bars 1..128 (position 0..127):
                    -- the detected scale can still be unset after a bank
                    -- change (knob at 0) and must not cap the target to 1
      -- start from the truth, not from the lagged knob position (which can be
      -- a stale value from before the bank switch): the settled value text
      -- first, then the model pulse, then the position as the last resort
      local vs0 = tostring(qval(q, k)):gsub("^%s+", ""):gsub("%s+$", "")
      local b0 = tonumber(vs0:match("Bar:%s*(%d+)"))
      local p0 = seqPulse(Q.qkind[k])
      if b0 then
        Q.qtgt[k] = b0 - 1
      elseif p0 then
        Q.qtgt[k] = pulsePos(Q.qkind[k], p0)
      else
        Q.qtgt[k] = pos
      end
      Q.qchk[k] = Q.qtgt[k]
      log(string.format("Q-Link %d (%s): loop parameter, absolute SetValue mode from Bar %d (text [%s], model pulse %s)",
          k + 1, tn, math.floor(Q.qtgt[k] + 0.5) + 1, vs0, tostring(p0)))
    elseif tonumber(tostring(qval(q, k)):match("Bar:%s*(%d+)")) then
      -- another bar-valued parameter (e.g. BARS): no model getter for it, so
      -- the MPC value text is the anchor. GetPosition is useless here (it
      -- reported a stale position from the previous bank at Bar 126), and
      -- the generic escalation below would engage absolute mode at that
      -- garbage -- SetValue(1) then truncated the value to Bar 1.
      Q.qabs[k] = true
      Q.qbars[k] = true
      Q.qboff[k] = 0        -- observed 12:25: SetValue(1) -> Bar 1, so Bar = value; calibrated from the settled text
      Q.qmax[k] = 127       -- never the mx=1 fallback: it clamped every target to 1
      local b0 = tonumber(tostring(qval(q, k)):match("Bar:%s*(%d+)"))
      Q.qtgt[k] = math.max(0, b0 - Q.qboff[k])
      log(string.format("Q-Link %d (%s): bar parameter, text-anchored absolute mode from Bar %d",
          k + 1, tn, b0))
    elseif tn:find("HORIZONTAL SCROLL", 1, true) then
      -- ONLY H-SC takes SetPosition mode: it is Twist-inert (13:50) and its
      -- SetPosition applies promptly. The zoom/scroll siblings must NOT: the
      -- MPC applies their SetPosition in heavy BATCHES (14:23: V-ZO position
      -- frozen at 11 for five detents, then +14 in one burst = several zoom
      -- levels at once -- smooth on the first detents while the queue is
      -- empty, stuttering once it backs up). Their Twist by contrast applies
      -- ONE zoom level per detent, monotonic (14:12: +4 per detent, clean
      -- full sweep) -- they stay on the twist path below, protected by the
      -- 14:15 rules: fixed step mx/36, no escalation, no generic absolute.
      Q.qabs[k] = true
      Q.qsetp[k] = true
      Q.qmax[k] = 127
      Q.qinrt[k] = true -- Twist-inert by design: this one may never revert
      -- anchor from the settled percent text (GetPosition can be stale after
      -- a bank change, the 12:25 lesson), the position only as the last
      -- resort; if the two disagree, force-sync the position to the truth
      local pct0 = tonumber(tostring(qval(q, k)):match("(%d+)%%"))
      Q.qtgt[k] = pct0 and pct0 / 100 * 127 or pos
      if math.abs(pos - Q.qtgt[k]) > 2 then callm(q, "SetPosition", Q.qtgt[k]) end
      log(string.format("Q-Link %d (%s): inert parameter, SetPosition mode from %.2f",
          k + 1, tn, Q.qtgt[k]))
    end
  end
  -- zoom/scroll NEVER take the GENERIC absolute mode: their SetValue is
  -- normalized and was only ever dangerous (13:16 V-SC), and every false
  -- engagement has hiccuped a turn (13:50, 13:58). Only H-SC engages BY NAME
  -- above, straight into SetPosition; the zoom/scroll siblings stay on
  -- Twist (their SetPosition is batched by the MPC, 14:23). This generic
  -- switch stays as the safety net for the remaining parameters
  -- (PLAY, TC STRENGTH, ...).
  if not Q.qabs[k] and not Q.qnorm[k] and (Q.qesc[k] or 1) >= 9 then
    -- TWO no-movement events (Q.qesc 3, then 9): a single settled read can lag
    -- behind during fast turning (13:58: H-ZO went absolute off ONE hiccup
    -- while its twists were moving perfectly) -- one false negative must not
    -- switch modes
    Q.qabs[k] = true
    Q.qesc[k] = 1 -- start the absolute mode with the normal step
    Q.qtgt[k] = pos
    Q.qnoop[k] = nil
    log(string.format("Q-Link %d: twists unreliable, switching to absolute SetValue mode at %.4f", k + 1, pos))
  end
  if Q.qabs[k] then
    if Q.qtgt[k] == nil then Q.qtgt[k] = pos end
    if Q.qkind[k] or Q.qbars[k] then
      -- loop and other bar parameters, anchored targets: the MPC applies our
      -- sets with a delay of one to two turn events, so a free-running target
      -- races past the truth at a boundary and every lagging read then looks
      -- like a clamp (false clamps, bouncing display). Instead the truth
      -- anchors the target on every detent: sets not yet visible in it count
      -- as in flight, up to a small credit. The target stops at a boundary by
      -- itself, turning back works on the first detent, and no clamp
      -- detection is needed at all. The anchor is the sequencer model for the
      -- loop parameters and the MPC value text for the others (BARS).
      Q.qevAt[k] = tick
      local rp
      if Q.qkind[k] then
        rp = pulsePos(Q.qkind[k], seqPulse(Q.qkind[k]))   -- the model does not lag behind turns
      else
        local bar = tonumber(tostring(qval(q, k)):match("Bar:%s*(%d+)"))
        rp = bar and (bar - (Q.qboff[k] or 0)) or nil   -- the text lags a little, like the model
      end
      if not rp then rp = Q.qtgt[k] end
      local inflight = math.max(0, math.min((Q.qtgt[k] or rp) - rp, 2))
      local t = rp + d8 / 8 * (Q.qesc[k] or 1) + inflight
      if t < 0 then t = 0 end
      local mxq = Q.qmax[k] or mx   -- detected at the engage, 127 for 0..127 scales
      if t > mxq then t = mxq end
      -- the loop end bounds the loop start (observed maximum: 2 bars below it)
      if Q.qkind[k] == "start" then
        local el = seqPulse("end")
        if el then
          local cap = (pulseBar("end", el) or 130) - 3
          if t > cap then t = cap end
        end
      end
      local noop = math.abs(t - (Q.qtgt[k] or t)) < 0.25   -- nothing new to send
      Q.qtgt[k] = t
      if not noop then
        callm(q, "Touch")
        callm(q, "SetValue", t)
      end
      sendFullName(k)
      -- the display: what the model really holds for the loop parameters (it
      -- can neither overshoot a boundary nor bounce), the target bar for the
      -- text-anchored ones (the text catches up within one to two changes)
      local b
      if Q.qkind[k] then
        local p2 = seqPulse(Q.qkind[k])
        b = p2 and pulseBar(Q.qkind[k], p2) or math.floor(t + 0.5) + 1
      else
        b = math.max(1, math.floor(t + 0.5) + (Q.qboff[k] or 0))
      end
      local tv = string.format("Bar: %d", b)
      Q.qtxt[k] = tv
      Q.qp[k] = math.floor((b - 1) / 127 * FULL + 0.5)
      Q.qlastp[k] = Q.qp[k]
      sendText(k, valtext(tv))
      sendFullValue(k)
      sendVal(k, Q.qp[k])
      -- LOG-DIÄT: the loop parameters are verified (per-detent trace only
      -- with CFG.trace); the text-anchored ones are new and log under
      -- CFG.debug, rate-limited
      if (Q.qbars[k] and CFG.debug and qdbg < 300 or CFG.trace)
          and (math.abs(t - (Q.qdbgl[k] or -99)) > 0.25 or tick - (Q.qdbgt[k] or 0) > 10) then
        Q.qdbgt[k] = tick
        Q.qdbgl[k] = t
        if Q.qbars[k] then qdbg = qdbg + 1 end
        log(string.format("Q-Link %d: set -> %.1f (d8=%d%s); %s = Bar %s",
            k + 1, t, d8, noop and ", noop" or "", Q.qkind[k] and "model" or "target", tostring(b)))
      end
      return
    end
    -- GENERIC ABSOLUTE PATH: GetPosition lags one to two changes behind (on
    -- H-SC even 2-3 detents mid-turn, 14:19), so the target FREE-RUNS with
    -- the knob but stays inside a CORRIDOR around the lagging position read:
    -- full speed in both directions, yet a wall, a rejected set or an inert
    -- parameter pins it at the corridor edge -- the target freezes and the
    -- noop below goes quiet, no clamp probe. (The old anchor-plus-credit
    -- only compensated ASCENDING lag: descending H-SC ran at ~60% with a
    -- frozen noop detent every other detent and "at range end" spam in the
    -- middle of the range, and the accumulated false noops even reverted
    -- V-ZO to Twist although its SetPosition works, 14:19.)
    local _, rp = callm(q, "GetPosition")
    if type(rp) ~= "number" then rp = Q.qtgt[k] or 0 end
    -- the SetPosition probe from below moved it: SetPosition works where
    -- SetValue is rejected, use it as this Q-Link's set path from now on
    if Q.qposp[k] and rp ~= (Q.qchk[k] or -999) and tick - Q.qposp[k] < 25 then
      Q.qsetp[k] = true
      Q.qposp[k] = nil
    end
    Q.qchk[k] = rp
    -- raw units per detent: the SAME step as the twist path (one revolution =
    -- the whole range for zoom/scroll), escalated Q.qesc only for the others
    local rstep = Q.qnorm[k] and mx / 36 or (Q.qesc[k] or 1)
    local t = (Q.qtgt[k] or rp) + d8 / 8 * rstep
    local cor = 4 * rstep
    if t > rp + cor then t = rp + cor end
    if t < rp - cor then t = rp - cor end
    if t < 0 then t = 0 end
    local mxq = Q.qmax[k] or mx
    if t > mxq then t = mxq end
    local noop = math.abs(t - (Q.qtgt[k] or t)) < 0.25
    Q.qtgt[k] = t
    if noop then
      Q.qnoop[k] = (Q.qnoop[k] or 0) + 1
      -- SetPosition turned out INERT on this zoom/scroll parameter (it moves
      -- H-SC but maybe not all of its siblings): three frozen detents
      -- strictly inside the range -> permanently back to Twist, the working
      -- (if laggy) path. Never for H-SC: it is Twist-inert by design
      -- (Q.qinrt), reverting it would kill the knob.
      if Q.qsetp[k] and Q.qnorm[k] and not Q.qinrt[k] and Q.qnoop[k] >= 3
          and t > 0.25 and t < mxq - 0.25 then
        Q.qabs[k] = nil
        Q.qsetp[k] = nil
        Q.qtgt[k] = nil
        Q.qnoop[k] = nil
        Q.qtwst[k] = true
        log(string.format("Q-Link %d: SetPosition inert, back to Twist mode", k + 1))
        return
      end
      -- THREE frozen detents strictly inside the range are the signature of
      -- rejected sets (an inert parameter like H-SC), never a wall: probe
      -- SetPosition once. A single frozen detent can be lag jitter mid-turn
      -- (13:58: a spurious probe fired on H-ZO at 75 because the old resync
      -- had frozen the target) -- it must not fire the probe and jump.
      if not Q.qsetp[k] and not Q.qposp[k] and Q.qnoop[k] >= 3
          and t > 0.25 and t < mxq - 0.25 then
        Q.qposp[k] = tick
        Q.qnoop[k] = nil
        local pt = rp + d8 / 8 * rstep * 4
        callm(q, "SetPosition", pt)
        Q.qtgt[k] = pt
        log(string.format("Q-Link %d: SetValue rejected, SetPosition probe -> %.2f", k + 1, pt))
        return
      end
      -- at a wall or on an inert parameter: one log line, no set spam
      if CFG.debug and Q.qdbgl[k] ~= -1 and qdbg < 300 then
        Q.qdbgl[k], Q.qdbgt[k] = -1, tick
        qdbg = qdbg + 1
        log(string.format("Q-Link %d: at range end, twist ignored", k + 1))
      end
      return
    end
    Q.qnoop[k] = nil
    callm(q, "Touch")
    -- zoom/scroll SetValues are NORMALIZED 0..1 (13:16: V-SC jumped to 100%
    -- and STUCK there: every later target was still > 1, clamped to max);
    -- SetPosition is the raw path, working where SetValue is rejected
    if Q.qsetp[k] then
      callm(q, "SetPosition", t)
    else
      callm(q, "SetValue", Q.qnorm[k] and t / mxq or t)
    end
    sendFullName(k)
    Q.qresend[k] = tick + 5
    -- LOG-DIÄT: one line per real change (or every 200 ms), not per detent
    if CFG.debug and qdbg < 300 and (math.abs(t - (Q.qdbgl[k] or -99)) > 0.25 or tick - (Q.qdbgt[k] or 0) > 10) then
      Q.qdbgt[k] = tick
      Q.qdbgl[k] = t
      qdbg = qdbg + 1
      local _, gp = callm(q, "GetPosition")
      log(string.format("Q-Link %d: absolute set -> %.4f (d8=%d, rstep=%.2f); MPC now: pos=%s value=[%s]",
          k + 1, t, d8, rstep, tostring(gp), qval(q, k)))
    end
    return
  end
  Q.qpreS[k] = Q.qp[k] or 0
  callm(q, "Touch")
  callm(q, "Twist", target - pos)
  Q.qresend[k] = tick + 5
  sendFullName(k)
  -- LOG-DIÄT: one line per real change (or every 200 ms), not per detent
  if CFG.debug and qdbg < 300 and (math.abs(target - (Q.qdbgl[k] or -99)) > 0.25 or tick - (Q.qdbgt[k] or 0) > 10) then
    Q.qdbgt[k] = tick
    Q.qdbgl[k] = target
    qdbg = qdbg + 1
    local _, after = callm(q, "GetPosition")
    log(string.format("Q-Link %d: d=%d/8 steps, position %.4f -> target %.4f (Twist %.4f, esc %.1f); GetPosition now %s, value text [%s]",
        k + 1, d8, pos, target, target - pos, Q.qesc[k] or 1, tostring(after), qval(q, k)))
  end
end

local function applyToggle(k)                           -- an E16 encoder push on the Q page: toggle a boolean
  if popupOpen() then return end
  if type(k) ~= "number" or k < 0 or k > 15 then return end
  if Q.qasg[k] == false then return end               -- an unassigned Q-Link: a push is quatsch too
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
  -- (division enum 19:53). Push is a no-op on such parameters.
  if Q.qenum[k] then
    if CFG.debug and qdbg < 300 then
      qdbg = qdbg + 1
      log(string.format("Q-Link %d: push ignored (multi-value parameter)", k + 1))
    end
    return
  end
  -- same fallback as the turn path (applyQ): Q.qmax is nil right after a bank
  -- change, and a Twist of just 1 cannot cross a boolean's value bucket --
  -- only a whole-range twist reliably clamps at the far end and flips it
  local mx = Q.qmax[k] or 127
  -- Twist over the whole range clamps at the end, which survives GetPosition
  -- lagging one change behind.
  callm(q, "Touch")
  callm(q, "Twist", vs == "on" and -mx or mx)
  Q.qresend[k] = tick + 5
  -- show the new state at once instead of waiting for the MPC's lagged value
  -- text: slot, title and ring come from the state we just set
  sendBoolState(k, vs == "on" and "off" or "on")
  if CFG.debug and qdbg < 300 then
    qdbg = qdbg + 1
    log(string.format("Q-Link %d: push toggles boolean %s -> %s", k + 1, vs, vs == "on" and "off" or "on"))
  end
  sendFullName(k)
end

local function readValues()                          -- true if any of the 16 values changed
  if cur == QPAGE then return false end
  local changed = false
  local name = PAGES[cur]
  if not name or name == "" then return false end
  for i = 0, 15 do
    local x = q(getv(prop(i, name)))
    if x ~= last[i] then last[i] = x; changed = true end
  end
  return changed
end

local function readNames()
  local changed = false
  for i = 0, 15 do
    local l = label(getv(prop(i, "Name")))
    local c = trackColour(i)
    if l ~= names[i] or c ~= cols[i] then
      if c ~= cols[i] then
        log(string.format("track %d colour #%06X", i + 1, c))
      end
      names[i], cols[i] = l, c
      changed = true
    end
  end
  return changed
end

local function sendState()                           -- the current page, as CC value/name/colour/text
  if cur == QPAGE then sendQState() return end
  if cur == FREEPAGE then return end   -- free page: nothing to show
  for i = 0, 15 do
    sendVal(i, last[i] or 0)
    sendName(i, names[i] or "    ")
    local c = cols[i] or DEFCOL
    cc(i, CCR0,     ((c >> 16) & 255) >> 1)
    cc(i, CCR0 + 1, ((c >> 8)  & 255) >> 1)
    cc(i, CCR0 + 2, (c & 255) >> 1)
  end
end

local function refresh()                             -- read everything the current page shows and send it
  if cur == QPAGE then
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
  if cur == QPAGE then qsN, qsNext = 3, tick + 100 end   -- re-push the Q-page state a few times
end

local function sendValues()
  if cur == QPAGE then return end
  for i = 0, 15 do sendVal(i, last[i] or 0) end
end

local SETTER = { Pan = "SetPan", Send1 = "SetSend1", Send2 = "SetSend2", Send3 = "SetSend3", Send4 = "SetSend4" }
local dbg, dbgMsg = 0, 0

local function track(k)
  local ok, t = pcall(function() return mpc.tracks.normalTracks[k] end)
  if ok then return t end
  return nil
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
  local name = PAGES[cur]
  if not name or name == "" or cur == QPAGE or cur == FREEPAGE then return end
  local pr = write(k, name, x / FULL)
  if pr then last[k] = q(getv(pr)) end   -- the read-back is what the MPC really holds: no echo
end

-- ---------------------------------------------------------------- receive

function S.HandleMIDICC(ch, ccnum, value)          -- verified signature: (channel, cc, value)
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
        cur = page
        if newPage then refresh() end
      end
      return
    elseif ccnum == CCBEAT then
      if not connected then
        connected = true
        refresh()
        log("E16 connected, page " .. cur)
      end
      return
    elseif ccnum == CCPRESS then
      if cur == QPAGE then applyToggle(value) end
      return
    end
  end
  if not connected then return end
  if ccnum == CCHI then
    vhi[ch] = value
  elseif ccnum == CCLO then
    local x = ((vhi[ch] or 0) << 7) | value
    if cur == QPAGE then
      applyQ(ch, x)
    else
      applySet(ch, x)
    end
  end
end

function S.HandleTimer()
  tick = tick + 1
  wireCC = 0                                   -- a new timer callback: the wire is empty again
  local ok, err = pcall(function()
    if connected and tick - seen > CFG.timeout then
      connected = false
      log("E16 gone")
    end
    if CFG.debug and tick % 500 == 0 then              -- LOG-DIÄT: heartbeat only every 10 s
      log(string.format("link: connected=%s page=%d sent=%d failed=%d", tostring(connected), cur, sent, sentFail))
    end
    if not connected then return end
    if tick % 50 == 0 then cc(15, CCBEAT, 1) end    -- keepalive: resets the E16's "NO MPC" idle alarm (on the
    -- Q page nothing else is sent while idle); a dead output port now shows as
    -- a permanent NO MPC instead of a healthy-looking link
    if cur == QPAGE then pollQ() return end
    if cur == FREEPAGE then return end
    local changed = readValues()
    if tick % 25 == 0 then                              -- twice a second: names and colours, and a resync of the values
      if readNames() then sendState() else sendValues() end
    elseif changed then
      sendValues()
    end
  end)
  if not ok then log("timer error: " .. tostring(err)) end
end

function S.OnLoad(...)
  if loaded then return end                            -- OnLoad can run more than once
  loaded = true
  local m = S.mappings and S.mappings.script
  -- only registered CCs reach HandleMIDICC: channels 0..15 for CC 0..8, 10, 11
  -- (names, colour, page 4 value text, value halves), channel 15 for CC 96..100
  -- (flash, page, heartbeat). 181 native calls, about half a second at ~2.9 ms each.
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
    callm(m, "AddCCToScript", 15, CCPRESS)       -- the encoder push (boolean toggle)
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
  log("mixer v2.0 V90 (protocol v3, CC only; EV MODE 3-click gate, positional Q-Link colours, uniform 13-CC drips, streams ONLY on an empty wire) loaded; waiting for the E16 (heartbeat)")
end

function S.OnUnload(...)
  if S.timer then callm(S.timer, "Stop") end
end
