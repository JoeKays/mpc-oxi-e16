# OXIE16Uninstall

Removes everything of OXI E16 for MPC from the MPC with one tap, any version, also the parts from the Open MPC catalog.

**You only want a newer version?** Do not uninstall. Run `OXIE16Setup` of the new version, it removes the old parts by itself.

## How to use it (MPC 3.11+)

1. If you used the insert **Track Rec** (up to v1.9.3: **OXIE16 Meter**), remove it from your projects.
2. Copy the folder `OXIE16Uninstall` to `Launchers/OXIE16Uninstall/` on a USB drive or the internal drive.
   `Preferences > Enhancements > Enable Enhancements` must be on.
3. **Save your project.** The tap in the next step starts right away and restarts the MPC.
4. Open the mode menu, go to the page after the last mode page and press **OXI E16 Uninstall**.
5. `STATUS.txt` in the folder says `UNINSTALL OK`. Details are in `uninstall.log`.
6. Delete `OXIE16Uninstall` and `OXIE16Setup` from `Launchers`, and `e16mixer.lua` from `/scripts` on the E16.

Without the Launchers of MPC 3.11: copy the folder to the MPC and run `sh launch.sh` in it as root over SSH.

## What it removes

- the add-ins OXI E16 for MPC, Live Web E16 and Live Output Recorder, and the older OXIE16 Meter and Mode Bridge
- the add-ins Live Web Server and Live Library, if no other add-in needs them
- the controller script `OXIE16`
- the plugin Track Rec, also with its old names and on drives that are plugged in

## What stays

- **The Live Web Mixer and the Live Web Plugins,** if they are installed. They are projects of their own. With them, or any other add-in that needs them,
  the Live Web Server and the Live Library stay too. `STATUS.txt` says for whom. You do not want them either? Run
  `sh /data/mpc-addins/webmixer/uninstall.sh` or `sh /data/mpc-addins/webplugins/uninstall.sh` first, then press **OXI E16 Uninstall**.
- **Your files:** mapping, Q-Link layouts and track templates in `MPC Documents/Devices/OXIE16`, and your recordings. Delete the folder if you do not
  need them.
- **MPC Sidekick.** The setup of v1.6.0 to v2.0.0 installed it, but you may use it yourself. `sh /data/mpc-addins/sidekick/uninstall.sh` removes it.
- **Addin Restore**, because other add-ins need it. To remove it, delete `MPC Documents/Devices/Addin Restore`.
- All other add-ins, scripts and plugins.
