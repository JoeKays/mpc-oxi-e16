-- shared/newtrack.lua -- a track as a template, for every script that wants it (tools/embed-libs.py copies the closure).
-- The file of a track holds its output and its inserts, which no script function can set.
--   local new = newtrack{ lib = livelib, log = f(text), tell = f(text), done = f(),
--     popup = f() -> true while a window is open on the MPC, its name; busy = f() -> true without a project }
--   new.save(tick)          the selected track becomes the template of its kind
--   new.make(tick, "Drum")  a new track from it, see new.KINDS
--   new.step(tick)          every tick; new.made ~= nil while one is being made
return (function()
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
      if env.busy() then tell("There is no project on the MPC yet.") return false end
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
      local open, window = env.popup()                     -- one that is open already has nothing to do with this track
      local ok, r = pcall(function() return mpc.tracks.CreateTrack(name) end)
      log("template: CreateTrack " .. name .. " -> " .. tostring(ok) .. " " .. tostring(r))
      if ok and r ~= false then N.made = { kind = name, file = file, at = tick + 10, stop = tick + 150, before = before, window = open and window }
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
      local open, window = env.popup()
      if not open then q.window = nil end
      if env.busy() or open and window ~= q.window then    -- wait: a new one may be asking for a name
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
