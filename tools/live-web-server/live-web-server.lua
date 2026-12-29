-- live-web-server.lua: a web page for a controller script. Copy the closure into yours, as with live-library.lua, which it needs.
-- The server (live-web-server.c) is a program of its own, installed once for all scripts. README.md has the whole way.
--   local web = webserver(livelib, "myapp")     -- myapp = the add-in folder with web.conf and the page
return (function()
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
