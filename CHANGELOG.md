# Changelog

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
