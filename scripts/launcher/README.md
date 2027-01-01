# OXI E16 Setup -- MPC 3.11 Launcher installer

One-tap installer for the OXI E16 <-> MPC Live III stack, using the MPC 3.11
**Launchers** feature: copy the `OXIE16Setup` folder to a drive as
`Launchers/OXIE16Setup/`, plug it in, press the **OXI E16 SETUP** tile in the
mode menu (page after the last mode page).

## What it installs

| Step | What | Where |
| --- | --- | --- |
| 1 | Signed controller pair `OXIE16.lua` + `OXIE16.ini` | `/nvme/MPC Documents/Devices/OXIE16/` |
| 2 | Live Output Recorder (VU rings, dBFS, clip flash) | `/data/mpc-addins/live-output-recorder/` (LD_PRELOAD drop-in) |
| 3 | Live Library and Live Web Server | `/data/mpc-addins/live-library/`, `/data/mpc-addins/live-web-server/` (LD_PRELOAD drop-in) |
| 3 | The add-in OXI E16 for MPC, which keeps the controller script in its place | `/data/mpc-addins/oxi-e16/` |
| 3 | The add-in Live Web E16 (layout editor) | `/data/mpc-addins/e16layout/` |
| 4 | Live Track Recorder VST2 insert plugin | `/nvme/VST2 Plugins/JoeKays - VST - Track Rec/` |
| 5 | Addin Restore patch (reboot persistence) | `/nvme/MPC Documents/Devices/Addin Restore/` |
| 6 | `systemctl restart acvs` (once, at the end) | -- |

NOT installable from the MPC: the E16 scene (`e16mixer.lua`) lives on
the E16 -- copy it by Disk Mode to `/scripts` and reload the launcher firmware
(see `docs/DEPLOY_TOOLCHAIN.md`). After an E16 reboot or USB-mode visit, restart
the MPC service (or press this tile again).

## The web pages

After the install the MPC serves the layout editor at `http://<address of the MPC>:8616`, for browsers in the
same network. There is no password. [Guide](https://github.com/JoeKays/mpc-live-web-e16/blob/main/docs/EDITOR.md)

The [Live Web Mixer](https://github.com/JoeKays/mpc-live-web-mixer) is a project of its own and not in here. One that is
on the MPC already stays as it is.

## After a reboot

The addin-restore patch (step 6) detects missing LD_PRELOAD registrations at
every MPC start and restores them automatically. This causes **one short MPC
restart right after every power cycle** -- the display goes dark for a few
seconds, then everything works. This is expected and unavoidable: the MPC's
read-only root filesystem does not allow persistent systemd drop-ins.

## Build the package

    python3 scripts/get-parts.py             # the parts from their own releases, in fixed versions
    sh addin/build.sh arm64                  # the add-in of the E16 script (docker)
    python tools/sign_script.py MPC-from-image build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini
    bash scripts/pack-launcher.sh            # assemble release/launcher/pkg/

`pack-launcher.sh` refuses an unsigned ini and checks every required file.

## On the MPC

1. Preferences > Enhancements > **Enable Enhancements** (beta, one time).
2. Copy the `OXIE16Setup` folder (containing `launcher.json`, `launch.sh`,
   `pkg/`, `README.md`) to `Launchers/OXIE16Setup/` on a USB drive or the
   internal drive.
3. Open the mode menu, go to the page after the last mode page, press
   **OXI E16 Setup**.
4. Read `STATUS.txt` / `install.log` next to `launch.sh` for the outcome;
   each step is logged.

Caution: step 7 restarts MPC -- **save your project first**. The launcher runs
as its own systemd unit (root), independent of MPC; re-pressing the tile while
an install runs is refused via a lock file.
