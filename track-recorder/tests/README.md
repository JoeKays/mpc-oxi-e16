# Host-side test harnesses (not part of the plugin build)

`tools/build.py` compiles **every** `.cpp` in `../src/` into the plugin `.so`/`.dll`.
These files are standalone Linux test programs with their own `main()`, so
they live here instead of in `src/` — otherwise they collide with `LiveTrackRecorder.cpp`
(duplicate `VSTPluginMain`, duplicate `oxie16_meter_vst`, conflicting `g_meter`
and Linux-only syscalls in the Windows native build).

* `test_trackmap.cpp` -- stand-ins with the host's class names and field
  offsets; checks that Cmd10 finds the track of a drum-track insert and of a
  submix insert, leaves an unknown instance unmapped and forgets closed ones.
* `test_solo.cpp` -- `Record Tracks` without a script: recording, file names, and
  that it leaves the work to a script that is there.
* `test_stem.cpp` — 10 instances on 5 worker threads with per-cycle barriers,
  bypass windows and start/stop from a control thread; writes WAV/FLAC stems to
  `OXIE16_STEM_DIR` for checking with `../src/verify_stem.py`.

Build on Linux (or cross-compile to Linux with zig from Windows), from this folder:

```sh
# test_trackmap
zig c++ -std=c++17 -O2 -pthread -I<sdk>/framework -target x86_64-linux-gnu \
  -o test_trackmap test_trackmap.cpp
./test_trackmap

# test_stem
zig c++ -std=c++17 -O2 -pthread -I<sdk>/framework -target x86_64-linux-gnu \
  -o test_stem test_stem.cpp
OXIE16_STEM_DIR=/tmp/stem_out ./test_stem 0 /tmp/stem_out
python3 ../src/verify_stem.py /tmp/stem_out 0
```

`test_switches.cpp` checks the two parameters of the insert. It needs the framework of the SDK:

```sh
g++ -std=c++17 -pthread -I <sdk>/framework -o test_switches test_switches.cpp && ./test_switches
```

On Linux `g++ -std=c++17` works too (add `-pthread` for `test_stem`).
