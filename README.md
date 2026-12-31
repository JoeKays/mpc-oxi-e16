# OXIE16 — OXI E16 ↔ Akai MPC Live III

Turn an **OXI E16** (running the community *e16-launcher* custom firmware) into a
full 16-encoder control surface for the **Akai MPC Live III**: a 16-page mixer
remote (volume, pan, sends, Q-Links) that you can rearrange in the browser, a themed Q-Link page with per-group colours, live
4-character labels, a compact title line, and a per-LED RGB ring renderer
that the stock firmware simply does not have.

Two Lua scripts, one CC-only MIDI link, no host computer required at runtime.

![Lua](https://img.shields.io/badge/language-Lua%205.4-blue)
![Platform](https://img.shields.io/badge/platform-MPC%20Live%20III%20%2B%20OXI%20E16-orange)
![License](https://img.shields.io/badge/license-MIT-green)

![The mapping editor](https://raw.githubusercontent.com/JoeKays/mpc-oxi-e16/main/docs/images/editor.png)

## The parts

Since v2.0.0 every part is a project of its own. Take only what you need, they find each other on the MPC.
All are in the [Open MPC catalog](https://open-mpc.github.io/) too.

| Project | What it does | Needs |
| --- | --- | --- |
| **OXI E16 for MPC** (this one) | the E16 as a controller for mixer and Q-Links | Live Library |
| [Live Web E16](https://github.com/JoeKays/mpc-live-web-e16) | the layout editor for the E16, in the browser | Live Web Server |
| [Live Web Mixer](https://github.com/JoeKays/mpc-live-web-mixer) | mixer and clips of the MPC in the browser, no E16 needed | Live Library, Live Web Server |
| [Live Track Recorder](https://github.com/JoeKays/mpc-live-track-recorder) | an insert that records tracks, one file each | - |
| [Live Output Recorder](https://github.com/JoeKays/mpc-live-output-recorder) | records the outputs, and gives the E16 their meters | - |
| [Live Library](https://github.com/JoeKays/mpc-live-library) | what the script API of the MPC does not offer, for scripts | - |
| [Live Web Server](https://github.com/JoeKays/mpc-live-web-server) | one web server for the pages of all of them | - |

`OXIE16Setup` in the release zip installs all of them at once, see [Installation](#installation).

## Highlights

- **Mapping editor** - since v1.7.0 the MPC serves an editor for the browser at
  `http://<address of the MPC>:8616/e16layout/`: any channel, parameter or Q-Link on any
  encoder, with a picture of the E16, live view and `Save to MPC`. Without a
  mapping the default pages are in use. Guide: [`docs/EDITOR.md`](docs/EDITOR.md)
- **Mixer in the browser** - since v1.8.0 at
  `http://<address of the MPC>:8616/webmixer/`, made for tablets: faders, stereo
  meters, pan, sends, insert effects, MIDI routing, transport and the recorders
  for all channels. Works without an E16 too. Guide: [`docs/MIXER.md`](docs/MIXER.md)
- **Clip matrix in the browser** - since v1.9.0: `#clips`, or `#both` with the mixer below:
  launch, record and edit clips and rows, with the launch and record settings
  of the MPC. Since v1.9.1 with a panel for loop, launch settings and color of a
  clip, follow actions, snapshots and tempo of a row, loop and punch of the
  arrangement. Guide: [`docs/CLIPS.md`](docs/CLIPS.md)
- **Quick learn** - since v1.7.0: hold a Q-Link encoder, move a control on the
  MPC, let go. The Q-Link now moves that control (MPC OS 3.11).

- **Mixer pages** — 16 tracks × volume, pan, sends 1–4. MPC fader law on the
  labels (`-inf`, `-6.0`, `+3.5`), pan as `L50 … C … R50`. Since v1.4.5 a
  push pans to the center (PAN pages) or toggles the mute, the cell printing
  `MUTE` (VOL pages); since v1.4.8 it toggles a send between 0 and 100%
  (SND pages).
- **Q-Link page** — all 16 MPC Q-Links, one full turn = full parameter range,
  press+turn = fine, push toggles booleans and cycles multi-value enums
  (Off/Follow/Page). Turns are applied by the MPC engine itself via native
  CC bindings (`AddInfiniteCCToQLink`): ranges, enums and booleans behave
  exactly like the hardware knobs, no translation logic in between. Since
  v1.1.1 this is the only turn path (the old software path lives on the
  `legacy` branch).
- **Thematic colours** — Q-Links are grouped by the words in their target names
  (rule set in `PROTOCOL.md`) into a fixed 12-colour palette, assigned in
  first-appearance order: two different groups never share a colour on the
  same page.
- **Ring renderer** — per-LED RGB via the launcher's `ring.*` API: value arcs in
  the track/parameter colour, a dim zero mark at the bottom seam when a value
  is 0 (so the colour never disappears), a bipolar pan ring with its zero
  point at the top seam, red overload flashes, and fully dark rings for
  unassigned Q-Links.
- **Title line** — the last turned Q-Link's name and full value in one line
  (`Spl Dec 100`), rate-limited 12-char full-name/full-value transport.
- **Q-Link mode sync** — since v1.5.0 switching the E16's PROJECT/TRACK/QLNK
  pages switches the MPC's Q-Link mode too (Project 1/2, Track, Screen), so
  the MPC's own Q-Links always control what the E16 page shows. It works both
  ways: choose a mode on the MPC and the E16 goes to its page. Needs the
  library `live-library.so` on the MPC (the installer puts it there).
- **VU metering** — since v1.4.0 the four VOL B output cells (Out 1/2…7/8)
  double as peak meters: per-cell dBFS ring segments in the familiar
  green/yellow/red bands, a solid red clip flash at 0 dBFS, and instant
  attack with a smooth decay. Needs the optional `output-recorder/` add-in from the
  release zip (Step 5 below); without it the mixer works exactly as before
  and the cells keep their value arcs.
- **Evidence-driven core** — every parameter-class decision (Twist vs.
  SetPosition vs. SetValue) is based on device field logs, never on generalised
  assumptions. Findings carry evidence tags and are not re-fixed without new
  device evidence (see `docs/LIMITATIONS.md`).

## Requirements

| Piece | Requirement |
| --- | --- |
| MPC | Akai MPC Live III, firmware 3.10.x, launcher-based device-script loader (`acvs` service; `az01-launch-MPC` is only the process name) |
| E16 | OXI E16 with the community **e16-launcher** custom firmware by Charles Vestal. The mixer needs 16 scene pages and `controller.setPage`, which are in the fork [github.com/JoeKays/e16-sdk-examples](https://github.com/JoeKays/e16-sdk-examples) and not yet in the [original](https://github.com/charlesvestal/e16-sdk-examples). **You have to build the fork yourself:** the web installer and the releases of the original are without these changes. The current fork also has `page.setPageName`, so that the page picker shows the names of your own mapping, and `launcher.fineTurns`, for turns twice as fine; everything else works without them. How to build and flash it: [`docs/DEPLOY_TOOLCHAIN.md`](docs/DEPLOY_TOOLCHAIN.md#installing-the-e16-launcher-firmware) |
| Link | A working MIDI connection between the two devices (USB or DIN) |
| Host | Nothing for installation — the release ships ready-to-install files. Only to re-sign the MPC script yourself (different firmware): a machine that can run `build.sh` (see `CONTRIBUTING.md`) |

## Installation

### One-tap install (MPC 3.11+, recommended)

The release includes a **Launcher** package (`OXIE16Setup/`) that installs
everything from the MPC touchscreen — no SSH, no terminal:

1. Enable Enhancements: Preferences > Enhancements > **Enable Enhancements**.
2. Copy the `OXIE16Setup` folder to `Launchers/OXIE16Setup/` on a USB drive
   or the MPC's internal drive.
3. Open the mode menu, go to the page after the last mode page, and press
   **OXI E16 Setup**. Save your project first — the installer restarts MPC.
4. Put the E16 in disk mode and copy `e16mixer.lua` into its `/scripts`
   folder, then eject and start it from the e16-launcher menu.
5. Verify: the E16 title shows the page name (not `NO MPC`), slots fill
   within ~320 ms.

The launcher installs all [parts](#the-parts) and the addin-restore patch. Newer versions from the Open MPC catalog stay as they are.
After every power cycle the MPC **restarts once
automatically** (the display goes dark for a few seconds): the addin-restore
patch detects missing LD_PRELOAD registrations and rewrites them. This is
expected and unavoidable on the MPC Live III's read-only root filesystem.
Of our parts only the [Live Output Recorder](https://github.com/JoeKays/mpc-live-output-recorder) needs the patch. Without it there is no second
restart, and everything else works: the E16, the web pages, the mixer and Track Rec.

Check `STATUS.txt` / `install.log` next to `launch.sh` for the outcome.

The setup opens the pages of the web server for your network, without a password. [How to close them](docs/EDITOR.md#who-can-open-the-page)

### Only the E16, as an add-in

`OXI-E16-for-MPC-<version>-mpc-aarch64.zip` of the release has only the controller script, for people who want to choose the parts themselves. You need root
access over SSH and the [Live Library](https://github.com/JoeKays/mpc-live-library). Unpack it on the MPC and run `sh install.sh` in its folder. Then switch on `Preferences >
Enhancements > Unverified Controller Scripts`, because this script has no checksum. `e16mixer.lua` for the E16 is in the zip too.

> **With the Plugin Manager on the MPC:** it does not install what this one needs. Install **Live Library** there too, and for the
> editor in the browser **Live Web Server** and **Live Web E16**. The MPC then asks on its screen whether your network may open the pages.

**Coming from v1.9.3 or older?** Run `OXIE16Setup` once first. It removes the old web server and the old names, the add-ins alone do not.

**Going back to v1.9.3?** Remove the new add-ins first, its setup does not know them and they would put the new script back at every start. On the MPC, as root:

```sh
for i in oxi-e16 webmixer e16layout live-web-server live-library live-output-recorder; do sh /data/mpc-addins/$i/uninstall.sh -y -n; done
rm -r "/nvme/VST2 Plugins/JoeKays - VST - Track Rec"
```

Then run the setup of v1.9.3. Your mapping and your layouts stay.

**Updating from an older version?** Always do both, the `OXIE16Setup` tile and
the new `e16mixer.lua` on the E16. The two sides must be from the same version.

### Uninstall

`OXIE16Uninstall` removes everything of this project from the MPC with one tap, **any version**, also the parts from the Open MPC catalog. For a newer version
you do not need it, `OXIE16Setup` removes the old parts by itself.

1. Remove the insert `Track Rec` (up to v1.9.3: `OXIE16 Meter`) from your projects, if you used it.
2. Download `OXIE16Uninstall.zip` from the [latest release](https://github.com/JoeKays/mpc-oxi-e16/releases/latest), unpack it and copy the folder `OXIE16Uninstall` to `Launchers/OXIE16Uninstall/` on a USB drive or the internal drive.
3. **Save your project,** then press **OXI E16 Uninstall** in the mode menu. It starts right away and restarts the MPC.
4. Delete `OXIE16Uninstall` and `OXIE16Setup` from `Launchers`, and `e16mixer.lua` from `/scripts` on the E16.

Your mapping, layouts, track templates and recordings stay, and so do MPC Sidekick, Addin Restore and all other add-ins.
[Details, and how to do it without the Launchers](scripts/uninstaller/README.md)

### Your own mapping (optional)

Open `http://<address of the MPC>:8616/e16layout/` in a browser in the same network, change
what you like and press `Save to MPC`. [`docs/EDITOR.md`](docs/EDITOR.md) explains
it step by step. There is no password: everybody in the same network can open the
editor and save, so use it only in a network you trust, or
[close the page or give it a password](docs/EDITOR.md#who-can-open-the-page).

### Manual install (all firmware versions)

Every GitHub **release** is a single archive,
`oxie16-vX.Y.Z.zip`. Its root holds the three ready-to-install
files — `OXIE16.lua` and `OXIE16.ini` for the MPC, and `e16mixer.lua` for
the E16 — plus a `SHA256SUMS.txt` (run `sha256sum -c` right where you
unpacked), an `add-ins/` folder with the library and the web server
(Step 4 below), an optional `output-recorder/`
folder with the Live Output Recorder (Step 5 below), and the
readable source
and all documentation in a `docs/`
subfolder. You need a
computer only to copy files, and on the MPC a way to run two shell commands
over SSH. The full deploy reference, including the signing scheme, lives in
[`docs/DEPLOY_TOOLCHAIN.md`](docs/DEPLOY_TOOLCHAIN.md).

### Step 1 — MPC side (~10 minutes)

1. Download `oxie16-vX.Y.Z.zip` from the latest release and unpack it. Keep
   `OXIE16.lua` and `OXIE16.ini` together — the `.ini` points at the `.lua`
   file next to it.
2. Copy both files to the MPC's device-script directory
   `MPC Documents/Devices/OXIE16/` (create the folder if it does not exist;
   field-verified device path: `/nvme/MPC Documents/Devices/OXIE16/`).
3. If your MIDI port is not named `E16 Launcher MIDI 1`, edit the `input=` and
   `output=` lines in `OXIE16.ini`. This is safe: the signature covers only
   the `.lua` file, so the port lines can be edited freely.
4. Restart the loader and watch it load:

   ```sh
   systemctl restart acvs
   journalctl -u acvs | grep OXIE16
   ```

> **Different MPC firmware?** The shipped `.ini` is signed for the firmware
> this project is developed on (MPC 3.10.x). The loader refuses a mismatched
> script **silently** — no log line, no error. If the journal stays quiet,
> re-sign the pair yourself: `./build.sh` with your firmware binary, about
> ten minutes ([`CONTRIBUTING.md`](CONTRIBUTING.md)).

### Step 2 — E16 side (~5 minutes)

1. Put the E16 in disk mode and copy `e16mixer.lua` into its `/scripts`
   folder, then eject.
2. Start the script from the e16-launcher menu. There is no signing step on
   the E16 side.

### Step 3 — Connect and boot (the order matters!)

1. Connect the E16 to the MPC (USB is the tested path; DIN works too).
2. Boot or reboot the **E16 first**, then restart the MPC loader:
   `systemctl restart acvs`. The MPC binds its MIDI output port at
   service start — after every E16 reboot, flash or USB-storage visit the
   link is silently dead until the service restarts again (LIMITATIONS L6).
3. Verify: the E16 title line shows the page name (not `NO MPC`), and the
   display slots fill within ~320 ms of turning a page.

### Step 4 — optional: Q-Link mode sync (v1.5.0)

Switching the E16's PROJECT/TRACK/QLNK pages can also switch the MPC's
Q-Link mode, so the MPC's own Q-Links always match what the E16 page
controls, and the other way round. The MPC's Lua API cannot do this alone:
the script asks the MPC through our library
[Live Library](tools/live-library/README.md) (the installer puts it there). It ships
prebuilt in the release zip's `add-ins/` folder. More in
[`docs/USER_MANUAL.md`](docs/USER_MANUAL.md) (Q-Link mode sync). Without
it the mixer works exactly as before; only the mode stays manual.

### Step 5 — optional: VU metering (v1.4.0)

The VOL B output cells can show live peak levels of the MPC's output pairs
(Out 1/2 = MAIN, 3/4, 5/6, 7/8). The MPC's Lua API cannot see the audio
stream, so this ships as a small prebuilt add-in (`live-output-recorder.so`, an
LD_PRELOAD tap on the MPC's ALSA playback device) in the release zip's
`output-recorder/` folder. Install it once over SSH (MPC Developer Mode):

1. Copy the whole `output-recorder/` folder to the MPC, e.g.
   `scp -r output-recorder root@<mpc>:/data/tmp/live-output-recorder/`.
2. On the MPC, run `sh /data/tmp/live-output-recorder/install.sh -y` (as root).
   It installs to `/data/mpc-addins/live-output-recorder/`, extends the MPC's
   LD_PRELOAD (never replaces other add-ins), and restarts the MPC.
3. Verify with `journalctl -u acvs | grep -i meter` — you want the
   `meter: getPairs loaded` line — then play something and switch the E16
   to VOL B.

Everything is in [`output-recorder/README.md`](output-recorder/QUICKSTART.md) inside
the zip. Without the add-in the mixer works exactly as before; the VOL B
cells keep their value arcs and one `loadlib FAILED` line appears in the
journal. Note: the tap is post-mute, so muted outputs show silence, and
the metronome bypasses output mutes (it lands on its assigned pair
regardless) — both are MPC engine behaviour, not metering quirks.

### First steps after install

Turn pages on the E16 (Shift + push an encoder, or press one with the picker
overview open; the label printed above a knob is exactly the page that knob
opens, v1.4.6 -- the bottom-left knob opens `VOL A`, the bottom-right one
`SCREEN`). Page map since v1.4.7, read from the bottom-left: bottom row
13–16 `VOL A, VOL M, TRACK, SCREEN`, second row 9–12 `PAN, PAN M, PROJ1, PROJ2`, third row
5–8 `SND1..SND4`, top row 1–4 `SNDB1..B4`; the scene boots on `VOL A`.
Channels count from the bottom-left
too: the bottom-left knob is Track 1 on every page (v1.4.6). Daily
use: turn an encoder, press+turn for fine, push a Q-Link encoder to toggle
its boolean (see [`docs/USER_MANUAL.md`](docs/USER_MANUAL.md)).

## Architecture

```mermaid
flowchart TD
  mpc["Akai MPC Live III<br/>OXIE16.lua device script<br/>(acvs service)"]
  link["MIDI link<br/>CC-only, Protocol v3<br/>16+1 channels"]
  e16["OXI E16<br/>e16-launcher firmware<br/>OXIE16 mixer script"]
  mpc -- "values, names, colours, ring positions, VU levels" --> link
  link -- "CC 10/11 turns, CC 99 page, CC 100 heartbeat, CC 127 push" --> mpc
  link -- "ring.* per-LED RGB, OLED slots + title" --> e16
  e16 -- "turns / pushes (QDELTA, 1/8 steps, offset 8192)" --> link
```

Both sides run 20 ms tick loops. The MPC is the state owner on the Q page: it
polls the MPC Lua API (`pollQ`), pushes state in a drip sweep (one slot per
tick, ~320 ms for a full page) so the E16's MIDI input never drops burst tails,
and re-asserts after page entries. The E16 owns nothing but its own rendering
plus the turn/push events.

## Repository layout

```text
oxie16/
├── README.md                     ← this file
├── LICENSE                       ← MIT
├── CHANGELOG.md                  ← one entry per release tag (vX.Y.Z)
├── CONTRIBUTING.md               ← build, sign, verify, test workflow
├── build.sh                      ← minified artifact + signed .ini (needs MPC_BIN)
├── editor/                        the layout editor, a page for the web server
├── mixer/                         Live Web Mixer with clips: WebMixer.lua and its page
├── track-recorder/                Live Track Recorder, a VST2 insert
├── output-recorder/               Live Output Recorder, an add-in
├── shared/                        closures both MPC scripts use (tools/embed-libs.py)
├── src/
│   └── OXIE16.lua                ← MPC-side device script
├── script/
│   └── e16mixer.lua              ← E16-side e16-launcher script
├── docs/
│   ├── PROTOCOL.md               ← full CC map, timing, rate limits
│   ├── LIMITATIONS.md            ← platform limits, evidence tags, workarounds
│   ├── EDITOR.md                 ← the mapping editor, step by step
│   ├── USER_MANUAL.md            ← operation, ring semantics, troubleshooting
│   ├── DEPLOY_TOOLCHAIN.md       ← signing, services, release pipeline, CI
│   ├── PANEL_RESEARCH.md         ← MPC panel-note research: XL note map, gating result, learn routes
│   └── TESTS.md                  ← the offline test suite and its strategy
├── tests/
│   ├── harness.lua, mock_mpc.lua, mock_e16.lua   ← mocked device APIs
│   ├── test_mpc.lua, test_e16.lua                ← behaviour tests (lua5.4)
│   ├── static_check.py           ← static contract checks (python3)
│   └── run_tests.sh              ← all three layers, as CI runs them
├── tools/                        ← build/sign chain (minify, sign, verify, ini gate)
└── scripts/
    ├── check-balance.sh          ← syntax-block balance gate (CI)
    └── pack-release.sh           ← packs the release zip (CI creates it, the maintainer completes it)
```

## Documentation

- [`docs/EDITOR.md`](docs/EDITOR.md) — the mapping editor, step by step.
- [`docs/PROTOCOL.md`](docs/PROTOCOL.md) — every CC number, the 14-bit value
  space, the drip sweep, the display pacing ceilings.
- [`docs/LIMITATIONS.md`](docs/LIMITATIONS.md) — what the MPC Lua API, the
  firmware and the wire cannot do, each with an evidence tag and the shipped
  workaround.
- [`docs/USER_MANUAL.md`](docs/USER_MANUAL.md) — how to use it on stage.
- [`docs/DEPLOY_TOOLCHAIN.md`](docs/DEPLOY_TOOLCHAIN.md) — signing, service
  restarts, GitHub releases and CI.
- [`docs/PANEL_RESEARCH.md`](docs/PANEL_RESEARCH.md) — the MPC panel
  research: the emulated XL panel-note map, the external-MIDI gating result on
  a stock Live III, stock MIDI-Learn routes, and injection perspectives.
- [`docs/TESTS.md`](docs/TESTS.md) — the offline test suite: block balance,
  static contract checks (the bare-`q` crash class), and behaviour tests
  against mocked MPC and e16-launcher APIs; CI runs all of it on every push.

- [`tools/live-library/README.md`](tools/live-library/README.md) - the library that asks the MPC
  what its script API does not offer, for scripts of your own too.
- [`tools/live-web-server/README.md`](tools/live-web-server/README.md) - the web server: a page for your
  own script or add-in.

## References & credits

This project stands on the shoulders of the Akai MPC controller-scripting
community and borrows documented findings from:

- [fuzboxz/mpc-launchcontrolxl-mk3](https://github.com/fuzboxz/mpc-launchcontrolxl-mk3) —
  same Lua controller layer and signing scheme; the `QLINK_ORDER` mapping and
  the "never verify a write synchronously" doctrine are cross-verified there.
- [open-mpc/mpc-controllers](https://github.com/open-mpc/mpc-controllers) —
  platform findings (`package.loadlib`, `scriptVersion` strictness, native call
  costs), esp. PR #11 and `docs/findings/FINDINGS.md`.
- [e16-launcher](https://github.com/charlesvestal/e16-sdk-examples) — the E16 custom firmware this project runs on: the Lua script runtime, the `ring.*` per-LED API and the OLED slot model. Installing it: `docs/DEPLOY_TOOLCHAIN.md`.

## Status

Actively developed. The behavior of every parameter class is verified against
device logs before it is declared fixed; a small number of findings are still
pending evidence (tracked in LIMITATIONS with `[p?]` tags).

## License

MIT — see `LICENSE`. Custom firmware and device scripting are entirely at your
own risk; nothing here is affiliated with Akai or OXI.

No software or firmware of Akai Professional or inMusic comes with it. The library only holds short patterns of instructions, to recognize a function
of the MPC before it calls it. Akai Professional and MPC are trademarks of inMusic Brands, Inc.
