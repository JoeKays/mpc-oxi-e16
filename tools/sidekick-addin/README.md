# The vendored Sidekick panel add-in

The Q-Link mode sync (OXIE16.lua v1.5.0) needs one piece that can only run
inside the MPC app: an LD_PRELOAD library that injects panel MIDI on the
exclusively opened `/dev/snd/midiC0D0`. We vendor exactly that one file from
github.com/jhirn/mpc-sidekick (MIT, see LICENSE in this folder):

- `panel.c` — their complete add-in, UNCHANGED, fetched byte-exact from
  upstream (main, commit a210cbb, 10.12.2026; 1274 lines, 44643 bytes,
  LF endings; curl'ed from raw.githubusercontent, NOT copied through a
  text tool: tab-indented C source must stay byte-exact). It reads
  `/dev/shm/mpc-sidekick/panel-cmd` ("`<seq> qlink mode <1-15>`", newest
  last), presses the panel notes itself, and writes
  `/dev/shm/mpc-sidekick/panel.json` (mode/bank readback, our v1.5.1 plan).
  Whoever appended the command line does not matter to it: their relay, our
  `tools/oxie16bridge.so` (loaded by OXIE16.lua) or a plain echo.
  Its constructor starts the relay ONLY when `relay.sh` sits next to the
  library (access() guard) and copies their controller script ONLY when
  `MpcSidekick.lua/.ini` sit there: shipping neither means neither runs,
  exactly our trimmed setup.
- `sidekick.conf` — upstream, unchanged. Only `control` and
  `untested_firmware` matter to the add-in; bind/port/https are relay settings
  we do not use.
- `addin.manifest` — TRIMMED (the only change in this folder): upstream ships
  `ADDIN_FILES="sidekick relay.sh bridge.so MpcSidekick.lua MpcSidekick.ini"`
  plus `ADDIN_NETWORK`/`ADDIN_WEB_PORT`, pulling in the relay (web server on
  :6740) and their controller script. We ship neither: no relay runs, nothing
  listens on the network, and without the relay's ALSA port their controller
  script never loads anyway. `ADDIN_ID` stays `sidekick` because panel.c hard
  codes `/dev/shm/mpc-sidekick` and `sidekick.conf`.

## Build (arm64, like tools/oxie16bridge.c)

    docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:14-bookworm \
      gcc -shared -fPIC -O2 -Wall -Wextra -fno-stack-protector \
      -o panel.so addin/panel.c

(upstream cross-builds with the same flags via clang/lld, see their mise.toml,
task `build:addin`; -fno-stack-protector matters: the MPC processes must not
need `__stack_chk_*` symbols.)

## Deploy (one-time)

Placing the files does NOTHING on its own: the Open MPC addin mechanism
works through install.sh (from open-mpc/mpc-vst-plugins, pinned commit
df161f83, identical in every addin release), which registers the .so in
the LD_PRELOAD drop-in of MPC's systemd service (acvs on the Gen2 Live
III) and restarts the app. Fetch the shared installer scripts next to
the manifest, ship the whole folder and run install.sh on the device:

    REF=df161f830ff7d9e12052d26e245867764d12db48
    for f in install.sh uninstall.sh addin-lib.sh; do
      curl -fsSL "https://raw.githubusercontent.com/open-mpc/mpc-vst-plugins/$REF/tools/release/addin/$f" -o $f
    done
    scp panel.so sidekick.conf addin.manifest mpc-plugin.json \
        install.sh uninstall.sh addin-lib.sh root@<mpc>:/data/mpc-addins/sidekick/
    ssh root@<mpc>
      cd /data/mpc-addins/sidekick && sh install.sh -y     # saves nothing: it restarts MPC

`mpc-plugin.json` ("arch": "aarch64") keeps install.sh from reading the
package as the default armv7 and refusing on Gen2. `sh <folder>/uninstall.sh`
removes the addin later. Smoke test, without our script:

    ssh root@<mpc> 'echo "1 qlink mode 4" > /dev/shm/mpc-sidekick/panel-cmd'

which must switch the MPC to the Project 1 mode; the add-in's own lines
("panel fd ... in/out", "qlink mode 4: pressed its mode button x1") show
up in the journal of the MPC service. Fallback: the upstream release zip
installs the untrimmed set the same way.

panel.c is vendored, not forked: do not edit it here. Changes belong upstream;
the manifest is the only intentional local difference.
