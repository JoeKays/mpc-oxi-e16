#!/usr/bin/env python3
"""Copies the recorders, the library and the web server into their own repositories, next to this one. This repository stays the source for
now: change things here and run it again. What only belongs there (README.md, package.sh, .github, LICENSE) is not touched.

    python scripts/export-repos.py
"""
import pathlib
import shutil

HERE = pathlib.Path(__file__).resolve().parent.parent
TRACK, OUTPUT = HERE.parent / "mpc-live-track-recorder", HERE.parent / "mpc-live-output-recorder"


def put(src, dst, *changes, loose=False):          # loose: a change that does not occur is fine
    text = (HERE / src).read_bytes().replace(b"\r\n", b"\n").decode("utf-8")
    for a, b in changes:
        if a not in text and not loose:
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
put("tools/live-library/src/mpc_memory.h", TRACK / "src/mpc_memory.h", ("Used by the Live Library (this folder) and by the Live Track Recorder plugin (../../../track-recorder).", "Also used by the Live Library (JoeKays/mpc-live-library)."))
for f in ("plugin.json", "ui.json"):
    put("track-recorder/" + f, TRACK / f)
put("scripts/build-track-recorder.py", TRACK / "build.py", ("scripts/build-track-recorder.py", "build.py"), ("scripts\\\\build-track-recorder.py", "build.py"),
    ("from the e16-main repo", ""), ("<repo>/track-recorder", "<repo>"), ("track-recorder/README.md", "README.md"))

for f in ("meter.c", "alsa_abi.h", "oxie16_flac.h", "oxie16_rec.h", "oxie16_button.h", "test_meter.c", "test_button.c", "test_rec.c", "Makefile", "addin.manifest"):
    put("output-recorder/" + f, OUTPUT / f)
LIBRARY, SERVER, HUB = HERE.parent / "mpc-live-library", HERE.parent / "mpc-live-web-server", "https://github.com/JoeKays/"
L, W = "tools/live-library/", "tools/live-web-server/"
for f in ("live-library.lua", "addin.manifest", "build.py", "exports.map", "test.sh", "src/live-library.cpp", "src/live-library.h", "src/mpc_files.h", "src/mpc_memory.h", "tests/test_files.lua", "tests/test_live_library.cpp", "README.md"):
    put(L + f, LIBRARY / f, *(
        ("python tools/live-library/build.py", "python build.py"), ("sh tools/live-library/test.sh", "sh test.sh"), ("tools/live-library/", ""),
        ("../../docs/HOST_INTERNALS.md", "docs/HOST_INTERNALS.md"), ("../live-web-server/README.md", HUB + "mpc-live-web-server"),
        ("(here `tools/embed-libs.py` does it)", "([`embed-libs.py`](" + HUB + "mpc-oxi-e16/blob/main/tools/embed-libs.py) is an example of a script that does it)"),
        ("or have tools/embed-libs.py do it", "or have a script do it"), ("docs/PROTOCOL.md", "docs/PROTOCOL.md of mpc-oxi-e16"),
        ("the Live Track Recorder plugin (../../../track-recorder)", "the Live Track Recorder plugin (JoeKays/mpc-live-track-recorder)")), loose=True)
put("tools/re/mpcre.py", LIBRARY / "tools/re/mpcre.py", ('"tools", "live-library", "src"', '"src"'))
put("docs/HOST_INTERNALS.md", LIBRARY / "docs/HOST_INTERNALS.md", ("[`tools/live-library`](../tools/live-library/README.md)", "[this repository](../README.md)"))
for f in ("live-web-server.c", "starter.c", "live-web-server.lua", "live-web-server.conf", "addin.manifest", "build.sh", "test_starter.sh", "page/log.html", "README.md"):
    put(W + f, SERVER / f, *([("../live-library/README.md", HUB + "mpc-live-library")] if f == "README.md" else []))
for d in (TRACK, OUTPUT, LIBRARY, SERVER):
    put("LICENSE", d / "LICENSE")
print("done:", TRACK.name, OUTPUT.name, LIBRARY.name, SERVER.name)
