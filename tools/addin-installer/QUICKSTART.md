# Add-ins, installed by hand

`OXIE16Setup` installs all of this by itself. This folder is for those who want to do it by hand.

- `live-library`: names and meters, mapped pages, Q-Link mode sync and quick learn need it. The built-in pages work without it
- `live-web-server`: only for the pages of the layout editor and the mixer, which are in the folder `web/` of the zip

You need an MPC with 64-bit software (Gen2). Save your project first, the last line restarts MPC.

## From a computer, over SSH

```sh
scp -r live-library live-web-server root@<mpc>:/tmp/
ssh root@<mpc> "sh /tmp/live-library/install.sh -y -n && sh /tmp/live-web-server/install.sh -y"
```

## On the MPC itself

Hold SHIFT + MENU to open the terminal of the developer panel. `id` has to say `uid=0(root)`. Copy the zip to the MPC, unpack it with `unzip`, and in
its folder:

```sh
sha256sum -c SHA256SUMS.txt
sh add-ins/live-library/install.sh -y -n
sh add-ins/live-web-server/install.sh -y
```

## After a reboot

On the MPC Live III the add-ins are gone after switching off, until the patch **Addin Restore** is installed. It is in the Plugin Manager under the patches,
and in this zip as `OXIE16Setup/pkg/addin-restore-patch.sh`:

```sh
scp addin-restore-patch.sh root@<mpc>:/tmp/
ssh root@<mpc> "sh /tmp/addin-restore-patch.sh status && sh /tmp/addin-restore-patch.sh install"
```

Without it run the `install.sh` lines again after each reboot.
