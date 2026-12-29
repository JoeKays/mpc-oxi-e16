#!/usr/bin/env python3
"""static_check.py — offline contract tests for the OXIE16 mixer scripts.

No hardware, no Lua runtime needed: this parses the two Lua sources and
asserts the invariants behind real field bugs. It is the fast, always
runnable layer of the test suite; the behavioural tests live in
tests/test_mpc.lua / tests/test_e16.lua (run by CI with lua5.4, see
docs/TESTS.md for the strategy).

Checks:
  balance       function+if+do == end after comments/strings are stripped
                (same algorithm as scripts/check-balance.sh, in Python)
  q-scope       every object use of the identifier q (qval(q, getv(q,
                callm(q, q.) resolves to a local q = ... or a parameter in
                scope — the "attempt to index a function value (local 'q')"
                crash class. Resolving to the
                chunk-level scalar converter `local function q(v)` or to a
                global is a bug.
  q-coverage    every Q.<field> used in OXIE16.lua is in the Q initialisation
                list, and no bare legacy parallel
                array (qmax[i], qesc[k], ...) survives
  chunk-locals  chunk-scope local count < 160 (the MPC API limit is 200
                per function/chunk; this is scope aware, unlike the old
                "^local" line count)
  no-io         neither script uses io./os./require/dofile/loadlib
                (the device nils them; loadlib is allowed only in notes)
  constants     wire protocol constants: OXIE16.lua declares them and
                E16Mixer.lua uses the same numbers as literals; timing
                constants have the field-proven values
  qpal          QPAL has 12 colours

Exit code 0 = all checks pass. Any failure prints the offending line.
"""

import re
import sys

FAILURES = []


def fail(msg):
    FAILURES.append(msg)
    print("FAIL: " + msg)


def ok(msg):
    print("ok:   " + msg)


# ---------------------------------------------------------------- stripping

def strip_lua(src):
    """Remove block/line comments and string literals, keep line numbers."""
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        two = src[i:i + 2]
        if two == "--":
            if src[i:i + 4] == "--[[":
                j = src.find("]]", i + 4)
                if j < 0:
                    j = n
                out.append("\n" * src[i:j + 2].count("\n"))
                i = j + 2
                continue
            j = src.find("\n", i)
            if j < 0:
                j = n
            i = j
            continue
        if c == '"' or c == "'":
            q = c
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == q or src[j] == "\n":
                    break
                j += 1
            i = j + 1
            continue
        if c == "\n":
            out.append(c)
            i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


# ---------------------------------------------------------------- balance

def balance(path, stripped):
    counts = {"function": 0, "if": 0, "do": 0, "end": 0}
    for m in re.finditer(r"\b(function|if|do|end)\b", stripped):
        counts[m.group(1)] += 1
    d = counts["function"] + counts["if"] + counts["do"] - counts["end"]
    name = path.rsplit("/", 1)[-1]
    if d != 0:
        fail("%s: balance function=%d if=%d do=%d end=%d diff=%d"
             % (name, counts["function"], counts["if"], counts["do"], counts["end"], d))
        return False
    ok("%s: balance function=%d if=%d do=%d end=%d diff=0"
       % (name, counts["function"], counts["if"], counts["do"], counts["end"]))
    return True


# ------------------------------------------------------------- scope tracker

def tokenize(stripped):
    toks = []
    for m in re.finditer(r"[A-Za-z_][A-Za-z0-9_]*|\d+\.?\d*|[^\s]", stripped):
        toks.append((m.group(0), stripped.count("\n", 0, m.start()) + 1))
    return toks


class Scope:
    def __init__(self):
        self.names = {}

    def declare(self, name, kind):
        self.names[name] = kind


def build_scopes(toks):
    """Walk the token stream with block scoping (function/for/while/do/if/
    repeat). Returns (uses, chunk_locals) where uses is a list of
    (identifier, line, resolved_kind) for every identifier TOKEN, including
    declarations, with kind in local/local function/param/for, or global."""
    uses = []
    stack = [Scope()]
    chunk_locals = 0
    pending_for = None
    pending_fn = False
    i, n = 0, len(toks)

    def emit(name, line, kind):
        uses.append((name, line, kind))

    while i < n:
        t, line = toks[i]
        if t == "local":
            j = i + 1
            if j < n and toks[j][0] == "function":
                k = j + 1
                if k < n and re.match(r"[A-Za-z_]", toks[k][0]):
                    if len(stack) == 1:
                        chunk_locals += 1
                    stack[-1].declare(toks[k][0], "local function")
                    emit(toks[k][0], toks[k][1], "local function")
                pending_fn = True
                i = k + 1 if k < n else n
                continue
            while j < n:
                nm = toks[j][0]
                if re.match(r"[A-Za-z_]", nm):
                    if len(stack) == 1:
                        chunk_locals += 1
                    stack[-1].declare(nm, "local")
                    emit(nm, toks[j][1], "local")
                    j += 1
                    if j < n and toks[j][0] == ",":
                        j += 1
                        continue
                break
            i = j
            continue
        if t == "function":
            pending_fn = True
            i += 1
            continue
        if pending_fn:
            while i < n and toks[i][0] != "(":
                i += 1
            pending_fn = False
            stack.append(Scope())
            i += 1                       # consume '('
            while i < n and toks[i][0] != ")":
                nm = toks[i][0]
                if re.match(r"[A-Za-z_]", nm):
                    stack[-1].declare(nm, "param")
                    emit(nm, toks[i][1], "param")
                i += 1
            i += 1                       # consume ')'
            continue
        if t == "for":
            names = []
            j = i + 1
            while j < n and toks[j][0] not in ("=", "in", "do"):
                if re.match(r"[A-Za-z_]", toks[j][0]):
                    names.append((toks[j][0], toks[j][1]))
                j += 1
            pending_for = names
            i = j
            continue
        if t == "do":
            stack.append(Scope())
            if pending_for:
                for nm, ln in pending_for:
                    stack[-1].declare(nm, "for")
                    emit(nm, ln, "for")
                pending_for = None
            i += 1
            continue
        if t == "then":
            stack.append(Scope())        # then-branch scope
            i += 1
            continue
        if t == "elseif":
            if len(stack) > 1:
                stack.pop()              # the following `then` opens the sibling scope
            i += 1
            continue
        if t == "else":
            if len(stack) > 1:
                stack.pop()
            stack.append(Scope())
            i += 1
            continue
        if t == "repeat":
            stack.append(Scope())
            i += 1
            continue
        if t in ("end", "until"):
            if len(stack) > 1:
                stack.pop()
            i += 1
            continue
        if re.match(r"[A-Za-z_]", t):
            kind = "global"
            for sc in reversed(stack):
                if t in sc.names:
                    kind = sc.names[t]
                    break
            uses.append((t, line, kind))
        i += 1
    return uses, chunk_locals


def q_scope_check(path, toks, uses):
    """Every OBJECT use of q (q.TargetName, qval(q, getv(q, callm(q,) must
    resolve to a `local q =` or a parameter in scope. Resolving to the
    chunk-level `local function q(v)` (the 0..1 -> 16383 scalar converter) or
    to a global is exactly the bare-q crash class: qval(q, i) then indexes a
    function value."""
    name = path.rsplit("/", 1)[-1]
    kind_by_line = {}
    for u in uses:
        if u[0] == "q":
            kind_by_line.setdefault(u[1], u[2])   # first q on that line
    bad = []
    n = len(toks)
    for i in range(n):
        t, line = toks[i]
        if t != "q":
            continue
        nxt = toks[i + 1][0] if i + 1 < n else ""
        prev = toks[i - 1][0] if i > 0 else ""
        prev2 = toks[i - 2][0] if i > 1 else ""
        obj = False
        if nxt == ".":
            obj = True                        # q.TargetName, q.ValueString
        elif prev == "(" and prev2 in ("qval", "getv", "callm"):
            obj = True                        # qval(q, getv(q, callm(q,
        if not obj:
            continue
        kind = kind_by_line.get(line)
        if kind is None or kind in ("global", "local function"):
            bad.append((line, kind or "no local in scope"))
    if bad:
        for line, kind in bad:
            fail("%s: object use of q at line %s resolves to [%s] (the bare-q crash class)"
                 % (name, line, kind))
        return False
    ok("%s: every object use of q resolves to a local/param in scope" % name)
    return True


def q_coverage(path, src, stripped):
    name = path.rsplit("/", 1)[-1]
    m = re.search(r"for _, f in ipairs\(\{(.*?)\}\) do Q\[f\] = \{\} end", src, re.S)
    if not m:
        fail("%s: Q initialisation list not found" % name)
        return False
    init = set(re.findall(r'"([A-Za-z0-9_]+)"', m.group(1)))
    used = set(re.findall(r"\bQ\.([A-Za-z0-9_]+)", stripped))
    missing = used - init
    if missing:
        fail("%s: Q fields used but never initialised: %s" % (name, ", ".join(sorted(missing))))
        return False
    unused = init - used
    if unused:
        print("note: %s: initialised but unused Q fields: %s (kept by decision)"
              % (name, ", ".join(sorted(unused))))
    legacy_names = ("qp", "qtxt", "qname", "qkey", "qmax", "qresend", "lastTog", "qesc",
                    "qpreS", "qacc", "qlastp", "qabs", "qtgt", "qhold", "qknown", "qchk",
                    "qclamp", "qclUp", "qenum", "qbcAt", "qnorm", "qposp", "qsetp", "qinrt",
                    "qtwst", "qnoop", "qkind", "qppbAt", "qevAt", "qkAt", "qdbgl", "qdbgt",
                    "qbsend", "qaccAt", "qbars", "qboff", "qcap", "qvsrc", "qfullAt",
                    "qvalAt", "qen2", "qen2p", "qen2t", "qen2o", "qen2x", "qcolv", "qasg")
    legacy = set()
    for f in legacy_names:
        for m2 in re.finditer(r"(?<![\w.])%s\s*\[" % re.escape(f), stripped):
            legacy.add(f)
    if legacy:
        fail("%s: bare legacy parallel arrays without Q. prefix: %s"
             % (name, ", ".join(sorted(legacy))))
        return False
    ok("%s: Q coverage %d used / %d initialised, no bare legacy arrays"
       % (name, len(used), len(init)))
    return True


def qpal_check(path, src):
    name = path.rsplit("/", 1)[-1]
    m = re.search(r"local QPAL = \{(.*?)\}", src, re.S)
    if not m:
        fail("%s: QPAL not found" % name)
        return False
    ncol = len(re.findall(r"0x[0-9A-Fa-f]{6}", m.group(1)))
    if ncol != 12:
        fail("%s: QPAL has %d colours, expected 12" % (name, ncol))
        return False
    ok("%s: QPAL has 12 colours" % name)
    return True


def no_io(path, stripped):
    name = path.rsplit("/", 1)[-1]
    if re.search(r"\bio\.|\bos\.|\brequire\s*\(|\bdofile\s*\(", stripped):
        fail("%s: io./os./require/dofile used (nil on the device)" % name)
        return False
    ok("%s: no io./os./require/dofile" % name)
    return True


def collect_locals(src):
    """All `local NAME = ...` and `local A, B = ...` top-of-file declarations
    into a dict name -> value literal (first hit wins)."""
    vals = {}
    for m in re.finditer(r"^\s*local\s+([A-Za-z_][A-Za-z0-9_,\s]*)=\s*([^\n]+)", src, re.M):
        names = [x.strip() for x in m.group(1).split(",") if x.strip()]
        rhs = re.split(r"\s--", m.group(2))[0]      # drop the trailing comment
        vparts = [x.strip() for x in rhs.split(",")]
        for idx, nm in enumerate(names):
            if idx < len(vparts) and nm not in vals:
                vals[nm] = vparts[idx]
    return vals


def mpc_constants(path, src):
    name = path.rsplit("/", 1)[-1]
    vals = collect_locals(src)
    want = {"CCHI": "10", "CCLO": "11", "CCR0": "12", "CCFLASH0": "96",
            "CCPAGE": "99", "CCBEAT": "100", "CCNF": "101", "CCVF": "81",
            "CCPRESS": "127", "FULL": "16383"}
    good = True
    for k, v in want.items():
        got = vals.get(k)
        if got != v:
            fail("%s: constant %s = %s not found (got %s)" % (name, k, v, got))
            good = False
    if good:
        ok("%s: wire constants CCHI/CCLO/CCR0/CCFLASH0/CCPAGE/CCBEAT/CCNF/CCVF/CCPRESS/FULL" % name)
    return good


def e16_constants(path, src):
    name = path.rsplit("/", 1)[-1]
    good = True
    if not re.search(r"local N, FULL, NP = 16, 16383, 16\b", src):
        fail("%s: N, FULL, NP = 16, 16383, 16 not found" % name)
        good = False
    for k, v in {"GAIN": "455", "FINE": "8", "OWN": "15", "SHOW": "50",
                 "QCOL": "{", "PNAME": "{"}.items():
        if v == "{":
            if not re.search(r"local %s = \{" % k, src):
                fail("%s: table %s not found" % (name, k))
                good = False
        elif not re.search(r"local %s = %s\b" % (k, v), src):
            fail("%s: constant %s = %s not found" % (name, k, v))
            good = False
    literals = [
        (r"midi\.sendCC\(0, ch, 10, x >> 7\)", "value hi on CC 10"),
        (r"midi\.sendCC\(0, ch, 11, x & 127\)", "value lo on CC 11"),
        (r"d1 <= 98", "flash bits end at CC 98"),
        (r"d1 == 99", "page on CC 99"),
        (r"d1 == 101", "full-name index on CC 101"),
        (r"d1 >= 102 and d1 <= 113", "full-name chars CC 102..113"),
        (r"d1 == 81", "full-value index on CC 81"),
        (r"d1 >= 81 and d1 <= 93", "full-value guard CC 81..93 (below the channel-mode range)"),
        (r"d1 == 93", "full-value terminator on CC 93 (NOT 126: channel mode is swallowed)"),
        (r"sendCC\(15, 127, i - 1\)", "push on CC 127"),
        (r"sendCC\(15, 100, 1\)", "heartbeat on CC 100"),
        (r"sendCC\(15, 99, pg - 1\)", "page change on CC 99"),
    ]
    for pat, what in literals:
        if not re.search(pat, src):
            fail("%s: %s not found (protocol drift vs OXIE16.lua?)" % (name, what))
            good = False
    for var, lo, hi in (("DIM", 1, 10), ("ZDIM", 1, 10)):
        m = re.search(r"local %s = (\d+)" % var, src)
        if not m or not lo <= int(m.group(1)) <= hi:
            fail("%s: %s outside %d..%d" % (name, var, lo, hi))
            good = False
    mnp = re.search(r"local PNAME = \{(.*?)\}", src, re.S)
    if mnp and len(re.findall(r'"[^"]*"', mnp.group(1))) != 16:
        fail("%s: PNAME does not have 16 page names" % name)
        good = False
    mq = re.search(r"local QCOL = ([^\n]*)", src)
    if mq and len(re.findall(r"\{\s*\d+\s*,\s*\d+\s*,\s*\d+\s*\}", mq.group(1))) != 4:
        fail("%s: QCOL does not have 4 fallback colours" % name)
        good = False
    if good:
        ok("%s: timing/protocol constants match the wire contract" % name)
    return good


def locals_check(path, chunk_locals, limit=160):
    name = path.rsplit("/", 1)[-1]
    if chunk_locals >= limit:
        fail("%s: %d chunk-scope locals (API limit 200, guard %d)"
             % (name, chunk_locals, limit))
        return False
    ok("%s: %d chunk-scope locals (API limit 200, guard %d)" % (name, chunk_locals, limit))
    return True


def check_file(path, kind):
    src = open(path, encoding="utf-8").read()
    if src.lstrip().startswith("---"):            # Markdown frontmatter of working copies
        src = re.sub(r"\A---\n.*?\n---\n", "", src, count=1, flags=re.S)
    stripped = strip_lua(src)
    res = [balance(path, stripped)]
    toks = tokenize(stripped)
    uses, chunk_locals = build_scopes(toks)
    res.append(q_scope_check(path, toks, uses))
    if kind == "MPC":
        res.append(q_coverage(path, src, stripped))
        res.append(qpal_check(path, src))
        res.append(mpc_constants(path, src))
        res.append(locals_check(path, chunk_locals))
    elif kind == "mixer":                       # nothing to do with the wire of the E16
        res.append(locals_check(path, chunk_locals))
    else:
        res.append(e16_constants(path, src))
    res.append(no_io(path, stripped))
    return all(res)


def main():
    import argparse
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("files", nargs="+", help="OXIE16.lua E16Mixer.lua (frontmatter tolerated)")
    args = ap.parse_args()
    good = True
    for f in args.files:
        base = f.rsplit("/", 1)[-1]
        # OXIE16.lua = MPC script; OXIE16-launcher.lua = E16 script
        kind = "mixer" if base == "WebMixer.lua" else "MPC" if "OXIE16" in base and "launcher" not in base else "E16"
        print("-- %s (%s)" % (f, kind))
        good = check_file(f, kind) and good
        print()
    if good:
        print("ALL STATIC CHECKS PASSED")
    else:
        print("%d CHECK(S) FAILED" % len(FAILURES))
    sys.exit(0 if good else 1)


if __name__ == "__main__":
    main()
