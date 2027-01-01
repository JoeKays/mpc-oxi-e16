-- test_ask.lua -- the windows of live-web-server.lua on the MPC: the question who may open the pages, and what counts as an answer.
-- Run from the repo root: lua5.4 tests/test_ask.lua
local H = dofile("tests/harness.lua")

local function setup(first)
  local w = { pop = "New Project", mode = "Main Mode", shown = {}, calls = {}, logs = {}, code = { ["-q"] = first or 10, ["-o"] = 0, ["-n"] = 0 }, ip = "192.168.1.5\nmpc-live-iii\n" }
  local function prop(k) return setmetatable({}, { __index = function() return w[k] end }) end
  mpc = { engineMode = { CurrentPopup = prop("pop"), CurrentMode = prop("mode") }, ui = { popups = {
    ShowInfoPopup = function(a, b) w.shown[#w.shown + 1] = a .. ": " .. b; w.pop = "MPC Question" end,
    CloseCurrentPopup = function() w.closed = (w.closed or 0) + 1; w.pop = "No Popup" end } } }
  local lib = { exists = function() return not w.none end, start = function(_, a) w.calls[#w.calls + 1] = a or "start"; return w.code[a] or 0 end,
    read = function(p) H.eq(p, "/dev/shm/live-web-server/address"); return w.ip end }
  local web = dofile("build/parts/live-web-server/source/live-web-server.lua")(lib, "x")
  function w.run(n) for _ = 1, n do web.step() end end
  function w.did() return table.concat(w.calls, " ") end
  web.ask(function(s) w.logs[#w.logs + 1] = s end)
  w.web = web
  return w
end
local function asked() local w = setup(); w.pop = "No Popup"; w.run(251); H.eq(#w.shown, 1, "it asks"); w.run(100); return w end

H.test("the question waits until the MPC has started", function()
  local w = setup()
  w.run(2000); H.eq(#w.shown, 0, "not over another window")
  w.pop = "No Popup"; w.run(200); w.pop = "Progress"; w.run(5); w.pop = "No Popup"; w.run(200); H.eq(#w.shown, 0, "nor right after one")
  w.run(60); H.eq(#w.shown, 1); assert(w.shown[1]:find("OK = yes\nButton MENU = no", 1, true))
end)
H.test("OK opens the pages and shows the address", function()
  local w = asked()
  H.eq(w.did(), "-q", "nothing is open before the answer")
  w.pop = "No Popup"; w.run(200); H.eq(w.did(), "-q", "one OK is not enough: MAIN looks the same"); H.eq(#w.shown, 2)
  assert(w.shown[2]:find("Press OK once more = yes", 1, true))
  w.pop = "No Popup"; w.run(20); H.eq(w.did(), "-q", "a moment to see what comes"); w.run(10); H.eq(w.did(), "-q -o")
  w.run(60); H.eq(#w.shown, 3); assert(w.shown[3]:find("\nhttp://mpc-live-iii:8616\nor\nhttp://192.168.1.5:8616", 1, true))
  w.pop = "No Popup"; w.run(5000); H.eq(#w.shown, 3, "and that is it"); H.eq(w.did(), "-q -o")
end)
H.test("everything else is no yes", function()
  local w = asked(); w.pop = "Mode Select"; w.run(5000); H.eq(w.did(), "-q -n", "MENU: never again")
  w = asked(); w.pop = "No Popup"; w.run(10); w.pop = "Mode Select"; w.run(100); H.eq(w.did(), "-q -n", "MENU, a moment later")
  w = asked(); w.pop, w.mode = "No Popup", "Track View"; w.run(100); H.eq(w.did(), "-q -n", "another view")
  w = asked(); w.pop = "Progress"; w.run(100); w.pop = "No Popup"; w.run(1000); H.eq(w.did(), "-q", "a project is loaded")
  w = asked(); w.run(2800); H.eq(w.closed, nil); w.run(200); H.eq(w.closed, 1, "it closes by itself"); w.run(5000); H.eq(w.did(), "-q"); H.eq(#w.shown, 1)
end)
H.test("the second question", function()
  local w = asked(); w.pop = "No Popup"; w.run(80); H.eq(#w.shown, 2); w.run(20); w.pop = "No Popup"; w.run(1000)
  H.eq(w.did(), "-q", "MAIN pressed again and again opens nothing"); H.eq(#w.shown, 2)
  w = asked(); w.pop = "No Popup"; w.run(200); w.pop = "Mode Select"; w.run(1000); H.eq(w.did(), "-q -n", "MENU")
  w = asked(); w.pop = "No Popup"; w.run(9000); H.eq(w.did(), "-q", "no answer"); H.eq(w.pop, "No Popup")
end)
H.test("no question", function()
  local w = setup(0); w.pop = "No Popup"; w.run(1000); H.eq(#w.shown, 0, "answered, open, or the other script asks")
  w = setup(2); w.pop = "No Popup"; w.run(1000); H.eq(#w.shown, 0, "a server that does not know it yet")
end)
H.test("when it goes wrong", function()
  local w = asked(); w.code["-o"] = 1; w.pop = "No Popup"; w.run(200); w.pop = "No Popup"; w.run(100); assert(w.shown[3]:find("still closed", 1, true))
  w = asked(); w.ip = "mpc-live-iii\n"; w.pop = "No Popup"; w.run(200); w.pop = "No Popup"; w.run(100); assert(w.shown[3]:find("<address of the MPC>", 1, true))
  w = setup(); mpc.ui.popups.ShowInfoPopup = nil; w.pop = "No Popup"; w.run(1000); H.eq(w.did(), "-q", "an MPC OS without windows for scripts")
  w = setup(); mpc.engineMode = nil; w.run(1000); H.eq(#w.shown, 0)
end)
H.run()
