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
| 9 | **VU meter (v1.6.0, dBFS since v1.6.1)**: 0–127, the current level of mixer channel `k+1` on a **dBFS scale** — −60 dB floor = 0, 0 dBFS = 127, 3.75 dB per ring LED (green below −22.5 dB peaks, yellow −22.5…−10.8, red above). Sent only while the E16 shows a VOL page (VOL B 14 since v1.6.0; VOL A 13 since v1.5.0) and `CFG.meterVU` is set. Source: the VOL B master-pair cells read `oxie16_getPairs` from `live-output-recorder.so` (the LD_PRELOAD interposer's per-pair peaks, **max of the pair's two device channels** = max L/R, smoothed ×0.94 decay); since v1.5.0 the VOL A track cells and the first 12 VOL B cells read the Live Track Recorder INSERT's registry instead (`oxie16_meter_read`, per-track **pre-fader** peaks folded with the track's Volume fader, zeroed on Mute, max 16 per VOL page, the VOL A bitmap on CC 96–98 for its clips). Sent on change only, at most 16 per tick, biggest delta first, never on the `%25` resync-burst ticks (the E16 midi-in drops burst tails). On the E16 the VOL ring draws the meter bar (green ≤10, since v1.5.0 in the track's OWN colour, with the scale's yellow zone rendered ORANGE on a yellow track; yellow 11–13, red 14–16) INSTEAD of the value arc while VU > 0 and the encoder is not being turned (OWN window); silence returns the value arc. **Submix/return buses have no device pairs** (field-verified: a track routed to Submix 1 only lights MAIN) — their VOL B cells never receive CC 9 from the tap; since v1.5.0 they meter from the Live Track Recorder insert instead, and without inserts they keep their value arcs |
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
| 96–98 | flash bit bytes `m0 m1 m2`; bit `j` of `mk` lights ring `m*7+j+1` red (overload flash). **Sent since v1.6.1 (before: reserved but never sent): the clip flash.** While VOL B is shown, a pair peak at 0 dBFS (`CFG.clipAt`, max L/R) arms its VOL B cell's bit for 500 ms; **since v1.5.0, while VOL A is shown, an insert clip at 0 dBFS arms its track cell's bit the same way**. the bitmap (bit `k` = cell `k+1`) goes out as three CCs on channel 15, change-triggered plus a 10-tick heal re-send while nonzero (a lost CC 98 would otherwise eat the whole flash). The scene's flash wins over the meter bar and the value arc: the ring goes solid red for ~600 ms |
| 99 | current page (0–15) |
| 100 | heartbeat (about once per second) |
| 101–113 | full name of the last-turned Q-Link, 12 chars (rate-limited to once per 100 ticks per Q-Link; the sweep-end NAME pend re-pushes it as a LONE drip-free stream until the send really goes out — the E16 drops namefull on every label change (bank flip); it SELF-pends whenever the wire is not empty) |
| 81–93 | full value text of the last-turned Q-Link, 12 chars (CC 81 = encoder index, CC 82..93 = text; rate-limited to once per 10 ticks; a rate-limited send is queued and flushed by the tick loop, never lost — the E16 title must not keep the 4-char cut when the full text lags. The flush sends at most ONE queued stream per tick, never a burst: the E16 midi-in drops burst tails. A completed sweep pends the last-turned slot's 4-char text, full value AND full name; the flushes run ONLY in drip-free ticks (never inside a slot's 13-CC drip tick) and deliver them LONE, one per tick in the order text (4 CCs), value (13 CCs), name (13 CCs), so the title heals after EVERY sweep end, ~150 ms. The text is hyphen-escaped on the wire: a `-` (byte 45) is sent as `_` (byte 95) and the E16 decodes 95 back to 45 (ONE-SHOT, the only value with a hyphen, never completes in a stream otherwise); a genuine `_` in a value text would display as `-`, accepted. A stream may only leave on an EMPTY wire: every send counts into wireCC (reset per timer tick and per MIDI callback), sendFullValue/sendFullName self-pend while anything else went out in the same tick — a text push and a stream in one tick would kill the text push and freeze a stale matched pair on the title) |
| (114–126) | NOT USED: CC 120..127 are MIDI channel-mode messages, the chain swallows them before any script sees them — a stream terminator there would never arrive. The stream lives at CC 81..93 instead |
| 95 | quick learn: 1-16 = LEARN waits for a control for this encoder (title `LEARN: MOVE A CONTROL`, turns rest), 17-32 = learned, 0 = over. Repeated every 25 ticks; without a repeat for 100 ticks the E16 forgets it |
| 100 (keepalive) | additionally sent every 50 ticks while connected, so the E16 can distinguish "idle" from "dead link" |

## E16 → MPC

| CC / Chan | Meaning |
| --- | --- |
| CC 10/11 on channel `k` | a turn of encoder `k+1`: **QDELTA** on page 16 (v1.4.7) — the accumulated turn in native range units (one revolution of 36 detents = ±128 units, remainder-free 1/36-unit accumulator), offset 8192. Sent in chunks of at most 63 units, one chunk per tick, remainder on the next tick; neutral (d = 0) sends are skipped. The MPC's native infinite-CC decoder reads the lo byte as a signed delta (1..63 cw, 65..127 ccw, 64 neutral, 1:1 on the 128-unit slot scale) — since v1.1.1 the native binding is the only consumer on the Q page, the script itself only meters the byte. Absolute track values on the mixer pages (read-back echo) |
| CC 99 on channel 15 | page change |
| CC 100 on channel 15 | heartbeat, once per second |
| CC 127 on channel 15 | a **push** (value = channel index 0–15, the bottom-left channel = 0). Q page: toggle a boolean / step an enum. PAN A/B (v1.4.5): pan that channel to the center. VOL A/B (v1.4.5): toggle that channel's mute (the cell then prints `MUTE`). SND A/B (v1.4.8): toggle that channel's send 0 ↔ 100% (any value > 0 goes to 0, from 0 to 100%, no old-value memory). Since v1.4.8 the scene sends the press on every live page -- the MPC decides by page; since v1.4.9 every page is live (the three former dark cells became Q pages), and a press+hold+turn (fine mode) never sends one |
| CC 95 on channel 15 | quick learn: 1-16 = this encoder is held down (from half a second on, repeated every 10 ticks), 0 = let go or turned. Silence for 50 ticks switches LEARN off on the MPC |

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

## Mapped pages

A mapping file (`/nvme/MPC Documents/Devices/OXIE16/mapping.json`, written by the web editor) gives every
encoder of a page its own channel, parameter, label and actions. The MPC looks at the file every 2 s through
the library (`read` in `tools/live-library/live-library.lua`) and applies a change by itself; a broken file leaves the last good mapping
in place. **Without a file none of the messages below is ever sent.** Pages the file does not name keep their
built-in function.

The rule for every text: the MPC writes it, the E16 only inserts the live number, in the scale the cell was
given. A label or title appears once it is complete, until then the field is blank or keeps its old text.

All on channel 0 unless noted:

| CC | Meaning |
| --- | --- |
| 20-22 | bitmap of the mapped pages, 7 bits each; on connect, on every page change and with the 50-tick keepalive |
| 23 | **page marker**: from here on the data is for page `value + 1`. After a page change the E16 drops everything until this arrives, because what is still on the wire belongs to the page before. No marker for 20 ticks: it sends its CC 99 again |
| 24, 25, 27, 26 | a text stream: kind (0 page title, 1 new line, 2 update of the line, 3 page picker name: first byte = page - 1; needs a launcher with `page.setPageName`), bytes, their count, checksum `(sum + count) & 127`. The first two bytes are, for a title, 0 and the alignment (0 left, 1 center, 2 right), for a line its encoder and the seconds it stays (0 = stays). In the text byte 1 is the place of the live number and byte 2 a `-`. An empty line = back to the page title |
| 30 | open page `value + 1` (`gotoPage`) |
| 16 on channel `k` | **commit of a cell**: applied only if CC 10, 11, 0-3 and 12-14 all arrived before it. Bits 0-1 scale (0 %, 1 dB, 2 pan, 3 no value), 4 white LED, 8 meter, 16 turning does nothing; 64 = dark, needs only the CC 10 before it. After cell 15 the MPC sends a CC 10 for cell 0, else the E16 takes the control messages on channel 15 for a part of that cell |
| 17 on channel `k` | the encoder drives something else now: forget the local value and turn. The MPC ignores its turns for 5 ticks |

The E16 ignores turns of a cell that has not arrived yet, so a turn never starts from a made-up value. The MPC
sends at most about 60 messages per tick (the launcher queues 128) and repeats one cell every 8 ticks, so a
lost message heals. `tests/test_mapped.lua` runs both real scripts against each other over a slow and lossy
wire and checks every text that was ever drawn. Free encoders with a Q-Link fallback use the hybrid messages
(CC 4 and the Q-Link CCs); their title line comes finished from the MPC.
The same messages serve encoders with a chosen Q-Link (`source.type` `qlink`): the MPC script alone knows which
Q-Link sits on which encoder (it binds and reads Q-Link n for channel k), the E16 sees no difference. After a mode
change the Q-Links stay hidden until their names have changed, or for 0.8 s at most.

## Live view

`S.web` in `OXIE16.lua` describes the E16's picture as JSON for the web editor; nothing of it touches the E16. The
web server is the [Live Web Server](../tools/live-web-server/README.md), a process of its own that starts with the MPC, else the script starts it 3 s after itself, if the layout
editor (`editor/web/`, on the MPC `/data/mpc-addins/e16layout/`) is installed. The server knows nothing about the E16: `web.conf` of the editor names the
files, everything else goes through `/e16layout/api/events` and `/e16layout/api/do`. Without editor or server the script only leaves out this picture. It also makes none while nobody looks. At most ten pictures a second, at least one.

**Without an E16** there is no such picture: the MPC loads a controller script when the port in its `.ini` appears, at the start or later.
The page and its files work anyway, because `WebMixer.lua` starts the server too (next chapter).

When the E16 is unplugged the MPC calls `OnUnload` but keeps the script with all its state. The script stops its timer there and starts it
again on the next `OnLoad`, or, if that does not come, after five heartbeats of the E16 with the timer standing still.

| Field | Meaning |
| --- | --- |
| `v`, `n` | 1; a counter of seconds, so that an idle picture still shows a sign of life |
| `on`, `page`, `map` | the E16 is there; its page 1-16; a mapped page |
| `ms`, `mb` | signature of the mapping file read last, `<size>:<FNV-1a>`, also the ETag of `api/file/mapping`; why it is not used |
| `qs`, `qb`, `lay` | the same two for `qlinks.json` (`api/file/qlinks`), and the id of the Q-Link layout in use |
| `mode`, `rec` | Q-Link mode demanded last (4, 5, 12, 15); 1 = the outputs, 2 = the tracks are recorded |
| `t`, `tk`, `al` | title; encoder (0-15) whose number replaces mark 1 in it; alignment 0-2 |
| `cells` | 16, encoder 1 first. `k`: `ch` channel, `q` Q-Link, `dark`. `l` label, `x` value 0-16383, `c` color, `m` 1 = just turned. `ch`: `s` style as CC 16, `u` meter 0-127. `q`: `q` Q-Link number, `t` value text |
| `q` | the MPC's 16 Q-Links in their own order: full name, value text, automatic label, position 0-16383 |

The way back, lines to `api/do`: `+t<encoder 0-15> <detents>`, `+f<encoder> <fine ones>`, `!p <encoder>` press, `!h <encoder>` hold,
`!g <page 1-16>`. The script takes them every tick (`W.hand`) and passes them to `HandleMIDICC` like messages of the E16; Q-Links get a
`Twist`, at most every 60 ms, because the native binding only hears real MIDI. What is not taken within a second is dropped.

## Mixer

`mixer/WebMixer.lua` is a script of its own for the page in `mixer/web/`. Its `.ini` names no port, so the MPC loads it at every start. It
uses the same two ways under `/webmixer/`, with a picture of its own: `v`, `n` and `rec` as above, and `mix`. The page sends
`=m<what>.<channel> <value>`, and `=m1 <channel> <value>`; the server keeps only the newest of each.

**Next to `OXIE16.lua`.** Both scripts run in the MPC and do not talk to each other, except for one thing: reading the Live Track Recorder inserts
takes their peaks away, so only one script may do that. `OXIE16.lua` writes a number to `/dev/shm/oxie16-script` every second. While it
changes, the mixer calls `oxie16_meter_read` with 1 as the first argument (only look), and leaves it to `OXIE16.lua` to find the tracks of the
inserts and to start the recorder when `Record Tracks` is pressed in one. After six seconds of silence it does all that itself. Without both scripts the insert starts the
recorder itself, 8 seconds after the last call with 0. Both ask the
recorders for their state, so a recording that was started on one side shows on the other. Code both need is in `shared/`,
`tools/embed-libs.py` copies it into them.

| What | Meaning |
| --- | --- |
| 1 | "somebody looks", every second; channel = position of the first one on the screen, value = how many. 3 s without it end the mixer data |
| 2, 3, 4-7 | volume, pan, sends 1-4, 0-16383 |
| 8, 9, 10 | mute, solo, record arm, 0 or 1 |
| 11 | select this track on the MPC |
| 12 | automation: 0 off, 1 read, 2 write |
| 13 | monitor: 0 off, 1 in, 2 auto, 3 merge. On an audio track the audio monitor, else the one for MIDI |
| 15, 16 | MIDI input channel (0 = all, 1-16), MIDI output channel (0-15, 16 = off) |
| 17, 18, 19 | a MIDI port: bits 0-13, bits 14-27, then bits 28-31 plus 16 for the output port; 19 sets it |
| 21 | delete this track. The value is a sum of the name on the screen (`n = (n * 31 + byte) % 16381`), nothing happens if it does not fit |
| 25 | audio output: 1-8 submix (tracks only), 9-24 output pair, 101-132 one output (101 = Out 1). In the picture `out` = 1 says that it works, `mono` is the number of pairs that have single outputs, 0 = unknown |
| 26 | audio input of an audio track: 0-13 stereo pairs, 16-43 single channels, hardware first, then USB. `in` in the picture: hardware and USB input channels, 0 = unknown |
| 27 | Send To: 0 none, else the track + 1 |
| 35 | insert effect: value = slot (0 = first) * 2 + 1 for on, + 0 for off |
| 36 | selects the track and opens a window on the MPC: 0 list of insert effects, 1 track settings, 2-9 the effect in slot 1-8 |
| 22-24 | rename a track: 22 one byte of the new name (channel = its place, 0-39), then 24 the end (channel = length, value = sum), then 23 with the track and the sum of its old name |
| 20 | Live Track Recorder on this channel, 0 or 1: the switch "Arm Track" of its Live Track Recorder insert. Not while it records |
| 14 | transport, channel 0: 0 stop, 1 play, 2 play start, 3 record on/off, 4 overdub on/off, 5 Live Track Recorder start/stop, 6 the same for the Live Output Recorder, 7 save the selected track as template, 8-13 new track from the template: Drum, Keygroup, Plugin, MIDI, CV, Audio (`track-template.xtd`, `xty`, `xtp`, `xtm`, `xtc`, `xta` next to `WebMixer.lua`; `api/dir/templates` lists what is there). Works with a window open too |

Channels: 0-127 tracks, 128-135 submixes, 136-139 returns, 140-155 outputs. The picture then has a field `mix`:

| Field | Meaning |
| --- | --- |
| `pop` | a window is open on the MPC: nothing is read or changed |
| `play`, `rec`, `dub` | the sequencer runs; record is on; overdub is on |
| `done`, `sel` | all channels were looked for once; the selected track, -1 = not known |
| `ch` | per channel `[id, name, color, type, volume, pan, send 1, 2, 3, 4, flags, automation]`, -1 = does not exist. Tracks have one more: `[monitor, input port, input channel, output port, output channel, Send To]`, `null` = not known; on audio tracks only the monitor. Send To: 0 none, the track + 1, -1 = not clear. Input channel: 0 = all, 1-16. Output channel: 0-15, 16 = off. Ports: `0x7FFFFFFE` global, `FD` all, `FC` none, `FA` pads, `F9` keyboard, `F6` DIN, `FB` DAW, `F5` as input Pitch to MIDI, `F5` and `F4` as output none; any other number is a hash of the name of a connected device; `/api/ports` lists them as `{"in":{"<number>":"<name>"},"out":{...}}`. Flags: 1 mute, 2 solo, 4 arm; 8, 16, 32 = the channel has that switch |
| `u` | the meters in the order of `ch`, left and right, two hex digits each, 0-127 for -60 to 0 dBFS after fader and pan. `--` = none; only the right one `--` = one bar for both |
| `cl` | overload in the order of `ch`: `1` for half a second after a level of 0 dBFS or more, else `0` |
| `nt` | the notes in the order of `ch`, two hex digits each: velocity 0-127, falling. `--` = not known |
| `st` | one character per channel in the order of `ch`: `1` armed for the Live Track Recorder, `0` not, `-` no insert with that switch |
| `fx`, `ins` | insert effects. `fx`: names, `ins`: in the order of `ch` one list per channel, a number per slot: 0 empty, else the place in `fx` from 1, negative = off; 0 instead of a list = not known. An empty name: an effect of an unknown class |
| `stems` | the Live Track Recorder: seconds, channels, last error (`S.stem.errs`), count of errors. Whether it runs says `rec` of the picture |
| `master` | the same for the recorder of the outputs, without channels (`S.rec.errs`) |
| `say` | a count and a text for the user, new when the count changes |

Reading is spread out: per tick at most a few channels, those on the screen first.

### Clips

The clip pages (`mixer/web/clips.js`) use the same lines. Column = track 0-127, row 0 = the arrangement.

| What | Meaning |
| --- | --- |
| 28 | "somebody looks at the clips", every second, with 1; channel = first row on the screen, value = how many. The columns are those of 1 |
| 29 | one slot: channel = column, value = row + 256 * action. 0 launch (row 0: the arrangement of the track), 1 select, 2 create, 3 delete, 4 paste, 5 rename, 6 stop the track, 7 select it and open `Clip Settings` on the MPC |
| 30 | one row: channel = row, value = action + 16 * number. 0 launch, 1 insert (number 1 or 8), 3 insert and capture, 4 clear and 5 delete (number = the count of rows on the screen, else nothing happens), 6 paste (number = the row to copy), 7 stop all |
| 31 | a setting: channel = its place in `set`, value; 7 metronome, 8 count-in, 9 launch quantization (as in `q`) |
| 32 | tempo in 1/50 BPM |
| 33 | the sum of the name of the clip on the screen, right before 29 with delete or rename. The new name comes with 22 and 24 |
| 34 | the clip to copy: channel = column, value = row; right before 29 with paste. Never over another clip |
| 37 | "the panel shows this slot", every second: channel = column (155 = the row alone), value = row (0 = the arrangement). `one` stops 3 seconds after the last one |
| 38, 39, 40 | one value of the panel, 24 bits in three lines, channel = which one (below). 38: the upper 10 bits + 1024 * check, 39: the lower 14 bits `n`, 40: does it, value = column * 128 + row. check = the lowest 4 bits of `n ^ n>>4 ^ n>>8 ^ n>>12`; if it is wrong, or a part is missing, nothing happens |

What 40 sets. Positions are pulses, 960 for a quarter:

| Channel | Of | Value |
| --- | --- | --- |
| 0 to 4 | clip | launch mode (0 trigger, 1 toggle), quantization (0 global, 1 off, 2 8 bars, 3 4 bars, 4 2 bars, 5 1 bar, 6 1/2 to 11 1/64), color, legato, loop |
| 7 to 11 | clip | start, end, loop start, loop end, color as the track |
| 26 to 30 | clip | flatten, flatten Elastique, edit clip, open Copy Clip To Arrangement, open Grid View |
| 5, 6, 12 to 15 | arrangement | loop start, loop end, loop, punch, punch in, punch out |
| 16, 17 | row | follow action (0 none, else the action + 1), its time |
| 19, 20 | row | this follow action for all rows, no row has one |
| 21, 22 | row | take a snapshot, clear it |
| 23 | row | tempo in 1/50 BPM, 0 = none |
| 24, 25 | row | color, the color of the row for its clips |

Follow actions: 0 stop, 1 back to the arrangement, 2 previous, 3 previous or last, 4 next, 5 next or first, 6 the one that played before, 7 random
with this one, 8 random without it, 9 + n row n.

`mix` then has a field `clip`:

| Field | Meaning |
| --- | --- |
| `rows` | rows of the matrix with the arrangement |
| `x`, `y`, `w`, `h` | the part that follows |
| `s` | the states, row by row, one hex digit each: 0 no slot, 1 empty, 2 stopped, 3 will play, 4 plays, 5 will stop, 6 will record, 7 records, 8 will stop recording, 9 will overdub, 10 overdubs, 11 will stop overdubbing |
| `r` | the same for whole rows; all 0 without the library |
| `p` | how far the clip of each column is, two hex digits: 0-250 of its length (of the loop, once it is in it), 255 = nothing plays, or the plugin is missing |
| `i` | the clips in this part: `[column, row, color, name]` |
| `sel`, `org` | the selected slot; column and row at the top left of the screen of the MPC |
| `bpm`, `met`, `cnt` | tempo, metronome, count-in |
| `q` | launch quantization: 1 off, 2 8 bars, 3 4 bars, 4 2 bars, 5 1 bar, 7 1/4, 8 1/8, 9 1/16; `null` = not known |
| `no` | why `set` is `null`: 1 no plugin or an old one, 2 the plugin does not know this version of the MPC software, 3 still looking; 0 = it is known |
| `set` | `[fixed length, bars, record launch, clip record to, record arm, a tap selects, arrangement in the matrix]`, `null` = the plugin does not know them. Record launch: 0 clip, 1 record or clip, 2 record then clip, 3 record to selection. Clip record to: 0 overdub, 1 play. Record arm: 0 single, 1 multi |
| `l` | rows in this part with something to show: `[row, color or -1, follow action + 1 or 0, snapshot]` |
| `one` | the slot of the panel, `null` = no page shows one: `c`, `r` and, as far as they are known, the three below |
| `one.clip` | `[start, end, loop start, loop end, loop, legato, launch mode, quantization, color (-1 = as the track), bits of what can be set (channel 0 to 6), beats of a bar, pulses of a beat, audio track]` |
| `one.row` | `[color or -1, follow action + 1 or 0, its time, tempo or 0, snapshot, name]` |
| `one.arr` | `[loop, loop start, loop end, punch (-1 = not known), punch in, punch out, beats of a bar, pulses of a beat]` |

The states come from the library (`states` in `tools/live-library/live-library.lua`), all in one go. Without it the script asks
`mpc.clipMatrix` slot by slot; that knows playing, recording and stopped only. The clip matrix aperture of the device is not used: the MPC
shows that window on its screen, and it has 16 x 16 slots at most.

## Q-Link identity and order

MPC Q-Links are 0-indexed (`mpc.controlSurface.qlinks.0..15`). Since v1.4.6
the CHANNEL space is counted from the bottom-left:
E16 channel `k` = API index `k-1` = Q-Link `k-1` = `qlinks[k-1]` =
`tracks[k-1]`. The launcher is STOCK and its encoder ids run TOP-down
(e.id 1 = top-left, e.id 13 = the bottom-left knob; chain position k sits
at the knob e.id k — field-probed pairings), and its display grid draws
top-down as well (cell 1 = top-left, cell 13 = bottom-left). The scene
owns the whole mapping (`FLIP`, one self-inverse vertical flip used for
both directions): turn and press events flip their id through it, the
ring chain target flips through it, and the display cells flip through it
(`CELL` = the same table). The v1.4.0–v1.4.5 "ONE coordinate space" note
(channel = e.id, no flips) was the regression: it silently renumbered the
channels top-down, and the v1.4.2 `CELL` mirror and the v1.4.4 `S` page
redirect were patches on the wrong layers. The older `EROT` table
(v1.3.x) and the v1.3.2 `FLIP` were the same calibration through the
other direction; the v1.3.x history reads, with today's model:

```text
the v1.3.x EROT (gone): E1–E4 → 12, 8, 4, 0 — E13–E16 → 0, 1, 2, 3
("encoder 13 ist eigentlich 1": the bottom-left knob worked channel 1 —
the first correct observation of the top-down ids)
```

## E16 page layout (v1.4.7, the picker grid read from the BOTTOM-left)

The launcher selects a page at the knob (Shift+push encoder N opens page N,
and a press with the picker overview open runs the same path); its encoder
ids count top-down and the picker prints page N at the top-down cell N,
which sits exactly at knob e.id N — so the label printed above a knob is
already the page that knob opens and NO redirect is needed (the v1.4.4
`S` hop and its expected-flag ping-pong guard are gone). The channel
cells flip through `CELL` (the picker, the mixer grid and the knob layout
all read from the bottom-left), and the turn and push paths flip their
ids through `FLIP`. The page order is the comfort order since v1.4.7:
VOL and the Q-Links on the bottom row, PAN above, the sends on the two
top rows. RT_MAX_PAGES is 16 since the v119 firmware
build:

```text
pages 1–4   = SND B1–B4   (bank B: the 8 submixes only — returns and
              outputs carry no sends, their channels stay dark)
pages 5–8   = SND A1–A4   (the project's tracks 1–16)
pages 9–10  = PAN A, PAN B; pages 11–12 PROJECT 1, PROJECT 2 (v1.4.9)
pages 13–16 = the bottom row, left to right: 13 VOL A, 14 VOL B,
              15 TRACK, 16 QLNK (the MPC's 16 Q-Links)
```

The MPC mirrors this list (`PAGES` in OXIE16.lua, page descriptors with a
`prop` and a `bank` since v1.3.0); CC 99 carries `page - 1`
(0–15), announced from `enterPage` on every landing, and pages without a
descriptor are spare/free and stay dark on both sides. Since v1.4.9 there
are no spare cells left: pages 11, 12 and 15 carry `prop = "Q"` descriptors
and behave exactly like the Q page — every Q page shows and turns the 16
Q-Link slots of the mode the MPC is currently in (Screen on 16, Project 1/2
and Track on the new pages; the Lua API can neither read nor set the mode,
so up to v1.4.9 E16 page and MPC mode had to be flipped together by hand —
since v1.5.0 the page switch sends the mode, see the next section). The `dead()` spare-page guard is gone with all
its call sites. The picker overview prints the `--@scene pages=` short
names; since v1.4.9 the three former `-` spare entries read `PROJ1`,
`PROJ2` (cells 11–12) and `TRACK` (cell 15), so every picker cell is
labeled. The scene boots on
the VOL page: `controller.setPage(13)` in `page.onInit` (v119 firmware API)
also moves the launcher's own page state so the picker agrees; without it
only the script's view moves. Since v1.4.7 the scene forces the boot page
itself: the launcher always boots on g_page 1, which is a LIVE page now
(SND B1), so `page.onInit` sets VOL A unconditionally.

## Q-Link mode sync (v1.5.0)

The Lua API can neither read nor switch the Q-Link mode (verified: the
API dump has no mode property, and QEMU panel probing found the notes
below). `S.link` in `OXIE16.lua` therefore asks the MPC itself through the
library (`tools/live-library`, see `HOST_INTERNALS.md`, "Q-Link mode and LEARN").
Back from the MPC, a new mode sends the E16 to its page with CC 30 on
channel 0, the same as the action `gotoPage`.

The rest of this section is the way for an MPC OS the plugin does not know.
There the E16 page switch delegates the switch to the Sidekick
add-in (github.com/jhirn/mpc-sidekick, MIT): our script appends ONE
line to the add-in's shared folder and the add-in, running inside the
MPC app, injects the panel MIDI. On the wire nothing changes — the sync
is a side channel, CC traffic stays exactly v3.

| E16 page | Mode (Sidekick tile) | Panel notes (add-in side, QEMU-verified) |
| --- | --- | --- |
| 11 PROJECT 1 | 4 | `0x3c` (Track anchor), then `0x3b` |
| 12 PROJECT 2 | 12 | `0x3c`, `0x3b`, `0x3b` |
| 15 TRACK | 5 | `0x3c` |
| 16 QLNK | 15 (Screen) | `0x3f` |

Command format in `/dev/shm/mpc-sidekick/panel-cmd` (tmpfs, shared with
the add-in): one line `<seq> qlink mode <n>`, newest last, the add-in
remembers the highest seq it served. Our side (`S.side`) reads
the file, adds its line and replaces it in one go through the library, at
most 32 lines. The `0x3b` note CYCLES
Project 1 -> Project 2, hence the `0x3c` anchor in front of every
Project target — the sequences are deterministic from any state.
On the device the add-in presses its own button map (mode 4/12:
`0x3b` once or twice, 5: `0x3c`, 15: `0x3f`; our script only sends the
mode number), so the anchor sequences in the table are what the QEMU
daemon presses; both paths were verified to land on the same mode.

Degradation is deliberate and log-only: a missing library logs
`mode sync: live-library.so is not installed, the mode stays manual`
once, a failing append logs `mode sync: panel-cmd append failed
(Sidekick add-in installed?), the mode stays manual` once, and a later
success logs `mode sync: available again`. No page switch, turn, press
or timer tick ever errors because of the sync; without the add-in the
mixer behaves exactly like v1.4.9. In QEMU the stand-in daemon
(tools/oxie16-mode-daemon.sh) reads the same panel-cmd file and presses
the fifo notes; on the device the add-in does that job itself.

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
drip as CC 12–14 (each channel `>> 1`). The mixer pages carry
the **track colours** instead; the Q page stores its thematic colours in a
separate per-encoder table on the E16 so the two never mix.
