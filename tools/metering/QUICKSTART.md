# VU metering: optional device pieces (v1.4.0)

These files are optional: they let the E16's VOL B output cells show live
peak meters (dBFS rings with a clip flash) for the MPC's output pairs
Out 1/2 (MAIN), 3/4, 5/6 and 7/8. Without them the mixer works exactly as
before; the VOL B cells keep their value arcs and the MPC journal logs
one `loadlib FAILED` hint. The full description is in `docs/USER_MANUAL.md`
("VU metering on VOL B"); this is the short version for the MPC side.
Everything ships prebuilt — there is nothing to compile.

You need: an MPC Live III (MPC OS 3.10.x) with Developer Mode enabled
(Preferences > Enhancements). Developer Mode opens both doors: root SSH
from a computer (Way A) and the MPC's own on-screen terminal, hold
SHIFT + MENU (Way B — no computer involved). The zip's `SHA256SUMS.txt`
covers this folder too.

## Way A — from a computer, over SSH

```sh
scp -r metering root@<mpc>:/data/tmp/oxie16-meter/
ssh root@<mpc> "cd /data/tmp/oxie16-meter && sh install.sh -y"
```

(The folder itself can live anywhere; the installer copies the pieces to
`/data/mpc-addins/oxie16-meter/` and registers `meter.so` in MPC's
LD_PRELOAD. Save your MPC project first: install restarts MPC.)

## Way B — entirely on the MPC, through the on-screen terminal

Hold SHIFT + MENU to open the developer panel's terminal. Run `id` first:
it must say `uid=0(root)` (if it does not, use Way A). Then, with the
MPC online:

```sh
mkdir /tmp/ox && cd /tmp/ox
wget -O oxie16-v1.4.0.zip https://github.com/JoeKays/mpc-oxi-e16/releases/download/v1.4.0/oxie16-v1.4.0.zip
unzip oxie16-v1.4.0.zip
sha256sum -c SHA256SUMS.txt
sh metering/install.sh -y
```

(For a later version replace both `1.4.0`s with the number of the release
you want; the asset name carries the same number. The device's wget does
not validate TLS certificates, so keep the `sha256sum -c` line: it is the
integrity check.)

## Verify

Over SSH or in the terminal:

```sh
journalctl -u acvs | grep -i meter
```

must show `meter: getPairs loaded` (from the OXIE16 script, so deploy the
v1.4.0 script pair first: copy `OXIE16.lua` + `OXIE16.ini` to
`/nvme/MPC Documents/Devices/OXIE16/`, `systemctl restart acvs`), plus a
`VU main=… out34=… blocks=…` status line every 2.5 seconds while the
meter runs. Then play something on the MPC and switch the E16 to VOL B:
the four top-row cells meter, submix/return cells keep their value arcs.

## Notes

- **Coexistence:** `meter.so` wraps only `ioctl`; the sidekick panel
  add-in (Q-Link mode sync) wraps `read/write/poll`. Both can share
  MPC's LD_PRELOAD — the installer extends the list, never replaces it —
  and the install order does not matter.
- **Reboots:** like every add-in, the LD_PRELOAD registration lives in
  /run (tmpfs) and is cleared by a reboot. The community **Addin
  Restore** patch (see the mode-sync README in this zip) rewrites the
  drop-in for every installed add-in at boot; with it installed you do
  nothing. Without it, re-run
  `sh /data/mpc-addins/oxie16-meter/install.sh -y` once after a reboot.
- **Uninstall:** `sh /data/mpc-addins/oxie16-meter/uninstall.sh` removes
  the registration and the files (it restarts MPC too).

The meter taps the MPC's ALSA playback device after the output-strip
mutes: muted outputs meter silence, and the metronome (which ignores
output mutes) still shows on its assigned pair. Both are MPC engine
behaviour, not metering quirks.
