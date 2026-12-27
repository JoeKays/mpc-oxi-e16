# The mixer

All channels of the MPC on a tablet, phone or computer: tracks, submixes, returns and outputs. Open

    http://<address of the MPC>:8616/#mixer

in a browser in the same network, or press `Mixer` in the editor. It works without an E16 too.

Every channel shows everything at once: mute, solo, record arm, automation, MIDI monitor and routing, sends 1-4, pan, fader and meters.

- **Faders and sends:** drag up or down, with several fingers at once. A touch alone changes nothing, the fader starts
  from where it is. With a mouse the wheel works too, and dragging with Shift is finer.
- **Pan:** drag sideways, a double tap centers.
- **Record, Overdub, Stop, Play, Play Start** are in the bar on top. Play is green while the MPC plays, Record and
  Overdub are red while they are on and blink until the MPC plays.
- **More channels:** swipe sideways, or use the buttons on top. The heads of the chosen group light up for a moment.
- **Tap the head of a track** to make it the active track on the MPC.
- **Automation:** every tap goes one further: Off, Read, Write.
- **MIDI monitor** (not on audio tracks): every tap goes one further: Off, In, Auto, Merge. Below it is
  the routing as on the I/O page of the MPC: MIDI In (port and channel), and Send To or, on MIDI tracks, MIDI Out. `USB`
  stands for any connected device.

## Good to know

- Tracks, submixes and returns have a meter when the OXIE16 Meter insert is on insert slot 4. Outputs need only the
  meter add-in.
- Left and right need the OXIE16 Meter insert of v1.8.0 or newer. With an older one there is a single wide bar.
  The outputs need the meter add-in of the same version.
- While a window is open on the MPC, the mixer waits until it is closed.
- Changes made on the MPC show up right away for the channels on the screen, a moment later for the others.
- Audio inputs and outputs, the monitor of audio tracks and the insert effects cannot be changed here yet.
- There is no password. Everybody in the same network can move the faders.
