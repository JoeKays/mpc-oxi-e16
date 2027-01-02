# Limitations and workarounds

Every entry carries an evidence tag and the workaround that ships in this
project. House rule (borrowed from the reference implementations): **a finding
must not be re-fixed without new device evidence.**

Tags: `[dv]` device-verified on our MPC Live III + E16 (field logs) ·
`[dp]` verified against the MPC Lua API dump · `[xv]` cross-verified in the
reference repos (LCXL3 / open-mpc) · `[p?]` evidence pending.

## MPC Lua API

**L1 — `GetPosition`/`GetValueString` lag one to two changes behind**
`[dv]` With fast turns the lag is unbounded. A clamp probe built on
`GetPosition` reports phantom clamps mid-turn.
*Workaround:* model-anchored targets (loop parameters read `GetLoopStart` /
`GetEndOrLoop` directly), two-poll agreement for idle refreshes, re-anchoring
only when idle (>15 ticks without a detent), and the display follows the
model, never the lagged read.

**L2 — no `SetLoopStart`/`SetLoopEnd` exists** `[dp]`
Loop region writes must go through a Q-Link's `SetValue`/`SetPosition`.
Pulses decode at 960 PPQ: one 4/4 bar = 3840 pulses, `GetEndOrLoop` is an
absolute pulse `[dv]`.

**L3 — Q-Link positions can be stale after a bank change** `[dv]`
Engage of a parameter must start from the value text or the model pulse,
never from `GetPosition`.

**L4 — the detected per-Q-Link scale stays nil while the knob sits at 0**
`[dv]` A fallback scale of 1 froze loop targets. *Workaround:* fixed scale 127
at engage for loop/bar parameters.

**L5 — write primitives are inconsistent per parameter** `[dv][xv]`
`SetPosition` is the only working write for some parameters (H-SCROLL), is
inert for others, and community references ship the opposite generalisation
("SetPosition does not reach the edit value"). The API is per-parameter
inconsistent; neither blanket rule is true.
*Workaround:* by-name engage for known classes, an escalation path with probe
ladders (twist → SetPosition probes → latch), and never generalising without a
field log for that parameter class. (v1.1.1: that ladder lived in the removed
software turn path; the native binding sidesteps these write primitives for
turns, pushes still use them.)

**L6 — MIDI output ports are bound at service start, not dynamically**
`[dv]` If the E16 re-registers (reboot, USB-storage round trip) while the MPC
service runs, all sends go into the void and `SendMIDICC` still reports
success: `failed=0` is **not** evidence of a working link. There is no API to
enumerate or re-resolve MIDI ports at runtime `[dp]`.
*Workaround:* keepalive/heartbeat alarms (`NO MPC` on the E16 title) +
operator rule: **after every E16 restart or USB mode change, restart the MPC
service.**

**L7 — method-form `q:Twist(delta)` corrupts the Q-Link page (fw 1.1.11)**
`[xv]` Only the dot form `q.Twist(delta)` is safe; the fallback call form must
never fire on a Q-Link object. *Workaround:* the call wrapper uses the dot form
as the primary path.

**L8 — project-scoped native calls can abort the MPC while no project is
loaded, in ways `pcall` cannot catch** `[xv]`, seen in the emulator too.
*Workaround:* `noProject()` at the top of every handler: `New Project` or
`Progress` is open, or another window while the first track has no name yet.
*Corrected 2027-01-02:* this entry said "while a popup owns the UI", for every
window. That was taken over and never seen by us. The only crash behind it
happened without a project, and in the emulator the same call ends the MPC
without one (`SEGV`) and does no harm with one, under the same window. Origin, tests and what is still open:
[WINDOWS.md](https://github.com/JoeKays/mpc-live-web-mixer/blob/main/docs/WINDOWS.md).

**L9 — 200 local variables per chunk** `[dp]` Large scripts hit the compiler
limit; the collapse into one namespace table (`Q.*`) keeps the MPC script at
~98 chunk locals. *Workaround:* consolidate per-Q-Link state into one table.

**L10 — `.ini` loader fails silently unless `scriptVersion` is exactly `"1.0"`**
`[xv]` A wrong version means the script quietly never loads.

**L11 — `io` and `os` are nil; `package.loadlib` works** `[xv]`
Native `.so` side-loading into the MPC process is possible (Lua 5.4 + sol2,
aarch64, ~2.9 ms per native call ≈ one audio block; >32 calls/tick freeze the
screen; signing covers only the `.lua`, not the `.so`). Documented as the
escape hatch for metering/peaks: the Lua API has **no metering** `[dp]`.

**L12 — Q-Link order is context-dependent** `[dv][xv]`
Arrangement/global pages fill API indices in row order; plugin pages fill them
column-wise (see `QLINK_ORDER` in PROTOCOL). There is no `qlink.Selected` or
context property in the API `[dp]`. *Shipped:* channel `k` = Q-Link `k-1`,
counted from the bottom-left (since v1.4.6 the scene flips the launcher's
top-down encoder ids through FLIP; the v1.3.x EROT permutation and the
v1.4.0 identity are both gone); a
context accessor is designed but deliberately not
built (open item for plugin pages).

**L13 — Q-Link target names can come back empty from both sources** `[dv]`
A parameter may report `TargetName == ""` and `GetTargetName() == ""` while
still working. *Workaround:* the E16 renders the ring dark only when name
**and** value text are both empty; the MPC logs one diagnostic line per
parameter (`no target name from the API`) — classification of the affected
parameters is `[p?]` pending that log.

**L14 — debug caches must stay numeric** `[dv]` Writing a string into a rate
limit cache crashed `applyQ` on every subsequent detent (`attempt to sub a
'number' with a 'string'`). Numeric sentinels only. (v1.1.1: `applyQ` is gone;
the rule stays for every remaining cache.)

**L15 — the MPC Lua VM leaks a truthy global** `[dv]` The bare identifier `q`
resolved to a function on the device (a page-entry crash proved it). All
Q-Link locals must be explicitly declared; the balance/CI gates do not catch
scope errors, so review discipline applies (see DEPLOY_TOOLCHAIN).

**L16 — track-scoped parameters name themselves "Track Name (Param)"** `[xv]`
Insert effects report their TargetName with the track name as a prefix and the
parameter parenthesised (Amp on track "Audio 004": "Audio 004 (Model)"). The
shared prefix would key one theme family, leave "(Model)" as the slot label and
push the track name into the title. *Shipped:* `qnrm()` strips to the last
balanced group on every display path (labels, theme keys, title); it needs a
letter in prefix and group (a trailing "(%)" unit stays raw) and by-name
matching plus the journal keep the raw name. Writing these parameters from
the E16 is an open item: the `CFG.qwatch` diagnostic dumps raw position, value
text and raw name of every native Q-Link turn on the Q page, so the write
path can be built on device evidence.

**L17 — a track move across a mixer page boundary corrupts the runtime
track table** `[dv][xv]` (field finding)
Moving a track's position WITHIN one mixer page is safe (3 -> 7 was clean);
crossing a page boundary (8 channels per screen) corrupts the engine's
runtime `mpc.tracks.normalTracks` slot table: after 3 -> 9 encoders 3 AND 4
both drove track 3, encoder 5 drove track 4, and track 8, the last slot of
the source page, dropped out entirely -- the classic signature of an
off-by-one in the engine's per-page slot re-layout. The same poisoned state
killed the whole script once (the E16 showed NO MPC, only a service restart
healed it) and once froze project loading. The project file itself stays
correct: save + reload heals the mapping. Cross-verified: the independent
Launchpad Pro MK3 script shows the SAME corrupted mapping after a
cross-page move, which pins the bug on the MPC engine, not on any one
script. *Workaround shipped:* none
possible on the Lua side (the slots ARE the only track access), but
`HandleMIDICC` is pcall-guarded like `HandleTimer` since v1.2.1 so a
callback error in the poisoned state logs `ERROR: HandleMIDICC failed:` instead of killing
the script and its CC 100 keepalive, and readNames runs a duplicate-label
detector that logs the channels of a suspected corruption once. Field
rule: after a cross-page track move, reload the project (or restart the
MPC service) before trusting the E16 mixer pages.

**L18 — the masterTracks layout is project-dependent** `[p?]` (v1.4.3, pages v1.4.7)
The bank-B channels (VOL B 14, PAN B 10, SND B1-4 1-4 since v1.4.7) are resolved from
masterTracks BY TYPE: returns = "Send", outputs = "Output" (both
field-probed), submixes = "Submix" (assumed; IsTrackMaster() as the
pcall-guarded fallback). Two earlier designs failed in the field: the
v1.3.0-v1.4.0 name scan of normalTracks read the wrong list and its one big
pcall aborted on the first bad slot (submixes 4-8, returns 1-4
and outputs 1-4 were missing), and the v1.4.1 fixed indices (0-7 = Submix
1-8, 8-11 = Return 1-4, 12-15 = Out 1/2..7/8) came from ONE probe and are
project-dependent: with 27 normal tracks the slots sat elsewhere
(the last two normal tracks sat where the master outs belonged,
so no fixed track count can hold). Normal tracks that
spill into the table are skipped, whatever the track count. While a project
loads, the outputs can come later than the submixes: the scan goes on until all
of them are there or two scans in a row find the same, and starts again when
the outputs are no longer readable or another project is loaded. The counts
themselves are fixed on the device (field info: 8 submixes,
4 return tracks and 16 master/output tracks): the
scan keeps up to 16 outputs (Out 1/2..31/32); VOL B shows the first four.
Returns and outputs carry no sends on the device (09.12. field info:
neither returns nor master outs have sends): slot() keeps their
SND B channels dark; volume and pan keep working for them (PAN B carries
the first four outputs since v1.4.4).
A one-time
layout dump rides along in the resolve log. Field check pending: the first
bank-B session must confirm the resolve log counts (8 submixes, 4 returns,
16 masters); if they differ, the layout line holds the device's exact
indices, types and names.

**L19 — SetMute's parameter shape is assumed boolean** `[p?]` (v1.4.5)
The api dump shows `Mute` as a boolean property with `SetMute`/`GetMute`
on every normal AND master track, but the setter was "(not called)" in the
dump, so its parameter type is inferred: `SetMute(boolean)`, the same
shape the property carries. The press writes BOTH paths, pcall-guarded
like every write here (the pan needed the setter, the volume works through
the property alone -- L5's inconsistent primitives). If the field shows a
mute press that does not stick, the log line "press toggles mute" (debug
on) plus the engine's state tell which path failed; a numeric 0/1 instead
of true/false would be the first suspect. The mute label ("MUTE" in the
cell) reads the property, so it tracks whatever the engine really holds.
## Wire and firmware

**W1 — the E16 MIDI input drops burst tails** `[dv]` A full-page state push in
one burst loses its end. *Workaround:* the drip sweep (one slot per 20 ms tick)
plus post-page re-asserts.

**W2 — 7-bit CCs everywhere** `[dp]` No SysEx, no pitch bend (see PROTOCOL).
RGB channels shift `>> 1`, characters are clamped to 32–126, values are CC
pairs.

**W3 — title transport ceiling is 12+1+12 characters** `[dp]` CC 101–126 fill
the address space up to CC 127 (push). The render buffer is 28, so nothing is
cut that the wire could carry.

**W4 — pure red is both a theme colour and the flash colour** `[dv]`
A group assigned the red palette slot looks like an overload flash.
Accepted by design; the palette keeps red, the flash keeps priority.

**W5 — 12 colours cannot colour N groups uniquely forever** `[dv]`
*Workaround:* positional per-page slot assignment; beyond 12 distinct groups
on one page the palette is simply full.

**W6 — ring follows 1–2 detents behind during fast turns** `[dv]` The ring is
pushed from lagged position reads and snaps on settle. Cosmetic, accepted.

**W7 — flash is per-ring, not per-page** `[dp]` Track overload flashes light
the corresponding encoder on the Q page too. Accepted.

## E16 (e16-launcher)

**E1 — 36 detents per revolution** `[dv]` One detent ≈ 455 value units ≈ 2.8%
of range; the ring quantises to 16 LEDs, so single detents near 0 or centre may
not move the arc. *Workaround:* dead-zone floor in the ring renderer (a value
> 0 always lights at least the first LED).

**E2 — `ring.*` may be absent** `[dp]` On launcher builds without the ring API
the script falls back to `leds.updateByIndex` with a quantised palette; the
zero mark, pan ring and per-LED colours are ring-API features.

**E3 — USB-storage mode re-registers the device** `[dv]` Triggers L6; the
operator rule covers it.
