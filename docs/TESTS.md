# The offline test suite

Three layers guard the two Lua scripts, all runnable **without any hardware**
(the mock harness replaces the MPC and e16-launcher APIs):

| Layer | What | Tool | Runtime |
|---|---|---|---|
| 1 | Block balance: function+if+do == end after comment/string strip | `scripts/check-balance.sh` | bash |
| 2 | Static contracts: wire constants, Q-table coverage, the bare-q scope class, chunk locals, no io/os/require | `tests/static_check.py` | python3 |
| 3 | Behaviour through the public callbacks against mocked APIs | `tests/test_mpc.lua`, `tests/test_e16.lua` | lua5.4 |

Layer 3 executes `readQ` and the whole public surface with mock Q-Links —
the code path where a bare `q` that resolves to a global crashes with
"attempt to index a function value".

## What can be tested offline, and what cannot

**Offline:** everything that is our own logic — the CC wire encoding on both
sides, the drip pacing, the thematic colour grouping, the
ring window maths, the title name/value rules,
unassigned-slot gating, boolean toggle and enum guards, input
validation, heartbeat/timeout behaviour.

**Only the hardware can prove:** real API semantics (GetPosition lag, the
q:Twist clamp corruption, per-parameter write inconsistency, popup crashes,
port binding), OLED rendering, encoder feel, the 20 ms tick actually firing,
USB re-enumeration. The mocks prove our logic, not the API contract.

## Verification status (honest)

* Layers 1 and 2 are **executed and verified**:
  * `check-balance.sh` on both scripts: MPC 78+225+43=346, E16 25+76+12=113,
    diff 0; a deliberately broken file fails with exit 1. The script is a
    char-wise awk tokenizer that strips comments AND strings, exactly like
    static_check.py's independent balance checker.
  * A full stream may only leave on an empty wire (wireCC == 0, the count of
    sends since the current tick or MIDI callback began); rate-limited or
    blocked sends self-pend and the tick loop flushes them lone.
  * The frontmatter guard passes on both shapes (plain repo files and
    frontmatter copies).
  * `static_check.py`: all checks pass on the current scripts. Five targeted
    mutations were caught as failures: a deleted `local q = ql(i)` in
    readQ's second loop, a Q-field typo, a bare legacy array, a missing
    `end`, and an E16 GAIN drift.
* Layer 3 is **traced line-by-line against the script sources** (every
  expected CC, byte and LED window was computed from the code, not guessed)
  and the block balance of every test file itself is verified. It runs in
  CI on every push.

## Repo layout

```
├── src/OXIE16.lua                  ← MPC script
├── script/e16mixer.lua             ← E16 script
├── scripts/check-balance.sh         ← layer 1 (see docs/DEPLOY_TOOLCHAIN.md)
├── tests/
│   ├── harness.lua                 ← runner, sandbox env loader, asserts
│   ├── mock_mpc.lua                ← mpc.*, S.midiOut/mappings/timer mocks
│   ├── mock_e16.lua                ← midi/controller/page/ring/... mocks
│   ├── test_mpc.lua                ← behaviour tests for OXIE16.lua
│   ├── test_e16.lua                ← behaviour tests for the E16 script
│   ├── static_check.py             ← layer 2
│   └── run_tests.sh                ← all three layers, as CI runs them
└── .luacheckrc
```

## How to run

```bash
bash tests/run_tests.sh          # everything
lua5.4 tests/test_mpc.lua        # layer 3 only
lua5.4 tests/test_mixer.lua      # mixer and clips, alone and next to OXIE16
lua5.4 tests/test_ask.lua        # the question on the MPC who may open the pages
python3 tests/static_check.py src/OXIE16.lua mixer/WebMixer.lua script/e16mixer.lua
luacheck src/OXIE16.lua mixer/WebMixer.lua script/e16mixer.lua   # gate on the device scripts
```

CI: the `tests` job in `.github/workflows/ci.yml` (docs/DEPLOY_TOOLCHAIN.md)
installs `lua5.4 lua-check` via apt and runs all three layers; releases need
the tests job green.

## Layer 2: static contract checks

Catches, per file:

* **balance** — same algorithm as the bash gate, in Python (a second opinion).
* **q-scope (the bare-q class)** — a block-scoping pass resolves every *object*
  use of the identifier q (`q.TargetName`, `qval(q`, `getv(q`, `callm(q,`);
  it must resolve to a `local q =` or a parameter in scope. Resolving to the
  chunk-level scalar converter `local function q(v)` (or a global) is exactly
  "attempt to index a function value". Verified: it flags the bug when the
  local declaration is deleted, and passes on the current source.
* **Q coverage** — every `Q.<field>` used must be in the initialisation list
  (27 used / 27 initialised: the live v1.1.1 set), and no bare legacy
  parallel array (qmax[i] without the `Q.`) may survive.
* **chunk locals** — scope-aware count < 150 (API limit 200). The current
  count is 99.
* **constants** — MPC: CCHI/CCLO/CCR0/CCFLASH0/CCPAGE/CCBEAT/CCNF/CCVF/
  CCPRESS/FULL; E16: `N, FULL, NP = 16, 16383, 16`, GAIN=455 FINE=8 OWN=15
  SHOW=50, the CC literals of handleCC/sendVal/sendCC must match the MPC
  constants (protocol drift between the two files is a release blocker),
  QPAL = 12 colours, QCOL = 4 fallback colours, PNAME = 16 pages, DIM/ZDIM
  in 1..10.
* **no-io** — io./os./require/dofile must not appear (the device nils them;
  a violation is a deploy-time crash).

*Full source: `tests/static_check.py`. Until v1.4.3 this doc mirrored the
file byte-exact, which cost an md5-gated re-splice of every fence on each
change — the repo file is the single source of truth now.*


## Layer 3: the mocked behaviour tests

### tests/harness.lua

Loads a script with `load(src, name, "t", env)` into a sandbox whose `__index`
is the real stdlib and nothing else: the script can only reach what the test
provides, a missing mock is an error, never a silent pass. Provides the tiny
assert/runner framework (no external test library, plain Lua 5.3/5.4).

Full source: `tests/harness.lua` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


### tests/mock_mpc.lua

The full MPC API surface `OXIE16.lua` touches: `mpc.controlSurface.qlinks`
(property objects like the device, plus GetTargetName/GetValueString/
GetPosition/SetPosition/Touch/Twist with call counters),
`mpc.tracks.normalTracks` (properties plus SetPan/SetSend/Get* setters;
`M.new{ ntracks = N }` builds only N slots, the rest stay nil exactly
like the real mixer's unused slots — the CURRENT TRACK channel count
walks the existing ones),
`GetTrackColour`, `engineMode.CurrentPopup`, sequencer probes,
`S.midiOut.SendMIDICC` recording, `S.mappings.script.AddCCToScript`
registration capture, `S.timer`. Q-Link placement is the identity since
v1.4.0 (`M.QROT` = {0..15}, bottom-left = 0): tests address channels
directly.

Full source: `tests/mock_mpc.lua` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


### tests/mock_e16.lua

The e16-launcher surface: `ring.set/show` (a 16x16 LED grid recorder),
`leds.updateByIndex` (the fallback path), `midi.sendCC/listen`,
`controller.set/getPage`, `page.setTitle`, `slots.update`, `system`, and the
`launcher` feature flags. The script assigns its callbacks into these tables,
so the tests drive it exactly like the firmware: `midi.onCC`,
`controller.onEncoderTurn/Press/Release`, `page.onInit/onPageChange`,
`system.update`.

Full source: `tests/mock_e16.lua` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.



### tests/test_mpc.lua

Full source: `tests/test_mpc.lua` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


### tests/test_e16.lua

Full source: `tests/test_e16.lua` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


### tests/run_tests.sh

Full source: `tests/run_tests.sh` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


## luacheck

`.luacheckrc` pins the host globals per script; anything else global is the
bare-q bug class. CI runs it on the two device scripts only:
`luacheck src/OXIE16.lua script/e16mixer.lua` (the Debian/Ubuntu package is
named `lua-check`, the binary it installs is `luacheck`); the tests and mocks
are covered by static_check and the behaviour suite instead.

The `421`/`431` ignores are deliberate: every applyQ/pollQ helper binds its
qlink handle as `local q` (and the display helpers `nm`/`v`), which shadows
the chunk-level converter `q(v)` by design; static_check.py enforces the safe
side (no bare-q global fallback), so the shadowing itself is only style.
(421 = shadowing a local definition, 431 = shadowing an upvalue, per the
luacheck warnings table.)

Full source: `.luacheckrc` — the byte-exact mirror was retired in
v1.4.3; the repo file is the single source of truth now.


## Coverage map

| Test / check | Guards |
|---|---|
| registration set | protocol v3 CC map (docs/PROTOCOL.md) |
| page-1 state push (144 CCs, exact bytes) | wire encoding, track colour >> 1 || Volume pair / Pan SetPan / popup gate | write paths + L4 workaround |
| HandleMIDICC validation | input hardening |
| sweep pacing (uniform 13 CCs/tick), no stream ever rides a drip | the E16 midi-in drops burst tails |
| OSC 1/2/3 distinct, MACRO family colour | thematic grouping by name tokens |
| OPX-4 envelope page grouping | the page context digit keys the family |
| sustain vs release distinct | collision-free per-page colour assignment |
| positional colours: FM page walks the palette from light blue | first-appearance assignment from slot 2 |
| unassigned turn/push ignored | an unassigned Q-Link is fully inert |
| unassigned label 4 spaces, value 0 | sweep completeness |
| value text >= 10000 compacts (10s/10k) | a plain 4-char cut would read a tenth of the truth |
| rate-limited full value queued + flushed | a suppressed send must not lose the full text |
| value stream at CC 81..93, own guard before d1 >= 96 | CC 120..127 are MIDI channel-mode messages the chain swallows, so the terminator must live at CC 93 |
| sweep end pends the lastTurn slot's full value, flushed ALONE in an idle tick | a stream riding a drip tick loses its terminator |
| title may only use a valfull that matches the fresh 4-char cut | a stale valfull must not override the fresh cut |
| V115: a selector slot (empty full name + real 4-char parameter label) speaks its full value WITHOUT prefix agreement ("CurT Submix 1" next to the "Sub1" token); a name-less parameter (neither marker) keeps the stale guard | the selector's token is a compact form of the display name, never its prefix -- the guard waiver needs its own marker so the stale protection survives everywhere else |
| a mismatched valfull silently falls back to the fresh cut | compacted cuts (65k vs 65535) never lock the title |
| the stream escapes '-' as '_', E16 decodes 95->45; the cut CC 5..8 stays plain | the hyphen never completes in a (ch15, stream) pair |
| sweep end pends the title slot's 4-char text; flushes run ONLY in drip-free ticks, text before value, one pend per tick | a text push riding a drip tick dies, the E16 keeps a stale qt cache |
| uniform 13-CC drips for every slot; the sweep end pends text+value+NAME, flushed LONE one per drip-free tick; the name pend stays armed through sendFullName's 100-tick rate limit | a 26-CC drip loses label and text pushes, the title falls back to the page name for good |
| empty-wire rule: a stream only leaves when wireCC == 0; sendFullValue/sendFullName self-pend on a busy wire or rate block, the flush delivers them lone; the catch flood is dead (a 16-slot change tick carries 16 text pushes = 64 CCs, no streams) | a text push and a stream in one tick kill the text push |
| showErr clears shown so a transient error cannot freeze the row at ERR | the title must repaint after an error |
| title budget 15: the launcher THROWS at 16+ (rt_api_out.c, g_title[16] in port_e16.c) | the title assembly trims the NAME to 15 - #vv - 1, caps the string at 15, the fallback counter drops to 4 digits |
| EV MODE deliberate-turn gate: clicks accumulate (one click = 8 units, a fast pair coalesces into 16), only the third (24) lets one click's worth of twist through (d8 = +/-8 = one value); the 10-tick debounce is the booleans' one | a three-value enum walked by the generic step path is too fast to land on the middle value; AUTO SCROLL keeps its own two-click threshold |
| an enum never escalates: qsnap (the smallest ring travel a real value change ever moved) recognises a snapping parameter, and a lost or lagged detent retries at ONE value instead of tripling the step | field log: one click on Osc Range jumped 16' -> 2' after a lagged position report faked "no movement" — on an enum one detent IS one whole value |
| a rate-limited 16-slot text change queues 16 full values, the flush drips ONE lone stream per drip-free tick | an all-at-once flush floods the wire |
| boolean push: Twist 127, state at once | boolean toggle design |
| enum push ignored | a multi-value enum offering on/off must not toggle |
| deliberate turn + stream refill | sweep-end lone flushes |
| zero marker, 455 arc, PAN seam, flash | ring windows, ZDIM |
| unassigned slot dark | an unassigned Q-Link stays completely dark |
| title: full name+value / stale drop / empty fallback | title rules (the empty string is truthy in Lua) |
| NO MPC after 150 ticks, heartbeats | idle alarm |
| drip coalescing (2 detents, 1 pair) | one message per encoder per tick |
| OWN echo window on the value pages | echo swallow |
| push CC 127 vs fine turn | Q-page press logic |
| VOL press toggles the mute (SetMute + the boolean property, the MUTE label, the name back on unmute), a muted channel keeps the label across a page round trip and an external unmute repaints, PAN press centers the pan (SetPan 0.5, the ring push 8192), VOL B presses mute submixes and outputs, dark/popup presses are inert | the v1.4.5 value-page press |
| SND press toggles the send 0 <-> 100% (a turn to 49%, then press -> 0, -> 100%, -> 0, SetSendN counted, ring pushes 0 and 16383), SND B toggles the submix sends, the dark rows (returns/outputs) are inert | the v1.4.8 send press |
| press CC 127 on VOL A/B, PAN A/B, SND A and the PROJECT 1 Q page (v1.4.9) with the channel index; a held fine turn suppresses it; there are no dark pages left since v1.4.9 | the scene-side press routing (v1.4.5/v1.4.8/v1.4.9: every live page sends) |
| the ID FLIP (v1.4.6): the tests drive the bottom-left knob as e.id 13 (turn) / id 29 (press) throughout, press 20 (the top-right knob) sends channel index 15, channel 1's ring asserts at chain position 13 and the ring-less fallback draws chain 13 | the launcher's top-down ids vs the bottom-up channels: every turn, press, ring and label goes through FLIP/CELL, the one self-inverse table |
| Page landings stay (v1.4.6/v1.4.7, re-asserted for v1.4.9): boot setPage lands 13, knob e.id 13 (bottom-left) opens VOL A directly, e.id 16 (bottom-right) opens the Q page, e.id 11 opens PROJECT 1 (v1.4.9: it lands as a Q page, a turn sends its QDELTA pair, a press goes out), a same-page landing repaints once; a picker press opens exactly the printed page (13, then SEND 1 at page 5); CC 99 carries the landing | the page table with NO redirect: the picker's top-down print sits exactly at its top-down knob, so the label above a knob is the page it opens |
| v1.4.9: pages 11, 12 and 15 land as Q pages — the native binding stays bound on a 16 -> p switch (no removes, no duplicate adds), the landing re-sweeps the slot state, and a 14-bit pair is consumed without ever reaching the software write path | the three former spare cells are PROJECT 1/2/Track now: a regression to spare/dark behavior would silently eat three pages, and a broken isQ gate would either unbind on every page switch or reopen the software-turn path |
| v1.5.0: entering a Q page sends its mode through the bridge — 11/12/15/16 send `qlink mode` 4/12/5/15 (bridge path, symbol, shared folder and command line all asserted), a value page sends nothing, re-entering re-asserts the target | the QMODE table and the panel-cmd contract: a wrong tile number would switch the mixer to a different mode's slots, and a lost command would silently fall back to hand switching |
| v1.5.0: a missing bridge .so and a failing append never break the mixer — each logs its one hint (`bridge not found` / `panel-cmd append failed`), no `ERROR: HandleMIDICC failed` appears and the Q-page state push still runs; the loadlib lookup itself is pcall-wrapped against a missing `package` global | the deliberate degradation: the sync is an add-on, never a liability — a broken Sidekick install must degrade to exactly v1.4.9 behavior, not to error spam or a dead page switch |
| leds fallback quantisation | ring-less launcher |
| the playhead never counts a frozen read window, a text change re-arms the run | field log: a stalled read crept one position behind its own clock, the accumulated nudge threw the bars past the knob while its twists delivered fine |
| the playhead twist stays raw at the sequence floor, the step is ceil(S*16/nst) INTEGER units per detent (V109) | field log: a read-clamped target shrank the down twist near the floor and the scrub decelerated and died mid-bar while the knob kept turning |
| one revolution spans the whole playhead read at any sequence length; the read spans the SEQUENCE (position 127 = [S:4:72]) | one unit = 24 ticks = 1/16 bar at EVERY length; the S-scaled unit and the 163-bar cap of V104-V108 were analysis artifacts; BARS 36 = 16 units = one bar per detent, BARS 1489 = 662 units = the verified field behaviour |
| the playhead ring shows its true bar from the first poll | field log: with the scale undetected (mx = 1) bar 2 rendered as 100% until the detector saw p = 2 |
| playhead fine detents stop on whole beats; one fine detent = one exact beat, the snap dtk/24 is an INTEGER 1..4 at any length | field request: the fixed step/8 walked in 48-tick half-beats so a mid-beat scrub never reached a boundary; the V108 S-scaled beat (3.0868) rounded to 3 device units = 72 ticks and stuck on x:y:24 |
| the CURRENT TRACK selector walks the whole mixer channel list: no twist forwarded, ONE detent = ONE channel (the lattice spans the mixer's whole channel list: the NAMED tracks + 8 submixes + 4 returns + 16 masters + the main out pair on top = tracks + 29 channels, here 43, value N = mixer channel N+1), ONE SetValue (the 0-based lattice index) per settle; the anchor counts the named tracks and the read scale v*127/cmax (read 24 -> cell 8), the title names the channel (a track is "n name" with its REAL name from the mixer's track list, "10 TrkJ", V115; the classes stay "Submix 1" at cell 14, "Return 2", "Master 1/2", "Master 19/20" at cell 35, "Out 31/32" at the top, never "Trk 0"), and the 4-char slot carries the compact TOKEN ("T10", "Sub1", "Ret2", "Out1", "O10" -- a master from 10 on compacts, "Out10" does not fit -- and "Main" at the top; never valtext's number squeeze "1") plus the full value stream ("10 TrkJ", "Submix 1"), a burst clamps at the main-out cell 42, cell 0 = channel 1 lands via SetPosition 0, and a wall detent writes nothing | field logs: SetValue(14) = "Submix 1", SetValue(25) = "Return 4", SetValue(32) = "USBOut13/14" at 14 tracks; the log showed the top "Out 31/32 <none>" as its own channel above master 16 -- the V94-era clamp at 32 was this top cell of a 4-track project (4 + 28 + 1 = 33 cells); the V111 two-detent carry felt wrong in the field, one detent = one channel again (the user: class labels, not track counting) |
| the selector recalibrates its channel count from the MPC's own texts: 16 named mock slots anchor a WRONG 45-channel prior, the title calls channel 17 "Submix 1" while the device really sits on "Submix 3"; 5 s of quiet parse the settled class text and the read (tracks = (28r - 127d)/(127-r): "Submix 3" at read 48 -> 14 tracks), the count becomes 43, and the next detent labels channel 18 correctly as "Submix 4" | field log: the empty normalTracks slots EXIST as objects (the slot-existence count said 16 tracks = 44 channels while the user's mixer has 14 = 43), the user's report that the titles were only correct for the tracks -- the count must self-correct from the MPC's own channel names, a wrong prior can never stay wrong |
| the MPC's own master text never poisons the selector's display: cell 26 shows "Master 1/2" (class label) while the MPC's own text for the channel is "Out 1/2"; 5 s of quiet neither recalibrate anything ("Out 1/2" parses as no class) nor flip the full value off "Master 1/2" (the sweep's text adoption never shows the MPC's text for a selector slot), and after leaving and returning to the cell the detent still labels it "Master 1/2" (V115 removed the name cache entirely -- a track's real name is read from the mixer's track list itself, the MPC's texts feed only the recalibration) | field log: the MPC's master texts are "Out 1/2"/"USBOut21/22" (correct for the MPC, the user: the MPC's own Q-Link text is correct), but the E16 title must keep OUR class label -- the adoption and the quiet name cache were the two poison paths |
| balance / Q coverage / q-scope / constants | the bare-q crash class, protocol drift |

## What only the hardware can prove

1. GetPosition lag and the SetPosition bucket maps on the real engine (the
   step escalation and absolute-mode logic is deliberately not unit-tested —
   it is field-calibrated, see docs/LIMITATIONS.md L1-L5; the enum
   non-escalation gate (qsnap) is the one unit-tested piece of it).
2. The q:Twist clamp corruption, popup crashes, port binding (L6-L8).
3. OLED contrast, the physical left/right orientation of the PAN ring,
   encoder detent feel.
4. USB re-enumeration, the 20 ms tick actually firing, flash and sign.
5. The VU metering, both taps: `live-output-recorder.so` (the output pairs) and the
   Live Track Recorder insert registry. The mock has no `package.loadlib`, so
   the offline harness always sees the registry as unavailable and the
   whole CC 9 / clip-bitmap path stays dark in tests; both taps are
   field-proven on the device (the insert mapping, verdicts and VU
   rings included).

MIT licensed, see the README.
