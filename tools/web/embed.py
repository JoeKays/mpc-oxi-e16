#!/usr/bin/env python3
"""Writes the editor (web/) as a C header for oxie16web.c.   embed.py <web folder> <assets.h>"""
import pathlib
import sys

TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8"}
web, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
parts, table = [], []
for i, f in enumerate(sorted(p for p in web.iterdir() if p.is_file())):
    data = f.read_bytes().replace(b"\r\n", b"\n")
    parts.append("static const unsigned char A%d[] = {%s};\n" % (i, ",".join(map(str, data)) or "0"))
    table.append('\t{"%s", "%s", A%d, %d},\n' % (f.name, TYPES.get(f.suffix, "text/plain; charset=utf-8"), i, len(data)))
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text("".join(parts) + "static const struct asset ASSETS[] = {\n" + "".join(table) + "};\n", encoding="ascii", newline="\n")
