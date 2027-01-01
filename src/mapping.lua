-- mapping.lua: the device side of the modular E16 mapping (docs: modular_track_name_matching/mapping.schema.md).
-- Pure Lua 5.3+, no dependencies, no globals, one closure: pasting it into OXIE16.lua costs no top-level local.
-- tools/embed-libs.py copies it into OXIE16.lua (S.map). web/core.js of mpc-live-web-e16 holds the same rules; tests/test_mapping.lua checks both against
-- tests/mapping_vectors.json.
--   M.resolve(map, page, slot)       -> flat slot: param, display, press, hold, valueLed, meter, label, color, sendGroup, fallback
--   M.slots(map, page)               -> { [0..15] = resolved slot }
--   M.label(r, name, send, abbr)     -> up to 4 characters
--   M.title(page, sends)             -> page title with the active send
--   M.sendOf(page, r, sends)         -> 1..4 or nil;  M.param(page, r, sends) -> "volume" | "pan" | "send1".."send4" | "none"
--   M.titleBar(map, page)            -> align, recMaster, recStems, recBoth, recPlace, mixer, qlink, seconds, format
--   M.recTag(tb, stems, master)      -> the recording mark;  M.titleLine(tb, text, tag) -> the finished title (24 characters)
--   M.titleValue(tb, room, v)        -> the line for the control moved last, v = { name, short_name, param, short_param, value, title };
--                                       value may hold "\1" (the E16 puts the live number there), v.max = its longest text
--   M.abbr(map)                      -> the abbreviations of default channel names (map.names over TR, Sub, Ret, O)
--   M.short(name, room, abbr)        -> a name in room characters
--   M.paramShort(map, key)           -> "Vol", "Snd2" (map.params over the defaults), for v.short_param; v.short_name = M.short(name, 4, abbr)
--   M.recLabel(source, abbr)         -> the cell while the master records: "RO1", "RO11"
--   M.key(page, r)                   -> the send group of a slot;  M.color(map, r, param) -> 0xRRGGBB, nil = the track's colour
--   M.default()                      -> the mapping in use without a file, the same as templates/default.json
--   M.cycle(page, r, sends)          -> next send of the slot's group (sends = runtime table, owned by the caller)
return (function()
  local M = {}
  local function isSend(p) return p == "activeSend" or p:match("^send[1-4]$") ~= nil end

  local function pick(slot, page, map, k, dflt)
    local v = slot[k]
    if v == nil and page.defaults then v = page.defaults[k] end
    if v == nil and map.defaults then v = map.defaults[k] end
    if v == nil then return dflt end
    return v
  end

  function M.resolve(map, page, slot)
    local function get(k, d) return pick(slot, page, map, k, d) end
    local param = get("turn", { param = "none" }).param
    local display = get("display", "auto")
    if display == "auto" then
      display = param == "volume" and "db" or param == "pan" and "pan" or isSend(param) and "pct" or "none"
    end
    return {
      e16 = slot.e16, source = slot.source, param = param, display = display,
      press = get("press", { action = "none" }), hold = get("hold", { action = "none" }),
      valueLed = get("valueLed", param == "volume"), meter = get("meter", param == "volume"),
      label = get("label", "{name}"), color = get("color", "track"),
      sendGroup = get("sendGroup", "page"), fallback = get("fallback", true) ~= false,
    }
  end

  function M.slots(map, page)
    local t = {}
    for _, s in ipairs(page.slots) do t[s.e16] = M.resolve(map, page, s) end
    return t
  end

  local ABBR = { track = "TR", submix = "Sub", ["return"] = "Ret", output = "O", record = "RO" }
  function M.abbr(map)
    local t = {}
    for k, d in pairs(ABBR) do t[k] = map.names and map.names[k] or d end
    return t
  end

  function M.short(name, room, abbr)                        -- "Track 12" -> TR12, "Out 11/12" -> O11, "Plugin 001" -> P1; the number survives every cut
    name, abbr = tostring(name or ""), abbr or ABBR
    local low = name:lower()
    local kind, n = low:match("^(%a+)%s+(%d+)$")
    if not (kind == "track" or kind == "submix" or kind == "return") then kind = nil end
    if not kind then
      n = low:match("^out%s+(%d+)/?%d*$") or low:match("^output%s+(%d+)/?%d*$")
      if n then kind = "output" end
    end
    local w = kind and abbr[kind]:gsub("[^\32-\126]", "?")
    if not kind then w, n = name:match("^(%a)%a*%s+(%d+)$") end
    if w then n = tostring(math.tointeger(tonumber(n)))
    else
      local s = name:gsub("%s", ""):gsub("[^\32-\126]", "?"):sub(1, 4)
      w, n = s:match("^(%a+)(%d+)$")
      if not w then return s:sub(1, room) end
    end
    local k = room - #n
    if #w <= k or k < 0 then return (w .. n):sub(1, room) end
    if kind == "submix" and k == 1 and w:sub(1, 1) == "S" then return "M" .. n end   -- S1 would read as send 1
    return w:sub(1, k) .. n
  end

  function M.label(r, name, send, abbr)
    local p = r.param
    local rest = r.label:gsub("{(%w+)}", function(k)
      if k == "name" then return "\0"
      elseif k == "send" then return send and tostring(send) or ""
      elseif k == "param" then return p == "volume" and "V" or p == "pan" and "P" or isSend(p) and "S" or ""
      elseif k == "index" then return tostring(math.tointeger(r.source.type == "output" and 2 * r.source.index - 1 or r.source.index)) end
      return ""
    end)
    local _, names = rest:gsub("%z", "")
    local room = math.max(0, 4 - (#rest - names))
    local first = true
    rest = rest:gsub("%z", function()
      if not first then return "" end
      first = false
      return M.short(name, room, abbr)
    end)
    return (rest:gsub("[^\32-\126]", "?")):sub(1, 4)
  end

  local ALL = { 1, 2, 3, 4 }
  local function list(page) return page.sends and #page.sends > 0 and page.sends or ALL end
  local function key(page, r) return page.id .. "/" .. (r.sendGroup == "encoder" and "e" .. math.tointeger(r.e16) or r.sendGroup) end
  local function active(page, k, sends) return math.tointeger(sends[k] or list(page)[1]) end

  M.key = key

  function M.sendOf(page, r, sends)
    if r.param == "activeSend" then return active(page, key(page, r), sends) end
    return tonumber(r.param:match("^send([1-4])$"))
  end

  function M.param(page, r, sends)
    if r.param == "activeSend" then return "send" .. M.sendOf(page, r, sends) end
    return r.param
  end

  function M.cycle(page, r, sends)
    local k, l = key(page, r), list(page)
    local cur, at = active(page, k, sends), 0
    for i, n in ipairs(l) do if n == cur then at = i end end
    sends[k] = math.tointeger(l[at % #l + 1])
    return sends[k]
  end

  local PCOL = { volume = "#00FF33", pan = "#FFD500", send1 = "#00F7FF", send2 = "#4D7CFF", send3 = "#C05CFF", send4 = "#FF4DA6" }
  function M.color(map, r, param)
    local t, c = map.colors or {}, r.color
    if c == "param" then c = t[param] or PCOL[param] or "" else c = t[c] or c end
    return tonumber(c:match("^#(%x%x%x%x%x%x)$") or "", 16)
  end

  local BAR = { align = "left", recMaster = "M", recStems = "T", recBoth = "TM", recPlace = "before",
    mixer = "off", qlink = "stay", seconds = 2, format = "{name} {param} {value}" }
  local TITLE_MAX = 24
  local function ascii(s) return (tostring(s or ""):gsub("[^\32-\126]", "?")) end
  local function trim(s) return (s:gsub("^ +", ""):gsub(" +$", "")) end

  function M.titleBar(map, page)
    local t = {}
    for k, d in pairs(BAR) do
      local v = page.titleBar and page.titleBar[k]
      if v == nil and map.titleBar then v = map.titleBar[k] end
      if v == nil then v = d end
      t[k] = v
    end
    return t
  end

  local function cutName(name, len)                         -- "Submix 1" in 5 characters is "Subm1"
    local w, n = name:match("^(.-)%s*(%d+/?%d*)$")
    if #name > len and w and #n < len then return trim(w:sub(1, len - #n)) .. n end
    return trim(name:sub(1, math.max(0, len)))
  end

  local PSHORT = { volume = "Vol", pan = "Pan", send = "Snd", mute = "Mute", solo = "Solo" }
  function M.paramShort(map, key)
    local n = key:match("^send(%d)$")
    local k = n and "send" or key
    return (map.params and map.params[k] or PSHORT[k] or "") .. (n or "")
  end

  function M.titleValue(tb, room, v)                        -- a long name gives way to the value
    local function size(s) return #s + select(2, s:gsub("\1", "")) * ((v.max or 1) - 1) end
    local function make(n)
      local s = tb.format:gsub("{([%w_]+)}", function(k) return k == "name" and n or tostring(v[k] or "") end)
      return trim((s:gsub("[^\1\32-\126]", "?"):gsub(" +", " ")))
    end
    local name = ascii(v.name)
    local s = make(name)
    if size(s) > room then s = make(cutName(name, #name - (size(s) - room))) end
    while size(s) > room do s = s:sub(1, -2) end
    return s
  end

  function M.recTag(tb, stems, master)
    return ascii(stems and master and tb.recBoth or stems and tb.recStems or master and tb.recMaster or "")
  end

  function M.titleLine(tb, text, tag)
    if tag == "" then return text:sub(1, TITLE_MAX) end
    if tb.recPlace == "after" then return text:sub(1, TITLE_MAX - #tag - 1) .. " " .. tag end
    return (tag .. " " .. text):sub(1, TITLE_MAX)
  end

  function M.recLabel(source, abbr)
    local w = ascii((abbr or ABBR).record)
    local n = source.type == "output" and tostring(math.tointeger(2 * source.index - 1)) or ""
    return w:sub(1, 4 - #n) .. n
  end

  function M.title(page, sends)
    return (page.title:gsub("{send}", tostring(active(page, page.id .. "/page", sends))):gsub("[^\32-\126]", "?"))
  end

  function M.default()
    local pages = {}
    local function page(n, title, short, param, ...)        -- ... = { type, first encoder, how many }
      local p, a = { id = "d" .. n, e16page = n, title = title, short = short, slots = {} }, { action = "toggleMinMax" }
      if param == "volume" then a = { action = "toggleMute" } elseif param == "pan" then a = { action = "setValue", value = 0.5 } end
      for _, c in ipairs({ ... }) do
        for i = 1, c[3] do
          local s = { e16 = c[2] + i - 1, source = { type = c[1], index = i } }
          if param then
            local rec = param == "volume" and (c[1] == "output" and "recMaster" or c[1] == "return" and i == 4 and "recStems")
            s.turn, s.press, s.hold = { param = param }, a, { action = rec or "none" }
          end
          p.slots[#p.slots + 1] = s
        end
      end
      pages[#pages + 1] = p
      return p
    end
    local t, s, r, o = { "track", 0, 16 }, { "submix", 0, 8 }, { "return", 8, 4 }, { "output", 12, 4 }
    page(13, "VOLUME 1-16", "VOL A", "volume", t).fallback = { type = "qlink", mode = "project2" }
    page(14, "VOLUME MASTER", "VOL M", "volume", s, r, o)
    page(9, "PAN 1-16", "PAN", "pan", t)
    page(10, "PAN MASTER", "PAN M", "pan", s, r, o)
    for n = 1, 4 do page(4 + n, "SEND " .. n, "SND" .. n, "send" .. n, t) end
    for n = 1, 4 do page(n, "SUBMIX SEND " .. n, "SNDB" .. n, "send" .. n, s) end
    for _, q in ipairs({ { 11, "PROJECT 1", "PROJ1", "project1" }, { 12, "PROJECT 2", "PROJ2", "project2" }, { 15, "TRACK", "TRACK", "track" }, { 16, "SCREEN", "SCREEN", "screen" } }) do
      page(q[1], q[2], q[3], nil, { "qlink", 0, 16 }).qlinkMode = q[4]
    end
    return { format = "oxie16-mapping", version = 1, meta = { name = "Default" }, titleBar = { mixer = "turning" }, defaults = {}, colors = {}, pages = pages }
  end

  return M
end)()
