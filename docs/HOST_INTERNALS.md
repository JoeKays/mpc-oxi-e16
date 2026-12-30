# Host internals: routing of the MPC

How the mixer reads and sets the audio output of every channel, the audio input and monitor of audio tracks and Send To. The
Lua API of the MPC has no function for any of them. This page has the results, the way there with its wrong turns, and what to do after a
firmware update.

- Code: [`tools/live-library`](../tools/live-library/README.md), the library for scripts. "The library" below is `src/live-library.h` in there, a cmd is
  one of its commands. The Live Track Recorder plugin has only the search for its own track left (`track-recorder/src/oxie16_trackmap.h`),
  `X.outs` and `X.output` in `mixer/WebMixer.lua`, `output` and `input` in `mixer/web/mixer.js`
- Tool: [`tools/re/mpcre.py`](../tools/re/mpcre.py), looks things up in the MPC program
- Addresses are those of the program of MPC 3.10.0.49 (arm64, stripped, position independent). They only help to find the
  place again: the library uses no fixed address.
- **[device]** = confirmed on an MPC Live III, **[code]** = read from the disassembly only, **[guess]** = not checked

## In short

1. Output and input are **mixer parameters** of a `Program`, like volume and pan.
2. They are set with the virtual function `Program::setParameter(component, parameter, value)`, at `+0x50` in the vtable
   of every kind of program. It puts the value into a queue to the audio thread, so it may be called from the script thread.
3. They are read from two fields in the memory of the program.

| What | Component | Parameter | Value |
|---|---|---|---|
| Volume | 0x101 | 7 | float |
| Pan | 0x101 | 10 | float |
| **Audio output** | 0x101 | **0x145** (325) | list index as float, see below |
| **Audio input** (`AudioProgram` only) | 0x101 | **0x48a** (1162) | list index as float, see below |

The names of the functions are ours, the program has no symbols. The class names are real, from its RTTI.

## From a track to its program

```
5Track (a secondary base)   +0x058  name (juce::String)
                            +0x3f0  Program*      every track (Track + 0xc08), the one the script functions of the MPC use
                            +0x178  X*            X + 0xa0 = Program* too; on audio tracks it can be another one, without the inserts
Program                     +0x610  output route, the copy for the screen
                            +0x770  object with the number of output pairs at +0x1c
                            +0xa30  Inserts*
5Track, the same base       -0x018  5Track*, the same base of the track in Send To, 0 = none
                            +0x3f8  int type: 0-5 drum, keygroup, plugin, MIDI and so on, 6 audio, 7 and up submixes, returns ...
AudioProgram : Program      +0x3dc8 int monitor
                            +0x3f0c uint32 input
```

**[device]** The library has no pointer to start from. It searches the heap once for the vtable pointers of `5Track`, in a
thread of its own with low priority, because that takes far too long for the script thread. The vtables come from the RTTI:
class name <- typeinfo + 8, typeinfo <- vtable - 8. After that every read is a few `process_vm_readv` calls, which fail
instead of crashing on a bad pointer. Before a use the vtable pointer and the hash of the name are compared again, so a
deleted or renamed track is noticed.

In the code the MPC itself gets the program from `+0xc08` of the whole `Track` object (3080). `+0x178`/`+0x3f0` count from the
secondary base the scan finds.

## The output

### Reading

`Program + 0x610`, 32 bytes **[device]**:

| Offset | Type | Meaning |
|---|---|---|
| 0 | int | destination: 0 none, 1 submix, 2 output |
| 4 | int | number of the submix or the output pair, from 0 |
| 8 | uint64 | channels, bit 0 left, bit 1 right (3 = stereo) |
| 16, 20 | int | seen as 0 and 1 |
| 24 | float | gain: 1.0 stereo, 0.5 for one output |

This is the value of a property at `Program + 0x5f0` (listeners first, the value at `+0x20`).

### Setting

The value is the index in the list of the MPC (`0x2a7d8c0` index to route, `0x2a7d844` route to index):

| Index | Output |
|---|---|
| 0 | none |
| 1-8 | submix 1-8, tracks only |
| 9 ... | output pairs, 9 = Out 1/2 |
| 9 + number of pairs ... | one output, left and right in turn **[device]** |

The commands of the library have codes of their own for one output, 101-132, because the index depends on the number of pairs.
The MPC takes that number from an object of the program when it turns a route into its index (`0x2b73030`): pointer at
`Program + 0x770`, int at `+0x1c`. The library reads the same place. If it makes no sense there, single outputs are not offered.
The Live III has 16 pairs, so its single outputs start at 25. The last pair is `Out 31,32 <none>`: like the inputs, the MPC lists
outputs the device does not have, and so does the mixer. Submixes and returns start at 9: `0x2da1608` returns 9 for program types 7 to 11, else 1.

The names on the web page are those of the output channels of the mixer (`masterTracks`). On the Live III outputs 1-6 are the
jacks, from 7 on they are USB outputs and count from 1 again **[device]**.

## The input

`AudioProgram + 0x3f0c`, a uint32, the value of a property at `+0x3ef0` **[device]**. Reading and setting use the same numbers:

| Raw value | Input |
|---|---|
| 0-13 | stereo pairs, 0 = channels 1/2 |
| 14, 15 | nothing, the MPC takes them as 0 |
| 16-43 | single channels, 16 = channel 1 |

The gap: the numbers are made for 16 pairs, but the Live III has 14. So the list index of its screen is not the raw value.
`0x2da03f0` (index to raw) adds 2 to everything above 13 when there are 14 pairs, `0x2da040c` goes back.

### Which channel is what

The MPC always counts 28 channels: first the hardware inputs, then USB, the rest is `<none>` **[device]**. It does not hide the
last ones, so the mixer lists them too.

- **Hardware inputs** depend on the device. `0x26d7ce4` tells the type of a channel (0 hardware, 1 USB, 2 none), and asks
  `0x2706a50` for the model. The model comes from `/sys/firmware/devicetree/base/inmusic,product-code` and a table at
  `0x7a14760` (112 bytes for each model; its position is the model id).
- **USB channels**: the object `MpcAudioIOChannelTypes` has them at `+0x50` (24 when it is made, the setting
  `USBAudioIOConfiguration` can make it 8), at `+0x60` a bool: the inputs are those of the MPC itself. The library finds the object in
  the same scan as the tracks.

| Product code | Model id | Device | Hardware in | Hardware out | In the library |
|---|---|---|---|---|---|
| ACVG | 16 | MPC Live III | 2 | 6 | yes **[device]** |
| ACVC | 14 | MPC XL | 4 | 8 | yes **[code]** |
| ACVA3 | 12 | MPC One | 2 | 2 | no |
| ACVR2 | 20 | MPC Key 37 | 2 | 2 | no |
| ADA2S | 22 | Force | 2 | 4 | no |

The other models are left out because their number of channels is not known, and with it where the single ones start. The input
is not shown there. To add one, compare its list with the raw values (cmd 11, bits 16-23) and extend
`hardwareInputs()` and `isInput()`, `inReal()` in `mixer/web/mixer.js`.

## The monitor of audio tracks

There are two monitors. `SetTrackMonitorState` of the Lua API is the one for MIDI, in the track. It takes an audio track too and
even reports the new value, but the switch on the screen and the sound do not change **[device]**. The one of audio tracks is in
the `AudioProgram`, a property at `+0x3d78` with the value at `+0x50` in it, so `+0x3dc8`: 0 off, 1 in, 2 auto, 3 merge
**[device]**.

It is no mixer parameter. The screen sets it directly on the main thread, with `Property::set(this, int)` (`0x1e459e0`): lock, value,
listeners. This looks like the first, wrong try with the output (see below), but here the screen itself does it (`0x25ec18c`), and so
do the loading of a project (`0x2025ca4`) and a template (`0x2be9510`).

`Property::set` is not virtual, and at least 20 functions in the program have the same code. So the library looks for the place where the
screen calls it: `mov x2, #0x3d78; add x0, x0, x2; b set`. It has to be there exactly once, and the function has to look as expected.
Otherwise the monitor of audio tracks is hidden.

## Send To

The track that gets the MIDI of this one **[device]**. A property of the track, at `+0x7e0` of the whole object with the value at `+0x800`.
The value is a pointer to the `MidiSendDestination` of the other track. That is a base class of `Track` at `+0x818`, and the one our scan
finds a track by (name at `+0x58`). So the pointers can be compared with the tracks of the scan, and in our counting the
property is at `-0x38`, the value at `-0x18`.

- **Setting:** `SetTrackMidiSendCommand` (the undo command of the MPC) looks up both tracks by name and calls
  `Property::set(this, pointer)` (`0x2028460`). The library finds the vtable of the command by its name, takes the address from the
  call in entry `+0x40` and checks the code of both. The offsets `0x7e0` and `0x818` are in that code, so they are checked, too.
  It calls the function directly, so the change is not in the undo list.
- **Who:** the settings of a track show Send To for types 0-5 (`0x358bf74`).
- **No circles:** the list of the MPC leaves out tracks that would send back to this one (`0x2da8f68` with `0x2ae11e4`). The function
  that sets it does not check that. The library follows the chain itself and refuses (status -3).

## The function

`Program::setParameter(this, uint32 component, uint32 parameter, float value)`, at `0x2c7a804`:

- **Where:** entry `+0x50` in the main vtable of all 18 program classes (`AudioProgram`, `DrumProgram`, `SubmixProgram`,
  `SendProgram`, ...), always the same function.
- **What it does:** a few parameter numbers are handled at once, everything else goes with a lock into the queue of the audio
  thread. `0x2c85000` takes it out there and sets the parameter, `0x2b6fcc0` has the case for 0x145. The copy for the screen
  follows a moment later through a `PropertyPairThreadBridge`.
- **Who else calls it that way:** loading a project (`0x2025b2c`: 7, 10, 0x145 one after the other). The screen uses the same
  parameters (0x145 at `0x25ef744`, 0x48a at `0x25ea680`) through `0x1fbee4c`, which is about undo **[guess]**. So a change from
  the mixer is probably not in the undo list.

### What the library checks before it calls

1. It runs on the main thread. The scripts of the MPC do.
2. The name hash of the track is the one the script meant, and the track object is still the same one.
3. The 96 instructions of the function look as expected. Page addresses and targets of calls are masked out, they change with
   every build. The result is remembered.
4. For an input: the program is an `AudioProgram` and the value exists.

If anything does not fit nothing is called. The mixer then only shows the values. `X.outs` compares what was set with
what is read for about 1.5 seconds and reports a value the MPC did not take.

## Commands of the library

`live_library_call(cmd, page, a, hash1, hash2)` returns five integers. `live-library.lua` has a function for each of them, use those. The hashes are FNV-1a and DJB2 of the track name.

| Cmd | Page | Returns |
|---|---|---|
| 0 | 0 | 1, version of the interface |
| 11 | -1 | scan: rows, or -1 while it runs |
| 11 | row | rows, output code + (input + 1) << 16 + (monitor + 1) << 24, hash1, hash2, valid (2 = nothing in this row). A track keeps its row in later scans |
| 12 | -1 | status, hardware inputs, USB inputs, output pairs |
| 12 | row | sets the output to `a`: status |
| 13 | row | sets the input to `a`: status |
| 14 | row | sets the monitor of an audio track to `a`: status |
| 15 | row | Send To: `a` = 0 none, or the row of the target + 1, with its hash1 from bit 16 up: status |
| 16 | row | rows, 0 unknown / 1 none / 2 a track, its hash1, its hash2, valid |
| 29 | row | the meters of up to four rows, all five values are described in `live-library.h` |
| 30 | Q-Link or -1 | the Q-Link mode, LEARN with its boxes, how many assignments the Q-Link has |
| 31 | Q-Link, n | one assignment: parameter, type, track |
| 32 | what, value, n, parameter | set the Q-Link mode, LEARN or one of its boxes, remove an assignment |

Status: 1 sent, 0 the function looks different in this firmware, -1 not the main thread, -2 another track or no such value, -3 Send To
would come back to the same track.

## The way there

What did not work is here too, so that nobody has to try it twice.

1. **The Lua API** (dump of all names): MIDI ports, channels and monitor of a track, but nothing for audio routing. Only
   a track template (`LoadTrack`) brings an output with it.
2. **Reading:** `AudioOutputRoute` in the RTTI names led to the listeners of the property, and from there to `Program + 0x5f0`.
   Compared with the MPC, all outputs were right.
3. **First try to set it, wrong:** the function that sets this property (`0x20e8140`) looked right: it tells all listeners, and
   the program calls it itself. It was found by its code and called. **On the device the value was in memory, but the sound
   and the screen of the MPC did not change, and after that the mixer showed wrong values.** The property is the copy for the
   screen. The bridge fills it from the audio side, not the other way round.
4. **The right way:** the code that loads a project does not touch the property. It calls one function three times, with
   7, 10 and 0x145. 7 and 10 are volume and pan, so 0x145 had to be the output. The vtables of all programs point to the
   same function, which also made the search for its code unnecessary.
5. **The input:** `audioInput` strings led nowhere. The users of `AudioInputRoute` did: two of them ask with a `dynamic_cast` for an
   `AudioProgram` and read `+0x3f0c`. The page of the audio track on the screen passes its choice on as parameter 0x48a.
6. **The numbers of the input:** 2 + 24 channels make 13 pairs, so the first version started the single channels at 13. The
   comparison with the list on the device showed 28 channels, with `Input 27,28 <none>` as a pair. With 14 pairs
   the gap from `0x2da03f0` made sense.
7. **The audio monitor:** the Lua API has `SetTrackMonitorState`, so the first try was to call it for audio tracks. **On the device it
   returned no error and read back the new value, but nothing changed** (`audio monitor 3: true nil, reads 3` in the log). The Lua
   bindings know `MonitorState` and `AudioMonitorState`, the second one only for reading. Loading a project sets `+0x3d78` right
   before the input at `+0x3ef0`, and the button on the screen uses the same function. That was it.
8. **Send To:** `SelectedMidiSendDestinationIndex` looked like something for scripts, but is not in the API. The RTTI name
   `SetTrackMidiSendCommand` led to the undo command, and its code to the property. The pointer in it is `Track + 0x818`, which
   turned out to be the base our scan finds, so no new search was needed.

9. **Single outputs:** the function that turns the index into a route (`0x2a7d8c0`) gets the number of pairs from its caller. After the
   inputs we did not want to guess it. `0x2b73030`, which asks for the current index, reads it from `+0x6f8` of the mixer part of the
   program, and that part starts at `Program + 0x78`: together `+0x770`.

A check on the device is worth more than another hour of disassembly: steps 3 and 6 looked right in the code, and step 7 even
reported success.

## Settings

`mpc.engine.SetUserSetting(key, value)` is the only script function for the record and launch settings. There is none to read them, and
**it changes more than its key**: the lambda at `0x2f8fa80` puts the value into the store and then calls `+0x38` of `MpcEngine`,
which loads all settings from that store (`0x16256c0`). The store has what the MPC saved last, so everything that was changed on
the screen since then jumps back: record launch, clip record to, record arm, the metronome.

The entry next to it, `+0x40` (`0x1625b2c`), is the way back: it writes all current settings into the store. Both take only
`this`. Called right before `SetUserSetting`, there is nothing old left in the store (cmd 18 of the library, checked by its code
like the other functions).

The engine is found by its RTTI name `9MpcEngine` (the vtable with offset to top 0) in the same scan as the tracks. From there
(cmd 17):

| Value | Place | Key |
| --- | --- | --- |
| R | `[[[[engine + sequencer] + recorder] + 0x778] + 0x130]` | |
| metronome M | `[[engine + sequencer] + metronome]` | |
| fixed length recording | R + 603, byte | `fixedLengthRecording` |
| record launch | R + 1636, int | `clipRecordLaunch` |
| clip record to | R + 780, int | `clipRecordTo` |
| record arm | R + 2452, int | `recArmMode` |
| metronome | M + 280, int | `metronomePlay` |
| length of new clips, bars | `[engine + new clip]` + 104, int | `NewClip.DefaultLengthBars` |
| a tap selects | `[engine + matrix]` + 168, byte | `ClipMatrix.tapSlotSelects` |
| arrangement in the matrix | `[engine + matrix]` + 344, byte | `ClipMatrix.showArrangementInMatrix` |

The engine is where a firmware moves things. The library knows these layouts (`kLayouts`) and takes the one that fits:

| MPC | sequencer | recorder | metronome | new clip | matrix | project | lanes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 3.11.0.12 | 0x610 | 0x6b0 | 0x6a8 | 0x4d0 | 0xab0 | 0x4c0 | 0xe00 |
| 3.10.1.12 | 0x608 | 0x6b0 | 0x6a8 | 0x4c8 | 0xaa0 | 0x4b8 | 0xde8 |
| 3.10.0.49 | 0x5f8 | 0x698 | 0x690 | 0x4b8 | 0xa80 | 0x4a8 | 0xdc8 |

`mpcre.py check` says whether the layout of a program is known. **Check the program from the device too, not only the one from the
image** (`MPC_BIN=... python3 tools/re/mpcre.py check`): the image may be older than what runs. The log page (`/log.html`) shows the version of the MPC.

All eight values have to be in their range, else the library says nothing, the page greys them out and the log has the reason
(`clips: the settings are not known: reason 2, engines 1`; 1 no engine, 2 a value out of range, 3 the function that saves differs). The names of record launch
are in a table at `0x7e15900`, in the order of the numbers.

**Launch quantization** belongs to the project, there is no key for it. It is a `Property<ClipQuantisation>` at `[engine + project]` + `0xb20`
(class `7Project`) in all three versions (value at `+0x50`): 1 off, 2 to 5 are 8, 4, 2, 1 bars, 7 to 9 are 1/4, 1/8, 1/16; 6 is not in the list of the MPC. Found
through `22LaunchSettingsDialogue`, whose constructor gets the property as its fifth argument (the object that builds the dialogue has the Project at `+0x610`, where the
engine has something else: check whose `this` it is), and calls `Property::set(this, value)`
(`0x174e380` in 3.11.0.12). `28SetClipLaunchQuantiseCommand` calls the same function at word 35 of its `+0x40`; cmd 21 of the library takes
it from there, compares its code (the same as for the monitor of audio tracks) and runs it on the main thread.

## Clip matrix

`mpc.clipMatrix` is a thin layer over `12MpcClipLanes` (vtable `0x79f3e88`), at `[engine + lanes]` (the next pointer is the one of the
master tracks). `ClipIsPlaying`, `ClipIsRecording` and `ClipIsStopped` call its `+0x20` (column, row) and compare the result with 4, 7 and 2.
Cmd 19 calls the same function for 64 slots at once and gives all twelve states. `+0x170` (row) does it for a row. Both are only
lookups, are checked by their code, and run on the main thread like the script.

The aperture of the device has the states too, but it is a window of 16 x 16 slots at most and the MPC shows it on its screen: moving it
back and forth to read more flickers there.

Where a clip is (cmd 20, the MPC does the same at `0x1642f0c`, `0x24361c4`, `0x241fb40` and `0x243d840`):

| What | Place |
| --- | --- |
| tracks by column | `[[lanes + 0x370] + 8]`, an array of pointers |
| players | two lists at `+0x140` and `+0x158` of `[[lanes + 0x348] + 0x788]` |
| node of a list | next `+0`, row that plays `+176`, track `+272`, slots `+496` to `+504` (0xe0 bytes each), player `+544`, of the arrangement `+552` |
| player | position `+184`, end `+296`, loops `+480` (byte), loop start `+304`, loop end `+392`, start `+288` (all int64) |

Another thread changes these lists. They are only read, with checked reads and a limit, never called.

**One clip, one row, the arrangement** (cmd 24 to 28, the same places in 3.10.0.49, 3.10.1.12 and 3.11.0.12). `MpcClipLanes+0x30` (column, row)
hands out the clip. Its values are properties:

| Place in the clip | Value |
| --- | --- |
| `+0x268` | time signatures, the first entry counts |
| `+0x2d0` | launch quantization |
| `+0x328`, `+0x3a0` | start, end (pulses) |
| `+0x418`, `+0x490`, `+0x510` | loop start, loop end, loop on |
| `+0x568`, `+0x5c0`, `+0x618` | legato, launch mode, color (0 = as the track) |

| Slot of the vtable of `MpcClipLanes` | What |
| --- | --- |
| `+0x160`, `+0x168` | color and name of a row |
| `+0x178`, `+0x180` | follow action: get, set (an optional: none = no action) |
| `+0x188`, `+0x190`, `+0x1b0` | snapshot: take, clear, is there one |
| `+0x1a8`, `+0x1b8` | tempo of a row: clear, get |

The arrangement is a sequence: loop start and end at `+0x258` and `+0x2d0`, time signature at `+0xe0`; punch belongs to the recorder.

Start, end and loop of a clip, color and tempo of a row, punch and the loop switch have script functions, so the script sets them. For the rest the library calls
the setters the screen of the MPC uses, so Undo knows the change. They are not virtual: they are searched by their code, and those that look the
same are told apart by the command they make. If one is not found, only that value cannot be set. `tools/re/mpcre.py check` tests all of
this for a firmware.

## Insert effects

`Program+0xa30` -> `Inserts`: a vector of `InsertEffect*` at `+0xc0`, one per slot, and one bit per slot at `+0x160` (set = on; the
function behind `GetInsertEnabled` reads it there, 0x2c312b0 in 3.11.0.12). `InsertEffect+0xd0` is the plugin. Its name depends on its
class, taken from the code of each `getName()` (place +0x10 of the vtable):

| Class | Name |
|---|---|
| `juce::VSTPluginInstance` | String at `+0x168` |
| `AkaiInsertEffect` | `+0x1a8` -> pointer to the text |
| `XpandInsertFX` | String at `+0x1c0` |
| `DrumClipperInsertEffect`, `TouchStripInsertEffect` | always "Drum Clipper", "TouchFX" |

The places are the same in 3.10.0.49, 3.10.1.12 and 3.11.0.12. The library only reads (cmd 22); switching is `SetInsertEnabled` of the
scripts, its slot counts from 0.

**Windows of the MPC.** `engineMode.RequestModeChange(name)` takes the names of windows as well as those of modes: the function
(0x306dc40 in 3.11.0.12) looks the name up in one table, 0x3081 to 0x3113 are windows. `Track Settings` and `Clip Settings` are
used. The windows of the insert effects are not opened this way, they would show the track or the effect they had last:

- **The list** (`Insert Effects List`): `mpc.controlSurface.trackFx`, the button Track FX. Its handler (0x16f8890 in 3.11.0.12) puts the
  selected track into the window first. It closes the list if it is open.
- **One effect** (`Insert Effect Parameter Edit`): `Effects::open(Mixable&, slot, EngineMode&)`, what a tap on an insert in the mixer of the
  MPC calls. 0x2e5b54c in 3.11.0.12, 0x2dc8e8c in 3.10.1.12, 0x2d80fec in 3.10.0.49. The library (cmd 23) searches it by its code, calls it
  only on the main thread and only for a slot with an effect in it. `Mixable` is `Program+0x78`; `Effects` and `EngineMode` are the
  objects of these classes the engine points to (`+0xaf0` and `+0x210` in 3.11.0.12), found by class. Without all three: the list.

## Meters and notes

The MPC has meters of its own for every channel, of the class `MixableMeter`. A script cannot see them, the library reads them (cmd 29). The places
are the same in 3.11.0.12, 3.10.1.12 and 3.10.0.49.

| Meter | Where | What |
|---|---|---|
| 0-3 of a `Program` | `Program + 0x468`, `0x4c0`, `0x518`, `0x570` | audio: at the input, before the inserts, after them, after fader and pan. We read the last one |
| 0-1 of a `Track` | `Track + 0x5c8`, `0x620` (our base of the track is `Track + 0x818`) | the velocity of its notes: as played, and after volume and pan |

- In a meter: left and right at `+0x34` and `+0x38` (float, 1.0 = 0 dBFS or velocity 127, they fall by themselves), on or off at `+0x4c`.
- **A meter only measures while something shows it.** Otherwise it stands still at 0.00001. `MixableMeter::enable(bool)`, `+0x10` in the vtable,
  sets that one atomic byte. The library calls it for the channels it reads, on the main thread, after a look at the class and the first five
  instructions, and never switches off: the MPC does that itself when it leaves its mixer, and the next read switches on again. While
  a window is open on the MPC the library only reads.
- `Program` meters are fed by `0x2c3af08(Mixable, buffer, samples, number)`, the ones of a track by `0x2c399ec(MidiMixable, number, velocity)`,
  which the players of the notes call. `TrackVuMeters` lets the ones of the tracks fall every 50 ms.

## Q-Link mode and LEARN

A script can neither read nor set the Q-Link mode, and knows nothing of LEARN. The library does both on the main thread (cmd 30-32), without
hooks and without the panel. What the settings of LEARN mean and how an assignment is laid out was found by the authors of
[MPC Sidekick](https://github.com/jhirn/mpc-sidekick) (MIT); the way there from the engine and the check of three MPC versions are ours.

The engine holds an object with the `QLinkModeController` at `+0x158` and the `ControlAssignmentProperties` at `+0x08`. Only the place of that object
in the engine differs: `+0xdf8` in 3.11.0.12, `+0xde0` in 3.10.1.12, `+0xdc0` in 3.10.0.49. The library looks it up by the class of the controller.

| Where | What |
|---|---|
| controller `+0xb8` | the mode, 0-14: Screen, Project 1, Project 2, Track, Pad Scene, Pad Parameter, Track FX, MIDI, Volume, Pan, Send 1-4, Step Sequencer |
| LEARN `+0x38` | the LEARN button, a bool property: value at `+0x1b` |
| LEARN `+0x58` | the Add box, an int property: value at `+0x1c`, 0 = checked |
| LEARN `+0x78` | the Range box, bool |
| LEARN `+0x98` | Toggle and Trigger, int: 0 none, 1 Toggle, 2 Trigger |

The functions are found by their code, each is there exactly once: `setMode(const int*)`, the one that gives the group of a mode, and the one that
loads the settings of LEARN, which calls the three setters. Modes 1-6 have a group of assignments; at `+0x138` it has the interface
`UndoableAssignableControlGroup`: `+0xe8` returns the control of a Q-Link, `+0x1b0` removes one of its assignments. A control has them at `+0x3b8`,
each a `ProjectControlAssignment`: its data (pointer at `+0x10`) has the parameter at `+0x08`, the track at `+0x10` and the type at `+0x18`.

An installed Sidekick puts a jump over the first four words of the Add setter when the MPC starts. Calling it is fine, so the library takes that
jump for the known beginning and checks the words behind it.

`OXIE16.lua` uses this in `S.link` for the mode sync and quick learn. Where the functions are not found, both are off and the mode stays manual.

## Do it again

```sh
export MPC_BIN=/path/to/MPC                 # the program from a firmware image or from the device
python3 tools/re/mpcre.py check             # does the library fit this firmware?

python3 tools/re/mpcre.py strings 'AudioOutputRoute|AudioInputRoute'
python3 tools/re/mpcre.py class 12AudioProgram          # +0x50 is setParameter
python3 tools/re/mpcre.py callers 0x2c7a804             # 0x2025b2c... is the loading of a project
python3 tools/re/mpcre.py const 0x48a                   # who uses the parameter of the input
python3 tools/re/mpcre.py dis 0x2025af0 0x60            # volume, pan and output in a row
python3 tools/re/mpcre.py dis 0x25ec18c 0x20            # the screen sets the audio monitor
python3 tools/re/mpcre.py class 23SetTrackMidiSendCommand   # +0x40 does it
python3 tools/re/mpcre.py dis 0x201edf0 0x60            # Send To: both tracks by name, then the property
```

The program belongs to its maker and is never committed (see `CONTRIBUTING.md`).

### After a firmware update

1. `mpcre.py check` with the new program. On the device the log says the same:
   `journalctl -u acvs | grep OXIE16 | grep "outputs of"` has `setting works` or `setting is off (0)`.
2. **`setParameter` is different:** look at the new code in `mpcre.py class 12AudioProgram`, entry `+0x50`, and compare it with
   `dis`. Only if it still does the same, take its first 96 instructions into `kSetter` and `kSetterMask` (mask branches with
   `0xfc000000`, `adrp` with `0x9f00001f`, and the `ldr`/`add` that uses the page with `0xffc003ff`).
3. **Single outputs are missing:** the number of pairs moved. The log line with `outputs of` has it (`16 output pairs`, 0 = not found).
   Look at the code around `0x2b73030` again: `kOutputs`, `kOutputPairs`.
4. **Outputs or inputs are missing or wrong in the mixer:** an offset moved. Follow the loading of a project again: it
   reads the output at `+0x610` (`0x2025448`) and the input at `+0x3f0c` (`0x2025868`).
5. **The audio monitor is gone:** its place in the code is different. Look at the end of the loading of an audio program again
   (`0x2025c98`), it has the offset and the function: `kAudioMonitor`, `kMonitorSetter`.
6. **Send To is gone:** `mpcre.py class 23SetTrackMidiSendCommand`, entry `+0x40`, has both offsets and the function: `kSendCommand`,
   `kSendSetter`, `kSendProperty`, `kSendValue`.
7. **The meters stand still:** `mpcre.py class 12MixableMeter`, entry `+0x10`, against `kMeterEnableCode`; the places are `kProgramMeter` and
   `kTrackNotes`.
8. Compare a submix, an output pair, a single output, an input pair, a single input, an audio monitor and
   a Send To with the screen of the MPC, then set each of them and listen.

The tests use stand-ins with the same class names and offsets: `tools/live-library/tests/test_live_library.cpp`.

## Not done

- **Insert effects:** loading and removing them.

## The buttons of the MPC

The MPC reads its own panel with `snd_rawmidi_read` from the ALSA port `... Private`: buttons are notes on channel 1, velocity 0 = let go, pads
notes on channel 10. The lights go the other way as control changes on channel 1, number = the button. An add-in in `LD_PRELOAD` can sit between, `output-recorder/oxie16_button.h` does.
On the Live III Shift is `0x31` and Rec to Arrange `0x20`; on the XL `0x20` opens the arrangement and Rec to Arrange is `0x2F` (from the table of MPC Remap Control, not tried).
