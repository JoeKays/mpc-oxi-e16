-- .luacheckrc — static analysis for the OXIE16 mixer.
-- The device scripts run inside host applications that provide their API
-- as globals; luacheck must know them, everything ELSE global is a bug
-- (the bare-q class is exactly an unexpected global fallback).

std = "max"

-- device callbacks arrive with fixed signatures; some arguments stay unused
unused_args = false
-- the scripts carry long comment lines
max_line_length = 200
-- self-assignment style warnings, if any, and the DELIBERATE local
-- shadowings: every applyQ/pollQ helper takes its qlink handle as `local q`
-- (or `nm`/`v` for short display strings) on purpose -- that is the codebase
-- convention, and tests/static_check.py enforces the safe side (no bare-q
-- global fallback). 421 = shadowing a local definition ("shadowing
-- definition of variable"), 431 = shadowing an upvalue ("shadowing
-- upvalue") -- codes per the luacheck warnings table
ignore = { "212", "421", "431" }

files["src/OXIE16.lua"] = {
  globals = { "mpc", "print", "collectgarbage" },
}

files["mixer/WebMixer.lua"] = {
  globals = { "mpc", "print" },
}

files["script/e16mixer.lua"] = {
  globals = {
    "launcher", "midi", "controller", "page", "system",
    "ring", "leds", "slots", "print", "collectgarbage",
  },
}

files["tests/*.lua"] = {
  -- the mocks assign firmware callbacks on purpose
  globals = {
    "midi", "controller", "page", "system", "ring", "leds", "slots", "launcher",
  },
}
