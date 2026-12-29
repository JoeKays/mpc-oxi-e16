-- qjson.lua: minimal JSON decoder (Lua 5.3, no dependencies) for the Q-Link layout files.
-- Tolerant of MISSING whitespace between tokens (mpc.filesystem.Read drops every space, tab and
-- line break, see docs/MATCHING.md section 6). Paste as:  S.qjson = <this file without the leading "return ">
return (function()
  local J = {}
  local ESC = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

  local function fail(s, i, msg) error(string.format("json: %s at position %d", msg, i), 0) end
  local function skip(s, i) return s:find("[^ \t\r\n]", i) or (#s + 1) end

  local parse

  local function parse_string(s, i)
    local out, j = {}, i + 1
    while true do
      local c = s:sub(j, j)
      if c == "" then fail(s, i, "unterminated string") end
      if c == '"' then return table.concat(out), j + 1 end
      if c == "\\" then
        local e = s:sub(j + 1, j + 1)
        if ESC[e] then out[#out + 1] = ESC[e]; j = j + 2
        elseif e == "u" then
          local hex = s:sub(j + 2, j + 5)
          if not hex:match("^%x%x%x%x$") then fail(s, j, "bad \\u escape") end
          local cp = tonumber(hex, 16)
          j = j + 6
          if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j, j + 1) == "\\u" then
            local lo = tonumber(s:sub(j + 2, j + 5), 16)
            if lo and lo >= 0xDC00 and lo <= 0xDFFF then
              cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00); j = j + 6
            end
          end
          if cp < 0x80 then out[#out + 1] = string.char(cp)     -- the scripts of the MPC have no library utf8
          elseif cp < 0x800 then out[#out + 1] = string.char(0xC0 | cp >> 6, 0x80 | cp & 63)
          elseif cp < 0x10000 then out[#out + 1] = string.char(0xE0 | cp >> 12, 0x80 | cp >> 6 & 63, 0x80 | cp & 63)
          else out[#out + 1] = string.char(0xF0 | cp >> 18, 0x80 | cp >> 12 & 63, 0x80 | cp >> 6 & 63, 0x80 | cp & 63) end
        else fail(s, j, "bad escape") end
      else out[#out + 1] = c; j = j + 1 end
    end
  end

  parse = function(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
      local t = {}
      i = skip(s, i + 1)
      if s:sub(i, i) == "}" then return t, i + 1 end
      while true do
        i = skip(s, i)
        if s:sub(i, i) ~= '"' then fail(s, i, "object key expected") end
        local k; k, i = parse_string(s, i)
        i = skip(s, i)
        if s:sub(i, i) ~= ":" then fail(s, i, "':' expected") end
        t[k], i = parse(s, i + 1)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "}" then return t, i + 1 end
        if d ~= "," then fail(s, i, "',' or '}' expected") end
        i = i + 1
      end
    elseif c == "[" then
      local t, n = {}, 0
      i = skip(s, i + 1)
      if s:sub(i, i) == "]" then return t, i + 1 end
      while true do
        n = n + 1
        t[n], i = parse(s, i)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "]" then return t, i + 1 end
        if d ~= "," then fail(s, i, "',' or ']' expected") end
        i = i + 1
      end
    elseif c == '"' then return parse_string(s, i)
    elseif s:sub(i, i + 3) == "true" then return true, i + 4
    elseif s:sub(i, i + 4) == "false" then return false, i + 5
    elseif s:sub(i, i + 3) == "null" then return nil, i + 4
    else
      local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
      if not num or num == "" then fail(s, i, "unexpected character") end
      return tonumber(num), i + #num
    end
  end

  function J.decode(s)
    local v, i = parse(tostring(s), 1)
    i = skip(s, i)
    if i <= #s then fail(s, i, "trailing characters") end
    return v
  end
  return J
end)()
