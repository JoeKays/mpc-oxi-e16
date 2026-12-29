# Live Output Recorder

Records the outputs of the MPC, one FLAC file for every stereo pair that plays, into `MPC Documents/Recordings`. Start and stop it with
**Shift + Rec to Arrange**, or with `Outputs` in the Live Web Mixer or on an OXI E16. It also delivers the levels of the outputs to both. Everything ships prebuilt.
Up to v1.9.3 it was called OXIE16 Meter: run `sh /data/mpc-addins/oxie16-meter/uninstall.sh` first if you install by hand.

You need: an MPC Live III (MPC OS 3.10.x) with Developer Mode enabled
(Preferences > Enhancements). Developer Mode opens both doors: root SSH
from a computer (Way A) and the MPC's own on-screen terminal, hold
SHIFT + MENU (Way B — no computer involved). The zip's `SHA256SUMS.txt`
covers this folder too.

## Way A — from a computer, over SSH

```sh
scp -r output-recorder root@<mpc>:/data/tmp/live-output-recorder/
ssh root@<mpc> "cd /data/tmp/live-output-recorder && sh install.sh -y"
```

(The folder itself can live anywhere; the installer copies the pieces to
`/data/mpc-addins/live-output-recorder/` and registers `live-output-recorder.so` in MPC's
LD_PRELOAD. Save your MPC project first: install restarts MPC.)

## Way B — entirely on the MPC, through the on-screen terminal

Hold SHIFT + MENU to open the developer panel's terminal. Run `id` first:
it must say `uid=0(root)` (if it does not, use Way A). Then, with the
MPC online:

```sh
mkdir /tmp/ox && cd /tmp/ox
wget -O oxie16-vX.Y.Z.zip https://github.com/JoeKays/mpc-oxi-e16/releases/download/vX.Y.Z/oxie16-vX.Y.Z.zip
unzip oxie16-vX.Y.Z.zip
sha256sum -c SHA256SUMS.txt
sh output-recorder/install.sh -y
```

(Replace `X.Y.Z` with the number of the release, v1.9.4 or newer. The device's wget does
not validate TLS certificates, so keep the `sha256sum -c` line: it is the
integrity check.)

## Verify

Over SSH or in the terminal:

```sh
journalctl -u acvs | grep -i meter
```

must show `meter: getPairs loaded` (from the OXIE16 script, so install that
pair first: copy `OXIE16.lua` + `OXIE16.ini` to
`/nvme/MPC Documents/Devices/OXIE16/`, `systemctl restart acvs`), plus a
`VU main=… out34=… blocks=…` status line every 2.5 seconds while the
meter runs. Then play something on the MPC and switch the E16 to VOL B:
the four top-row cells meter, submix/return cells keep their value arcs.

## Notes

- **Coexistence:** `live-output-recorder.so` wraps `ioctl` and the calls for the MPC's buttons; the sidekick panel
  add-in (Q-Link mode sync) wraps `read/write/poll`. Both can share
  MPC's LD_PRELOAD — the installer extends the list, never replaces it —
  and the install order does not matter.
- **Reboots:** like every add-in, the LD_PRELOAD registration lives in
  /run (tmpfs) and is cleared by a reboot. The community **Addin
  Restore** patch (see the mode-sync README in this zip) rewrites the
  drop-in for every installed add-in at boot; with it installed you do
  nothing. Without it, re-run
  `sh /data/mpc-addins/live-output-recorder/install.sh -y` once after a reboot.
- **Uninstall:** `sh /data/mpc-addins/live-output-recorder/uninstall.sh` removes
  the registration and the files (it restarts MPC too).

The meter taps the MPC's ALSA playback device after the output-strip
mutes: muted outputs meter silence, and the metronome (which ignores
output mutes) still shows on its assigned pair. Both are MPC engine
behaviour, not metering quirks.
