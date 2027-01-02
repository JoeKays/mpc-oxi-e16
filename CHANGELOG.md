# Changelog

## v2.5.0

*(Released 02.01.2027)*

> **Updating:** run `OXIE16Setup` from the zip as before. `e16mixer.lua` on the E16 is the same as in v2.2.0.

- **The E16 goes on while a window is open on the MPC**, for example Track Settings or the list of insert effects. Before, turning and pressing did nothing then.
  It only waits while a project is made or loaded.

## v2.4.0

*(Released 02.01.2027)*

> **Updating:** run `OXIE16Setup` from the zip as before. `e16mixer.lua` on the E16 is the same as in v2.2.0.

- **New action `Select track`** for press and hold: the MPC goes to the track, submix, return or output of this encoder. Choose it in the editor, version 0.3.0 or newer.
- **Clear a Q-Link on the E16:** hold its encoder for 4 seconds without moving a control, and what was on it is gone. Keep holding and move a control to give it a new
  one. Works wherever quick learn works: Project 1, Project 2 and Track.
- Brings Live Web E16 0.3.0.

## v2.3.0

*(Released 02.01.2027)*

> **Updating:** run `OXIE16Setup` from the zip as before. `e16mixer.lua` on the E16 is the same as in v2.2.0.

- **New: plugin pages.** Any of the 16 pages of the E16 can show the knobs of a plugin of your project, an instrument or an insert effect, page by page as on the
  Q-Links of the MPC screen. Turn, press for the default, hold for the other pages of the plugin.
  ([How](https://github.com/JoeKays/mpc-live-web-e16/blob/main/docs/EDITOR.md#plugin-pages-the-knobs-of-one-plugin))
- There are 32 places for plugins. The editor says which page shows which place, Live Web Plugins which plugin is on it: always the same one, or the one you chose
  there last.
- Each plugin page has its own order: from the bottom left like the volume pages, or from the top left.
- Parameters on plugin pages can have a label and a color of their own. They belong to the plugin, on whatever page it is.
- Live Web Plugins can go where the E16 goes, and the E16 where the page goes.
- To put plugins on the places you need [Live Web Plugins](https://github.com/JoeKays/mpc-live-web-plugins) 0.6.3 on the MPC. The E16 works without it.
- The colors of the Q-Links change: the groups get them from the top row down, light blue, yellow, red, light green. Groups that are numbers get them in the order of
  their number, so Operator 1 to 4 of a plugin always have the same ones. Names like `FM Shaping-1` belong to their number now.
- Fixed: Q-Links for volume, pan, mute, solo and the sends use the short names from the `Mapping` tab, and a send keeps its number. Before, `Send 1` to `Send 4` were
  `Send` four times, or only `1` to `4` on a hybrid page.
- Brings Live Library 0.4.0 and Live Web E16 0.2.0.

## v2.2.0

*(Released 01.01.2027)*

> **Updating:** run `OXIE16Setup` from the zip as before **and** copy the new `e16mixer.lua` to `/scripts` on the E16. With single add-ins: Live Library first, then this one.

- **The Live Web Mixer is no longer in here.** It lives only in [its own project](https://github.com/JoeKays/mpc-live-web-mixer) now, and `OXIE16Setup` does not install it any more. A mixer that is
  on your MPC already stays and keeps working; updates come from its own project.
- **Only the E16 is in this repository now.** Live Library, Live Web Server, the layout editor and both recorders live only in their own projects.
  `OXIE16Setup` still installs them, unchanged from their own releases: Live Library 0.3.3, Live Web Server 0.3.0, Live Web E16 0.1.1, Live Track Recorder 0.3.1,
  Live Output Recorder 0.4.2. In the release zip they are in `add-ins/`; the folders `editor/`, `web/`, `output-recorder/` and `track-recorder/` are gone.
- The script needs **Live Library 0.3.3** or newer. `OXIE16Setup` brings it; with single add-ins update Live Library first.
- **`OXIE16Uninstall` leaves the Live Web Mixer and the Live Web Plugins alone.** The Live Library and the Live Web Server stay as long as any other add-in needs them.
- **New: `OXIE16Uninstall` removes everything from the MPC with one tap,** any version, also the parts from the Open MPC catalog. Your mapping, layouts and
  track templates stay. It is a file of its own, `OXIE16Uninstall.zip`, also on the page of v2.1.1. ([How](https://github.com/JoeKays/mpc-oxi-e16#uninstall))
- E16: twice as fine turns, 72 steps per revolution instead of 36, on a launcher with `launcher.fineTurns`. One revolution covers the same range as before.
  On an older launcher nothing changes. Needs the new `e16mixer.lua` on the E16.

## v2.1.1

*(Released 30.12.2026)*

> **Updating:** run `OXIE16Setup` from the zip as before, or update the parts in the Plugin Manager. `e16mixer.lua` on the E16 is the same as in v2.0.0.

- **MPC Sidekick is not needed and not installed any more.** The Live Library switches the Q-Link mode and LEARN by itself on MPC OS 3.10 and 3.11, the copy of
  the Sidekick add-in was only the fallback. An installed Sidekick stays as it is. If you do not use it yourself,
  `sh /data/mpc-addins/sidekick/uninstall.sh -y` removes it (restarts MPC, save your project first).
- **Fixed: a tap in the Live Web Mixer could get lost** when two buttons at the top were tapped quickly one after the other, for example to stop both
  recorders: one of them went on. A tap without a connection is no longer carried out later.
- The tab of the browser says when the Live Web Mixer records. If one recorder fails while the other one runs, the message says that too.
- Fixed: back in the tab of the mixer it said for a moment that the MPC sends no data and `WebMixer.lua` is from another version.
- The folder `mode-sync/` of the zip is now called `add-ins/`, with the library and the web server for an installation by hand.

## v2.1.0

*(Released 30.12.2026)*

> **Updating:** run `OXIE16Setup` from the zip as before, or update the parts in the Plugin Manager. `e16mixer.lua` on the E16 is the same as in v2.0.0.

- **The MPC asks on its screen whether your network may open the web pages,** and shows their address after that. No SSH is needed any more when the parts
  come from the Open MPC catalog. Who has open pages already is not asked, and `OXIE16Setup` still opens them by itself.
  ([More](https://github.com/JoeKays/mpc-live-web-server#who-can-open-the-pages))
- **Fixed: the Live Output Recorder said "no sound was played yet"** when MPC Sidekick was not installed. It now finds the sound output of the MPC by itself.
- When the Live Library is missing, the MPC says so on its screen. The Live Web Mixer does the same for the Live Web Server.

## v2.0.0

*(Released 29.12.2026)*

**Every part is a project of its own now:** mixer, layout editor, recorders, library and web server can be installed one by one and used without the others.
[Which part does what](https://github.com/JoeKays/mpc-oxi-e16#the-parts)

> **Updating:**
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save your project and press
>    **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts. Do this once even if you want to use the Open MPC catalog later: it removes the old
>    web server and the plugin and add-ins with the old names. Your mapping, your layouts and your settings stay.
> 2. Copy `e16mixer.lua` to `/scripts` on the E16.
> 3. Reload the pages in the browser.

### Added
- **Shift + Rec to Arrange starts and stops the recording of the outputs,** without a page or an E16. The light of the button blinks while it records.
  ([More](https://github.com/JoeKays/mpc-oxi-e16/blob/main/output-recorder/README.md))
- **`Record Tracks` in the insert works without a script,** so the Live Track Recorder needs neither the Live Web Mixer nor an E16.
- **The Live Output Recorder records all outputs,** not only 1/2 to 7/8. Out 1/2 always gets a file, every other pair as soon as something plays on it,
  and all files have the same length. The names are `out1-2` and so on for the jacks (before: `out12`) and `usb1-2` and so on for the USB outputs.
- The insert shows how many tracks are ready before you start, for example `5/6 tracks armed`.

### Changed
- **The web server is a program of its own now** ([tools/live-web-server](https://github.com/JoeKays/mpc-oxi-e16/blob/main/tools/live-web-server/README.md)) that other
  scripts and add-ins can use for their pages too. `http://<address of the MPC>:8616` shows a list of all pages.
- **The layout editor is a page of its own:** `http://<address of the MPC>:8616/e16layout/`. Your mapping and Q-Link layouts stay where they are.
  The E16 needs neither the editor nor the server.
- **Library and web server are two add-ins with their own names now,** Live Library and Live Web Server. The server starts with the MPC and needs no script.
- **The Live Web Mixer and the layout editor, Live Web E16, are add-ins too.** The mixer brings its script along.
- The controller script for the E16 is an add-in too, OXI E16 for MPC, so it can be installed and updated from the Open MPC catalog.
- The installer leaves newer versions alone that came from the Open MPC catalog, and another MIDI port in `OXIE16.ini` stays.
- Files are read and written by the library, `oxie16bridge.so` is gone. The installer removes it.
- **Mixer and clips are now the Live Web Mixer,** a script and a page of its own, and need no E16: `http://<address of the MPC>:8616/webmixer/`. Until now the MPC did not even
  load the script when no E16 was connected at its start. Old links and bookmarks lead to the new page, and your view settings stay. The installer brings
  both and copies the track templates to `Devices/WebMixer/`. [What belongs to it](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/MIXER.md#what-belongs-to-it)
- **The recorders have names that say what they do.** The insert OXIE16 Meter is now the **Live Track Recorder**, on the MPC it is called `Track Rec`, the add-in is **Live Output Recorder**.
  In the mixer their buttons are `Tracks` and `Outputs` (before: `Stems` and `Master`) and `Live` on a channel (before: `Stem`), as stems are something
  else on the MPC. The installer removes the old ones. If the old plugin is on a USB drive or SD card too, delete it there.
- **Fixed:** inserts of audio tracks were missing in the mixer, and the track recorder did not find its audio track.
- **Fixed:** a new insert of the track recorder could take 15 seconds until it knew its channel.
- **Fixed:** a new track kept the name `track-template` when the MPC asked for missing samples while it loaded the template.
- The meters in the browser show an overload in red, as the E16 does.
- A recording that was started in the browser shows on the E16 too, and the other way round.
- **Fixed: an E16 that was unplugged and plugged in again.** It showed NO MPC, its pages no longer switched the Q-Links and the web page said
  that no E16 is connected, until the MPC was restarted.
- **Fixed: a new layout for the page the E16 shows** left old tracks on encoders that are empty now, until the page was opened again.
- **Fixed:** `LEARN` in the title of the E16 could come late when encoder 16 showed a channel or nothing.
- New settings file `live-web-server.conf`: `bind=127.0.0.1` closes the page for the network. The page also works through
  [MPC Gateway](https://github.com/jacob-sabella/mpc-addin-gateway), which adds a password and HTTPS ([how](https://github.com/JoeKays/mpc-oxi-e16/blob/main/docs/EDITOR.md#who-can-open-the-page)).
- The zip for the Open MPC catalog, with the controller script only, is a second file of the release: `OXI-E16-for-MPC-2.0.0-mpc-aarch64.zip`.
- An editor saved on a computer from an older version cannot connect to this one, use the one in the zip.

## v1.9.3

*(Released 29.12.2026)*

**Q-Link mode sync in both directions and quick learn, both without Sidekick.** Guide:
[docs/USER_MANUAL.md](https://github.com/JoeKays/mpc-oxi-e16/blob/main/docs/USER_MANUAL.md)

> **Updating from v1.8.0 or later:** only the MPC side changed, the E16 keeps its scene.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. If you use the web page, reload it once.
>
> Coming from a version before v1.7.0, copy `e16mixer.lua` to `/scripts` on the E16 too. Installing by hand: `live-library.so` from `mode-sync/` is new
> and has to go to `/data/mpc-addins/oxie16/`.

### Changed
- **Mode sync and quick learn without Sidekick:** the script asks the MPC itself for the Q-Link mode and LEARN. The Sidekick add-in is only used
  on an MPC OS where that does not work. Quick learn no longer needs MPC 3.11.
- **Mode sync works both ways:** choose Project 1, Project 2, Track or Screen on the MPC while the E16 shows a page of Q-Links, and the E16 goes to
  the page of that mode, built-in or mapped. Pages with channels stay where they are.
- **The access to the MPC is a library of its own now** ([tools/live-library](https://github.com/JoeKays/mpc-oxi-e16/blob/main/tools/live-library/README.md)): outputs, inserts, meters, clips, settings, Q-Link
  mode and LEARN no longer need the OXIE16 Meter plugin on the drive. The plugin is only for the stem recorder and its own meter. The installer
  brings both. Other scripts can use the library too.

### Fixed
- The title kept the old mode, and quick learn did nothing, after the Q-Link mode was changed on the MPC.

## v1.9.2

*(Released 29.12.2026)*

**Meters for every channel without an insert, and the notes of each track in the mixer.** Guide:
[docs/MIXER.md](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/MIXER.md)

> **Updating from v1.9.1, v1.9.0 or v1.8.0:** only the MPC side changed, the E16 keeps its scene.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. Open `http://<address of the MPC>:8616/#mixer` in a browser in the same network and reload the page once.
>
> Coming from a version before v1.7.0, copy `e16mixer.lua` to `/scripts` on the E16 too.

### Added
- **Meters without an insert:** the mixer and the E16 show the meters of the MPC itself, for all tracks, submixes and returns. The OXIE16 Meter insert
  is only needed on channels you want to record as stems.
- **Notes in the mixer:** a dashed line beside the meter goes up with every note of the track, as high as its velocity.
- **The clip panel has tabs** for the clip, its row and its track, with everything that was in the right click menus.

### Changed
- Right click and long press on a clip or a row only select, no menu opens any more.

### Fixed
- The last tracks and the row buttons stayed behind the clip panel, the page now scrolls far enough.

## v1.9.1

*(Released 29.12.2026)*

**The clip panel:** the settings of a clip, its row and the arrangement beside the clip matrix. Guide:
[docs/CLIPS.md](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/CLIPS.md#the-clip-panel)

> **Updating from v1.9.0 or v1.8.0:** only the MPC side changed, the E16 keeps its scene.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. Open `http://<address of the MPC>:8616/#clips` or `/#both` in a browser in the same network and reload the page once.
>
> Coming from a version before v1.7.0, copy `e16mixer.lua` to `/scripts` on the E16 too.

### Added
- **Clips:** start, end, loop, launch mode, launch quantization, legato and color. Flatten for audio clips. Edit Clip, Grid View, Copy Clip To
  Arrangement and Clip Settings open on the MPC for the clip.
- **Rows:** color, also for all clips of the row, and a tempo of their own.
- **Follow actions** with their time, for one row or for all.
- **Snapshots** of a row: take and clear.
- **Arrangement:** loop, punch in and punch out.
- The row buttons show the color of the row, a follow action and a snapshot.

### Changed
- While a window is open on the MPC, the clips, the mixer and the settings on the page are locked, so nothing gets lost.

### Fixed
- `Close the window on the MPC first` stayed for ten seconds, even when the window was closed long ago.
- A mapping with escaped letters (`\u00e4`) could not be read on the MPC.

## v1.9.0

*(Released 28.12.2026)*

**The clip matrix in the browser**, alone or on one page with the mixer, and the insert effects in the mixer. Guides:
[docs/CLIPS.md](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/CLIPS.md),
[docs/MIXER.md](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/MIXER.md)

> **Updating from v1.8.0:** only the MPC side changed, the E16 keeps its scene.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. Open `http://<address of the MPC>:8616/#clips`, `/#mixer` or `/#both` in a browser in the same network.
>
> Coming from a version before v1.7.0, copy `e16mixer.lua` to `/scripts` on the E16 too.
>
> **There is no password.** Everybody in the same network can launch and delete clips. Use it only in a network you trust.

### Added
- **Clips in the browser** (`#clips`): launch clips, rows and the arrangement, create, rename, copy and delete clips, insert, capture,
  copy, clear and delete rows. The slots look like on the MPC, and a clip that plays shows how far it is.
- **Clips and mixer on one page** (`#both`): every track is one column. The line between them can be moved, a small mixer keeps
  fader and meters.
- **Launch and record settings in one window**, with the values the MPC really uses. Changing one of them no longer
  sets others back.
- **Tempo, launch quantization and metronome** in the top bar of the clip pages.
- **Follow:** the page goes to the track and the part of the matrix the MPC shows.
- **Insert effects in the mixer**, next to the meter: names, on and off. As on the MPC, a tap opens the effect there and a
  long press switches it on or off. `FX` below them opens the list of all inserts of the track.
- **Track settings** of the MPC from the menu of a track head, in the mixer and in the clip matrix.
- **Clip settings** of the MPC from the menu of a clip.
- **Log** (`/log.html`, button in the editor and in the clip settings): the versions of OXIE16 and the MPC software, whether every file on the
  drive is from the same package, and the messages and errors of OXIE16.

### Changed
- **Narrower tracks:** 11 instead of 9 fit on a tablet with 1024 pixels.
- **More room for the faders:** monitor and stem share a row, the MIDI input is one line and opens a window, `-` and `+` stand next to
  the lists of inputs and outputs.
- On narrow screens the groups of the mixer (tracks, submixes...) are a list, so the top bar takes less room.

## v1.8.0

*(Released 27.12.2026)*

> The zip was replaced on 28.12.2026: audio monitor, Send To and single outputs are new in it. If you downloaded it before,
> please download and install it again.

**The mixer in the browser.** All channels of the MPC on a tablet, with faders, stereo meters and the recorders. Guide:
[docs/MIXER.md](https://github.com/JoeKays/mpc-oxi-e16/blob/v2.1.1/docs/MIXER.md)

> **Updating from v1.7.0:** only the MPC side changed, the E16 keeps its scene.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. Open `http://<address of the MPC>:8616/#mixer` in a browser in the same network.
>
> Coming from an older version, copy `e16mixer.lua` to `/scripts` on the E16 too.
>
> **There is no password.** Everybody in the same network can move the faders. Use it only in a network you trust.

### Added
- **Mixer in the browser:** faders, stereo meters, pan, sends 1-4, mute, solo, record arm and automation for all tracks,
  submixes, returns and outputs on one page, with the transport buttons. A tap on the head of a track makes it the active
  one. Works with several fingers and without an E16.
- **MIDI routing in the mixer:** monitor, input and channel of every track that is not an audio track, on MIDI tracks the
  output too. The connected devices are listed by name.
- **Choose the stems:** the OXIE16 Meter insert has a page with `Arm Track` (on for new inserts) and `Record Stems`, which
  starts and stops the stem recorder and shows that it runs. Only armed channels are recorded.
- **Recorders in the mixer:** a stem button on every channel, and `Stems` and `Master` in the top bar with the time they run.
- **Track templates:** save a track with its output and inserts, and make new tracks from it with `+ Track` in the mixer
  or with an encoder (`New track from template` for press or hold in the editor).
- **Audio outputs and inputs in the mixer:** every strip shows where it goes, for example `Sub 1`, `Out 1/2` or only `Out 1`,
  and changes it. Audio tracks show and change their input too (MPC Live III).
- **Audio monitor and Send To in the mixer:** the monitor of audio tracks, and the track that also gets the MIDI of another
  one.
- **Rename or delete a track in the mixer:** right click or a long press on its head.

### Changed
- **OXIE16 Meter insert and meter add-in:** measure left and right separately. The installer copies both.
- The recorders start and stop with a window open on the MPC too.

### Fixed
- The live view stayed empty until an E16 had been connected once.
- After some starts the outputs were missing until the next restart, in the mixer (only `Sub 1` to `Sub 8` to choose) and on
  VOL B and PAN B. The script stopped looking before the project was loaded. It also looks again after a project change.

## v1.7.0

*(Released 27.12.2026)*

**The mapping editor.** The MPC now serves an editor for your browser: decide for every encoder what it does, see it on a
picture of the E16 and save it straight to the MPC. Guide: [docs/EDITOR.md](https://github.com/JoeKays/mpc-oxi-e16/blob/main/docs/EDITOR.md)

> **Updating: always install both sides.** The MPC script and the E16 scene of this version belong together.
>
> 1. Copy the `OXIE16Setup` folder from the zip to `Launchers/OXIE16Setup/` on a USB drive or the internal drive, save
>    your project and press **OXI E16 Setup** in the mode menu (MPC 3.11+). The MPC restarts.
> 2. Copy `e16mixer.lua` to `/scripts` on the E16 in Disk Mode and start it again.
> 3. Open `http://<address of the MPC>:8616` in a browser in the same network.
>
> **There is no password.** Everybody in the same network can open the editor, turn encoders and save a mapping. Use it
> only in a network you trust.
>
> An installed MPC Sidekick and its settings stay untouched.

### Added
- **Mapped pages:** every encoder has its own channel, parameter, label, color, press and hold. Volumes, pans, sends and
  Q-Links can be mixed on one page. Stored as `mapping.json` in `MPC Documents/Devices/OXIE16/`, changes apply within
  two seconds.
- **Live view:** the editor shows what the E16 shows right now, with the full names of the 16 Q-Links. Turn, press and
  hold the encoders there and change the page; MPC and E16 follow.
- **Save to MPC** without copying files. The mapping before stays as `mapping.json.bak`.
- **Q-Links on any encoder** of a mapped page, from Project 1, Project 2, Track or Screen. One mode per page, because the
  MPC has only one at a time. `last opened` keeps the mode that is open and does not switch the MPC.
- **Q-Link layouts:** drag the parameters of an MPC screen to other encoders, give them a label or color, or leave an
  encoder dark. The screen is recognized by the names of its Q-Links. Stored as `qlinks.json`.
- **Quick learn:** hold a Q-Link encoder of Project 1, Project 2 or Track, move a control on the MPC, let go. The Q-Link
  now moves that control. Needs MPC OS 3.11 and the Sidekick add-in.
- **Default mapping:** `templates/default.json` holds the 16 default pages as a starting point. Pages your mapping
  leaves out stay the default ones.
- **The editor for a computer:** `editor/index.html` in the zip works without an MPC.

### Changed
- **The title shows the page name** (`VOLUME 1-16`, `PAN MASTER`) without the counter behind it. While you turn, it shows
  channel and value.
- **New names in the page picker:** `VOL` is `VOL A`, `VOLB` is `VOL M`, `PANB` is `PAN M`, `QLNK` is `SCREEN`.
- **Channels with their default name** are labeled `TR1` and `Sub1` instead of `T1` and `S1`. The editor can change that.
- **Encoders without a channel stay dark** instead of showing a green dot.

### Fixed
- A new track on the VOLUME page could leave its encoder without a name.
- The labels of the last encoders could be missing after a page change.

### Good to know
- The page picker on the E16 shows the names of your own pages only with a launcher firmware that has
  `page.setPageName` ([fork](https://github.com/JoeKays/e16-sdk-examples)). Everything else works without it.

## v1.6.0

*(Released 26.12.2026, installer updated 27.12.2026. Bundles the internal v1.8.0 line.)*

> **MPC 3.11+ one-tap install:** copy the `OXIE16Setup` folder from the
> release zip to `Launchers/OXIE16Setup/` on a USB drive or the internal
> drive, then press **OXI E16 Setup** in the mode menu (page after the
> last mode page). This installs everything — controller script, all
> add-ins, VST plugin, and reboot persistence — in one tap. Save your
> project first (MPC restarts). The E16 scene still needs Disk Mode.
> After every power cycle the MPC restarts once automatically (the
> addin-restore patch detects missing add-ins and rewrites them).
>
> **Downloaded v1.6.0 before 27.12.2026?** Please download it again: the
> first zips were incomplete, and their launcher replaced an installed
> [MPC Sidekick](https://github.com/jhirn/mpc-sidekick/releases) with our
> trimmed copy. If that happened to you, install Sidekick again; the
> launcher now leaves it and its settings alone.
>
> **Manual install:** deploy ALL THREE sides: the signed MPC pair
> `OXIE16.lua` + `OXIE16.ini`, the VST2 plugin
> `JoeKays - VST - OXIE16 Meter`, and the E16 scene
> `script/e16mixer.lua`. The meter plugin MUST be on insert slot 4
> (fourth from top) on every track/submix/return you want metered.

### Added
- **Stem recorder:** long-press encoder 12 on VOL B (the cell of
  return 4, right end of the third row from the bottom) to record all metered
  tracks as individual FLAC files (24-bit, one per instance) to
  `/nvme/MPC Documents/Recordings/`. Filenames include full MPC track
  names (e.g. `trk01_Drums.flac`, `sub1_Main Submix.flac`).
- **Master recorder:** long-press a VOL B output cell (encoders 13–16, top row) to record
  all 4 output pairs simultaneously as FLAC.
- **REC labels:** VOL B output cells show REC1/REC3/REC5/REC7 during
  recording.
- **T/M/TM title indicator:** scene title shows recording state on all
  pages.
- **White LED knob-position indicator:** always visible on VOL cells
  with signal, drawn on top of the meter bar.

### Changed
- **Long press fires immediately** at 500 ms hold (tick 25), no longer
  waits for encoder release.
- **Slot scheme decoupled from E16 hardware:** supports up to 128
  normal tracks, 8 submixes, 4 returns (was limited to 16 tracks).
- **Meter registry expanded to 48 instances** (was 16, then 32).
  Supports 32 tracks + 8 submixes + 4 returns + monitor return.
- **Track names come from C-side host walk**, not Lua file I/O (the
  MPC Lua sandbox has no `io`/`os` modules).
- **Track mapping uses direct pointer following** at Program+0xa30
  instead of memory scan (eliminates false positives).
- **Rank-based disambiguation** for owner vs strip path.
- **normalTracks 1-indexed:** auto-detects base index so trk01 maps
  to the first track.

### Fixed
- Epoch seen-mask uses kMax bits (48 of 64), preventing corruption of
  the cycle counter when more than 16 instances are active.
- Empty VOL cells (colour 0,0,0) show no LED at all.
- **The launcher never overwrites an installed MPC Sidekick.** Our trimmed
  panel add-in is only installed when no Sidekick is there.
- **Add-in updates no longer write into libraries the running MPC has
  loaded**, which could crash it. They are staged and renamed.
- The Mode Bridge add-in ships its `uninstall.sh`.

## v1.5.0

*(Released 13.12.2026. Bundles the internal v1.7.0 line.)*

> Deploy BOTH sides: the new scene `script/e16mixer.lua` (VU bars on
> VOL A too, own-colour bar LEDs) AND the signed MPC pair
> `OXIE16.lua` + `OXIE16.ini` (build_sign flow, then restart the MPC
> script service; the boot banner reads `mixer v1.7.0 V132`). The MPC
> banner tracks the internal script version (v1.7.0), not the release
> number, exactly like v1.4.0 shipped the v1.6.1 banner.
>
> The TRACK metering is OPTIONAL and needs BOTH the redeployed MPC
> pair AND the new VST2 insert plugin: the release zip's new
> `meter-insert/` folder holds the prebuilt `OXIE16 Meter` (nothing
> to compile; copy its `JoeKays - VST - OXIE16 Meter` folder into
> the `VST2 Plugins` folder on a drive, then insert "OXIE16 Meter"
> on the tracks you want metered — the folder's README covers both
> install ways). Install it AFTER the script pair. Without it the
> mixer works exactly as before; the VOL A cells keep their value
> arcs and the journal logs one `track meter: registry unavailable`
> hint. The v1.4.0 output-pair metering (`metering/` folder, ALSA
> tap) is unchanged, still optional, and unrelated to this plugin.

### Added
- **Track VU on VOL A + submix/return VU on VOL B (v1.7.0, the
  headline): the OXIE16 Meter insert meters every bus the output
  pairs cannot reach.** The VOL A cells double as live pre-fader
  peak meters for their tracks (submixes and returns meter on the
  first 12 VOL B cells; the four master pairs keep their v1.4.0
  ALSA-tap cells). Same dBFS ring scale as VOL B (LED 1 at the −60 dB
  floor, LED 16 at 0 dBFS, ~3.75 dB per LED) with the familiar
  clip flash; the display level folds the insert peak with the
  track's Volume (the insert sits pre-fader, device-verified) and
  shows silence on Mute. An insert clip at 0 dBFS flashes as an
  internal-track clip, distinct from the output-pair clip.
- **Automatic insert mapping without touching the project:** the meter
  plugin follows the MPC's own objects from each track (and submix/return
  channel) to its insert instance and reports the track name; the script
  matches it against the current names and stores the slot in the meter
  registry. The scan runs in the background, so the MPC UI does not stall.
  No insert is bypassed or muted, no track is renamed, no audio is needed.
  Slots: 0–15 normal tracks, 16–23 submixes, 24–27 returns; outputs
  keep their pair meter. Manual escape hatch: the preset **"Meter N"** on
  the instance in track N (survives a project reload).
- **E16-side bar rendering (v1.7.0 scene): the meter bar's LEDs 1–10
  burn in the track's OWN colour** (a yellow track's bar stays
  yellow), and when the track itself is yellow the scale's yellow
  zone renders ORANGE so bar and scale stay apart; red 14–16
  always. The v1.4.0 render priority (flash > turn window > VU >
  value arc) is unchanged, now on both VOL pages.
- **Docs: the insert metering gets its manual section** —
  USER_MANUAL.md ("Track VU on VOL A, submix & return VU on VOL B")
  with the FX rack preset workflow (insert once, save that track's
  FX rack as a preset, load it per track: the Lua API can save an FX
  rack but has no function to load one or to add an insert, so the
  preset load is as automatic as the install gets), the "Meter N"
  fallback and two new troubleshooting rows; PROTOCOL.md's CC 9 and
  CC 96–98 rows now cover the insert-registry source, the
  own-colour bar and the VOL A clip bits. The zip's
  `meter-insert/README.md` quickstart covers the two install ways.

### Fixed
- **V132: the L17 duplicate warning compares RAW track names** —
  the old detector keyed on the 4-char cell label and
  false-positived whenever two distinct tracks abbreviated alike
  ("Main Out" and "Main Submix" both shorten to "Main"). A real
  cross-page corruption (the same track handed to two slots) still
  reports, now with the full names.

## v1.4.0

*(Released 12.12.2026. Bundles the internal v1.6.0..v1.6.1 line.)*

> Deploy BOTH sides: the new scene `script/e16mixer.lua` (VU rings on
> VOL B, disk mode + launcher reload) AND the signed MPC pair
> `OXIE16.lua` + `OXIE16.ini` (build_sign flow, then restart the MPC
> script service; the boot banner reads `mixer v1.6.1 V119`). The MPC
> banner tracks the internal script version (v1.6.1), not the release
> number, exactly like v1.3.0 shipped the v1.5.0 banner.
>
> The VU metering is OPTIONAL and needs BOTH a redeployed MPC pair and
> its own add-in: the release zip's new `metering/` folder holds the
> prebuilt `meter.so` plus a quickstart README (SSH or the on-screen
> terminal, `sh install.sh -y`). Install it AFTER the script pair.
> Without it the mixer works exactly as before; the VOL B output cells
> keep their value arcs and the journal logs one `loadlib FAILED` hint.

### Added
- **VU metering on VOL B (v1.6.0..v1.6.1, the headline): the four VOL B
  output cells double as live peak meters** for the MPC's output pairs
  Out 1/2 (MAIN), 3/4, 5/6 and 7/8. Each ring is a dBFS scale — LED 1
  at the −60 dB floor, LED 16 at 0 dBFS, ~3.75 dB per LED — in the
  familiar green (< −22.5 dB) / yellow (to −10.8 dB) / red bands, with
  instant attack, a smooth decay and a solid red whole-ring clip flash
  (500 ms) at full scale. Turning an encoder suspends its cell's meter
  for the turn window; silence returns the value arc. On the wire the
  levels ride the previously free CC 9 per channel (VU 0–127 of mixer
  channel k+1) and the clip bitmap rides CC 96/97/98 on channel 15;
  the E16 render priority is flash > turn window > VU > value arc
  (PROTOCOL.md documents both).
- **The metering add-in `tools/metering/` (LD_PRELOAD tap): `meter.so`
  wraps the ALSA `ioctl` path inside the MPC app** (the MPC's Lua API
  cannot see the audio stream), reads the negotiated stream parameters
  and exports per-pair peaks to the script via `oxie16_getPairs`
  through the proven bridge-slot pattern. It coexists with the sidekick
  panel add-in (disjoint symbol wraps, LD_PRELOAD extended, never
  replaced) and ships prebuilt in the zip's `metering/` folder:
  nothing to compile, `scp` + `sh install.sh -y`, or the whole flow on
  the device through the on-screen terminal (the folder's README.md
  covers both ways, verification and uninstall).
- **Field-proven output channel matrix, documented:** device pair n =
  output (2n+1)/(2n+2); the tap sits after the output-strip mutes
  (muted outputs meter silence) and the metronome bypasses output
  mutes entirely (it lands on its assigned pair even with everything
  muted — its menu is 1-indexed, "29,30" = pair 14). Submix and return
  buses have NO device audio pairs (single-output routing, verified on
  the device): their VOL B cells never meter and keep their value arcs,
  by design.

### Fixed
- **Docs: the MPC script service is `acvs`, not `az01-launch-MPC`**
  (that is only the process name): corrected the restart/journal
  commands in README.md, USER_MANUAL.md and DEPLOY_TOOLCHAIN.md — the
  old commands failed on the device with "unit not found".
- Repaired a broken spot in USER_MANUAL.md (a dangling mode-sync
  sentence and the heading-less ring semantics list).

## v1.3.0

*(Released 11.12.2026. Bundles the internal v1.4.9..v1.5.0 line.)*

> Deploy BOTH sides: the new scene `script/e16mixer.lua` (v1.4.9a: all
> 16 cells are live now, disk mode + launcher reload) AND the signed MPC
> pair `OXIE16.lua` + `OXIE16.ini` (build_sign flow, then restart the
> MPC script service; the boot banner reads `mixer v1.5.0 V119`). A
> half deploy leaves the three new pages dark on one side, no wrong
> data anywhere.
>
> The Q-Link mode sync is OPTIONAL: its prebuilt device pieces ship in
> the zip's `mode-sync/` folder (Sidekick panel add-in + our bridge
> .so + a quickstart README). Install once with MPC Developer Mode over
> SSH (`sh install.sh -y`), add the community `addin-restore` patch for
> reboot persistence, done. Without them every mixer feature works
> exactly as before; only the MPC's mode stays manual.

### Added
- **Q-Link mode sync (v1.5.0, the headline): switching an E16 Q page
  now switches the MPC's Q-Link mode with it.** Page 11 (PROJECT 1)
  sets Project 1, page 12 (PROJECT 2) Project 2, page 15 (TRACK) Track,
  page 16 (QLNK) Screen. The MPC's Lua API can neither read nor set the
  mode, so the sync travels through the vendored Sidekick panel add-in
  (github.com/jhirn/mpc-sidekick, MIT; manifest trimmed: no relay, no
  web server): our script appends one line to the add-in's shared
  panel-cmd file through `oxie16bridge.so` (a fork of their bridge.c),
  and the add-in injects the panel MIDI inside the MPC app. The
  "Project" panel note cycles Project 1 -> Project 2, so Project
  targets anchor on the Track note first (QEMU finding). On the wire
  nothing changes: CC traffic stays exactly protocol v3. Without the
  add-in or the bridge the script logs one hint and degrades to the
  manual mode, v1.4.9 behavior, nothing breaks. `tools/oxie16-mode-daemon.sh`
  validates the whole chain inside QEMU before any device install.
- **Three new Q pages (v1.4.9): PROJECT 1 (cell 11), PROJECT 2 (cell
  12) and TRACK (cell 15).** The learnable Q-Link modes become E16
  pages: every Q page shows and turns the 16 Q-Link slots of the mode
  the MPC is in, with labels, value texts, thematic colours and rings
  exactly like page 16. The three spare cells are gone: all 16 cells
  are live, and the picker overview labels them (`PROJ1`, `PROJ2`,
  `TRACK` replace the `-` spares). Learning runs per pull-down
  (page 2 > Current Control > Learn) as before.
- The release zip now carries a `mode-sync/` folder with the prebuilt
  device pieces (nothing to compile, no docker) and documents BOTH
  install paths: `scp` + `install.sh` over root SSH, or entirely on
  the MPC through the developer panel's on-screen terminal (SHIFT +
  MENU), which only needs the MPC online — the zip's `mode-sync/
  README.md` quickstart covers both. The docs describe the full
  add-in flow (USER_MANUAL, DEPLOY_TOOLCHAIN, the vendored source
  with its provenance README in `tools/sidekick-addin/`).

## v1.2.2

*(Released 09.12.2026. Bundles the internal v1.3.0..v1.4.8 line.)*

> Deploy BOTH sides: `script/e16mixer.lua` on the E16 (disk mode + launcher reload)
> AND the signed MPC pair `OXIE16.lua` + `OXIE16.ini` (build_sign flow,
> then restart the MPC script service). The MPC boot banner reads
> `mixer v1.4.8 V119`. The launcher firmware stays stock (v119,
> RT_MAX_PAGES 16) -- no firmware update is needed. A half deploy mixes
> the page layouts (the E16 prints pages the MPC no longer answers).

### Added
- **Bank B (v1.3.0..v1.4.3):** a second bank of pages drives the
  project's submixes, returns and outputs, resolved by track TYPE at
  first use (any track count; the resolve logs its numbers). VOL B:
  submix volumes (returns third row, outputs top row). PAN B: their pans
  (outputs included, v1.4.4). SND B1-4: the submix sends -- returns and
  outputs carry no sends and stay dark there.
- **Encoder press actions (v1.4.5/v1.4.8):** a press pans that channel to
  the center (PAN A/B, the ring snaps to the seam at once), toggles the
  channel's mute (VOL A/B, the cell prints `MUTE`), or toggles a send
  between 0% and 100% (SND A/B: any value above 0 goes to 0, from 0 it
  goes to 100%, no old-value memory). Presses on dark channels and with a
  popup open do nothing; press-and-hold + turn stays the fine adjust and
  never presses.
- **The comfort page layout (v1.4.7):** read from the bottom-left: VOL A,
  VOL B, (spare), QLNK; above that PAN A, PAN B, (two spares); the sends
  on the two top rows (SND A1-4 below SND B1-4). The page map lives in
  BOTH files (`@scene pages` + PNAME in the scene, `PAGES` in the MPC
  script) and the picker prints exactly this map: every label sits above
  the knob that opens it.

### Changed
- **The channel model (v1.4.6):** channel 1 is the BOTTOM-LEFT knob on
  every page. The launcher's encoder ids count top-down; the scene flips
  them through one self-inverse table (FLIP), so turning the bottom-left
  knob moves Track 1 and the ring lights around THAT knob. Shift+push
  opens the page printed above the knob, directly -- the v1.4.4 page
  redirect is gone (it patched the wrong layer).
- Boot lands on VOL A (page 13); the scene enforces it, so a launcher
  restart cannot park the mixer on a live page.

### Fixed
- Bank-B slots resolve by track type, not fixed indices (v1.4.1/v1.4.3:
  project-dependent master-track layouts), the display/ring mirror
  corrections of v1.3.2/v1.4.2, the picker printing the real page map
  (v1.3.0's `@scene pages` bug), and the outputs' pan and volume on
  their PAN B/VOL B channels (v1.4.4).

### Known issues
- MPC platform bug (LIMITATIONS L17): moving a track ACROSS a mixer page
  boundary corrupts the engine's runtime slot table; reload the project
  (or restart the MPC script service) after such a move. The script logs a
  warning when it sees the duplicate-label signature.
- Returns and outputs have no sends on the device (LIMITATIONS L18):
  their SND B cells stay dark by design.

## v1.6.1 (12.12.2026)

> **MPC SIDE ONLY, Lua only:** no `meter.so` rebuild, no E16 scene change —
> build_sign + scp the pair + restart the MPC script service. The boot
> banner reads `mixer v1.6.1 V119`.

### Added
- **Peak/clip flash — CC 96..98 finally carry data.** The wire reserved
  the flash bits for the overload flash since protocol v3, but the MPC
  never sent them (the E16 scene waited in vain). Now a pair peak at
  0 dBFS (`CFG.clipAt = 0.999`, max L/R) arms its VOL B cell's bit for
  500 ms; the bitmap (bit `k` = cell `k+1`) goes out as CC 96/97/98 on
  channel 15 while VOL B is shown — change-triggered, plus a 10-tick
  heal re-send while nonzero (a lost CC 98 would otherwise eat the
  whole flash). The scene's flash wins over the meter bar and the value
  arc: the ring goes solid red ~600 ms.

### Changed
- **dBFS scale for the VU rings (was linear).** `-60 dB floor = 0`,
  `0 dBFS = 127`, 3.75 dB per ring LED; the scene's colour bands become
  dB bands: green below −22.5 dB peaks, yellow −22.5…−10.8, red above.
  A linear scale wasted the ring (−20 dBFS lit barely 2 of 16 LEDs);
  the log scale reads like a real meter. The status line prints dBFS
  now (`VU main=-6.2 ... blocks=...`). L/R handling: the C side takes
  `max(L, R)` per pair — one ring per stereo bus, and conservative for
  the clip warning.

### Known limits
- **Submix/return buses are not meterable** (field-verified 12.12.2026):
  a track routed to Submix 1 ONLY lights MAIN (device pair 0), channels
  2–29 stay silent — the buses exist inside the engine and sum into
  their output, they have no device pairs. Their VOL B cells keep the
  value arc; only the four output cells (Out 1/2, 3/4, 5/6, 7/8) meter.

## v1.6.0 (12.12.2026)

> **Deploy ALL THREE pieces:** the rebuilt `meter.so` (`tools/metering`,
> `make aarch64`, scp to `/data/mpc-addins/oxie16-meter/`), the signed MPC
> pair (build_sign flow, restart the MPC script service; the boot banner
> reads `mixer v1.6.0 V119`) AND the new E16 scene `script/e16mixer.lua`
> (disk mode + launcher reload). The feature verifies itself on boot: the
> journal logs `meter: getPairs loaded`, and while the E16 shows VOL B a
> `VU main=... blocks=...` status line every 2.5 s. Field-verified on the
> device 12.12.2026 (deployed pre-banner-bump with the v1.5.0 label).

### Added
- **VU meter rings on VOL B (the headline): while audio plays, the 16
  rings turn into per-bus peak meters.** The interposer
  (`tools/metering/meter.c`) exports `oxie16_getPairs` — all 15 device
  channel pairs (each the max of the pair's two channels, scaled 1e6)
  plus the raw WRITEI block counter, through the device-proven in-place
  bridge contract (16 integer arg slots, value-union-only writes).
  `src/OXIE16.lua` smooths with attack/decay ballistics (fresh blocks
  attack, frozen blocks decay ×0.94 per 20 ms tick) and sends each cell's
  level as **CC 9 on the cell's channel** while the E16 shows VOL B:
  on change only, biggest delta first, at most 16 per tick, never on the
  `%25` resync-burst ticks (the E16 midi-in drops burst tails). The scene
  (`script/e16mixer.lua`) stores VU page-independently and paints the
  meter bar over the value arc: green to LED 10, yellow 11–13, red 14–16,
  at the arcs' own `dim()` level. Priority: a red overload flash wins,
  the OWN turn window wins (a turned knob keeps its value arc), VU > 0
  beats the value arc, silence returns the arc. The four top-row cells
  are the VERIFIED output pairs 0–3 (Out 1/2 = MAIN, 3/4, 5/6, 7/8);
  the submix/return cells stay DARK until the peaks dump says which
  device pairs carry them (route a loud track to Submix 1 only, read the
  peaks line, fill `METERPAIR` cells 0–11 in `src/OXIE16.lua`).
- 2.5 s pipeline status line (`VU main=.. out34=.. out56=.. out78=..
  blocks=..`) while any page is shown: blocks ticking proves the
  interposer chain end to end.
- `CFG.meterVU` (default `true`) gates the VU sends; the metering read
  itself always runs (the status line doubles as the chain's heartbeat).

### Fixed
- `script/e16mixer.lua`: the VU table's `local` declaration sat BELOW
  `paintRing`, so the meter read would have resolved to a nil GLOBAL and
  crashed `paintRing` on every VOL B repaint. Moved above `paintRing`
  (caught in review, never on a device).
- `src/OXIE16.lua`: the `package.loadlib` success path now checks
  `type(f) == "function"` — a missing export logs `getPairs export
  missing` instead of silently logging `loaded` and doing nothing.

### Changed
- `src/OXIE16.lua`: banner v1.6.0; protocol doc `docs/PROTOCOL.md` gains
  the CC 9 row; the scene header documents CC 9.

## v1.5.0 (12.12.2026)

> **MPC SIDE ONLY:** the E16 scene stays at v1.4.9a (nothing changed in
> `script/e16mixer.lua`). Deploy a fresh `build/OXIE16.lua` (build_sign
> flow, then restart the MPC script service); the boot banner reads
> `mixer v1.5.0 V119`. The mode sync needs two extra pieces on the
> device, both one-time: the Sidekick PANEL ADD-IN, vendored as source in
> `tools/sidekick-addin/` (panel.c, MIT, byte-exact from upstream; the
> manifest is trimmed: no relay, no web server, no extra controller
> script; build panel.so with the docker arm64 command in its README and
> copy panel.so + sidekick.conf + addin.manifest to
> `/data/mpc-addins/sidekick/`), and our `tools/oxie16bridge.so` built
> from `tools/oxie16bridge.c` copied to
> `/data/mpc-addins/oxie16/oxie16bridge.so`. Without either piece the
> script logs one hint and the mode stays manual -- the mixer itself is
> unaffected. Validate in QEMU first with `tools/oxie16-mode-daemon.sh`
> (stand-in for the add-in inside the guest). Fallback: the upstream
> Sidekick release zip installs the untrimmed set (its install.sh is the
> upstream-tested path). On the Live III the /run registration the
> installer writes is cleared by a reboot: install the community
> `addin-restore` patch (open-mpc/mpc-vst-plugins, in the Plugin
> Manager's patches section) once and every power cycle self-heals with
> one automatic MPC restart -- no SSH ritual.

### Added
- **Q-Link mode sync (the headline feature): switching an E16 Q page
  now switches the MPC's Q-Link mode with it.** Page 11 (PROJECT 1)
  sets mode 4, page 12 (PROJECT 2) mode 12, page 15 (TRACK) mode 5 and
  page 16 (QLNK) mode 15 (Screen context). Mode numbers are the
  Sidekick overlay tiles. The command travels as one line
  `<seq> qlink mode <n>` appended to `/dev/shm/mpc-sidekick/panel-cmd`
  (the add-in's shared folder) through `oxie16bridge.so`, a fork of
  Sidekick's bridge.c (MIT, credited in the file header) that appends
  atomically with its own seq+1. The add-in inside the MPC app injects
  the panel MIDI; the "Project" panel note 0x3b CYCLES Project 1 ->
  Project 2, so Project targets anchor on the non-cycling Track note
  0x3c first (QEMU finding, ACVG instance, 12.12.2026).
- **Deliberate degradation:** with no bridge .so or no add-in the
  append fails, the script logs ONE hint (`mode sync: bridge not
  found` / `panel-cmd append failed`, never both twice, plus an
  `available again` line on recovery) and every mixer feature works
  exactly as v1.4.9 -- the mode just stays manual.
- `tools/oxie16bridge.c` (new): the bridge fork, `oxie16_cmd` symbol,
  two string args, 48-char line cap, max 31 old lines kept, tmp+rename.
- `tools/oxie16-mode-daemon.sh` (new): QEMU-only stand-in for the
  add-in. Watches panel-cmd inside the guest and translates each
  `qlink mode <n>` into the panel-note sequences (4: 3c 3b, 5: 3c,
  12: 3c 3b 3b, 15: 3f, 300 ms presses) through /run/mpcsurface.fifo.
  Never run it on the device; there the add-in does this job.

### Changed
- `src/OXIE16.lua`: the QMODE/SYNC_DIR/sendMode block after `log()`,
  the page switch calls `sendMode(QMODE[page])` once per NEW page, the
  loadlib lookup is hardened against a missing `package` global
  (pcall'd wrapper; a missing table reads as "bridge not found", not
  as a callback error), banner v1.5.0.

### Tests
- test_mpc: entering 11/12/15/16 sends modes 4/12/5/15 through the
  mocked bridge (path, symbol, folder and command line asserted,
  re-entry re-asserts, value pages send nothing); a missing bridge and
  a failing append log their hints and never break HandleMIDICC.
  The suite is now 19 tests.

## v1.4.9 (12.12.2026)

> **BOTH SCRIPTS:** the page layout grew. The three spare cells are Q pages
> now (11 PROJECT 1, 12 PROJECT 2, 15 TRACK) -- deploy the new
> `script/e16mixer.lua` (disk mode + launcher reload) AND a fresh
> `build/OXIE16.lua` (build_sign flow, then restart the MPC service). The
> boot banner reads `mixer v1.4.9 V119`. A half deploy leaves the new
> pages dark on one side (an old MPC treats them as spare and answers
> nothing; an old scene keeps the cells dark) -- no wrong data anywhere,
> but do both.

### Added
- **Three new Q pages: PROJECT 1 (cell 11), PROJECT 2 (cell 12) and
  TRACK (cell 15).** The learnable Q-Link modes become E16 pages: every
  Q page shows and turns the 16 Q-Link slots of the mode the MPC is
  currently in -- labels, value texts, thematic colours and rings exactly
  like page 16. The Q-Link mode itself is switched BY HAND on the MPC
  (hold the Q-Link button, tap the mode tile); the Lua API can neither
  read nor set it, so E16 page and MPC mode must be flipped together.
  Learning runs per pull-down (page 2 > Current Control > Learn) with the
  mode staying put.
  - `src/OXIE16.lua`: `PAGES` 11/12/15 carry `prop = "Q"` descriptors,
    the new `isQ()` predicate replaces the nine `cur == QPAGE` gates
    (readValues, sendState, refresh + bindNative, the qsN re-push,
    sendValues, the press dispatch, the bound-turn metering, pollQ),
    banner v1.4.9. `emptyPage` never fires now (all 16 cells are live).
  - `script/e16mixer.lua`: `P1/P2/PTRK` constants, the `isq()` helper
    replaces the twelve `pg == QPAGE` gates, `PNAME` names the three
    cells, and the `dead()` spare-page guard is gone with all six of its
    call sites -- all 16 cells are live now. The `--@scene pages=` header
    names the picker cells too: `PROJ1`, `PROJ2` (11-12) and `TRACK` (15)
    replace the three `-` spares, so the picker overview labels all 16
    cells (v1.4.9 field fix, same day).

### Tests
- test_mpc: pages 11/12/15 land as Q pages (the native binding stays
  bound across a 16 -> p switch, no duplicate adds, the landing
  re-sweeps the slot state, a 14-bit pair is consumed and never reaches
  the software write path).
- test_e16: the page-11 landing asserts the new Q-page behavior (the
  turn sends its QDELTA pair, the press goes out); the dark-page press
  assertion became the PROJECT 1 press.

## v1.4.8 (09.12.2026)

> **BOTH SCRIPTS:** the press gate moved. The scene now sends CC 127 on
> every LIVE page (only the dark pages stay silent), and the MPC gains the
> send action -- deploy the new `script/e16mixer.lua` (disk mode + launcher
> reload) AND a fresh `build/OXIE16.lua` (build_sign flow, then restart the
> MPC service). The boot banner reads `mixer v1.4.8 V119`. A half deploy
> leaves the feature dark (an old MPC ignores the send press; a new MPC
> without the new scene gets no press on the SND pages at all) -- no wrong
> data anywhere, but do both.

### Added
- **The SND pages' press toggles the send between 0% and 100% (field
  request, 09.12.: a send press toggles between 0% and 100%, any value
  above 0 goes to 0 first, and from 0 the press bounces to 100% and
  back).** Any value above 0 goes to 0,
  from 0 the press goes to 100%, the next press is back at 0 -- no memory
  of the old value, the pair 0 <-> 100% is the whole state. The ring snaps
  at once (the same immediate push as the pan press; a press sends no
  turn, so the E16's echo window is idle). Dark channels stay inert: the
  returns (SND B's third row) and the outputs (its top row) carry no
  sends, the press dies at the slot guard.
  - `src/OXIE16.lua`: `applySendToggle` (the property first, the
    `GetSendN()` fallback, the two-path `write()` every other value write
    uses), press dispatch on `Send1..4`, banner v1.4.8. The heartbeat
    comment now admits the 2.5 s heal sweep as the other idle traffic on
    the Q page (it claimed "nothing else is sent while idle").
  - `script/e16mixer.lua`: `onEncoderRelease` sends the press on every
    live page (`not dead(pg)`); the dark pages alone keep it silent -- the
    MPC decides by page what it does.

### Tests
- test_mpc: the SND A toggle cycle (a turn to 49%, then press -> 0 ->
  100% -> 0%, `SetSend1` counted, ring pushes 0 and 16383), the SND B
  submix toggle, and the dark rows' inertness; the old "presses on the
  sends do nothing" test now covers only the dark probes (a return, a
  dark VOL channel, a popup). mock_mpc counts the `SetSendN` calls.
- test_e16: the SND A1 probe now expects CC 127 (count 5); the dead page
  stays silent.

## v1.4.7 (09.12.2026)

> **BOTH SCRIPTS:** the page table moved, and it lives in BOTH files -- the
> scene's `@scene`/PNAME picker print and the MPC's `PAGES` descriptors must
> stay in sync (the MERKSATZ: two places). Deploy the new
> `script/e16mixer.lua` (disk mode + launcher reload) AND a fresh
> `build/OXIE16.lua` (build_sign flow, then restart the MPC service). The
> boot banner reads `mixer v1.4.7 V119`. A HALF deploy mixes the layouts:
> the E16 would print the new pages while the MPC still answers CC 99 with
> the old ones -- every page but VOL/VOL B would show the wrong data.

### Changed
- **The comfort page order (field request, 09.12.: keep the bottom row
  VOL A, VOL B, dark and Q-Links, put PAN A / PAN B on the second row,
  and move the sends up onto the two TOP rows).** Read from the bottom-left:
  13 VOL A, 14 VOL B, 15 dark, 16 QLNK; above that 9 PAN A, 10 PAN B,
  11-12 dark; the sends moved UP to the two top rows: 5-8 SND A1-4,
  1-4 SND B1-4. The CHANNELS did not move one bit: channel 1 stays the
  bottom-left knob on every page (the v1.4.6 FLIP/CELL mapping is
  untouched) -- only the page numbers changed their content.
  - `script/e16mixer.lua`: `@scene pages` + `PNAME` (both, in sync),
    P_SND/P_PAN/PPANB/PSNDB/QPAGE = 5/9/10/{1..4}/16, `dead(p)` now the
    three spare cells 11, 12, 15. Boot: the scene now forces VOL A itself
    (the launcher boots g_page 1, and page 1 is a LIVE page now, SND B1).
  - `src/OXIE16.lua`: the `PAGES` descriptors in the new order, QPAGE 16,
    the boot page stays 13, banner `mixer v1.4.7 V119`.
- The press routing, mute/pan-center actions, flash bits, Q-Link binding
  and all wire constants are page-agnostic or constant-keyed: no behavior
  change beyond which page number carries which content.

### Tests
- test_mpc and test_e16 renumbered to the new pages (Q 16, PAN A 9,
  PAN B 10, SND A1 5, SND B1 1, dark 11). The landing test now checks the
  bottom-right knob (e.id 16) for QLNK and a PAN-row spare (e.id 11) for
  the dark landing; the boot stays 13.

## v1.4.6 (09.12.2026)

> **SCENE ONLY:** the model correction lives entirely in
> `script/e16mixer.lua` (FLIP at turn/press/ring, the S redirect removed);
> `src/OXIE16.lua` is untouched, so deploy the scene alone (disk mode +
> launcher reload) -- but if v1.4.4/v1.4.5 have not gone out yet, this
> deploy carries all three sections at once (both scripts, MPC service
> restart after the E16 reload). The boot banner still reads whatever
> MPC build is deployed; the scene prints its own v1.4.6 note.

### Changed -- the model correction
- **The launcher's encoder ids run TOP-DOWN; the mixer counts channels
  from the BOTTOM-left (field request, 09.12.: the mixer was counting
  top-down again; count from the bottom-left on every page, as asked
  many times before).** Channel 1 = the bottom-left knob = e.id 13; the ring chain
  position k sits at knob e.id k; the display grid draws top-down (cell
  1 = top-left). The scene now owns the whole mapping through FLIP, one
  self-inverse vertical flip used in both directions:
  - `onEncoderTurn` flips `e.id` through FLIP before anything else --
    turning the bottom-left knob moves Track 1, on EVERY page (volume,
    pan, sends, Q-Links).
  - `onEncoderPress/Release` flip the press id the same way -- a press
    on the bottom-left knob is channel 1's mute/pan-center/Q-toggle.
  - `paintRing` draws channel c's ring at chain position `FLIP[c]` --
    the ring lights around the knob you turned, not the one above it.
    Flash bits (CC 96-98) stay channel-keyed and follow automatically.
  - The ring-less fallback (`leds.updateByIndex`) flips too; the display
    cells keep `CELL` (= the same table) and the labels already read
    from the bottom-left.
- **The v1.4.4 page redirect (S/exp) is GONE.** It patched the wrong
  layer: with top-down ids, the picker's top-down print already sits at
  its top-down knob, so the label printed above a knob IS the page that
  knob opens -- bottom-left opens VOL A directly, top-right opens QLNK.
  `onPageChange` now just paints the landing and announces it on CC 99;
  no hop, no expected flag, no ping-pong to guard.
- The evidence, six field findings that all said the same thing: the
  EROT-era "encoder 13 is actually 1" (confirmed "final" then), the
  v1.3.2 report that the encoders counted bottom-left while the LEDs
  counted top-left (the FLIP worked, the identity did not), the v1.4.1
  report that the counting starts top-left, the v1.4.2 "the order is
  broken" (the CELL mirror patched the display), the v1.4.4 picker
  print, and today's report that the mixer counted top-down again. The
  v1.4.0 "ONE coordinate space" (channel = e.id) was the regression;
  v1.4.2's CELL and v1.4.4's S were compensations on the wrong layers.

### Tests
- test_e16 drives the bottom-left knob by its true id everywhere (turn
  e.id 13, press id 29); a press on the top-right knob (id 20) now
  asserts channel index 15. The ring helpers assert channel c's ring at
  chain FLIP[c], the fallback test expects chain 13. The two redirect
  tests became landing tests: pages stay where the launcher puts them
  (boot 13, e.id 13 = VOL A, e.id 4 = QLNK, e.id 1 dark and inert, a
  picker press opens exactly the printed page, one announce per landing).

## v1.4.5 (09.12.2026)

> **BOTH SCRIPTS:** the press now acts on the value pages too, so deploy the
> new `script/e16mixer.lua` (disk mode + launcher reload) AND a fresh
> `build/OXIE16.lua` (build_sign flow, then restart the MPC service). The
> boot banner reads `mixer v1.4.5 V119`. If v1.4.4 has not gone out yet,
> this deploy carries both sections at once.

### Added
- **The encoder press acts on the mixer pages (field request, 09.12.: a
  pan press snaps that channel's pan to the center, a volume press
  toggles its mute).**
  - **PAN A / PAN B:** a press pans that channel to the center; the value
    push snaps the ring to the top seam at once. Dark channels do nothing.
  - **VOL A / VOL B:** a press TOGGLES that channel's mute (press again to
    unmute -- a one-way mute would leave no way back from the E16). A muted
    channel's cell prints `MUTE` instead of its 4-char name: the label
    returns on unmute, an unmute on the MPC itself repaints within half a
    second (the name poll), and the L17 duplicate detector keeps reading
    the real names. The mute rides the same two-path write as the pan
    (SetMute + the boolean Mute property, both pcall-guarded); VOL B
    reaches the submixes, the returns and the 4 outputs.
  - **Fine mode stays a fine mode:** a press+hold+turn never sends a press
    (the qpt guard now arms on every page, not just the Q page), and the
    sends and dark pages keep their press silent.

### Tests
- mock_mpc models the boolean Mute property with SetMute/GetMute on every
  track (normal, submix, return and output alike).
- New MPC tests: the VOL press toggles (SetMute, the MUTE label, the name
  back on unmute); a muted channel keeps printing MUTE across a page round
  trip and an external unmute repaints; the PAN press centers (SetPan 0.5,
  the ring push 8192); VOL B presses mute submixes and outputs; send pages,
  dark channels and popups ignore the press.
- New E16 tests: a press on VOL A / PAN A / VOL B / PAN B sends CC 127 with
  the channel index; a held fine turn does not; send and dead pages stay
  silent. The Shift+push redirect test now expects the PAN B press.

## v1.4.4 (09.12.2026)

> **BOTH SCRIPTS:** deploy the new `script/e16mixer.lua` (disk mode +
> launcher reload) AND a fresh `build/OXIE16.lua` (build_sign flow, then
> restart the MPC service -- the E16 reboots first, the service restart
> follows, as ever). The boot banner reads `mixer v1.4.4 V119`. The
> launcher firmware stays STOCK (RT_MAX_PAGES 16 the only exception, as
> since v119). This release also carries the never-deployed MPC-side work:
> v1.4.3 (bank B resolved BY TYPE) and the v1.4.3a send fix (the Q-page
> full streams only leave on an empty wire).

### Changed
- **The pages follow the picker (field finding, 09.12.: Shift at the
  bottom-left must reach what sits at the bottom-left).** The stock
  launcher prints page N at the top-down picker cell N while its knobs
  count bottom-up, so the page table now reads like the printed picker:
  1-3 dark, 4 QLNK (top-right cell), 5-8 SND B1-4, 9-12 SND A1-4,
  13-16 VOL A / VOL B / PAN A / PAN B (the bottom row), boot on 13 (VOL A).
  The picker overview, the mixer grid and the knob layout all read from
  the bottom-left now -- internally invisible: the titles show names,
  never numbers, and the MPC only ever sees final page numbers.
- **The Shift+push redirect: the knob under a printed picker label opens
  exactly that label.** A launcher page switch lands on page N at knob N
  (bottom-up ids); the scene hops every unannounced landing through `S`,
  the self-inverse vertical flip (`S[1] = 13`: the bottom-left knob opens
  VOL A, the label printed above it; the top-right knob opens the Q-Links).
  The hop announces itself in an expected flag before `controller.setPage`
  (which fires `onPageChange` synchronously), so the landing is consumed
  and nothing ping-pongs -- `S` being an involution, an unannounced second
  hop would oscillate forever. A press with the picker open runs the same
  launcher path and gets the same treatment. CC 99 carries the FINAL page:
  the redirect runs synchronously inside `onPageChange`, before the
  announce. The old behaviour survives on a pre-V119 launcher (no
  `setPage`): the landing stays as the launcher set it.

### Fixed
- **PAN B shows and pans the first 4 master outs (field finding, 09.12.:
  the master outs were still missing on PAN B while VOL B had them).** The
  v1.3.1 note "masters have no pan or sends" was half an assumption: the
  no-sends half is field-probed (the SND B pages keep the return and
  output channels dark, unchanged), the no-pan half was never probed and
  the field asks for the outs on PAN B. slot() now routes the top row to
  the first 4 outputs on VOLUME B AND PAN B, and the applySet guard opens
  for PAN B; SND B stays dark. The write stays pcall-guarded either way
  (a bus without a Pan property simply does not move).

### Tests
- mock_e16 models the launcher's page controller: `controller.setPage`
  (validated, fires `onPageChange` synchronously, always -- even to the
  same page) and `m.showpage(p)` (the launcher's own `show_page` path:
  Shift+push and picker press). `getPage` reports the live state; the
  launcher boots on page 1.
- New E16 tests: the boot hops to page 13; Shift+push knob 1 -> VOL A,
  knob 16 -> QLNK, knob 13 -> the dark page 1 (and a turn there sends
  nothing); a same-page landing stays put; no ping-pong after a hop; CC 99
  carries the final page; a picker press opens the label printed above
  the knob. MPC tests renumbered to the new table (Q entry 4, PAN A 15,
  VOL B 14, PAN B 16, SND B1 5); the PAN B test now asserts output 1's
  SetPan, the SND B test locks the outputs' send channels dark as well.

## v1.4.3 (09.12.2026)

> **MPC SCRIPT ONLY:** the E16 scene (`e16mixer.lua`) and the launcher
> firmware are unchanged -- deploy just `build/OXIE16.lua` (build_sign
> flow) and restart the MPC service. The boot banner now reads
> `mixer v1.4.3 V119` (the "V120" name is finally gone with it).

### Fixed
- **bank B identifies its slots BY TYPE, never by index (field finding,
  09.12.: PAN B had everything but in the wrong order, and the last two
  normal tracks sat where the master outs belonged -- a fixed track
  count can never hold, the count is project-dependent).**
  The v1.4.1 fix read masterTracks on fixed indices (0..7 submixes,
  8..11 returns, 12..15 outputs) -- a layout probed in ONE project state
  that turned out to be project-dependent: in a 27-track project normal
  tracks sit in the table where the outputs were expected, so the top row
  panned tracks 26/27 instead of the output buses. resolveB now scans the
  whole table (0..127, counted via GetCount/SizeMasterTracks/Count when the
  API offers them, else to the first hole) and classifies every slot by
  its Type: "Send" -> returns, "Output" -> outputs, "Submix" -> submixes
  (assumed string; IsTrackMaster() as the pcall-guarded fallback for
  unknown types). Normal tracks that spill into the table match nothing
  and are skipped, so ANY track count resolves. One compact layout dump
  (index=Type[Name]) rides along in the log once per resolve -- if the
  counts ever come out wrong again, that line holds the device's exact
  layout.
- The scan keeps all 16 outputs (field info, 09.12.: the counts are fixed
  on the device -- 8 submixes, 4 return tracks, 16 master/output tracks -- the
  MPC builds Out 1/2..31/32); VOL B still shows the first four, and the
  resolve log reports the true count: expect "8 submixes, 4 returns, 16
  masters resolved" plus a "the top row shows the first 4" hint.
- Returns and outputs carry no sends on the device (field info, 09.12.:
  neither returns nor master outs have sends), so the SND B
  pages (9-12) show the 8 submixes only: the third row (returns) and the
  outputs stay dark there, like the outputs already do on PAN B. Volume
  (VOL B) and pan (PAN B) keep working for returns; mock and tests now
  model the missing sends (mock track of type "Send"/"Output" has none,
  new test keeps the return's SND B channel dark, the PAN B test asserts
  the return's SetPan).
- docs/TESTS.md no longer mirrors the test sources byte-exact (mock_mpc,
  mock_e16, test_mpc, test_e16, harness, static_check, run_tests.sh,
  .luacheckrc): every fence cost an md5-gated re-splice on each change while
  adding nothing over the repo files themselves. The sections keep their
  descriptions and point at the sources; the doc shrank from 2547 to 257
  lines and needs no more fence maintenance.
- The three stale "V120 firmware" comments in the script header are gone
  (the stock launcher draws its grid top-down, the scene mirrors the
  cells; there is no V120).

## v1.4.2 (08.12.2026)

> **E16 SCENE ONLY:** the launcher firmware stays STOCK (the never-released
> "V120" flip build was reverted from the tree -- the launcher draws its grid
> top-down, as it always did) and the MPC script is unchanged (the deployed
> v1.4.1 build stays). Deploy just the new `script/e16mixer.lua` (disk mode +
> launcher reload, then restart the MPC service). The MPC banner still reads
> `mixer v1.4.1 V120` -- the "V120" there is a stale name, no such firmware
> exists; the next MPC-side release drops it.

### Fixed
- **The display reads from the bottom-left on the STOCK launcher (field
  finding, 08.12.: the order was wrong on everything again, the counting
  starts top-left instead of bottom-left; probes: the track 1 label sat top-left,
  the ring lit around the turned knob, and the "V120" flip build had never
  been flashed).** Two truths from those probes: the LED chains already run
  bottom-up (chain position 0 = the bottom-left ring), so the v1.4.0
  `ring_phys()` chain remap rested on a wrong assumption and would have put
  every ring on the wrong knob -- and the launcher is to stay generic, so
  the planned grid flip was reverted before release. The scene mirrors the
  one thing it can change itself: the cell index at `slots.update` (`CELL`:
  channel i's label and value text land on the vertically mirrored cell).
  Rings, data, turn and push paths keep the identity -- ring i is around
  knob i, channel 1 is the bottom-left knob, its ring and its cell.
- The picker overview (Shift+tap) keeps the launcher's stock top-down
  drawing: page 1 VOL shows at the top-left cell while its Shift+push knob
  is the bottom-left one. The push binding itself is correct (knob N selects
  page N); only the overview grid is mirrored, and that is not fixable from
  a scene.

### Changed
- The launcher tree (`e16-sdk-examples`) is back to the stock drawing order:
  the `screen.c` grid flip and the `port_e16.c` `ring_phys()` remap are
  gone; the only non-stock behaviour remains RT_MAX_PAGES 16 (v119).

## v1.4.1 (08.12.2026)

> **MPC SCRIPT ONLY:** the E16 scene (`e16mixer.lua`) and the E16 firmware
> are unchanged -- deploy just `build/OXIE16.lua` (build_sign flow) and
> restart the MPC service. The boot banner now reads `mixer v1.4.1 V120`.

### Fixed
- **bank B resolves from masterTracks, not a normalTracks name scan (field
  finding, 08.12.: submixes 4-8, returns 1-4 and outputs 1-4 were all
  missing).** The v1.3.0 resolve scanned normalTracks 0..31 for
  submix/return Type or Name matches and took masterTracks 0..3 as the
  first four master buses -- both wrong. The field-probed masterTracks
  layout is the bank-B home itself: 0..7 = Submix 1..8, 8..11 = Return
  1..4, 12..15 = Out 1/2..Out 7/8, so masterTracks 0..3 are the first four
  SUBMIXES and the output buses were unreachable; and the one big pcall
  around the scan let a single throwing normalTracks access abort the
  whole resolve, the master loop included, leaving most of bank B dark.
  `resolveB()` now takes the 16 masterTracks slots on the probed indices
  with a per-slot pcall: no property reads at all, renamed submixes and
  returns keep working, and one unreadable slot only darkens its own
  channel. The resolve log line is unchanged -- the field check must now
  read "bank B: 8 submixes, 4 returns, 4 masters resolved".

## v1.4.0 (08.12.2026)

> **BOTH SCRIPTS:** deploy the new `e16mixer.lua` AND `build/OXIE16.lua`
> together -- both sides use the identity everywhere and CC 99 means the
> new page numbers. No firmware flash: the launcher keeps its stock drawing
> order (see v1.4.2 for how the display reads bottom-up).

### Fixed
- **ONE coordinate space, counted from the bottom-left (field finding,
  08.12.: PAN A and bank-B volume/pan misbehaved -- the encoders count
  bottom-left while the LEDs count top-left, so count from the
  bottom-left).** The launcher numbers its
  encoder events BOTTOM-UP (e.id 1 = bottom-left) and chains its LED rings
  bottom-up too (chain position 0 = the bottom-left ring, field-probed),
  but draws its display grid TOP-DOWN; the v1.3.2 fix mirrored every event
  by hand in the scene (FLIP) and the MPC script (EROT) instead of fixing
  the root cause -- and that era's "the leds count from the top-left"
  observation was itself the FLIP remap of the turns, not the chain
  wiring. v1.4.0 made both scripts the identity: channel 0 = the
  bottom-left knob and its ring. The display cell mirror followed in
  v1.4.2 (scene-side, the launcher stays stock). FLIP and EROT are gone
  from both scripts; every access is the identity.

### Changed
- **New page numbers, read from the bottom-left (3rd field iteration):**
  1-4 = the bottom row VOL A, VOL B, PAN A, PAN B; 5-8 = SND A1-4;
  9-12 = SND B1-4; 13-15 dark; 16 = QLNK (the top row). The boot page is
  1 (VOL A), the Q page moved 4 -> 16, so CC 99 page values shift
  accordingly (both scripts together, as above).
- The Shift+push page binding: page N is selected by knob N (the knobs
  count bottom-up, page 1 = the bottom-left knob). The picker overview
  grid itself keeps the launcher's stock top-down drawing (see v1.4.2).
- Bank B keeps its row order (submixes on the bottom two rows, returns
  on the third, masters on the top row) but the channels are now the
  identity: submix 1 = channel 1 (bottom-left), master 1 = channel 13
  (top-left).
- `M.QROT` in the test mock is the identity; tests and mocks updated
  (Q page 16, PAN A page 3, boot page 1, encoder ids 1/17 for slot 0).

## v1.3.2 (08.12.2026)

> **BOTH SCRIPTS:** flash the new `e16mixer.lua` AND redeploy
> `build/OXIE16.lua` together -- CC 99 means the new page numbers
> again, and the FLIP fix only works when both sides agree.
> No firmware update needed (v119 stays).

### Fixed
- **The knob under a label now drives that label (field finding, 08.12.:
  "encoder 1 (top-left) did what encoder 1 (bottom-left) should --
  vola1; the label sat correctly bottom-left, but the logic had moved
  to the wrong encoder; the sends were completely misassigned too").
  The launcher numbers its encoders BOTTOM-UP (e.id 1 = bottom-left)
  but draws the channels TOP-DOWN -- panel and display are vertically
  MIRRORED, and only the feedback path (EROT) had been calibrated for
  it. The scene now mirrors the turn/push paths too (the FLIP table),
  and the bank-B slot lookup goes through EROT like bank A always
  did, so every submix/return/master sits under its own label: bank B
  reads submixes 1-8 on the bottom two rows, returns on the third and
  the masters on the top row (VOLUME B only).

### Changed
- **Grid layout, read from the bottom-left (2nd field iteration):**
  13-16 = the bottom row VOL A, VOL B, PAN A, PAN B; 9-12 = SND A1-4;
  5-8 = SND B1-4; 1-3 dark; 4 = QLNK (the top row). The boot page stays
  13 (VOL A). The Q page moved 16 -> 4, so CC 99 page values shift
  accordingly (both scripts together, as above).
- The Shift+push page picker keeps the firmware-mirrored knob position
  (page 13 = the physically top-left knob): the launcher binds it by
  encoder id and a scene cannot remap the picker.

## v1.3.1 (08.12.2026)

> **BOTH SCRIPTS + page renumbering:** deploy the new `e16mixer.lua` AND the
> new `build/OXIE16.lua` together -- CC 99 now means the NEW page numbers.
> No firmware update needed (v119 stays).

### Added
- **Bank B mixer pages:** VOL B (page 5), PAN B (page 6) and SND
  B1-4 (pages 1-4) control the rest of the mixer -- 8 submixes, 4
  returns and (on VOLUME B only, since masters have no pan or
  sends) the first 4 master buses. Until now only normalTracks 0-15
  were reachable, which on the field device meant the 14 tracks
  plus 2 submixes; the other submixes, the returns and the masters
  had no controller at all. The bank-B slots are resolved ONCE per
  session (lazily, at the first bank-B access -- a scan costs ~3 ms
  per native read) by scanning normalTracks slots 0-31 for
  submix/return tracks by Type or Name (the MPC defaults
  "Submix n"/"Return n" match) plus masterTracks 0-3. Unresolvable
  channels stay dark (colour 0), and the resolve logs "bank B: N
  submixes, N returns, N masters resolved".

### Changed
- **The page map mirrors the E16's 4x4 grid, read from the bottom-left:**
  page 13 = VOL A, 14 = PAN A, 15 dark, 16 QLNK (the bottom row),
  9-12 = SND A1-4, 5 = VOL B, 6 = PAN B, 7/8 dark, 1-4 = SND B1-4
  (the top row). The boot page is 13 (VOL A). VOL and PAN keep their
  old numbers (13/14) from the pre-bank layout, so the muscle memory
  for the two main pages survives; only the sends moved (9-12 for
  bank A, 1-4 for bank B).
- **Page picker names fixed:** the Shift-tap overview reads the
  `--@scene pages=` declaration header, which still carried the old
  layout -- the picker showed the old page names even though the
  pages themselves were already renumbered. The header now matches
  `PNAME`; both must stay in sync on every layout change.
- The MPC script now models a page as a DESCRIPTOR (property + bank) --
  `PAGES` entries are `{ prop = ..., bank = ... }` -- and every read,
  write, colour and label goes through the bank-aware `slot(k)` accessor.
  Missing slots (unresolved bank-B channels) read value 0, empty labels
  and colour 0 = dark rings, instead of the old default-colour zero mark.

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
  the user: real tracks should be titled "1 name" instead of just
  "track 1", and the encoder tokens should read T1, Sub1, Ret1 and
  Out1 instead of Trk. A track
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
  Submix 1 (the user: the title must name the class -- Submix 1,
  Return 1, Master 1/2 -- not "track 1"). The MPC's own Q-Link text was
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
  V111 two-detents-per-track carry is gone again (that one was wrong
  too): one detent = one channel, the ends clamp and the wall eats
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
