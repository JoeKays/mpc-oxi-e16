# OXIE16 Meter (VST2 insert, per-track VU for the E16 mixer)

A pass-through peak-meter insert effect, built on the official
[MPC Plugin SDK](https://github.com/inmusic-software/mpc-plugin-builder-sdk)
(MIT). Insert it on any MPC track you want metered in the OXIE16 mixer; every
instance registers its peaks in a shared registry inside the plugin library,
and the MPC-side device script (`src/OXIE16.lua` in the main repo) reads them
once per tick via `package.loadlib` — the same in-process route as
`tools/metering/meter.so`. No filesystem, no MIDI, no state on disk.

Provenance: written from scratch; no code from mpc-recorder/Tributary
(GPL-3.0-only) was read or used. The Lua bridge contract is this project's
own, device-proven in-place integer-slot pattern.

## Build

One command from the mixer repo root (PowerShell or WSL), no cd needed:

    python scripts/build-meterinsert.py

The wrapper (`scripts/build-meterinsert.py`) locates the SDK checkout
(sibling folder `../mpc-plugin-builder-sdk`, override with `--sdk PATH` or
`MPC_PLUGIN_SDK`), verifies/patches the SDK export map, runs the SDK build
with `tools/meterinsert` as the project and prints the output folder.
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

    local rd = package.loadlib("<plugin folder>/VST/oxie16-meter-arm64.so", "oxie16_meter_read")
    -- 82 int slots: [1]=magic 0x4F584D31, [2]=instance count, then per
    -- instance (16 max): id, blocks, peak x1e6 (max since last read),
    -- assigned track slot (-1 unknown), reserved.
    -- "blocks" frozen while the host bypasses the instance = the auto-sync
    -- side channel; "peak" is max(|L|,|R|) since the previous read.

    local as = package.loadlib(..., "oxie16_meter_assign")
    -- (id, track, 0) -> (status, id, track); status 1 = assigned. The third
    -- arg is a mandatory placeholder: results are the arg slots, so the
    -- frame check needs 3 arg slots; with 2 args the call is refused
    -- (empty result set, the 12.12.2026 d5 probe lesson).

## Automatic track mapping (auto-sync)

The plugin itself cannot learn its track (the VST2 host passes no track
context), but the Lua side can map instances to tracks **without any user
ritual and without audible artefacts**:

1. Read the registry: N instances with distinct `id`s.
2. For each candidate track i: `mpc.tracks.SetInsertEnabled(name_i, false)` —
   the flat `mpc.tracks` functions take the track **name**, not an index
   (open-mpc COMMUNITY C13; the binding throws the offending argument when
   handed a number — the source of the earlier `error(0)`/`error(false)`
   probe results). The host bypasses that track's inserts itself (the plugin
   answers "cannot handle bypass", so the host stops calling its `process()`).
3. Wait ~500 ms, read the registry again: the instance whose `blocks`
   counter froze (FROZEN = process() stops) or whose peak collapsed while
   its blocks kept ticking (SILENCED = still processing, no signal) is on
   track i. Restore `SetInsertEnabled(name_i, true)`.
4. Confirm with `oxie16_meter_assign(id, i, 0)`; cache the mapping.

If no `SetInsertEnabled` form validates, the probe falls back to a
`SetMute` sweep (peak-based: it holds for audio, 30 s cap). Unnamed tracks
get a temporary name (`SetName` works on the track objects) while a
name-based call addresses them.

## Manual fallback: the "Meter N" preset marker

No MPC Lua API needed at all: select the preset **"Meter N"** on the
instance inserted in track N. The plugin polls its program index every
block and writes `slot = N-1` into the registry row itself — the `s` field
of `oxie16_meter_read` (visible as `s4` in the probe status lines) then
carries the track index. Program 0 ("OXIE16 Meter", the neutral default)
never writes the slot. The program index also rides in the plugin chunk
(`saveExtraState`), so the marker survives a project reload even if the
host does not re-send `effSetProgram`.

## Device probe (one deploy, answers everything)

The mixer script carries a one-shot probe for the open device questions:
set `miProbe = true` in `src/OXIE16.lua` (CFG block), deploy the script pair
and watch `journalctl -u acvs | grep "mi probe"`. It loads the plugin .so
(candidate paths: `VST2 Plugins` on the internal drive, extend as needed),
reads the registry every 500 ms, then 15 s after the first instance appears:
a SetInsertEnabled sweep over all 16 tracks (200 ms bypass each, reports
which instance's `blocks` froze + `oxie16_meter_assign` round-trip), then
the preset-name scan (visibly flickers the track selection). Insert the
plugin on 1-2 tracks and keep audio running during the sweep. The answers
(this answers: shared globals, bypass-freeze, signatures, preset scan) go
into Nachtrag/Knowledge and then the VOL A production integration follows.
The probe is device-green since 12.12.2026 (10:44 run: FROZEN verdicts,
`assign(0)->1,1,0`, `s0` round-trip) and OFF by default now.

## Production (mixer v1.7.0)

The mixer script's TRACK METER block does all of this itself now, with
`miProbe = false`:

* Registry read every tick; a mapped instance feeds its track's VOL A VU
  (CC 9, dBFS ring scale, clip flash), folded with the track's Volume
  property (the insert peak is pre-fader) and zeroed on Mute.
* An instance with `slot == -1` triggers the auto-sync: after any instance
  peak, a 16 x 500 ms bypass sweep maps each id (guards: exactly ONE id
  frozen per window AND >= 50 blocks in the previous 500 ms -- an idle
  track freezes its inserts anyway and must never win a mapping), then
  `oxie16_meter_assign(id, track, 0)`.
* The slot IS the sweep index: 0..15 = normalTracks (VOL A cells), 16..23
  = submixes and 24..27 = returns (VOL B cells 0..11). The master part
  only activates when the name-based `SetInsertEnabled` round-trips on a
  submix/return too (only normalTracks are device-proven; a refusal just
  leaves those cells dark). Master tracks are never temp-named.
* Page-switch ghost clear: CC 9 values live in the E16
  page-independently, so the script zeroes all 16 on every switch
  involving a VOL page (otherwise a VOL A track VU keeps burning on the
  VOL B cell that shares its channel -- the 10:54 field finding).
* The mapping lives in the plugin's RAM registry: expect one sync sweep per
  project load while the metered tracks play. The "Meter N" preset marker
  above is the manual escape hatch (and the only durable one, via the
  plugin chunk) if the sweep ever can't run.

## Install

Copy the built folder `JoeKays - VST - OXIE16 Meter` to the `VST2 Plugins`
folder on a drive, MPC: Preferences > Enhancements > Enable Enhancements +
External Plugin Support (already on in this setup). Insert "OXIE16 Meter" on
the tracks you want metered. The mixer works unchanged without it; metered
tracks show VU rings on VOL A.

## Semantics (pre-fader)

The insert sits pre-fader/pre-mute (device-verified). The device script
computes the effective display level: `insertPeak + faderGain`, muted
tracks show silence, insert clip >= 0 dBFS is an internal-track clip flash
(distinct from the output-pair clip of the ALSA tap).
