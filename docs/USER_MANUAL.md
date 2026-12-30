# OXIE16 User Manual

## What you need

- An Akai MPC Live III with the OXIE16 device script installed and running.
- An OXI E16 running the e16-launcher firmware with the OXIE16 mixer script
  loaded.
- A MIDI connection between the two. After the E16 reboots or visits
  USB-storage mode, **restart the MPC service** once (see Troubleshooting).

## The pages

The E16 has 16 pages, selected with the launcher's page control (Shift + push
the encoder, a press with the picker overview open, CC 99 on the wire).
Shift+push encoder N opens the page **printed above that knob**: the launcher
numbers its knobs top-down (encoder 1 = top-left, encoder 13 = bottom-left)
and prints the picker the same way, so page N's cell sits exactly at encoder
N and no redirect is needed (v1.4.6). The mixer itself counts channels from
the bottom-left (channel 1 = the bottom-left knob), like the rest of the
surface: the picker overview, the mixer display and the knob layout all read
from the bottom-left. The page order is the comfort order since v1.4.7: VOL
and the Q-Links at the bottom, PAN above, the sends on the two top rows.
Read from the bottom-left, the grid is:

| Page | Name | What the 16 encoders do |
| --- | --- | --- |
| 13 | `VOL A` | Track volumes 1–16, MPC fader law on the labels (the boot page) |
| 14 | `VOL M` | Submixes 1–8, returns 1–4, outputs 1–4 of 16 (Out 1/2–7/8, volume). The output cells double as VU meters (see "VU metering on VOL B", below) |
| 15 | `TRACK` | Q-Links of the MPC's Track mode (v1.4.9; the mode follows the page automatically since v1.5.0) |
| 16 | `SCREEN` | The 16 Q-Links of the current MPC bank |
| 9 | `PAN` | Track pans, `L50 … C … R50` labels, bipolar ring |
| 10 | `PAN M` | Submix/return pans, plus the first 4 of the 16 outputs (v1.4.4) |
| 11 | `PROJ1` | Q-Links of the MPC's Project 1 mode (v1.4.9; the mode follows the page automatically since v1.5.0) |
| 12 | `PROJ2` | Q-Links of the MPC's Project 2 mode (v1.4.9; the mode follows the page automatically since v1.5.0) |
| 5–8 | `SND1..SND4` | Track sends 1–4 |
| 1–4 | `SNDB1..B4` | Submix sends 1–4; returns and outputs have no sends, their channels stay dark |
The scene boots on the VOL page (`controller.setPage`, v119 firmware; the launcher itself boots on page 1, a LIVE page since v1.4.7, so the scene always forces VOL A). Bank B
is resolved once per session straight from the MPC's master-bus list
(`masterTracks`) by track TYPE, never by position: submixes 1–8, returns
1–4, outputs land on their channels whatever the project's
track count is (a 27-track project proved the old fixed indices wrong).
The MPC builds 16 outputs (Out 1/2–31/32); VOL B shows the first four, the
resolve log names the full counts.
Renamed buses keep working (the type does not change); a bus the project
does not have simply leaves its channel dark. Returns and outputs carry
no sends on the device, so their SND B channels stay dark too; their
volume (VOL B) and pan (PAN B) keep working.

Every drawn channel is driven by the knob directly under its label: the
channel space counts from the bottom-left (v1.4.6: channel 1 = the
bottom-left knob, its cell and its ring; the launcher's top-down encoder
ids are flipped scene-side), so turns and pushes always match the labels.

The Q page is the identity too: E16 channel `k` is MPC Q-Link `k`, so what
you see on the MPC's Q-Link screen is what you get, in the same order.

## Turning things

- **Turn** — one full revolution (36 detents) sweeps the whole range.
- **Press and hold + turn** — fine mode, 1 of the 128 range units per click
  (about 1/3.5 of a normal detent's step). On a Q-Link start turning within
  half a second, after that it is a quick learn.
- **Hold (Q-Links of Project 1, Project 2 and Track)** - quick learn: hold the
  encoder until the title says `LEARN: MOVE A CONTROL`, move a control on the
  MPC, let go. The Q-Link behind the encoder now moves that control; what was
  on it before is replaced. Move several and the last one counts, move none and
  nothing changes. Works on free encoders of a volume page and with Q-Link
  layouts too, but not in Screen mode. A hold action set in the mapping goes
  first. On a page of your mapping it learns in the mode the MPC is in. If
  holding does nothing, `journalctl -u acvs | grep "OXIE16.*learn"` tells
  why.
- **Your own pages** - the editor at `http://<address of the MPC>:8616` changes what
  every encoder does, see [`EDITOR.md`](EDITOR.md).
- **Default mapping** - without a `mapping.json` the pages above are in use, and a
  page your mapping leaves out stays the one above. `templates/default.json` holds
  exactly these pages, to start your own from (editor: Mapping tab, `Load
  default`, or `Make it mine` on a single page). The MPC script and the E16 scene
  must be from the same version. (Older texts here call `VOL M` VOL B and `PAN M`
  PAN B.)
- **Hybrid pages** (volumes, with Q-Links on the free encoders) - the editor's Page
  tab sets `Q-Links from`: a fixed mode, which the MPC switches to when you open
  the page, or `last opened`: the Q-Links that were open last, on the E16 or on
  the MPC, without switching the MPC. Needs a script from this version on; an
  older one leaves such a page out.
- **Push (page 4)** — toggles a boolean Q-Link (LOOP, METRONOME, …) or steps
  a multi-value enum (e.g. Off → Follow → Page, push always re-selects Follow).
  Pushing a parameter that is neither is ignored.
- **Push (PAN A / PAN B, v1.4.5)** — pans that channel to the center; the ring
  snaps to the top seam at once.
- **Push (VOL A / VOL B, v1.4.5)** — toggles that channel's mute. A muted
  channel's cell prints `MUTE` instead of its name (the name comes back on
  unmute, and an unmute on the MPC itself repaints within half a second).
  Pressing a dark channel does nothing.
- **Push (SND A / SND B, v1.4.8)** — toggles that channel's send between
  0% and 100%: any value above 0 goes to 0, from 0 it goes to 100%, and
  the next press is back at 0 (no memory of the old value). The ring snaps
  at once. Pressing a dark channel (the returns and outputs carry no
  sends) does nothing.
- The dark pages keep their press silent. (Since v1.4.9 there are no dark
  pages left — all 16 cells are live.)

While you turn, the slot shows the parameter's value text for a second; the
title line shows **name + value** of the last turned Q-Link permanently after
that.

## How the Q page talks to the MPC (native binding)

On the Q page the MPC script does not translate turns itself. Instead it tells the
MPC engine to treat each encoder's value-lo CC as that Q-Link's "infinite knob"
input (`AddInfiniteCCToQLink`, one binding per encoder, channel `k` to Q-Link
`k` — the identity, like the display). What you feel is the engine's own
handling:

- ranges clamp themselves (no more end-of-range specials),
- booleans and enums step the way the MPC screen does,
- every detent lands directly, with no popup gating or retry ladder.

The binding follows the page: it is set up on entering the Q page, taken down on
leaving it or unloading the script, so the mixer pages are untouched. The
E16-side scene sends each turn as a signed delta in chunks of at most 63 units
(signed two's complement on the wire: 1..63 clockwise, 65..127 counter-
clockwise), and maps one full rotation of 36 detents onto the whole 128-unit
range with a remainder-free accumulator.

This is the only turn mode: since v1.1.1 the classic software path (the
script reading turns and driving the Q-Link API itself, with escalation,
clamping and probes) is gone from the codebase. There is no
`CFG.nativeQLink` switch anymore. On a device without the
`mappings.controlSurface.qlinks` binding API the Q-page encoders do
nothing (the script logs a hint on page entry); if you need the old
dual-mode script, use the `legacy` branch or the v1.1.0 tag.

## Q-Link mode sync (v1.5.0)

Since v1.5.0 the Q pages switch the MPC's Q-Link mode themselves: opening
PROJECT 1 sets the mode Project 1, PROJECT 2 sets Project 2, TRACK sets
Track and QLNK sets Screen. You no longer hold the Q-Link button and tap
the mode tile by hand — the page you open IS the mode you get.

**The other way round too:** choose one of these four modes on the MPC while
the E16 shows a page of Q-Links, and the E16 goes to the page of that mode.
This also works with pages of your own mapping, if they show nothing but
Q-Links and have a fixed mode; of several, the lowest page number counts. Pages
with channels on them stay where they are.

The script cannot reach the mode through the Lua API. It asks the MPC through
the library `live-library.so`, which the installer brings. The
log says `Q-Links: mode and LEARN work without Sidekick`. There is nothing to
set up.

### On an MPC OS the library does not know

Then the log says `Q-Links: only with the Sidekick add-in`, and the mode sync
rides on that add-in (github.com/jhirn/mpc-sidekick, MIT): each page change
appends one command line to the add-in's shared folder and the add-in,
running inside the MPC app, presses the panel for you. The installer brings it
along. By hand, once (needs Developer Mode, Preferences >
Enhancements, which opens both doors: root SSH from a computer, and the
developer panel's own on-screen terminal, hold SHIFT + MENU). Every
piece ships prebuilt in the release zip's `mode-sync/` folder — nothing
to compile; the zip's `mode-sync/README.md` is the step-by-step
quickstart for both paths. In short:

1. Skip this step if MPC Sidekick is already installed
   (`/data/mpc-addins/sidekick/panel.so` exists): our trimmed copy would
   replace it. Otherwise copy the Sidekick panel add-in (the release zip's `mode-sync/
   sidekick/` folder, or `tools/sidekick-addin/` in a checkout:
   panel.so, sidekick.conf, addin.manifest, mpc-plugin.json plus the
   shared installer scripts) to a temporary folder on the MPC and run
   `sh install.sh -y` there; it registers the .so in MPC's LD_PRELOAD
   and restarts MPC (save your project first).
2. Copy the folders `mode-sync/live-library/` and `mode-sync/live-web-server/` of the
   release zip to a temporary folder on the MPC too and run `sh install.sh -y` in each.
   For the layout editor and the mixer do the same with the folders in `web/` of the zip.
   The web server is closed for the network then: [who can open the page](EDITOR.md#who-can-open-the-page).
3. Deploy the current MPC script pair (build_sign flow, restart the
   script service); the banner tracks the internal scene/script
   version, not the release number.

No computer at hand? All of the above is just file copies plus
`install.sh`, so Way B runs it entirely on the MPC: the on-screen
terminal (SHIFT + MENU) works as root, and the device's wget and unzip
download and unpack the release zip right there — the mode-sync README
in the zip spells the commands out.

**After every reboot (MPC Live III):** the MPC's root filesystem is
read-only, so the installer can only register the .so through /run
(tmpfs), which a reboot clears. Install the community **Addin
Restore** patch once (open-mpc/mpc-vst-plugins, `addin-restore`, also
in the Plugin Manager's patches section; tested on the Live III): its
device script on the content drive notices a missing add-in at every
MPC start, rewrites the drop-in and restarts MPC once, automatically.
After that a power cycle costs one automatic restart right at the
start and nothing else; no SSH, ever.

    scp addin-restore-patch.sh root@<mpc>:/tmp/
    ssh root@<mpc> "sh /tmp/addin-restore-patch.sh status && sh /tmp/addin-restore-patch.sh install"

Without the patch, re-run the installer once after each reboot
instead:

    sh /data/mpc-addins/sidekick/install.sh -y

Right after a reboot no project is open, so the MPC restart it does is
harmless and the sync works immediately.

Without the add-in or the .so nothing breaks: the script logs one hint
(`mode sync: bridge not found` or `panel-cmd append failed`) and the
mode stays manual, exactly like v1.4.9 — you flip the E16 page and the
MPC mode together by hand again. For a dry run in the emulator there is
`tools/oxie16-mode-daemon.sh` (QEMU only), which speaks the same command
file.

## Ring semantics

Every ring is drawn from these elements:
  colour.
- **Zero mark** — a value of 0 lights one LED on each side of the bottom
  seam, in the track's colour: you always see *which* encoder it is, even
  at zero. The mark runs at the FULL arc brightness and is distinguished
  from the arcs by its form alone (two LEDs symmetric around the seam
  instead of an arc shape), so its tone never shifts against the arc
  (an orange track stays orange at zero, it does not fade to red).
- **Pan (page 15)** — bipolar like a pan knob: the zero point is the **top**
  seam. Centre = one LED each side of the top; hard left lights the
  whole left half, hard right the whole right half. The centre mark covers
  exactly the values the label still rounds to "C", so ring and label never
  disagree about where the middle is.
- **VU meter (VOL B output cells, v1.4.0)** — while the MPC plays, the four
  output cells (top row: Out 1/2 = MAIN, 3/4, 5/6, 7/8) replace their value
  arcs with a peak meter: lit count = level in dBFS (−60 dB floor to
  0 dBFS, ~3.75 dB per LED), green below −22.5 dB, yellow to −10.8 dB, red
  above. Attack is instant, the bar decays smoothly. The value arc comes
  back when the cell falls silent or while you turn that encoder. Submix
  and return cells never meter (the MPC engine gives them no audio
  stream); they keep their value arcs.
- **Red, whole ring** — overload flash (track clipping), highest priority.
- **Completely dark (page 4)** — this Q-Link is not assigned in the current
  bank. Turning and pushing it does nothing, on purpose.
- **Slow response while fast-turning** — the ring follows 1–2 detents behind
  and snaps when you stop. Normal, see LIMITATIONS.

## Reading the display

- **Slot labels** are 4 characters, abbreviated to fit
  (`MACRO 1 → M 1`, `SAMPLE DECAY → Spl Dec → Dec` on pages where every name
  shares the same first word). Some words deliberately stay spelled out where
  space allows (LOOP, TRACK, OSC in titles).
- **Title line** — up to 15 characters (a device limit): `Spl Dec 100`,
  `LOOP Bar: 7`, `TC 100`. `NO MPC` means the MIDI link is dead (see
  Troubleshooting).

## Colours

On the VOL/PAN/SND pages the rings show **track colours**. On the Q page the MPC groups
the Q-Links by the words in their names and gives each group its own colour
(Attack/Decay/Sustain/Release of one envelope share a family colour; the
envelope digit itself never splits groups; plugins' `PLUGIN MACRO 1..4` share
one colour). Within one page two different groups never share a colour; the
same family can show a different colour on a different page (colours follow
first-appearance order on each page).

## VU metering

The VOL cells double as live peak meters. Every meter is a dBFS ring:
LED 1 sits at the −60 dB floor, LED 16 at 0 dBFS, about 3.75 dB per
LED, green/yellow/red bands like a channel strip. A peak at full
scale flashes the whole ring solid red for half a second (clip
flash). Levels attack instantly and decay smoothly; turning an
encoder suspends its cell's meter for the turn window so the value
arc stays readable. A cell without metering keeps its plain value
arc.

What each cell group meters:

- **VOL A (the tracks) and the first 12 VOL B cells (submixes and
  returns):** the meters of the MPC itself, after the fader. They need
  the library (`live-library.so`, the installer brings it), but no insert on
  the track. Without it the cells keep their value arcs.
- **The last four VOL B cells (output pairs):** Out 1/2 (the main
  path), 3/4, 5/6 and 7/8, metered after the output-strip mutes by
  the metering add-in (`live-output-recorder.so`, an LD_PRELOAD tap on the MPC's
  ALSA playback device — the MPC's Lua API cannot see the audio
  stream itself), shipped prebuilt in the release zip's `output-recorder/`
  folder (see the README and the zip's `output-recorder/README.md` for the
  two-command install). Without it these cells keep their value arcs
  and the journal logs one `loadlib FAILED` hint.

Two things follow from where the output-pair tap sits (after the
output-strip mutes):

- Muted outputs show silence — mute is audible on the meter too.
- The metronome bypasses output mutes and lands directly on its
  assigned pair, so a muted "silent" project can still tick on
  pair 0.

### The Live Output Recorder

The same add-in records the outputs, one FLAC file for every stereo pair that plays, also while the MPC is stopped. Hold Shift and press Rec to Arrange on the MPC to start and to stop, its
light blinks meanwhile, bright while Rec to Arrange is on, dimmed while it is off. The E16 and the Live Web Mixer show that recording too and can stop it. More: `output-recorder/README.md`.

### The Live Track Recorder

Since v1.9.2 the insert is only needed on the channels you want to record, each to a file of its own. The levels come from the MPC itself. Only if
a firmware is different and these cannot be read, the insert delivers them as described here.

Its page has two switches. **Arm Track** (on for new inserts): switched off, the recorder leaves this channel out.
**Record Tracks** starts and stops it for all armed channels and is on in every insert while it runs, also without the E16 and the Live Web Mixer. Next to them it says how many inserts there are and how many of them will record, for example `5/6 tracks armed`. The
browser mixer has buttons for both.

The Live Track Recorder is a small VST2 insert plugin, called `Track Rec` on the MPC,
shipped prebuilt in the release zip's `track-recorder/` folder (its
README covers the two install ways). The plugin is a pass-through:
no sound of its own. It writes files only while it records. It sits pre-fader and
pre-mute, so the display folds the insert peak with the track's
Volume fader and shows silence on Mute; an insert clip at full
scale flashes the ring like any other meter (an internal-track
clip, distinct from the output-pair clip).

**The plugin must be on insert slot 4** (the fourth insert from the
top). The automatic track-mapping reads exactly that slot; a different
position will leave the instance unmapped.

**The comfortable way to put it on many tracks: build the FX rack
once, save it as a preset.** Insert `Track Rec` on slot 4 of one
track, then save that track's FX rack as a preset (the MPC's own
*Save Track FX Rack*). Load that preset on every further track you
want metered — submixes and returns take it exactly the same way — and
the meter insert travels with your project saves. That is as far as
it can be automated: the MPC's Lua API can save an FX rack but has no
function to LOAD one or to add an insert, so the per-track load stays
this one click in the UI.

Each inserted instance finds its track by itself within a few seconds. The
lookup is read-only: it does not bypass or mute inserts, rename tracks or
need playback. Track names must be unique. The manual escape hatch: select
the preset
**"Meter N"** on the instance in track N (1-based) and the plugin
claims its slot itself, surviving a project reload. Output masters
have no insert VU by design — their pairs are already metered by the
output-pair tap.

Without the plugin the mixer works exactly as before: the VOL A
cells and the submix/return cells keep their value arcs and the
journal logs one `track meter: registry unavailable` hint.

## Troubleshooting

| Symptom | Meaning | Fix |
| --- | --- | --- |
| Title shows `NO MPC` permanently | The MPC's output port is dead (typically after an E16 reboot/USB round trip) | Restart the MPC service (`systemctl restart acvs`); do not trust `failed=0` counters |
| Slots stay empty / ring dead right after reconnect | Output port bound at service start (LIMITATIONS L6) | Same: restart the MPC service with the E16 connected |
| A Q-Link ring is dark and dead | The slot is unassigned in this bank | Nothing to fix; assign the Q-Link on the MPC if you want it |
| A parameter's title shows no name, only a value | The MPC API returns an empty name for that parameter (known platform issue) | Send the debug log to the project; the script logs one diagnostic line per parameter |
| Ring red, whole circle, briefly | Overload flash | Lower the track level |
| Ring lags 1–2 detents during fast turns | Position reads lag behind | Cosmetic; it snaps on settle |
| A ring theme colour is pure red | That group was assigned the red palette slot | By design; red is also the flash colour |
| The last four VOL B cells (output pairs) show value arcs, no meter bars | The metering add-in is not installed (journal: `loadlib FAILED`) | Optional: install the zip's `output-recorder/` folder, see README Step 5; verify with `journalctl -u acvs \| grep -i meter` → `meter: getPairs loaded` and the 2.5 s `VU main=…` status line |
| VOL A cells and the first 12 VOL B cells show value arcs, no meter bars | The library is missing or has another version (log: `no meters of the MPC`) | Run OXI E16 Setup again, or `sh install.sh -y` in the zip's `mode-sync/live-library/` folder |
| The web page works, the E16 shows NO MPC | The MPC did not find the E16 again after it was unplugged | Wait ten seconds. If it stays, restart the MPC with the E16 connected |
| The web page does not open, the E16 works | The page is closed for the network, because the question on the MPC was not answered with OK twice (`bind=127.0.0.1` in `/data/mpc-addins/live-web-server/live-web-server.conf`, [how to change it](EDITOR.md#who-can-open-the-page)), or the web server is missing (journal: `web:`) | [Who can open the page](EDITOR.md#who-can-open-the-page), or run OXI E16 Setup again |
| One track's VOL A cell never meters, others do | Another channel has the same name | Rename one of them |
| VOL B meters frozen while music plays | E16 not on VOL B, or the meter add-in died | Meters only render on VOL B; check the journal line above |

## Field-test checklist

Use after every deployment of either script:

1. Q page entry: no `lua call failed` in the journal; slot labels and value
   texts arrive.
2. Turn Sample Decay/Release once: title shows a name (or the one-line
   diagnostic appears in the journal — that decides the empty-name question).
3. Env pages: Decay trio / Attack pair / Sustain / Release / Decay 2 in five
   distinct colours.
4. Macro columns by number (one colour per family), OPX-4 macros likewise.
5. Zero: an encoder at 0 shows the dim two-LED mark; an unassigned encoder is
   fully dark and inert.
6. Pan: centre shows the dim top pair; left/right arcs grow to the half rings.
7. Title fresh after page/bank switches; `failed=0` and no error lines in
   `journalctl -u acvs`.
8. Page layout (v1.4.7): boot shows VOL A with the Track-1 label bottom-left;
   turning the bottom-left knob moves Track 1 and lights the ring around
   THAT knob; Shift+push the bottom-left knob opens VOL A directly (no
   redirect); the bottom-right knob opens the Q-Links; the second row from
   the bottom prints PAN, PAN M; the two top rows print the sends; the
   picker prints VOL A bottom-left and SCREEN bottom-right, and every label
   sits above the knob that opens it.
9. Press (v1.4.5/v1.4.8): on PAN A, a press snaps the ring to the center top pair;
   on VOL A, a press swaps the cell to `MUTE` and a second press brings the
   name back; on SND A, a press toggles the send between 0% and 100% and a
   second press flips it back; press+hold+turn stays a fine adjust and never
   presses.
10. VU meter (v1.4.0, only with the metering add-in installed): play a
   sequence on the MPC, switch the E16 to VOL B — the four top-row cells
   show moving green/yellow/red bars, a loud main pair triggers the
   red clip flash, submix/return cells keep their value arcs; the
   journal shows `meter: getPairs loaded` and a `VU main=…` status line
   every 2.5 s.

## Debugging

The MPC script logs through `journalctl -u acvs` (prefix
`[OXIE16]`). `CFG.debug` enables per-detent traces, `CFG.trace` the loop
parameter traces; the debug line budget is 300 per service start. The E16
shows receive errors on the slot labels themselves.
