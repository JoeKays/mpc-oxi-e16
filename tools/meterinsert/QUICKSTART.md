# Track VU metering: the OXIE16 Meter insert (v1.5.0)

These files are optional: they let the E16's VOL A cells show live
pre-fader peak meters for the MPC's tracks, and the first 12 VOL B
cells for its submixes and returns — every bus the v1.4.0 output-pair
tap cannot reach. Without them the mixer works exactly as before; the
VOL A cells keep their value arcs and the MPC journal logs one
`track meter: registry unavailable` hint. Everything ships prebuilt —
there is nothing to compile.

You need: the signed MPC pair from this zip deployed FIRST (the boot
banner must read `mixer v1.7.0 V132`), an MPC with Developer Mode
enabled (Preferences > Enhancements, plus Enable Enhancements and
External Plugin Support — the VST2 insert loads through it), and a
way to copy one folder onto the device:

## Way A — from a computer, over SSH

```sh
scp -r "JoeKays - VST - OXIE16 Meter" root@<mpc>:"/nvme/VST2 Plugins/"
```

(Or the `VST2 Plugins` folder of any other drive the MPC mounts; the
script searches the internal drive's folder first.)

## Way B — on the MPC, with the file browser

Copy the `JoeKays - VST - OXIE16 Meter` folder into the `VST2 Plugins`
folder on a drive, with a USB stick or the MPC's own file browser.

## Then, in the MPC UI

1. Open a track's insert FX slots and add **OXIE16 Meter** to **slot 4**
   (the fourth insert from the top) on every track you want metered
   (submixes and returns too — their inserts work the same). The
   automatic mapping reads exactly slot 4; a different position will
   leave the instance unmapped. For more than a couple of tracks, build
   it once: add the insert on slot 4 of one track and SAVE that track's
   FX rack as a preset (the MPC's own *Save Track FX Rack*), then load
   that preset on each further track — one click each. The API has no
   way to load an FX rack or add an insert from a script, so this
   preset is as automatic as it gets.
2. The script finds the track of each insert by itself within a few
   seconds (read-only; no bypass, mute or rename, no playback needed).
   Track names must be unique.
3. Verify: `journalctl -u acvs | grep "track meter"` shows
   `registry loaded` and one `instance <id> = track slot <n>` line per
   matched insert.

The manual escape hatch: select the preset **"Meter N"** on the
instance in track N (1-based). The plugin then claims its slot itself
— that marker also survives a project reload. Output masters have no
insert VU by design (their pairs are already metered by the v1.4.0
ALSA tap).

## Uninstall

Remove the inserts in the MPC UI (or just disable them), then delete
the `JoeKays - VST - OXIE16 Meter` folder from the drive. The mixer
runs unchanged without it.
