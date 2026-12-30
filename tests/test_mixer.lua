-- test_mixer.lua -- mixer/WebMixer.lua against the mocked MPC: what the page asks for and what it gets.
-- Run from the repo root: lua5.4 tests/test_mixer.lua
local H = dofile("tests/harness.lua")
local MM = (assert(loadfile("tests/mock_mpc.lua")))(H)
local J = dofile("modular_track_name_matching/qjson.lua")

local function pair(cfg)
  local tracks = {}
  for i = 1, cfg.ntracks do tracks[i] = MM.track("Track " .. i, 0.5, 0x4080C0); tracks[i].Solo = { value = false } end
  local m = MM.new({ tracks = tracks, ntracks = cfg.ntracks })
  m.env.package = { loadlib = cfg.lib }
  m.loadscript("mixer/WebMixer.lua", "WebMixer")
  m.onload()
  local w = { m = m, S = m.env.WebMixer, ticks = m.ticks }
  function w.errors() for _, l in ipairs(m.logs) do if l:find("%f[%a][eE]rror") then return l end end end
  return w
end

H.test("the mixer: all channels, alone and next to the script of the E16", function()
  local O, beat, looks = { app = "webmixer" }, nil, 0
  local pic, todo, sides
  local stem, busy, outs, armed = 0, 0, 0, {}
  local tpl, tpl2, ch, both
  local blocks, mapping, assigned, free = 0, 0, {}, nil
  local opened, noWin, own = {}, nil, nil
  local wrote, deaf, sends, back, fxs, asked
  local routes, scans, waiting = {}, 0, 0                  -- { track name, output }
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end, O)
  local function lib(_, sym)
    if sym == "live_library_call" then return function(cmd, page, x, h1, h2) if cmd == 0 then return 1, 3, 0, 0, 0 end
      if cmd >= 12 and cmd <= 14 then
        if page < 0 then return 1, 2, 24, 2, 0 end
        wrote = { page, x, h1, h2 }; if not deaf then routes[page + 1][cmd - 10] = x end
        return 1, x, 0, 0, 0
      end
      local function sums(s)
        local a, b = 2166136261, 5381
        for i = 1, #s do local c = s:byte(i); a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff end
        return a, b
      end
      if cmd == 16 then
        local to = sends and routes[page + 1] and sends[routes[page + 1][1]]
        if not to then return #routes, 0, 0, 0, 0 end
        if to == "" then return #routes, 1, 0, 0, 1 end
        local a, b = sums(to); return #routes, 2, a, b, 1
      end
      if cmd == 23 and noWin then return 0, 0, 0, 0, 0 end
      if cmd == 23 then local r = routes[page + 1]; local f = r and sums(r[1]) == h1 and fxs[r[1]]; if not f or not f[x + 1] then return -2, 0, 0, 0, 0 end opened[#opened + 1] = r[1] .. "/" .. x return 1, 1, 1, 1, 0 end
      if cmd == 22 then
        local r = routes[page + 1]
        if not (fxs and r and fxs[r[1]] and sums(r[1]) == h1 and select(2, sums(r[1])) == h2) then return 0, 0, 0, 0, 0 end
        asked = (asked or 0) + 1
        local f = fxs[r[1]][x + 1]
        local a, b, c, d = string.unpack("<i8i8i8i8", ((f and f[1] or "") .. ("\0"):rep(32)):sub(1, 32))
        return 4 | (f and 0x200 | (f[2] and 0x100 or 0) or 0), a, b, c, d
      end
      if cmd == 15 then
        wrote = { page, x, h1, h2 }
        if back then return -3, 0, 0, 0, 0 end
        local t = routes[x & 0xFFFF]
        assert(x == 0 or sums(t[1]) == x >> 16, "the target goes along"); assert(sums(routes[page + 1][1]) == h1)
        if not deaf then sends[routes[page + 1][1]] = t and t[1] or "" end
        return 1, 0, 0, 0, 0
      end
      if cmd == 29 and own then
        local v = {}
        for i, p in ipairs({ page, x, h1, h2 }) do local r = p >= 0 and routes[(p & 0xFFFF) + 1]; if p >> 16 & 1 == 1 and p >= 0 then own.quiet = true end; v[i] = r and own[r[1]] or 0 end
        return 1, v[1], v[2], v[3], v[4]
      end
      if cmd ~= 11 then return 0, 0, 0, 0, 0 end
      if page < 0 then
        if waiting == 0 then scans, waiting = scans + 1, 3 return -1, 0, 0, 0, 0 end
        waiting = waiting - 1
        return waiting > 0 and -1 or #routes, 0, 0, 0, 0
      end
      local r = routes[page + 1]
      if not r or not r[1] then return #routes, 0, 0, 0, 0 end
      local a, b = 2166136261, 5381
      for i = 1, #r[1] do local c = r[1]:byte(i); a, b = ((a ~ c) * 16777619) & 0xffffffff, (b * 33 + c) & 0xffffffff end
      return #routes, r[2] | (r[3] and r[3] + 1 or 0) << 16 | (r[4] and r[4] + 1 or 0) << 24, a, b, 1
    end end
    if sym == "oxie16_meter_vst" then return function(cmd, page)              -- page 0 starts a search or hands over its result, once
      if page == 0 then
        if mapping ~= 2 then mapping = mapping + 1 return -1, 0, 0, 0, 0 end
        mapping = 0
      end
      if page > 0 then return 2, 7, 0, 0, 0 end
      local a, b = 2166136261, 5381
      for ch in ("Track 5"):gmatch(".") do a, b = ((a ~ ch:byte()) * 16777619) & 0xffffffff, (b * 33 + ch:byte()) & 0xffffffff end
      return 2, 7, a, b, 1
    end end
    if sym == "oxie16_meter_assign" then return function(id, slot) assigned[#assigned + 1] = id .. ">" .. slot; free = nil return 1, id, slot end end
    if sym == "oxie16_meter_read" then return function(look)
      H.eq(look, both and 1 or 0, "only one script may take the peaks away"); looks = looks + 1
      blocks = blocks + 1
      local v = { 0x4F584D31, 1, sides and 7 or 0, blocks, 1000000, sides and not free and 4 or -1, sides or 0 }
      for i = 8, 242 do v[i] = (i - 3) % 5 == 3 and -1 or 0 end
      return table.unpack(v, 1, 242)
    end end
    if sym == "oxie16_rec" then return function(cmd) if cmd == 1 then outs = 1 elseif cmd == 2 then outs = 0 end return outs, 9, 0, 0, 0 end end
    if sym == "oxie16_meter_rec" then return function(cmd, a, b)
      if cmd == 3 then stem = b; armed[#armed + 1] = a elseif cmd == 1 then if stem == 9 then return 0, 0, 0, 0, 0, 8 end busy = 2 elseif cmd == 2 then busy = 0 end
      return busy, 1, 65, 0, 0, 0
    end end
    return page(_, sym)
  end
  local read = O.read
  O.beat, O.read = true, function(path) if path == "/dev/shm/oxie16-script" then return beat and tostring(beat) end return read(path) end
  for _, two in ipairs({ false, true }) do
    both = two
    beat, looks = both and 0 or nil, 0
    sides = nil; routes, scans, waiting = { { "Track 1", 1 }, { "Track 2", 9 }, { "Track 7", 2 }, { "Track 7", 3 } }, 0, 0
    local w = pair({ ntracks = 20, lib = lib, default = true })
    local m, E = w.m, w.m.env.mpc
    for i = 0, 19 do m.tracks[i].RecArm = { value = false } end
    E.tracks.currentTrack = { Index = { value = 2 } }
    E.tracks.SetCurrentTrack = function(n)                 -- like the MPC: the name counts
      for i = 0, 20 do local t = m.tracks[i]; if t and t.Name.value == n then E.tracks.currentTrack.Index.value = i return end end
      error("no such track")
    end
    local auto, mon, went, held = {}, {}, nil, 0
    E.sequencer = E.sequencer or {}
    E.sequencer.IsPlaying = function() return went ~= nil and went ~= "Stop" end
    E.sequencer.RecordState, E.sequencer.OverdubState = { value = 0 }, { value = 0 }
    local saved, loaded
    m.tracks[2].Type = { value = "Plugin" }
    E.project = E.project or {}
    E.project.SaveTrack = function(n, p) assert(type(n) == "string" and type(p) == "string"); saved = n .. "|" .. p return true end
    local stuck, asks
    E.tracks.CreateTrack = function(kind)                  -- one argument, the kind; throws like the MPC
      if kind ~= "Plugin" then error("Failed to create Track") end
      local t = MM.track("Plugin 021", 0.5, 1, "Plugin"); t.SetName = function(n) t.Name.value = n end
      m.tracks[20] = t
    end
    E.project.LoadTrack = function(p, c, a)                -- like the MPC: replaces the current track, named after the file
      loaded = { p, c, a, E.tracks.currentTrack.Index.value }
      m.tracks[loaded[4]].Name.value = "track-template"
      if asks then E.engineMode.CurrentPopup.value = "Rename" end                   -- the name is taken: the MPC asks for another one
      return true
    end
    tpl = function(go)
      local function run(n, ...) go(8, ...); for _ = 1, n // 40 do go(40) end end   -- the page keeps asking
      local cur, select = E.tracks.currentTrack.Index, E.tracks.SetCurrentTrack
      run(8, { 14, 0, 7 }); H.eq(saved, "Track 3|/nvme/MPC Documents/Devices/WebMixer/track-template.xtp", "the selected track, the ending says its kind"); H.eq(pic.mix.say[2], "Plugin template saved: Track 3")
      run(8, { 14, 0, 8 }); H.eq(pic.mix.say[2], "The MPC could not create a Drum track."); H.eq(loaded, nil, "no track of its own: nothing is loaded")
      E.tracks.SetCurrentTrack = function() stuck = true end
      run(220, { 14, 0, 10 }); H.eq(stuck, true); H.eq(loaded, nil, "the new one is not selected: the other track stays as it is")
      H.eq(pic.mix.say[2], "Could not select Plugin 021, it is empty and nothing was loaded.")
      E.tracks.SetCurrentTrack = select; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
      run(150, { 14, 0, 10 }); H.eq(loaded[4], 20, "into the new track"); H.eq(loaded[2] or loaded[3], false, "without clips")
      H.eq(m.tracks[20].Name.value, "Plugin 021", "its own name, not the one of the file"); H.eq(m.tracks[2].Name.value, "Track 3")
      H.eq(pic.mix.say[2], "New track 21: Plugin 021"); H.eq(pic.mix.say[1], 4)
      asks = true
      for _, own in ipairs({ false, "My Synth" }) do       -- started by an encoder; the window stays open for a while
        cur.value = 2; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
        run(8, { 14, 0, 10 }); run(400); H.eq(w.S.mix.new.made ~= nil, true, "waits for the window")
        if own then m.tracks[20].Name.value = own end
        E.engineMode.CurrentPopup.value = nil; run(80)
        H.eq(m.tracks[20].Name.value, own or "Plugin 021"); H.eq(pic.mix.say[2], "New track 21: " .. (own or "Plugin 021"))
      end
      -- samples are missing: the MPC asks from inside of LoadTrack, and the timer goes on until somebody answers
      local load = E.project.LoadTrack
      cur.value = 2; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil; asks = false
      local calls = 0
      E.project.LoadTrack = function(...)
        calls = calls + 1
        E.engineMode.CurrentPopup.value = "Missing Files"; run(600); E.engineMode.CurrentPopup.value = nil
        return load(...)
      end
      run(8, { 14, 0, 10 }); run(300); E.project.LoadTrack = load
      H.eq(calls, 1, "loaded once"); H.eq(m.tracks[20].Name.value, "Plugin 021", "and it still gets its name"); H.eq(pic.mix.say[2], "New track 21: Plugin 021")
      local gone                                           -- deleting
      E.tracks.Remove = function(n) assert(type(n) == "string"); for i, t in pairs(m.tracks) do if t.Name.value == n then t.Name.value = ""; gone = i end end end
      local a, b = 7321, 7138                               -- the sums of "Plugin 021" and "Track 3" as in mixer.js
      m.tracks[20].Name.value = "Plugin 021"
      run(8, { 21, 20, b }); H.eq(gone, nil, "not the track the user saw"); H.eq(pic.mix.say[2]:match("nothing was done") ~= nil, true)
      m.tracks[2].Name.value = "Plugin 021"; run(8, { 21, 20, a }); H.eq(gone, nil, "two of one name"); m.tracks[2].Name.value = "Track 3"
      run(8, { 21, 130, a }); H.eq(gone, nil, "tracks only")
      local function name(id, was, new, len)               -- as mixer.js sends it
        local n = 0
        for i = 1, #new do n = (n * 31 + new:byte(i)) % 16381 end
        for i = 1, #new, 3 do
          local o = {}
          for j = i, math.min(#new, i + 2) do o[#o + 1] = { 22, j - 1, new:byte(j) } end
          go(2, table.unpack(o))
        end
        go(8, { 24, len or #new, n }, { 23, id, was })
      end
      name(20, b, "Bass"); H.eq(m.tracks[20].Name.value, "Plugin 021", "not the track the user saw")
      name(20, a, "Track 3"); H.eq(m.tracks[20].Name.value, "Plugin 021"); H.eq(pic.mix.say[2], "There is a channel called Track 3 already.")
      name(20, a, "Bass", 5); H.eq(m.tracks[20].Name.value, "Plugin 021", "never half a name")
      name(20, a, "B\195\164ss 1"); H.eq(m.tracks[20].Name.value, "B\195\164ss 1"); H.eq(pic.mix.say[2], "Renamed: Plugin 021 to B\195\164ss 1")
      m.tracks[20].Name.value = "Plugin 021"
      run(8, { 21, 20, a }); H.eq(gone, 20); H.eq(pic.mix.say[2], "Deleted: Plugin 021"); H.eq(m.tracks[2].Name.value, "Track 3")
      O.none = true; run(8, { 14, 0, 10 }); O.none = nil; H.eq(pic.mix.say[2], "There is no Plugin template yet, save one in the mixer."); H.eq(w.S.mix.new.made, nil, "no empty track")
      cur.value = 2; m.tracks[20].Name.value = ""; run(200); m.tracks[20] = nil
    end
    tpl2 = function(go)
      local function run(n) for _ = 1, n // 40 do go(40) end end
      run(800)
      H.eq(ch(0)[14], 1, "Sub 1"); H.eq(ch(6)[14], nil, "two of one name: nothing is said")
      -- the meters of the MPC itself: no insert needed, after the fader, with the velocity of the notes
      local function nt(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return pic.mix.nt:sub(2 * i - 1, 2 * i) end end end
      H.eq(#pic.mix.nt, 2 * #pic.mix.ch); H.eq(nt(0), "--", "nothing known"); H.eq(select(2, ch(0)), "----")
      own = { ["Track 1"] = 100000 | 10000 << 20 | 102 << 40 | 3 << 48, ["Track 2"] = 64 << 40 | 2 << 48 }
      run(80); H.eq(select(2, ch(0)), "7f55", "0 dB and -20 dB, whatever the fader says"); H.eq(nt(0), "66", "velocity 102")
      H.eq(select(2, ch(1)), "----", "notes only"); H.eq(nt(1), "40"); H.eq(own.quiet, nil)
      E.engineMode.CurrentPopup.value = "Something"; run(40); H.eq(own.quiet, true, "a window is open: only read"); E.engineMode.CurrentPopup.value = nil; run(40)
      H.eq(pic.mix.cl:sub(1, 3), "100", "0 dB is an overload"); own["Track 1"] = 90000 | 90000 << 20 | 3 << 48; run(80); H.eq(pic.mix.cl:sub(1, 3), "000", "not for long")
      own = nil; run(200); H.eq(nt(0), "--", "gone"); H.eq(select(2, ch(0)), "----")
      local n = scans
      routes[1][2] = 10; run(400); H.eq(ch(0)[14], 10, "a new output shows"); H.eq(scans, n, "without a scan")
      H.eq(pic.mix.out, 1, "they can be set")
      go(8, { 25, 0, 3 }); run(200); H.eq(wrote[1] .. " " .. wrote[2], "0 3"); H.eq(math.type(wrote[3]) .. math.type(wrote[4]), "integerinteger"); H.eq(ch(0)[14], 3, "Sub 3")
      H.eq(pic.mix["in"][1] .. " " .. pic.mix["in"][2], "2 24"); H.eq(ch(0)[15], nil, "no audio track: no input")
      wrote = nil; go(8, { 26, 0, 3 }); H.eq(wrote, nil, "and none to be set")
      routes[1][3] = 0; run(400); H.eq(ch(0)[15], 0, "Input 1,2"); H.eq(ch(0)[14], 3, "the output is still there")
      go(8, { 26, 0, 16 }); H.eq(ch(0)[15], 16, "at once"); run(400); H.eq(wrote[2], 16); H.eq(ch(0)[15], 16, "Input 1"); H.eq(ch(0)[14], 3)
      deaf = true; go(8, { 26, 0, 5 }); run(800); H.eq(ch(0)[15], 16, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the input of Track 1."); deaf = nil
      local was = E.tracks.IsTrackAudio; E.tracks.IsTrackAudio = function(n) return n == "Track 1" or was(n) end; run(2000)
      wrote = nil; H.eq(ch(0)[13], nil, "no monitor"); go(8, { 13, 0, 1 }); H.eq(wrote, nil)
      routes[1][4] = 2; run(400); H.eq(ch(0)[13][1], 2, "audio monitor: auto"); H.eq(ch(0)[13][2], nil, "no MIDI routing"); H.eq(ch(0)[15], 16); H.eq(ch(0)[14], 3)
      for x = 0, 3 do go(8, { 13, 0, x }); H.eq(ch(0)[13][1], x, "at once"); run(400); H.eq(wrote[2], x); H.eq(ch(0)[13][1], x) end
      H.eq(ch(0)[15], 16, "the input is still there"); H.eq(ch(0)[14], 3); wrote = nil; go(8, { 13, 0, 4 }); H.eq(wrote, nil, "nonsense does nothing")
      deaf = true; go(8, { 13, 0, 1 }); run(800); H.eq(ch(0)[13][1], 3, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the monitor of Track 1."); deaf = nil; E.tracks.IsTrackAudio = was; run(2000)
      H.eq(ch(1)[13][6], nil, "Send To: not known"); wrote = nil; go(8, { 27, 1, 1 }); H.eq(wrote, nil)
      routes[1][3], routes[1][4] = nil, nil
      sends = { ["Track 1"] = "", ["Track 2"] = "", ["Track 7"] = "" }; run(800); H.eq(ch(1)[13][6], 0, "Send To: none"); H.eq(ch(0)[13][6], 0)
      go(8, { 27, 1, 1 }); H.eq(ch(1)[13][6], 1, "at once"); run(400); H.eq(sends["Track 2"], "Track 1"); H.eq(ch(1)[13][6], 1); H.eq(ch(1)[14], 9, "the output is still there")
      sends["Track 1"] = "Track 7"; run(400); H.eq(ch(0)[13][6], -1, "two of that name"); wrote = nil; go(8, { 27, 1, 7 }, { 27, 0, 200 }, { 27, 1, 128 }); H.eq(wrote, nil, "only one that is clear")
      sends["Track 1"] = ""; back = true; go(8, { 27, 0, 2 }); H.eq(pic.mix.say[2], "Track 1 cannot send to Track 2: it would come back to itself."); back = nil
      deaf = true; go(8, { 27, 1, 0 }); run(800); H.eq(ch(1)[13][6], 1, "not taken: the truth shows"); H.eq(pic.mix.say[2], "The MPC did not take the Send To of Track 2."); deaf = nil
      go(8, { 27, 1, 0 }); run(400); H.eq(sends["Track 2"], ""); H.eq(ch(1)[13][6], 0, "off"); sends = nil; routes[1][3] = 16; run(400)
      local function ins(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return pic.mix.ins[i] end end end
      local function fx(id) local t = {}; for i, x in ipairs(ins(id)) do t[i] = x == 0 and "-" or (x < 0 and "!" or "") .. pic.mix.fx[math.abs(x)] end return table.concat(t, ",") end
      H.eq(#pic.mix.ins, #pic.mix.ch); H.eq(ins(0), 0, "inserts: not known")
      fxs = { ["Track 1"] = { { "AIR Reverb", true }, false, { "", true }, { "Track Rec", false } }, ["Track 2"] = { { "A name that has 31 letters or so\195\164", true }, { "AIR Reverb", false } } }
      run(400); H.eq(fx(0), "AIR Reverb,-,,!Track Rec", "the inserts"); H.eq(fx(1), "A name that has 31 letters or so,!AIR Reverb,-,-"); H.eq(#pic.mix.fx, 4, "each name once"); H.eq(ins(6), 0, "two of one name")
      local set = {}
      E.tracks.SetInsertEnabled = function(n, slot, on) assert(type(n) == "string" and math.type(slot) == "integer" and type(on) == "boolean"); if n == "Track 3" then error("no") end fxs[n][slot + 1][2] = on; set[#set + 1] = n .. slot end
      go(4, { 35, 0, 0 }); H.eq(table.concat(set), "Track 10"); H.eq(fx(0), "!AIR Reverb,-,,!Track Rec", "off, at once"); go(4, { 35, 0, 7 }); H.eq(fx(0), "!AIR Reverb,-,,Track Rec", "slot 4 on")
      go(8, { 35, 0, 16 }, { 35, 60, 1 }); H.eq(#set, 2, "nonsense does nothing"); go(8, { 35, 2, 1 }); H.eq(pic.mix.say[2], "The MPC could not switch insert 1 of Track 3.")
      local win, mode, cur = {}, E.engineMode.RequestModeChange, E.tracks.currentTrack.Index
      E.engineMode.RequestModeChange = function(n) win[#win + 1] = cur.value .. n end
      go(20, { 36, 1, 1 }); H.eq(table.concat(win, "|"), "1Track Settings", "the track is selected first"); opened = {}; E.controlSurface.trackFx = { Press = function() win[#win + 1] = cur.value .. "FX" end, Release = function() win[#win] = win[#win] .. "." end }
      go(20, { 36, 0, 0 }); H.eq(win[2], "0FX.", "the list: the button, for the selected track")
      go(20, { 36, 1, 3 }); H.eq(table.concat(opened, "|") .. cur.value, "Track 2/11", "one effect, the track is selected"); H.eq(#win, 2)
      go(20, { 36, 1, 4 }); H.eq(#opened + #win, 3); H.eq(pic.mix.say[2], "There is no effect in insert 3.")
      noWin = true; go(20, { 36, 1, 2 }); H.eq(win[3], "1FX.", "a firmware without it: the list"); noWin = nil; win[3] = nil
      go(20, { 36, 130, 0 }, { 36, 0, 10 }); H.eq(#win + #opened, 3, "tracks only")
      E.engineMode.CurrentPopup.value = "Rename"; go(20, { 36, 1, 0 }); H.eq(#win, 2, "not over another window"); H.eq(pic.mix.say[2], "Close the window on the MPC first."); E.engineMode.CurrentPopup.value = nil
      local select = E.tracks.SetCurrentTrack; E.tracks.SetCurrentTrack = function() end; go(40, { 36, 0, 0 }); go(30); H.eq(#win, 2, "never for another track"); H.eq(pic.mix.say[2], "The MPC did not select the track."); E.tracks.SetCurrentTrack = select
      E.engineMode.RequestModeChange, fxs, cur.value = mode, nil, 2; run(400); H.eq(ins(0), 0)
      wrote = nil
      go(8, { 25, 6, 3 }); H.eq(wrote, nil, "two of one name: not touched"); go(8, { 25, 0, 25 }, { 25, 0, 0 }, { 25, 128, 2 }); go(8, { 25, 0, 100 }, { 25, 1, 105 }); H.eq(wrote, nil, "only what there is")
      H.eq(pic.mix.mono, 2); go(8, { 25, 0, 102 }); H.eq(ch(0)[14], 102, "Out 2"); run(400); H.eq(wrote[2], 102); H.eq(ch(0)[14], 102); go(8, { 25, 0, 3 }); run(400); wrote = nil
      routes[2][1] = nil; run(600); H.eq(scans > n, true, "a track is gone: scan again")
    end
    E.sequencer.Overdub = function() E.sequencer.OverdubState.value = 1 - E.sequencer.OverdubState.value end
    E.controlSurface.record = { Press = function() held = held + 1; E.sequencer.RecordState.value = 1 - E.sequencer.RecordState.value end, Release = function() held = held - 1 end }
    for _, n in ipairs({ "Play", "PlayStart", "Stop" }) do E.sequencer[n] = function(...) assert(select("#", ...) == 0); went = n end end
    E.tracks.IsTrackAudio = function(n) assert(type(n) == "string"); return n == "Track 6" end
    for n, v in pairs({ InputPort = 0x7FFFFFFD, InputChannel = 0, OutputPort = -5, OutputChannel = 4 }) do E.tracks["GetTrack" .. n] = function(t) assert(type(t) == "string"); return v end; E.tracks["SetTrack" .. n] = function(t, x) assert(math.type(x) == "integer"); assert(t == "Track 5"); v = x end end
    E.tracks.GetTrackMonitorState = function(n) assert(type(n) == "string"); return mon[n] or 2 end
    E.tracks.SetTrackMonitorState = function(n, v) assert(type(n) == "string" and math.type(v) == "integer"); mon[n] = v end
    E.tracks.GetAutomationFilterType = function(n) assert(type(n) == "string"); if n:match("^Out") then error("does not exist") end return auto[n] or "Read" end
    E.tracks.SetAutomationFilterType = function(n, v) assert(v == "Off" or v == "Read" or v == "Write"); auto[n] = v end
    local function run(n) for _ = 1, n do if beat then beat = beat + 1 end w.ticks(1) end end
    local function make(...)
      todo = MM.mixops(...)
    end
    local function go(n, ...) make({ 1, 0, 8 }, ...); run(n) end
    function ch(id) for i, c in ipairs(pic.mix.ch) do if c[1] == id then return c, pic.mix.u:sub(4 * i - 3, 4 * i) end end end
    run(400); H.eq(w.S.mix.done, nil, "nobody asked: nothing is read"); H.eq(pic.mix, nil)
    go(100); go(60)
    H.eq(#pic.mix.ch, 20 + 8 + 4 + 16, "every channel once"); H.eq(pic.mix.done, true); H.eq(pic.mix.sel, 2, "the selected one")
    local ids = {}; for _, c in ipairs(pic.mix.ch) do ids[#ids + 1] = c[1] end
    H.eq(table.concat(ids, " ", 19, 22), "18 19 128 129", "in order"); H.eq(#pic.mix.u, 192, "two meters each"); H.eq(select(2, ch(4)), "----", "no insert, no meter")
    tpl(go); tpl2(go); H.eq(ch(4)[2], "Track 5"); H.eq(ch(4)[3], 0x40E080, "colour"); H.eq(ch(4)[5], 8192, "volume"); H.eq(ch(4)[11], 56, "mute, solo and arm are there, all off")
    H.eq(ch(136)[7], -1, "a return has no sends"); H.eq(ch(140)[2], "Out 1/2")
    go(4, { 2, 4, 4000 }, { 3, 4, 0 }, { 6, 4, 16383 })
    H.almost(m.tracks[4].Volume.value, 4000 / 16383, "volume set", 1e-6); H.eq(m.tracks[4].Pan.value, 0, "pan"); H.eq(m.tracks[4].Send3.value, 1, "send 3"); H.eq(m.tracks[4].lastsend3, 1, "through the setter")
    run(4); H.eq(ch(4)[5], 4000, "the picture follows at once")
    go(8, { 8, 4, 1 }, { 9, 4, 1 }, { 10, 4, 1 }); H.eq(m.tracks[4].Mute.value and m.tracks[4].Solo.value and m.tracks[4].RecArm.value, true, "mute, solo, arm"); H.eq(ch(4)[11], 63)
    go(8, { 8, 4, 0 }, { 9, 4, 0 }, { 10, 4, 0 }); H.eq(ch(4)[11], 56, "and off")
    go(8, { 11, 7, 0 }, { 2, 155, 0 }, { 2, 130, 16383 }); H.eq(pic.mix.sel, 7, "select a track"); go(60); H.eq(pic.mix.sel, 7, "the MPC says so too"); H.eq(m.masters[27].Volume.value, 0, "the last output"); H.eq(m.masters[2].Volume.value, 1, "a submix")
    go(8, { 4, 136, 5000 }, { 2, 60, 5000 }, { 10, 140, 1 }); H.eq(m.masters[8].Send1, nil, "nothing is invented")
    H.eq(pic.mix.play, false); go(8, { 14, 0, 1 }); H.eq(went, "Play"); H.eq(pic.mix.play, true, "it plays"); go(8, { 14, 0, 2 }); H.eq(went, "PlayStart"); go(8, { 14, 0, 0 }, { 14, 1, 9 }); H.eq(went, "Stop"); go(8, { 14, 0, 3 }); H.eq(pic.mix.rec, true, "armed"); H.eq(held, 0, "the button is let go"); H.eq(pic.mix.dub, false); go(8, { 14, 0, 3 }); go(8, { 14, 0, 4 }); H.eq(pic.mix.rec, false); H.eq(pic.mix.dub, true, "overdub"); go(8, { 14, 0, 4 }); H.eq(pic.mix.play, false)
    H.eq(ch(4)[12], 1, "automation: read"); H.eq(ch(140)[12], -1, "an output has none"); H.eq(table.concat(ch(4)[13], " "), "2 2147483645 0 -5 4", "MIDI monitor and routing"); H.eq(ch(5)[13], nil, "not on an audio track");
    go(8, { 15, 4, 3 }, { 16, 4, 16 }, { 15, 5, 3 }, { 16, 4, 17 }); go(8, { 17, 4, 0x7FFFFFFD & 16383 }, { 18, 4, 0x7FFFFFFD >> 14 & 16383 }, { 19, 4, 7 | 16 }); H.eq(table.concat(ch(4)[13], " "), "2 2147483645 3 2147483645 16", "channels and the output port")
    go(8, { 17, 4, -7 & 16383 }, { 18, 4, -7 >> 14 & 16383 }, { 19, 4, 15 }, { 19, 6, 1 }); H.eq(ch(4)[13][2], -7, "a device as input"); E.tracks.SetTrackInputPort("Track 5", 11); go(40); H.eq(ch(4)[13][2], 11, "changed on the MPC: here soon")
    E.tracks.SetTrackInputPort("Track 5", 0x7FFFFFFD); E.tracks.SetTrackInputChannel("Track 5", 0); E.tracks.SetTrackOutputPort("Track 5", -5); E.tracks.SetTrackOutputChannel("Track 5", 4); go(40) H.eq(ch(128)[13], nil); go(8, { 13, 4, 3 }, { 13, 5, 1 }, { 13, 6, 4 }); H.eq(ch(4)[13][1], 3, "merge"); H.eq(mon["Track 6"] or mon["Track 7"], nil, "nonsense does nothing"); go(8, { 12, 4, 2 }); H.eq(auto["Track 5"], "Write"); H.eq(ch(4)[12], 2, "write"); go(8, { 12, 4, 0 }, { 12, 140, 2 }, { 12, 5, 3 }); H.eq(ch(4)[12], 0, "off"); H.eq(auto["Track 6"], nil, "nonsense does nothing")
    H.eq(#pic.mix.cl, #pic.mix.ch)
    -- the meters: left and right from the insert, before fader and pan; an older plugin gives one
    sides = 1 << 48 | 1000000 << 24 | 100000
    m.tracks[4].Volume.value, m.tracks[4].Pan.value = 10 ^ (-6 / 40), 0.5
    go(90); H.eq(pic.mix.st, ("-"):rep(48), "a plugin without the switch: no button"); go(8, { 20, 4, 1 }); H.eq(#armed, 0)
    if not both then free, sides = true, 7 << 48; go(400); H.eq(table.concat(assigned, " "), "7>4", "the insert is told its track, without the script of the E16") end
    sides = 7 << 48 | 1000000 << 24 | 100000; go(20); H.eq(pic.mix.st:sub(1, 6), "----1-", "armed for stems"); H.eq(#pic.mix.st, 48)
    go(8, { 20, 4, 0 }, { 20, 5, 0 }); H.eq(armed[1], 7, "the instance of that track"); H.eq(#armed, 1, "a track without the insert has none"); H.eq(stem, 0, "switched off")
    sides = 3 << 48 | 1000000 << 24 | 100000; go(20); H.eq(pic.mix.st:sub(5, 5), "0", "and the page shows it")
    go(8, { 14, 0, 5 }); go(40, { 20, 4, 1 }); H.eq(#armed, 1, "not while it records"); H.eq(pic.rec, 2, "started from here"); H.eq(table.concat(pic.mix.stems, " "), "65 1 0 0", "seconds, channels, no error")
    go(8, { 14, 0, 5 }); go(60); H.eq(pic.rec, 0, "and stopped")
    if not both then sides = (7 | 2 << 3) << 48; run(1); sides = 7 << 48; go(20); H.eq(pic.rec, 2, "started in the plugin"); sides = (7 | 1 << 3) << 48; run(1); sides = 7 << 48; go(60); H.eq(pic.rec, 0, "stopped in the plugin") end
    go(8, { 14, 0, 6 }); go(40); H.eq(pic.rec, 1, "the outputs"); H.eq(table.concat(pic.mix.master, " "), "9 0 0 0"); go(8, { 14, 0, 6 }); go(60); H.eq(pic.rec, 0)
    go(8, { 14, 5, 15 }, { 14, 6, 17 }); go(40); H.eq(pic.rec, 3, "both recorders at once"); go(8, { 14, 5, 15 }); go(40); H.eq(pic.rec, 3, "start twice: it goes on")
    go(8, { 14, 5, 14 }, { 14, 6, 16 }); go(60); H.eq(pic.rec, 0, "both stopped"); go(8, { 14, 5, 14 }, { 14, 6, 16 }); go(60); H.eq(pic.rec, 0, "stop twice: nothing starts")
    stem = 9; go(40, { 14, 0, 5 }); H.eq(pic.rec, 0); H.eq(pic.mix.stems[3], 8, "nothing is armed"); H.eq(pic.mix.stems[4], 1, "one failure"); armed, stem = {}, 0; w.S.stem.fails, w.S.stem.err = nil, nil
    sides = 7 << 48 | 1000000 << 24 | 100000
    go(90); H.eq(select(2, ch(4)), "7f55", "left 0 dB, right -20 dB")
    m.tracks[4].Pan.value = 0; go(100); go(100); H.eq(select(2, ch(4)), "7f00", "panned to the left"); m.tracks[4].Pan.value = 0.5
    m.tracks[4].Mute.value = true; go(20); H.eq(select(2, ch(4)), "0000", "muted"); m.tracks[4].Mute.value = false
    sides = 0; m.tracks[4].Volume.value = 4000 / 16383
    m.tracks[3].Volume.value = 0.25; go(20); H.eq(ch(3)[5], 4096, "moved on the MPC, on the screen here: soon")
    m.tracks[17].Volume.value = 0.25; go(110); H.eq(ch(17)[5], 4096, "elsewhere: a bit later")
    m.tracks[20] = MM.track("New", 0.5, 1); m.tracks[1].Name.value = "Renamed \"x\""; go(140); H.eq(ch(20)[2], "New", "a new track"); H.eq(ch(1)[2], "Renamed \"x\"", "a new name")
    m.tracks[20].Name.value = ""; go(140); H.eq(ch(20), nil, "a deleted one")
    E.engineMode.CurrentPopup.value = "Something"; go(40, { 2, 4, 9000 }); H.eq(pic.mix.pop, true, "a window is open"); H.almost(m.tracks[4].Volume.value, 4000 / 16383, "hands off", 1e-6)
    E.engineMode.CurrentPopup.value = nil; go(40, { 2, 4, 9000 }); H.eq(pic.mix.pop, false); H.eq(ch(4)[5], 9000, "and on again")
    run(200); H.eq(pic.mix, nil, "nobody looks any more"); H.eq(w.errors(), nil, "no errors")
  end
end)

H.test("the clip matrix of the web page: slots, launching, rows, settings that stay", function()
  local pic, todo
  -- the settings of the MPC: `now` is what counts, `disk` what was saved last. SetUserSetting loads everything from there.
  local KEYS = { "fixedLengthRecording", "NewClip.DefaultLengthBars", "clipRecordLaunch", "clipRecordTo", "recArmMode", "ClipMatrix.tapSlotSelects", "ClipMatrix.showArrangementInMatrix", "metronomePlay" }
  local now, disk, saves, plugin, states, quant = {}, {}, 0, true, nil, 5
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end, { app = "webmixer" })
  local function lib(_, sym)
    if sym == "live_library_call" then return function(cmd, c, r) if cmd == 0 then return 1, 3, 0, 0, 0 end
      if cmd == 19 and states then
        local v = { 0, 0, 0, 0 }
        for i = 0, 3 do for k = 0, 15 do v[i + 1] = v[i + 1] | states.slot(c + k, r + i) << 4 * k end end
        return 1, table.unpack(v)
      elseif cmd == 20 and states then
        local v = { 0, 0, 0, 0 }
        for k = 0, 15 do v[1] = v[1] | states.row(r + k) << 4 * k end
        for k = 0, 23 do v[k // 8 + 2] = v[k // 8 + 2] | (states.pos[c + k] or 255) << 8 * (k % 8) end
        return 1, table.unpack(v)
      elseif cmd == 17 and plugin then
        return 1, now[KEYS[1]] | now[KEYS[3]] << 4 | now[KEYS[4]] << 8 | now[KEYS[5]] << 12 | now[KEYS[6]] << 16 | now[KEYS[7]] << 20, now[KEYS[2]], now.metronomePlay, quant + 1
      elseif cmd == 21 and plugin == true then if c < 1 or c > 9 or c == 6 then return -2, 0, 0, 0, 0 end quant = c; return 1, 0, 0, 0, 0
      elseif cmd == 18 and plugin == true then saves = saves + 1; for _, k in ipairs(KEYS) do disk[k] = now[k] end return 1, 0, 0, 0, 0 end
      return 0, 0, 0, 0, 0
    end end
    return page(_, sym)
  end
  for _, kind in ipairs({ "plugin", "no plugin" }) do
    for i, k in ipairs(KEYS) do now[k], disk[k] = i == 2 and 4 or 0, i == 2 and 4 or 0 end
    now.clipRecordLaunch, now.metronomePlay, saves, plugin = 3, 1, 0, true     -- changed on the MPC, not saved yet
    local w = pair({ ntracks = 24, lib = lib, default = true })
    local m, E = w.m, w.m.env.mpc
    E.tracks.currentTrack = { Index = { value = 2 } }
    local rows, clips, log, sel = 21, {}, {}, { 0, 1 }                -- the arrangement and 20 rows
    local function at(c, r) assert(math.type(c) == "integer" and math.type(r) == "integer"); return clips[c * 1000 + r] end
    local function did(...) log[#log + 1] = table.concat({ ... }, " ") end
    clips[2001] = { "Beat", 0xFF2038FF, 2 }; clips[2003] = { 'Say "hi"', 0xFFFF0000, 4 }; clips[20018] = { "Far", 0xFF00FF00, 7 }; clips[0] = { "", 0xFF111111, 4 }
    E.clipMatrix = {
      GetRows = function() return rows end, GetSelectedClipColumn = function() return sel[1] end, GetSelectedClipRow = function() return sel[2] end,
      HasClip = function(c, r) return at(c, r) ~= nil end, GetClipName = function(c, r) return at(c, r)[1] end, GetClipColour = function(c, r) return at(c, r)[2] end,
      ClipIsPlaying = function(c, r) return at(c, r)[3] == 4 end, ClipIsRecording = function(c, r) return at(c, r)[3] == 7 end, ClipIsStopped = function(c, r) return at(c, r)[3] == 2 end,
      TriggerClip = function(c, r) did("trigger", c, r); at(c, r)[3] = 3 end, SelectClip = function(c, r) did("select", c, r); sel = { c, r } end, TriggerArrangeTrack = function(c) did("arrange", c) end,
      CreateClip = function(c, r) assert(not at(c, r)); did("create", c, r); clips[c * 1000 + r] = { "New", 0xFFFFFFFF, 2 } end, DeleteClip = function(c, r) did("delete", c, r); clips[c * 1000 + r] = nil end,
      CopyClip = function(a, b, c, d) did("copy", a, b, c, d); clips[c * 1000 + d] = { at(a, b)[1], at(a, b)[2], 2 } end, SetClipName = function(c, r, n) did("name", c, r, n); at(c, r)[1] = n end,
      StopTrackClips = function(c) did("stop", c) end, StopAllClips = function() did("stop all") end, TriggerRow = function(r) did("row", r) end,
      InsertRows = function(r, n) did("insert", r, n); rows = rows + n end, InsertRowAndCapture = function(r) did("capture", r) end, ClearRow = function(r) did("clear", r) end,
      DeleteRow = function(r) did("remove", r); rows = rows - 1 end, CopyRow = function(a, b) did("copy row", a, b) end }
    E.clipMatrixAperture = { OriginX = { value = 5 }, OriginY = { value = 1 } }
    E.sequencer = E.sequencer or {}
    local bpm, cnt = 128, false
    E.sequencer.IsPlaying = function() return true end
    E.sequencer.GetBPM = function() return bpm end; E.sequencer.SetBPM = function(x) bpm = x end
    E.sequencer.GetMetronomeEnabled = function() return now.metronomePlay ~= 0 end; E.sequencer.SetMetronomeEnabled = function(x) now.metronomePlay = x and 1 or 0 end
    E.sequencer.GetCountInEnable = function() return cnt end; E.sequencer.SetCountInEnable = function(x) assert(type(x) == "boolean"); cnt = x end
    E.engine = { SetUserSetting = function(k, x) assert(math.type(x) == "integer" and disk[k], "a key the MPC knows"); disk[k] = x; for _, n in ipairs(KEYS) do now[n] = disk[n] end end }
    w.S.clipMatrixAperture = setmetatable({}, { __index = function(_, k) error("the window on the MPC is not touched: " .. tostring(k)) end })
    states = kind == "plugin" and { slot = function(c, r) local x = clips[c * 1000 + r]; return x and x[3] or c < 24 and r < rows and 1 or 0 end, row = function(r) return r == 3 and 4 or r < rows and 2 or 0 end, pos = { [2] = 125, [20] = 0, [23] = 250 } } or nil
    local function run(n) w.ticks(n) end
    local first, count, top, high = 0, 24, 0, 21
    local function go(n, ...)
      local list = { { 1, first, count }, { 28, top, high }, ... }
      while #list > 0 do
        local b = {}
        for i = 1, math.min(4, #list) do b[i] = table.remove(list, 1) end
        todo = MM.mixops(table.unpack(b)); run(4)
      end
      run(n)
    end
    local function slot(c, r) local k = pic.mix.clip; return tonumber(k.s:sub((r - k.y) * k.w + c - k.x + 1, (r - k.y) * k.w + c - k.x + 1), 16) end
    local function info(c, r) for _, x in ipairs(pic.mix.clip.i) do if x[1] == c and x[2] == r then return x end end end
    local function last() local x = log[#log]; return x end
    run(200); todo = MM.mixops({ 1, 0, 8 }); run(60); H.eq(pic.mix ~= nil, true); H.eq(pic.mix.clip, nil, "only when the page asks")
    go(100); go(100); go(100)
    do                                                             -- the window Clip Settings, only for the clip that was meant
      local win, was, pick = {}, E.engineMode.RequestModeChange, E.clipMatrix.SelectClip
      E.tracks.SetCurrentTrack = function(n) E.tracks.currentTrack.Index.value = type(n) == "string" and tonumber(n:match("%d+")) - 1 or n end
      E.engineMode.RequestModeChange = function(n) win[#win + 1] = sel[1] .. "/" .. sel[2] .. n end
      go(20, { 29, 0, 7 * 256 }); go(20, { 29, 2, 7 * 256 + 2 }); H.eq(#win, 0, "no clip, no window")
      go(20, { 29, 2, 7 * 256 + 3 }); H.eq(table.concat(win), "2/3Clip Settings")
      E.clipMatrix.SelectClip = function() end; go(20, { 29, 2, 7 * 256 + 1 }); H.eq(#win, 1, "never for another clip"); H.eq(pic.mix.say[2], "The MPC did not select the clip.")
      E.clipMatrix.SelectClip, E.engineMode.RequestModeChange = pick, was; sel = { 0, 1 }; go(100)
      for i = #log, 1, -1 do log[i] = nil end
    end
    local k = pic.mix.clip
    H.eq(k.w .. "x" .. k.h .. " " .. #k.s .. " " .. #k.r, "24x21 504 21", kind .. ": every slot"); H.eq(k.rows, 21)
    H.eq(slot(2, 1), 2, kind .. ": stopped"); H.eq(slot(2, 3), 4, "playing"); H.eq(slot(20, 18), 7, "recording, far away"); H.eq(slot(2, 2), 1, "empty"); H.eq(slot(0, 0), 4, "the arrangement")
    H.eq(k.p, kind == "plugin" and "ffff7d" .. ("ff"):rep(17) .. "00ffff" .. "fa" or ("ff"):rep(24), "how far they are")
    H.eq(info(2, 1)[4], "Beat"); H.eq(info(2, 1)[3], 0x2038FF); H.eq(info(2, 3)[4], 'Say "hi"'); H.eq(info(20, 18)[4], "Far"); H.eq(info(2, 2), nil)
    H.eq(k.sel[1] .. " " .. k.sel[2] .. " " .. k.org[1] .. " " .. k.org[2], "0 1 5 1", "the selection and what the MPC shows"); H.eq(k.bpm, 128); H.eq(k.met, true); H.eq(k.cnt, false)
    H.eq(k.r:sub(1, 4), kind == "plugin" and "2224" or "0000", "the rows")
    H.eq(table.concat(k.set, " "), "0 4 3 0 0 0 0", "the settings as they are, not as they were saved")
    first, count, top, high = 16, 8, 16, 6; go(100); H.eq(pic.mix.clip.x .. " " .. pic.mix.clip.y .. " " .. #pic.mix.clip.s, "16 16 48", "scrolled"); H.eq(slot(20, 18), 7); H.eq(slot(20, 21), 0, "below the last row")
    first, count, top, high = 0, 8, 0, 8; go(100)
    clips[2001][3] = 4; go(20); H.eq(slot(2, 1), 4, "changes show at once"); clips[2001] = { "Other", 0xFF123456, 2 }; go(60); H.eq(info(2, 1)[4], "Other"); H.eq(info(2, 1)[3], 0x123456)
    -- launching
    go(20, { 29, 2, 1 }); H.eq(last(), "trigger 2 1"); H.eq(#log, 1, "not selected: the MPC does not want it"); H.eq(slot(2, 1), 3, "it waits")
    now["ClipMatrix.tapSlotSelects"] = 1; go(40); go(8, { 29, 2, 1 }); H.eq(log[2] .. ", " .. log[3], "select 2 1, trigger 2 1", "as set on the MPC")
    go(8, { 29, 2, 0 }); H.eq(last(), "arrange 2"); go(8, { 29, 3, 1 << 8 | 2 }); H.eq(last(), "select 3 2"); go(8, { 29, 3, 6 << 8 | 2 }); H.eq(last(), "stop 3")
    go(20, { 29, 3, 2 << 8 | 2 }); H.eq(last(), "create 3 2"); H.eq(slot(3, 2), 2); local n = #log; go(8, { 29, 3, 2 << 8 | 2 }, { 29, 60, 1 }, { 29, 3, 2 << 8 }); H.eq(#log, n, "one is there, no such track, not in the arrangement")
    go(8, { 34, 2, 3 }, { 29, 4, 4 << 8 | 5 }); H.eq(last(), "copy 2 3 4 5"); n = #log; go(8, { 34, 2, 3 }, { 29, 2, 4 << 8 | 1 }); H.eq(#log, n, "never over another clip"); go(8, { 34, 7, 7 }, { 29, 5, 4 << 8 | 1 }); H.eq(#log, n); H.eq(pic.mix.say[2], "The copied clip is gone.")
    local function sum(t) local s = 0; for i = 1, #t do s = (s * 31 + t:byte(i)) % 16381 end return s end
    go(8, { 33, 2, sum("Beat") }, { 29, 2, 3 << 8 | 1 }); H.eq(#log, n, "another clip than the one on the screen"); H.eq(pic.mix.say[2], "The clips have changed, nothing was done. Please try again.")
    go(8, { 29, 2, 3 << 8 | 1 }); H.eq(#log, n, "nor without the name")
    go(8, { 22, 0, 72 }, { 22, 1, 105 }, { 24, 2, sum("Hi") }, { 33, 2, sum("Other") }, { 29, 2, 5 << 8 | 1 }); H.eq(last(), "name 2 1 Hi"); go(20); H.eq(info(2, 1)[4], "Hi"); go(8, { 33, 2, sum("Hi") }, { 29, 2, 5 << 8 | 1 }); H.eq(clips[2001][1], "Hi", "no text, no name")
    go(20, { 33, 2, sum("Hi") }, { 29, 2, 3 << 8 | 1 }); H.eq(last(), "delete 2 1"); H.eq(slot(2, 1), 1); H.eq(info(2, 1), nil)
    -- rows
    go(8, { 30, 3, 0 }); H.eq(last(), "row 3"); go(8, { 30, 0, 7 }); H.eq(last(), "stop all"); go(8, { 30, 3, 1 }); H.eq(last(), "insert 3 1"); go(8, { 30, 3, 1 | 8 << 4 }); H.eq(last(), "insert 3 8"); go(8, { 30, 3, 3 }); H.eq(last(), "capture 3"); go(8, { 30, 3, 6 | 5 << 4 }); H.eq(last(), "copy row 5 3"); go(8, { 30, 3, 6 }); H.eq(last(), "copy row 0 3", "from the arrangement")
    n = #log; go(8, { 30, 3, 5 | 21 << 4 }, { 30, 3, 4 }); H.eq(#log, n, "the rows have changed since"); go(8, { 30, 0, 5 | 30 << 4 }, { 30, 0, 1 }, { 30, 0, 3 }); H.eq(#log, n, "the arrangement stays"); go(8, { 30, 3, 5 | 30 << 4 }); H.eq(last(), "remove 3"); go(8, { 30, 3, 4 | 29 << 4 }); H.eq(last(), "clear 3")
    go(60); H.eq(pic.mix.clip.rows, 29)
    -- the settings: one changes, all others stay
    now.clipRecordLaunch, now.metronomePlay, now.recArmMode, saves = 2, 1, 1, 0
    go(60, { 31, 0, 1 }); H.eq(saves, 1, "saved first"); H.eq(table.concat(pic.mix.clip.set, " "), "1 4 2 0 1 1 0", "fixed length on, nothing else moved"); H.eq(pic.mix.clip.met, true, "nor the metronome")
    go(60, { 31, 1, 8 }, { 31, 3, 1 }); H.eq(table.concat(pic.mix.clip.set, " "), "1 8 2 1 1 1 0"); n = saves; go(8, { 31, 1, 8 }, { 31, 1, 0 }, { 31, 2, 4 }, { 31, 10, 1 }); H.eq(saves, n, "nothing to do, nonsense")
    go(60, { 31, 7, 0 }, { 31, 8, 1 }); H.eq(pic.mix.clip.met, false); H.eq(pic.mix.clip.cnt, true); H.eq(saves, n, "these have functions of their own")
    H.eq(pic.mix.clip.q, 5, "launch quantization"); go(20, { 31, 9, 8 }); H.eq(quant, 8); H.eq(pic.mix.clip.q, 8); quant = 2; go(40); H.eq(pic.mix.clip.q, 2, "changed on the MPC"); go(8, { 31, 9, 6 }); H.eq(quant, 2, "no such value"); quant = 5; H.eq(saves, n)
    go(8, { 32, 0, 6425 }); H.eq(bpm, 128.5); go(8, { 32, 0, 100 }); H.eq(bpm, 128.5)
    plugin = "reads"; go(60, { 31, 0, 0 }); H.eq(now.fixedLengthRecording, 1, "cannot save: hands off"); H.eq(pic.mix.say[2], "The MPC could not save its settings first, so nothing was changed.")
    plugin = false; go(60, { 31, 0, 0 }); H.eq(now.fixedLengthRecording, 1); H.eq(pic.mix.clip.set, nil, "an older plugin: no settings"); H.eq(pic.mix.clip.q, nil)
    n = #log; E.engineMode.CurrentPopup.value = "Something"; go(8, { 29, 2, 3 }, { 30, 3, 0 }, { 31, 7, 1 }, { 32, 0, 5000 }); H.eq(#log, n, "a window is open: hands off"); H.eq(bpm, 128.5); E.engineMode.CurrentPopup.value = nil
    run(200); todo = MM.mixops({ 1, 0, 8 }); run(60); H.eq(pic.mix.clip, nil, "nobody looks any more"); H.eq(w.errors(), nil, "no errors")
  end
end)

H.test("the panel beside the clips: a clip, its row, the arrangement", function()
  local pic, todo, sent, old = nil, nil, {}, false
  local clip = { 0, 7680, 0, 3840, 1, 0, 1, 0, 0xFF40E080 }                    -- start, end, loop start and end, loop, legato, mode, quantization, colour
  local rows = {}; for r = 1, 9 do rows[r] = { act = 0, pos = 0, bpm = 0, snap = 0, color = nil } end
  local arr = { 0, 15360, 1, { 2, 1, 30 }, { 6, 0, 0 } }
  local function vst(cmd, a, b, c, d)
    if cmd == 0 then return 1, 3, 0, 0, 0 end
    for _, x in ipairs({ a, b, c, d }) do assert(math.type(x) == "integer", "integers only") end
    if old then return 0, 0, 0, 0, 0 end
    if cmd == 24 then
      if a ~= 2 or b ~= 3 then return -2, 0, 0, 0, 0 end
      return 1, clip[1] | clip[2] << 32, clip[3] | clip[4] << 32, clip[9] | clip[8] << 32 | clip[7] << 40 | clip[5] << 44 | clip[6] << 45 | 127 << 48, 3 | 960 << 16
    elseif cmd == 25 then
      local r = rows[a]; if not r then return -2, 0, 0, 0, 0 end
      return 1, r.color and r.color | 1 << 32 or 0, r.act > 0 and r.pos | r.act << 32 or 0, (r.bpm > 0 and string.unpack("<I4", string.pack("<f", r.bpm)) | 1 << 32 or 0) | r.snap << 33, 0
    elseif cmd == 26 then local p, q, s, t = string.unpack("<i8i8i8i8", (((a == 5 and ("x"):rep(31) .. "\xC3" or a == 6 and "Stra\xC3\x9Fe \xC3\xA4" or "Row \"" .. a .. "\" ")) .. ("\0"):rep(32)):sub(1, 32)); return 1, p, q, s, t
    elseif cmd == 27 then local p, q = arr[4], arr[5]; return 1, arr[1] | arr[2] << 32, p[1] | p[2] << 20 | p[3] << 32 | arr[3] << 62, q[1] | q[2] << 20 | q[3] << 32, 0
    elseif cmd == 28 then
      sent[#sent + 1] = table.concat({ a, b & 0xFFFF, b >> 16, c, d }, " ")
      if a == 16 then rows[b >> 16].act = c + 1; rows[b >> 16].pos = d elseif a == 17 or a == 18 then rows[b >> 16].snap = 18 - a elseif a == 19 then rows[b >> 16].bpm = 0
      elseif a < 5 then clip[({ [0] = 7, 8, 9, 6, 5 })[a]] = c elseif a < 7 then arr[a - 4] = c end
      return 1, 0, 0, 0, 0
    end
    return 0, 0, 0, 0, 0
  end
  local page = MM.page(function(t) pic = J.decode(t) end, function() local b = todo; todo = nil return b end, { app = "webmixer" })
  local function lib(_, sym)
    if sym == "live_library_call" then return vst end
    return page(_, sym)
  end
  local w = pair({ ntracks = 24, lib = lib, default = true })
  local E, log, sel, win = w.m.env.mpc, {}, { 0, 1 }, {}
  local function did(...) log[#log + 1] = table.concat({ ... }, " ") end
  E.clipMatrix = { GetRows = function() return 10 end, HasClip = function(c, r) return c == 2 and r == 3 or c == 5 and r == 3 end, GetClipName = function() return "Beat" end, GetClipColour = function() return clip[9] end,
    ClipIsStopped = function() return true end, ClipIsPlaying = function() return false end, ClipIsRecording = function() return false end, GetSelectedClipColumn = function() return sel[1] end, GetSelectedClipRow = function() return sel[2] end,
    SelectClip = function(c, r) sel = { c, r } end, FlattenClip = function(c, r) did("flatten", c, r) end, FlattenClipElastique = function(c, r) did("elastique", c, r) end, EditClip = function(c, r) did("edit", c, r) end,
    SetRowColour = function(r, x) did("row colour", r, x); rows[r].color = x end, SetRowTempoTrigger = function(r, x) did("tempo", r, x); rows[r].bpm = x end }
  for i, n in ipairs({ "SetClipStart", "SetClipEnd", "SetClipLoopStart", "SetClipLoopEnd" }) do E.clipMatrix[n] = function(c, r, x) assert(math.type(x) == "integer"); did(n, c, r, x); clip[i] = x end end
  E.sequencer = E.sequencer or {}
  local loop = false
  E.sequencer.GetLoop = function() return loop end; E.sequencer.SetLoop = function(x) assert(type(x) == "boolean"); loop = x end
  E.sequencer.recorderProperties = { EnablePunchIn = function(x) arr[3] = x and 1 or 0 end, SetPunchInStartBBP = function(...) did("in", ...) end, SetPunchInEndBBP = function(...) did("out", ...) end }
  E.tracks.currentTrack = { Index = { value = 2 } }; E.tracks.SetCurrentTrack = function(n) E.tracks.currentTrack.Index.value = type(n) == "string" and tonumber(n:match("%d+")) - 1 or n end
  E.engineMode.RequestModeChange = function(n) win[#win + 1] = sel[1] .. "/" .. sel[2] .. n end
  local at = { 2, 3 }
  local function go(n, ...)
    local list = { { 1, 0, 24 }, { 28, 0, 10 }, at and { 37, at[1], at[2] }, ... }
    while #list > 0 do
      local b = {}
      for i = 1, math.min(4, #list) do b[i] = table.remove(list, 1) end
      todo = MM.mixops(table.unpack(b)); w.ticks(4)
    end
    w.ticks(n)
  end
  local function set(f, x, c, r)                           -- as clips.js sends it
    local lo = x & 0x3FFF
    go(16, { 38, f, x >> 14 | ((lo ~ lo >> 4 ~ lo >> 8 ~ lo >> 12) & 15) << 10 }, { 39, f, lo }, { 40, f, (c or at[1] % 128) << 7 | (r or at[2]) })
  end
  local function one(k) return pic.mix.clip.one[k] and table.concat((function() local t = {} for i, x in ipairs(pic.mix.clip.one[k]) do t[i] = tostring(x) end return t end)(), " ") end
  w.ticks(200); go(100); go(100); go(100)
  H.eq(one("clip"), "0 7680 0 3840 1 0 1 0 " .. 0x40E080 .. " 127 3 960 0"); H.eq(one("row"):match('^%-1 0 0 0%.0 0 Row "3" $') ~= nil, true, one("row")); H.eq(one("arr"), nil)
  set(0, 0); H.eq(sent[1], "0 2 3 0 0", "launch mode"); H.eq(pic.mix.clip.one.clip[7], 0); set(1, 5); H.eq(sent[2], "1 2 3 5 0"); set(3, 1); set(4, 0); H.eq(clip[6] .. clip[5], "10", "legato, loop")
  set(2, 0x102030); H.eq(clip[9], 0xFF102030, "colour"); set(11, 0); H.eq(clip[9], 0); H.eq(pic.mix.clip.one.clip[9], -1, "as the track")
  set(8, 200000); H.eq(log[#log], "SetClipEnd 2 3 200000", "more than 16 bits"); set(7, 200000); H.eq(#log, 1, "the start stays before the end"); set(9, 3840); H.eq(#log, 1); set(10, 100000); set(9, 3840); H.eq(log[#log], "SetClipLoopStart 2 3 3840"); set(7, 960); H.eq(clip[1], 960)
  local n = #sent + #log
  go(16, { 38, 0, 1 }, { 39, 0, 5 }, { 40, 0, 2 << 7 | 3 }); go(16, { 40, 0, 2 << 7 | 3 }); H.eq(#sent + #log, n, "half of a number does nothing"); set(0, 1, 4, 3); set(0, 1, 2, 12); H.eq(#sent + #log, n, "no clip, no row")
  set(26, 0); set(27, 0); set(28, 0); H.eq(table.concat(log, ",", #log - 2), "flatten 2 3,elastique 2 3,edit 2 3"); set(29, 0); go(20); H.eq(win[1], "2/3Copy Clip To Arrangment"); set(30, 0); go(20); H.eq(win[2], "2/3Grid View")
  -- the row
  set(24, 0x334455); H.eq(log[#log], "row colour 3 " .. 0xFF334455); H.eq(pic.mix.clip.one.row[1], 0x334455); set(25, 0); H.eq(sent[#sent - 1] .. "," .. sent[#sent], "2 2 3 " .. 0xFF334455 .. " 0,2 5 3 " .. 0xFF334455 .. " 0", "for every clip in it")
  set(23, 5025); H.eq(log[#log], "tempo 3 100.5"); H.eq(pic.mix.clip.one.row[4], 100.5); set(23, 0); H.eq(pic.mix.clip.one.row[4], 0.0); n = #log; set(23, 100); H.eq(#log, n)
  set(17, 960); H.eq(rows[3].act, 0, "no action, no time"); set(16, 5); H.eq(rows[3].act .. " " .. rows[3].pos, "5 15360", "to next"); set(17, 1920); H.eq(rows[3].act .. " " .. rows[3].pos, "5 1920"); set(16, 12); H.eq(rows[3].act .. " " .. rows[3].pos, "12 1920", "the time stays"); H.eq(pic.mix.clip.one.row[2] .. " " .. pic.mix.clip.one.row[3], "12 1920")
  set(19, 0); H.eq(rows[1].act .. " " .. rows[9].act .. " " .. rows[9].pos, "12 12 1920", "all rows"); set(20, 0); H.eq(rows[1].act + rows[3].act + rows[9].act, 0)
  set(21, 0); H.eq(rows[3].snap, 1); H.eq(pic.mix.clip.one.row[5], 1); set(22, 0); H.eq(rows[3].snap, 0)
  at = { 155, 4 }; go(40); H.eq(one("clip"), nil, "a row alone"); H.eq(pic.mix.clip.one.r, 4); set(21, 0, 0); H.eq(rows[4].snap, 1)
  at = { 155, 5 }; go(40); H.eq(pic.mix.clip.one.row[6], ("x"):rep(31), "a name cut in the middle of a character"); at = { 155, 6 }; go(40); H.eq(pic.mix.clip.one.row[6], "Stra\xC3\x9Fe \xC3\xA4")
  -- the arrangement
  at = { 0, 0 }; go(40); H.eq(one("arr"), "0 0 15360 1 8670 23040 4 960", "loop and punch in pulses"); set(12, 1); H.eq(loop, true); H.eq(pic.mix.clip.one.arr[1], 1); set(6, 3840); set(5, 960); H.eq(arr[1] .. " " .. arr[2], "960 3840"); set(5, 3840); H.eq(arr[1], 960)
  set(13, 0); H.eq(arr[3], 0); set(14, 3840 + 960 + 5); H.eq(log[#log], "in 2 2 5"); set(15, 7680); H.eq(log[#log], "in 2 2 5", "not before punch in"); H.eq(pic.mix.say[2], "Punch in has to be before punch out."); set(15, 11520); H.eq(log[#log], "out 4 1 0")
  n = #sent + #log; set(0, 1); set(24, 5); H.eq(#sent + #log, n, "neither a clip nor a row"); at = { 2, 3 }; go(20); set(12, 0); H.eq(loop, true, "and the other way round")
  E.engineMode.CurrentPopup.value = "Something"; set(0, 1); H.eq(#sent + #log, n, "a window is open: hands off"); E.engineMode.CurrentPopup.value = nil
  old = true; go(100); H.eq(one("clip") or one("row"), nil, "an older plugin"); set(0, 1); old = false; at = nil; for _ = 1, 4 do go(50) end H.eq(pic.mix.clip.one, nil, "nobody looks at it")
  H.eq(w.S.mix.clip.bad, nil, "none in the panel"); H.eq(w.errors(), nil, "no errors")
end)

H.test("a part is missing: the MPC says so on its screen", function()
  local w, shown = pair({ ntracks = 2, lib = function() return nil, "no such file" end }), {}
  local M = w.m.env.mpc
  M.engineMode.CurrentPopup.value, M.engineMode.CurrentMode = "No Popup", { value = "Main Mode" }
  M.ui = { popups = { ShowInfoPopup = function(a, b) shown[#shown + 1] = a .. ": " .. b; M.engineMode.CurrentPopup.value = "MPC Question" end } }
  w.ticks(700); H.eq(#shown, 1); assert(shown[1]:find("Live Library is not installed", 1, true))
  M.engineMode.CurrentPopup.value = "No Popup"; w.ticks(1000); H.eq(#shown, 1, "once"); H.eq(w.errors(), nil)
end)

H.run()
