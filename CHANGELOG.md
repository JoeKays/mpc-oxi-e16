# Changelog

## v1.2.1 (08.12.2026)

> Scene fix + MPC script hardening: flash the updated `e16mixer.lua` AND
> redeploy `build/OXIE16.lua` (or re-run `scripts/pack-release.sh v1.2.1`).
> No new firmware.

### Fixed
- E16 PAN: the centre mark now covers the SAME band the label calls "C".
  The label rounds pan to 50 steps, so "C" is a whole band around the
  middle (about +-82 units of 16383), but the ring drew the centre mark
  only at exactly 8191/8192 -- a pan of 8150 showed "C" while the ring
  drew a 1-LED arc instead of the centre mark (field finding, 08.12.:
  "C but the zero mark missing"). The ring uses the label's own rounding
  now: d == 0 (the "C" band) draws the centre mark, outside it the arc
  grows from the seam as before.
- E16 zero/centre marker read RED instead of the track colour (field
  finding, 08.12.: an orange track's ring at value 0). The marker was
  dimmed to 5/10 of an arc LED with LINEAR channel scaling: the ratios
  survive a linear downscale exactly, but at that luminance the eye
  loses the hue and (255,128,0) read as red. Two curve attempts failed
  in the field: a gamma-2 (sqrt) curve fixed orange but read TANGERINE
  as YELLOW (gamma bends the channel ratio, 1.8:1 became 1.3:1) and
  made dark colours brighter than their own small-value arcs; the
  per-channel cap fixed the brightness but kept the yellow. Linear at
  8/10 still shifted tone on the device: the arc of a bright orange
  read yellower than its mark, a dark orange's arc redder -- at DIM 1
  the arc values are so small (max channel 25) that the eye shifts the
  perceived hue with every luminance step, so ANY brightness gap
  between mark and arc changes the tone. Final fix: NO gap at all --
  the marker now runs at the full arc level (ZDIM 10/10) in the exact
  arc colour and is distinguished by FORM alone (2 LEDs symmetric
  around the seam instead of an arc shape), the one option that cannot
  shift hue. Affects the zero mark on VOL/PAN/SND and the PAN centre.
- MPC script: `HandleMIDICC` is now pcall-guarded like `HandleTimer`.
  It was the ONLY unguarded callback: every internal helper (`prop`,
  `track`, `getv`, `setv`, `callm`) is pcall-safe, so an error inside the
  timer loop only logs, but one inside the MIDI callback took the whole
  script down -- a dead script stops the CC 100 keepalive and the E16
  shows NO MPC. Mitigation for the poisoned runtime state documented in
  LIMITATIONS L17.
- MPC script: an L17 corruption DETECTOR. When two mixer slots read the
  same track label after a cross-page track move (the corruption
  signature: after 3 -> 9 two channels drove track 3), the script logs
  one warning naming the channels and the healing rule ("reload the
  project"), instead of silently steering the wrong tracks. The warning
  fires once per duplicate set, and legitimately equal track names look
  the same -- it says "suspected", never "is".

### Known issues
- **MPC platform bug (not fixable from Lua):** moving a track's position
  across a mixer page boundary corrupts the engine's runtime
  `mpc.tracks.normalTracks` slot table (field finding, 08.12.: after
  3 -> 9, encoders 3 AND 4 both drove track 3, encoder 5 drove track 4,
  track 8, the last slot of the source page, dropped out; in one round
  the script died with NO MPC, in another project loading froze). Moves
  within one page (3 -> 7) are clean; the project file stays correct,
  save + reload heals it. The independent Launchpad Pro MK3 script shows
  the same corruption, so the bug is pinned on the MPC engine, not on
  this script. See LIMITATIONS L17. Field rule: after a
  cross-page track move, reload the project (or restart the MPC service)
  before trusting the E16 mixer pages.

## v1.2.0 (08.12.2026)

> **FIRMWARE UPDATE REQUIRED:** this release needs the updated
> e16-launcher custom firmware (the v119 build: `RT_MAX_PAGES` 12 -> 16
> and the new `controller.setPage` API). **On the v118 launcher the
> scene does not load at all** (16 pages are rejected at parse). Flash
> the new firmware FIRST, then deploy the scene and the MPC script;
> the MPC script alone also runs on v118, but the mixer only works as
> a pair with the new scene.

### Added
- E16 scene page layout, bottom-up like the encoder ids: page N now sits
  at Shift+push encoder N, so the bottom row is pages 13-16 = VOL, PAN,
  FREE, QLNK, the row above pages 9-12 = SND1-4, and pages 1-8 (the top
  two rows) are dark placeholders. The scene boots on the VOL page via
  the new controller.setPage (the launcher alone boots every scene at
  page 1). CC 99 now carries page - 1 (0..15); the MPC mirrors the
  16-entry page list.

### Changed
- Q-Link order, field-probed in two steps: the identity probe put beat 1
  on E13 and beat 16 on E4, so the API enumerates its pages bottom-up.
  The bottom-up row order { 12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7,
  0, 1, 2, 3 } (renamed `EROT`) is now the ONE physical order for
  EVERYTHING the MPC enumerates: Q-Links on the Q page AND tracks on
  the mixer/pan/send pages (E13-E16 = Q-Link 0-3 = tracks 1-4, each row
  above the next four, left to right). The step sequencer and the main
  page read horizontally in natural order (they used to read 13/9/5/1,
  14/10/6/2, ...), and any future page inherits the order for free.
  Column-wise pages (plugin UIs, arrangement) remain the open item
  for the per-page order -- that is the next release's job.

## v1.1.1 (08.12.2026)

### Removed
- the ENTIRE software turn path for the Q page: applyQ with its
  escalation ladder, the probe/verification machinery (fine grid,
  nudge, dead-window, stuck-window, wide-enum logic), the CURRENT
  TRACK selector, the BARS/PLAYHEAD pulse model and the CFG.nativeQLink
  switch. The native Q-Link CC binding (v1.1.0) is the ONLY turn path:
  on the Q page a bound CC 10/11 is consumed by the binding alone --
  HandleMIDICC only meters it (the rotation meter), marks the ring
  fresh (qevAt) and remembers the turned slot for the title. There is
  no fallback: on a device without mappings.controlSurface.qlinks the
  Q-page encoders do nothing (the script logs a hint on page entry).
  Roll back to the legacy branch or the v1.1.0 tag for the dual-mode
  script.
- the tests for the removed path were replaced by native-binding tests:
  binding lifecycle (page entry/exit, unload), rollback on a failed
  mapping call, bound turns never calling Touch/Twist/SetValue/
  SetPosition, dead 14-bit pair turns on the Q page, and the rotation
  meter sums (tests/test_mpc.lua against a new qlinks mock in
  tests/mock_mpc.lua).

### Changed
- nothing user-visible beyond the removal: pushes (boolean toggle,
  AUTO SCROLL), the readback (ring, texts, full streams) and the whole
  track-page software path are unchanged. The ring for Bar-style
  parameters now comes from the text-change poll alone.

## v1.1.0

> **FIRMWARE PAIRING:** the E16-side qd clamp below is part of this
> script's scene (script/e16mixer.lua) and ships with it -- no new
> e16-launcher build required. Deploy the scene together with the MPC
> script; on an older scene a fast spin can wrap the lo byte into the
> opposite direction.

### Added
- NATIVE Q-LINK CC BINDING (the new default set path): with
  CFG.nativeQLink = true the 16 Q-page turns are applied by the MPC
  engine itself via mappings.controlSurface.qlinks:
  AddInfiniteCCToQLink binds encoder k's value-lo CC (channel k,
  CC 11) to the Q-Link slot the E16 ring displays (QROT). Field-proven
  on the Live III (08.12., five probe runs plus a full field check):
  the MPC decodes the byte as a signed delta (1..63 cw, 65..127 ccw,
  64 neutral, 1:1 on the slot scale), min/max/enum/boolean handling
  comes from the engine (direct feel, no popup gating), and a bound CC
  still reaches HandleMIDICC -- so applyQ is suppressed for all
  encoders while the binding is up (double apply would move the
  parameter twice). The binding follows the page: bound on entering
  the Q page, unbound on leaving it and on unload; the track pages
  keep their software path untouched. Fine turns: press-and-turn sends
  1 instead of 8 units per detent (the finest resolution the native
  path offers). NO SetQLinkFineAdjust or SetInfiniteCCMagnitude calls:
  their defaults are the working configuration (probes showed extra
  calls break ccw). Set CFG.nativeQLink = false to return to the pure
  software path.
- E16 scene qd clamp (script/e16mixer.lua): on the Q page the
  accumulated turn is sent in chunks of at most 63 units, the
  remainder goes out on the next tick. Without the clamp a fast spin
  wraps the lo byte into the opposite direction (qd = +80 arrives as
  -48); with it every turn reaches the MPC with its sign intact. Also
  skips neutral (d = 0) sends, which frees wire budget.
- E16 scene rotation mapping (script/e16mixer.lua): one full rotation
  of an encoder (36 detents, launcher-documented) now sweeps exactly
  the whole 128-unit native range -- 128/36 units per detent, kept in
  a 1/36-unit accumulator so no fractional distance is lost (the old
  mapping was 8 units per detent, ~2.25 rotations per sweep). Fine
  turns (press-and-turn) stay at 1 unit per detent, the finest
  resolution; the 128/36 geometry matches the software path's
  field-validated QSTEPS = 36 feel (about 2.8% per detent).

### Changed
- The software Q-Link path (applyQ with its escalation, clamping
  and probe ladder) is now a FALLBACK, reached only via
  CFG.nativeQLink = false. The plan for v1.1.1 is to remove the
  software path (and the probe machinery) from the codebase
  entirely; a `legacy` branch keeps the last state where both
  modes coexist.

## v1.0.3

> **REQUIRES A NEWER E16 FIRMWARE than v1.0.2:** flash the matching
> e16-launcher build (the V118 day-4 patch, 24-char title cap) BEFORE
> installing this script. On the v1.0.2 launcher (20-char cap) the
> script still runs, but titles between 21 and 24 chars are clipped
> early; on the stock launcher (15-char cap, throws at 16+) the title
> row freezes at its last fitting paint.

### Changed
- Title cap 20 -> 24 (V118 day-4, in the e16-sdk-examples repo): the
  display measures 128 px at 5.5 px per proportional char (8 chars =
  44 px, verified against the font table), so ~23 chars fit whole --
  the cap moves to 24 and a wide 24-char title may lose a few pixels
  at the right edge (measured, accepted; the alternative, 23, was
  rejected). Same places as v1.0.2's patch: rt_api_out.c
  l_page_setTitle clips at 24 into buf[25], port_e16.c/port_host.c
  g_title[25], screen.c title_bar draws n=24, out_spec.lua expects
  #rt.title() == 24. The mixer script's title budget moved with it
  (e16mixer.lua: m = 24 - #vv - 1, final sub(s, 1, 24), the value
  keeps priority). DEPLOY ORDER unchanged: flash the patched firmware
  FIRST, then the script -- the budget is only exact on the new
  firmware.

## v1.0.2

The MPC boot log identifies this build as
`mixer v2.0 V118 (protocol v3, CC only)`.

### Added
- E16 firmware patch (V118, in the e16-sdk-examples repo): the title bar
  takes 20 characters instead of 15, LONGER TITLES CLIP instead of throwing
  (a throw repeated every update tick froze the title row), and the
  ALIGNMENT is script-configurable via the new page.setTitleAlign("left"
  / "center" / "right") -- the default stays the stock CENTER, the mixer
  opts into LEFT (src/ui/screen.c title_bar, src/rt/rt_api_out.c
  l_page_setTitle/l_page_setTitleAlign, src/port_e16.c g_title[21] +
  align state, test/host/port_host.c and test/rt/out_spec.lua kept in
  sync). The 128-px display fits ~21 proportional chars; anything past
  20 clips cleanly at the screen edge. The mixer script's title budget
  moved with it (e16mixer.lua: 20, the value keeps priority, the name
  is trimmed): "CurT 14 LushBassG" now fits whole. DEPLOY ORDER: flash
  the patched firmware FIRST, then the script -- on the old launcher a
  16+ char setTitle throws and the title row freezes at its last
  fitting paint.

### Fixed
- BARS wound one bar per detent and flashed the ring (V118, 08:54 field
  log): BARS IS the sequence length (the value text "Bar: n" is the
  length itself, no lag to compensate) -- so a slow single detent keeps
  the fine ONE-bar step, but a fast window (two detents or more in the
  5-tick account) goes COARSE: ceil(L/36) bars per detent, one
  revolution spans the whole current length, shrinking as L shrinks.
  Winding 1489 bars down one bar at a time was useless. The ring no
  longer derives its share from the bar number -- (b-1)/127 ran past
  FULL at Bar 128+ and clamped to FULL, so the ring flashed between full
  and its own local value on every detent; all ring writers (detent,
  settle, sweep, poll text) now show the ABSOLUTE share bar/12600
  instead. The cap is the MPC's real BARS
  maximum, 12600 (the ring share scales with it).
- the title lagged the encoder text by up to 200 ms mid-turn (V118,
  day-3): the 4-char value text rides every detent, but the full value
  stream -- the E16 title's source -- was rate-limited to one send per
  200 ms per slot, so during a turn the title kept showing the OLD
  value (the E16's anti-flutter hold bridged the gap with it). Our OWN
  display texts (detent, settle, toggle, selector, poll push) now
  bypass the rate limit; the wire rules stay (lone stream on a
  drip-free tick, queue flush within a tick or two), so the title
  tracks the encoder text generically.
- BARS detent display got clobbered by the lagged MPC text (V118, day-3
  test run): pollQ's generic text push overwrote the fresh detent
  display one tick after every detent -- the title flipped back to the
  old bar and the ring to its share, the two new BARS tests caught it
  (165 vs 164, "127" vs "126"). The anchored detent path now holds the
  display for 40 ticks after each detent; the settle branch re-anchors
  on the truth once the knob rests.
- BARS title flashed "Bar: 126" during a turn and showed only "126"
  after it (V118, day-3 field log): the 4-char text carries the bare
  number (valtext strips the prefix) but the full value stream -- the
  E16 title's source, it has priority -- carried the whole display text
  "Bar: n", so the title flipped between the two on every detent. The
  stream now strips a "Bar: n" text to its number too: one text during
  the turn and after it, no flicker.
- BARS ring showed 100% at the very start (V118, 09:00 field log): the
  SWEEP pass (readQ's full read at page entry / bank switch) still
  positioned a "Bar: n" text with the old (n-1)/127 share -- at Bar 126
  that is 125/127 ~= 98%, a nearly full ring. The sweep now shows the
  same absolute share of 12600 (~1% at Bar 126) that the detent and the
  settle show.
- BARS caged below the sequence's next bar (V118, three field logs: 13:47
  at Bar 1489, 13:56 cap floored at the anchor, 08:51 at a short Bar 126
  anchor): the bar-parameter engage capped its SetValue scale -- first
  at 127 flat (at Bar 1489 the very first detent clamped its target from
  1488 down to 127, the knob caged, every upward detent a silent noop),
  then at max(999, anchor) which locked out the very next bar of the
  long sequence, then -- day two -- 127 again at a SHORT Bar 126 anchor:
  the knob climbed to Bar 127 and noop'd one bar short of growing the
  sequence. A bar parameter must always be able to climb PAST its anchor
  (the value IS the sequence's length/position and grows beyond the
  settled read): the cap is now only an absurd 9999 guard, the anchor is
  the real boundary -- the MPC clamps at its own limit, the text stays
  there, the target pins to it and the noop settles after two in-flight
  credits. The E16 ring share caps at FULL (at Bar 1489 the old /127
  pushed the ring past the last LED). Boot string now reads V118 so the
  on-device version is identifiable in the boot log.
- E16 title flicker on every detent (V118, the price of the left-aligned
  title bar): a label CC used to WIPE the cached full value text on the
  spot, and the label lands ~20-60 ms before the turn's own full-value
  stream -- so the title flashed the 4-char cut ("Sub1", "4:2 ") on
  every single detent before the stream healed it. The full text is now
  held PROVISIONAL for 40 ticks (800 ms) after a label change
  (e16mixer.lua valfullExp): the turn's stream confirms it within a few
  ticks, and only a stream that never comes expires the hold so the
  fresh cut takes over (the old stale guard's job, just delayed).
  Applies to every slot: selector, playhead, values.

## v1.0.1

The MPC boot log identifies this build as
`mixer v2.0 V116 (protocol v3, CC only)`.

### Fixed
- E16 title waiver needed an ARRIVED empty full name (V117, found by
  the first real test_e16 run): V115's selector waiver fired on a
  MISSING full-name stream too (nil), so a garbled full value could
  override the fresh cut before the sweep ever pushed the name
  ("ONESHOT" overrode the cut "ONE-" whose hyphen never made it onto
  the wire). nil (stream never arrived) keeps the stale guard, ""
  (the MPC deliberately sent an empty name, the selector's marker)
  keeps the waiver. The E16 script must be redeployed with this.
- first-nudge value loss on a frozen fine grid (V116, found by the
  first real CI run): a frozen run's FIRST dead window seeded the
  lost-detent counter (qfzA) empty, so the first SetPosition nudge
  restored one value short -- 3 of 4 lost values (and 6 of 8 on a
  coalesced two-detent window, the 19:36 fast-turn case). The run-
  start window is dead too: its twist was dropped along with the
  read, so it counts like every other frozen window. A landing
  keeps seeding the same way; native delivery that only lagged
  proves itself in the very next moved window, which resets the
  whole run anyway.
- offline test suite (7 fails, first real lua5.4 run ever): both
  selector rest tests sat through 210 quiet ticks without an E16
  heartbeat, so the link hit its 150-tick timeout mid-rest, pollQ
  stopped and every later detent was ignored -- the tests now
  heartbeat through the rest like the device does. The poison test
  expected "Return 2" one cell below the first master pair, the
  16-track prior's numbering -- on the 14-track lattice that cell
  is "Return 4". The nudge asserts print their real values on
  failure now. The recalibration, walk and playhead suites were
  green on their first real run.
- CURRENT TRACK "n name" titles and compact encoder tokens (V115):
  the user: "die echten tracks dürfen gerne nicht nur track 1 heißen
  sondern '1 name', etc. und am encoder darf gerne statt Trk gerne
  T1 usw und Sub1 usw und Ret1 usw und Out1 usw stehen". A track
  cell's title now reads "n name" (its 1-based channel number and
  its REAL name read from the mixer's track list, "1 Drums"), the
  class labels stay ("Submix 1", "Return 1", "Master 1/2",
  "Out 31/32"); the 4-char encoder slot carries a compact channel
  TOKEN ("T1".."T14", "Sub1".."Sub8", "Ret1".."Ret4", "Out1".."Out9",
  "O10".."O16" -- "Out10" would not fit the 4 characters -- and
  "Main" for the top out pair). A token is a compact form of the
  label, never its prefix, so the E16 (V115) waives its
  prefix-agreement guard for selector slots (they identify
  themselves with an empty full name and a real 4-char parameter
  label; a name-less parameter has neither and keeps the stale
  guard): the title keeps the whole display name ("CurT 1 Drums",
  "CurT Submix 1") next to the encoder's token. The qselN name
  cache is gone entirely -- curTLabel reads a track's real name
  from the track list itself, the MPC's channel texts feed only the
  recalibration; a selector's full value keeps its separating space
  when it overflows ("14 LushBassGit" -> "14 LushBassG", never the
  glued "14LushBassG"). Both devices deploy: the MPC script
  (build_sign.sh) AND the E16 script (the guard waiver lives in
  e16mixer.lua).
- CURRENT TRACK title and slot texts (V114): the 12:11 field log
  showed "Cur Track 1" in the E16 title while the channel was
  Submix 1 (the user: "im titel soll nicht track1 sondern submix1,
  return1 bzw. master 1/2 stehen"). The MPC's own Q-Link text was
  correct all along; the two display bugs were ours: (1) valtext
  squeezes a value text to its trailing number ("Submix 1" -> "1",
  "Master 1/2" -> "2"), and the E16 title drops the full value as
  soon as its 4-char cut disagrees with it, so only track names
  (no number inside) survived. A selector cell's 4-char slot now
  carries a PREFIX of its label ("Subm", "Mast"), and the title
  keeps the whole class text; (2) the title's name part said
  "Cur Track", the parameter's noise on top of the channel it just
  landed on. The full name stream pushes EMPTY for a selector slot,
  the E16 falls back to the tight 4-char label: the title reads
  "CurT Submix 1". The master pairs are now titled "Master p/q"
  (was "USB Out p/q"). Hardening: a selector slot never adopts the
  MPC's channel text for its display (the masters report
  "Out 1/2"/"USBOut21/22", which would flip the title one second
  after every detent), only TRACK cells cache the MPC's text as
  their display name (the track's real name), and an external
  selection on the MPC screen pushes the cell's own label at the
  quiet re-anchor instead of waiting for the next detent.
- CURRENT TRACK channel count and top (V113): the 12:01 field log
  proved the V112 slot-existence count wrong — the empty
  normalTracks slots EXIST as objects with a Name property (the count
  said 16 tracks = 44 channels while the user's mixer really has 14 = 43,
  his report: only the track titles were right, submixes/returns/
  masters sat 2 askew) — and the channel list has one more member:
  the MAIN out pair above the 16 masters ("Out 31/32 <none>",
  reached at the knob's top). So cmax = track count + 28, the
  prior counts only the normalTracks slots whose name has a
  non-space character, and the MPC's own channel texts RECALIBRATE
  the count at the quiet re-anchor: a settled "Submix 3" at read 48
  pins 14 tracks (tracks = (28r − 127d)/(127 − r), d = k−1 submix k,
  k+7 return k, m+11 master m), a "recalibrated N mixer channels"
  log states it, and the main out's label is "Out 31/32" — the top
  is reachable and titled for the first time (the V94-era clamp at
  32 was exactly this top cell of a 4-track project: 4 + 28 + 1 = 33
  cells).
- Fine-grid Q-Links (e.g. Cur TRACK on the MPC main screen, 32 tracks in
  4-position buckets): a dead verification window is readback lag there,
  not a lost detent — one detent always crosses one bucket. The step
  escalation (which jumped three tracks per click) and the absolute-mode
  latch (which then needed four detents per track) are suppressed once the
  position lattice is confirmed from three observed changes; a confirmed
  grid also leaves a wrongly latched absolute mode again.
- Narrow-value protection no longer waits for the 3-observation lattice
  confirm: the 19:09 field log showed the confirm alone is too fragile —
  the read stalls broke the observation run while the parameter kept
  turning, the dead windows ran the raw escalation, and the absolute mode
  engaged on Cur TRACK, whose SetValue is the 0-based lattice index
  (cell N = MPC track N+1; SetValue(4) → MPC track 5 = pos 15,
  SetValue(39) clamped at the lattice top = "Out 31/32"
  within three clicks). Every observed value-text change now feeds the
  measured ring travel (qsnap, minimum of all observations, so a constant
  read lag cannot poison it); any slot whose smallest measured value
  travel is under the 2-detent gate freezes from the first measured value
  on — one detent per click, SetPosition nudges after four frozen windows,
  never an escalation. The generic absolute-mode switch additionally
  excludes such slots as a belt (any path that still reaches 9x).
- Frozen-read nudge ladder: the 19:25 field log showed Cur TRACK drops
  every upward write (Twist of any size and SetPosition alike) while
  downward ones apply instantly, so a read-anchored nudge can retry the
  same target forever. The first two nudges stay idempotent (a transient
  freeze still heals with one value), then the target escalates one
  value per failure up to four (an undershooting compressed lattice
  still crosses the next bucket), and after six failed nudges the
  writes are dead for good — the nudging pauses with a single log hint
  ("the MPC ignores writes here, the native knob still moves it").
  Any real move re-arms the ladder; a bank change resets it.
  V97 sharpens the target itself: Cur TRACK quantizes SetPosition and
  no-ops a set that lands back in the CURRENT value cell (3.00 and
  7.00 from "Ganzes Stuck" no-oped, 4.00 from "Nouvel reg" landed
  "Ganzes Stuck" twice), and the value reads sit one position under
  their cell start — so every nudge now overshoots the next value by
  one position, which crosses the cell boundary from any target while
  staying invisible on continuous parameters. A multi-detent window
  also scales its nudge with the lost detents (four dropped detents
  set four values), so fast turning climbs instead of crawling — the
  19:36 field log showed the one-value nudge reached roughly one
  value per four windows at best, too slow to climb in practice.
  V98 corrects two field-log flaws of that target (19:40): a DOWN
  nudge must stop one position short of the previous read, not one
  past it (x - gr - 129 wrote 3.00 from pos 7, which floors into
  "Nouvel reg" — a single down click jumped two tracks down to
  track 1), and the span must come from qfmx, the largest spacing
  any lattice confirm ever measured — a span measured on the
  compressed range end (the 0 <-> 3 edge travels 387 while the
  interior travels 516) made every interior one-value nudge no-op,
  leaving one value per three nudge windows. V99 widens that second
  fix: the lattice confirm alone never fired in the field (19:50:
  the lagging value text cancels the observation feeds), so qfmx
  stayed nil and the min-fed qsnap (387 from the range end) kept
  poisoning every interior nudge — 7.00 no-oped twice from
  "Ganzes Stuck" and only the lv2 escalation crossed, one value
  per three nudge windows. qfmx is now fed in parallel to every
  qsnap feed, capped at 1.5 x qsnap so a coalesced double jump
  can never inflate it: the session's own descent (or the first
  landed nudge) teaches the interior span 516, and every lv1
  nudge crosses from any read. V100 widens the nudge itself: the 19:56
  field log showed every V99 nudge landed (5.00/8.00/12.00/16.00/20.00
  each +1 value, no reversion) but the read only shows a landing 1-3 s
  later, and the nudge carried just the LAST window's detents — so
  single-click turning delivered one value per four clicks at any
  pace. The nudge now restores EVERY detent the frozen run lost:
  each frozen window accumulates its dropped detents (qfzA), the
  nudge consumes the whole count in one SetPosition, and a landing
  re-seeds it with the landing window's own dropped twist — one
  value per click on average, at any turning speed, on any slot
  whose twists actually land (a native move clears the count, so
  lagging slots never double-deliver). V101 replaces the chase on
  CURRENT TRACK altogether: the 20:07 field log proved the
  mechanism (the accumulated nudges 13/17/33 all landed, 0 ->
  Submix 4) but also its ceiling — the MPC drops whole bursts of
  upward twists there while downward ones land instantly, the
  read trails by seconds and flickers mid-burst, and ~22 turned
  detents delivered 8 values. CURRENT TRACK's SetValue is the lattice
  index though (0-based: cell N = MPC track N+1), so
  the knob becomes an absolute selector: no twist is forwarded at
  all, every detent steps a shadow cell (33 cells: read 0, then 3,
  7, 11, ..., 4*cell - 1), the E16 shows the target track at once,
  and ONE SetValue lands it ~250 ms after the turn rests. Open
  loop, no escalation, no absolute mode; a long-quiet read
  re-anchors the shadow so an external selection on the MPC
  screen always wins, and cell 0 goes through SetPosition 0
  (SetValue(0) is unprobed, sets always landed). The fine-grid
  nudge machinery stays for every other narrow parameter. V102
  fixes the selector's "sometimes a cell is skipped" (field
  report): the shadow re-anchored on the read already 2 s into a
  rest, right inside the read's 1-3 s landing lag — a short
  pause yanked the shadow back to the OLD cell and the next
  detent landed from the wrong base. The shadow now anchors on
  the read only at the first turn and after a bank change; the
  quiet-time re-anchor (5 s, settled truth) is the poll loop's
  job alone, so the last written target is always the base of
  the next turn.
- Fine-grid freeze recovery: when the readback stays frozen for four
  consecutive dead windows the twists are being dropped (18:46 field log
  — Cur TRACK hung at "Ganzes Stuck" for ten-plus clicks). Sets still
  apply while twists are dropped (both SetPosition probes moved the
  parameter instantly), so the slot nudges exactly one value in the turn
  direction via SetPosition, read-anchored and idempotent, and the step
  never leaves one detent. The grid itself stays: V93 dropped it and
  escalated instead, which the 18:56 field log rejected — transient
  freezes hit that threshold constantly, the 3x twists jumped values,
  and the recovery path reached the absolute mode, whose SetValue does
  not even use position semantics on Cur TRACK (SetValue(32) jumped to
  Out 31/32 at the lattice top). The fine grid also survives a visit to a range
  end now: the value lattice compresses there (3 -> 0 -> 3 is spacing
  3, not 4), which used to clear the grid and open the same poison
  absolute-mode path. The nudge itself learns two guards in V103: the
  09:32 field log showed the PLAYHEAD read creeping one position
  behind its own clock while every write landed, the creep confirmed
  a bogus "fine grid" (129 ring units) off slow turning, and the first
  fast coalesced burst stalled the read long enough for the
  accumulated nudge to throw the playhead bars past the knob while
  its twists were delivering fine. A PLAYHEAD slot never counts a
  frozen window now, and a value-text change re-arms the frozen run
  everywhere: a delivering parameter (its texts change) can never
  fire a stale accumulated nudge, while a true Cur TRACK drop keeps
  its behaviour (its texts freeze for the whole dropped burst). V104
  completes the playhead: its twist goes through RAW, because the
  read counts bars while the twist scale is 3.53 units per bar -- the
  read-clamped target shrank the down twist to zero near the sequence
  floor (09:47: -3.53, -3.0, -2.0, -1.0, -1.0, 0.0) and the scrub
  decelerated and died mid-bar at 1:4:72 while the knob kept turning.
  The MPC's own handler clamps at the sequence ends; every parameter
  whose read is its value keeps the clamp. V105 tunes the feel: one
  revolution spans the whole sequence (one twist of mx/nst units moves
  the playhead exactly one bar, field-proven and linear, so the generic
  step crossed only 36 of the 128 bars per revolution and a full pass
  needed 3.5 revolutions; the playhead step is (mx + 1)/36 bars per
  detent now), and the bank-change sweep sets the playhead's scale at
  once (its read IS one position per bar): the undetected-scale mapping
  rendered bar 2 as a 100% ring flash on the first bars. V106 corrects
  the step's premise: the MPC scales the playhead's twist unit with the
  sequence length S (v units move v*1296/(127*S) bars -- the 10:02 log
  at BARS 126: 12.54 units = 1.016 bars, one fine detent 1.568 units =
  48 ticks), so V104's 3.53 fit only a 36-bar and V105's 12.54 only a
  128-bar sequence; both felt like one bar per detent because the
  sequences grew by the same factor as the step, and V105's "one
  revolution spans the whole sequence" changed nothing in feel. The
  step reads S live from the loop model now (fallback 128 bars): one
  bar per detent at ANY sequence length. And fine detents stop on
  whole beats: the old fixed step/8 walked the playhead in 48-tick
  half-beat steps, so a scrub that landed mid-beat could never reach a
  beat boundary again. One fine detent parses the settled
  [bar : beat : tick] value text and moves exactly one beat in the turn
  direction -- a start mid-beat first snaps to the boundary -- while an
  unparsable text keeps the old fixed fallback. V107 corrects the law's
  unit: the 10:22 field log (a 1489-bar sequence) showed the twist moves
  READ POSITIONS, not bars -- v units move v*1296/(127*S) positions and
  the 0..127 read spans max(S,128) bars: the 128-bar timeline 1:1 on
  short sequences, the WHOLE sequence beyond (position 127 sat at bar
  1489). So V104's 3.53 fit only 36-bar reads, V105's 12.54 only 128-bar
  reads, and V106's bar-scaled step turned one detent into ~41 bars on
  the long read. The step is mx/nst positions per detent again (one
  revolution spans the whole read at ANY sequence length, like every
  other parameter; the unit 127*S/1296 reads S live, fallback 128), and
  the beat snap twists with the ONE-BAR unit 127*min(S,128)/1296, so a
  fine detent still crosses exactly one beat even on the long read
  where V106's S-scaled step jumped ~11 beats per fine detent. V108
  corrects the unit again, from the 10:39 field log (the 1489-bar
  sequence): the device has a TWIST FLOOR -- one unit moves
  max(24, 1296*384/(127*S)) ticks, the S-scaled unit up to ~163 bars and
  1/16 bar (24 ticks) beyond, so a bar costs min(127*S/1296, 16) units.
  V107's one-bar 12.54 moved only ~75 of the 96 beat ticks there and
  the fine detents stopped on [x : y : 24] every other click (two
  detents per beat), while the coarse 514.75 made 12,360 instead of
  15,883 ticks per detent (48 detents per pass). The step counts WHOLE
  BARS again -- max(S, mx+1)/nst per detent in that unit, one
  revolution spans the whole read exactly (the 36th detent clamps at
  the end) -- and the beat snap twists INTEGER units on the capped
  scale: one beat is exactly 4 units, a mid-beat snap 1 to 3, so every
  fine detent lands on a whole beat at ANY sequence length. V109
  corrects the law one final time, from the 10:50 and 10:51 field logs
  (BARS 126 and 1489 in one session): the S-scaled unit and the
  163-bar floor of V104-V108 were analysis artifacts -- ONE twist unit
  is a flat 24 ticks = 1/16 bar at EVERY sequence length (the 43.9012
  coarse at BARS 126 moved 1,056 ticks = 44 units, the 661.78 coarse at
  BARS 1489 moved 15,888 ticks = 662 units), and the read spans the
  SEQUENCE itself (position 127 = [S:4:72] at BARS 126 too), not the
  128-bar timeline. The step counts sequence bars in that flat unit --
  ceil(S*16/nst) INTEGER units per detent (the device rounds twists to
  whole units, an integer step never gets rounded): BARS 36 = 16 units
  = one bar per detent (the original feel), BARS 126 = 56, BARS 1489 =
  662 (identical to the verified field behaviour). The beat snap twists
  with the same flat unit: dtk/24 is always an INTEGER 1..4 (one beat =
  exactly 4 units), so a mid-beat snap never rounds again -- V108's
  S-scaled beat (3.0868) landed on 3 device units = 72 ticks and the
  fine detents stuck on [x : y : 24].
- Fine-grid diagnostics now report the true unit: ring units and detents
  per value ("fine grid (516.0 ring units, 1.1 detents per value)")
  instead of the misleading "positions per value" (516 was the 14-bit ring
  travel of one Cur TRACK bucket, not MPC positions).
- CURRENT TRACK selector (V112): the 11:50 field log rewrote the lattice
  model — the parameter walks the WHOLE mixer channel list: the
  sequence's tracks, then 8 submixes, 4 return tracks, 16 master
  buses (SetValue(14) = "Submix 1" with 14 tracks, SetValue(25) =
  "Return 4", SetValue(32) = "USBOut13/14", the top "Out 31/32" =
  master 16), value N = mixer channel N+1, and the read is
  v * 127 / cmax with cmax = channel count - 1. The V94-era "4
  positions per value, clamp at 32" was an artifact of that day's
  channel count (5 tracks + 28 = 33 values, 127/32 rounds to 4), not
  a constant — which is why the anchor sat two cells off. The channel
  count is now derived at the anchor from the sequence's existing
  normalTracks slots (up to 16, longer sequences undercount) plus the
  fixed 8 + 4 + 16, and the debug log states it ("42 mixer channels,
  cell N from read R"). The title labels name the channel class —
  "Trk n", "Submix n", "Return n", "USB Out p/q" (master m = USB pair
  2m-1/2m) — instead of counting everything as tracks (the user's
  explicit request), so "Trk -1"/"Trk 0" can no longer appear. The
  V111 two-detents-per-track carry is gone again ("war auch nicht
  so"): one detent = one channel, the ends clamp and the wall eats
  nothing. The bottom stays cell 0 = mixer channel 1 = track 1
  through SetPosition 0, the top (master 16, "USB Out 31/32") is
  reachable for the first time — V111's fixed clamp at 32 cut the
  channel list short of its end.
- CURRENT TRACK title numbering and stepping (V111): the 11:38 field log
  proved the selector's lattice is 0-BASED: cell N = MPC track N+1
  (V110's clamp at cell 1 made the bottom MPC track 2 and cut track 1
  off), value 0 IS track 1 (its text "Drums" was track 1's name, not a
  special state; the V94-era "SetValue = 1-based track" was a mislabel
  the position evidence could never distinguish). Behaviour is back to
  the proven V109 one (cells 0..32, cell 0 through SetPosition 0), the
  title shows cell + 1 = the MPC's own 1-based track number (the 11:28
  log showed the old title one off the MPC's numbering), and TWO
  detents now step ONE track: the detents bank in a carry, only whole
  pairs move the cell, so a single stray detent never selects anything;
  a wall clamp drops the carry so the way back needs no burn-down.
- Wide-item Q-Links (e.g. Cab IR): a single detent now moves exactly one
  value. The item width is measured from the first escalated move and then
  spent directly per click (1 click = 1 value, no dead detents); until the
  width is known a bounded step ladder bridges the gap. Multi-detent events
  stay raw, narrow enums and continuous parameters are untouched.
- Amp/Cab Pack Next: treated as the momentary trigger it is. One detent fires
  one pack advance, both directions; no step escalation over the always-dead
  readback, no absolute-mode switch, no SetValue probe dance.
- Idle log/wire spam: the 2.5 s heal sweep no longer re-sends the last turned
  slot's full value/name/text streams in idle forever ("full value SENT"
  every 2.5 s without any interaction).
- Boolean display text now matches the MPC's own casing ("On"/"Off"), which
  also ends the duplicate text push after a deliberate turn or push.
- Range-end log noise: a wide-item single twisted into a wall no longer
  claims "one click, one value" with Twist 0.0.

### Removed
- QWATCH field diagnostics (native Q-Link API dumps), the "Q turn arrived"
  arrival log and the popup-block log: the plugin-parameter write path
  exists, the evidence phase is over.

## v1.0.0

First public release. The MPC boot log identifies this build as
`mixer v2.0 V90 (protocol v3, CC only)`.

### Added
- 8-page mixer remote on the OXI E16: volume, pan and sends 1-4 for all 16
  tracks, with MPC fader-law value labels and `L50 ... C ... R50` pan labels.
- CC-only wire protocol v3 over 16+1 MIDI channels; 20 ms tick loops on both
  sides, MPC-side drip sweep (one slot per tick, ~320 ms per full page).
- Q-Link page: full range per turn, press+turn fine mode (1/8), push toggles
  booleans, enum cycling with a probe ladder for parameters that ignore writes.
- Thematic Q-Link colours: name-word grouping into a fixed 12-colour palette,
  assigned in first-appearance order, collision-free per page.
- Per-LED RGB ring renderer (`ring.*`): value arcs in the track/parameter
  colour, dim zero mark, bipolar pan ring, red overload flashes, dark rings
  for unassigned Q-Links.
- E16 display model: 4-character slot labels, rate-limited 12-char
  full-name/full-value transport, compact title line within the 15-character
  title budget.
- EV MODE gate with 3-click hysteresis (DADSR / LOOP / ONE-SHOT).
- Enum-safe Q-Link steps: a snapping (enum) parameter never escalates its
  step (qsnap detector) — one detent stays one value even when the MPC
  reports the new position late or drops the detent mid-update.
- Offline test suite: block balance, static contract checks, behaviour tests
  against mocked MPC and e16-launcher APIs; CI runs all of it.
- Ready-to-install release bundle: every GitHub release is a single
  `oxie16-vX.Y.Z.zip` whose root holds only the three install files —
  the pre-signed MPC pair (minified `OXIE16.lua` + signed `.ini`) and the
  E16 script — while the readable source and all docs sit in a `docs/`
  subfolder. No build or signing step for users.

### Known issues
- See docs/LIMITATIONS.md; findings pending device evidence carry `[p?]`
  tags and are not treated as fixed.
