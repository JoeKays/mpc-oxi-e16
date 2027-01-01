# The add-in installer of Open MPC

Not ours: these files come from [open-mpc/mpc-vst-plugins](https://github.com/open-mpc/mpc-vst-plugins) and are the same in every add-in of the catalog.
Do not edit them here, changes belong there.

| File | From there | What |
|---|---|---|
| `install.sh`, `uninstall.sh`, `addin-lib.sh` | `tools/release/addin`, commit `e1a325dc` | copies an add-in to `/data/mpc-addins/<id>/` and puts its library in the `LD_PRELOAD` list of MPC |
| `addin-restore-patch.sh` | `tools/mpc_patch/addin_restore` | writes that list again after a reboot |

`mpc-plugin.json` says that a package is for the 64-bit MPCs, else `install.sh` takes it for one of the old ones.
`QUICKSTART.md` is ours: the README of the folder `add-ins/` in the release zip. `scripts/pack-e16.sh` and `scripts/pack-uninstaller.sh` put the files into our packages.
