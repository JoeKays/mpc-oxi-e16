-- Q-Link name dump (temporary diagnostic). In readQ(), directly after the line
--     if named < 2 or pfx == nil or pfx == false then pfx = nil end
-- paste:
  if CFG.debug then
    local parts = {}
    for i = 0, 15 do parts[#parts + 1] = string.format("%q", qraw[i]) end
    local line = "[" .. table.concat(parts, ",") .. "]"
    if line ~= S.lastQdump then
      S.lastQdump = line
      log("qdump page=" .. tostring(cur) .. " " .. line)
    end
  end
