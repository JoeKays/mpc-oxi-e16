-- WebMixer.lua -- all channels and clips of the MPC in a browser, for tablets, phones and computers. Lua 5.3, MPC OS 3.10/3.11.
-- A controller script without a port: the MPC loads it at every start, whatever is connected. It makes the picture for the page in
-- mixer/web, the web server is a program of its own (tools/live-web-server). What the script API cannot do comes from the library (tools/live-library).
-- The global table is named after this file. The blocks between BEGIN and END are copies (tools/embed-libs.py).
local NAME = "WebMixer"
_G[NAME] = _G[NAME] or {}
local S = _G[NAME]
local CFG = {
  timerMs = 20,
  -- the view of an effect stays open while somebody works in it, that is no window to wait for
  noPopup = { [""] = true, ["No Popup"] = true, ["Insert Effect Parameter Edit"] = true },
}
local FULL = 16383
local SETTER = { Pan = "SetPan", Send1 = "SetSend1", Send2 = "SetSend2", Send3 = "SetSend3", Send4 = "SetSend4" }
local tick, loaded = 0, false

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

local function dbfs(x)
  return math.max(-60.0, 20 * math.log((x or 0) + 1e-9, 10))
end

local function faderGain(v)
-- so the linear gain is ~ 2*v*v (0 dB at ~71 % fader, +6 dB at the top).
-- v is the FADER POSITION, not a linear gain -- reading it as a linear gain runs up to 6 dB too quiet (device-verified)
  return 2 * v * v
end

-- BEGIN tools/live-library/live-library.lua (do not edit here: tools/embed-libs.py)
S.lib = (function()
  local M = { INTERFACE = 3, PATHS = { "/data/mpc-addins/live-library/live-library.so" } }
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
      local ok, f = pcall(function() return package.loadlib(path, "live_library_call") end)
      if ok and type(f) == "function" then
        local r = ask(f, 0)
        if r and r[1] == 1 and r[2] >= M.INTERFACE then
          fn, file, M.path, M.why = f, select(2, pcall(package.loadlib, path, "live_library_file")), path, nil
          return true
        end
        M.why = "live-library.so has an older version"
      end
    end
    M.why = M.why or "live-library.so is not installed"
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
  -- A track keeps its row in later scans, no matter which script scans.
  -- One row -> key, route; nil = the track is gone, scan again; nil, true = nothing is in this row, go on. route = output | input + 1 << 16 | monitor + 1 << 24.
  --   output: 1-8 submix, 9-24 output pair, 101-132 one output, 0 none of these. Input and monitor are 0 except on audio tracks.
  --   input: first the stereo pairs, then the single channels, hardware before USB. monitor: 0 off, 1 in, 2 auto, 3 merge
  function M.track(row)
    local r = raw(11, row)
    if r[5] == 1 then return r[3] .. ":" .. r[4], r[2] end
    return nil, r[5] == 2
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
  -- -> { fixed, launch, to, arm, tap, arrange, bars, metronome, quantise }, or nil, reason (1-3, see live-library.h; 0 = no library), engines found.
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
-- END tools/live-library/live-library.lua
-- BEGIN tools/live-web-server/live-web-server.lua (do not edit here: tools/embed-libs.py)
S.host = (function()
  return function(lib, id)
    local W = { PROGRAMS = { "/data/mpc-addins/live-web-server/live-web-server" }, DIR = "/dev/shm/live-web-server/" .. id }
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
    -- ---------- windows on the MPC
    -- Puts a text on the screen when no other window has been open for a while. done("ok") = somebody pressed OK, done("menu") = the button
    -- MENU, or another view of the MPC, done(nil) = nobody did anything for a minute, or something else came. It needs W.step in the timer, not the library.
    -- done gets as second how long the window was open, in calls of the timer. Tapping beside the window does nothing, but the button MAIN closes
    -- it, and in the main view that looks just like OK (device, MPC OS 3.11). So one "ok" alone is no yes to something that matters.
    local todo, calm, open, gone, at = {}, 0, nil, nil, nil
    local function look()
      local ok, p, m = pcall(function() return tostring(mpc.engineMode.CurrentPopup.value or ""), tostring(mpc.engineMode.CurrentMode.value) end)
      if not ok then return "?", "?" end
      return p == "No Popup" and "" or p, m
    end
    function W.say(title, text, done) todo[#todo + 1] = { title, text, done } end
    function W.step()                                        -- at every call of the timer, 50 a second
      local x = todo[1]
      if not x then return end
      local p, m = look()
      local function finish(how)
        local t = open or 0
        table.remove(todo, 1)
        calm, open, gone = 200, nil, nil                     -- the next one after a second
        if x[3] then x[3](how, t) end
      end
      if not open then
        calm = p == "" and calm + 1 or 0
        if calm < 250 then return end
        if not pcall(function() mpc.ui.popups.ShowInfoPopup(x[1], x[2]) end) then return finish(nil) end
        open, at = 0, m
        return
      end
      open = open + 1
      if open < 25 then return end
      if p == "MPC Question" and not gone then
        if open < 3000 then return end
        pcall(function() mpc.ui.popups.CloseCurrentPopup() end)
        return finish(nil)
      end
      gone = (gone or 0) + 1                                 -- it is away: what is there now, and does it stay like this?
      if p == "Mode Select" or m ~= at then return finish("menu") end
      if p ~= "" then return finish(nil) end
      if gone > 25 then return finish("ok") end
    end
    -- The pages are closed for the network after the installation. Asks once on the MPC whether to open them; two scripts do not both ask.
    -- After W.start. OK twice = open (see W.say), MENU = leave them closed and never ask again, no answer = again at the next start of the MPC.
    function W.ask(log)
      local p
      for _, q in ipairs(W.PROGRAMS) do p = p or lib.exists(q) and q end
      if not p or lib.start(p, "-q") ~= 10 then return end
      local function no(how)
        if how == "menu" then lib.start(p, "-n") return log("web: the pages stay closed for the network, somebody said no (MENU, or another view)") end
        log("web: the pages stay closed for the network, nobody answered")
      end
      local function unlock(how, t)
        if how ~= "ok" or t < 100 then return no(how) end    -- pressed away in a hurry: that was no answer to this
        local r = lib.start(p, "-o")
        log("web: the pages are open for the network, somebody pressed OK (" .. tostring(r) .. ")")
        if r ~= 0 then return W.say("Live Web Server", "That did not work (" .. tostring(r) .. "). The pages are still closed.") end
        local a, name = {}, nil                              -- the name is easier to type, the numbers work in every network
        for l in (lib.read((W.DIR:gsub("/[^/]*$", "/address"))) or ""):gmatch("[^\n]+") do
          if not l:find("^[%d.]+$") then name = l elseif #a < 3 then a[#a + 1] = "http://" .. l .. ":8616" end
        end
        local where = a[1] and (name and "http://" .. name .. ":8616\nor\n" or "") .. table.concat(a, "\n")
          or "http://<address of the MPC>:8616\n\nConnect the MPC to your network first."
        W.say("Live Web Server", "The web pages are open now. In a browser:\n\n" .. where)
      end
      W.say("Live Web Server", "May other devices in your network open the web pages\nof this MPC, for example your tablet?\n\n"
        .. "There is no password: everybody in the network\ncan control the MPC with them then.\n\nOK = yes\nButton MENU = no", function(how)
        if how ~= "ok" then return no(how) end
        W.say("Live Web Server", "Really open the web pages for your network?\n\nPress OK once more = yes\nButton MENU = no", unlock)
      end)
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
-- END tools/live-web-server/live-web-server.lua
-- BEGIN shared/newtrack.lua
S.newtrack = (function()
  return function(env)
    local N = { KINDS = { { "Drum", "xtd" }, { "Keygroup", "xty" }, { "Plugin", "xtp" }, { "MIDI", "xtm" }, { "CV", "xtc" }, { "Audio", "xta" } } }
    -- One file per kind, because the MPC tells the kind from the ending (field log: a plugin track as .xtk = "Track load failed").
    -- Saved in the first folder; the second one is where OXIE16 up to v1.9.3 put them.
    local FILES = { "/nvme/MPC Documents/Devices/WebMixer/track-template.", "/nvme/MPC Documents/Devices/OXIE16/track-template." }
    local log, tell = env.log, env.tell or env.log
    local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
    local function track(id)
      local ok, t = pcall(function() return mpc.tracks.normalTracks[id] end)
      return ok and t or nil
    end
    local function get(id, name)
      local ok, v = pcall(function() return mpc.tracks.normalTracks[id][name].value end)
      if ok then return v end
    end
    local function current()
      local ok, i = pcall(function() return mpc.tracks.currentTrack.Index.value end)
      return ok and type(i) == "number" and math.floor(i) or -1
    end
    local function names()                                 -- the counts of the API stay 0 on the device, so look
      local t, n, gap = {}, {}, 0
      for id = 0, 127 do
        local s = trim(get(id, "Name"))
        gap = s == "" and gap + 1 or 0
        if gap > 2 then break end
        if s ~= "" then t[#t + 1] = { id, s }; n[s] = (n[s] or 0) + 1 end
      end
      return t, n
    end
    local function free()
      if env.popup() then tell("Close the window on the MPC first.") return false end
      return not N.made                                    -- still busy with the last one
    end
    function N.missing(path) return select(2, env.lib.read(path)) == "none" end     -- true only when that is certain
    function N.save()
      if not free() then return end
      local id = current()
      local raw, kind = get(id, "Name"), tostring(get(id, "Type") or ""):lower()
      if id < 0 or trim(raw) == "" then tell("Select a track first.") return end
      for _, x in ipairs(N.KINDS) do
        if kind:find(x[1]:lower(), 1, true) then
          local ok, r = pcall(function() return mpc.project.SaveTrack(raw, FILES[1] .. x[2]) end)
          log("template: SaveTrack " .. x[2] .. " -> " .. tostring(ok) .. " " .. tostring(r))
          tell(ok and r ~= false and x[1] .. " template saved: " .. trim(raw) or "The template could not be saved.")
          return
        end
      end
      tell("No template from this kind of track (" .. kind .. ").")
    end
    function N.make(tick, name)
      local kind
      for _, x in ipairs(N.KINDS) do if x[1] == name then kind = x end end
      if not kind or not free() then return end
      local file = FILES[1] .. kind[2]
      if N.missing(file) then file = FILES[2] .. kind[2] end
      if N.missing(file) then tell("There is no " .. name .. " template yet, save one in the mixer.") return end
      -- LoadTrack replaces the CURRENT track (field log 27.12.), so: make an empty one, select it, look, then load.
      local _, before = names()
      local ok, r = pcall(function() return mpc.tracks.CreateTrack(name) end)
      log("template: CreateTrack " .. name .. " -> " .. tostring(ok) .. " " .. tostring(r))
      if ok and r ~= false then N.made = { kind = name, file = file, at = tick + 10, stop = tick + 150, before = before }
      else tell("The MPC could not create a " .. name .. " track.") end
    end
    function N.step(tick)                                  -- the steps after CreateTrack; loads only into the track it made
      local q = N.made
      if not q or q.busy or tick < q.at then return end
      if q.back then q.back, q.at, q.wait, q.stop = nil, tick + 25, tick + 100, tick + 6000 return end
      q.at = tick + 10
      local function over(text)
        N.made = nil
        if env.done then env.done() end
        tell(text)
      end
      if env.popup() then                                  -- wait: it may be the window that asks for a name
        if tick < q.stop then return end
        return over(q.loaded and "Track " .. (q.id + 1) .. " is there, please check its name." or "A window is open on the MPC, nothing was loaded.")
      end
      if not q.id then                                     -- 1. which one is new?
        local t, n = names()
        for i = #t, 1, -1 do
          local id, s = t[i][1], t[i][2]
          if n[s] == 1 and not q.before[s] then q.id, q.name, q.raw = id, s, get(id, "Name") break end
        end
        if not q.id then
          if tick >= q.stop then over("The new track did not appear, nothing was loaded.") end
          return
        end
      elseif not q.loaded then                             -- 2. is it selected, and still the empty one?
        if trim(get(q.id, "Name")) == q.name and tostring(get(q.id, "Type") or ""):lower():find(q.kind:lower(), 1, true) and current() == q.id then
          -- When samples are missing the MPC asks for them, and LoadTrack only returns after the answer. The timer goes on meanwhile,
          -- so this step is called again from inside of it.
          q.busy = true
          local ok, r = pcall(function() return mpc.project.LoadTrack(q.file, false, false) end)
          q.busy = nil
          log("template: LoadTrack " .. q.file:match("[^.]*$") .. " into track " .. (q.id + 1) .. " -> " .. tostring(ok) .. " " .. tostring(r))
          if not ok or r == false then return over("The MPC could not load the template, " .. q.name .. " is empty.") end
          q.loaded, q.back = true, true                    -- the clock starts with the next tick, this one may be long ago
          return
        end
        if tick >= q.stop then return over("Could not select " .. q.name .. ", it is empty and nothing was loaded.") end
      else                                                 -- 3. it is called like the file now: give it its own name back
        local s = trim(get(q.id, "Name"))
        if s == q.name and tick < q.wait then return end   -- the MPC is still loading
        if s:find("^track%-template") then
          local ok, why = pcall(function() return track(q.id).SetName(q.name) end)
          log("template: name " .. s .. " -> " .. q.name .. " " .. tostring(ok) .. " " .. tostring(why))
        elseif s ~= "" then q.name = s end                 -- the user gave it a name in the window of the MPC
        return over("New track " .. (q.id + 1) .. ": " .. q.name)
      end
      if current() ~= q.id then pcall(function() mpc.tracks.SetCurrentTrack(q.raw) end) end
    end
    return N
  end
end)()
-- END shared/newtrack.lua
-- BEGIN shared/levels.lua
S.levels = (function()
  return function(env)
    local lib, log = env.lib, env.log
    local L = { nat = {}, page = {}, heard = false }
    local key, asked, had, new, at, n, last = {}, {}, {}, nil, 0, 0, -1e9
    local function pageOf(tick, id, known)
      local k = known
      if not k then
        if key[id] == nil or tick % 25 == id % 25 then
          local ok, raw = pcall(function() return env.strip(id).Name.value end)
          key[id] = ok and type(raw) == "string" and raw ~= "" and lib.key(raw)
        end
        k = key[id]
      end
      if not k then return -1 end
      local p = L.page[k]
      if not p and not asked[k] then asked[k], L.due = true, L.due or tick + 25 end
      return p or -1
    end
    function L.read(tick, ids, quiet, keyOf)               -- keyOf(id): when the script knows the key already
      for i = 1, #ids, 4 do
        local p, any = {}, false
        for j = 1, 4 do
          local id = ids[i + j - 1]
          p[j] = id and pageOf(tick, id, keyOf and keyOf(id)) or -1
          any = any or p[j] >= 0
        end
        if any then
          local r, got = lib.meters(p, quiet)
          for j = 1, r == 1 and 4 or 0 do
            local id, v = ids[i + j - 1], got[j]
            if v then
              local x, a, b = L.nat[id] or {}, v[1] or 0, v[2] or 0
              L.nat[id], had[id] = x, true
              x[1], x[2], x[3], x[4] = v[1], v[2], v[3], tick
              if math.max(a, b) >= 0.999 and env.clip then env.clip(id) end
              if not L.heard and math.max(a, b) > 0.001 then L.heard = true log("the meters of the MPC work, first on channel " .. id) end
              if not L.notes and (v[3] or 0) > 0 then L.notes = true log("notes are seen, first on channel " .. id .. ", velocity " .. v[3]) end
            elseif p[j] >= 0 and had[id] then              -- the track is another one now: look again
              had[id], asked, L.due = nil, {}, L.due or tick + 25
            end
          end
        end
      end
    end
    function L.walk(tick)                                  -- true = L.page is new
      if L.off then return end
      if not L.on then
        local ok, why = lib.open()
        L.on, L.off = ok, not ok
        if not ok then log("no meters of the MPC: " .. why) return end
      end
      if not new then
        if not L.scan and not (L.due and tick >= math.max(L.due, last + 250)) or L.scan and tick % 5 ~= 0 then return end
        if not L.scan then L.due, last = nil, tick end
        local r = lib.scan()
        L.scan = r == nil
        if r then n, at, new = r, 0, {} end
        return
      end
      for _ = 1, math.min(4, n - at) do
        local k = lib.track(at)
        if k then new[k] = new[k] and -1 or at end         -- two of one name: say nothing
        at = at + 1
      end
      if at >= n then
        L.page, new = new, nil
        return true
      end
    end
    return L
  end
end)()
-- END shared/levels.lua

-- ---------------------------------------------------------------- SUBMIXES, RETURNS, OUTPUTS
-- masterTracks has them somewhere, depending on the project, so they are found by their type. At the start they come one after the
-- other: all of them have to be there, or two looks in a row have to find the same.
local SUBS, RETS, MASTS, bDone, bFound, bTries, bLast = {}, {}, {}, false, nil, 0, -1000
local function typeOf(o)
  local ok, t = pcall(function() return o.GetType and o.GetType() or o.Type end)
  if ok and type(t) == "table" then t = getv(t) end
  return ok and tostring(t or "") or ""
end
local function resolveB()
  if bDone or tick - bLast < 100 then return end
  bLast, bTries, SUBS, RETS, MASTS = tick, bTries + 1, {}, {}, {}
  local seen = false
  for i = 0, 127 do
    local ok, o = pcall(function() return mpc.tracks.masterTracks[i] end)
    if ok and o ~= nil then
      seen = true
      local t = typeOf(o)
      if t == "Send" and #RETS < 4 then RETS[#RETS + 1] = o
      elseif t == "Output" and #MASTS < 16 then MASTS[#MASTS + 1] = o
      elseif t == "Submix" and #SUBS < 8 then SUBS[#SUBS + 1] = o end
    elseif seen then break end
  end
  local found = #SUBS .. " submixes, " .. #RETS .. " returns, " .. #MASTS .. " outputs"
  bDone = #SUBS + #RETS > 0 and #MASTS > 0 and (#SUBS == 8 and #RETS == 4 and #MASTS == 16 or found == bFound) or bTries >= 300
  bFound = found
  if bDone then log("mixer: " .. found) end
end
local function checkB()                                    -- another project may have them in other places
  if not bDone or bTries >= 300 then return end
  local function is(o, t) return typeOf(o) == t and tostring(getv(o.Name) or "") ~= "" end
  if is(MASTS[1], "Output") and is(MASTS[#MASTS], "Output") and (not RETS[1] or is(RETS[1], "Send")) then return end
  bDone, bFound = false, nil
end

-- ---------------------------------------------------------------- RECORDERS AND METER INSERTS
-- Both recorders are extras of their own: the outputs (output-recorder/, an add-in) and the tracks (track-recorder/, a VST2 insert). "stem" in this file is the track recorder.
-- Without them their buttons stay away. The inserts know their peak and whether they are armed, but not on which track they sit; the
-- track is found by its name and told to the insert. OXIE16.lua does the same for the E16, and reading takes the peak away, so only one
-- script may do it: as long as OXIE16 gives its sign of life, this one only looks.
local I = { level = {}, stem = {}, blocks = {}, lost = {}, clip = {}, last = -1e9 }   -- level[id] = { left, right }, stem[id] = { instance, armed 0/1 }, clip[id] = tick of the last overload
S.ins = I
do
  local MARK, BEAT = 123456789, "/dev/shm/oxie16-script"       -- MARK comes back when a function refuses the call
  local METER = "/data/mpc-addins/live-output-recorder/live-output-recorder.so"
  local VST = " Plugins/JoeKays - VST - Track Rec/VST/live-track-recorder-arm64.so"
  local PATHS = { "/nvme/VST2" .. VST, "/media/sda1/VST2" .. VST }
  local CLIP = 0.999                                           -- as clipAt in OXIE16.lua: 0 dBFS
  local NONE = {}
  for i = 1, 242 do NONE[i] = 0 end
  local function load(path, name)
    local ok, f = pcall(package.loadlib, path, name)
    return ok and type(f) == "function" and f or nil
  end
  local function recorder(what, poll, start, stop)             -- poll, start, stop -> state (0 idle, 1 or 2 running), seconds, error, count
    local R = { active = false }
    function R.failed(err)
      R.err, R.fails = err, (R.fails or 0) + 1
      log(what .. ": failed, reason " .. tostring(err))
    end
    function R.poll()
      local st, secs, err, n = poll()
      if not st then return end
      local was = R.active
      R.active = st == 1 or st == 2
      if R.active then R.secs, R.count = secs, n
      elseif was then
        log(what .. ": finished, " .. tostring(R.secs) .. " s")
        if err ~= 0 then R.failed(err) end
      end
    end
    function R.toggle()
      local st = poll()
      if not st then R.failed(what == "tracks" and 1 or 0) return end
      if st == 1 or st == 2 then log(what .. ": stop") stop() return end
      if st ~= 0 then return end                               -- still finishing the last one
      local now, _, err = start()
      if now == 1 or now == 2 then
        R.active, R.secs, R.count = true, 0, 0
        log(what .. ": started")
      elseif now then R.failed(err) end
    end
    function R.want(on)                                        -- start or stop, nothing if it is so already
      local st = poll()
      if not st or (st == 1 or st == 2) ~= on then R.toggle() end
    end
    return R
  end
  local function call(f, n, mark, ...)                         -- the results, or nil
    if not f then return nil end
    local r = { pcall(f, ...) }
    if r[1] and #r == n + 1 and r[mark + 1] ~= MARK then return table.unpack(r, 2) end
  end

  local out
  local function rec(cmd, a, b)
    if out == nil then out = load(METER, "oxie16_rec") or false end
    local st, secs, _, _, err = call(out, 5, 4, cmd, a, b, MARK, 0)
    return st, secs, err, 0
  end
  S.rec = recorder("outputs", function() return rec(0, 0, 0) end, function() return rec(1, 0, -1) end, function() return rec(2, 0, 0) end)
  local function stem(cmd, a, b)
    local st, n, secs, _, _, err = call(I.rec, 6, 6, cmd, a, b, 0, 0, MARK)
    return st, secs, err, n
  end
  S.stem = recorder("tracks", function() return stem(0, 0, 0) end, function() return stem(1, 0, 2) end, function() return stem(2, 0, 0) end)   -- 2 = FLAC, 24 bit
  S.stem.call = stem

  local function decay(id, l, r)
    local x = I.level[id] or { 0, 0 }
    I.level[id] = x
    x[1], x[2] = math.max(l, x[1] * 0.94), math.max(r, x[2] * 0.94)
  end
  local function outputs()                                     -- left and right of the 15 pairs
    if I.sides == nil then I.sides = load(METER, "oxie16_getSides") or false end
    if not I.sides then return end
    local ok, v = pcall(function() return { I.sides(table.unpack(NONE, 1, 16)) } end)
    if not ok or #v ~= 16 or v[16] <= 0 then return end
    local fresh = v[16] ~= I.run                               -- a stream that stands still: down gently
    I.run = v[16]
    for i = 0, 14 do
      local x = fresh and v[i + 1] or 0
      local l, r = (x >> 24 & 0xFFFFFF) / 1e6, (x & 0xFFFFFF) / 1e6
      if math.max(l, r) >= CLIP then I.clip[140 + i] = tick end
      decay(140 + i, l, r)
    end
  end

  -- the names of all channels an insert can sit on, by the number the insert gets
  local function names()
    local t, sig, gap = {}, {}, 0
    local function add(id, o)
      local n = o and getv(o.Name)
      n = type(n) == "string" and n or ""
      t[id], sig[#sig + 1] = n, #n .. ":" .. n
      return n
    end
    local function track(i)
      local ok, o = pcall(function() return mpc.tracks.normalTracks[i] end)
      return ok and o or nil
    end
    local base = tostring(getv((track(0) or {}).Name) or "") == "" and 1 or 0
    for id = 0, 127 do
      gap = add(id, track(id + base)) == "" and gap + 1 or 0
      if gap > 2 then break end
    end
    resolveB()
    for i = 1, 8 do add(127 + i, SUBS[i]) end
    for i = 1, 4 do add(135 + i, RETS[i]) end
    return t, table.concat(sig, "|")
  end
  local function find(slots)                                   -- which insert sits on which track? The plugin walks through the project
    if tick < (I.again or 0) or S.stem.active then return end
    local function row(i)
      local ok, n, id, a, b, valid = pcall(I.map, 10, i, 0, 0, 0)
      if ok then return n, id, a, b, valid end
    end
    local first, rows = { row(0) }, {}                         -- page 0 also starts the next search, so read it only once
    local n = first[1]
    I.again = tick + (n == -1 and 10 or 100)                   -- -1 = it is still looking
    if type(n) ~= "number" or n < 0 or n > 48 then return end
    for i = 0, n - 1 do
      local m, id, a, b, valid = table.unpack(first, 1, 5)
      if i > 0 then m, id, a, b, valid = row(i) end
      if m ~= n then return end
      if type(id) == "number" and id > 0 and valid == 1 then rows[#rows + 1] = { id, a .. ":" .. b } end
    end
    local by, want, open = {}, {}, 0
    for slot, name in pairs(I.names) do
      if name ~= "" then
        local k = S.lib.key(name)
        if by[k] == nil then by[k] = slot else by[k] = false end   -- two of one name: no guess
      end
    end
    for _, r in ipairs(rows) do
      local slot = by[r[2]]
      want[r[1]] = want[r[1]] or -1
      if slot and (want[r[1]] < 0 or slot < want[r[1]]) then want[r[1]] = slot end   -- a program on several tracks: the first one
    end
    for id, slot in pairs(want) do
      if slots[id] ~= slot then
        local ok, st = pcall(I.assign, id, slot, 0)
        if ok and st == 1 then slots[id] = slot; if slot >= 0 then log("inserts: " .. id .. " is on channel " .. slot + 1) end end
      end
    end
    for _, slot in pairs(slots) do if slot < 0 then open = open + 1 end end
    I.dirty, I.again = open > 0, tick + 1500
  end
  local function inserts(lead)
    if not I.read then
      if tick % 100 ~= 0 then return end
      for _, p in ipairs(PATHS) do
        I.read = load(p, "oxie16_meter_read")
        if I.read then
          I.assign, I.map, I.rec = load(p, "oxie16_meter_assign"), load(p, "oxie16_meter_vst"), load(p, "oxie16_meter_rec")
          log("inserts: plugin found, " .. p)
          break
        end
      end
      if not I.read then return end
    end
    NONE[1] = lead and 0 or 1                                  -- 1 = only look
    local ok, v = pcall(function() return { I.read(table.unpack(NONE, 1, 242)) } end)
    NONE[1] = 0
    if not ok or v[1] ~= 0x4F584D31 then return end
    local slots = {}
    I.stem = {}
    for i = 3, 238, 5 do
      local id, b, slot, lr = v[i], v[i + 1], v[i + 3], v[i + 4]
      if id > 0 then
        slots[id] = slot
        local new = b ~= I.blocks[id]
        I.blocks[id] = b
        if slot >= 0 and slot < 140 and lr > 0 then
          if lr >> 49 & 1 == 1 then I.stem[slot] = { id, lr >> 50 & 1 } end
          local l, r = new and (lr >> 24 & 0xFFFFFF) / 1e6 or 0, new and (lr & 0xFFFFFF) / 1e6 or 0
          if math.max(l, r) * S.gain(slot) >= CLIP then I.clip[slot] = tick end
          decay(slot, l, r)
        end
        local req = lr >> 51 & 3                               -- "Record Tracks" was switched in the plugin: 1 off, 2 on
        if lead and req ~= 0 and (req == 2) ~= S.stem.active then S.stem.toggle() end
        if slot < 0 then
          I.dirty = true
          if not I.lost[id] then I.again = 0 end               -- just added: do not wait for the next round
        end
        I.lost[id] = slot < 0
      end
    end
    if not lead or not next(slots) or not (I.map and I.assign) then return end
    if tick % 25 == 0 or not I.names then
      local sig
      I.names, sig = names()
      if sig ~= I.sig then I.sig, I.dirty, I.again = sig, true, 0 end
    end
    if I.dirty then find(slots) end
  end
  function I.step()
    if tick % 50 == 0 then
      local ok, s = pcall(S.lib.read, BEAT)
      s = ok and s or nil
      if s and s ~= I.beat then I.last = tick end
      I.beat = s
    end
    if tick < 350 then return end                              -- first hear whether OXIE16 is there, and let the project load
    local lead = tick - I.last > 300
    if S.watched or lead and tick % 25 == 0 then inserts(lead) end
    if S.watched then outputs() end
    if tick % 25 == 7 and (S.watched or lead) then
      S.rec.poll()
      S.stem.poll()
    end
  end
end

-- ---------------------------------------------------------------- MIXER
-- The page asks for it every second (op 1 with the part it shows); without that nothing here runs. The reads are spread out: what
-- is on the screen first, the rest and colours slowly. Channel ids: tracks 0-127, submixes 128-135, returns 136-139, outputs 140-155.
do
  local host = S.host(S.lib, "webmixer")
  local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
  local function str(s)
    return '"' .. tostring(s or ""):gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
  end
  local X = { ch = {}, order = {}, at = -1000, first = 1, count = 8, sel = -1, find = 0, slow = 0, near = 0 }
  S.mix = X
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
  local AUTO = { "Off", "Read", "Write" }                  -- the names the MPC itself uses
  local ROUTE = { "MonitorState", "InputPort", "InputChannel", "OutputPort", "OutputChannel" }
  function X.route(c, raw)
    for i, n in ipairs(ROUTE) do
      local ok, v = callm(mpc.tracks, "GetTrack" .. n, raw)
      c.midi[i] = ok and math.type(v) == "integer" and v or "null"
    end
    if c.midi[1] == "null" then c.midi = nil end           -- a firmware without it
  end
  -- The audio output of the tracks: no script function knows it, but the library does (tools/live-library). A scan finds the tracks once, after that a few of them are read per tick.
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
      elseif not x then o.due = o.due or tick + 25 end     -- true = nothing is in this row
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
  local function tell(t) X.said, X.says = (X.said or 0) + 1, t; log("mixer: " .. t) end
  X.tell = tell
  X.new = S.newtrack{ lib = S.lib, log = log, tell = tell, popup = popupOpen, done = function() X.find, X.done = 0, false end }
  local function sum(t)
    local n = 0
    for i = 1, #t do n = (n * 31 + t:byte(i)) % 16381 end
    return n
  end
  local function seen(id, was)                             -- -> raw name, name; was = sum of the name the user saw: tracks move up when one goes
    if popupOpen() then tell("Close the window on the MPC first.") return end
    if X.new.made then tell("A new track is being made, try again in a moment.") return end
    if S.stem.active then tell("Stop the track recorder first.") return end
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
  function X.run()                                         -- always, also when the page is closed meanwhile
    X.new.step(tick)
    if X.jump then X.jumped() end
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
  -- The meters of the MPC itself (shared/levels.lua). X.outs walks through the channels anyway, so it brings the pages.
  local near, rest = 0, 0
  X.lev = S.levels{ lib = S.lib, log = function(t) log("mixer: " .. t) end, strip = strip, clip = function(id) I.clip[id] = tick end }
  function S.gain(id)                                      -- of a channel: its fader, 0 when it is muted or not known yet
    local c = X.ch[id]
    return c and not c.mute and faderGain(math.max(0, c.v[1]) / FULL) or 0
  end
  function X.own(id)                                       -- the insert is still better as long as nothing was heard here
    local n = X.lev.nat[id]
    if n and n[1] and tick - n[4] < 100 and (X.lev.heard or I.level[id] == nil) then return n end
  end
  function X.meters()
    local o, all, ids = X.o, sorted(), {}
    if not o.on then return end
    X.lev.page = o.page
    for _ = 1, math.min(12, X.count) do                    -- what the page shows first, the rest slowly
      near = (near + 1) % math.max(1, X.count)
      local id = all[X.first + near]
      if id and id < 140 then ids[#ids + 1] = id end
    end
    for _ = 1, math.min(4, #all) do
      rest = rest % #all + 1
      if all[rest] < 140 then ids[#ids + 1] = all[rest] end
    end
    X.lev.read(tick, ids, X.pop == true, function(id) return X.ch[id] and X.ch[id].key end)
    if X.lev.due then X.lev.due, o.due = nil, o.due or tick + 25 end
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
      elseif x == 5 then S.stem.toggle()
      elseif x == 6 then S.rec.toggle()
      elseif x == 14 or x == 15 then S.stem.want(x == 15)
      elseif x == 16 or x == 17 then S.rec.want(x == 17)
      elseif x == 7 then X.new.save()
      elseif X.new.KINDS[x - 7] then X.new.make(tick, X.new.KINDS[x - 7][1]) end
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
      local s = I.stem[id]
      if s and not S.stem.active then S.stem.call(3, s[1], x ~= 0 and 1 or 0) end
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
    local ch, u, st, ins, nt, cl = {}, {}, {}, {}, {}, {}
    local function hex(lv) return lv and string.format("%02x", math.max(0, math.min(127, math.floor((dbfs(lv) + 60) / 60 * 127 + 0.5)))) or "--" end
    for i, id in ipairs(sorted()) do
      local c = X.ch[id]
      local s = I.level[id]
      local l, r = s and s[1], s and s[2]
      local own, n = id < 140 and X.own(id), X.lev.nat[id]
      nt[i] = n and n[3] and tick - n[4] < 100 and string.format("%02x", math.min(127, n[3])) or "--"
      if own then l, r = own[1], own[2]
      elseif l and id < 140 then                           -- the insert hears the channel before fader and pan
        local g, pan = c.mute and 0 or faderGain(math.max(0, c.v[1]) / FULL), c.v[2] < 0 and 0.5 or c.v[2] / FULL
        l, r = l * g * (r and math.min(1, 2 - 2 * pan) or 1), r and r * g * math.min(1, 2 * pan)
      end
      cl[i] = tick - (I.clip[id] or -1e9) < 25 and "1" or "0"
      local sw = I.stem[id]
      ch[i], u[i], st[i], ins[i] = c.json, hex(l) .. hex(r), sw and sw[2] or "-", c.ins or "0"
    end
    return string.format(',"mix":{"pop":%s,"play":%s,"rec":%s,"dub":%s,"done":%s,"sel":%d,"ch":[%s],"u":"%s","cl":"%s","nt":"%s","st":"%s","stems":[%d,%d,%d,%d],"master":[%d,0,%d,%d],"say":[%d,%s],'
      .. '"out":%d,"in":[%d,%d],"mono":%d,"fx":[%s],"ins":[%s]%s}',
      tostring(X.pop == true), tostring(X.play == true), tostring(X.Record == true), tostring(X.Overdub == true), tostring(X.done == true),
      X.sel, table.concat(ch, ","), table.concat(u), table.concat(cl), table.concat(nt), table.concat(st),
      S.stem.secs or 0, S.stem.count or 0, S.stem.err or 0, S.stem.fails or 0, S.rec.secs or 0, S.rec.err or 0, S.rec.fails or 0, X.said or 0, str(X.says or ""),
      X.o.set == 1 and 1 or 0, X.o.hw, X.o.usb, X.o.pairs, table.concat(X.fx, ","), table.concat(ins, ","), K.json())
  end

  -- ---------------------------------------------------------------- the page
  -- What it sends (mixer/web/link.js): "=m<what>.<channel> <value>", "=m1 <first channel> <how many>"
  local function hand()
    local function number(v, a, b)
      local n = math.tointeger(tonumber(v))
      return n and n >= a and n <= b and n or nil
    end
    for _, l in ipairs(host.take()) do
      if l[1] == "=" then
        local op, id, v = (l[2] .. " " .. l[3]):match("^m(%d+)[. ](%d+) (%d+)$")
        op, id, v = number(op, 1, 40), number(id, 0, 155), number(v, 0, FULL)
        if op and id and v then X.set(op, id, v) end
      end
    end
  end
  function S.page()
    X.run()
    host.step()
    if tick == 200 then
      local ok, why = S.lib.open()
      local lib, there = ok, false
      if ok then there, why = host.start() end
      log("web: " .. why)
      if there then host.ask(log)
      elseif not lib and why:find("not installed") or lib and why:find("no server") then
        host.say("Live Web Mixer", (lib and "Live Web Server" or "Live Library") .. " is not installed.\nThe mixer does not work without it.\n\nInstall it with the Plugin Manager.")
      end
    end
    if tick % 25 == 3 then S.watched = S.lib.open() and host.watched() end
    if not S.watched then return end
    hand()
    if X.on() then X.step(); X.meters() end
    if tick % 3 ~= 0 then return end                       -- "n" makes one a second a sign of life
    local t = string.format('{"v":1,"n":%d,"rec":%d%s}', tick // 50, (S.rec.active and 1 or 0) + (S.stem.active and 2 or 0), X.on() and X.json() or "")
    if t ~= S.sent and #t <= 32000 then S.sent = t; host.send(t) end
  end
end

-- ---------------------------------------------------------------- what the MPC calls
local bad = {}
local function safe(what, f)
  local ok, why = pcall(f)
  if not ok and bad[what] ~= why then bad[what] = why; log(what .. " error: " .. tostring(why)) end
end
function S.HandleTimer()
  tick = tick + 1
  if tick % 250 == 0 then safe("channels", checkB) end
  safe("recorder", I.step)
  safe("page", S.page)
end
function S.OnLoad()
  if S.timer then callm(S.timer, "Start", CFG.timerMs) end
  if loaded then return end
  loaded = true
  log("WebMixer 0.1")
end
function S.OnUnload() if S.timer then callm(S.timer, "Stop") end end
