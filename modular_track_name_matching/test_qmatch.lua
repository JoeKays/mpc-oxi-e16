-- run: lua5.3 tests/test_qmatch.lua   (from the qm folder)
local function slurp(p) local f = assert(io.open(p, "rb")); local s = f:read("a"); f:close(); return s end
local J  = dofile("modular_track_name_matching/qjson.lua")
local QM = dofile("modular_track_name_matching/qmatch.lua")
local pass, fail = 0, 0
local function ok(cond, name) if cond then pass = pass + 1 else fail = fail + 1; print("FAIL: " .. name) end end
local function eq(a, b, name) if a == b then pass = pass + 1 else fail = fail + 1; print(string.format("FAIL: %s (got %s, want %s)", name, tostring(a), tostring(b))) end end
local function names(t) local n = {}; for i = 0, 15 do n[i] = t[i + 1] or "" end; return n end

-- 1. normalisation ----------------------------------------------------------------------
eq(QM.norm("Time Division"), "TIMEDIVISION", "norm: spaces")
eq(QM.norm("  time_division "), "TIMEDIVISION", "norm: case, underscore, trim")
eq(QM.norm("TimeDivision"), QM.norm("Time Division"), "norm: glued equals spaced")
eq(QM.norm("Audio 004 (Model)"), "MODEL", "norm: track scope stripped")
eq(QM.norm("Pad (Lead) (Tune)"), "TUNE", "norm: last balanced group")
eq(QM.norm("Level (%)"), "LEVEL", "norm: unit group is not a scope")
eq(QM.norm(QM.norm("Audio 004 (Model)")), "MODEL", "norm: idempotent")
eq(QM.norm(""), "", "norm: empty")

-- 2. json -------------------------------------------------------------------------------
local file = slurp("modular_track_name_matching/screen.example.json")
local escaped = file:gsub('"[^"]*"', function(x) return (x:gsub(" ", "\\u0020")) end)
local plain = J.decode(slurp("modular_track_name_matching/screen.example.json"))
local esc   = J.decode(escaped)
local rdraw = J.decode((file:gsub("%s", "")))
local rdesc = J.decode((escaped:gsub("%s", "")))
eq(plain.pages[1].match.anchors[1].name, "Time Division", "json: plain")
eq(esc.pages[1].match.anchors[1].name, "Time Division", "json: \\u0020 escapes decode to spaces")
eq(rdraw.pages[1].match.anchors[1].name, "TimeDivision", "json: Read() drops raw spaces (raw file)")
eq(rdesc.pages[1].match.anchors[1].name, "Time Division", "json: Read() keeps \\u0020 (escaped file)")
eq(rdesc.pages[1].slots[1].from.name, "Time Division", "json: escaped file survives Read()")
eq(J.decode('{"a":[1,2.5,-3,true,false,null,"x\\n\\u00e4"]}').a[7], "x\n\xc3\xa4", "json: escapes + utf8")
ok(not pcall(J.decode, '{"a":'), "json: truncated input raises")
ok(not pcall(J.decode, '{"a":1} x'), "json: trailing junk raises")
eq(J.decode("[]")[1], nil, "json: empty array")

-- 3. validation + compile -----------------------------------------------------------------
eq(#QM.validate(plain), 0, "validate: example is valid")
eq(#QM.validate(rdraw), 0, "validate: Read()-stripped raw file is still valid")
local function broken(f) local d = J.decode(slurp("modular_track_name_matching/screen.example.json")); f(d); return d end
local function has(errs, path) for _, e in ipairs(errs) do if e.path == path then return true end end return false end
ok(has(QM.validate(broken(function(d) d.pages[1].slots[1].label = "TOOLONG" end)), "pages[0].slots[0].label"), "validate: label too long")
ok(has(QM.validate(broken(function(d) d.pages[2].id = "timing" end)), "pages[1].id"), "validate: duplicate id")
ok(has(QM.validate(broken(function(d) d.pages[1].slots[2].e16 = 0 end)), "pages[0].slots[1].e16"), "validate: e16 slot twice")
ok(has(QM.validate(broken(function(d) d.pages[3].match = nil end)), "pages[2].match.anchors"), "validate: screen page without anchors")
ok(has(QM.validate(broken(function(d) d.pages[1].slots[1].color = "nope" end)), "pages[0].slots[0].color"), "validate: unknown colour group")
ok(has(QM.validate(broken(function(d) d.pages[1].slots[1].from = { index = 5 }; d.pages[1].slots[2].from = { index = 5 } end)), "pages[0].slots[1].from.index"), "validate: Q-Link claimed twice")
ok(has(QM.validate(broken(function(d) d.pages[1].match.anchors[1].at = 16 end)), "pages[0].match.anchors[0].at"), "validate: anchor index range")
ok(has(QM.validate(broken(function(d) d.version = 2 end)), "version"), "validate: version")
local C0, errs0 = QM.compile(broken(function(d) d.pages[1].slots[1].label = "TOOLONG" end))
eq(#C0.pages, 3, "compile: invalid page is skipped, the rest compiles")
ok(#errs0 > 0, "compile: errors reported")

-- 4. matching ----------------------------------------------------------------------------------
local C = QM.compile(plain)
local TIMING = names{ "Time Division", "Swing", "Time Correct", "Time Correct Strength" }
local SEQ    = names{ "Sequence Length", "Loop Start", "Loop", "Loop", "Metronome" }
local VIEW   = names{ "Horizontal Zoom", "Horizontal Scroll", "Vertical Zoom", "Auto Scroll" }
local function best(n, mode) local p = QM.best(C, QM.read(n), mode or "screen"); return p and p.id end
eq(best(TIMING), "timing", "match: timing")
eq(best(SEQ), "sequence", "match: sequence (one anchor)")
eq(best(VIEW), "view", "match: view (any of two anchors)")
eq(best(names{ "Horizontal Zoom" }), "view", "match: require any with one anchor present")
eq(best(names{ "Time Division" }), nil, "match: min_assigned 3 rejects a 1-name reading")
eq(best(names{ "Time Division", "Swing", "x" }), "timing", "match: min_assigned reached")
eq(best(names{ "Time Division", "Horizontal Zoom", "Swing", "x" }), "timing", "match: exclude removes the view page")
eq(best(names{ "Foo", "Bar", "Baz", "Qux" }), nil, "match: unknown page")
eq(best(TIMING, "project2"), "project2", "match: a page without anchors is for its whole mode")
eq(best(TIMING, "track"), nil, "match: only pages of the asked mode")
local D = { format = "oxie16-qlayout", version = 1, pages = {
  { id = "a", match = { anchors = { { name = "X" } } }, priority = 1, slots = {} },
  { id = "b", match = { anchors = { { name = "X" } } }, priority = 2, slots = {} },
  { id = "c", match = { anchors = { { name = "X" }, { name = "Y" } } }, priority = 0, slots = {} },
  { id = "d", match = { anchors = { { name = "X" }, { name = "Y" } } }, priority = 0, slots = { { from = { name = "Z" } } } } } }
local CD = QM.compile(D)
local function bd(n) local p = QM.best(CD, QM.read(n)); return p and p.id end
eq(bd(names{ "X" }), "b", "tie: priority wins")
eq(bd(names{ "X", "Y" }), "c", "tie: more anchors beats priority, then file order")
eq(bd(names{ "X", "Y", "Z" }), "d", "tie: coverage of slot names breaks the tie")
local DA = { format = "oxie16-qlayout", version = 1, pages = { { id = "at", match = { anchors = { { name = "Swing", at = 3 } } }, slots = {} } } }
local CA = QM.compile(DA)
eq(QM.best(CA, QM.read(names{ "", "", "", "Swing" }), "screen") ~= nil, true, "anchor.at: right index matches")
eq(QM.best(CA, QM.read(names{ "", "Swing" }), "screen"), nil, "anchor.at: wrong index does not match")

-- 5. stabiliser ---------------------------------------------------------------------------------------
local M = QM.new(C)
local p, ch = M:update(names{}, "screen");           eq(p, nil, "stab: empty reading");              eq(ch, false, "stab: empty is no change")
p, ch = M:update(TIMING, "screen");                  eq(ch, false, "stab: first read does not switch")
p, ch = M:update(TIMING, "screen");                  eq(p and p.id, "timing", "stab: second read switches"); eq(ch, true, "stab: change flagged")
p, ch = M:update(names{}, "screen");                 eq(p and p.id, "timing", "stab: transient empty keeps the page"); eq(ch, false, "stab: no change on empty")
p, ch = M:update(VIEW, "screen");                    eq(p.id, "timing", "stab: one different read is not enough")
p, ch = M:update(TIMING, "screen");                  eq(p.id, "timing", "stab: flicker back resets the candidate")
p, ch = M:update(VIEW, "screen"); p, ch = M:update(VIEW, "screen"); eq(p.id, "view", "stab: two agreeing reads switch")
local UNK = names{ "a1", "a2", "a3", "a4", "a5" }
for i = 1, 3 do p = M:update(UNK, "screen") end;      eq(p and p.id, "view", "stab: 3 unmatched reads keep the page")
p, ch = M:update(UNK, "screen");                     eq(p, nil, "stab: 4th unmatched read drops the layout"); eq(ch, true, "stab: drop flagged")
local M2 = QM.new(C); M2:update(TIMING, "screen"); M2:update(TIMING, "screen")
for i = 1, 10 do p = M2:update(names{ "q", "r" }, "screen") end; eq(p and p.id, "timing", "stab: sparse unmatched readings never drop")

-- 6. resolve ---------------------------------------------------------------------------------------------
local shuffled = names{ "", "", "", "", "", "", "", "Time Division", "Time Correct Strength", "Swing", "Time Correct" }
local rd = QM.read(shuffled)
local page = QM.best(C, rd, "screen")
local R = QM.resolve(C, page, rd)
eq(page.id, "timing", "resolve: shuffled order still matches")
eq(R.slots[0].src, 7, "resolve: E16 slot 0 -> Q-Link where 'Time Division' sits")
eq(R.slots[1].src, 9, "resolve: E16 slot 1 -> 'Swing'")
eq(R.slots[2].src, 10, "resolve: E16 slot 2 -> 'Time Correct'")
eq(R.slots[3].src, 8, "resolve: E16 slot 3 -> 'Time Correct Strength'")
eq(R.slots[0].label, "TD", "resolve: fixed label")
eq(R.slots[2].label, nil, "resolve: no label = automatic")
eq(R.slots[0].color, 0xFFD500, "resolve: colour group")
eq(R.slots[4].src, 4, "resolve: unlisted channel keeps identity")
eq(R.slots[7].src, nil, "resolve: channel whose Q-Link moved elsewhere goes dark")
eq(R.slots[10].src, nil, "resolve: ditto for Q-Link 10")
eq(R.slots[15].src, 15, "resolve: untouched channel 15")
local rd2 = QM.read(SEQ); local pg2 = QM.best(C, rd2, "screen"); local R2 = QM.resolve(C, pg2, rd2)
eq(R2.slots[2].src, 2, "resolve: nth=1 of duplicated name"); eq(R2.slots[3].src, 3, "resolve: nth=2 of duplicated name")
local rd3 = QM.read(names{ "Sequence Length" }); local pg3 = QM.best(C, rd3, "screen"); local R3 = QM.resolve(C, pg3, rd3)
eq(R3.slots[1].src, nil, "resolve: slot whose name is absent is dark"); eq(#R3.missing, 3, "resolve: missing names listed")
local rd4 = QM.read(names{ "Horizontal Zoom", "Horizontal Scroll" }); local R4 = QM.resolve(C, QM.best(C, rd4, "screen"), rd4)
eq(R4.slots[15].src, nil, "resolve: from.dark")
eq(QM.label(C, "TIME DIVISION"), "TD", "label: abbreviation by normalised name")
eq(QM.label(C, "Nonsense"), nil, "label: unknown")

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
