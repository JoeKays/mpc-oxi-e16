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
MIXER = HERE.parent / "mpc-live-web-mixer"
shutil.rmtree(MIXER / "web", ignore_errors=True)
for f in sorted((HERE / "mixer/web").iterdir()):
    put(f.relative_to(HERE), MIXER / "web" / f.name, ("tools/live-web-server", "mpc-live-web-server"), ("mixer/WebMixer.lua", "WebMixer.lua"),
        ("docs/PROTOCOL.md", "docs/PROTOCOL.md in mpc-oxi-e16"), loose=True)
put("tools/live-web-server/page/log.html", MIXER / "web/log.html")
for f in ("starter.c", "remove.sh", "build.sh", "test_starter.sh", "addin.manifest"):
    put("mixer/" + f, MIXER / f)
put("mixer/WebMixer.ini.in", MIXER / "WebMixer.ini", ("checksum=PLACEHOLDER\n", ""))
put("mixer/WebMixer.lua", MIXER / "WebMixer.lua", ("-- mixer/web, the", "-- web/, the"), ("(tools/live-web-server)", "(mpc-live-web-server)"), ("(tools/live-library)", "(mpc-live-library)"),
    ("(tools/embed-libs.py)", "(tools/embed-libs.py in mpc-oxi-e16)"))
for f in ("harness.lua", "mock_mpc.lua"):
    put("tests/" + f, MIXER / "tests" / f)
put("modular_track_name_matching/qjson.lua", MIXER / "tests/qjson.lua")
put("tests/test_mixer.lua", MIXER / "tests/test_mixer.lua", ("modular_track_name_matching/qjson.lua", "tests/qjson.lua"), ("mixer/WebMixer.lua", "WebMixer.lua"))
for f in ("MIXER.md", "CLIPS.md"):
    put("docs/" + f, MIXER / "docs" / f, ("../tools/live-library/README.md", HUB + "mpc-live-library"), ("../tools/live-web-server/README.md", HUB + "mpc-live-web-server"),
        ("../track-recorder/README.md", HUB + "mpc-live-track-recorder"), ("../output-recorder/README.md", HUB + "mpc-live-output-recorder"),
        ("(HOST_INTERNALS.md", "(" + HUB + "mpc-live-library/blob/main/docs/HOST_INTERNALS.md"), ("EDITOR.md#who-can-open-the-page", HUB + "mpc-live-web-server#who-can-open-the-pages"),
        ("which the installer brings along", "see [Install](../README.md#install)"), loose=True)
t = (MIXER / "docs/MIXER.md").read_text(encoding="utf-8")
a, b = t.index("## What belongs to it"), t.index("## Good to know")
(MIXER / "docs/MIXER.md").write_bytes((t[:a] + "## What belongs to it\n\nSee [Install](../README.md#install). The templates of `+ Track` are in `MPC Documents/Devices/WebMixer/`, their samples in the folder\n`track-template_[TrackData]` there.\n\n" + t[b:]).encode("utf-8"))
EDITOR = HERE.parent / "mpc-live-web-e16"
shutil.rmtree(EDITOR / "web", ignore_errors=True)
for f in sorted((HERE / "editor/web").iterdir()):
    put(f.relative_to(HERE), EDITOR / "web" / f.name, ("tools/live-web-server", "mpc-live-web-server"), ("docs/PROTOCOL.md", "docs/PROTOCOL.md in mpc-oxi-e16"), loose=True)
put("tools/live-web-server/page/log.html", EDITOR / "web/log.html")
for f in ("starter.c", "remove.sh", "build.sh", "test_starter.sh", "addin.manifest"):
    put("editor/" + f, EDITOR / f)
for f in ("templates/default.json", "tests/mapping_vectors.json"):
    put(f, EDITOR / f)
put("modular_track_name_matching/screen.example.json", EDITOR / "tests/screen.example.json")
put("tests/test_web_core.js", EDITOR / "tests/test_web_core.js", ("../editor/web/", "../web/"))
put("tests/test_qlinks.js", EDITOR / "tests/test_qlinks.js", ("../editor/web/", "../web/"), ("(editor/web/", "(web/"), ("modular_track_name_matching/screen.example.json", "tests/screen.example.json"))
E16 = HUB + "mpc-oxi-e16"
put("docs/EDITOR.md", EDITOR / "docs/EDITOR.md", ("../tools/live-library/README.md", HUB + "mpc-live-library"), ("../tools/live-web-server/README.md", HUB + "mpc-live-web-server"),
    ("(MIXER.md)", "(" + HUB + "mpc-live-web-mixer)"), ("Install this version with `OXIE16Setup`, connect", "[Install it](../README.md#install), connect"),
    ("The one from the zip"+chr(10)+"cannot connect", "One opened as a file"+chr(10)+"cannot connect"), (" on the MPC, which the installer puts there.", " on the MPC, and the script of the E16."), loose=True)
t = (EDITOR / "docs/EDITOR.md").read_text(encoding="utf-8")
a, b = t.index("By hand: run"), t.index("> There is no password.")
t = t[:a] + "**Without the MPC.** Open `web/index.html` of this repository on a computer. `Save for MPC` gives you a `mapping.json`. Copy it to\n`MPC Documents/Devices/OXIE16/` on the MPC. This editor cannot connect to the MPC.\n\n" + t[b:]
a, b = t.index("## Who can open the page"), t.index("## Your first own page")
t = t[:a] + "## Who can open the page\n\nThat is a setting of the web server, for all pages at once: [who can open the pages](" + HUB + "mpc-live-web-server#who-can-open-the-pages).\n\n" + t[b:]
(EDITOR / "docs/EDITOR.md").write_bytes(t.encode("utf-8"))
for d in (TRACK, OUTPUT, LIBRARY, SERVER, MIXER, EDITOR):
    put("LICENSE", d / "LICENSE")
print("done:", TRACK.name, OUTPUT.name, LIBRARY.name, SERVER.name, MIXER.name, EDITOR.name)
