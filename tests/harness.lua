-- harness.lua — tiny test runner for the OXIE16 offline suite.
-- Lua 5.3/5.4, no external libraries. Each test file does:
--   local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
--   local H = dofile(here .. "/harness.lua")
-- and calls H.test / H.run.

local M = {}

function M.readfile(path)
  local f = assert(io.open(path, "rb"))
  local src = f:read("*a")
  f:close()
  -- tolerate the Markdown frontmatter of the working copies
  if src:sub(1, 4) == "---\n" then
    local e = src:find("\n---", 4)
    if e then src = src:sub(e + 4) end
    src = src:gsub("^\n+", "")
  end
  return src
end

-- A sandbox environment: real standard libraries via __index, nothing else.
-- The test pre-loads the script with this env, so the script can only touch
-- what the test explicitly provides (mpc, print, ring, midi, ...).
function M.loadenv()
  local env = {}
  setmetatable(env, { __index = function(_, k) if k ~= "utf8" then return _G[k] end end })   -- the MPC has no utf8
  env._G = env          -- the MPC script does _G[NAME] = _G[NAME] or {}
  return env
end

function M.loadscript(path, env)
  local src = M.readfile(path)
  local chunk, err = load(src, "@" .. path, "t", env)
  assert(chunk, "load failed: " .. tostring(err))
  local ok2, err2 = pcall(chunk)
  assert(ok2, "script body failed: " .. tostring(err2))
end

-- ---------------------------------------------------------------- asserts

local function show(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

function M.eq(a, b, msg)
  if a ~= b then
    error((msg or "eq") .. ": expected " .. show(b) .. ", got " .. show(a), 2)
  end
end

function M.ne(a, b, msg)
  if a == b then
    error((msg or "ne") .. ": both are " .. show(a), 2)
  end
end

function M.almost(a, b, msg, tol)
  if math.abs(a - b) > (tol or 1e-9) then
    error((msg or "almost") .. ": expected " .. show(b) .. ", got " .. show(a), 2)
  end
end

function M.triple(a, b, msg)     -- colour triples (tables)
  if a[1] ~= b[1] or a[2] ~= b[2] or a[3] ~= b[3] then
    error((msg or "triple") .. ": expected {" .. tostring(b[1]) .. "," .. tostring(b[2]) .. ","
      .. tostring(b[3]) .. "}, got {" .. tostring(a[1]) .. "," .. tostring(a[2]) .. "," .. tostring(a[3]) .. "}", 2)
  end
end

-- ---------------------------------------------------------------- runner

M.tests = {}
M.npass, M.nfail = 0, 0

function M.test(name, fn)
  M.tests[#M.tests + 1] = { name = name, fn = fn }
end

function M.run()
  for _, t in ipairs(M.tests) do
    local ok, err = pcall(t.fn)
    if ok then
      M.npass = M.npass + 1
      print("PASS  " .. t.name)
    else
      M.nfail = M.nfail + 1
      print("FAIL  " .. t.name)
      print("      " .. tostring(err))
    end
  end
  print(string.format("%d passed, %d failed", M.npass, M.nfail))
  if M.nfail > 0 then os.exit(1) end
end

return M
