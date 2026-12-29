#!/usr/bin/env python3
"""Copies the two recorders into their own repositories, next to this one. Until those are published this repository stays the source:
change things here and run it again. What only belongs there (README.md, package.sh, .github, LICENSE) is not touched.

    python scripts/export-recorders.py
"""
import pathlib
import shutil

HERE = pathlib.Path(__file__).resolve().parent.parent
TRACK, OUTPUT = HERE.parent / "mpc-live-track-recorder", HERE.parent / "mpc-live-output-recorder"


def put(src, dst, *changes):
    text = (HERE / src).read_bytes().replace(b"\r\n", b"\n").decode("utf-8")
    for a, b in changes:
        if a not in text:
            raise SystemExit("%s: not found: %s" % (src, a))
        text = text.replace(a, b)
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(text.encode("utf-8"))


for d in ("src", "tests"):
    shutil.rmtree(TRACK / d, ignore_errors=True)
for f in sorted((HERE / "track-recorder").glob("src/*")) + sorted((HERE / "track-recorder").glob("tests/*.*")):
    if f.suffix in (".cpp", ".h", ".py", ".sh"):
        rel = f.relative_to(HERE / "track-recorder")
        put(f.relative_to(HERE), TRACK / rel, *([("../../tools/live-library/src/mpc_memory.h", "mpc_memory.h")] if f.name == "oxie16_trackmap.h" else []))
put("tools/live-library/src/mpc_memory.h", TRACK / "src/mpc_memory.h", ("Used by livelib (this folder) and by the Live Track Recorder plugin (../../../track-recorder).", "Also used by livelib in JoeKays/mpc-oxi-e16."))
for f in ("plugin.json", "ui.json"):
    put("track-recorder/" + f, TRACK / f)
put("scripts/build-track-recorder.py", TRACK / "build.py", ("scripts/build-track-recorder.py", "build.py"), ("scripts\\\\build-track-recorder.py", "build.py"),
    ("from the e16-main repo", ""), ("<repo>/track-recorder", "<repo>"), ("track-recorder/README.md", "README.md"))

for f in ("meter.c", "alsa_abi.h", "oxie16_flac.h", "oxie16_rec.h", "oxie16_button.h", "test_meter.c", "test_button.c", "test_rec.c", "Makefile", "addin.manifest"):
    put("output-recorder/" + f, OUTPUT / f)
for d in (TRACK, OUTPUT):
    put("LICENSE", d / "LICENSE")
print("done:", TRACK.name, OUTPUT.name)
