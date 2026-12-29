# mpclib

What the script API of the MPC does not offer, for controller scripts: outputs, inputs and Send To, insert effects, meters and notes, the
clip matrix with its rows and settings, the Q-Link mode and LEARN. No network, no window, no add-in that has to be preloaded.

> **It uses undocumented parts of the MPC software.** Each function of the MPC is compared with the code we know before it is called. On an MPC
> OS that does not fit you get `nil` or status 0 instead of a guess. The offsets of the data cannot be checked that way. Tested on an
> MPC Live III with 3.11.0.12, the code is the same in 3.10.0.49 and 3.10.1.12. Save your project before you try something new.

## Use it

Two files: `mpclib.so`, installed once for all scripts, and `mpclib.lua`. The MPC loads one signed script and has no `require`, so
the closure from `mpclib.lua` is copied into yours (here `tools/embed-libs.py` does it):

```lua
local mpclib = (function() ... end)()

local ok, why = mpclib.open()                 -- false: not installed, or another version
if ok then
  local rows = mpclib.scan()                  -- nil while it looks for the tracks, so ask again from the timer
  if rows then
    local key, route = mpclib.track(0)        -- "hash:hash" of the name, output | input + 1 << 16 | monitor + 1 << 24
    local status, m = mpclib.meters({ 0 })    -- m[1] = { left, right, velocity }, 1.0 = 0 dB
    mpclib.setRoute("output", 0, key, 9)      -- to output 1/2
  end
  mpclib.setMode("track")                     -- the Q-Links
end
```

- Call it from the script only (that is the main thread of the MPC). Status -1 means it was another thread.
- A row is a number of the last scan. `mpclib.key(name)` makes the key of a track from its name; what changes a track wants both, so
  it never hits another one.
- Once `scan()` has given a number the next call starts a new scan. Keep the number.
- A status is 1 = done, 0 = not in this MPC OS, -1 = wrong thread, -2 = no such thing.

All functions with their values are described in [`mpclib.lua`](mpclib.lua). How it works inside:
[`docs/HOST_INTERNALS.md`](../../docs/HOST_INTERNALS.md).

## Where it is

`/data/mpc-addins/oxie16/mpclib.so` for now, the OXIE16 installer puts it there. A package of its own will use
`/data/mpc-addins/mpclib/`; `open()` looks there first. `INTERFACE` in `mpclib.lua` has to be the number the library reports.

## Build and test

```
python tools/mpclib/build.py      # build/mpclib.so for the MPC, with zig from the mpc-plugin-builder-sdk next to this repository
sh tools/mpclib/test.sh           # Linux: stand-ins with the class names and offsets of the MPC
python3 tools/re/mpcre.py check   # does it fit this MPC program? ($MPC_BIN)
```
