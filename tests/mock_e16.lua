-- mock_e16.lua — a mock of the e16-launcher Lua API surface OXIE16-launcher.lua
-- touches (midi, controller, page, system, ring, leds, slots, launcher).
-- The script ASSIGNS its callbacks into these tables, so after load the
-- tests drive the script through env.midi.onCC, env.controller.onEncoderTurn
-- etc., exactly like the firmware would.
--
-- Load with:  local E = (assert(loadfile "mock_e16.lua"))(H)

local H = assert(..., "pass the harness table")

local M = {}

-- M.new{ has = function(feature) return feature == "ring" end, page = 1 }
function M.new(cfg)
  cfg = cfg or {}
  local m = {}
  m.sendccs = {}    -- midi.sendCC: {port, ch, cc, val}
  m.titles = {}     -- page.setTitle calls
  m.slots = {}      -- slots.update: [i] = last label
  m.ledcalls = {}   -- leds.updateByIndex fallback: {i, v, c}
  m.logs = {}
  m.ring = {}       -- ringstate: [enc][led] = {r, g, b}
  for i = 1, 16 do
    m.ring[i] = {}
    for led = 1, 16 do m.ring[i][led] = { 0, 0, 0 } end
  end
  m.nshow = 0
  m.pg = cfg.page or 1        -- the launcher's page state (g_page): the launcher boots on page 1

  local env = H.loadenv()
  env.print = function(s) m.logs[#m.logs + 1] = tostring(s) end
  m.env = env

  local has = cfg.has or function(f) return f == "ring" end

  env.launcher = { version = "1.3.0", has = has }
  if has("fineturns") then
    env.launcher.fineTurns = function(on) if on ~= nil then m.fine = on end; return m.fine == true end
  end
  env.midi = {
    sendCC = function(port, ch, cc, val)
      m.sendccs[#m.sendccs + 1] = { port = port, ch = ch, cc = cc, val = val }
      return true
    end,
    listen = function(t)
      m.listenarg = t
      return true
    end,
  }
  env.controller = {
    set = function(id, t)
      m.ctlsets = m.ctlsets or {}
      m.ctlsets[#m.ctlsets + 1] = { id = id, t = t }
      return true
    end,
    -- l_controller_setPage: validates 1..g_pages (the scene has 16), then
    -- rt_show_page: moves the state and fires page.onPageChange
    -- synchronously, always -- even to the same page
    setPage = function(p)
      if p >= 1 and p <= 16 then m.showpage(p) end
      return true
    end,
    getPage = function() return m.pg end,
  }
  env.page = {
    setTitle = function(s)
      m.titles[#m.titles + 1] = s
      return true
    end,
    setPageName = function(n, s) m.pageNames = m.pageNames or {}; m.pageNames[n] = s end,
    setTitleAlign = function(a)          -- the V118 launcher API
      m.titleAlign = a
      return true
    end,
  }
  env.system = {
    setUpdateRate = function(r)
      m.rate = r
      return true
    end,
  }
  env.ring = {
    set = function(i, led, r, g, b)
      m.ring[i][led] = { r, g, b }
      return true
    end,
    show = function()
      m.nshow = m.nshow + 1
      return true
    end,
  }
  env.leds = {
    updateByIndex = function(i, v, c)
      m.ledcalls[#m.ledcalls + 1] = { i = i, v = v, c = c }
      return true
    end,
  }
  env.slots = {
    update = function(i, s)
      m.slots[i] = s
      return true
    end,
  }

  function m.loadscript(path)
    H.loadscript(path, env)
  end

  -- ------------------------------------------------------------- driving
  function m.oninit() env.page.onInit() end
  -- the launcher's own page switch (Shift+push encoder N = page N, a
  -- picker press): rt_show_page moves the state first, then fires
  -- page.onPageChange(prev, page) synchronously (unvalidated, like the
  -- firmware -- the launcher's show_page path passes the raw enc+1)
  function m.showpage(p)
    local prev = m.pg
    m.pg = p
    env.page.onPageChange(prev, p)
  end
  function m.ticks(n)
    for _ = 1, n do env.system.update() end
  end
  function m.oncc(ch, cc, val) env.midi.onCC(0, ch, cc, val) end
  function m.page(p) m.oncc(15, 99, p - 1) end  -- the MPC commands a page: CC 99 moves the script view only (no launcher state)
  function m.setvalue(ch, x)
    m.oncc(ch, 10, x >> 7)
    m.oncc(ch, 11, x & 127)
  end
  function m.chars(ch, cc0, s)          -- up to 4 chars starting at CC cc0
    for k = 1, 4 do
      m.oncc(ch, cc0 + k - 1, s:byte(k) or 32)
    end
  end
  function m.name(ch, s) m.chars(ch, 0, s) end          -- CC 0..3
  function m.text(ch, s) m.chars(ch, 5, s) end          -- CC 5..8
  function m.colour(ch, r, g, b)
    m.oncc(ch, 12, r >> 1)
    m.oncc(ch, 13, g >> 1)
    m.oncc(ch, 14, b >> 1)
  end
  function m.fullname(slot, s)        -- CC 101..113 stream, 12 chars, padded
    m.oncc(15, 101, slot)
    for k = 1, 12 do m.oncc(15, 101 + k, s:byte(k) or 32) end
  end
  function m.fullvalue(slot, s)      -- CC 81..93 stream (below the channel-mode range)
    m.oncc(15, 81, slot)
    for k = 1, 12 do m.oncc(15, 81 + k, s:byte(k) or 32) end
  end
  function m.flash(mask)             -- CC 96..98 flash bits
    m.oncc(15, 96, mask & 127)
    m.oncc(15, 97, (mask >> 7) & 127)
    m.oncc(15, 98, (mask >> 14) & 127)
  end
  function m.turn(id, inc, pg)
    env.controller.onEncoderTurn({ id = id, increment = inc, page = pg })
  end
  function m.press(id) env.controller.onEncoderPress({ id = id }) end
  function m.release(id) env.controller.onEncoderRelease({ id = id }) end

  -- ------------------------------------------------------------ queries
  function m.led(i, led) return m.ring[i][led] end
  function m.lit(i)                     -- list of LEDs with any channel > 0
    local l = {}
    for led = 1, 16 do
      local c = m.ring[i][led]
      if c[1] > 0 or c[2] > 0 or c[3] > 0 then l[#l + 1] = led end
    end
    return l
  end
  function m.title() return m.titles[#m.titles] end
  function m.cccount(cc, ch)
    local n = 0
    for _, c in ipairs(m.sendccs) do
      if c.cc == cc and (ch == nil or c.ch == ch) then n = n + 1 end
    end
    return n
  end
  function m.lastcc(cc, ch)
    local v = nil
    for _, c in ipairs(m.sendccs) do
      if c.cc == cc and (ch == nil or c.ch == ch) then v = c.val end
    end
    return v
  end
  function m.value(ch)                 -- last 14-bit pair the E16 sent
    local hi, lo = m.lastcc(10, ch), m.lastcc(11, ch)
    if hi == nil or lo == nil then return nil end
    return hi << 7 | lo
  end
  return m
end

return M
