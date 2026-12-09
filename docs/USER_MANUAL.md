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
| 13 | `VOL` | Track volumes 1–16, MPC fader law on the labels (the boot page) |
| 14 | `VOL B` | Submixes 1–8, returns 1–4, outputs 1–4 of 16 (Out 1/2–7/8, volume) |
| 15 | `-` | Spare, stays dark |
| 16 | `QLNK` | The 16 Q-Links of the current MPC bank |
| 9 | `PAN` | Track pans, `L50 … C … R50` labels, bipolar ring |
| 10 | `PAN B` | Submix/return pans, plus the first 4 of the 16 outputs (v1.4.4) |
| 11–12 | `-` | Spare, stays dark |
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
  (about 1/3.5 of a normal detent's step).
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
- The dark pages keep their press silent.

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

## Reading the rings

- **Arc** — the value, lit clockwise from the bottom seam, in the parameter's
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

## Troubleshooting

| Symptom | Meaning | Fix |
| --- | --- | --- |
| Title shows `NO MPC` permanently | The MPC's output port is dead (typically after an E16 reboot/USB round trip) | Restart the MPC service (`systemctl restart az01-launch-MPC`); do not trust `failed=0` counters |
| Slots stay empty / ring dead right after reconnect | Output port bound at service start (LIMITATIONS L6) | Same: restart the MPC service with the E16 connected |
| A Q-Link ring is dark and dead | The slot is unassigned in this bank | Nothing to fix; assign the Q-Link on the MPC if you want it |
| A parameter's title shows no name, only a value | The MPC API returns an empty name for that parameter (known platform issue) | Send the debug log to the project; the script logs one diagnostic line per parameter |
| Ring red, whole circle, briefly | Overload flash | Lower the track level |
| Ring lags 1–2 detents during fast turns | Position reads lag behind | Cosmetic; it snaps on settle |
| A ring theme colour is pure red | That group was assigned the red palette slot | By design; red is also the flash colour |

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
   `journalctl -u az01-launch-MPC`.
8. Page layout (v1.4.7): boot shows VOL A with the Track-1 label bottom-left;
   turning the bottom-left knob moves Track 1 and lights the ring around
   THAT knob; Shift+push the bottom-left knob opens VOL A directly (no
   redirect); the bottom-right knob opens the Q-Links; the second row from
   the bottom prints PAN, PAN B; the two top rows print the sends; the
   picker prints VOL bottom-left and QLNK bottom-right, and every label
   sits above the knob that opens it.
9. Press (v1.4.5/v1.4.8): on PAN A, a press snaps the ring to the center top pair;
   on VOL A, a press swaps the cell to `MUTE` and a second press brings the
   name back; on SND A, a press toggles the send between 0% and 100% and a
   second press flips it back; press+hold+turn stays a fine adjust and never
   presses.

## Debugging

The MPC script logs through `journalctl -u az01-launch-MPC` (prefix
`[OXIE16]`). `CFG.debug` enables per-detent traces, `CFG.trace` the loop
parameter traces; the debug line budget is 300 per service start. The E16
shows receive errors on the slot labels themselves.
