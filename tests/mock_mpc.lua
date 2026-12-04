-- mock_mpc.lua — a mock of the MPC Lua API surface OXIE16.lua touches.
-- Everything the script may reach is provided here; the harness loads the
-- script with a sandbox env (harness.loadenv), so a missing mock is an error,
-- never a silent pass.
--
-- Q-Link indexing: ql(i) reads mpc.controlSurface.qlinks[QROT[i+1]], the
-- PHYSICAL index (the Q-Link rotation the script fixes up). The exported
-- QROT mirrors the script's table; the tests key qlinks by physical index.

-- Load with:  local M = (assert(loadfile "mock_mpc.lua"))(H)
local H = assert(..., "pass the harness table")

local M = {}
M.QROT = { 12, 8, 4, 0, 13, 9, 5, 1, 14, 10, 6, 2, 15, 11, 7, 3 }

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
  -- enum mode (o.grid = number of values, o.texts = their value texts):
  -- the MPC snaps an enum's knob to whole values and one hardware detent
  -- (127/36 of the position range) turns exactly ONE value, however big
  -- the twist delta is (the 08:44 field log: Twist 3.53 -> one value, an
  -- escalated Twist 10.58 -> three values). o.stuckAfter = K: only the
  -- first K twists apply, later ones are recorded but dropped -- the
  -- device loses a detent while its state is mid-update, and pollQ's
  -- +5-tick verification then sees "no movement".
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
        idx = math.max(0, math.min(n - 1, idx + math.floor(d * 36 / 127 + 0.5)))
      end
      return true
    end
  end
  return q
end

function M.track(name, vol, colour)
  local t = {}
  t.Name = { value = name }
  t.Volume = { value = vol }
  t.Pan = { value = 0.5 }
  t.Colour = { value = colour }
  for s = 1, 4 do t["Send" .. s] = { value = 0.0 } end
  t.SetPan = function(x)
    t.nsetpan = (t.nsetpan or 0) + 1
    t.lastpan = x
    t.Pan.value = x
    return true
  end
  t.GetPan = function() return t.Pan.value end
  for s = 1, 4 do
    t["SetSend" .. s] = function(x)
      t["Send" .. s].value = x
      return true
    end
    t["GetSend" .. s] = function() return t["Send" .. s].value end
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

  local env = H.loadenv()
  env.print = function(s) m.logs[#m.logs + 1] = tostring(s) end
  m.env = env

  -- Q-Links, keyed by PHYSICAL index (defaults: 16 unassigned)
  local qlinks = {}
  for p = 0, 15 do qlinks[p] = cfg.qlinks and cfg.qlinks[p] or M.qlink() end
  m.qlinks = qlinks
  m.qlink = function(phys) return qlinks[phys] end

  local tracks = {}
  for i = 0, 15 do
    tracks[i] = cfg.tracks and cfg.tracks[i + 1]
      or M.track("Trk" .. string.char(65 + i), 0.5, 0x40E080)
  end
  m.tracks = tracks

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
  local timermock = {
    Start = function(ms) m.timerms = ms return true end,
    Stop = function() return true end,
  }

  env.mpc = {
    controlSurface = { qlinks = qlinks },
    tracks = {
      normalTracks = tracks,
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

  function m.loadscript(path)
    H.loadscript(path, env)
    local S = env.OXIE16
    S.midiOut = outmock
    S.mappings = { script = mapmock }
    S.timer = timermock
  end

  local function S() return env.OXIE16 end

  function m.onload() S().OnLoad() end
  function m.cc(ch, num, val) S().HandleMIDICC(ch, num, val) end
  function m.pair(ch, x)                       -- a 14-bit value pair, hi then lo
    m.cc(ch, 10, x >> 7)
    m.cc(ch, 11, x & 127)
  end
  function m.connect() m.cc(15, 100, 1) end    -- the E16 heartbeat
  function m.page(p) m.cc(15, 99, p - 1) end   -- 1-based page
  function m.push(slot) m.cc(15, 127, slot) end
  function m.ticks(n)
    for _ = 1, n do
      local before = #m.out
      S().HandleTimer()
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

return M
