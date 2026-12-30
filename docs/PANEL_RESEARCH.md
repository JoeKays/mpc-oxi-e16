# Panel Research: Remoting the MPC via Panel Notes (MPC OS 3.10.x)

Technical reference for the research stage on "panel notes and learn
routes on the MPC Gen2 (MPC XL / MPC Live III)". Status: 2026-12-12.
Applies to MPC OS 3.10.x standalone (Gen2 firmware). The mixer
development history of this repository is documented in CHANGELOG.md
and is not repeated here.

Evidence tags follow LIMITATIONS.md: `[dv]` device-verified on our
MPC Live III + E16 (field logs) · `[ev]` emulator-verified ·
`[dp]` verified against the MPC Lua API dumps · `[qs]` verified
against QEngine source code · `[xv]` cross-verified against reference
repos / community findings · `[p?]` evidence pending.

Contents: 1 Summary · 2 Platform basics · 3 Tooling and scan
methodology · 4 XL panel note map · 5 Shim reference tables and
family cross-reference · 6 Field test (gating result) · 7 Learn
routes on the Live III · 8 E16 launcher scripting · 9 Injection
perspectives · 10 Open questions · Sources.

## 1. Summary

- **Question:** Can the MPC be remote-controlled through the panel
  note map of its internal USB panel, via an external MIDI input
  (views, tap, shift, learn)? The emulator (QEngine) injects notes
  exactly that way, and everything works there.
- **Answer: No on a stock device.** The panel handler only listens to
  the internal USB panel system. External notes on channel 0 (0x90)
  do arrive, but they are consumed by the track/pad layer ("everything
  is a pad press") `[dv]`. An ACVG note scan would not have solved the
  routing problem: the route is missing, not the numbers.
- **What works instead (stock, no hacks):** CC-based MIDI learn. The
  Q-Link macro layer (Project 1/2, Track, Screen) learns external CCs
  through its learn flow; the E16 sends CCs over the same USB route as
  the mixer protocol `[dv]`.
- **For the future:** panel and touch injection into the internal
  panel stream are community-proven on the Live III (section 9); the
  note map in section 4 and the lamp data in section 4.4 are the key
  ingredients for that route.

## 2. MPC Gen2 platform basics (OS 3.10.x)

### 2.1 One image, per-device identity

- **One OS image for all Gen2 devices.** The update image from the
  downloads page (RK3588/arm64) contains the product codes ACVA3
  (One G2), ACVC (XL), ACVG (Live III), ACVR2 (Key 37 G2), ADA2/ADA2S
  (Force). Device identity comes from the devicetree product code, not
  from the image `[qs]`. An emulator sets the identity explicitly via
  `--product-code` / `MPCSURFACE_PRODUCT_CODE` `[qs]`.
- **Consequence:** the XL button handlers are part of the same binary
  that runs on the Live III. Whether the Live III accepts XL notes is
  a gating question (does the product ID block the handler?), not a
  question of code existence. The XL-only controlSurface objects
  (keypad, cursor, mixer categories and others) are present in the
  Live III runtime dump as complete button objects with
  Press/Release/Hold/DoublePress/Help entries `[dp]`.
- The gating is behavioral, at dispatch level: on the Live III the
  physical Q-Link key under Shift cycles the Q-Link column assignment
  instead of opening the XL learn mode `[dv]`. Same firmware,
  per-device input interpretation.
- **SSH since 3.10.1:** with Preferences > Enhancements (Beta) >
  Developer Panel, SSH works on the device (community field proof on
  exactly this firmware version; no certificate hack needed). The
  rootfs is read-only (dm-verity); custom services run via
  systemd-run / autorun hooks (SSH stick) instead of system units
  `[xv]`.

### 2.2 Panel USB-MIDI channel model

Verified on the emulated XL (ACVC); the Live III is expected to
behave analogously at its own panel `[ev]`:

- **ch0 = buttons.** Note-on/off = press/release. The full map is in
  section 4.
- **ch9 = pads through the panel map.** 16 pad notes, identical to
  the shim's ACVA3 pad table: 0x25, 0x24, 0x2A, 0x52, 0x28, 0x26,
  0x2E, 0x2C, 0x30, 0x2F, 0x2D, 0x2B, 0x31, 0x37, 0x33, 0x35
  (pad 1 bottom left) `[ev]`. Reactions are strong at exactly
  these 16 notes with a project loaded.
- **ch15 = pads through note-in.** Full note range, not just a pad
  window (every octave probe note 0x00-0x78 reacted with a
  chromatic instrument loaded) `[ev]`. Notes on ch15 trigger AND
  select the pad (note = 0x24 + pad index in the kit) `[ev]`.
- **ch1-8, ch10-14 = silent** (probed with a note sample per channel;
  only ch9 and ch15 reacted) `[ev]`.
- Whether the ch9 panel-pad path also selects (not only triggers) is
  unresolved; ch15 is the practical channel for pad remote control.

### 2.3 Encoders, lamps, pads, heartbeat

- **Encoders:** CC on ch0. Data dial = CC 0x64, Q-Links = CC 0x10+,
  7-bit two's complement per detent (relative, +1 = 0x01,
  -1 = 0x7F) `[qs]`. Turning a Q-Link on the panel implies a touch
  note (0x54+ on ch0), exactly like the physical knob `[qs]` -
  CAUTION: on the XL this range is the numeric keypad digits 1-8
  (see 4.1b #5); the Q-Link-touch attribution holds for the
  QEngine/ACVA3 reading only, and the shim's touch range collides
  with digit entry if a field is selected.
- **Button lamps:** CC `B0 <note number>` with the same number as the
  note `[qs]` `[ev]`. This is the primary discovery method for
  buttons with invisible effects (see 4.4).
- **Pads:** no CC lamps. Pad RGB is driven by SysEx
  `F0 47 7F 5A 65 00 04 <addr> <R G B> F7` with addresses 0x40-0x4F
  for the 16 pads (e.g. 00 7F 00 green, 0C 0C 0C dark grey,
  1F 1F 1F light). 0x0B frames with an incrementing counter pair are
  animation frames; one 292-byte block was a bulk pad update `[ev]`.
  Pad animation is playback-driven: it stops exactly on transport
  stop `[ev]`.
- **Step buttons (XL: 0x5C-0x6B):** also driven via SysEx, not via
  B0 lamps `[ev]`.
- **B1 messages** (B1 00-0F with values 01/03, B1 39-56 with 00):
  presumably Q-Link/knob state, low priority, not decoded `[ev]`.
- **Heartbeat:** SysEx ping/pong every 4 s
  (`F0 47 00 5A 52 00 04 ...` from the MPC, shim answers
  `F0 47 00 5A 53 00 05 ...`), ignorable `[ev]`.

## 3. Tooling and scan methodology

### 3.1 QEngine and the mpcsurface shim

QEngine boots the official Gen2 update image in QEMU (arm64). The
USB panel is emulated by the `mpcsurface` shim, which presents the
emulated panel USB-MIDI card to the MPC app and feeds it from a fifo.

- Build an instance:
  `new_instance.sh --name mpc-xl --product-code ACVC --firmware <image>`
  (a Live III instance works the same way with ACVG; the identity is
  only the product code).
- The serial console is the terminal that started the instance; log
  in as root without a password. The SSH port is listed in
  `build/instances/<name>/instance.env`. Only one QEMU per instance
  (flock guard, `.run.lock`); after a crash, clean up with
  `pgrep -af qemu` / `pkill -f qemu-system-aarch64` before the next
  start `[qs]`.
- Fifo commands in the guest:
  `echo 'press 0 0x21 400' > /run/mpcsurface.fifo`
  Commands: `press <ch> <note> [ms]` (tap, velocity 0x7F, hold time
  in ms, default 80), `on <ch> <note> <vel>` / `off <ch> <note>` (for
  hold tests and release-trigger detection), `turn dial|q1-4 N`,
  `touch q1`, `pad 1-16 [vel] [ms]`, `cc`, `sysex`, `list`. Channels
  are zero-based; notes and values are masked to 0x7F `[qs]`.
- **Panel/lamp logging:** `MPCSURFACE_VERBOSE=2` and
  `MPCSURFACE_LOG=/tmp/surface.log` as service environment log the
  complete panel traffic in both directions, including lamps (level
  2). The journal drops lines during pad animation, so use the log
  file. Per the shim source: "That log is how the lamp or note for
  a control this does not name yet is found" and "its lamp is the
  control change of the same number coming back" `[qs]` `[ev]`.
- WSL2 setup, build troubleshooting (docker group, arm64 binfmt
  registration, `QEMU_AUDIO=off`, CRLF in a Windows checkout, PEP
  668 venv) are documented in QEngine/qengine/RUNBOOK.md and are
  not repeated here.

### 3.2 scan-xl-notes.py: automated note scanning

Host-side scan driver (pexpect against the QEMU serial console).
Per note it takes three screenshots (before / note held / after
release) and computes pixel-diff metrics with the same weighting as
PIL's ImageChops histogram sum:

- `d_hold`: reaction while the note is held (press-triggered).
- `d_after`: difference between before and after (return behavior).
- `d_lasting`: permanent change = view switch or persistent state
  (the metric that separates "opens a screen" from "flashes").
- **Release-trigger pattern:** `d_hold` small but `d_after`/`d_lasting`
  large means the action fires on note-OFF. Both behaviors exist;
  scannotation underestimates release buttons if the after-shot is
  too early `[ev]`.

Operational features: per-note MPC health check; automatic
`systemctl restart acvs.service` plus a fresh baseline after a
panel-killer note; kernel console flood silenced (`dmesg -n 1`,
`printk` off) after an audit-flood crash; crash-safe CSV (flush after
every row, auto-backup `results-<stamp>.csv`); confirmation prompt
before the scan (load a project first; the UI must be in its normal
state for comparable shots); `--annotate` prompts for a human remark
per note (with UTF-8 sanitizing for console input); `--notes`,
`--chlist` (several channels per boot, adds a ch column),
`--skip`, `--prefifo` (fifo command before every before-shot, e.g.
`turn q1 1` to keep a parameter selected), `--predelay/--hold/--after`
timings, `--vel`, `--keep`.

Typical runs (from the QEngine checkout, inside the scan venv):

- Full scan, one channel:
  `scan-xl-notes.py --name mpc-xl --repo <QEngine> --first 0 --last 127 --ch 0`
- Targeted annotated pass (shortlist after a full pass):
  `scan-xl-notes.py --name mpc-xl --repo <QEngine> --notes "0x00,0x21,..." --annotate`
- Multi-channel scan:
  `scan-xl-notes.py --name mpc-xl --repo <QEngine> --first 0 --last 127 --chlist "9,15"`

Results land in `scan-results/<instance>/results.csv`, screenshots
in `scan-results/<instance>/shots/` (nXX_* for single-channel runs,
c<ch>_n<note>_* for multi-channel runs). `shotdiff.py a.ppm b.ppm`
localizes an invisible diff (bounding box, heatmap, optional
amplified diff image); `ppm2png.py` converts shots for review.

### 3.3 Methodology lessons (read before re-scanning)

- **The map is a context series, not absolute truth.** The same note
  can be a big view switch, a small transient, or a process killer
  depending on the UI state (documented examples: 0x30, 0x33, 0x28,
  0x31, 0x52) `[ev]`. Every annotation in section 4 therefore
  carries its test context where it matters.
- **Contamination sources:** loading a project mid-scan (baseline in
  a different mode than all note shots), an overlay left open (menu
  after 0x7B), context drift after killer restarts. The confirmation
  prompt and the rolling before-shot exist to prevent exactly this.
- **"Silent" is not "dead":** notes without a visible reaction split
  into (a) real toggles that only switch a lamp (detectable in the
  lamp histogram), (b) keys that act only in specific contexts
  (value keys, save, metronome, undo were all found this way in the
  plugin-edit context), (c) genuinely unassigned notes. Never skip
  null notes in later passes without checking these three classes.
- **Killer behavior is context-dependent:** the scan-time "killers"
  0x28/0x31/0x52/0x72 were harmless from plugin edit; they are 16
  Levels / Shift / Play / Pad Perform. Only 0x1D and 0x35 killed the
  MPC process in every tested context `[ev]`.

## 4. Panel note map, MPC XL (ACVC, emulator, MPC OS 3.10.1)

Complete ch0 map. All 128 notes were probed from multiple contexts
(main view, mixer view, plugin edit, list context) and annotated by
live observation of the emulator screen; lamp data comes from the
full B0 histogram (9382 log lines) after boot plus interaction
phases. The XL layout is its own, but overlaps largely with the
ACVA3 table (section 5).

### 4.1 Master table

Lamp column: CC lamp on `B0 <note>` (see 2.3). "SysEx" = driven
through the pad/step SysEx path instead.

| Note | Function | Lamp |
| --- | --- | --- |
| 0x00 | **Q-Links/Learn key.** Short press = Q-Link Edit Mode; hold = Q-Links overlay over the current screen; Shift+press = MIDI learn of the last-used control (learn loop emulator-verified) `[ev]` | yes |
| 0x01 | no effect with a plugin track selected, and no effect with a later track selected; unidentified | yes |
| 0x02 | **Outputs** (manual #59): selects the first available Output track as the current track (jump-to-first family, like 0x05) | yes |
| 0x03 | **Returns** (manual #60): selects the first available Return track as the current track | yes |
| 0x04 | Q-Link strip preset "Notes" (not a mixer category note; the effect shows even in the mixer view) | yes |
| 0x05 | **Submixes** (manual #61): jumps the track selection to the first available submix track (from main view, emulator-confirmed); no visible effect in the mixer view - track-selection navigation, not a mixer-category switch | yes |
| 0x06 | **TRK+ / Next track** (manual #62): steps the track selection to the next track (from main view, emulator-confirmed); no visible effect in the mixer view | yes |
| 0x07 | **TRK- / Previous track** (manual #62): steps the track selection one track back (emulator-confirmed); symmetric twin of 0x06 (TRK+) | yes |
| 0x08 | **Favorites** (manual #24, Shift+Sounds): Favorite Plugin Presets screen | yes |
| 0x09 | Erase (arrangement overlay; "Erase Arrangement" in plugin edit) | yes |
| 0x0A | **Set / Follow** (manual #39, emulator-confirmed): LED toggle, no screen change; with Set on (lamp lit), 0x60 (Step 5) assigns Last Step and opens the Last Step dialog (per the "Show Last Step Mode Dialog" preference); with Set off it does not | yes |
| 0x0B | Note Repeat (ACVA3-identical) | yes |
| 0x0C | **Opens the selected track's editor**: Kit Edit screen on a kit track, Plugin Edit with a plugin track selected (emulator-confirmed) | yes |
| 0x0D | **Sounds** (mode button, manual #23): Sound Selector screen | no |
| 0x0E-0x1C | dead zone: no reaction in any tested context, no lamps | no |
| 0x1D | **killer** (see 4.2), unidentified | no |
| 0x1E | unidentified toggle (lamp value 07) | yes |
| 0x1F | **Next Seq / Song** (mode button, manual #37): plain press opens Next Sequence Mode; a second press advances the triggered sequence 1 -> 2 and stays at 2; Shift+0x1F (hold 0x31) opens Song Mode `[ev]` | yes |
| 0x20 | Arrangement view | yes |
| 0x21 | **Mixer view** | yes |
| 0x22 | Stem screen | yes |
| 0x23 | **Pad Bank A** (manual #9, emulator-confirmed; ACVA3 reads the same notes as Q-Link bank A) | yes |
| 0x24 | **Pad Bank B** (manual #9, emulator-confirmed; ACVA3: Q-Link bank B) | yes |
| 0x25 | **Pad Bank C** (manual #9, emulator-confirmed; ACVA3: Q-Link bank C) | yes |
| 0x26 | **Pad Bank D** (manual #9, emulator-confirmed; ACVA3: Q-Link bank D) | yes |
| 0x27 | Full Level toggle (ACVA3-identical, invisible effect) | yes |
| 0x28 | 16 Levels toggle (ACVA3-identical); **killer** from main view (see 4.2) | yes |
| 0x29 | **Browse** (mode button, manual #26): File Explorer/Browser (ACVA3: main - XL-specific difference) | yes |
| 0x2A | **Sample Edit / Convert**: plain press opens Sample Edit Mode on the trim/edit tab, WITHOUT auto-switching to the Chop tab; Shift+0x2A (hold 0x31) opens the Convert or Assign Slices window (#28's Shift function). On the Live III 0x2A and 0x2B are both simply Sample Edit, just landing on the trim vs. the chop page `[ev]` | yes |
| 0x2B | **Chop** (mode button, manual #28): opens Sample Edit Mode and auto-switches to the Chop tab (0x2A stays on trim); Shift+0x2B (hold 0x31) opens the RECORDER - the same screen as 0x7D plain `[ev]` | yes |
| 0x2C | **Mute** (channel section, manual #65): mute the current track in the mixer | yes |
| 0x2D | Timing Correct (popup, transient) | yes |
| 0x2E | value key (silent, lamp-tracked; number-entry behavior in plugin edit); no effect on a focused numeric field (emulator-verified) | yes |
| 0x2F | value key (silent, lamp-tracked); no effect on a focused numeric field (emulator-verified) | yes |
| 0x30 | **Shift (second Shift button, hold-type)**: behaves exactly like 0x31 - it shifts while held (`on`), and after `off` the effect is gone; NOT sticky, no latch (emulator-verified). The XL has two Shift buttons (manual #6) `[ev]` | yes |
| 0x31 | **Shift** (ACVA3/AC50-identical); **killer** from main view (see 4.2) | yes |
| 0x32 | Save dialog | yes |
| 0x33 | Grid view | yes |
| 0x34 | **Main / Track View** (mode button, manual #22): plain press returns to the main/sequence view (from plugin edit it is swallowed like every navigation note); Shift+0x34 opens Track View - emulator-confirmed (#22's Shift function) `[ev]` | yes |
| 0x35 | **Tap Tempo** (4 taps at 1 s set ~60 BPM). The B0-35 lamp pulses continuously after the first play (tap LED state, survives transport stop). **Killer** from main view (see 4.2) | yes (pulsing) |
| 0x36 | Plus (+10 step in plugin edit; ACVA3-identical) | yes |
| 0x37 | Minus (ACVA3-identical) | yes |
| 0x38 | **Rec Arm** (channel section, manual #63): arm/disarm recording for the current track in the mixer | yes |
| 0x39 | **Track FX** (channel section, manual #64): Inserts window (Insert Effects screen) | yes |
| 0x3A | Track Mute view | yes |
| 0x3B | **Solo** (channel section, manual #66): solo the current track in the mixer; number-key-like behavior in plugin edit (ACVA3: qlink-project - XL-specific difference) | yes |
| 0x3C | **Pad Mute** (mode button, manual #32): Pad Mute Mode view (context-dependent) | yes |
| 0x3D | **Metronome** (transport section, manual #47): metronome toggle on playback | yes |
| 0x3E | no XL hardware counterpart: Q-Link mode key (ACVA3 qlink-pad-param; NO effect outside the Q-Link strip, emulator-confirmed) | yes |
| 0x3F | **USB Select** (I/O section, manual #76): cycles the active USB input channel (observed at 3-4) | yes |
| 0x40 | unidentified toggle (lamp value 03) | yes |
| 0x41 | sends a MIDI signal, no audio; candidate for #40 Audition (no audio if the selected track has no instrument; unconfirmed); silent as a mode note | no |
| 0x42 | silent in all tested contexts | no |
| 0x43 | Undo (from plugin edit) | yes |
| 0x44 | **< / Event |<** (transport section, manual #55): moves the playhead left by one fine sub-beat step (≈0.1 beat); clamps at 1.1.1 | no |
| 0x45 | **> / Event >|** (transport section, manual #55): moves the playhead right by one fine sub-beat step (1.1.1 -> 1.1.2) | no |
| 0x46 | **Locate** (manual #56): opens the Locate popup (emulator-confirmed); on ACVA3 this note killed the panel, on the XL it is only a popup | no |
| 0x47 | **<< / Start** (transport section, manual #57): steps the playhead one bar back per press, clamps at bar 1; with Locate held (`on 0 0x46`) it jumps to the sequence START - emulator-confirmed | no |
| 0x48 | **>> / End** (transport section, manual #57): steps the playhead one bar forward per press; with Locate held (`on 0 0x46`) it jumps to the sequence END - emulator-confirmed | no |
| 0x49 | Rec (record to clip / to arrangement; ACVA3-identical) | no |
| 0x4A | **Loop On / Punch In** (manual #44, emulator-confirmed): plain press toggles Loop on and off; Shift+0x4A (hold 0x31) toggles Punch In on and off (AC50-identical loop note) | yes |
| 0x4B | **Read/Write automation toggle** (manual #46): toggles Read <-> Write on every press, identical to 0x71 (ACVA3-identical) `[ev]` | yes |
| 0x4C | Cursor up | yes |
| 0x4D | Cursor/select "next" (down; parameter-next in plugin edit) | yes |
| 0x4E | Cursor left (parameter left in plugin edit) | yes |
| 0x4F | Cursor right (parameter right in plugin edit) | yes |
| 0x50 | Overdub (ACVA3-identical) | yes |
| 0x51 | **Stop** (lamp value 03 in the stopped state) | yes |
| 0x52 | **Play** (lamp 03 on play, 00 on stop); **killer** from main view in scan context (see 4.2) | yes |
| 0x53 | Play Start (ACVA3-identical) | yes |
| 0x54-0x5B | **Numeric Keypad digits 1-8** (manual #5): red pending digits in front of the selected field, Enter (0x76) commits (emulator-confirmed); keypad run in physical order with other controls interleaved: 1-8 here, 9 = 0x73, 0 = 0x75, Enter = 0x76; silent without a selected field | yes |
| 0x5C-0x6B | **Step buttons 1-16** (manual #38): plain ch0 note presses act as the step buttons, functions mode-dependent per the current Set mode (Set via 0x0A); the Last Step dialog on entering Last Step mode (Set + Step 5) is the "Show Last Step Mode Dialog" preference firing, not a dedicated note | SysEx |
| 0x6C | **Next / Nudge >** (step sequencer section, manual #42): editing bar 2 (bar step) | yes |
| 0x6D | **Prev / < Nudge** (step sequencer section, manual #41): editing bar 1 (bar step) | yes |
| 0x6E | silent in all tested contexts | no |
| 0x6F | Data dial push = OK / open the selected field (opens the parameter popup among others; ACVA3 dial); its "OK" works on popups - closes the tempo dialog with OK (emulator) - but has no effect on the Save window | no |
| 0x70 | Clip Matrix view | yes |
| 0x71 | **Read/Write automation toggle** (manual #46): identical to 0x4B - two notes for one button `[ev]` | yes |
| 0x72 | **Pad Perform** (#12): opens Pad Perform even from a focused numeric field (emulator-confirmed; no digit behavior); **killer** from main view (see 4.2) | yes |
| 0x73 | numeric keypad digit **9**: red pending digit in front of the selected field (Enter 0x76 commits, emulator-confirmed); ninth key of the keypad run; the dead zone 0x0E-0x1C is dead even in field context, so it is not the keypad `[ev]` | yes |
| 0x74 | Track Settings | yes |
| 0x75 | **Numeric Keypad 0** (data entry, manual #5): puts a red "0" in front of the selected field as a pending entry - Enter (0x76) commits it (emulator-confirmed); tenth key of the keypad run (after 0x54-0x5B = 1-8, 0x73 = 9) | yes |
| 0x76 | **OK / Enter - the keypad ENTER** (manual #5): commits pending red keypad digits (emulator-confirmed); opens the selected parameter; closes the tempo dialog with OK like 0x6F, but not the Save window (no standard OK button there - saving is a touchscreen action) - Enter on popups, not on full-screen windows | yes |
| 0x77 | silent in all tested contexts | no |
| 0x78 | silent in all tested contexts | no |
| 0x79 | silent in all tested contexts | no |
| 0x7A | Copy (ACVA3-identical; needs a selection, otherwise invisible) | yes |
| 0x7B | **Menu** | yes |
| 0x7C | silent in all tested contexts | no |
| 0x7D | **Recorder / Looper**: plain press opens the Recorder (audio recording UI); Shift+0x7D opens the Looper (sync, reverse, export-to-track, overdub - a touchscreen mode with no hardware button in the manual, reachable here through the panel) `[ev]` | yes |
| 0x7E | XYFX screen (context-dependent; silent from the main view) | yes |
| 0x7F | Pad Perform: Notes | no |

**Main is a panel note: 0x34** (manual #22): a plain press returns
to the main/sequence view (e.g. from the mixer). No note returns
from plugin edit to the main view: plugin edit is a modal screen
that swallows most navigation notes (transport and pad notes still
work there, and 0x34 is swallowed too). The XL does not track the
main view with a lamp: the main-view vs. mixer-view lamp diff
shows only the mixer lamp (B0 21 05) switching on, none switching
off. (The official guide's "Press Main on your MPC hardware"
refers to devices with a physical main key; on the ACVA3 table
Main is 0x29, which is Browse on the XL - Main on the XL is 0x34,
which is menu on the ACVA3.)

### 4.1a Manual cross-reference (MPC XL owner's manual, Hardware Controls)

The master table was built purely from emulator observation, so its
names were the observer's words, not Akai's. This section maps every
identified row to the official MPC XL manual (Hardware Controls
chapter, numbered top-panel items 1-80; v3.10-era manual). Status:
`manual` = observation matches the manual description; `likely` =
strong match, worth one confirming press; `open` = no manual
counterpart identified (the remaining open manual items are
listed in the 4.1b tally).

| Note | Master-table function | Manual item (official name) | Status |
| --- | --- | --- | --- |
| 0x00 | Q-Links/Learn key | #17 Q-Links / Learn (short = Q-Link Edit Mode, hold = Q-Links window, Shift+ = MIDI learn) | manual |
| 0x01 | no effect with a plugin track selected, and no effect with a later track selected (emulator) | no manual match; unidentified | open |
| 0x02 | selects the first available Output track as the current track | #59 Outputs (word-for-word; jump-to-first family behavior emulator-verified on its sibling 0x05) | manual |
| 0x03 | selects the first available Return track as the current track | #60 Returns (word-for-word; same jump-to-first family as 0x02/0x05) | manual |
| 0x04 | Q-Link strip preset "Notes" (mixer view included) | no manual counterpart (a Q-Link strip function, not a mixer category) | open |
| 0x05 | jumps to the first submix track (from main view; nothing visible in the mixer view) | #61 Submixes ("select the first available Submix track as the current track" - word-for-word, emulator-verified) | manual |
| 0x06 | steps to the next track (TRK+, from main view) | #62 TRK- / TRK+ ("move the current track selection to the previous or next track" - word-for-word, emulator-verified) | manual |
| 0x07 | steps one track back (TRK-, from main view) | #62 TRK- / TRK+ (word-for-word, emulator-verified) | manual |
| 0x08 | Favorite Plugin Presets screen | #24 Favorites (Shift+Sounds) | likely |
| 0x09 | Erase | #13 Erase / Clear TRK | manual |
| 0x0A | LED toggle, no screen change; with Set on, 0x60 opens the Last Step dialog, with Set off it does not (emulator-confirmed) | #39 Set / Follow (the lamp = Set-mode indicator) | manual |
| 0x0B | Note Repeat | #14 Note Repeat / Latch | manual |
| 0x0C | opens the selected track's editor: Kit Edit on a kit, Plugin Edit with a plugin track (emulator) | no manual counterpart identified yet (a track-editor open, context-dependent landing) | open |
| 0x0D | Sound Selector | #23 Sounds | likely |
| 0x1F | Next Seq / Song | #37 Next Seq / Song (plain = Next Seq, Shift+ = Song, both emulator-verified) | manual |
| 0x20 | Arrangement view | #33 Arrange / Edit | likely |
| 0x21 | Mixer view | #35 Mixer / Pad Mix | manual |
| 0x22 | Stem screen | #27 Stem / Flatten | manual |
| 0x23-0x26 | switch the pad bank (A-D), emulator-confirmed | #9 Pad Bank Buttons (press = Banks A-D, Shift = Banks E-H, hold = Pad Dimensions popup; hold/Shift variants untested) | manual |
| 0x27 | Full Level toggle | #10 Full Level / Set Level | manual |
| 0x28 | 16 Levels toggle | #11 16 Levels / To Keygroup | manual |
| 0x29 | File Explorer | #26 Browse / Pad Assign | likely |
| 0x2A | Sample Edit (trim tab) | #29 Sample Edit (plain, trim/edit tab, no auto-switch; Shift = #28's Convert or Assign Slices window, emulator-verified) | manual |
| 0x2B | Chop tab auto-open | #28 Chop (plain: Sample Edit with auto-switch to the Chop tab; Shift = Recorder, same screen as 0x7D plain, emulator-verified; ACVA3: track-mute) | manual |
| 0x2C | Mute track (in the mixer) | #65 Mute (channel section) | manual |
| 0x2D | Timing Correct (popup) | #48 TC On/Off / Config | manual |
| 0x2E, 0x2F | value keys (number-entry in plugin edit); no effect on a focused numeric field (emulator) | no manual match yet - neither keypad digits (#5) nor -/+ variants (#3) on the tested fields | open |
| 0x30 | shifts while held, like 0x31; no sticky effect after release | #6 Shift (second of the two Shift buttons, hold-type, functionally identical to 0x31, emulator-verified) | manual |
| 0x31 | Shift | #6 Shift | manual |
| 0x32 | Save dialog | #25 Save / Save As | manual |
| 0x33 | Grid view | #30 Grid Edit / List Edit | manual |
| 0x34 | Main | #22 Main / Track View (plain = Main, Shift = Track View, both emulator-verified) | manual |
| 0x35 | Tap Tempo | #43 Tap Tempo / Global | manual |
| 0x36, 0x37 | Plus / Minus | #3 -/+ | manual |
| 0x38 | Record arm track (in the mixer) | #63 Rec Arm (channel section) | manual |
| 0x39 | Insert Effects screen | #64 Track FX (channel section) | likely |
| 0x3A | Track Mute view | #31 Track Mute / MIDI CTRL | manual |
| 0x3B | Solo track (in the mixer) | #66 Solo (channel section) | manual |
| 0x3C | Pad Mute screen | #32 Pad Mute / XYFX | manual |
| 0x3D | Metronome on playback | #47 Metronome / Config | manual |
| 0x3E | Q-Link mode key | no XL hardware counterpart (ACVA3 qlink-pad-param; no effect outside the Q-Link strip, emulator-verified) | verified |
| 0x3F | USB Select 3-4 | #76 USB Select (I/O section) | manual |
| 0x43 | Undo (from plugin edit) | #7 Undo / Redo | manual |
| 0x44, 0x45 | symmetric fine playhead steps: 0x45 forward 1.1.1 -> 1.1.2, 0x44 back ≈0.1 beat (from bar 2), clamps at start | #55 < / > (Event |< / >|): audio pointer one step at a time - emulator-confirmed | manual |
| 0x46 | Locate popup | #56 Locate (emulator-confirmed: popup opens) | manual |
| 0x47, 0x48 | one bar per press: 0x48 advanced bar by bar on repeated presses, 0x47 clamps at bar 1; with 0x46 held, 0x47 jumps to start and 0x48 to the end (both emulator-confirmed) | #57 << / >> (Start / End): audio pointer one bar at a time, with Locate held start/end (both confirmed) | manual |
| 0x49 | Rec | #50 Rec / Recall | manual |
| 0x4A | Loop on/off toggle; Shift+0x4A = Punch In on/off toggle (emulator-confirmed) | #44 Loop On / Punch In (both sides verified) | manual |
| 0x4B | Read/Write toggle | #46 Read/Write / Clear (toggles every press, emulator-verified) | manual |
| 0x4C-0x4F | Cursors | #4 Cursors (center = Enter) | manual |
| 0x50 | Overdub | #51 Over Dub | manual |
| 0x51 | Stop | #52 Stop / Return | manual |
| 0x52 | Play | #53 Play | manual |
| 0x53 | Play Start | #54 Play Start / Click | manual |
| 0x54-0x5B | red pending digits 1-8 in front of the selected field, Enter (0x76) commits (emulator-confirmed); silent without a selected field | #5 Numeric Keypad digits 1-8 (the keypad run 1-8/9/0/Enter; not Q-Link touch) | manual |
| 0x5C-0x6B | presses act as the step buttons, functions mode-dependent per the current Set mode (Set via 0x0A); the Last Step dialog on entering Last Step mode (Set + Step 5) is the "Show Last Step Mode Dialog" preference firing, not a dedicated note | #38 Step Buttons (function per the current Set-mode, see the manual's 16-mode list) | manual |
| 0x6C, 0x6D | Editing Bar 2 / 1 | #42 Next / Nudge >, #41 Prev / < Nudge | likely |
| 0x6F | Data dial push = OK / open; OK-closes the tempo dialog, none on the Save window (emulator) | #2 Data Dial (push) | likely |
| 0x70 | Clip Matrix view | #34 Matrix / Config | manual |
| 0x71 | Read/Write toggle | #46 Read/Write / Clear (identical to 0x4B, two notes for one button, emulator-verified) | manual |
| 0x72, 0x73 | 0x72 opens Pad Perform (even from a focused field); 0x73 types a red 9 in field context | #12 Notes / Pad CTRL = 0x72; 0x73 = keypad digit 9 (#5) | likely |
| 0x74 | Track Settings | #36 Shift+Track Edit = Track Settings window | manual |
| 0x75 | puts a red "0" in front of the selected field as a pending entry, Enter (0x76) commits (emulator-confirmed) | #5 Numeric Keypad digit 0 (tenth key of the keypad run) | manual |
| 0x76 | OK / select current parameter; OK-closes the tempo dialog, none on the Save window (emulator); commits pending red keypad digits (emulator-confirmed) | #5 keypad Enter ("Press the keypad's ENTER to enter it" - run position right after 0) | manual |
| 0x7A | Copy | #15 Copy / Delete | manual |
| 0x7B | Menu | #21 Menu / Prefs | manual |
| 0x7D | Recorder; Shift = Looper | no manual hardware button (plain = Recorder; Shift = the Looper, sync/reverse/export-to-track/overdub, emulator-verified) | manual |
| 0x7E | XYFX screen | #32 Shift+Pad Mute = XYFX | manual |
| 0x7F | Pad Perform: Notes | #12 Notes / Pad CTRL | likely |

### 4.1b Manual coverage audit (top panel items 1-80)

Where every numbered hardware control of the XL manual lives on
the panel map:

| # | Manual control | Panel map | Status |
| --- | --- | --- | --- |
| 1 | Touchscreen | touch input, no note | n/a |
| 2 | Data Dial | turn mechanism (`turn`); push = 0x6F | likely |
| 3 | -/+ | 0x36/0x37 | note |
| 4 | Cursors | 0x4C-0x4F (0x4E/0x4F left/right) | note |
| 5 | Numeric Keypad | 1-8 = 0x54-0x5B, 9 = 0x73, 0 = 0x75, Enter = 0x76 (red pending digits, 0x76 commits - emulator-confirmed; keypad run in physical order, other controls interleaved) | note |
| 6 | Shift (x2) | 0x30 + 0x31, both hold-type | note |
| 7 | Undo / Redo | 0x43 (Undo; Redo = Shift+0x43 expected, untested) | note |
| 8 | Pads | pad channels (`pad <n> <vel>`), velocity/pressure | mechanism |
| 9 | Pad Bank A-D | 0x23-0x26 (emulator-confirmed) | note |
| 10 | Full Level / Set Level | 0x27 | note |
| 11 | 16 Levels / To Keygroup | 0x28 | note |
| 12 | Notes / Pad CTRL | 0x72 (Pad Perform verified; Shift side untested) | note |
| 13 | Erase / Clear TRK | 0x09 | note |
| 14 | Note Repeat / Latch | 0x0B | note |
| 15 | Copy / Delete | 0x7A | note |
| 16 | Q-Link Knobs | Q-Link turn/CC mechanism | mechanism |
| 17 | Q-Links / Learn | 0x00 (learn combo verified end-to-end) | note |
| 18 | Touch Strip | own MIDI path, Lua touchStrip API (section 8) | mechanism |
| 19 | Touch FX / Config | no note found (lamp-only toggles probed, no screen change); likely on the touch strip's own path (section 8) | open |
| 20 | Touch Strip / Config | no note found (probed); likely on the touch strip's own path | open |
| 21 | Menu / Prefs | 0x7B | note |
| 22 | Main / Track View | 0x34, Shift+0x34 (both emulator-verified) | note |
| 23 | Sounds | 0x0D | note |
| 24 | Favorites | 0x08 | note |
| 25 | Save / Save As | 0x32 | note |
| 26 | Browse / Pad Assign | 0x29 | note |
| 27 | Stem / Flatten | 0x22 | note |
| 28 | Chop / Convert | 0x2B plain, Shift+0x2A | note |
| 29 | Sample Edit / Sampler | 0x2A plain; Recorder/Sampler family: 0x7D + Shift+0x2B | note |
| 30 | Grid Edit / List Edit | 0x33 | note |
| 31 | Track Mute / MIDI CTRL | 0x3A | note |
| 32 | Pad Mute / XYFX | 0x3C | note |
| 33 | Arrange / Edit | 0x20 | likely |
| 34 | Matrix / Config | 0x70 | note |
| 35 | Mixer / Pad Mix | 0x21 | note |
| 36 | Track Edit / Settings | 0x74 = Shift side (Track Settings); plain side possibly 0x0C's editor open | partial |
| 37 | Next Seq / Song | 0x1F, Shift+0x1F (both emulator-verified) | note |
| 38 | Step Buttons | 0x5C-0x6B, presses act as the step buttons, functions mode-dependent per the current Set mode (Set via 0x0A); the Last Step dialog on entering Last Step mode (Set + Step 5) is the "Show Last Step Mode Dialog" preference firing, not a dedicated note | note |
| 39 | Set / Follow | 0x0A (LED toggle, no screen change; with Set on 0x60/Step 5 opens the Last Step dialog, with Set off it does not - emulator-confirmed) | note |
| 40 | Audition / Lock | 0x41 candidate (sends a MIDI signal with no audio - consistent with audition if the selected track has no instrument; test with a kit track pending) | candidate |
| 41 | Prev / < Nudge | 0x6C | note |
| 42 | Next / Nudge > | 0x6D | note |
| 43 | Tap Tempo / Global | 0x35 | note |
| 44 | Loop On / Punch In | 0x4A (plain = Loop on/off, Shift+0x4A = Punch In on/off - emulator-confirmed) | note |
| 45 | Arrange / Clip | no note found (lamp-only toggles 0x1E/0x40 probed: no screen change; 0x0A is #39 Set/Follow) | open |
| 46 | Read/Write / Clear | 0x4B = 0x71 (both emulator-verified) | note |
| 47 | Metronome / Config | 0x3D | note |
| 48 | TC On/Off / Config | 0x2D | note |
| 49 | Quantize / All TRKS | no note found (0x54-0x5B are the numeric keypad digits 1-8, not Quantize) | open |
| 50 | Rec / Recall | 0x49 | note |
| 51 | Over Dub | 0x50 | note |
| 52 | Stop / Return | 0x51 | note |
| 53 | Play | 0x52 | note |
| 54 | Play Start / Click | 0x53 | note |
| 55 | < / > (Event |< / >|) | 0x44/0x45; Locate held = previous/next event (per manual, untested) | note |
| 56 | Locate | 0x46 (popup + hold semantics verified) | note |
| 57 | << / >> (Start / End) | 0x47/0x48; Locate held = start/end (emulator-verified) | note |
| 58 | Tracks | no note identified (0x01 tested with a later track selected: no effect) | open |
| 59 | Outputs | 0x02 | note |
| 60 | Returns | 0x03 | note |
| 61 | Submixes | 0x05 (emulator-verified) | note |
| 62 | TRK- / TRK+ | 0x07 / 0x06 (emulator-verified) | note |
| 63 | Rec Arm | 0x38 | note |
| 64 | Track FX | 0x39 | likely |
| 65 | Mute | 0x2C | note |
| 66 | Solo | 0x3B | note |
| 67 | Channel Control | analog knob | n/a |
| 68 | Channel Level Meter | analog | n/a |
| 69 | Gain 1/2 | analog | n/a |
| 70 | Rear/Front | analog switch | n/a |
| 71 | Phantom Power | analog switch | n/a |
| 72 | 3/4 Rec Gain | analog | n/a |
| 73 | Inputs Level Meters | analog | n/a |
| 74 | Dir/Main | analog | n/a |
| 75 | Stereo/Mono | analog switch | n/a |
| 76 | USB Select | 0x3F | note |
| 77 | USB Level Meters | analog | n/a |
| 78 | Main Volume | analog | n/a |
| 79 | Pre / Post | analog | n/a |
| 80 | Level Meters | analog | n/a |

Tally: 53 items confirmed through ch0 notes (three of them dual
mappings), 3 likely (2, 33, 64), 1 candidate (40 -> 0x41),
1 partial (36), 3 through other mechanisms (pads, Q-Link
turn/CC, touch strip), 14 analog or touch hardware with no note
representation, 5 open (19, 20, 45, 49, 58 - all probed,
none found; 19/20 likely ride the touch strip's own path). Those
five open items plus the three likely items and the one
candidate are the only residue between the manual and the note
map.

### 4.2 Killer notes (ch0)

Notes that killed the MPC process in the emulator (recovery =
`systemctl restart acvs.service` in the guest; the scan script does
this automatically):

| Note | Status |
| --- | --- |
| 0x1D | kills in every tested context (2x reproduced); unidentified, suspected power/standby; no lamp |
| 0x35 | kills in every tested context (= tap tempo; presumably tempo/overlay handling) |
| 0x28, 0x31, 0x52, 0x72 | context-dependent: harmless from plugin edit, lethal from main view; they are 16 Levels / Shift / Play / Pad Perform |

Interpretation: the context-dependent "kills" are timing/state
artifacts of the panel session, not destructive notes. 0x1D remains
the only truly unidentified one. Avoid killer tests on the real
device; the known worst case is an app reboot (no brick risk
observed, but 0x1D on a real Live III is untested).

### 4.3 Working subsets worth knowing

- **Mixer remote control (all via ch0):** 0x21 opens the mixer,
  0x02/0x03 switch the mixer categories (output/return), 0x05
  jumps to the first submix track, 0x06/0x07 step the track
  selection next/previous (all three from main view, no visible
  effect inside the mixer view),
  0x4C-0x4F navigate, 0x2C/0x38/0x3B mute/arm/solo the track,
  0x74 opens track settings, 0x34 returns to main, 0x0C opens
  the selected track's editor.
- **Parameter navigation in plugin edit:** 0x4D next parameter,
  0x4E/0x4F left/right, 0x6F opens the selected parameter's popup,
  0x36/0x37 step values. With the cursor keys + dial push, the path
  to the parameter popup is fully panel-drivable.
- **Learn combo (XL):** hold 0x31 (Shift), press 0x00, navigate to
  the parameter, move it, Shift+0x00 again to lock. Proven end-to-end
  in the emulator `[ev]`.
- **There is no dedicated learn note.** A probe of all 128 notes in
  the plugin-edit context (with a Q-Link turn before every shot
  to keep the parameter popup state fresh) found no note that
  triggers MIDI learn directly `[ev]`. The XL reaches learn
  only through the Q-Links/Learn key combo (0x31+0x00).
- **Playhead / transport (all via ch0, emulator-verified):** 0x44/0x45
  fine sub-beat steps (0x45: 1.1.1 -> 1.1.2; 0x44: ≈0.1 beat back),
  0x46 opens the Locate popup, 0x47/0x48 one bar per press (0x48
  advanced bar by bar on repeat, 0x47 clamps at bar 1); with 0x46
  held, 0x47 jumps to the sequence start and 0x48 to the end.

### 4.4 Lamp inventory (B0 histogram)

From a full-session log histogram (boot initialization plus
interaction phases), the notes WITH a CC lamp:

0x00-0x0C, 0x1E, 0x1F, 0x20-0x40, 0x43, 0x4A, 0x4B, 0x4C-0x5B,
0x6C, 0x6D, 0x70-0x76, 0x7A, 0x7B, 0x7D, 0x7E.

Notes WITHOUT a lamp (momentary keys or unassigned):

0x0D-0x1D, 0x41-0x49, 0x5C-0x6B (step buttons: SysEx), 0x6E, 0x6F,
0x77-0x79, 0x7C, 0x7F.

Value semantics (hypothesis, backed by observed transitions): 04/01
= on (color variants), 05 = mode/view active (B0 21 05 with the
mixer open, B0 7B 05 with the menu open, B0 28 05 after 16 Levels),
03 = playback/armed state (B0 51 03 stopped, B0 52 03 playing),
07/0B = further colors, 00 = off. "Silent" notes with a lamp are
real toggles (0x0A, 0x0B, 0x27, 0x2E, 0x2F, 0x3E, 0x40, 0x4A,
0x7A); the lamp histogram separates them cleanly from genuinely
dead notes. The tap lamp (B0 35) pulses continuously (~0.2-0.5 s
jitter) after the first play and survives transport stop; the undo
lamp (B0 43) blinks softly at idle. Play/stop lamps mirror each
other on the transport state `[ev]`.

## 5. Shim reference tables and family cross-reference

The mpcsurface shim contains named button tables for ACVA3 (MPC
One G2), AC50 (MPC Sample) and the Force devices; the XL and Live
III have no named table and are driven with raw notes `[qs]`. These
tables are the best available cross-reference for family-wide
behavior:

### 5.1 ACVA3 (MPC One G2)

| Button | Note | Button | Note |
| --- | --- | --- | --- |
| play | 0x52 | stop | 0x51 |
| rec | 0x49 | overdub | 0x50 |
| play-start | 0x53 | locate | 0x46 |
| menu | 0x34 | main | 0x29 |
| shift | 0x31 | undo | 0x7B |
| copy | 0x7A | erase | 0x09 |
| note-repeat | 0x0B | full-level | 0x27 |
| 16-level | 0x28 | tc | 0x43 |
| automation | 0x4B | plus | 0x36 |
| minus | 0x37 | bank A-D | 0x23-0x26 |
| sample-edit | 0x02 | pad-mixer | 0x03 |
| program-edit | 0x06 | song | 0x08 |
| arrange | 0x0C | next-seq | 0x2A |
| track-mute | 0x2B | pad-color | 0x70 |
| track-mixer | 0x74 | grid | 0x7D |
| xyfx | 0x7E | pad-perform | 0x7F |
| qlink-project | 0x3B | qlink-track | 0x3C |
| qlink-pad-scene | 0x3D | qlink-pad-param | 0x3E |
| qlink-screen | 0x3F | dial | 0x6F |

ACVA3 panel-killer: raw note 0x58 on ch0 stops the panel until a
service restart (device-specific; on the XL 0x58 is silent)
`[qs]`.

### 5.2 AC50 (MPC Sample)

tap-tempo 0x35, loop 0x4A, mute 0x2B, chop 0x4B,
screen-1/2/3 0x0C/0x0D/0x0E, sample-select 0x24, sample-rec 0x49
`[qs]`.

### 5.3 XL (ACVC) vs ACVA3: shared vs moved

- **Identical (strong family core):** 0x51 stop, 0x52 play, 0x49 rec,
  0x50 overdub, 0x53 play-start, 0x46 locate, 0x4B automation,
  0x36 plus, 0x37 minus, 0x09 erase, 0x27 full-level, 0x28 16-level,
  0x0B note-repeat, 0x31 shift, 0x23-0x26 bank A-D, 0x6F dial push,
  0x7A copy, 0x7E xyfx, 0x7F pad-perform, 0x2B (track-mute on ACVA3,
  Chop 2 on the XL).
- **Moved/renumbered on the XL:** TC 0x2D (ACVA3 0x43), Undo 0x43
  (ACVA3 0x7B), Menu 0x7B (ACVA3 0x34), Grid 0x33 (ACVA3 0x7D),
  Mixer 0x21 (ACVA3 track-mixer 0x74, which is Track Settings on the
  XL), File Explorer 0x29 (ACVA3 main 0x29), Next Seq 0x1F (ACVA3
  0x2A, which is Stem Chop on the XL), Song rides Shift+0x1F on the
  XL (ACVA3 0x08, which is Favorites on the XL), qlink modes
  0x3B-0x3F (on the XL 0x3B/0x3C are solo/value behavior).
- **Practical consequence:** a note number is never portable between
  devices on trust; always scan the target product's own panel. The
  family core is a good prior for what to expect.

## 6. Field test on a real MPC Live III (ACVG, OS 3.10.1, stock)

Test setup: an E16 (e16-launcher) sends the XL numbers as note-on/
note-off on ch0 (0x90/velocity 0) via a Lua script (the canary,
section 8.4), directly over USB to the Live III.

Results:

1. **USB link proven:** all notes arrive (the E16's OLED receive
   counter moves, the MPC script heartbeat continues, pads on the
   MPC react) `[dv]`.
2. **Gate closed:** all notes land in the track/pad layer ("every
   key is a pad press"). The default track has MIDI input
   "All Ports"; notes play the current program. The panel handler
   does not evaluate external MIDI-in `[dv]`. Per-port input
   categories in MIDI/Sync are Global / Control & Track / Sync;
   whether disabling Track (leaving Control) changes anything was
   planned but not tested - the route itself is not the panel path
   either way.
3. **Channel counting:** 0x90 = status byte with channel 0
   (zero-based) = "channel 1" in one-based displays. The channel
   was correct; the MIDI counting trap (zero-based status bytes
   vs. one-based UI display) is documented here because it mimics
   a routing bug.
4. **The learn combo is XL-only:** the manual passage about the
   Shift+Q-Links/Learn key describes the XL section. On the Live
   III the Q-Link key cycles the column assignment of the 4 Q-Links
   (short press = forward, Shift+press = backward) `[dv]`.

Consequences:

- Panel-button remote control through external notes is a dead end on
  a stock device; the ACVG emulator scan as a fallback is moot (the
  route is missing, not the numbers).
- The usable stock path is CC learn (section 7), complemented by the
  MPC-side script service (OXIE16) for parameter rides; the E16
  mixer's Q-Link page already drives the Q-Links natively because it
  is mapped to Q-Links on the MPC anyway `[dv]`.

## 7. Learn routes on the Live III (stock, no hacks)

All routes build on the Q-Link macro layer of MPC OS 3.4.1+
("Q-Link Edit - Macros"): user-configurable Q-Link modes Track,
Project 1, Project 2, Track FX Rack (plus the default Screen mode),
multiple parameters per Q-Link, per-parameter input/output range,
toggle behavior and momentary options. The XL has a hardware key
for this layer; on the Live III the same engine runs, reached via
touchscreen. Macro moves run through the automation engine, so
remote-controlled macro turns are recordable as automation.

### 7.1 Q-Link Edit Mode

Hold the Q-Link button (or use the menu) > "Q-Link Edit" bottom
left. Project 1/Project 2 are two customizable 16-slot macro pages
(empty by default) stored with the project.

Mode binding (user guide v3.10.1, pp. 345-347): the Mode field binds
the whole Q-Link control. **Screen mode is fixed**: the Q-Links
follow the parameters of the currently selected mode and the macro
Learn button is not usable there. Self-assignable (learnable) modes
are only **Project 1-2, Track, Pad Scene, Pad Parameter and Track
FX Rack**. Volume, Pan, Send 1-4, MIDI and Step Sequencer are
fixed modes as well; Last Step, Clip Launch, Q-Link Pad Grid,
Visuals and Edit Actions leave the Q-Links inactive `[dv]` (device
field knowledge). Consequence: any Q-Link slot learn requires
switching the Q-Link mode to a user-assignable mode first, exactly
the recurring mode switch the E16 Q page (which reads the
context-dependent Screen mode slots) must avoid.

### 7.2 Learn flow (pull-down menu, page 2)

In any TUI mode: open the pull-down > page 2 > tap Current Control
Field (e.g. Q-Link 1) > **Learn** button > the Q-Link bank LED
blinks > navigate to the mode with the target parameter > move the
parameter > "Learned [parameter] to [macro control]" > tap Learn
again = lock. Also available on that page: Add (multi-learn),
Toggle (learn min/max as a toggle, e.g. multi-track mute), Range
(learn movement sets the range), Trigger (always sends the max value,
e.g. scene triggers), Momentary (release > previous or minimum, with
Go to Minimum / Go to Previous).

Live III specifics `[dv]`: the pull-down page-2 Learn IS the
yellow Q-Link Edit Learn button; the Shift+Q-Link shortcut known
from the XL does not exist on the Live III. Mode binding (7.1)
applies to this path as well: with the Q-Links in Screen mode this
Learn is unusable; the Q-Link mode must be switched to a
user-assignable mode (Project 1/2 etc.) first. Unverified: whether
the pull-down Current Control list can also select the Crossfader
(touch strip) as the learn target, which would make the crossfader
route reachable from the pull-down without entering Q-Link Edit.

### 7.3 Port toggles (common pitfall)

MIDI learn binds ONLY when Menu > Preferences > MIDI/Sync >
Input Ports has the toggles enabled for the controller's port
(Global / Control & Track / Sync). **New ports are OFF by default.**
Symptom of a missing Control checkmark: the message "Learned (CC)
to Macro" instead of a parameter binding (the CC then lands as a
macro source) `[xv]`.

### 7.4 Layer A: project MIDI learn

Menu > MIDI Learn (MPC3 standalone): maps CC directly to project
parameters (mixer parameters of all tracks/returns/submixes/main,
pad parameters, track parameters, insert FX parameters), persistent
in the project, no SSH. Also requires the Control toggle on the
port. Directly mapped CCs have NO Q-Link slot readback (TargetName
is slot-based); for the blind-operable E16 display with labels and
values, the Project 1 macro route stays the first choice; Layer A
is a supplement (parameters outside the 16 slots, a second
assignment level). Transport is not mappable (MMC only). Learn
sources are captured from real controller movements, so the E16's
CC knobs work as learn sources directly `[xv]` `[dv]`.

Two learn-flow facts that matter for screen logistics (user guide
p. 358-359 vs. p. 338):

- Layer A learn is fully menu-driven inside its own MIDI Learn
  screen (Menu > MIDI Learn): tap Learn, tap +, move the control
  (Type/Ch/Data are captured), then pick Source and Target from
  drop-down menus. It never requires navigating to the parameter's
  own screen, and saved assignments act from any screen, including
  with the Q-Link mode screen open: they address the parameter via
  the assignment list (track/pad/insert), not via screen focus.
  One-time setup per parameter, no recurring screen switches.
- The macro learn flow (Q-Link Edit, p. 338 step 5) is the one with
  screen hopping: "navigate to the mode that displays the parameter
  ... and then adjust that parameter", then return to Q-Link Edit
  to lock the assignment (step 6). If screen switches during
  learning are the concern, the macro route (incl. crossfader
  scenes) is the inconvenient one, not Layer A.

Refinement (mode binding): the screen-hopping verdict above is
about navigation, but the harder constraint is 7.1 - the Q-Link
Learn button only exists in the user-assignable modes. What it does
NOT block: Layer A MIDI Learn and the Crossfader tab each have
their own Learn button, independent of the Q-Link mode field
(p. 337: one Mode field per control). Crossfader scenes can be
learned while the Q-Links stay in Screen mode; whether the Layer A
Learn button also works while a Q-Link mode is set is not yet field
tested.


### 7.5 E16-side test procedure

1. MIDI/Sync > Input Ports: enable Control on the E16 port (Track
   off = no more pad triggering, checked in the same test).
2. Pull-down page 2 > Current Control Q-Link 1 > Learn (bank LED
   blinks) > move a mixer parameter > "Learned ..." > lock Learn.
3. Turn the E16 knob: does the parameter follow? If yes, the stock
   path E16 > MPC macros is open; learn the remaining CCs the same
   way. Fallback if learn does not accept external CCs: the OXIE16
   service path (already running for the mixer).

### 7.6 Crossfader scenes: a macro layer outside the Q-Link slots

MPC OS 3.10.1 (Live III/XL) exposes six macro control types in Q-Link
Edit: Q-Links, XY Pad, MPCe Pads, Pad Grid, Envelope Follower / LFO,
and **Crossfader** `[xv]` (official user guide v3.10.1, pp. 337-354).

- The touch strip acts as a virtual crossfader: center of the strip =
  center position, down = A side, up = B side. A crossfader profile
  (linear/exponential/logarithmic) is set in the preferences.
- There are **16 crossfader scenes** (Control field in the Crossfader
  tab). Each scene can hold one or more parameters, learned with the
  shared macro learn options (Add, Range, Toggle, Trigger, flip).
  Learnable: any project parameter (track, pad, keygroup, insert,
  return, submix, main output). Learning requires playback stopped.
- **Key property:** crossfader assignments live on the crossfader
  control, not on Q-Link slots, and learning them does not switch or
  touch the Q-Link mode. A second macro layer built on crossfader
  scenes therefore cannot break the Q-Link page.
- **No external MIDI route is documented:** Layer A MIDI learn has no
  crossfader target (its targets are mixer/pad/track/insert
  parameters only), no fixed CC for the crossfader is published
  anywhere, and the touch strip outputs MIDI only in its separate
  MIDI Control mode. Remote control of scene positions needs a
  script route (see below) or XMM inspection via SSH.
- The Layer A learn dialog (user guide p. 358) also documents its
  full type list: Toggle/Momentary/Fixed Button, Note, Abs CC,
  Rel CC Offset, Rel CC 2's Complement, plus Ch/Data/Flip fields -
  external E16 turns can be captured directly as sources.

Field status and route decision `[dv]`:

- The Crossfader IS selectable in the pull-down Current Control
  list on the Live III. Crossfader learn is therefore reachable
  from any mode via pull-down page 2, without the Q-Link Edit
  screen, without a Q-Link mode switch and without the main menu.
- Layer A is rejected as a route for workflow reasons: every
  assignment requires the jump into the main menu (Menu > MIDI
  Learn), which is unacceptable for recurring use. Not a
  technical finding - the Layer A learn button itself remains
  untested.
- Route decision: FINAL - Q-Link modes with mode
  switching, NOT the crossfader. After the field finding that the
  crossfader is ONE control with 16 selectable scenes (not 16
  parallel faders), the crossfader route was shelved: "dann doch
  mit dem Pull-down MIDI Learn und Mode-Wechsel, geht wohl nicht
  anders". Target architecture: learnable Q-Link modes Project 1 +
  Project 2 as two global 16-slot pages, plus the Track mode as a
  per-track page (optionally Pad Scene, Pad Parameter, Track FX
  Rack later - all six learnable modes per pp. 345-347). The
  crossfader findings above stay as reference; the API probe of
  `Move` is no longer the next step.
- Mode switching: pure Lua CANNOT switch or even read the Q-Link
  mode (Sidekick, device-verified on 3.10.1: the API has no such
  state, the virtual Q-Link button press does nothing). Proven
  route on the same platform: panel note injection via the SSH
  LD_PRELOAD add-in (Sidekick pipeline, switches all 15 modes; Q-
  Link button note + mode tile tap or XL mode button notes from
  the QEngine map). Pragmatic alternative: mode switch by hand on
  the touchscreen (hold Q-Link > tap mode icon) whenever a page
  is set up; switching only matters when the active page changes.
  engineMode.RequestModeChange is a VIEW switcher (screens), not a
  Q-Link mode switcher.

Script route confirmed by API dump (mpc-lua-api-dump.txt, OS 3.10.1,
server copy in the knowledge folder):

- `mpc.force.crossfader` table with `Help` and `Move` (dump lines
  11984-11986) - Force-style crossfader control.
- `mpc.controlSurface.touchStrip` table with `Help`, `Hold`,
  `Move`, `Release` (dump lines 11863-11866) - the hardware touch
  strip as a control surface element; with the strip in Crossfader
  mode, `Move` should set the crossfader position.
- No scene-switch function anywhere in the dump (no "scene" match,
  no scene list, no scene selector): the 16 scenes are selectable
  on the UI only; a script can drive the position of the ACTIVE
  scene. No XY pad API either.
- `Move` signatures are unknown (dump lists functions as "not
  called"). Next step: probe on the device - call `Help()` on both
  tables and print the result to the journal, then try `Move`
  argument conventions (0..1 float, 0..127 int, delta) and watch
  the crossfader position on screen. Strip must be in Crossfader
  mode for the touchStrip path; the playback-stopped restriction
  applies to LEARNING only, performance moves should work during
  playback (to verify).

External multi-strip controllers do not add a route (checked for
the APC64): its 8 touch strips are deeply integrated
with Ableton Live (Device/Volume/Pan/Send/Channel Strip), but the
MPC Live III/XL guide v3.10.1 contains no APC entry at all and the
community reports standard MIDI (CC/note) behavior only. On the
MPC such strips act as parallel CC sources - the same position the
E16's 16 encoders already hold. Parallel per-CC assignments still
require Layer A or Q-Link Project slots; the crossfader stays one
control with 16 scenes regardless of the controller.

### 7.7 QEMU route: the mode note map and the Sidekick side channel

Goal: prove that a Lua script can switch the Q-Link mode at all. The
Lua API cannot (no mode property anywhere in the 12687-line API
dump), so the question moves to the panel layer. Two
avenues, both on the ACVG QEMU instance (mpc-live3 firmware
20261106132031, SSH `ssh -p 2226 root@localhost`, panel fifo
`/run/mpcsurface.fifo`, channel 0 = MIDI channel 1):

**The mode note map.** Holding Q-Link and tapping the mode overlay
tiles sends NOTE presses through the fifo. Pressing each tile with
the overlay open (then Enter to dismiss) and reading the overlay
title back:

```text
0x3b  Project tile  CYCLES: 1st press Project 1, 2nd press Project 2
0x3c  Track         lands directly from any state
0x3d  Pad Scene     lands directly
0x3e  Pad Parameter lands directly
0x3f  Screen        lands directly
0x40..0x42  no visible mode change
0x43, 0x44  no mode change, but both MOVE THE PLAYHEAD (side find,
            direction not yet differentiated; candidate transport
            buttons for a later E16 transport row)
```

Deterministic sequences anchored on the non-cycling Track note:
Project 1 = [3c, 3b], Project 2 = [3c, 3b, 3b], Track = [3c],
Screen = [3f] (300 ms presses, 300 ms gaps; holds under 200 ms count
as Q-Link taps).

*(History: v1.5.0 to v2.1.0 worked like this. Since then the library asks the MPC itself, and the add-in and the daemon are no longer in this
repository.)*

**The Sidekick side channel.** Instead of injecting panel MIDI from
our own script (the firmware listens on the fifo, but our MPC-side
script has no file write access and no injector), the command rides
on jhirn's mpc-sidekick add-in (MIT): its add-in runs INSIDE the MPC
app with panel access, and its bridge.c exposes a Lua-loadable
append function. Our `tools/live-library` is a fork of that
bridge, narrowed to appending one command line to
`/dev/shm/mpc-sidekick/panel-cmd` (format `<seq> qlink mode <n>`,
newest last, the add-in remembers the highest seq served, max 32
lines kept). Mode numbers are the add-in's overlay tiles:
4 Project 1, 5 Track, 12 Project 2 (tile row 2, x=924, y=1332),
15 Screen. The add-in translates the command into its own panel
injection; `tools/oxie16-mode-daemon.sh` is the QEMU stand-in that
speaks the same file and presses the fifo notes above, so the
command format was validated in the emulator before the device.

Readback perspective: the add-in also writes `/dev/shm/mpc-sidekick/
panel.json` (1 s, mode and bank included), a candidate for a
v1.5.1 mismatch indicator on the E16 (the E16 page could show when
the MPC mode disagrees). 0x44 is a fine sub-beat stepper (see the
master table); 0x43's step vs. bar unit is still
open for a transport use.

## 8. E16 launcher scripting (source and field findings)

Findings from the launcher source (e16-sdk-examples) and two field
failures that each produced an empty error screen. Applies to
launcher build V119 (stock, on the device).

### 8.1 Load requirements

- **`page.onInit` is a load requirement.** The launcher calls
  `page.onInit` unprotected after the top level; if the function is
  missing this is a load failure and the error screen appears - with
  an EMPTY message, because the absent path does not set
  `g_last_error` (error screen: 21 columns x 6 lines, `screen.c`
  ERR_COLS/ERR_LINES). All stock scenes and demos define onInit;
  scripts without onInit do not load `[qs]` `[dv]`.
- **Real line endings are mandatory.** Literal triples `\` `r` `\` `n`
  in the file content turn the whole file into one comment line: the
  scene parser finds no `--@assign` lines, lua_load compiles an
  empty script, and the failure is invisible on the device. Never
  verify line breaks with `od -c` (a real CR and a literal escape
  are indistinguishable in the column view); use `wc -l` > 0 plus
  `tr -cd` counts plus a backslash count (scripts contain no
  backslashes) `[dv]`.

### 8.2 Scene script API essentials

- **@assign parser:** lines `--@assign id=<n> ...` with id 1-64;
  further keys per schema (among others `p=true` for push, `l`/`h`
  for value ranges, `g` for groups, `manual=true`); unknown keys are
  ignored. `@scene` is optional (absence = one page, title "P1").
- **Push wiring:** on pad pages the push of encoder e fires
  controller ID `16 + e` (knob 1 = id 17, top-down); only assigned
  IDs fire. Turns go through `controller.onEncoderTurn`.
- **`midi.sendMidi(out, ch, status, d1, d2)`:** arg2 (channel) is
  IGNORED; the channel lives in the status byte (note-on ch k =
  0x90+k, release = 0x90+k with velocity 0; exactly the panel
  protocol form used by the shim). arg1 out: 0 = all MIDI ports
  (USB route to the MPC), otherwise a port index. The status is
  validated against 0x80-0xFF `[qs]`. `midi.sendCC(out, ch, cc,
  val)` with ch 0-15. `midi.listen()` without an argument =
  receive everything; `midi.onMessage(port, status, d1, d2)` as the
  callback (port 1 = USB; d2 = 0 for 2-byte messages).
- **Draw/ring:** `draw.*` clamps to ±4096, a NaN raises an error;
  the ring API (`ring.set/fill/clear/release/show`) behind a
  HAS_RING guard `launcher ~= nil and launcher.has("ring")`,
  pcall-wrapped. On V119 `page.setTitle` raises on titles over 15
  characters (local tree patches clip at 24 and allow 16 pages
  respectively, but are NOT on the device) `[qs]` `[dv]`.
- **Verification gotcha:** `grep -ow` counts keywords like `for`/
  `then` inside comments too; block-balance counts must be read
  with that in mind.

### 8.3 Deploy without signing

Copy scene scripts to /scripts in disk mode, EJECT PROPERLY (an
improper unmount = "read error" = also an error screen), leave disk
mode (rescans /scripts), start the script from the launcher menu.
Signing (build_sign.sh) is only needed for MPC-side scripts.
Starting another scene unloads the previous one (launcher menu
selection switches scripts).

### 8.4 The canary tool (script/e16canary.lua)

Test tool for the gating question on the real device:

- **7 pushes** (knobs 1-7, controller IDs 17-23) send panel notes on
  ch0: MIX 0x21, TAP 0x35, SHF 0x31 (holdable), QLN 0x00, PLY 0x52,
  STP 0x51, MEN 0x7B. Press = 0x90/velocity 127, release = velocity 0.
- **7 turns** (knobs 1-7, manual, range 0-127) send CC 1-7 on ch0
  (value starting at 64, ring as meter) as a learn source.
- The OLED shows the assignment map, send/receive counters and the
  last received MIDI message (midi.listen on everything); the ring is
  green while held. A moving receive counter = the USB link is
  alive (the MPC script's heartbeat); screen dead despite moving
  counters = the panel gate is closed.
- Contains NO destructive notes (0x1D, 0x09, 0x32 excluded); worst
  case with a diverging device map = app reboot.

## 9. Outlook: injection perspectives

The XL button functions (views, tap, the learn combo) are present in
the same firmware that runs on the Live III; they are just not
invoked by external MIDI (section 2). Known approaches to change
that later, ordered by current preference:

### 9.1 Touch injection (preferred pattern)

The touchscreen flows that replace the XL hardware key (pull-down
page 2 learn, Q-Link Edit) are fixed TUI layouts, so injecting a
tap at a fixed coordinate is equivalent to pressing the button.
Community-proven on the Live III: a web relay setup drives Q-Link
bank and mode switching by injecting overlay taps, with raw touch
coordinates measured once per firmware build (Q-Link mode overlay:
15 tiles, 8 top / 7 bottom, raw units x = 303 + n*207, y = 1782
top / 1332 bottom, Live III firmware build 20261106132031) `[xv]`.
An add-in that translates an E16 CC into "open pull-down, tap
Learn" needs one coordinate-capture session per firmware and no
reverse engineering of internals. This is the most update-stable
interface: raw notes and touch events survive OS updates; function
addresses do not.

### 9.2 Panel note injection

The same community setup injects panel notes into the internal USB
panel stream through an LD_PRELOAD add-in that wraps `read()/poll()`
on the MPC app's MIDI thread (injected bytes delivered through an
eventfd in the same epoll set as libinput; holding a key = inject
note-on, withhold the note-off until the follow-up action ran).
Mode notes from the One G2 set (0x3B project, 0x3C track, 0x3D+)
provably switch Q-Link modes on the Live III this way, including
the Project 1/2 macro pages `[xv]`. The bridge between Lua and the
add-in is a `package.loadlib` file bridge (MPC Lua has no io) -
proven working on the Live III with OS 3.10.1 `[xv]`. Requirements:
SSH (Enhancements + Developer Panel), a signed controller script
for the Lua part, and the target device's own panel note map (the
Live III's map was never scanned; the XL map in section 4 does not
transfer, see 5.3). Note that per-device dispatch applies: injected
notes trigger the Live III interpretation, not the XL learn combo.

### 9.3 MPC-side script service probes

The OXIE16 controller service is already deployed and signed. The
Lua API has no bank/mode state and its virtual Q-Link button press
does nothing (community-verified), but two calls remain relevant
for panel-like functions: `engineMode.RequestModeChange(name)`
(view switching, community-verified working, names follow the menu
labels, list via `GetAvailableModes()`), and `mpc.force.<button>`
(Press/Release/Hold/DoublePress for every Force button - listed as
working, while the equivalent controlSurface.Press is at least
partly dead; same signature, different outcome, cause unknown)
`[dp]` `[xv]`.

### 9.4 Global MIDI learn map (XMM, only via SSH)

The standalone MPC also has the desktop-style global MIDI learn map
(XMM file, under "MPC Documents/Midi Learn/", Control checkmark in
the MIDI settings, reboot). Field-proven on the Live III since
3.10.1 with a third-party controller `[xv]`. Reference IDs:
0-15 pads, 16-23 pad banks, 24-39 Q-Link 1-16, 40 Q-Link mode,
41+ transport, 62 change track, 90+ modes, 103 "mode midi
control", 113 browser midi learn. Mapping types: 0 none, 1 note,
2 CC; mapping control 1-7: 1 toggle, 2 momentary, 3 fixed, 4 note,
5 absolute CC, 6 CC relative offset, 7 relative CC two's
complement (the E16's native encoder format). Presumably collides
with native slot bindings (AddInfiniteCCToQLink); run only one
path at a time. No learn-button target is known in the XMM ID list.

### 9.5 SDK plugins

For self-built plugin-builder-SDK plugins the Q-Link assignment is
declarative (ui.json, 16 slots in reading order, Q-LINKS.JSON
travels with the plugin folder) - no learn needed, and the MPC
shows parameter names/values on the Q-Link OLEDs. Only helps for
self-built plugins, not for existing VSTs; changes nothing about
the Lua assignment layer. The MPC is a VST 2.4 host: params are
float 0..1 with a fixed count after load, names/display text read
by the host (~12/~8 chars recommended), effects receive no MIDI,
plugin MIDI out goes nowhere, state saves as a chunk keyed by
stable id strings. Instrument plugins receive MIDI-CC from their
track, so a self-built instrument can carry its own persistent
CC-to-parameter map `[xv]`.

### 9.6 XL as target device

If per-knob persistent learn of arbitrary cross-plugin parameters
is ever the core requirement, the MPC XL is the only device of the
line with the hardware layer for it (the Q-Links/Learn key, section
4.3): E16-CCs learn directly to macro controls, persistent, no
context choreography. The E16 speaks CC, so nothing on the E16
side changes.

## 10. Open residual questions (frozen, cosmetic)

- 0x1D: identity unclear (power suspicion), kills in every context,
  no lamp.
- Lamp diff tail (B0 72-7E range) and the timestamp correlation of
  the one-shot lamp changes were never completed.
- The 54718-count constant on/off diff on ch15 (a large element
  lit only during note-on; not localized), ch9-0x29 (pad or sample
  path), the permanent component of the pad reactions (recording
  into the sequence?).
- Whether the ch9 panel pad map also selects or only triggers.
- XL: the 0x54-0x5B range is the numeric keypad digits 1-8 (see
  4.1b #5), not Q-Link touch notes for knobs 9-16 (that reading
  is shim/ACVA3 heritage). The XL's own Q-Link touch mapping (if
  any) remains unknown; moot for the mixer.
- ACVG panel note map: never scanned. Moot for the external MIDI
  route (gating result), but required for any future panel
  injection work on the Live III.
- Whether the Lua `RequestModeChange` / `force.Press` probes work
  on our device (community-verified on 3.10.1.8, never run in our
  own deploy).
- The `Move` call signature for `mpc.force.crossfader.Move` and
  `mpc.controlSurface.touchStrip.Move` (both present in the OS
  3.10.1 API dump, server copy in the knowledge folder): probe
  needed; no scene-switch API (16 scenes selectable on the UI
  only).

## Sources

- QEngine (emulator) and shim source `shims/mpcsurface/mpcsurface.c`
  (product table, ACVA3/AC50 button tables, ACVA3 pad notes, fifo
  commands, killer-note comments, lamp comment, logging
  environment).
- Launcher source e16-sdk-examples (`src/rt/rt.c`,
  `src/disk/scene_parse.c`, `src/scenes.c`, `src/ui/screen.c`,
  `src/rt/rt_api_out.c`, `src/rt/rt_api_ctl.c`,
  `src/rt/rt_api_ring.c`, `docs/scripting.md`).
- MPC Lua API dump (runtime dump of a Live III, OS 3.10.1).
- Akai MPC Live III troubleshooting guide
  (support.akaipro.com, article 69000868538): the learn flow on
  pull-down page 2, Momentary/Go to Minimum/Go to Previous.
- Akai article "Mapping Plugin Instruments & FX Parameters via MIDI
  Learn" (69000858700): Layer A learn, port toggles, error message
  semantics.
- Akai article "Connecting the MPC to External Gear": MIDI input
  port categories (Global / Control & Track / Sync).
- MPC Standalone OS v3.5/v3.7 user guide; MPC 3.4.1+ release notes
  ("Q-Link Edit - Macros"); MPC XL announcement/FAQ (16 Q-Links
  with OLEDs, 16 pads plus 16 RGB step buttons, encoder without
  push function).
- TheKikGen MPC-LiveXplore wiki: global MIDI mapping (XMM format,
  target IDs), standalone MIDI learn history; MPC internal
  controller dump method (PRIVATE port = keys/LEDs, PUBLIC =
  pads/SysEx, Gen1-era).
- Community findings (all Live III / OS 3.10.1, Nov/Dec 2026): an
  XMM field proof with a third-party controller (Q-Links on targets
  24-39, ch15, absolute CC); the web relay / sidekick project
  (MIT, loadlib bridge, LD_PRELOAD panel injection with hold
  mechanics, raw touch coordinates, qlinks.TWIST,
  engineMode.CurrentMode); open-mpc/mpc-controllers capabilities.md
  (force.Press, RequestModeChange, C11 mode list) and FINDINGS.md
  (ADA2 UI-data streaming incl. Q-Link OLED pixel writes as
  structural proof that the MPC streams UI feedback to recognized
  controller households); an MPC forum thread on external CCs to
  Q-Links (firmware 3.x).
- inmusic-software/mpc-plugin-builder-sdk (v1.1): host contract,
  ui.json/Q-LINKS.JSON declaration.
- Field tests: a real MPC Live III (ACVG, OS 3.10.1, stock) with an
  E16 (e16-launcher V119) over USB; emulator tests: QEngine
  instance mpc-xl (ACVC) with a Gen2 3.10.x image (scan runs over
  all 128 ch0 notes in several contexts, the ch9/ch15 channel
  probes, the octave probe with a chromatic instrument, the lamp
  histogram session, the learn-loop proof, the 4-tap proof).
