#!/bin/sh
# check-balance.sh — block balance for the Lua scripts: counts the
# block-opening keywords (function, if, do) against `end`, char-wise, with
# comments and strings stripped first. A naive regex/grep count eats string
# content ("if" inside a string literal, "end" inside a comment) and
# undercounts; this walks the source character by character and matches
# static_check.py's independent balance checker.
# Usage: scripts/check-balance.sh src/OXIE16.lua script/e16mixer.lua [more.lua ...]

count_one() {
  awk '
  BEGIN { f = 0; i = 0; d = 0; e = 0; st = "code"; tok = "" }
  function flush() {
    if (tok == "function") f++
    else if (tok == "if") i++
    else if (tok == "do") d++
    else if (tok == "end") e++
    tok = ""
  }
  {
    line = $0 "\n"
    n = length(line)
    p = 1
    while (p <= n) {
      c = substr(line, p, 1)
      c2 = substr(line, p, 2)
      c4 = substr(line, p, 4)
      if (st == "code") {
        if (c4 == "--[[") { flush(); st = "blockcom"; p += 4; continue }
        if (c2 == "--")  { flush(); st = "linecom"; p += 2; continue }
        if (c == "\"" || c == "\x27") { flush(); q = c; st = "str"; p++; continue }
        if (c2 == "[[")  { flush(); st = "longstr"; p += 2; continue }
        if (c ~ /[A-Za-z0-9_]/) { tok = tok c; p++; continue }
        flush()
        p++
      } else if (st == "str") {
        if (c == "\\") { p += 2; continue }
        if (c == q) { st = "code" }
        p++
      } else if (st == "longstr") {
        if (substr(line, p, 2) == "]]") { st = "code"; p += 2; continue }
        p++
      } else if (st == "linecom") {
        p = n + 1
      } else if (st == "blockcom") {
        if (substr(line, p, 4) == "]]") { st = "code"; p += 4; continue }
        if (substr(line, p, 2) == "]]") { st = "code"; p += 2; continue }
        p++
      }
    }
    if (st == "linecom") st = "code"
  }
  END {
    printf "%s: function=%d if=%d do=%d end=%d -> %d vs %d, diff %d\n",
      FILENAME, f, i, d, e, f + i + d, e, (f + i + d) - e
    if (f + i + d != e) exit 1
  }
  ' "$1"
}

rc=0
for f in "$@"; do
  count_one "$f" || rc=1
done
exit $rc
