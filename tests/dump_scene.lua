-- dump_scene.lua -- what the REAL scene (script/e16mixer.lua) paints, one line per case, for tests/test_web_core.js:
--   page value vu r g b | 48 LED numbers | value text
local H = dofile("tests/harness.lua")
local E = (assert(loadfile("tests/mock_e16.lua")))(H)
local FLIP1 = 13                                             -- channel 1 sits on chain position 13
local COLOURS = { { 0, 254, 50 }, { 254, 212, 0 }, { 254, 58, 48 } }
local real = print
for _, page in ipairs({ 13, 9, 5 }) do
  for c, rgb in ipairs(COLOURS) do
    for _, vu in ipairs(page == 13 and { 0, 1, 60, 88, 104, 127 } or { 0 }) do
      for x = 0, 16383 + 330, 331 do
        x = math.min(x, 16383)
        local m = E.new({})
        m.loadscript("script/e16mixer.lua")
        m.oninit()
        m.page(page)
        m.colour(0, rgb[1], rgb[2], rgb[3])
        m.setvalue(0, x)
        m.oncc(0, 9, vu)
        local t = {}
        for led = 1, 16 do for _, n in ipairs(m.led(FLIP1, led)) do t[#t + 1] = n end end
        -- one detent up and down again: the cell shows the value text
        m.turn(13, 1, page); m.turn(13, -1, page)
        local shown = m.slots[FLIP1]
        if x > 16383 - 455 then shown = "?" end                -- the detent clipped at the end stop
        real(("%d %d %d %d %d %d|%s|%s"):format(page, x, vu, rgb[1], rgb[2], rgb[3], table.concat(t, " "), tostring(shown)))
      end
    end
  end
end
