-- shared/levels.lua -- the meters of the MPC itself, after the fader, and the velocity of the notes, for every script that wants them
-- (tools/embed-libs.py copies the closure). The library reads them for any channel, no insert needed.
--   local L = levels{ lib = livelib, log = f(text), strip = f(id) -> the object of a channel, clip = f(id) }
--   L.read(tick, ids, quiet)   ids: tracks 0-127, submixes 128-135, returns 136-139; quiet = a window is open, switch nothing on
--   L.nat[id] = { left, right, velocity 0-127, tick }
-- The library knows channels by a page number: L.page[key of the name]. L.walk(tick) finds them, or a script that walks anyway
-- puts its own table there; L.due ~= nil = somebody has to look again.
return (function()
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
