# Live Track Recorder

Records your tracks while the MPC plays, one FLAC file per track, into `MPC Documents/Recordings`. It works on tracks, submixes and returns.
Start and stop it with `Tracks` in the Live Mixer, on an OXI E16, or with `Record Tracks` on the page of the insert. One of the two scripts,
Live Mixer or OXIE16, has to be installed. Everything ships prebuilt.

Up to v1.9.3 it was called OXIE16 Meter. If you install by hand, delete the folder `JoeKays - VST - OXIE16 Meter` first: both have the same ID.

You need External Plugin Support (Preferences > Enhancements) and a way to copy one folder onto the MPC:

## Way A — from a computer, over SSH

```sh
scp -r "JoeKays - VST - Track Rec" root@<mpc>:"/nvme/VST2 Plugins/"
```

(Or the `VST2 Plugins` folder of any other drive the MPC mounts; the
script searches the internal drive's folder first.)

## Way B — on the MPC, with the file browser

Copy the `JoeKays - VST - Track Rec` folder into the `VST2 Plugins`
folder on a drive, with a USB stick or the MPC's own file browser.

## Then, in the MPC UI

1. Open a track's insert FX slots and add **Track Rec** to **slot 4**
   (the fourth insert from the top) on every track you want to record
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
the `JoeKays - VST - Track Rec` folder from the drive. The mixer
runs unchanged without it.
