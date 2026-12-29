# Mode sync: optional device pieces (v1.5.0)

These files are optional: they add the Q-Link mode sync, where switching
the E16's PROJECT/TRACK/QLNK pages also switches the MPC's Q-Link mode.
Without them the mixer works exactly as before; only the mode stays
manual. The full description is in `docs/USER_MANUAL.md` ("Q-Link mode
sync"); this is the short version for the MPC side. Everything ships
prebuilt — there is nothing to compile.

You need: an MPC Live III (MPC OS 3.10.1) with Developer Mode enabled
(Preferences > Enhancements). Developer Mode opens both doors: root SSH
from a computer (Way A) and the MPC's own on-screen terminal, hold
SHIFT + MENU (Way B — no computer involved: the device's wget and
unzip, which sit in the standard PATH and work over SSH too, download
and unpack everything). Pick one.

## Way A — from a computer, over SSH

### 1. The panel add-in (the piece that presses the mode buttons)

**Skip this step if MPC Sidekick is already installed**
(`ls /data/mpc-addins/sidekick/panel.so` finds a file): the full Sidekick
contains this add-in, and our trimmed copy would replace it.

```sh
scp -r sidekick root@<mpc>:/tmp/oxie16-sidekick
ssh root@<mpc> "cd /tmp/oxie16-sidekick && sh install.sh -y"
```

### 2. The library and the web server

The E16 needs only the library, the web server is for the pages of editor and mixer.

```sh
scp -r live-library live-web-server root@<mpc>:/tmp/
ssh root@<mpc> "sh /tmp/live-library/install.sh -y -n && sh /tmp/live-web-server/install.sh -y"
```

## Way B — entirely on the MPC, through the on-screen terminal

Hold SHIFT + MENU to open the developer panel's terminal. Run `id`
first: it must say `uid=0(root)` (if it does not, use Way A). Then,
with the MPC online:

```sh
mkdir /tmp/ms && cd /tmp/ms
wget -O oxie16-v2.0.0.zip https://github.com/JoeKays/mpc-oxi-e16/releases/download/v2.0.0/oxie16-v2.0.0.zip
unzip oxie16-v2.0.0.zip
sha256sum -c SHA256SUMS.txt
[ -f /data/mpc-addins/sidekick/panel.so ] || sh mode-sync/sidekick/install.sh -y
sh mode-sync/live-library/install.sh -y -n
sh mode-sync/live-web-server/install.sh -y
```

(For a later version replace the `2.0.0`s with the number of the
release you want; the asset name carries the same number. These
commands run unchanged in the on-screen terminal and over SSH — the
Live III has no curl, its wget and unzip do everything. Note: the
device's wget does not validate TLS certificates, so keep the
`sha256sum -c` line: it is the integrity check.)

The zip root also holds the MPC script pair (`OXIE16.lua` +
`OXIE16.ini`), which belongs in `/nvme/MPC Documents/Devices/OXIE16/`
as the USER_MANUAL describes — so the terminal covers that copy too:

```sh
cp OXIE16.lua OXIE16.ini "/nvme/MPC Documents/Devices/OXIE16/"
```

## Both ways, continued

`install.sh` registers `panel.so` in MPC's LD_PRELOAD and restarts MPC
(save your project first). It is the shared Open MPC installer; the
add-in itself is Sidekick's `panel.c` (github.com/jhirn/mpc-sidekick,
MIT) with a trimmed manifest: no relay, no web server, no extra
controller script. Smoke test (in the terminal, or over SSH):

```sh
echo "1 qlink mode 4" > /dev/shm/mpc-sidekick/panel-cmd
```

must switch the MPC to the Project 1 mode.

## Make it survive reboots

The MPC's root filesystem is read-only, so the installer's registration
lives in /run and a power cycle clears it. Install the community
`addin-restore` patch once (open-mpc/mpc-vst-plugins; Plugin Manager >
patches, or fetch `addin-restore-patch.sh` from
`tools/mpc_patch/addin_restore/` in that repo and run it): it re-applies
the registration at every MPC start, at the cost of one automatic MPC
restart right after each power-on. Without it, re-run the `install.sh
-y` line once after each reboot.

Over SSH:

```sh
scp addin-restore-patch.sh root@<mpc>:/tmp/
ssh root@<mpc> "sh /tmp/addin-restore-patch.sh status && sh /tmp/addin-restore-patch.sh install"
```

In the on-screen terminal (or over SSH):

```sh
wget -O /tmp/addin-restore-patch.sh https://raw.githubusercontent.com/open-mpc/mpc-vst-plugins/main/tools/mpc_patch/addin_restore/addin-restore-patch.sh
sh /tmp/addin-restore-patch.sh status && sh /tmp/addin-restore-patch.sh install
```

## Verify

Switch the E16's pages: PROJECT 1, PROJECT 2, TRACK and QLNK must move
the MPC's mode tile (Project 1, Project 2, Track, Screen), and
`journalctl -u acvs | grep -i sidekick` shows `qlink mode N: pressed
its mode button x1`.
