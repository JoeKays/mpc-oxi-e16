#!/usr/bin/env python3
"""Copy the library closures into the scripts (the MPC loads ONE signed file per script, there is no require).

    python tools/embed-libs.py           rewrite the marked blocks
    python tools/embed-libs.py --check   exit 1 if a block is out of date (CI)

Each source file is one closure, "return (function() ... end)()"; its leading comment stays behind.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PARTS = ROOT / "build/parts"                            # scripts/get-parts.py fetches them: fixed versions of projects of their own
LIBS = {"src/OXIE16.lua": {"S.lib": "mpc-live-library/live-library.lua", "S.host": "mpc-live-web-server/live-web-server.lua",
                           "S.newtrack": "shared/newtrack.lua", "S.levels": "shared/levels.lua", "S.map": "src/mapping.lua", "S.qjson": "modular_track_name_matching/qjson.lua",
                           "S.qm": "modular_track_name_matching/qmatch.lua"}}


def where(src):
    if not src.startswith("mpc-live-"):
        return ROOT / src
    repo, name = src.split("/", 1)
    path = PARTS / repo[4:] / "source" / name
    if not path.is_file():
        sys.exit("embed-libs: %s is not there, run python scripts/get-parts.py first" % path.relative_to(ROOT))
    return path


def read(path):
    raw = path.read_bytes().decode("utf-8")
    return raw.replace("\r\n", "\n"), "\r\n" in raw


def main():
    for script, libs in LIBS.items():
        target = ROOT / script
        text, crlf = read(target)
        new = text
        for name, src in libs.items():
            body = read(where(src))[0]
            body = body[body.index("\nreturn (function()") + len("\nreturn "):].rstrip("\n")
            pattern = re.compile(r"(-- BEGIN %s[^\n]*\n).*?(-- END %s\n)" % (re.escape(src), re.escape(src)), re.S)
            new, n = pattern.subn(lambda m: "%s%s = %s\n%s" % (m.group(1), name, body, m.group(2)), new)
            if n != 1:
                sys.exit("embed-libs: %s: %d marked blocks in %s, expected 1" % (src, n, script))
        if new == text:
            print("embed-libs: %s is up to date" % script)
        elif "--check" in sys.argv:
            sys.exit("embed-libs: %s is out of date, run python tools/embed-libs.py" % script)
        else:
            target.write_bytes((new.replace("\n", "\r\n") if crlf else new).encode("utf-8"))
            print("embed-libs: %s updated" % script)


if __name__ == "__main__":
    main()
