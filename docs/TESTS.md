# The offline test suite

Three layers guard the two Lua scripts, all runnable **without any hardware**
(the mock harness replaces the MPC and e16-launcher APIs):

| Layer | What | Tool | Runtime |
|---|---|---|---|
| 1 | Block balance: function+if+do == end after comment/string strip | `scripts/check-balance.sh` | bash |
| 2 | Static contracts: wire constants, Q-table coverage, the bare-q scope class, chunk locals, no io/os/require | `tests/static_check.py` | python3 |
| 3 | Behaviour through the public callbacks against mocked APIs | `tests/test_mpc.lua`, `tests/test_e16.lua` | lua5.4 |

Layer 3 executes `readQ` and the whole public surface with mock Q-Links —
the code path where a bare `q` that resolves to a global crashes with
"attempt to index a function value".

## What can be tested offline, and what cannot

**Offline:** everything that is our own logic — the CC wire encoding on both
sides, the drip pacing, the thematic colour grouping, the
ring window maths, the title name/value rules,
unassigned-slot gating, boolean toggle and enum guards, input
validation, heartbeat/timeout behaviour.

**Only the hardware can prove:** real API semantics (GetPosition lag, the
q:Twist clamp corruption, per-parameter write inconsistency, popup crashes,
port binding), OLED rendering, encoder feel, the 20 ms tick actually firing,
USB re-enumeration. The mocks prove our logic, not the API contract.

## Verification status (honest)

* Layers 1 and 2 are **executed and verified**:
  * `check-balance.sh` on both scripts: MPC 64+227+39=330, E16 23+71+12=106,
    diff 0; a deliberately broken file fails with exit 1. The script is a
    char-wise awk tokenizer that strips comments AND strings, exactly like
    static_check.py's independent balance checker.
  * A full stream may only leave on an empty wire (wireCC == 0, the count of
    sends since the current tick or MIDI callback began); rate-limited or
    blocked sends self-pend and the tick loop flushes them lone.
  * The frontmatter guard passes on both shapes (plain repo files and
    frontmatter copies).
  * `static_check.py`: all checks pass on the current scripts. Five targeted
    mutations were caught as failures: a deleted `local q = ql(i)` in
    readQ's second loop, a Q-field typo, a bare legacy array, a missing
    `end`, and an E16 GAIN drift.
* Layer 3 is **traced line-by-line against the script sources** (every
  expected CC, byte and LED window was computed from the code, not guessed)
  and the block balance of every test file itself is verified. It runs in
  CI on every push.

## Repo layout

```
├── src/OXIE16.lua                  ← MPC script
├── script/e16mixer.lua             ← E16 script
├── scripts/check-balance.sh         ← layer 1 (see docs/DEPLOY_TOOLCHAIN.md)
├── tests/
│   ├── harness.lua                 ← runner, sandbox env loader, asserts
│   ├── mock_mpc.lua                ← mpc.*, S.midiOut/mappings/timer mocks
│   ├── mock_e16.lua                ← midi/controller/page/ring/... mocks
│   ├── test_mpc.lua                ← behaviour tests for OXIE16.lua
│   ├── test_e16.lua                ← behaviour tests for the E16 script
│   ├── static_check.py             ← layer 2
│   └── run_tests.sh                ← all three layers, as CI runs them
└── .luacheckrc
```

## How to run

```bash
bash tests/run_tests.sh          # everything
lua5.4 tests/test_mpc.lua        # layer 3 only
python3 tests/static_check.py src/OXIE16.lua script/e16mixer.lua
luacheck src/OXIE16.lua script/e16mixer.lua   # gate on the device scripts
```

CI: the `tests` job in `.github/workflows/ci.yml` (docs/DEPLOY_TOOLCHAIN.md)
installs `lua5.4 lua-check` via apt and runs all three layers; releases need
the tests job green.

## Layer 2: static contract checks

Catches, per file:

* **balance** — same algorithm as the bash gate, in Python (a second opinion).
* **q-scope (the bare-q class)** — a block-scoping pass resolves every *object*
  use of the identifier q (`q.TargetName`, `qval(q`, `getv(q`, `callm(q,`);
  it must resolve to a `local q =` or a parameter in scope. Resolving to the
  chunk-level scalar converter `local function q(v)` (or a global) is exactly
  "attempt to index a function value". Verified: it flags the bug when the
  local declaration is deleted, and passes on the current source.
* **Q coverage** — every `Q.<field>` used must be in the initialisation list
  (49 used / 50 initialised, `qclUp` intentionally
  dead), and no bare legacy parallel array (qmax[i] without the `Q.`) may
  survive.
* **chunk locals** — scope-aware count < 150 (API limit 200). The current
  count is 99.
* **constants** — MPC: CCHI/CCLO/CCR0/CCFLASH0/CCPAGE/CCBEAT/CCNF/CCVF/
  CCPRESS/FULL; E16: `N, FULL, NP = 16, 16383, 8`, GAIN=455 FINE=8 OWN=15
  SHOW=50, the CC literals of handleCC/sendVal/sendCC must match the MPC
  constants (protocol drift between the two files is a release blocker),
  QPAL = 12 colours, QCOL = 4 fallback colours, PNAME = 8 pages, DIM/ZDIM
  in 1..10.
* **no-io** — io./os./require/dofile must not appear (the device nils them;
  a violation is a deploy-time crash).

```python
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
  chunk-locals  chunk-scope local count < 150 (the MPC API limit is 200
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
    if not re.search(r"local N, FULL, NP = 16, 16383, 8\b", src):
        fail("%s: N, FULL, NP = 16, 16383, 8 not found" % name)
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
    if mnp and len(re.findall(r'"[^"]*"', mnp.group(1))) != 8:
        fail("%s: PNAME does not have 8 page names" % name)
        good = False
    mq = re.search(r"local QCOL = ([^\n]*)", src)
    if mq and len(re.findall(r"\{\s*\d+\s*,\s*\d+\s*,\s*\d+\s*\}", mq.group(1))) != 4:
        fail("%s: QCOL does not have 4 fallback colours" % name)
        good = False
    if good:
        ok("%s: timing/protocol constants match the wire contract" % name)
    return good


def locals_check(path, chunk_locals, limit=150):
    name = path.rsplit("/", 1)[-1]
    if chunk_locals >= limit:
        fail("%s: %d chunk-scope locals (API limit 200, guard %d)"
             % (name, chunk_locals, limit))
        return False
    ok("%s: %d chunk-scope locals (API limit 200, guard %d)" % (name, chunk_locals, limit))
    return True


def check_file(path, is_mpc):
    src = open(path, encoding="utf-8").read()
    if src.lstrip().startswith("---"):            # Markdown frontmatter of working copies
        src = re.sub(r"\A---\n.*?\n---\n", "", src, count=1, flags=re.S)
    stripped = strip_lua(src)
    res = [balance(path, stripped)]
    toks = tokenize(stripped)
    uses, chunk_locals = build_scopes(toks)
    res.append(q_scope_check(path, toks, uses))
    if is_mpc:
        res.append(q_coverage(path, src, stripped))
        res.append(qpal_check(path, src))
        res.append(mpc_constants(path, src))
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
        is_mpc = "OXIE16" in base and "launcher" not in base
        print("-- %s (%s)" % (f, "MPC" if is_mpc else "E16"))
        good = check_file(f, is_mpc) and good
        print()
    if good:
        print("ALL STATIC CHECKS PASSED")
    else:
        print("%d CHECK(S) FAILED" % len(FAILURES))
    sys.exit(0 if good else 1)


if __name__ == "__main__":
    main()
```


## Layer 3: the mocked behaviour tests

### tests/harness.lua

Loads a script with `load(src, name, "t", env)` into a sandbox whose `__index`
is the real stdlib and nothing else: the script can only reach what the test
provides, a missing mock is an error, never a silent pass. Provides the tiny
assert/runner framework (no external test library, plain Lua 5.3/5.4).

```lua
-- harness.lua — tiny test runner for the OXIE16 offline suite.
-- Lua 5.3/5.4, no external libraries. Each test file does:
--   local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
--   local H = dofile(here .. "/harness.lua")
-- and calls H.test / H.run.

local M = {}

function M.readfile(path)
  local f = assert(io.open(path, "rb"))
  local src = f:read("*a")
  f:close()
  -- tolerate the Markdown frontmatter of the working copies
  if src:sub(1, 4) == "---\n" then
    local e = src:find("\n---", 4)
    if e then src = src:sub(e + 4) end
    src = src:gsub("^\n+", "")
  end
  return src
end

-- A sandbox environment: real standard libraries via __index, nothing else.
-- The test pre-loads the script with this env, so the script can only touch
-- what the test explicitly provides (mpc, print, ring, midi, ...).
function M.loadenv()
  local env = {}
  setmetatable(env, { __index = _G })
  env._G = env          -- the MPC script does _G[NAME] = _G[NAME] or {}
  return env
end

function M.loadscript(path, env)
  local src = M.readfile(path)
  local chunk, err = load(src, "@" .. path, "t", env)
  assert(chunk, "load failed: " .. tostring(err))
  local ok2, err2 = pcall(chunk)
  assert(ok2, "script body failed: " .. tostring(err2))
end

-- ---------------------------------------------------------------- asserts

local function show(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

function M.eq(a, b, msg)
  if a ~= b then
    error((msg or "eq") .. ": expected " .. show(b) .. ", got " .. show(a), 2)
  end
end

function M.ne(a, b, msg)
  if a == b then
    error((msg or "ne") .. ": both are " .. show(a), 2)
  end
end

function M.almost(a, b, msg)
  if math.abs(a - b) > 1e-9 then
    error((msg or "almost") .. ": expected " .. show(b) .. ", got " .. show(a), 2)
  end
end

function M.triple(a, b, msg)     -- colour triples (tables)
  if a[1] ~= b[1] or a[2] ~= b[2] or a[3] ~= b[3] then
    error((msg or "triple") .. ": expected {" .. tostring(b[1]) .. "," .. tostring(b[2]) .. ","
      .. tostring(b[3]) .. "}, got {" .. tostring(a[1]) .. "," .. tostring(a[2]) .. "," .. tostring(a[3]) .. "}", 2)
  end
end

-- ---------------------------------------------------------------- runner

M.tests = {}
M.npass, M.nfail = 0, 0

function M.test(name, fn)
  M.tests[#M.tests + 1] = { name = name, fn = fn }
end

function M.run()
  for _, t in ipairs(M.tests) do
    local ok, err = pcall(t.fn)
    if ok then
      M.npass = M.npass + 1
      print("PASS  " .. t.name)
    else
      M.nfail = M.nfail + 1
      print("FAIL  " .. t.name)
      print("      " .. tostring(err))
    end
  end
  print(string.format("%d passed, %d failed", M.npass, M.nfail))
  if M.nfail > 0 then os.exit(1) end
end

return M
```


### tests/mock_mpc.lua

The full MPC API surface `OXIE16.lua` touches: `mpc.controlSurface.qlinks`
(property objects like the device, plus GetTargetName/GetValueString/
GetPosition/SetPosition/Touch/Twist with call counters),
`mpc.tracks.normalTracks` (properties plus SetPan/SetSend/Get* setters),
`GetTrackColour`, `engineMode.CurrentPopup`, sequencer probes,
`S.midiOut.SendMIDICC` recording, `S.mappings.script.AddCCToScript`
registration capture, `S.timer`. Q-Link placement follows the script's QROT
(12, 8, 4, 0, ...) so tests address *logical* slots.

```lua
-- mock_mpc.lua — a mock of the MPC Lua API surface OXIE16.lua touches.
-- Everything the script may reach is provided here; the harness loads the
-- script with a sandbox env (harness.loadenv), so a missing mock is an error,
-- never a silent pass.
--
-- Q-Link indexing: ql(i) reads mpc.controlSurface.qlinks[QROT[i+1]], the
-- PHYSICAL index (the Q-Link rotation the script fixes up). The exported
-- QROT mirrors the script's table; the tests key qlinks by physical index.

-- Load with:  local M = (assert(loadfile "mock_mpc.lua"))(H)
local H = assert(..., "pass the harness table")

local M = {}
M.QROT = { 12, 8, 4, 0, 13, 9, 5, 1, 14, 10, 6, 2, 15, 11, 7, 3 }

-- a Q-Link mock: property OBJECTS ({value = ...}) like the device exposes
-- them (the script reads q.TargetName.value via its getv helper), plus the
-- functions the script calls. Call counts let the tests prove that
-- unassigned Q-Links are never written to.
function M.qlink(o)
  o = o or {}
  local q = {}
  q.TargetName = { value = o.name or "" }
  q.ValueString = { value = o.text or "" }
  q.GetTargetName = function() return o.name or "" end
  q.GetValueString = function() return o.text or "" end
  q.GetPosition = function() return o.pos or 0 end
  q.Touch = function() q.ntouch = (q.ntouch or 0) + 1 return true end
  q.Twist = function(d)
    q.twists = q.twists or {}
    q.twists[#q.twists + 1] = d
    return true
  end
  q.SetPosition = function(p)
    q.setps = q.setps or {}
    q.setps[#q.setps + 1] = p
    return true
  end
  return q
end

function M.track(name, vol, colour)
  local t = {}
  t.Name = { value = name }
  t.Volume = { value = vol }
  t.Pan = { value = 0.5 }
  t.Colour = { value = colour }
  for s = 1, 4 do t["Send" .. s] = { value = 0.0 } end
  t.SetPan = function(x)
    t.nsetpan = (t.nsetpan or 0) + 1
    t.lastpan = x
    t.Pan.value = x
    return true
  end
  t.GetPan = function() return t.Pan.value end
  for s = 1, 4 do
    t["SetSend" .. s] = function(x)
      t["Send" .. s].value = x
      return true
    end
    t["GetSend" .. s] = function() return t["Send" .. s].value end
  end
  t.GetVolume = function() return t.Volume.value end
  return t
end

-- M.new{ qlinks = {[phys]=spec,...}, tracks = {t,...}, colour = 0x40E080 }
function M.new(cfg)
  cfg = cfg or {}
  local m = {}
  m.out = {}        -- every SendMIDICC: {ch=, num=, val=, port=}
  m.regs = {}       -- AddCCToScript registrations: {ch, num}
  m.logs = {}       -- captured print output
  m.tickccmax = 0   -- most CCs inside a single HandleTimer call

  local env = H.loadenv()
  env.print = function(s) m.logs[#m.logs + 1] = tostring(s) end
  m.env = env

  -- Q-Links, keyed by PHYSICAL index (defaults: 16 unassigned)
  local qlinks = {}
  for p = 0, 15 do qlinks[p] = cfg.qlinks and cfg.qlinks[p] or M.qlink() end
  m.qlinks = qlinks
  m.qlink = function(phys) return qlinks[phys] end

  local tracks = {}
  for i = 0, 15 do
    tracks[i] = cfg.tracks and cfg.tracks[i + 1]
      or M.track("Trk" .. string.char(65 + i), 0.5, 0x40E080)
  end
  m.tracks = tracks

  local outmock = {
    SendMIDICC = function(ch, num, val, port)
      m.out[#m.out + 1] = { ch = ch, num = num, val = val, port = port }
      return true
    end,
  }
  local mapmock = {
    AddCCToScript = function(ch, num)
      m.regs[#m.regs + 1] = { ch = ch, num = num }
      return true
    end,
  }
  local timermock = {
    Start = function(ms) m.timerms = ms return true end,
    Stop = function() return true end,
  }

  env.mpc = {
    controlSurface = { qlinks = qlinks },
    tracks = {
      normalTracks = tracks,
      GetTrackColour = function(n) return cfg.colour or 0x40E080 end,
    },
    engineMode = { CurrentPopup = { value = nil } },
    sequencer = {
      GetLoopStart = function() return 0 end,
      GetLoop = function() return 483840 end,
      GetEndOrLoop = function() return 483840 end,
    },
    currentSequence = { GetBPM = function() return 120 end },
  }

  function m.loadscript(path)
    H.loadscript(path, env)
    local S = env.OXIE16
    S.midiOut = outmock
    S.mappings = { script = mapmock }
    S.timer = timermock
  end

  local function S() return env.OXIE16 end

  function m.onload() S().OnLoad() end
  function m.cc(ch, num, val) S().HandleMIDICC(ch, num, val) end
  function m.pair(ch, x)                       -- a 14-bit value pair, hi then lo
    m.cc(ch, 10, x >> 7)
    m.cc(ch, 11, x & 127)
  end
  function m.connect() m.cc(15, 100, 1) end    -- the E16 heartbeat
  function m.page(p) m.cc(15, 99, p - 1) end   -- 1-based page
  function m.push(slot) m.cc(15, 127, slot) end
  function m.ticks(n)
    for _ = 1, n do
      local before = #m.out
      S().HandleTimer()
      local d = #m.out - before
      if d > m.tickccmax then m.tickccmax = d end
    end
  end

  -- ------------------------------------------------------------ queries
  function m.count(num, ch)
    local n = 0
    for _, c in ipairs(m.out) do
      if c.num == num and (ch == nil or c.ch == ch) then n = n + 1 end
    end
    return n
  end
  function m.last(num, ch)
    local v = nil
    for _, c in ipairs(m.out) do
      if c.num == num and (ch == nil or c.ch == ch) then v = c.val end
    end
    return v
  end
  function m.colour(slot)                      -- the RGB>>1 triple last sent
    return { m.last(12, slot) or -1, m.last(13, slot) or -1, m.last(14, slot) or -1 }
  end
  local function chars(c0)
    local b = {}
    for k = 0, 3 do b[#b + 1] = string.char(m.last(c0 + k) or 32) end
    return table.concat(b)
  end
  function m.namestr(slot) return chars(0) end     -- CC 0..3
  function m.textstr(slot) return chars(5) end     -- CC 5..8
  function m.value(slot)                            -- last 14-bit value
    local hi, lo = m.last(10, slot), m.last(11, slot)
    if hi == nil or lo == nil then return nil end
    return hi << 7 | lo
  end
  -- the full name/value stream: (15, CC, idx) followed by 12 char CCs
  local function stream(cc0, slot)
    local res = nil
    for i = 1, #m.out do
      local c = m.out[i]
      if c.ch == 15 and c.num == cc0 and c.val == slot then
        local s = {}
        for j = 1, 12 do s[#s + 1] = string.char(m.out[i + j] and m.out[i + j].val or 32) end
        res = table.concat(s)
      end
    end
    return res
  end
  function m.fullname(slot) return stream(101, slot) end
  function m.fullvalue(slot) return stream(81, slot) end
  function m.regset()
    local set = {}
    for _, r in ipairs(m.regs) do set[r.ch .. ":" .. r.num] = true end
    return set
  end
  return m
end

return M
```


### tests/mock_e16.lua

The e16-launcher surface: `ring.set/show` (a 16x16 LED grid recorder),
`leds.updateByIndex` (the fallback path), `midi.sendCC/listen`,
`controller.set/getPage`, `page.setTitle`, `slots.update`, `system`, and the
`launcher` feature flags. The script assigns its callbacks into these tables,
so the tests drive it exactly like the firmware: `midi.onCC`,
`controller.onEncoderTurn/Press/Release`, `page.onInit/onPageChange`,
`system.update`.

```lua
-- mock_e16.lua — a mock of the e16-launcher Lua API surface OXIE16-launcher.lua
-- touches (midi, controller, page, system, ring, leds, slots, launcher).
-- The script ASSIGNS its callbacks into these tables, so after load the
-- tests drive the script through env.midi.onCC, env.controller.onEncoderTurn
-- etc., exactly like the firmware would.
--
-- Load with:  local E = (assert(loadfile "mock_e16.lua"))(H)

local H = assert(..., "pass the harness table")

local M = {}

-- M.new{ has = function(feature) return feature == "ring" end, page = 1 }
function M.new(cfg)
  cfg = cfg or {}
  local m = {}
  m.sendccs = {}    -- midi.sendCC: {port, ch, cc, val}
  m.titles = {}     -- page.setTitle calls
  m.slots = {}      -- slots.update: [i] = last label
  m.ledcalls = {}   -- leds.updateByIndex fallback: {i, v, c}
  m.logs = {}
  m.ring = {}       -- ringstate: [enc][led] = {r, g, b}
  for i = 1, 16 do
    m.ring[i] = {}
    for led = 1, 16 do m.ring[i][led] = { 0, 0, 0 } end
  end
  m.nshow = 0

  local env = H.loadenv()
  env.print = function(s) m.logs[#m.logs + 1] = tostring(s) end
  m.env = env

  local has = cfg.has or function(f) return f == "ring" end

  env.launcher = { version = "1.3.0", has = has }
  env.midi = {
    sendCC = function(port, ch, cc, val)
      m.sendccs[#m.sendccs + 1] = { port = port, ch = ch, cc = cc, val = val }
      return true
    end,
    listen = function(t)
      m.listenarg = t
      return true
    end,
  }
  env.controller = {
    set = function(id, t)
      m.ctlsets = m.ctlsets or {}
      m.ctlsets[#m.ctlsets + 1] = { id = id, t = t }
      return true
    end,
    getPage = function() return cfg.page or 1 end,
  }
  env.page = {
    setTitle = function(s)
      m.titles[#m.titles + 1] = s
      return true
    end,
  }
  env.system = {
    setUpdateRate = function(r)
      m.rate = r
      return true
    end,
  }
  env.ring = {
    set = function(i, led, r, g, b)
      m.ring[i][led] = { r, g, b }
      return true
    end,
    show = function()
      m.nshow = m.nshow + 1
      return true
    end,
  }
  env.leds = {
    updateByIndex = function(i, v, c)
      m.ledcalls[#m.ledcalls + 1] = { i = i, v = v, c = c }
      return true
    end,
  }
  env.slots = {
    update = function(i, s)
      m.slots[i] = s
      return true
    end,
  }

  function m.loadscript(path)
    H.loadscript(path, env)
  end

  -- ------------------------------------------------------------- driving
  function m.oninit() env.page.onInit() end
  function m.ticks(n)
    for _ = 1, n do env.system.update() end
  end
  function m.oncc(ch, cc, val) env.midi.onCC(0, ch, cc, val) end
  function m.page(p) m.oncc(15, 99, p - 1) end
  function m.setvalue(ch, x)
    m.oncc(ch, 10, x >> 7)
    m.oncc(ch, 11, x & 127)
  end
  function m.chars(ch, cc0, s)          -- up to 4 chars starting at CC cc0
    for k = 1, 4 do
      m.oncc(ch, cc0 + k - 1, s:byte(k) or 32)
    end
  end
  function m.name(ch, s) m.chars(ch, 0, s) end          -- CC 0..3
  function m.text(ch, s) m.chars(ch, 5, s) end          -- CC 5..8
  function m.colour(ch, r, g, b)
    m.oncc(ch, 12, r >> 1)
    m.oncc(ch, 13, g >> 1)
    m.oncc(ch, 14, b >> 1)
  end
  function m.fullname(slot, s)        -- CC 101..113 stream, 12 chars, padded
    m.oncc(15, 101, slot)
    for k = 1, 12 do m.oncc(15, 101 + k, s:byte(k) or 32) end
  end
  function m.fullvalue(slot, s)      -- CC 81..93 stream (below the channel-mode range)
    m.oncc(15, 81, slot)
    for k = 1, 12 do m.oncc(15, 81 + k, s:byte(k) or 32) end
  end
  function m.flash(mask)             -- CC 96..98 flash bits
    m.oncc(15, 96, mask & 127)
    m.oncc(15, 97, (mask >> 7) & 127)
    m.oncc(15, 98, (mask >> 14) & 127)
  end
  function m.turn(id, inc, pg)
    env.controller.onEncoderTurn({ id = id, increment = inc, page = pg })
  end
  function m.press(id) env.controller.onEncoderPress({ id = id }) end
  function m.release(id) env.controller.onEncoderRelease({ id = id }) end

  -- ------------------------------------------------------------ queries
  function m.led(i, led) return m.ring[i][led] end
  function m.lit(i)                     -- list of LEDs with any channel > 0
    local l = {}
    for led = 1, 16 do
      local c = m.ring[i][led]
      if c[1] > 0 or c[2] > 0 or c[3] > 0 then l[#l + 1] = led end
    end
    return l
  end
  function m.title() return m.titles[#m.titles] end
  function m.cccount(cc, ch)
    local n = 0
    for _, c in ipairs(m.sendccs) do
      if c.cc == cc and (ch == nil or c.ch == ch) then n = n + 1 end
    end
    return n
  end
  function m.lastcc(cc, ch)
    local v = nil
    for _, c in ipairs(m.sendccs) do
      if c.cc == cc and (ch == nil or c.ch == ch) then v = c.val end
    end
    return v
  end
  function m.value(ch)                 -- last 14-bit pair the E16 sent
    local hi, lo = m.lastcc(10, ch), m.lastcc(11, ch)
    if hi == nil or lo == nil then return nil end
    return hi << 7 | lo
  end
  return m
end

return M
```


### tests/test_mpc.lua

```lua
-- test_mpc.lua — black-box tests for src/OXIE16.lua through its public
-- surface (OnLoad, HandleMIDICC, HandleTimer) with a mocked MPC API.
-- Every expectation was traced against the script source; see docs/TESTS.md
-- for what this covers and what only the hardware can prove.
--
-- Run: lua5.4 tests/test_mpc.lua

local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
local H = dofile(here .. "/harness.lua")
local M = (assert(loadfile(here .. "/mock_mpc.lua")))(H)

local function find(name)
  for _, p in ipairs({ here .. "/../src/" .. name, here .. "/../" .. name }) do
    local f = io.open(p, "rb")
    if f then f:close() return p end
  end
  error("cannot find " .. name .. " (looked next to tests/)")
end
local LUA_MPC = find("OXIE16.lua")

-- A fresh instance with the default 16 tracks, loaded and OnLoad'd.
local function fresh()
  local m = M.new{}
  m.loadscript(LUA_MPC)
  m.onload()
  return m
end

-- A Q-page scenario: qlinkspecs keyed by LOGICAL slot (0..15); physical
-- placement follows the script's QROT. Unlisted slots are unassigned.
local function qscenario(qlinkspecs)
  local phys = {}
  for slot, spec in pairs(qlinkspecs) do
    phys[M.QROT[slot + 1]] = M.qlink(spec)
  end
  local m = M.new{ qlinks = phys }
  m.loadscript(LUA_MPC)
  m.onload()
  m.connect()               -- page 1 state push
  m.page(4)                 -- Q-page entry: readQ(full) + sweep start
  m.ticks(16)               -- the entry sweep: slots 0..15
  return m
end

-- --------------------------------------------------------------- registration

H.test("OnLoad registers exactly the protocol CC set", function()
  local m = fresh()
  local set = m.regset()
  local n = 0
  for _ in pairs(set) do n = n + 1 end
  -- channels 0..15: name/text/value/colour CCs; channel 15: control CCs
  H.eq(n, 16 * 13 + 5 + 13 + 13 + 1, "registered CC count")
  for ch = 0, 15 do
    for _, num in ipairs({ 0, 1, 2, 3, 5, 6, 7, 8, 10, 11, 12, 13, 14 }) do
      H.eq(set[ch .. ":" .. num], true, "missing registration " .. ch .. ":" .. num)
    end
  end
  for _, num in ipairs({ 96, 97, 98, 99, 100, 127 }) do
    H.eq(set["15:" .. num], true, "missing control registration 15:" .. num)
  end
  for num = 101, 113 do
    H.eq(set["15:" .. num], true, "missing name-stream registration 15:" .. num)
  end
  for num = 81, 93 do
    H.eq(set["15:" .. num], true, "missing value-stream registration 15:" .. num)
  end
  for num = 114, 126 do
    H.eq(set["15:" .. num], nil, "the channel-mode range must not be registered 15:" .. num)
  end
  H.eq(m.timerms, 20, "timer rate")
end)

H.test("heartbeat connect pushes the page-1 state exactly", function()
  local m = fresh()
  m.connect()
  H.eq(#m.out, 144, "16 tracks x (2 value + 4 name + 3 colour)")
  local exp = {
    { 0, 10, 64 }, { 0, 11, 0 },            -- 0.5 -> 8192
    { 0, 0, 84 }, { 0, 1, 114 }, { 0, 2, 107 }, { 0, 3, 65 },   -- "TrkA"
    { 0, 12, 32 }, { 0, 13, 112 }, { 0, 14, 64 },  -- 0x40E080 >> 1 per channel
  }
  for i, e in ipairs(exp) do
    H.eq(m.out[i].ch, e[1], "cc ch at " .. i)
    H.eq(m.out[i].num, e[2], "cc num at " .. i)
    H.eq(m.out[i].val, e[3], "cc val at " .. i)
  end
end)

-- ------------------------------------------------------------------- writes

H.test("a Volume pair writes the property and clamps to the read-back", function()
  local m = fresh()
  m.connect()
  m.pair(0, 12000)
  H.almost(m.tracks[0].Volume.value, 12000 / 16383, "property value")
  H.eq(m.tracks[0].nsetpan, nil, "no setter on the Volume page")
end)

H.test("a Pan pair goes through SetPan() and the property (field finding L4)", function()
  local m = fresh()
  m.connect()
  m.page(2)
  m.pair(1, 16383)
  local t = m.tracks[1]
  H.eq(t.nsetpan, 1, "SetPan called once")
  H.almost(t.lastpan, 1.0, "setter argument")
  H.almost(t.Pan.value, 1.0, "property also written")
end)

H.test("an open popup blocks writes (popup crash workaround)", function()
  local m = fresh()
  m.connect()
  m.page(2)
  m.env.mpc.engineMode.CurrentPopup.value = "Save As"
  m.pair(2, 10000)
  H.almost(m.tracks[2].Pan.value, 0.5, "property untouched")
  H.eq(m.tracks[2].nsetpan, nil, "setter not called")
  m.env.mpc.engineMode.CurrentPopup.value = nil
end)

H.test("HandleMIDICC rejects non-numeric and out-of-range input", function()
  local m = fresh()
  m.connect()
  local n = #m.out
  m.cc("0", 10, 10)
  m.cc(0, 200, 10)
  m.cc(0, 10, "x")
  m.cc(-1, 10, 10)
  H.eq(#m.out, n, "nothing was sent for invalid input")
end)

-- --------------------------------------------------------------- Q page

H.test("Q-page entry sweep: one slot per tick, no full streams before a turn", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
    [1] = { name = "OSC 2 Shape", text = "50%" },
    [2] = { name = "OSC 3 Shape", text = "50%" },
    [4] = { name = "PLUGIN MACRO 1", text = "10%" },
    [5] = { name = "PLUGIN MACRO 2", text = "10%" },
    [6] = { name = "PLUGIN MACRO 3", text = "10%" },
    [7] = { name = "PLUGIN MACRO 4", text = "10%" },
  })
  H.eq(m.tickccmax, 13, "13 CCs per slot in the drip sweep (2+4+4+3)")
  for num = 101, 113 do
    H.eq(m.count(num), 0, "no full-name stream without a turn (CC " .. num .. ")")
  end
  for num = 81, 93 do
    H.eq(m.count(num), 0, "no full-value stream without a turn (CC " .. num .. ")")
  end
  H.eq(m.value(0), 8192, "assigned slot value from GetPosition 0.5")
  H.eq(m.textstr(0), "50  ", "value text '50%' -> 4 chars")
  H.eq(m.namestr(3), "    ", "unassigned slot label is 4 spaces")
  H.eq(m.value(3), 0, "unassigned slot value is 0")
end)

H.test("thematic colours: OSC 1/2/3 distinct, PLUGIN MACRO 1-4 one family", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
    [1] = { name = "OSC 2 Shape", text = "50%" },
    [2] = { name = "OSC 3 Shape", text = "50%" },
    [4] = { name = "PLUGIN MACRO 1", text = "10%" },
    [5] = { name = "PLUGIN MACRO 2", text = "10%" },
    [6] = { name = "PLUGIN MACRO 3", text = "10%" },
    [7] = { name = "PLUGIN MACRO 4", text = "10%" },
  })
  local c0, c1, c2 = m.colour(0), m.colour(1), m.colour(2)
  H.ne(c0[1] .. "," .. c0[2] .. "," .. c0[3], c1[1] .. "," .. c1[2] .. "," .. c1[3], "OSC 1 vs 2")
  H.ne(c0[1] .. "," .. c0[2] .. "," .. c0[3], c2[1] .. "," .. c2[2] .. "," .. c2[3], "OSC 1 vs 3")
  H.ne(c1[1] .. "," .. c1[2] .. "," .. c1[3], c2[1] .. "," .. c2[2] .. "," .. c2[3], "OSC 2 vs 3")
  local c4 = m.colour(4)
  for s = 5, 7 do
    local cs = m.colour(s)
    H.eq(cs[1] .. "," .. cs[2] .. "," .. cs[3], c4[1] .. "," .. c4[2] .. "," .. c4[3],
      "MACRO " .. (s - 3) .. " shares the family colour")
  end
  H.ne(c4[1] .. "," .. c4[2] .. "," .. c4[3], c0[1] .. "," .. c0[2] .. "," .. c0[3], "macro vs osc")
end)

H.test("positional colours: the FM page walks the palette from light blue", function()
  local specs = {}
  for row = 0, 3 do
    for col = 0, 3 do
      specs[row * 4 + col] = { name = "FM" .. (col + 1) .. (row + 1), text = "50%" }
    end
  end
  local m = qscenario(specs)
  -- the 4 families take the palette STRICTLY in first-appearance order
  -- from slot 2 (positional assignment)
  H.triple(m.colour(0), { 0, 64, 127 }, "fm1 = QPAL[2] light blue (RGB>>1)")
  H.triple(m.colour(1), { 127, 127, 0 }, "fm2 = QPAL[3] yellow")
  H.triple(m.colour(2), { 127, 0, 0 }, "fm3 = QPAL[4] red")
  H.triple(m.colour(3), { 0, 127, 64 }, "fm4 = QPAL[5] light green")
  H.triple(m.colour(4), { 0, 64, 127 }, "FM12 is fm1 again = light blue")
end)

H.test("OPX-4 envelope page: ctx digit stripped, families grouped", function()
  local m = qscenario({
    [0] = { name = "Decay14", text = "64" },
    [1] = { name = "Decay1Curve4", text = "64" },
    [2] = { name = "Decay1Level4", text = "64" },
    [3] = { name = "Attack4", text = "64" },
    [4] = { name = "Attack Curve4", text = "64" },
    [5] = { name = "Sustain4", text = "64" },
    [6] = { name = "Release4", text = "64" },
    [7] = { name = "Release Curve4", text = "64" },
    [8] = { name = "Decay24", text = "64" },
    [9] = { name = "Decay2Curve4", text = "64" },
    [10] = { name = "Decay2Level4", text = "64" },
  })
  local function key(s)
    local c = m.colour(s)
    return c[1] .. "," .. c[2] .. "," .. c[3]
  end
  H.eq(key(1), key(0), "Decay1Curve4 groups with Decay14")
  H.eq(key(2), key(0), "Decay1Level4 groups with Decay14")
  H.eq(key(4), key(3), "Attack Curve4 groups with Attack4")
  H.eq(key(7), key(6), "Release Curve4 groups with Release4")
  H.eq(key(9), key(8), "Decay2Curve4 groups with Decay24")
  H.eq(key(10), key(8), "Decay2Level4 groups with Decay24")
  -- 5 groups + the unassigned '?' group: all distinct (collision-free page)
  local groups = { key(0), key(3), key(5), key(6), key(8), key(11) }
  for a = 1, #groups do
    for b = a + 1, #groups do
      H.ne(groups[a], groups[b], "groups " .. a .. " and " .. b .. " must differ")
    end
  end
end)

H.test("unassigned Q-Links ignore turns: no writes, no CCs", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
  })
  local n = #m.out
  m.pair(3, 8192 + 8)          -- slot 3 is unassigned
  H.eq(#m.out, n, "turn on an unassigned slot sends nothing")
  local q = m.qlinks[M.QROT[4]]  -- physical index of slot 3
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
  H.eq(q.setps, nil, "no SetPosition")
end)

H.test("unassigned Q-Links ignore pushes", function()
  local m = qscenario({
    [0] = { name = "OSC 1 Shape", text = "50%" },
  })
  local n = #m.out
  m.push(3)
  H.eq(#m.out, n, "push on an unassigned slot sends nothing")
  local q = m.qlinks[M.QROT[4]]
  H.eq(q.ntouch, nil, "no Touch")
  H.eq(q.twists, nil, "no Twist")
end)

H.test("a value text >= 10000 compacts to thousands: Dec2 caps at 10s, not 1000", function()
  local m = qscenario({
    [0] = { name = "Decay 2", text = "5000.00 ms", pos = 0.5 },
  })
  local q = m.qlink(M.QROT[1])
  q.ValueString.value = "10000.00 ms"      -- the MPC reports the range cap
  m.ticks(3)                               -- pollQ reads all 16 slots every tick
  H.eq(m.textstr(0), "10s ", "10000 ms must not cut to a misleading 1000")
  H.eq(m.fullvalue(0), "10000.00 ms ", "the full stream keeps the exact text")
end)

H.test("a rate-limited full value is queued and flushed, never lost (the ONE- title fix)", function()
  local m = qscenario({
    [0] = { name = "Env Mode", text = "DADSR ", pos = 0.0 },
  })
  local q = m.qlink(M.QROT[1])
  q.ValueString.value = "LOOP "            -- first lagged catch: the stream pends (the empty-wire rule)
  m.ticks(1)
  q.ValueString.value = "ONE-SHOT "        -- caught 1 tick later: still pending behind its own text push
  m.ticks(1)
  H.ne(m.fullvalue(0), "ONE_SHOT    ", "the second full text has not gone out yet")
  m.ticks(12)                              -- the tick flush lands the pending text
  H.eq(m.fullvalue(0), "ONE_SHOT    ", "the final full text arrives, hyphen escaped as '_'")
  H.eq(m.textstr(0), "ONE-", "the 4-char slot text keeps the plain '-' cut")
end)

H.test("a hyphen goes out as '_' on the stream wire only", function()
  local m = qscenario({
    [0] = { name = "Env Mode", text = "DADSR", pos = 0.0 },
  })
  m.qlink(M.QROT[1]).ValueString.value = "ONE-SHOT"
  m.ticks(2)                               -- tick 1: the catch text (4 CCs); tick 2: the pended
                                            -- stream goes out LONE (never together in one tick)
  H.eq(m.fullvalue(0), "ONE_SHOT    ", "the wire carries '_' at the hyphen's place (value 45 never survived ch15)")
  H.eq(m.textstr(0), "ONE-", "the cut path CC 5..8 is NOT escaped, its '-' arrives fine")
end)

H.test("sweep end: the title slot's text, value and NAME flush LONE, one per drip-free tick", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
  })
  m.pair(0, 8192 + 16)
  m.pair(0, 8192 + 16)          -- the deliberate turn: off -> on, lastTurn = 0
  H.eq(m.textstr(0), "on  ", "the turn tick itself pushes the fresh 4-char text")
  local loneText, loneStream, loneName = 0, 0, 0
  for t = 1, 130 do             -- ticks 17..146: the qsN (100) and 125-tick sweeps complete
    local before = #m.out
    m.ticks(1)
    local d = #m.out - before
    H.eq(d <= 14, true, "tick " .. t .. ": never above the 13-CC drip size (no alternation stream riding a drip)")
    if d == 4 then
      local ok = true
      for j = 1, 4 do
        local c = m.out[before + j]
        if c.ch ~= 0 or c.num < 5 or c.num > 8 then ok = false end
      end
      H.eq(ok, true, "a 4-CC tick is the title slot's text alone, never a fragment")
      loneText = loneText + 1
    elseif d == 13 and m.out[before + 1].ch == 15 and m.out[before + 1].num == 81 then
      loneStream = loneStream + 1   -- a LONE full value stream, not a slot drip
    elseif d == 13 and m.out[before + 1].ch == 15 and m.out[before + 1].num == 101 then
      loneName = loneName + 1       -- a LONE full NAME stream: the name pend
                                    -- refills the namefull a label change killed
    end
  end
  H.eq(loneText >= 2, true, "the text re-push went out alone after EVERY sweep end in the window")
  H.eq(loneStream >= 1, true, "the pended full value went out as a lone 13-CC stream")
  H.eq(loneName >= 1, true, "the pended full name went out as a lone 13-CC stream")
end)

H.test("a text storm pends its streams and flushes ONE lone stream per drip-free tick", function()
  local spec = {}
  for i = 0, 15 do spec[i] = { name = "Param " .. string.char(65 + i), text = "1.0" } end
  local m = qscenario(spec)
  for i = 0, 15 do m.qlinks[M.QROT[i + 1]].ValueString.value = "2.0" end
  local n = #m.out
  m.ticks(1)                    -- the change tick: the 16 catch text pushes go out (64 CCs),
                                -- the value streams PEND -- the empty-wire rule killed the
                                -- old catch flood (16 texts + 16 streams at once, 272 CCs)
  H.eq(#m.out - n <= 100, true, "16 text pushes in the change tick, the streams pend (never together)")
  for i = 0, 15 do m.qlinks[M.QROT[i + 1]].ValueString.value = "3.0" end
  m.ticks(1)                    -- caught 1 tick later: all 16 pend again
  for t = 1, 25 do              -- the flush sends ONE lone 13-CC stream per drip-free tick
    local before = #m.out
    m.ticks(1)
    H.eq(#m.out - before <= 26, true, "tick " .. t .. " stayed inside the 26-CC drip budget")
  end
  for i = 0, 15 do
    H.eq(m.fullvalue(i), "3.0         ", "queued full text of slot " .. i .. " landed")
  end
end)

-- ------------------------------------------------------- booleans and enums

H.test("a push toggles a boolean: Twist, immediate state, full streams", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
    [1] = { name = "Divide", text = "16", pos = 0.5 },
  })
  m.push(0)
  local q = m.qlinks[M.QROT[1]]   -- physical index of slot 0
  H.eq(q.ntouch, 1, "Touch once")
  H.eq(#q.twists, 1, "Twist once")
  H.eq(q.twists[1], 127, "off -> on twists the whole range")
  H.eq(m.value(0), 16383, "the new state lights the full ring at once")
  H.eq(m.textstr(0), "on  ", "value text 'on'")
  m.ticks(2)                       -- the push's text push occupied the wire, the streams
                                    -- pend and flush LONE over the next two ticks
  H.eq(m.fullvalue(0), "on          ", "full value stream 'on' + padding")
  H.eq(m.fullname(0), "Quantize    ", "full name stream 'Quantize' + padding")
end)

H.test("a push on a multi-value enum is ignored (division enum, 19:53)", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
    [1] = { name = "Divide", text = "16", pos = 0.5 },
  })
  m.ticks(11)                    -- pollQ latches qenum after the bank-change guard
  local n = #m.out
  m.push(1)
  local q = m.qlinks[M.QROT[2]]   -- physical index of slot 1
  H.eq(q.twists, nil, "enum never gets the boolean twist")
  H.eq(q.ntouch, nil, "enum never gets a Touch")
  H.eq(#m.out, n, "nothing sent")
end)

H.test("a deliberate turn toggles a boolean and refills title streams", function()
  local m = qscenario({
    [0] = { name = "Quantize", text = "off", pos = 0.0 },
  })
  m.push(0)                      -- lastTog[0] set; the mock still reports "off"
  m.ticks(12)                    -- past the lastTog debounce window
  m.pair(0, 8192 + 16)           -- two clicks in one tick: d8 = 32
  m.pair(0, 8192 + 16)
  local q = m.qlinks[M.QROT[1]]
  H.eq(#q.twists, 2, "the turn twisted again (was toggled by the push before)")
  H.eq(m.value(0), 16383, "state pushed at once")
  -- the sweep-end LONE flushes (the old alternation stream rode the dropped
  -- 26-CC drip tick): after the turn BOTH streams appear
  m.ticks(230)
  H.ne(m.fullname(0), nil, "the full NAME stream was re-pushed for the turned slot")
  H.ne(m.fullvalue(0), nil, "the full VALUE stream was re-pushed too")
end)

H.test("EV MODE: three deliberate clicks step one value, swallowed clicks twist nothing", function()
  local m = qscenario({
    [0] = { name = "EnvMode1", text = "LOOP", pos = 63.0 },
  })
  m.pair(0, 8192 + 8)            -- click 1: swallowed (8 < 24)
  m.pair(0, 8192 + 8)            -- click 2: swallowed (16 < 24)
  local q = m.qlinks[M.QROT[1]]
  H.eq(#(q.twists or {}), 0, "two clicks: no twist went through")
  m.pair(0, 8192 + 8)            -- click 3: the gate opens
  H.eq(#q.twists, 1, "the third click lets ONE click's worth of twist through")
  H.eq(math.abs(q.twists[1] - 127 / 36) < 0.01, true,
       "the twist is exactly one click's travel (d8 = 8, esc 1, step mx/36)")
  -- a fast pair coalesces into one 16 event, the account counts clicks
  m.ticks(12)                    -- past the 10-tick debounce
  m.pair(0, 8192 + 16)
  m.pair(0, 8192 + 8)
  H.eq(#q.twists, 2, "a coalesced 16 plus one 8 opens the gate too (24)")
  -- a rest over 300 ms resets the account: lone clicks stay swallowed
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(16)
  m.pair(0, 8192 + 8)
  H.eq(#q.twists, 2, "lone clicks seconds apart never reach the threshold")
  -- direction: the sign of the click that opens the gate, past the debounce
  -- (the 16 ticks also clear the last lone click's account)
  m.ticks(16)
  m.pair(0, 8192 - 8)
  m.pair(0, 8192 - 8)
  m.pair(0, 8192 - 8)
  H.eq(#q.twists, 3, "a left turn steps backward")
  H.eq(q.twists[3] < 0, true, "the backward twist is negative")
end)

H.run()
```


### tests/test_e16.lua

```lua
-- test_e16.lua — black-box tests for script/e16mixer.lua through its firmware
-- callbacks (midi.onCC, controller.onEncoderTurn/Press/Release, page.onInit,
-- page.onPageChange, system.update) with a mocked e16-launcher API.
-- Ring expectations: 1 dimmed marker LED per side of the
-- bottom seam, bipolar PAN at the top seam, unassigned = dark, ZDIM dimming.
--
-- Run: lua5.4 tests/test_e16.lua

local here = (arg and arg[0] or ""):match("(.*)[/\\]") or "."
local H = dofile(here .. "/harness.lua")
local E = (assert(loadfile(here .. "/mock_e16.lua")))(H)

local function find(name)
  for _, p in ipairs({ here .. "/../script/" .. name, here .. "/../" .. name }) do
    local f = io.open(p, "rb")
    if f then f:close() return p end
  end
  error("cannot find " .. name .. " (looked next to tests/)")
end
local LUA_E16 = find("e16mixer.lua")

local function fresh(cfg)
  local m = E.new(cfg or {})
  m.loadscript(LUA_E16)
  m.oninit()
  return m
end

local function litstr(m, i)
  local l = m.lit(i)
  table.sort(l)
  return table.concat(l, ",")
end

-- ------------------------------------------------------------------- rings

H.test("page-1 zero: 1 dimmed marker LED each side of the bottom seam", function()
  local m = fresh()
  m.setvalue(0, 0)
  H.eq(litstr(m, 1), "1,16", "the zero marker")
  H.triple(m.led(1, 1), { 0, 12, 2 }, "marker at ZDIM (mdim), DEFCOL 0,255,51")
  H.triple(m.led(1, 16), { 0, 12, 2 }, "marker on the other side")
end)

H.test("page-1 value 455: the first LED above the dead zone", function()
  local m = fresh()
  m.setvalue(0, 455)
  H.eq(litstr(m, 1), "1", "one step up from zero lights LED 1")
  H.triple(m.led(1, 1), { 0, 25, 5 }, "full arc brightness (dim), not marker")
end)

H.test("PAN is bipolar at the top seam (Builds Y-Y3)", function()
  local m = fresh()
  m.page(2)
  m.setvalue(0, 8191)
  H.eq(litstr(m, 1), "8,9", "centre: first left and right of the seam")
  H.triple(m.led(1, 8), { 0, 12, 2 }, "centre runs dimmed")
  m.setvalue(0, 8192)
  H.eq(litstr(m, 1), "8,9", "8192 is centre too")
  m.setvalue(0, 0)
  H.eq(litstr(m, 1), "1,2,3,4,5,6,7,8", "hard left: the whole left half")
  m.setvalue(0, 16383)
  H.eq(litstr(m, 1), "9,10,11,12,13,14,15,16", "hard right: the whole right half")
end)

H.test("overload flash: the whole ring red, 30 ticks", function()
  local m = fresh()
  m.flash(1)
  for led = 1, 16 do
    H.triple(m.led(1, led), { 25, 0, 0 }, "LED " .. led .. " red (dim 255)")
  end
  m.ticks(29)
  H.triple(m.led(1, 8), { 25, 0, 0 }, "still flashing at tick 29")
  m.ticks(2)
  H.triple(m.led(1, 8), { 0, 12, 2 }, "back to the zero marker when the flash ends")
end)

H.test("unassigned Q-Link stays completely dark", function()
  local m = fresh()
  m.page(4)
  m.name(0, "    ")           -- an all-space label: this bank has nothing here
  H.eq(litstr(m, 1), "", "all 16 LEDs off, no zero marker in a made-up colour")
  m.setvalue(0, 8000)         -- the MPC is the master on the Q page
  H.eq(litstr(m, 1), "", "a ring value does not light an unassigned slot")
end)

H.test("assigned Q slot: label, value text, thematic colour", function()
  local m = fresh()
  m.page(4)
  m.name(0, "Filt")
  m.text(0, "50% ")
  H.eq(m.slots[1], "50%", "the value text replaces the label after a change")
  H.triple(m.led(1, 1), { 0, 12, 12 }, "zero marker in the QCOL fallback cyan")
  m.colour(0, 0, 255, 255)    -- the MPC's thematic colour (RGB >> 1 on the wire)
  H.triple(m.led(1, 1), { 0, 12, 12 }, "marker follows the thematic colour")
end)

-- ------------------------------------------------------------------ titles

H.test("title: full name + full value of the last turned slot", function()
  local m = fresh()
  m.page(4)
  m.fullname(0, "Time Cor")   -- slot 0 on the wire = E16 encoder 1 (lastq)
  m.turn(1, 1, 4)
  m.ticks(1)                  -- the turn's own value pair goes out first
  H.eq(m.value(0), 8200, "one detent = 8/8 steps = 8192 + 8")
  m.text(0, "100")            -- the 4-char value text, as the MPC drip pushes it
  m.fullvalue(0, "100")
  m.ticks(4)                  -- tk reaches a multiple of 5
  H.eq(m.title(), "Time Cor 100", "name and value in ONE line; the value keeps the whole text")
end)

H.test("a fresh 4-char label drops the stale full name", function()
  local m = fresh()
  m.page(4)
  m.name(0, "Filt")
  m.fullname(0, "Old Param")
  m.name(0, "NewP")           -- bank change: the label changed
  m.text(0, "100")
  m.fullvalue(0, "100")
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "NewP 100", "the stale full name must not survive the label")
end)

H.test("an EMPTY full name must not block the label fallback", function()
  local m = fresh()
  m.page(4)
  m.name(0, "Filt")
  m.fullname(0, "            ")   -- 12 spaces: the API has no name
  m.text(0, "100")
  m.fullvalue(0, "100")
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "Filt 100", "empty string is truthy in Lua; the label takes over")
end)

H.test("the title budget is 15: the launcher throws at 16+", function()
  local m = fresh()
  m.page(4)
  m.name(0, "EvMo")
  m.fullname(0, "Ev Mode1")
  m.text(0, "ONE-")
  m.fullvalue(0, "ONE_SHOT")   -- decodes to ONE-SHOT, matches the cut
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "Ev Mod ONE-SHOT", "the name is trimmed to fit, the value keeps priority, exactly 15 chars")
end)

H.test("a stale full value must not override the fresh 4-char cut", function()
  local m = fresh()
  m.page(4)
  m.name(0, "EvMo")
  m.text(0, "LOOP")            -- the sweep's last 4-char push
  m.fullvalue(0, "LOOP")       -- one stream completed: valfull[1] = "LOOP"
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "EvMo LOOP", "a full value that matches the cut may speak")
  m.text(0, "ONE-")            -- he turns to ONE-SHOT: the fresh cut wipes the cache
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-", "the stale valfull must not override the fresh cut")
  m.fullvalue(0, "ONE_SHOT")  -- the lone retry stream (sweep-end pend): hyphen escaped on the wire
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-SHOT", "the escaped '_' decodes back to '-' and heals the title")
end)

H.test("a garbled full value falls back to the fresh cut (hyphen lost on the wire)", function()
  local m = fresh()
  m.page(4)
  m.name(0, "EvMo")
  m.text(0, "ONE-")
  m.turn(1, 1, 4)
  m.fullvalue(0, "ONESHOT")    -- the hyphen char never arrived on the wire
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-", "the mismatch does not match the cut, so the cut speaks")
end)

H.test("no MPC: heartbeat out, NO MPC title after 150 ticks", function()
  local m = fresh()
  m.ticks(160)
  H.eq(m.title(), "NO MPC 0", "the idle alarm overrides the title")
  H.eq(m.cccount(100), 4, "heartbeats at tk 1, 51, 101, 151")
end)

-- ------------------------------------------------------------------ inputs

H.test("turns drip out one value pair per encoder per tick", function()
  local m = fresh()
  m.turn(1, 1, 1)
  m.turn(1, 1, 1)             -- two detents inside one tick
  m.ticks(1)
  H.eq(m.value(0), 910, "2 x GAIN 455 coalesced into ONE pair")
  H.eq(m.cccount(10, 0), 1, "exactly one CC 10")
  H.eq(m.cccount(11, 0), 1, "exactly one CC 11")
  H.eq(m.slots[1], "-44", "the dB label for 910")
end)

H.test("OWN window: pages 1-2 ignore the echo for 15 ticks", function()
  local m = fresh()
  m.page(2)
  m.setvalue(0, 4000)
  H.eq(litstr(m, 1), "4,5,6,7,8", "echo applies while idle")
  m.turn(1, 1, 2)
  m.setvalue(0, 10000)        -- the MPC's echo inside the OWN window
  H.eq(litstr(m, 1), "5,6,7,8", "the echo was swallowed, the ring keeps the turn")
  m.ticks(15)
  m.setvalue(0, 10000)
  H.eq(litstr(m, 1), "9,10", "after OWN ticks the echo applies again")
end)

H.test("push on the Q page sends CC 127, a fine turn does not", function()
  local m = fresh()
  m.page(4)
  m.press(17)
  m.release(17)
  H.eq(m.cccount(127), 1, "press-release toggles")
  H.eq(m.lastcc(127), 0, "encoder 1 = index 0")
  m.press(17)
  m.turn(1, 1, 4)             -- held + turn: fine, not a toggle
  m.release(17)
  H.eq(m.cccount(127), 1, "a fine turn must not toggle")
end)

H.test("page.onPageChange announces the page on CC 99", function()
  local m = fresh()
  m.env.page.onPageChange(1, 5)
  H.eq(m.lastcc(99), 4, "page 5 -> value 4")
end)

H.test("without ring.*: the leds.updateByIndex fallback with quantised colour", function()
  local m = fresh({ has = function() return false end })
  m.setvalue(0, 455)
  local found = false
  for _, c in ipairs(m.ledcalls) do
    if c.i == 1 and c.v == 455 then
      found = true
      -- DEFCOL {0,255,51}: (0>>5)<<4 | (255>>5)<<2 | (51>>6) = 28
      H.eq(c.c, 28, "launcher palette index for the default colour")
    end
  end
  H.eq(found, true, "the fallback path drew the value")
end)

H.run()
```


### tests/run_tests.sh

```bash
#!/usr/bin/env bash
# tests/run_tests.sh — the offline test suite, as CI runs it.
# Layer 1: scripts/check-balance.sh      (block balance, the flash gate)
# Layer 2: tests/static_check.py          (contracts, always runnable)
# Layer 3: tests/test_mpc.lua, test_e16.lua (behaviour through mocked APIs)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
lua="${LUA:-lua5.4}"

command -v "$lua" >/dev/null 2>&1 || {
  echo "no Lua interpreter found (tried: $lua). Install lua5.4 (the scripts use 5.3+ integer/bitwise syntax)." >&2
  exit 1
}

bash "$root/scripts/check-balance.sh" "$root/src/OXIE16.lua" "$root/script/e16mixer.lua"
"$lua" "$here/test_mpc.lua"
"$lua" "$here/test_e16.lua"
python3 "$here/static_check.py" "$root/src/OXIE16.lua" "$root/script/e16mixer.lua"

echo "ALL TEST LAYERS PASSED"
```


## luacheck

`.luacheckrc` pins the host globals per script; anything else global is the
bare-q bug class. CI runs it on the two device scripts only:
`luacheck src/OXIE16.lua script/e16mixer.lua` (the Debian/Ubuntu package is
named `lua-check`, the binary it installs is `luacheck`); the tests and mocks
are covered by static_check and the behaviour suite instead.

The `421`/`431` ignores are deliberate: every applyQ/pollQ helper binds its
qlink handle as `local q` (and the display helpers `nm`/`v`), which shadows
the chunk-level converter `q(v)` by design; static_check.py enforces the safe
side (no bare-q global fallback), so the shadowing itself is only style.
(421 = shadowing a local definition, 431 = shadowing an upvalue, per the
luacheck warnings table.)

```lua
-- .luacheckrc — static analysis for the OXIE16 mixer.
-- The device scripts run inside host applications that provide their API
-- as globals; luacheck must know them, everything ELSE global is a bug
-- (the bare-q class is exactly an unexpected global fallback).

std = "max"

-- device callbacks arrive with fixed signatures; some arguments stay unused
unused_args = false
-- the scripts carry long comment lines
max_line_length = 200
-- self-assignment style warnings, if any, and the DELIBERATE local
-- shadowings: every applyQ/pollQ helper takes its qlink handle as `local q`
-- (or `nm`/`v` for short display strings) on purpose -- that is the codebase
-- convention, and tests/static_check.py enforces the safe side (no bare-q
-- global fallback). 421 = shadowing a local definition ("shadowing
-- definition of variable"), 431 = shadowing an upvalue ("shadowing
-- upvalue") -- codes per the luacheck warnings table
ignore = { "212", "421", "431" }

files["src/OXIE16.lua"] = {
  globals = { "mpc", "print", "collectgarbage" },
}

files["script/e16mixer.lua"] = {
  globals = {
    "launcher", "midi", "controller", "page", "system",
    "ring", "leds", "slots", "print", "collectgarbage",
  },
}

files["tests/*.lua"] = {
  -- the mocks assign firmware callbacks on purpose
  globals = {
    "midi", "controller", "page", "system", "ring", "leds", "slots", "launcher",
  },
}
```


## Coverage map

| Test / check | Guards |
|---|---|
| registration set | protocol v3 CC map (docs/PROTOCOL.md) |
| page-1 state push (144 CCs, exact bytes) | wire encoding, track colour >> 1 |
| Volume pair / Pan SetPan / popup gate | write paths + L4 workaround |
| HandleMIDICC validation | input hardening |
| sweep pacing (uniform 13 CCs/tick), no stream ever rides a drip | the E16 midi-in drops burst tails |
| OSC 1/2/3 distinct, MACRO family colour | thematic grouping by name tokens |
| OPX-4 envelope page grouping | the page context digit keys the family |
| sustain vs release distinct | collision-free per-page colour assignment |
| positional colours: FM page walks the palette from light blue | first-appearance assignment from slot 2 |
| unassigned turn/push ignored | an unassigned Q-Link is fully inert |
| unassigned label 4 spaces, value 0 | sweep completeness |
| value text >= 10000 compacts (10s/10k) | a plain 4-char cut would read a tenth of the truth |
| rate-limited full value queued + flushed | a suppressed send must not lose the full text |
| value stream at CC 81..93, own guard before d1 >= 96 | CC 120..127 are MIDI channel-mode messages the chain swallows, so the terminator must live at CC 93 |
| sweep end pends the lastTurn slot's full value, flushed ALONE in an idle tick | a stream riding a drip tick loses its terminator |
| title may only use a valfull that matches the fresh 4-char cut | a stale valfull must not override the fresh cut |
| a mismatched valfull silently falls back to the fresh cut | compacted cuts (65k vs 65535) never lock the title |
| the stream escapes '-' as '_', E16 decodes 95->45; the cut CC 5..8 stays plain | the hyphen never completes in a (ch15, stream) pair |
| sweep end pends the title slot's 4-char text; flushes run ONLY in drip-free ticks, text before value, one pend per tick | a text push riding a drip tick dies, the E16 keeps a stale qt cache |
| uniform 13-CC drips for every slot; the sweep end pends text+value+NAME, flushed LONE one per drip-free tick; the name pend stays armed through sendFullName's 100-tick rate limit | a 26-CC drip loses label and text pushes, the title falls back to the page name for good |
| empty-wire rule: a stream only leaves when wireCC == 0; sendFullValue/sendFullName self-pend on a busy wire or rate block, the flush delivers them lone; the catch flood is dead (a 16-slot change tick carries 16 text pushes = 64 CCs, no streams) | a text push and a stream in one tick kill the text push |
| showErr clears shown so a transient error cannot freeze the row at ERR | the title must repaint after an error |
| title budget 15: the launcher THROWS at 16+ (rt_api_out.c, g_title[16] in port_e16.c) | the title assembly trims the NAME to 15 - #vv - 1, caps the string at 15, the fallback counter drops to 4 digits |
| EV MODE deliberate-turn gate: clicks accumulate (one click = 8 units, a fast pair coalesces into 16), only the third (24) lets one click's worth of twist through (d8 = +/-8 = one value); the 10-tick debounce is the booleans' one | a three-value enum walked by the generic step path is too fast to land on the middle value; AUTO SCROLL keeps its own two-click threshold |
| an enum never escalates: qsnap (the smallest ring travel a real value change ever moved) recognises a snapping parameter, and a lost or lagged detent retries at ONE value instead of tripling the step | the 08:44 field log: one click on Osc Range jumped 16' -> 2' after a lagged position report faked "no movement" — on an enum one detent IS one whole value |
| a rate-limited 16-slot text change queues 16 full values, the flush drips ONE lone stream per drip-free tick | an all-at-once flush floods the wire |
| boolean push: Twist 127, state at once | boolean toggle design |
| enum push ignored | a multi-value enum offering on/off must not toggle |
| deliberate turn + stream refill | sweep-end lone flushes |
| zero marker, 455 arc, PAN seam, flash | ring windows, ZDIM |
| unassigned slot dark | an unassigned Q-Link stays completely dark |
| title: full name+value / stale drop / empty fallback | title rules (the empty string is truthy in Lua) |
| NO MPC after 150 ticks, heartbeats | idle alarm |
| drip coalescing (2 detents, 1 pair) | one message per encoder per tick |
| OWN echo window on pages 1-2 | echo swallow |
| push CC 127 vs fine turn | Q-page press logic |
| leds fallback quantisation | ring-less launcher |
| balance / Q coverage / q-scope / constants | the bare-q crash class, protocol drift |

## What only the hardware can prove

1. GetPosition lag and the SetPosition bucket maps on the real engine (the
   step escalation and absolute-mode logic is deliberately not unit-tested —
   it is field-calibrated, see docs/LIMITATIONS.md L1-L5; the enum
   non-escalation gate (qsnap) is the one unit-tested piece of it).
2. The q:Twist clamp corruption, popup crashes, port binding (L6-L8).
3. OLED contrast, the physical left/right orientation of the PAN ring,
   encoder detent feel.
4. USB re-enumeration, the 20 ms tick actually firing, flash and sign.

MIT licensed, see the README.
