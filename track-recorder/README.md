# Live Track Recorder (VST2 insert)

On the MPC the insert is called `Track Rec`, that fits on a slot. Records your tracks live, whether the MPC plays or is stopped, one FLAC file (24 bit) per track, all starting in the same moment. It works on tracks, submixes
and returns, before the fader. The files are in `MPC Documents/Recordings`. This has nothing to do with the stem separation of the MPC.

Its page says how many inserts there are and how many will record (`5/6 tracks armed`; an insert that is switched off or on a
channel the MPC does not run does not count). Two switches: **Arm Track** (on for new inserts) and **Record Tracks**, which starts and stops all armed ones. It needs
nothing else. The [Live Web Mixer](../docs/MIXER.md) and OXIE16 with an E16 have buttons for it too; with one of them installed the file names
also have the number of the track (`trk03_Bass` instead of `Bass`). If the switch goes back to off by itself, nothing is armed or the disk cannot be written.

Up to v1.9.3 it was called OXIE16 Meter. The ID is the same, so projects should find it under the new name.

## Without a script

The scripts read the inserts all the time and start the recorder when `Record Tracks` is pressed. If none has done that for 8 seconds, a thread in
the plugin does it (`src/oxie16_solo.h`). It starts at once and looks up the names of the tracks while the sound waits in memory.

## The meter in it

A pass-through peak-meter insert effect, built on the official
[MPC Plugin SDK](https://github.com/inmusic-software/mpc-plugin-builder-sdk)
(MIT). Insert it on **slot 4** (the fourth insert from the top) of any MPC track you
want metered in the OXIE16 mixer; the automatic mapping reads exactly that
slot. Every instance registers its peaks in a shared registry inside the plugin
library,
and the MPC-side device script (`src/OXIE16.lua` in the main repo) reads them
once per tick via `package.loadlib` — the same in-process route as
`output-recorder/live-output-recorder.so`. No filesystem, no MIDI, no state on disk.

Provenance: written from scratch; no code from mpc-recorder/Tributary
(GPL-3.0-only) was read or used. The Lua bridge contract is this project's
own, device-proven in-place integer-slot pattern.

## Build

One command from the mixer repo root (PowerShell or WSL), no cd needed:

    python scripts/build-track-recorder.py

The wrapper (`scripts/build-track-recorder.py`) locates the SDK checkout
(sibling folder `../mpc-plugin-builder-sdk`, override with `--sdk PATH` or
`MPC_PLUGIN_SDK`), verifies/patches the SDK export map, runs the SDK build
with `track-recorder` as the project and prints the output folder.
Extra SDK args go after `--`, e.g. `-- --target arm64` or `-- --verbose`.
The zig toolchain is fetched automatically on first use (needs network once).

The Lua bridge is 64-bit-only by design: the mirrored Lua 5.4 layout
(TValue stride 16, lua_State offsets) is device-proven on the Live III
(arm64). On 32-bit MPCs the arm32 build still meters (process, registry,
presets work), but `oxie16_meter_read`/`oxie16_meter_assign` refuse the call
and touch no memory — the Lua side sees its own wrong magic and treats the
registry as unavailable.

**One required patch to the SDK checkout** (already applied here):
`tools/exports.map` must also export the two Lua-bridge symbols, because
build.py strips everything but `VSTPluginMain` by default:

    { global: VSTPluginMain; oxie16_meter_read; oxie16_meter_assign; local: *; };

## Lua API (device script side)

All calls follow the in-place integer-slot contract (caller passes INTEGER
literals; results replace the argument slots) and RETURN THE SLOT COUNT:
with `return 0` the Lua caller receives an empty result set, even though the
slots were written (the 12.12.2026 "mi probe: read bad" lesson — meter.c's
proven `out_nums(...) ? 16 : 0`):

    local rd = package.loadlib("<plugin folder>/VST/live-track-recorder-arm64.so", "oxie16_meter_read")
    -- 82 int slots: [1]=magic 0x4F584D31, [2]=instance count, then per
    -- instance (16 max): id, blocks, peak x1e6 (max since last read),
    -- assigned track slot (-1 unknown), reserved.
    -- "blocks" counts process() calls (manual host bypass may stop them);
    -- "peak" is max(|L|,|R|) since the previous read.

    local as = package.loadlib(..., "oxie16_meter_assign")
    -- (id, track, 0) -> (status, id, track); status 1 = assigned. The third
    -- arg is a mandatory placeholder: results replace the three argument slots.

    local vst = package.loadlib(..., "oxie16_meter_vst")
    -- Cmd10: vst(10, page, 0, 0, 0) -> (rows, id, nameHash1, nameHash2, valid).
    -- page 0 starts a background scan and reports rows = -1 until it is done;
    -- pages 1..rows-1 read the same result. The hashes are FNV-1a and DJB2,
    -- each 32-bit over the full track name.

    local rec = package.loadlib(..., "oxie16_meter_rec")
    -- the stem recorder, see the end of src/oxie16_stem.h. rec(3, id, on, 0, 0, 0) sets
    -- the parameter "Arm Track" of one instance; instances switched off are not recorded.

## Automatic track mapping

The standard VST2 API passes no track context to an insert, so the bridge
follows the host's own objects (read-only): track -> program -> insert list ->
this plugin. The offsets are listed in `src/oxie16_trackmap.h`
  and explained in `docs/HOST_INTERNALS.md`. The Lua
controller matches the returned track name against the current normal-track,
submix and return names and stores the slot with
`oxie16_meter_assign(id, slot, 0)`.

* No insert is bypassed or muted, no track is renamed, no audio is needed.
* The scan runs on a low-priority thread, only while an instance is unmapped or
  after a change of the track names. The MPC UI does not wait for it.
* Track names must be unique. If several tracks share one program, the first
  matching slot is used.
* Slots are 0-15 normal tracks, 16-23 submixes and 24-27 returns. The outputs
  keep the existing pair meter.
* Proven on an MPC Live III (MPC 3.x) with drum tracks, a submix and a return.
  Other track types and firmware versions are untested. If an instance stays
  unmapped, `/data/tmp/oxie16-map.txt` shows how far the scan got.

## Manual fallback: the "Meter N" preset marker

No MPC Lua API needed at all: select the preset **"Meter N"** on the
instance inserted in track N. The plugin polls its program index every
block and writes `slot = N-1` into the registry row itself — the `s` field
of `oxie16_meter_read` then carries the track index. Program 0 ("Track Rec", the neutral default)
never writes the slot. The program index also rides in the plugin chunk
(`saveExtraState`), so the marker survives a project reload even if the
host does not re-send `effSetProgram`.

## Production (mixer v1.7.0)

The mixer script's TRACK METER block does all of this:

* Registry read every tick; a mapped instance feeds its VOL A track VU (CC 9,
  dBFS ring scale, clip flash), folded with the track's Volume property and
  zeroed on Mute.
* Lazy Cmd10 mapping: each instance is assigned to the slot of the track the
  host has it on. Name and layout changes trigger a refresh, so moves and
  renames update the mapping without touching the project.
* VOL B cells 0-11 show submix/return inserts (slots 16-27); the output pairs
  on cells 12-15 keep their existing master live-output-recorder.so values.
* Page-switch ghost clear: CC 9 values live page-independently in the E16, so
  the script zeroes them on switches involving a VOL page and lets the active
  meter re-drive its cells.
* The mapping lives in the plugin's RAM registry. The "Meter N" preset marker
  above remains the manual escape hatch and survives a project reload.

## Install

Copy the built folder `JoeKays - VST - Track Rec` to the `VST2 Plugins`
folder on a drive, MPC: Preferences > Enhancements > Enable Enhancements +
External Plugin Support (already on in this setup). Insert "Track Rec" on
the tracks you want metered. The mixer works unchanged without it; metered
tracks show VU rings on VOL A.

## Semantics (pre-fader)

The insert sits pre-fader/pre-mute (device-verified). The device script
computes the effective display level: `insertPeak + faderGain`, muted
tracks show silence, insert clip >= 0 dBFS is an internal-track clip flash
(distinct from the output-pair clip of the ALSA tap).
