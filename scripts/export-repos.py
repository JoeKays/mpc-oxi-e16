#!/usr/bin/env python3
"""Copies the recorders and the editor into their own repositories, next to this one. This repository stays their source for now: change
things here and run it again. What only belongs there (README.md, package.sh, .github, LICENSE) is not touched.
Not in here: Live Web Mixer, Live Library and Live Web Server. They are developed in their own repositories, a copy from here would undo that work.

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
HUB = "https://github.com/JoeKays/"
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
    ("Install this version with `OXIE16Setup`, connect", "[Install it](../README.md#install), connect"),
    ("The one from the zip"+chr(10)+"cannot connect", "One opened as a file"+chr(10)+"cannot connect"), (" on the MPC, which the installer puts there.", " on the MPC, and the script of the E16."), loose=True)
t = (EDITOR / "docs/EDITOR.md").read_text(encoding="utf-8")
a, b = t.index("By hand: run"), t.index("> There is no password.")
t = t[:a] + "**Without the MPC.** Open `web/index.html` of this repository on a computer. `Save for MPC` gives you a `mapping.json`. Copy it to\n`MPC Documents/Devices/OXIE16/` on the MPC. This editor cannot connect to the MPC.\n\n" + t[b:]
a, b = t.index("## Who can open the page"), t.index("## Your first own page")
t = t[:a] + "## Who can open the page\n\nThat is a setting of the web server, for all pages at once: [who can open the pages](" + HUB + "mpc-live-web-server#who-can-open-the-pages).\n\n" + t[b:]
(EDITOR / "docs/EDITOR.md").write_bytes(t.encode("utf-8"))
for d in (TRACK, OUTPUT, EDITOR):
    put("LICENSE", d / "LICENSE")
print("done:", TRACK.name, OUTPUT.name, EDITOR.name)
