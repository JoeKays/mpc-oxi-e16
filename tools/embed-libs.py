#!/usr/bin/env python3
"""Copy the library closures into src/OXIE16.lua (the MPC loads ONE signed script, there is no require).

    python tools/embed-libs.py           rewrite the marked blocks
    python tools/embed-libs.py --check   exit 1 if a block is out of date (CI)

Each source file is one closure, "return (function() ... end)()"; its leading comment stays behind.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIBS = {"S.lib": "tools/mpclib/mpclib.lua", "S.host": "tools/mpcweb/mpcweb.lua", "S.map": "src/mapping.lua", "S.qjson": "modular_track_name_matching/qjson.lua",
        "S.qm": "modular_track_name_matching/qmatch.lua"}


def read(path):
    raw = path.read_bytes().decode("utf-8")
    return raw.replace("\r\n", "\n"), "\r\n" in raw


def main():
    target = ROOT / "src/OXIE16.lua"
    text, crlf = read(target)
    new = text
    for name, src in LIBS.items():
        body = read(ROOT / src)[0]
        body = body[body.index("\nreturn (function()") + len("\nreturn "):].rstrip("\n")
        pattern = re.compile(r"(-- BEGIN %s [^\n]*\n).*?(-- END %s\n)" % (re.escape(src), re.escape(src)), re.S)
        new, n = pattern.subn(lambda m: "%s%s = %s\n%s" % (m.group(1), name, body, m.group(2)), new)
        if n != 1:
            sys.exit("embed-libs: %s: %d marked blocks in OXIE16.lua, expected 1" % (src, n))
    if "--check" in sys.argv:
        if new != text:
            sys.exit("embed-libs: src/OXIE16.lua is out of date, run python tools/embed-libs.py")
        print("embed-libs: up to date")
    elif new != text:
        target.write_bytes((new.replace("\n", "\r\n") if crlf else new).encode("utf-8"))
        print("embed-libs: updated")


if __name__ == "__main__":
    main()
