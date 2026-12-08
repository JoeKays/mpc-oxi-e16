# OXIE16 Protocol v3 — the wire

A CC-only MIDI protocol, both directions. There is no SysEx: the e16-launcher
exposes neither SysEx-in for scripts nor `midi.sendSysex`, and MPC device
scripts get no pitch bend at all. Channel messages only.

- **Channel `k` (0–15) = encoder `k+1`** on the current page.
- **Channel 15 additionally** carries the global/pseudo events.
- Values are 14-bit: `FULL = 16383`, sent as a CC pair (hi, lo), lo arrives
  last and triggers the apply.

## MPC → E16, per encoder channel `k`

| CC | Meaning |
| --- | --- |
| 10 | value hi (`value >> 7`) |
| 11 | value lo (`value & 127`), applied when it arrives |
| 0–3 | name chars 1–4 (track pages: track name; Q page: Q-Link target label, sanitized to 32–126) |
| 5–8 | Q page only: value text chars 1–4 (trailing spaces trim empty). Numbers ≥ 10000 compact to thousands: milliseconds become seconds (`10000.00 ms` → `10s`), anything else gets the SI kilo suffix (`10000` → `10k`) — a plain 4-char cut would read `1000`, a tenth of the truth. The E16 wipes its cached full value text whenever THIS 4-char text changes; the sweep end pends the last-turned slot's text and a drip-free tick flush sends it ALONE (4 CCs) before the full value stream — see CC 81–93 |
| 12–14 | RGB colour, each channel `>> 1` (7-bit CC); restored `<< 1` on the E16 |

The value on mixer pages is the track state (0..16383). On the Q page the MPC
sends the parameter's **ring position** (0..16383). The inverse direction
(see below) carries the turn **deltas**, not positions.

## MPC → E16, channel 15

| CC | Meaning |
| --- | --- |
| 96–98 | flash bit bytes `m0 m1 m2`; bit `j` of `mk` lights ring `m*7+j+1` red (overload flash) |
| 99 | current page (0–15) |
| 100 | heartbeat (about once per second) |
| 101–113 | full name of the last-turned Q-Link, 12 chars (rate-limited to once per 100 ticks per Q-Link; the sweep-end NAME pend re-pushes it as a LONE drip-free stream until the send really goes out — the E16 drops namefull on every label change (bank flip); it SELF-pends whenever the wire is not empty) |
| 81–93 | full value text of the last-turned Q-Link, 12 chars (CC 81 = encoder index, CC 82..93 = text; rate-limited to once per 10 ticks; a rate-limited send is queued and flushed by the tick loop, never lost — the E16 title must not keep the 4-char cut when the full text lags. The flush sends at most ONE queued stream per tick, never a burst: the E16 midi-in drops burst tails. A completed sweep pends the last-turned slot's 4-char text, full value AND full name; the flushes run ONLY in drip-free ticks (never inside a slot's 13-CC drip tick) and deliver them LONE, one per tick in the order text (4 CCs), value (13 CCs), name (13 CCs), so the title heals after EVERY sweep end, ~150 ms. The text is hyphen-escaped on the wire: a `-` (byte 45) is sent as `_` (byte 95) and the E16 decodes 95 back to 45 (ONE-SHOT, the only value with a hyphen, never completes in a stream otherwise); a genuine `_` in a value text would display as `-`, accepted. A stream may only leave on an EMPTY wire: every send counts into wireCC (reset per timer tick and per MIDI callback), sendFullValue/sendFullName self-pend while anything else went out in the same tick — a text push and a stream in one tick would kill the text push and freeze a stale matched pair on the title) |
| (114–126) | NOT USED: CC 120..127 are MIDI channel-mode messages, the chain swallows them before any script sees them — a stream terminator there would never arrive. The stream lives at CC 81..93 instead |
| 100 (keepalive) | additionally sent every 50 ticks while connected, so the E16 can distinguish "idle" from "dead link" |

## E16 → MPC

| CC / Chan | Meaning |
| --- | --- |
| CC 10/11 on channel `k` | a turn of encoder `k+1`: **QDELTA** on page 4 — the accumulated turn in native range units (one revolution of 36 detents = ±128 units, remainder-free 1/36-unit accumulator), offset 8192. Sent in chunks of at most 63 units, one chunk per tick, remainder on the next tick; neutral (d = 0) sends are skipped. The MPC's native infinite-CC decoder reads the lo byte as a signed delta (1..63 cw, 65..127 ccw, 64 neutral, 1:1 on the 128-unit slot scale) — since v1.1.1 the native binding is the only consumer on page 4, the script itself only meters the byte. Absolute track values on the mixer pages (read-back echo) |
| CC 99 on channel 15 | page change |
| CC 100 on channel 15 | heartbeat, once per second |
| CC 127 on channel 15 | a **push** on the Q page (value = encoder index 0–15): toggle a boolean / step an enum |

## Timing and pacing

Both sides run **20 ms tick loops**.

| Mechanism | Value |
| --- | --- |
| E16 detents | 36 per revolution; on the Q page one revolution = the whole 128-unit range (`128/36` units per detent, remainder-free accumulator) |
| Fine mode | press+hold+turn = 1 native unit per detent (of the 128-unit range) |
| Value gain | `GAIN = 455` value units per detent (36 × 455 ≈ 16380 ≈ FULL) |
| Own-echo window | `OWN = 15` ticks: a turned encoder ignores MPC ring values (mixer read-back echo; on the Q page ring values are always accepted) |
| Value display window | `SHOW = 50` ticks: the value text replaces the slot name after a turn |
| Drip sweep | one Q-page slot per tick: value + name + value text + 3 colour CCs = 13 CCs per slot, ~320 ms for all 16 slots, uniform for every slot; NO stream ever rides a drip — the last-turned slot's full text/value/name streams go out as LONE pend flushes in drip-free ticks after each sweep end, and only on a completely empty wire |
| Full name / value rate limit | 100 ticks per Q-Link / 10 ticks per Q-Link |
| Keepalive | every 50 ticks while connected |
| Heartbeat | 1/s both directions |

The drip exists because the E16's MIDI input **drops burst tails**: pushing a
whole page of state in one burst loses its end. Everything that can be deferred
is deferred into the drip; state re-asserts after page entries and after the
echo window (`qresend`/`resendQState` on the MPC).

## Q-Link identity and order

MPC Q-Links are 0-indexed (`mpc.controlSurface.qlinks.0..15`). The E16's raster
is rotated relative to the API index order, triple-verified (hardware probes
with two different plugins + cross-check against the LCXL3 reference):

```text
E1–E4  → Q-Link 12, 8, 4, 0
E5–E8  → Q-Link 13, 9, 5, 1
E9–E12 → Q-Link 14, 10, 6, 2
E13–E16→ Q-Link 15, 11, 7, 3
```

In the MPC script this is one table, `EROT = { 12, 13, 14, 15, 8, 9, 10, 11,
4, 5, 6, 7, 0, 1, 2, 3 }`, applied EVERYWHERE the MPC enumerates 0..15: every
channel→Q-Link access goes through `ql()`, every channel→track access through
`prop()`/`track()` — E13-E16 are Q-Link 0-3 and tracks 1-4, each E16 row above
the next four, reading left to right. Field-probed in two steps (post-v1.1.1):
the identity probe put beat 1 on E13 and beat 16 on E4, so the API enumerates
its pages bottom-up, and the same physical order now holds for the Q page and
the mixer pages alike. The rotated table above stays as the column-wise
reference; plugin UIs and the arrangement (column-wise) remain the open item
for a per-page order, see LIMITATIONS.

## E16 page layout (v1.2.0, bottom-up like the encoder ids)

The scene pages sit at Shift+push encoder N and are numbered **bottom-up**, the
same physical order as the Q-Links above (the launcher enumerates its pages
bottom-up too, `RT_MAX_PAGES` is 16 since the v119 firmware build):

```text
pages 1–8   = "-" placeholder, kept dark (the top two rows)
pages 9–12  = SND1–SND4
pages 13–16 = VOL, PAN, FREE, QLNK   (the bottom row, left to right)
```

The MPC mirrors this list (`PAGES` in OXIE16.lua); CC 99 carries `page - 1`
(0–15), pages with an empty name are placeholders and stay dark on both sides.
The scene boots on the VOL page: `controller.setPage(13)` in `page.onInit`
(v119 firmware API) also moves the launcher's own page state so the picker
agrees; without it only the script's view moves.

## Display model

| Surface | Size | Notes |
| --- | --- | --- |
| Slot labels | 4 chars each | sanitized to printable ASCII 32–126; abbreviations applied (see USER_MANUAL) |
| Title line | 15 chars rendered | the e16-launcher THROWS at 16+ (g_title[16]); the E16 trims the name so the value fits: the value has priority, the whole string is capped at 15. Wire ceiling 12 (full name) + 1 + 12 (full value) |
| Ring | 16 LEDs | per-LED RGB through the launcher's `ring.set`/`ring.show`; master brightness `DIM = 1/10`, zero/centre marker at the FULL arc level (`ZDIM = 10/10`) in the exact arc colour, distinguished by form alone (2 LEDs symmetric around the seam instead of an arc; dimmed or curve-scaled markers read red/yellow -- at DIM 1 every luminance gap shifts the perceived hue) |

The title shows **name + value of the last turned Q-Link** in one line
(`Spl Dec 100`, `LOOP Bar: 7`); `NO MPC` overrides it when the link is dead.

## Colour theming

Group keys are derived from the raw target names (rule set: page-context digit
stripping, word+digit families, glued multi-digit indices, spaced family
members, most-shared word for digit-less names) into a fixed 12-colour palette:

```text
QPAL = 00FFFF 0080FF FFFF00 FF0000 00FF80 0000FF
       FF8000 FF0080 80FF00 00FF00 FF00FF FFFFFF
```

Assignment is **positional and collision-free per page**: the groups take the
palette strictly in first-appearance order from slot 2 (group 1 light blue,
group 2 yellow, group 3 red, group 4 light green, then 6..12, wrap to 1 past
12); QPAL[1] is the fallback for unassigned slots. The same family may show a
different colour on a different page (accepted tradeoff). Colours ride the
drip as CC 12–14 (each channel `>> 1`). Pages 1–2 carry
the **track colours** instead; the Q page stores its thematic colours in a
separate per-encoder table on the E16 so the two never mix.
