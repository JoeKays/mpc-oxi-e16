# Live Output Recorder (add-in)

Records the outputs of the MPC, one FLAC file (24 bit) per stereo pair, after the faders. The files are in
`MPC Documents/Recordings`. Up to v1.9.3 it was called OXIE16 Meter.

Out 1/2 always gets a file. Every other output gets one as soon as something plays on it, with silence in front, so all files start
together and have the same length. An output that stays silent gets none. The files are named like the outputs on the
MPC: `out1-2`, `out3-4` and so on for the jacks, `usb1-2` to `usb23-24` for the USB outputs. Single outputs like `Out 3` are one side of their pair.

**Hold Shift and press Rec to Arrange** to start, the same again to stop. It needs nothing else, no page and no controller. It records live, whether the MPC plays or is stopped.
While it records the light of the button blinks, bright while Rec to Arrange is on and dimmed while it is off; if it cannot start, the light flickers for a second. Without
Shift the button does what it always did. `Outputs` in the [Live Web Mixer](https://github.com/JoeKays/mpc-live-web-mixer) and the E16 start and stop the same recording and
show how long it runs.

- The button is known on the MPC Live III, and on the XL, where nobody has tried it yet. For another model or another button, write its note number, for example `0x20`,
  into the file `/data/mpc-addins/live-output-recorder/button` and restart the MPC. `off` in that file leaves all buttons alone.
- The function Shift + Rec to Arrange may have on the MPC itself, or in a remap plugin, is not reached while the recorder has it.

## The meter in it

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
arguments come back through their own slots, the proven `tools/live-library`
pattern; wrap the loadlib in `pcall`):

```lua
local get = package.loadlib("/data/mpc-addins/live-output-recorder/live-output-recorder.so", "oxie16_getLevels")
local info = package.loadlib("/data/mpc-addins/live-output-recorder/live-output-recorder.so", "oxie16_meter_info")

local pl, pr, rl, rr, blocks = get(0, 0, 0, 0, 0)   -- floats; 0 int literals are fine too
local ch, fmt, rate, iblocks = info(0, 0, 0, 0)
```

`pl == 1.0` means 0 dBFS (may exceed 1.0). Ballistics (attack/hold/release)
belong in the script; this returns raw per-block values. If `blocks` stays 0
while audio plays, the app transfers via mmap and this tap needs a follow-up
version.

Since v1.6.0 the mixer script uses the pair export instead:

```lua
local getpairs = package.loadlib("/data/mpc-addins/live-output-recorder/live-output-recorder.so", "oxie16_getPairs")
local t = { getpairs(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }   -- 16 int slots
-- t[1]..t[15] = pairs 0..14, t[16] = blocks
```

`p0..p14` are the 15 device channel pairs (pair p = channels 2p/2p+1; pair
0 = Out 1/2 = the main path, pair 1 = Out 3/4, ...), each the max of the
pair's two channels scaled ×1e6 (so 1000000 = 0 dBFS); slot 15 is the
running block counter (freshness check / stall detection). Peak/RMS of the
main pair stay available through `oxie16_getLevels`.

Coexists with other add-ins (sidekick wraps `read/write/poll/ppoll/epoll_ctl`;
this wraps `ioctl` and, for the button, `snd_rawmidi_open/close/read/write`; all of it goes on through `RTLD_NEXT`).

## Build (WSL)

```sh
make host-test   # x86_64 tests: must print SELF-TEST, BUTTON TEST and RECORDER TEST PASSED
make aarch64     # -> build-aarch64/live-output-recorder.so (docker gcc:14-bookworm arm64 image)
```

## Install (device, as root)

Copy this folder to the MPC (scp or SSH stick), then:

```sh
sh install.sh
```

`install.sh`/`addin-lib.sh` are the generic upstream installer (identical in
every add-in release): it copies the files to `/data/mpc-addins/live-output-recorder/`,
adds `live-output-recorder.so` to the MPC service's `LD_PRELOAD` (extended, never replaced:
other add-ins stay), restarts MPC and verifies the library loaded. Remove with
`sh /data/mpc-addins/live-output-recorder/uninstall.sh`.

## Probe (before installing anything)

`probe.sh` (in this folder) is a read-only shell probe for the MPC OS shell:
it shows whether the app holds a PCM device, which ALSA stack it uses and the
negotiated stream format.

## Status

v0.1.0: source complete, desk-checked, ABI verified against the kernel uapi
(`snd_pcm_hw_params` 592/608-byte eras, `snd_xferi` with leading `result`,
`S24_LE` = 24 valid bits in a 4-byte slot). Not yet compiled: `make host-test`
in WSL is the gate. MIT licensed, like the repo.
