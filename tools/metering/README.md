# oxie16-meter

A read-only master-audio metering tap for MPC Gen2 (Live III / One+ / XL), built as
an [open-mpc](https://github.com/open-mpc) style LD_PRELOAD add-in. It measures the
peak and RMS of the MPC's main playback stream and exposes them to Lua device
scripts through `package.loadlib` (the same route the sidekick bridge uses).

## How it works

The MPC owns its ALSA PCM device exclusively, so no outside process can see the
samples. This library runs inside the MPC app and wraps `open*/close/ioctl`:
it recognizes the `/dev/snd/pcm*` playback fd, reads the negotiated
`SNDRV_PCM_IOCTL_HW_PARAMS` (channels, rate, format) and computes per-channel
peak/RMS for every `SNDRV_PCM_IOCTL_WRITEI_FRAMES` audio block, in C, on the
audio thread. Whatever the app uses (libasound dynamic or static, or tinyALSA),
playback funnels through that one kernel ioctl. Zero Lua calls per audio block;
the script polls once per tick.

From a device script (the MPC does not export the Lua C API, so the
arguments come back through their own slots, the proven `tools/oxie16bridge.c`
pattern; wrap the loadlib in `pcall`):

```lua
local get = package.loadlib("/data/mpc-addins/oxie16-meter/meter.so", "oxie16_getLevels")
local info = package.loadlib("/data/mpc-addins/oxie16-meter/meter.so", "oxie16_meter_info")

local pl, pr, rl, rr, blocks = get(0, 0, 0, 0, 0)   -- floats; 0 int literals are fine too
local ch, fmt, rate, iblocks = info(0, 0, 0, 0)
```

`pl == 1.0` means 0 dBFS (may exceed 1.0). Ballistics (attack/hold/release)
belong in the script; this returns raw per-block values. If `blocks` stays 0
while audio plays, the app transfers via mmap and this tap needs a follow-up
version.

Since v1.6.0 the mixer script uses the pair export instead:

```lua
local getpairs = package.loadlib("/data/mpc-addins/oxie16-meter/meter.so", "oxie16_getPairs")
local t = { getpairs(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }   -- 16 int slots
-- t[1]..t[15] = pairs 0..14, t[16] = blocks
```

`p0..p14` are the 15 device channel pairs (pair p = channels 2p/2p+1; pair
0 = Out 1/2 = the main path, pair 1 = Out 3/4, ...), each the max of the
pair's two channels scaled ×1e6 (so 1000000 = 0 dBFS); slot 15 is the
running block counter (freshness check / stall detection). Peak/RMS of the
main pair stay available through `oxie16_getLevels`.

Coexists with other add-ins (sidekick wraps `read/write/poll/ppoll/epoll_ctl`;
this wraps `ioctl`; the shared open and close chain through `RTLD_NEXT`).

## Build (WSL)

```sh
make host-test   # x86_64 self-test: must print SELF-TEST PASSED
make aarch64     # -> build-aarch64/meter.so (docker gcc:14-bookworm arm64 image)
```

## Install (device, as root)

Copy this folder to the MPC (scp or SSH stick), then:

```sh
sh install.sh
```

`install.sh`/`addin-lib.sh` are the generic upstream installer (identical in
every add-in release): it copies the files to `/data/mpc-addins/oxie16-meter/`,
adds `meter.so` to the MPC service's `LD_PRELOAD` (extended, never replaced:
other add-ins stay), restarts MPC and verifies the library loaded. Remove with
`sh /data/mpc-addins/oxie16-meter/uninstall.sh`.

## Probe (before installing anything)

`probe.sh` (in this folder) is a read-only shell probe for the MPC OS shell:
it shows whether the app holds a PCM device, which ALSA stack it uses and the
negotiated stream format.

## Status

v0.1.0: source complete, desk-checked, ABI verified against the kernel uapi
(`snd_pcm_hw_params` 592/608-byte eras, `snd_xferi` with leading `result`,
`S24_LE` = 24 valid bits in a 4-byte slot). Not yet compiled: `make host-test`
in WSL is the gate. MIT licensed, like the repo.
