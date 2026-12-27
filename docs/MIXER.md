# The mixer

All channels of the MPC on a tablet, phone or computer: tracks, submixes, returns and outputs. Open

    http://<address of the MPC>:8616/#mixer

in a browser in the same network, or press `Mixer` in the editor. It works without an E16 too.

| View | What it shows |
| --- | --- |
| `Volume` | large faders with meters |
| `Pan & Volume` | mute, solo, record arm, pan and faders |
| `Sends` | mute, solo, record arm and sends 1-4 |

- **Faders and sends:** drag up or down, with several fingers at once. A touch alone changes nothing, the fader starts
  from where it is. With a mouse the wheel works too, and dragging with Shift is finer.
- **Pan:** drag sideways, a double tap centers.
- **More channels:** swipe sideways, or use the buttons on top.
- **Tap the name of a track** to select it on the MPC.

## Good to know

- Tracks, submixes and returns have a meter when the OXIE16 Meter insert is on insert slot 4. Outputs need only the
  meter add-in. The meters are one bar per channel, not left and right.
- While a window is open on the MPC, the mixer waits until it is closed.
- Changes made on the MPC show up right away for the channels on the screen, a moment later for the others.
- Insert effects, inputs and outputs, and automation cannot be changed here: the MPC does not offer them to scripts.
- There is no password. Everybody in the same network can move the faders.
