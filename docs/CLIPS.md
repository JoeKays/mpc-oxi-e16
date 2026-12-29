# The clip matrix

The clips of the MPC on a tablet, phone or computer. Open

    http://<address of the MPC>:8616/webmixer/#clips     only the clips
    http://<address of the MPC>:8616/webmixer/#both      clips on top, the mixer below

in a browser in the same network, or press `Clips` in the editor. `Clips`, `Both` and `Mixer` on top switch between the pages.
It works without an E16 too. The mixer itself is described in [MIXER.md](MIXER.md).

Every column is a track, every line a row, `Arrange` first. The colors and words are those of the MPC:

| Looks like | Means |
| --- | --- |
| full color | stopped, the MPC does not play |
| dark color | stopped, the MPC plays |
| white, blinks | prepared to play |
| white on dark gray | playing; the white part is how far the clip is |
| black, blinks | prepared to stop |
| red, `PREPARE`, `RECORD`, `OVERDUB`, `EXIT` | recording: about to start, running, overdub, about to end |
| white frame | the selected slot |

- **Tap a clip** to launch it, the arrow on the right to launch the row, the `Arrange` slot to go back to the arrangement of
  that track. `Stop all` is at the top right.
- **Tap an empty slot** to stop the clip of that track, as on the MPC. On a track with record arm on, `Record launch` in the settings
  decides whether the tap records. **Tap it twice** to create a clip.
- **The strip on the left of a row button** has the color of the row, `↴` means a follow action, `◉` a snapshot.
- **Right click or a long press on a slot** only selects it, nothing is launched. On a row button it shows the row in the panel. What you
  can do with a clip, a row or a track is in [the clip panel](#the-clip-panel). `+ Row` adds a row at the end.
- **Tap the head of a track** to make it the active one and to show it in the panel. A red dot means record arm.
- **Both:** drag the line between clips and mixer. When the mixer gets smaller, its parts go one after the other: the sends first,
  then monitor and MIDI input, output, file recording, pan, the number of the volume, the buttons; fader and meters stay. A double click on
  the line makes it half and half. The browser remembers it.
- **Tempo, launch quantization and metronome** are on top. Type a tempo, or use the arrow keys up and down in the field. `Q` is the
  `Quantization` of Launch Config: when a clip starts after the tap.
- **Follow:** off, the page scrolls on its own. On, it goes where the MPC goes: to the part of the matrix the MPC shows, and to the
  selected track.

## The clip panel

The button with the split window on top opens it, right of the row buttons; on a phone held upright it is at the bottom. It shows the slot
you tapped last, or the one selected on the MPC, marked with a dashed frame in the matrix. A tap launches as always; the arrows at the
top, a right click or a long press show a slot without launching it.

It has three tabs: `Clip`, `Row` (`Arrange` for the arrangement on top) and `Track`. A slot opens the first, a row button the second, the head of
a track the third. The arrows go to the slot above and below, in `Track` to the track before and after. You are asked again before
something is deleted or cleared.

Positions are `bar.beat.tick`, 960 ticks for a quarter. Type `3`, `3.2` or `3.2.480`; `-` and `+` go to the bar before and after.

**A clip**

| | |
| --- | --- |
| Start, End, Loop, Loop start, Loop end | as in Edit Clip on the MPC. A start behind its end is not taken |
| Launch | `Toggle`: a tap on the playing clip stops it. `Trigger`: it starts again |
| Quantize | when it starts after the tap; `Global` = the one on top |
| Legato | goes on from the place where the clip before it was |
| Color | one of the list, any other, or `As track` |
| Time signature | shown here, `Change...` opens Clip Settings on the MPC |
| Rename, Copy, Delete | the clip. `Paste` is in the panel of an empty slot |
| Edit clip, Grid View, To arrangement | open the editor, Grid View or Copy Clip To Arrangement on the MPC |
| Flatten, Flatten Elastique | audio tracks only |

An empty slot has `Create clip` and `Paste` instead.

**The row** of the clip

| | |
| --- | --- |
| Color | of the row; `Color for all clips` gives it to every clip in it |
| Tempo | the song goes to this tempo when the row is launched, 30 to 300. Empty = no tempo of its own |
| Follow action | what comes after the row: the next, the one before, the one that played before, any, a certain one, back to the arrangement, or stop |
| Action time | after how many bars, beats and ticks, at least 120 ticks |
| For all rows, Clear all | copies the follow action of this row to all, or removes all |
| Edit | insert a row or 8, insert one with the clips that play now, copy, paste, clear, delete |
| Snapshot | `Take` keeps the automation parameters as they are now, they come back when the row is launched. `Clear` forgets them |

The name of a row is shown; scripts cannot change it, so rename it on the MPC.

**The arrangement:** loop on or off, its start and end, punch in and out for recording, copy and clear.

**The track:** stop its clips, launch its arrangement, rename or delete it, and open its settings or insert effects on the MPC.

What you change here can be undone on the MPC wherever the MPC itself has an undo for it. The values need the
[library](../tools/live-library/README.md) of the same version, which the installer brings along.

## Settings

`Settings` has what the MPC keeps in two windows, Launch Config and Record Config: fixed length recording, length of new clips
(it is the same value as `Fixed Length (Bars)`), record launch, clip record to, record arm, tapping a clip selects it, show
arrangement in clip matrix, metronome and count-in. The page always shows what the MPC really uses, also when it is changed there.

All but metronome and count-in, and the launch quantization on top, need the [library](../tools/live-library/README.md) of the same version. MPC scripts
can set these values, but not read them, and setting one of them makes the MPC load all of them again as they were saved last. Record
launch, record arm or the metronome would jump back. So the library tells the MPC to save them first. Details:
[HOST_INTERNALS.md](HOST_INTERNALS.md#settings)

## Good to know

- How far a clip is, and the blinking while a clip or a row waits, need the [library](../tools/live-library/README.md) in the version of this page.
  Without it, the page still shows what plays, records and stops.
- While a window is open on the MPC, the clips, the mixer and all settings here are locked until it is closed. The views and the transport go on.
- Submixes, returns and outputs have no clips here.
- Not on this page: the time signature of a clip, the name of a row, and the settings of Copy Clip To Arrangement. The panel opens the windows
  of the MPC for the clip.
- Something does not work? `Log` in `Settings` (or `http://<address of the MPC>:8616/webmixer/log.html`) shows the versions, whether all files are
  from the same package, and the messages. `Copy all` takes it along for a report.
- There is no password. Everybody in the same network can launch and delete clips. [How to lock it](EDITOR.md#who-can-open-the-page).
