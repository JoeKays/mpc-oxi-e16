-- mock_mpc.lua — a mock of the MPC Lua API surface OXIE16.lua touches.
-- Everything the script may reach is provided here; the harness loads the
-- script with a sandbox env (harness.loadenv), so a missing mock is an error,
-- never a silent pass.
--
-- v1.4.0: ONE coordinate space, counted BOTTOM-UP from the bottom-left knob.
-- E16 channel i == API index i == Q-Link i == qlinks[i] == tracks[i]; the
-- encoder ids and LED chains run bottom-up on the stock launcher and the
-- scene mirrors the top-down display cells itself, so the old EROT rotation
-- is gone and QROT is the identity {0..15}. The tests key qlinks and tracks
-- by that same bottom-left-is-zero index.

-- Load with:  local M = (assert(loadfile "mock_mpc.lua"))(H)
local H = assert(..., "pass the harness table")

local M = {}
M.QROT = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }  -- v1.4.0 identity: bottom-left = 0, the grid mirror is scene-side

-- a Q-Link mock: property OBJECTS ({value = ...}) like the device exposes
-- them (the script reads q.TargetName.value via its getv helper), plus the
-- functions the script calls. Call counts let the tests prove that
-- unassigned Q-Links are never written to.
function M.qlink(o)
  o = o or {}
  local q = {}
  q.TargetName = { value = o.name or "" }
  q.ValueString = { value = o.text or "" }
  q.GetTargetName = function() return o.name or "" end
  q.GetValueString = function() return o.text or "" end
  q.GetPosition = function() return o.pos or 0 end
  q.Touch = function() q.ntouch = (q.ntouch or 0) + 1 return true end
  q.Twist = function(d)
    q.twists = q.twists or {}
    q.twists[#q.twists + 1] = d
    -- follow = true moves the position with the twist, like the real device.
    -- The static default is deliberate: pollQ's post-twist verification sees
    -- "no movement" and escalates the step into absolute mode, so a test
    -- that twists and keeps ticking needs follow = true.
    if o.follow then
      o.pos = math.max(0, math.min(127, (o.pos or 0) + d))
    end
    return true
  end
  q.SetPosition = function(p)
    q.setps = q.setps or {}
    q.setps[#q.setps + 1] = p
    return true
  end
  q.SetValue = function(v)
    q.setvs = q.setvs or {}
    q.setvs[#q.setvs + 1] = v
    return true
  end
  -- NATIVE BINDING (v1.1.1): AddInfiniteCCToQLink binds an E16 channel's
  -- CC 11 to this slot and the MPC engine applies the delta itself. nat(d)
  -- is that native application: the position moves 1:1 on the 128 ring
  -- scale, clamped like the device; the texts stay the device's own -- a
  -- test updates them via its spec's natext(q, o) the way the device would.
  q.nat = function(d)
    o.pos = math.max(0, math.min(127, (o.pos or 0) + d))
    if o.natext then o.natext(q, o) end
    return true
  end
  -- enum mode (o.grid = number of values, o.texts = their value texts):
  -- the MPC snaps an enum's knob to whole values and one hardware detent
  -- (127/36 of the position range) turns exactly ONE value, however big
  -- the twist delta is (the 08:44 field log: Twist 3.53 -> one value, an
  -- escalated Twist 10.58 -> three values). The twist unit scales with
  -- the sequence length (V106: v units = v*1296/(127*S) values, o.seqBars
  -- in bars); the default 36 keeps the historical enum calibration exactly
  -- (36/127 = 1296/(127*36)). o.stuckAfter = K: only the first K twists
  -- apply, later ones are recorded but dropped -- the device loses a
  -- detent while its state is mid-update, and pollQ's +5-tick verification
  -- then sees "no movement".
  if o.grid then
    local n = o.grid
    local idx = math.floor((o.pos or 0) / 127 * (n - 1) + 0.5)
    local applied = 0
    q.GetPosition = function() return idx * 127 / (n - 1) end
    q.GetValueString = function() return o.texts[idx + 1] or o.text or "" end
    q.ValueString = nil          -- qval prefers the property: keep it off the dynamic func
    q.Twist = function(d)
      q.twists = q.twists or {}
      q.twists[#q.twists + 1] = d
      applied = applied + 1
      if o.stuckAfter == nil or applied <= o.stuckAfter then
        idx = math.max(0, math.min(n - 1,
            idx + math.floor(d * 1296 / (127 * (o.seqBars or 36)) + 0.5)))
      end
      return true
    end
    -- an enum whose SetValue is the LATTICE INDEX, 0-based (CURRENT
    -- TRACK: the 11:50/12:01 field logs -- the lattice is the WHOLE
    -- mixer channel list, tracks + 8 submixes + 4 returns + 16
    -- masters + the main out pair on top, so grid = tracks + 29, value
    -- N = mixer channel N+1) snaps the index straight to it, like the
    -- real device
    q.SetValue = function(v)
      q.setvs = q.setvs or {}
      q.setvs[#q.setvs + 1] = v
      idx = math.max(0, math.min(n - 1, math.floor(v + 0.5)))
      return true
    end
  end
  -- playhead mode (o.playhead): the position is TICKS on the 24-tick text
  -- grid -- the real device's [bar : beat : tick] text only ever shows
  -- 24-tick steps (96 per beat, 384 per bar). The twist unit is the
  -- 10:50/10:51 field law: ONE UNIT = 24 TICKS = 1/16 BAR AT ANY
  -- SEQUENCE LENGTH (at BARS 126 the 43.9012 coarse moved 1,056 =
  -- 44 units, at BARS 1489 the 661.78 moved 15,888 = 662 units, and
  -- the S-scaled V108 beat 3.0868 landed on 3 units = 72 ticks) --
  -- the S-scaled unit and the 163-bar cap of V104-V108 were analysis
  -- artifacts. The 0..127 read spans the SEQUENCE (position 127 =
  -- [S:4:72] at every length, 10:50: BARS 126 too), not the 128-bar
  -- timeline. GetPosition returns the scaled position over the whole
  -- sequence. o.ticks0 sets the start.
  if o.playhead then
    local S = o.seqBars or 126
    local unit = 24                -- ticks per twist unit (1/16 bar, flat)
    local hi = S * 384 - 24
    local ticks = o.ticks0 or 0
    q.GetPosition = function()
      return math.min(127, math.floor(ticks * 127 / hi))
    end
    q.GetValueString = function()
      local off = ticks % 384
      return string.format("%d : %d : %02d",
          math.floor(ticks / 384) + 1, math.floor(off / 96) + 1, off % 96)
    end
    q.ValueString = nil          -- qval prefers the property: keep it off
    q.Twist = function(d)
      q.twists = q.twists or {}
      q.twists[#q.twists + 1] = d
      ticks = ticks + d * unit
      ticks = math.max(0, math.min(hi,
          math.floor(ticks / 24 + 0.5) * 24))
      return true
    end
  end
  return q
end

function M.track(name, vol, colour, typ)
  typ = typ or "Drum"
  local t = {}
  t.Name = { value = name }
  t.Type = { value = typ }
  t.Volume = { value = vol }
  t.Pan = { value = 0.5 }
  t.Mute = { value = false }        -- boolean on the real API (dump: type=boolean)
  t.Colour = { value = colour }
  -- returns ("Send") and outputs ("Output") have no sends on the device
  -- (09.12. field info); every other type keeps them
  if typ ~= "Send" and typ ~= "Output" then
    for s = 1, 4 do t["Send" .. s] = { value = 0.0 } end
  end
  t.SetPan = function(x)
    t.nsetpan = (t.nsetpan or 0) + 1
    t.lastpan = x
    t.Pan.value = x
    return true
  end
  t.GetPan = function() return t.Pan.value end
  t.SetMute = function(x)          -- v1.4.5: the VOL-page press toggles the mute
    t.nsetmute = (t.nsetmute or 0) + 1
    t.lastmute = x
    t.Mute.value = x == true or x == 1
    return true
  end
  t.GetMute = function() return t.Mute.value end
  if typ ~= "Send" and typ ~= "Output" then
    for s = 1, 4 do
      t["SetSend" .. s] = function(x)
        t["nsetsend" .. s] = (t["nsetsend" .. s] or 0) + 1   -- v1.4.8: the SND-page press toggles 0 <-> 100%
        t["lastsend" .. s] = x
        t["Send" .. s].value = x
        return true
      end
      t["GetSend" .. s] = function() return t["Send" .. s].value end
    end
  end
  t.GetVolume = function() return t.Volume.value end
  return t
end

-- M.new{ qlinks = {[phys]=spec,...}, tracks = {t,...}, colour = 0x40E080 }
function M.new(cfg)
  cfg = cfg or {}
  local m = {}
  m.out = {}        -- every SendMIDICC: {ch=, num=, val=, port=}
  m.regs = {}       -- AddCCToScript registrations: {ch, num}
  m.logs = {}       -- captured print output
  m.tickccmax = 0   -- most CCs inside a single HandleTimer call
  m.bindops = {}   -- AddInfiniteCCToQLink/Remove: {op=, ch=, cc=, idx=}
  m.bindfail = {}  -- [ch] = true: the mapping call for this channel fails
  m.bound = {}     -- the current bindings: [ch] = physical Q-Link index

  local env = H.loadenv()
  env.print = function(s) m.logs[#m.logs + 1] = tostring(s) end
  m.env = env

  -- Q-Links, keyed by PHYSICAL index (defaults: 16 unassigned)
  local qlinks = {}
  for p = 0, 15 do qlinks[p] = cfg.qlinks and cfg.qlinks[p] or M.qlink() end
  m.qlinks = qlinks
  m.qlink = function(phys) return qlinks[phys] end

  -- cfg.ntracks: how many normalTracks slots EXIST (the rest stay nil,
  -- like the real mixer's unused slots -- V112: the CURRENT TRACK
  -- channel count walks exactly the existing ones, e.g. the user's 14
  -- tracks + 8 submixes + 4 returns + 16 masters = 42 channels).
  -- v1.4.3: masterTracks is a TYPED, PROJECT-DEPENDENT list (open-mpc
  -- api-reference: 0..127 with GetCount; the 09.12. field finding: with 27
  -- normal tracks the fixed v1.4.1 indices put the LAST TRACKS where the
  -- outputs were expected), so bank B resolves BY TYPE. The fixed counts on
  -- the device (09.12. field info): 8 submixes, 4 returns, 16 master/output
  -- tracks. The default layout mirrors them (0..7 submixes, 8..11 returns,
  -- 12..27 the 16 outputs Out 1/2..31/32); cfg.masters overrides slot i with masters[i + 1] and
  -- may hand in ANY layout, spilled-in normal tracks included. GetCount
  -- reports the contiguous slot count like the device; cfg.nocount omits
  -- it so a test can exercise the scan-to-the-first-hole fallback.
  local tracks = {}
  local nt = cfg.ntracks or 16
  for i = 0, 31 do
    if i < nt then
      tracks[i] = cfg.tracks and cfg.tracks[i + 1]
        or M.track("Trk" .. string.char(65 + (i % 26)) .. (i > 25 and tostring(i - 25) or ""), 0.5, 0x40E080)
    end
  end
  m.tracks = tracks
  local masters = {}
  local nmast = cfg.masters and #cfg.masters or 0
  if nmast < 28 then nmast = 28 end
  for i = 0, nmast - 1 do
    local name, typ
    if i < 8 then name, typ = "Submix " .. (i + 1), "Submix"
    elseif i < 12 then name, typ = "Return " .. (i - 7), "Send"
    else
      local p = i - 11
      name, typ = "Out " .. (2 * p - 1) .. "/" .. 2 * p, "Output"
    end
    masters[i] = cfg.masters and cfg.masters[i + 1] or M.track(name, 0.5, 0x40E080, typ)
  end
  m.masters = masters
  local mcount = 0
  while masters[mcount] do mcount = mcount + 1 end
  if not cfg.nocount then
    masters.GetCount = function() return mcount end
  end

  local outmock = {
    SendMIDICC = function(ch, num, val, port)
      m.out[#m.out + 1] = { ch = ch, num = num, val = val, port = port }
      return true
    end,
  }
  local mapmock = {
    AddCCToScript = function(ch, num)
      m.regs[#m.regs + 1] = { ch = ch, num = num }
      return true
    end,
  }
  -- the Q-Link CC binding API (v1.1.1: the ONLY turn path). AddInfiniteCCToQLink
  -- binds channel ch's CC 11 to the physical slot idx; the script binds on Q-page
  -- entry and unbinds on exit/unload. bindfail[ch] makes the call for that
  -- channel fail so the tests can prove the rollback. A failing call must
  -- fail under BOTH callm signatures: callm first tries f(...), and on an
  -- error it retries f(t, ...) with the API table as the first argument --
  -- so the mock errors on that table-retry BEFORE recording, and the direct
  -- call records first and may error after (a pcall failure is the only
  -- failure callm respects; a returned false is a success to it).
  if not cfg.noqlinks then
    mapmock.controlSurface = {
      qlinks = {
        AddInfiniteCCToQLink = function(...)
          local a1, a2, a3 = ...
          if type(a1) == "table" then error("AddInfiniteCCToQLink failed (retry)") end
          m.bindops[#m.bindops + 1] = { op = "add", ch = a1, cc = a2, idx = a3 }
          if m.bindfail[a1] then error("AddInfiniteCCToQLink failed for channel " .. a1) end
          m.bound[a1] = a3
          return true
        end,
        RemoveInfiniteCCToQLink = function(...)
          local a1, a2 = ...
          if type(a1) == "table" then error("RemoveInfiniteCCToQLink failed (retry)") end
          m.bindops[#m.bindops + 1] = { op = "remove", ch = a1, cc = a2 }
          if m.bindfail[a1] then error("RemoveInfiniteCCToQLink failed for channel " .. a1) end
          m.bound[a1] = nil
          return true
        end,
      },
    }
  end
  local timermock = {
    Start = function(ms) m.timerms = ms m.stopped = nil return true end,
    Stop = function() m.stopped = true return true end,
  }

  env.mpc = {
    controlSurface = { qlinks = qlinks },
    tracks = {
      normalTracks = tracks,
      masterTracks = masters,
      IsTrackMaster = function(name)
        for i = 0, 31 do
          local t = tracks[i]
          if t and t.Name and t.Name.value == name then return false end
        end
        for i = 0, 127 do
          local t = masters[i]
          if type(t) == "table" and t.Name and t.Name.value == name then return true end
        end
        return false
      end,
      GetTrackColour = function(n) return cfg.colour or 0x40E080 end,
    },
    engineMode = { CurrentPopup = { value = nil } },
    sequencer = {
      GetLoopStart = function() return 0 end,
      GetLoop = function() return 483840 end,
      GetEndOrLoop = function() return 483840 end,
    },
    currentSequence = { GetBPM = function() return 120 end },
  }

  local name = "OXIE16"
  function m.loadscript(path, other)                       -- other: the name of a script that is not OXIE16
    if other then
      name = other
      H.loadscript(path, env)
      env[name].timer = timermock
      return
    end
    H.loadscript(path, env)
    local S = env.OXIE16
  S.builtin = not cfg.default                            -- the code from before the mappings, unless a test wants the default one
    S.midiOut = outmock
    S.mappings = { script = mapmock, controlSurface = mapmock.controlSurface }
    S.timer = timermock
  end

  local function S() return env[name] end

  function m.onload() S().OnLoad() end
  function m.unplug() S().OnUnload() end                  -- what the MPC does when the port goes; onload() again when it is back
  function m.cc(ch, num, val) S().HandleMIDICC(ch, num, val) end
  function m.pair(ch, x)                       -- a 14-bit value pair, hi then lo
    m.cc(ch, 10, x >> 7)
    m.cc(ch, 11, x & 127)
  end
  function m.connect() m.cc(15, 100, 1) end    -- the E16 heartbeat
  function m.page(p) m.cc(15, 99, p - 1) end   -- 1-based page
  function m.push(slot) m.cc(15, 127, slot) end
  -- a hardware detent on (bound) channel ch: the engine applies the delta to
  -- the bound slot natively, the CC still reaches HandleMIDICC (field-proven
  -- 08.12.). d is the signed delta, chunked to at most 63 like the V118 qd
  -- clamp; 1..63 cw, 65..127 ccw on the wire.
  function m.turn(ch, d)
    if d == 0 then return end
    if m.bound[ch] ~= nil then qlinks[m.bound[ch]].nat(d) end
    m.cc(ch, 11, d > 0 and d or 128 + d)
  end
  function m.bindcount(op)              -- how many add/remove calls were made
    local n = 0
    for _, b in ipairs(m.bindops) do
      if b.op == op then n = n + 1 end
    end
    return n
  end
  function m.boundat(ch) return m.bound[ch] end
  function m.ticks(n)
    for _ = 1, n do
      local before = #m.out
      if not m.stopped then S().HandleTimer() end
      local d = #m.out - before
      if d > m.tickccmax then m.tickccmax = d end
    end
  end

  -- ------------------------------------------------------------ queries
  function m.count(num, ch)
    local n = 0
    for _, c in ipairs(m.out) do
      if c.num == num and (ch == nil or c.ch == ch) then n = n + 1 end
    end
    return n
  end
  function m.last(num, ch)
    local v = nil
    for _, c in ipairs(m.out) do
      if c.num == num and (ch == nil or c.ch == ch) then v = c.val end
    end
    return v
  end
  function m.colour(slot)                      -- the RGB>>1 triple last sent
    return { m.last(12, slot) or -1, m.last(13, slot) or -1, m.last(14, slot) or -1 }
  end
  local function chars(c0, ch)
    local b = {}
    for k = 0, 3 do b[#b + 1] = string.char(m.last(c0 + k, ch) or 32) end
    return table.concat(b)
  end
  -- the slot argument IS the channel: each slot's label/text CCs ride its
  -- own channel, and the globally last CC 0..8 belongs to whichever slot the
  -- entry sweep dripped last, not to the slot asked for
  function m.namestr(slot) return chars(0, slot) end     -- CC 0..3
  function m.textstr(slot) return chars(5, slot) end     -- CC 5..8
  function m.value(slot)                            -- last 14-bit value
    local hi, lo = m.last(10, slot), m.last(11, slot)
    if hi == nil or lo == nil then return nil end
    return hi << 7 | lo
  end
  -- the full name/value stream: (15, CC, idx) followed by 12 char CCs
  local function stream(cc0, slot)
    local res = nil
    for i = 1, #m.out do
      local c = m.out[i]
      if c.ch == 15 and c.num == cc0 and c.val == slot then
        local s = {}
        for j = 1, 12 do s[#s + 1] = string.char(m.out[i + j] and m.out[i + j].val or 32) end
        res = table.concat(s)
      end
    end
    return res
  end
  function m.fullname(slot) return stream(101, slot) end
  function m.fullvalue(slot) return stream(81, slot) end
  function m.regset()
    local set = {}
    for _, r in ipairs(m.regs) do set[r.ch .. ":" .. r.num] = true end
    return set
  end
  return m
end

-- live-library.so for package.loadlib: M.lib({ read = function(path) -> text, write = function(path, text) -> ok, exists = ..., remove = ...,
-- start = function(program) -> status, call = function(cmd, a, b, c, d) -> 5 integers })(path, symbol). Without call it is an MPC OS nobody knows.
function M.lib(o)
  local copy, sig
  local function call(cmd, ...)
    if cmd == 0 then return 1, 3, 0, 0, 0 end
    if o.call then return o.call(cmd, ...) end
    return 0, 2, 0, 0, 0
  end
  local function file(...)
    local op, path, text, a = ...
    assert(select("#", ...) == 21 and type(path) == "string" and type(text) == "string" and #text <= 65536)
    local v = {}
    for i = 1, 18 do v[i] = 0 end
    if path == "/dev/shm/oxie16-script" and not o.beat then v[1] = op == 2 and 1 or -1 return op, path, text, table.unpack(v) end
    if op == 1 then
      if a == 0 then
        copy, sig = o.read and o.read(path) or nil, 5381
        for i = 1, copy and #copy or 0 do sig = (sig * 33 + copy:byte(i)) & 0xffffffff end
      end
      v[1], v[2] = copy and #copy or -1, sig
      for i, x in ipairs({ string.unpack("<" .. ("i8"):rep(16), ((copy or ""):sub(a + 1, a + 128) .. ("\0"):rep(128)):sub(1, 128)) }) do if i < 17 then v[i + 2] = x end end
    else
      local f = o[({ "read", "write", "exists", "remove", "start" })[op]]
      local r = f and f(path, text)
      v[1] = math.type(r) or r and 1 or 0
      if math.type(r) then v[1] = r end
    end
    return op, path, text, table.unpack(v)
  end
  return function(_, sym) return sym == "live_library_call" and call or sym == "live_library_file" and file or nil end
end
-- { op, id, x }, ... as the page sends them for the mixer
function M.mixops(...)
  local t = {}
  for _, o in ipairs({ ... }) do t[#t + 1] = o[1] == 1 and string.format("=m1 %d %d\n", o[2], o[3]) or o[1] > 0 and string.format("=m%d.%d %d\n", o[1], o[2], o[3]) or nil end
  return table.concat(t)
end
-- The web page: pic(text) gets every picture, want() -> the lines of what somebody did, or nil; watched = false: nobody looks
function M.page(pic, want, o)
  o = o or {}
  o.exists = function(path) if path:find("/watch$") then return not o.watched or o.watched() end return path:find("live%-web%-server$") ~= nil or path:find("e16layout/web.conf", 1, true) ~= nil and not o.noeditor end
  o.write = function(path, text) assert(path == "/dev/shm/live-web-server/" .. (o.app or "e16layout") .. "/live.json" and #text <= 32000); pic(text) return true end
  o.read = function(path) if path == "/dev/shm/live-web-server/" .. (o.app or "e16layout") .. "/do" then return want and want() end return not o.none and path:find("track-template", 1, true) and "x" or nil end
  return M.lib(o)
end

return M
