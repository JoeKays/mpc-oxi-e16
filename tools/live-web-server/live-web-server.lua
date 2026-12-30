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
