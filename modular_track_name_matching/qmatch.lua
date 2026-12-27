-- qmatch.lua: name-based Q-Link page matching for the modular OXIE16 mapping (spec: docs/MATCHING.md).
-- Pure Lua 5.3, no dependencies, no globals. Everything lives in ONE closure so that pasting it into
-- OXIE16.lua costs zero top-level locals (that file is close to Lua's 200-local limit):
--     S.qm = <this file without the leading "return ">
--
--   QM.norm(rawName)                -> comparison key (upper case, letters and digits only)
--   QM.validate(layout)             -> list of { path = "...", msg = "..." }   (empty = valid)
--   QM.compile(layout)              -> compiled, errors   (invalid pages are skipped, errors say why)
--   QM.read(names)                  -> reading of the 16 Q-Link names (names[0..15], "" = unassigned)
--   QM.best(compiled, reading, mode)-> page, score
--   QM.new(compiled, opts)          -> matcher; matcher:update(names, mode) -> page|nil, changed
--   QM.resolve(compiled, page, reading) -> { slots = {[0..15]={src,label,color,hidden}}, dark = {...} }
--   QM.label(compiled, rawName)     -> abbreviation from layout.abbreviations or nil
return (function()
  local QM = {}

  local MODES = { screen = true, project1 = true, project2 = true, track = true }

  ---------------------------------------------------------------------------- names
  local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

  -- strip a track scope: "Audio 004 (Model)" -> "Model" (same rule as qnrm() in OXIE16.lua; idempotent)
  local function unscope(s)
    s = trim(s)
    local pre, grp = s:match("^(.-)%s*(%b())$")
    if pre and grp and pre:match("%a") and grp:match("%a") then
      return trim(grp:sub(2, -2))
    end
    return s
  end

  -- comparison key: the file may have lost its spaces (mpc.filesystem.Read), so spaces, case,
  -- punctuation and underscores never matter
  function QM.norm(raw)
    return (unscope(raw):upper():gsub("[^A-Z0-9]", ""))
  end
  local norm = QM.norm

  ---------------------------------------------------------------------------- validation
  local function is_int(v, lo, hi) return math.type(v) == "integer" and v >= lo and v <= hi end
  local function is_hex(s) return type(s) == "string" and s:match("^#%x%x%x%x%x%x$") ~= nil end

  function QM.validate(layout)
    local errs = {}
    local function e(path, msg) errs[#errs + 1] = { path = path, msg = msg } end
    if type(layout) ~= "table" then e("", "layout must be an object") return errs end
    if layout.format ~= "oxie16-qlayout" then e("format", 'must be "oxie16-qlayout"') end
    if layout.version ~= 1 then e("version", "must be 1") end
    local groups = layout.colors or {}
    if type(groups) ~= "table" then e("colors", "must be an object") groups = {} end
    for k, v in pairs(groups) do if not is_hex(v) then e("colors." .. tostring(k), "must be #RRGGBB") end end
    if layout.abbreviations ~= nil and type(layout.abbreviations) ~= "table" then e("abbreviations", "must be an object") end
    if type(layout.pages) ~= "table" then e("pages", "must be an array") return errs end
    local seen = {}
    for pi, p in ipairs(layout.pages) do
      local pp = "pages[" .. (pi - 1) .. "]"
      if type(p) ~= "table" then e(pp, "must be an object") goto continue end
      if type(p.id) ~= "string" or p.id == "" then e(pp .. ".id", "required string")
      elseif seen[p.id] then e(pp .. ".id", 'duplicate id "' .. p.id .. '"')
      else seen[p.id] = true end
      if not MODES[p.mode or "screen"] then e(pp .. ".mode", "must be screen, project1, project2 or track") end
      local m = p.match
      local mode = p.mode or "screen"
      if mode == "screen" then
        if type(m) ~= "table" or type(m.anchors) ~= "table" or #m.anchors < 1 or #m.anchors > 4 then
          e(pp .. ".match.anchors", "screen pages need 1 to 4 anchors")
        else
          for ai, a in ipairs(m.anchors) do
            local ap = pp .. ".match.anchors[" .. (ai - 1) .. "]"
            if type(a) ~= "table" or type(a.name) ~= "string" or norm(a.name) == "" then e(ap .. ".name", "required, must contain letters or digits")
            elseif a.at ~= nil and not is_int(a.at, 0, 15) then e(ap .. ".at", "must be an integer 0..15") end
          end
          if m.require ~= nil and m.require ~= "all" and m.require ~= "any" then e(pp .. ".match.require", 'must be "all" or "any"') end
          if m.exclude ~= nil and type(m.exclude) ~= "table" then e(pp .. ".match.exclude", "must be an array of names") end
          if m.min_assigned ~= nil and not is_int(m.min_assigned, 0, 16) then e(pp .. ".match.min_assigned", "must be 0..16") end
        end
      elseif m ~= nil and type(m) ~= "table" then e(pp .. ".match", "must be an object") end
      if p.names ~= nil and type(p.names) ~= "table" then e(pp .. ".names", "must be an array") end
      if p.slots ~= nil and type(p.slots) ~= "table" then e(pp .. ".slots", "must be an array") goto continue end
      local claimed, used = {}, {}
      for si, s in ipairs(p.slots or {}) do
        local sp = pp .. ".slots[" .. (si - 1) .. "]"
        if type(s) ~= "table" then e(sp, "must be an object") goto next_slot end
        local ch = s.e16 ~= nil and s.e16 or (si - 1)
        if not is_int(ch, 0, 15) then e(sp .. ".e16", "must be an integer 0..15")
        elseif used[ch] then e(sp .. ".e16", "E16 slot " .. ch .. " is used twice")
        else used[ch] = true end
        local f = s.from
        if f ~= nil then
          if type(f) ~= "table" then e(sp .. ".from", "must be an object")
          elseif f.index ~= nil then
            if not is_int(f.index, 0, 15) then e(sp .. ".from.index", "must be an integer 0..15")
            elseif claimed[f.index] then e(sp .. ".from.index", "Q-Link " .. f.index .. " is used by two slots")
            else claimed[f.index] = true end
          elseif f.name ~= nil then
            if type(f.name) ~= "string" or norm(f.name) == "" then e(sp .. ".from.name", "must contain letters or digits") end
            if f.nth ~= nil and not is_int(f.nth, 1, 16) then e(sp .. ".from.nth", "must be 1..16") end
          elseif f.dark ~= true then e(sp .. ".from", "needs index, name or dark:true") end
        end
        if s.label ~= nil and (type(s.label) ~= "string" or #s.label > 4) then e(sp .. ".label", "at most 4 characters") end
        if s.color ~= nil then
          if not (is_hex(s.color) or (type(s.color) == "string" and groups[s.color])) then e(sp .. ".color", "#RRGGBB or the name of an entry in colors") end
        end
        ::next_slot::
      end
      ::continue::
    end
    return errs
  end

  ---------------------------------------------------------------------------- compile
  local function hex(s) return tonumber(s:sub(2), 16) end

  function QM.compile(layout)
    local errs = QM.validate(layout)
    local bad = {}
    for _, er in ipairs(errs) do
      local pi = er.path:match("^pages%[(%d+)%]")
      if pi then bad[tonumber(pi) + 1] = true end
    end
    local C = { pages = {}, abbr = {}, groups = {}, settings = layout and layout.settings or {} }
    if type(layout) ~= "table" or type(layout.pages) ~= "table" then return C, errs end
    for g, v in pairs(layout.colors or {}) do if is_hex(v) then C.groups[g] = hex(v) end end
    for k, v in pairs(layout.abbreviations or {}) do if type(v) == "string" then C.abbr[norm(k)] = v end end
    for pi, p in ipairs(layout.pages) do
      if not bad[pi] and type(p) == "table" then
        local cp = { id = p.id, title = p.title, mode = p.mode or "screen", priority = p.priority or 0, order = pi,
                     anchors = {}, exclude = {}, slots = {}, names = {}, seen = {} }
        for i, n in ipairs(p.names or {}) do cp.seen[i - 1] = norm(n) end   -- the 16 names when the layout was made
        local m = p.match or {}
        cp.require = m.require or "all"
        cp.min_assigned = m.min_assigned or 0
        for _, a in ipairs(m.anchors or {}) do cp.anchors[#cp.anchors + 1] = { key = norm(a.name), at = a.at } end
        for _, x in ipairs(m.exclude or {}) do cp.exclude[#cp.exclude + 1] = norm(x) end
        for si, s in ipairs(p.slots or {}) do
          local cs = { e16 = s.e16 ~= nil and s.e16 or (si - 1), label = s.label, hidden = s.hidden == true }
          local f = s.from
          if f == nil then cs.from = { index = cs.e16 }
          elseif f.index ~= nil then cs.from = { index = f.index }
          elseif f.name ~= nil then cs.from = { key = norm(f.name), nth = f.nth or 1 }; cp.names[#cp.names + 1] = cs.from.key
          else cs.from = { dark = true } end
          if s.color ~= nil then cs.color = is_hex(s.color) and hex(s.color) or C.groups[s.color] end
          cp.slots[#cp.slots + 1] = cs
        end
        C.pages[#C.pages + 1] = cp
      end
    end
    return C, errs
  end

  ---------------------------------------------------------------------------- reading + scoring
  -- names[0..15]: raw TargetNames as returned by the API ("" = unassigned)
  function QM.read(names)
    local rd = { keys = {}, by = {}, assigned = 0 }
    for i = 0, 15 do
      local k = norm(names[i] or "")
      rd.keys[i] = k
      if k ~= "" then
        rd.assigned = rd.assigned + 1
        rd.by[k] = rd.by[k] or {}
        rd.by[k][#rd.by[k] + 1] = i
      end
    end
    return rd
  end

  local function score(p, rd)
    if rd.assigned < p.min_assigned then return nil end
    for _, x in ipairs(p.exclude) do if rd.by[x] then return nil end end
    local found = 0
    for _, a in ipairs(p.anchors) do
      local ok
      if a.at ~= nil then ok = rd.keys[a.at] == a.key else ok = rd.by[a.key] ~= nil end
      if ok then found = found + 1 end
    end
    if p.require == "all" and found < #p.anchors then return nil end
    if #p.anchors == 0 and p.mode ~= "screen" then found = 1 elseif found == 0 then return nil end   -- without anchors: for the whole mode
    local cov, tot = 0, #p.names
    for _, k in ipairs(p.names) do if rd.by[k] then cov = cov + 1 end end
    return { ratio = found / math.max(1, #p.anchors), specific = #p.anchors, priority = p.priority,
             coverage = tot > 0 and cov / tot or 0, order = p.order }
  end

  local function better(a, b)                         -- is score a better than score b?
    if not b then return true end
    if a.ratio ~= b.ratio then return a.ratio > b.ratio end
    if a.specific ~= b.specific then return a.specific > b.specific end
    if a.priority ~= b.priority then return a.priority > b.priority end
    if a.coverage ~= b.coverage then return a.coverage > b.coverage end
    return a.order < b.order
  end

  function QM.best(C, rd, mode)
    local bp, bs
    for _, p in ipairs(C.pages) do
      if p.mode == (mode or "screen") then
        local s = score(p, rd)
        if s and better(s, bs) then bp, bs = p, s end
      end
    end
    return bp, bs
  end

  ---------------------------------------------------------------------------- stabiliser
  -- The MPC reports empty or half-loaded names while a bank loads (field log: 16 x "-> (empty)").
  -- A page switch therefore needs the SAME new best page on `stable_reads` consecutive reads, an
  -- all-empty reading never changes anything, and "no page matches" needs `unmatch_reads` reads
  -- with at least `unmatch_min` assigned names.
  function QM.new(C, opts)
    opts = opts or {}
    local st = C.settings or {}
    local M = { C = C, current = nil, cand = nil, n = 0, unm = 0,
                stable = opts.stable_reads or st.stable_reads or 2,
                unmatch = opts.unmatch_reads or st.unmatch_reads or 4,
                unmatch_min = opts.unmatch_min or st.unmatch_min or 4 }
    function M:update(names, mode)
      local rd = QM.read(names)
      self.reading = rd
      if rd.assigned == 0 then return self.current, false end
      local best = QM.best(self.C, rd, mode)
      if best == self.current then self.cand, self.n, self.unm = nil, 0, 0 return self.current, false end
      if best then
        self.unm = 0
        if best == self.cand then self.n = self.n + 1 else self.cand, self.n = best, 1 end
        if self.n >= self.stable then self.current, self.cand, self.n = best, nil, 0 return best, true end
        return self.current, false
      end
      self.cand, self.n = nil, 0
      if rd.assigned >= self.unmatch_min then self.unm = self.unm + 1 end
      if self.unm >= self.unmatch and self.current ~= nil then self.current, self.unm = nil, 0 return nil, true end
      return self.current, false
    end
    function M:reset() self.current, self.cand, self.n, self.unm = nil, nil, 0, 0 end
    return M
  end

  ---------------------------------------------------------------------------- resolve
  -- Result: slots[ch] for every E16 channel 0..15:
  --   src    = MPC Q-Link index to bind the encoder to (nil = dark channel)
  --   label  = fixed label from the layout or nil (use the automatic abbreviation)
  --   color  = 0xRRGGBB or nil (use the automatic group colour)
  -- A Q-Link claimed by an explicit slot is withdrawn from the identity defaults of the other channels.
  function QM.resolve(C, page, rd)
    local out = { slots = {}, claimed = {}, missing = {} }
    local explicit = {}
    for _, s in ipairs(page.slots) do
      local src
      if s.from.index ~= nil then src = s.from.index
      elseif s.from.key ~= nil then
        local list = rd.by[s.from.key]
        src = list and list[s.from.nth] or nil
        if src == nil then out.missing[#out.missing + 1] = s.from.key end
      end
      -- label and colour belong to the parameter: another one at the same place keeps its automatic look
      local was = src and page.seen[src] or ""
      local same = was == "" or was == rd.keys[src]
      explicit[s.e16] = { src = (not s.hidden) and src or nil, label = same and s.label or nil, color = same and s.color or nil, hidden = s.hidden }
      if src ~= nil then out.claimed[src] = true end
    end
    for ch = 0, 15 do
      if explicit[ch] then out.slots[ch] = explicit[ch]
      elseif out.claimed[ch] then out.slots[ch] = { src = nil }          -- its Q-Link now lives on another channel
      else out.slots[ch] = { src = ch } end
    end
    return out
  end

  function QM.label(C, raw) return C.abbr[norm(raw)] end

  return QM
end)()
