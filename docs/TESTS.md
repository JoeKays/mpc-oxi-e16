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
`mpc.tracks.normalTracks` (properties plus SetPan/SetSend/Get* setters;
`M.new{ ntracks = N }` builds only N slots, the rest stay nil exactly
like the real mixer's unused slots — the CURRENT TRACK channel count
walks the existing ones),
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
    -- follow = true moves the position with the twist, like the real device.
    -- The static default is deliberate: pollQ's post-twist verification sees
    -- "no movement" and escalates the step into absolute mode, so a test
    -- that twists and keeps ticking needs follow = true.
    if o.follow then
      o.pos = math.max(0, math.min(127, (o.pos or 0) + d))
    end
    return true
  end
  q.SetPosition = function(p)
    q.setps = q.setps or {}
    q.setps[#q.setps + 1] = p
    return true
  end
  q.SetValue = function(v)
    q.setvs = q.setvs or {}
    q.setvs[#q.setvs + 1] = v
    return true
  end
  -- enum mode (o.grid = number of values, o.texts = their value texts):
  -- the MPC snaps an enum's knob to whole values and one hardware detent
  -- (127/36 of the position range) turns exactly ONE value, however big
  -- the twist delta is (the 08:44 field log: Twist 3.53 -> one value, an
  -- escalated Twist 10.58 -> three values). The twist unit scales with
  -- the sequence length (V106: v units = v*1296/(127*S) values, o.seqBars
  -- in bars); the default 36 keeps the historical enum calibration exactly
  -- (36/127 = 1296/(127*36)). o.stuckAfter = K: only the first K twists
  -- apply, later ones are recorded but dropped -- the device loses a
  -- detent while its state is mid-update, and pollQ's +5-tick verification
  -- then sees "no movement".
  if o.grid then
    local n = o.grid
    local idx = math.floor((o.pos or 0) / 127 * (n - 1) + 0.5)
    local applied = 0
    q.GetPosition = function() return idx * 127 / (n - 1) end
    q.GetValueString = function() return o.texts[idx + 1] or o.text or "" end
    q.ValueString = nil          -- qval prefers the property: keep it off the dynamic func
    q.Twist = function(d)
      q.twists = q.twists or {}
      q.twists[#q.twists + 1] = d
      applied = applied + 1
      if o.stuckAfter == nil or applied <= o.stuckAfter then
        idx = math.max(0, math.min(n - 1,
            idx + math.floor(d * 1296 / (127 * (o.seqBars or 36)) + 0.5)))
      end
      return true
    end
    -- an enum whose SetValue is the LATTICE INDEX, 0-based (CURRENT
    -- TRACK: the 11:50/12:01 field logs -- the lattice is the WHOLE
    -- mixer channel list, tracks + 8 submixes + 4 returns + 16
    -- masters + the main out pair on top, so grid = tracks + 29, value
    -- N = mixer channel N+1) snaps the index straight to it, like the
    -- real device
    q.SetValue = function(v)
      q.setvs = q.setvs or {}
      q.setvs[#q.setvs + 1] = v
      idx = math.max(0, math.min(n - 1, math.floor(v + 0.5)))
      return true
    end
  end
  -- playhead mode (o.playhead): the position is TICKS on the 24-tick text
  -- grid -- the real device's [bar : beat : tick] text only ever shows
  -- 24-tick steps (96 per beat, 384 per bar). The twist unit is the
  -- 10:50/10:51 field law: ONE UNIT = 24 TICKS = 1/16 BAR AT ANY
  -- SEQUENCE LENGTH (at BARS 126 the 43.9012 coarse moved 1,056 =
  -- 44 units, at BARS 1489 the 661.78 moved 15,888 = 662 units, and
  -- the S-scaled V108 beat 3.0868 landed on 3 units = 72 ticks) --
  -- the S-scaled unit and the 163-bar cap of V104-V108 were analysis
  -- artifacts. The 0..127 read spans the SEQUENCE (position 127 =
  -- [S:4:72] at every length, 10:50: BARS 126 too), not the 128-bar
  -- timeline. GetPosition returns the scaled position over the whole
  -- sequence. o.ticks0 sets the start.
  if o.playhead then
    local S = o.seqBars or 126
    local unit = 24                -- ticks per twist unit (1/16 bar, flat)
    local hi = S * 384 - 24
    local ticks = o.ticks0 or 0
    q.GetPosition = function()
      return math.min(127, math.floor(ticks * 127 / hi))
    end
    q.GetValueString = function()
      local off = ticks % 384
      return string.format("%d : %d : %02d",
          math.floor(ticks / 384) + 1, math.floor(off / 96) + 1, off % 96)
    end
    q.ValueString = nil          -- qval prefers the property: keep it off
    q.Twist = function(d)
      q.twists = q.twists or {}
      q.twists[#q.twists + 1] = d
      ticks = ticks + d * unit
      ticks = math.max(0, math.min(hi,
          math.floor(ticks / 24 + 0.5) * 24))
      return true
    end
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

  -- cfg.ntracks: how many normalTracks slots EXIST (the rest stay nil,
  -- like the real mixer's unused slots -- V112: the CURRENT TRACK
  -- channel count walks exactly the existing ones, e.g. the user's 14
  -- tracks + 8 submixes + 4 returns + 16 masters = 42 channels)
  local tracks = {}
  local nt = cfg.ntracks or 16
  for i = 0, 15 do
    if i < nt then
      tracks[i] = cfg.tracks and cfg.tracks[i + 1]
        or M.track("Trk" .. string.char(65 + i), 0.5, 0x40E080)
    end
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
  local function chars(c0, ch)
    local b = {}
    for k = 0, 3 do b[#b + 1] = string.char(m.last(c0 + k, ch) or 32) end
    return table.concat(b)
  end
  -- the slot argument IS the channel: each slot's label/text CCs ride its
  -- own channel, and the globally last CC 0..8 belongs to whichever slot the
  -- entry sweep dripped last, not to the slot asked for
  function m.namestr(slot) return chars(0, slot) end     -- CC 0..3
  function m.textstr(slot) return chars(5, slot) end     -- CC 5..8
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
    setTitleAlign = function(a)          -- the V118 launcher API
      m.titleAlign = a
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
local function qscenario(qlinkspecs, ntracks)
  local phys = {}
  for slot, spec in pairs(qlinkspecs) do
    phys[M.QROT[slot + 1]] = M.qlink(spec)
  end
  local m = M.new{ qlinks = phys, ntracks = ntracks }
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
    [0] = { name = "OSC 1 Shape", text = "50%", pos = 0.5 },
    [1] = { name = "OSC 2 Shape", text = "50%", pos = 0.5 },
    [2] = { name = "OSC 3 Shape", text = "50%", pos = 0.5 },
    [4] = { name = "PLUGIN MACRO 1", text = "10%", pos = 0.1 },
    [5] = { name = "PLUGIN MACRO 2", text = "10%", pos = 0.1 },
    [6] = { name = "PLUGIN MACRO 3", text = "10%", pos = 0.1 },
    [7] = { name = "PLUGIN MACRO 4", text = "10%", pos = 0.1 },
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
  H.eq(m.textstr(0), "On  ", "the turn tick itself pushes the fresh 4-char text")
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
  H.eq(m.textstr(0), "On  ", "value text 'On'")
  m.ticks(2)                       -- the push's text push occupied the wire, the streams
                                    -- pend and flush LONE over the next two ticks
  H.eq(m.fullvalue(0), "On          ", "full value stream 'On' + padding")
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
  -- follow = true: the mock must move its position with the twist. The static
  -- default lets pollQ's post-twist verification see "no movement" and
  -- escalate the step 1 -> 3 -> 9 into absolute mode, where the third, left
  -- click's gate opening records no Twist (found by the first real CI run).
  local m = qscenario({
    [0] = { name = "EnvMode1", text = "LOOP", pos = 63.0, follow = true },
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

H.test("a wide enum with the grid taught never goes absolute: the ladder is bounded", function()
  -- the 08:44 field log: one click on Osc Range jumped 16' -> 2'. The MPC
  -- reports an enum's new position late (or drops the detent while its state
  -- is mid-update), pollQ's +5-tick verification saw "no movement" and
  -- tripled the step -- and on an enum one detent IS one whole value, so
  -- the next click turned THREE values at once. qsnap (the smallest ring
  -- travel a real value change ever moved) recognises the snapping
  -- parameter: while the knob rests, the ring-follow branch (every 5th
  -- tick) anchors qlastp at the resting position, so the first APPLIED
  -- move already measures the full item travel and teaches qsnap the
  -- 25.4 grid. From there a swallowed detent climbs the WIDE-ITEM LADDER
  -- (bounded at 3.6x, exactly one item boundary per retry) -- never the
  -- unbounded escalation, never the absolute mode. grid = 6 values,
  -- stuckAfter = 2: the first two twists apply (teaching the grid), the
  -- device then drops every later one
  local m = qscenario({
    [0] = { name = "Osc 3 Range", pos = 50.8, grid = 6,
            texts = { "LFO", "32'", "16'", "8'", "4'", "2'" }, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)            -- click 1: 16' -> 8' (anchors qlastp, d = 0)
  m.ticks(10)
  m.pair(0, 8192 + 8)            -- click 2: 8' -> 4' (teaches qsnap the 25.4 grid)
  m.ticks(10)
  H.eq(#q.twists, 2, "both healthy clicks twisted once")
  for k = 1, 2 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true, "twist " .. k .. " is one detent")
  end
  -- the device now drops every detent: the first retry is still one detent
  -- (its eval then climbs the ladder), the next retries ride the ladder
  -- 1x -> 3.0x -> 3.6x cap -- never the absolute mode
  for _ = 1, 3 do
    m.ticks(16)                  -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
  end
  H.eq(#q.twists, 5, "every click twisted, none went to the absolute mode")
  local one = 127 / 36
  H.eq(math.abs(q.twists[3] - one) < 0.01, true,
       "the first swallowed click still twists one detent")
  H.eq(math.abs(q.twists[4] - 3 * one) < 0.01, true,
       "the second retry climbs the ladder to 3.0x")
  H.eq(math.abs(q.twists[5] - 3.6 * one) < 0.01, true,
       "twist 5 stays at the 3.6x ladder cap")
  H.eq(q.setps, nil, "the absolute mode never engaged")
end)

H.test("a fine grid (CurT-style) never escalates: a dead window is readback lag", function()
  -- the 18:37 field log: Cur TRACK on the MPC main screen is 32 tracks on
  -- a 4-position lattice (positions 3, 7,  11, ...), one detent always
  -- crosses one bucket, and GetPosition trailed FOUR events behind -- the
  -- dead evals escalated (three tracks per click) and latched the
  -- absolute mode whose 1-position steps then needed four detents per
  -- track. Three consecutive observations on one lattice confirm the
  -- grid (qfine); from there a dead window is readback lag and the step
  -- stays at one detent, no matter how many detents the device appears
  -- to swallow
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 3 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks: the lattice confirms
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  H.eq(#q.twists, 3, "three healthy clicks twisted")
  for k = 1, 3 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true, "twist " .. k .. " is one detent")
  end
  -- the device now drops every detent: on a fine grid that is readback
  -- lag until proven otherwise -- no escalation ladder, no absolute mode
  for _ = 1, 3 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
  end
  H.eq(#q.twists, 6, "every click twisted")
  for k = 4, 6 do
    H.eq(math.abs(q.twists[k] - 127 / 36) < 0.01, true,
         "twist " .. k .. " is still one detent, not the escalated step")
  end
  H.eq(q.setps, nil, "the absolute mode never engaged")
end)

H.test("a fine grid the readback never confirms keeps the grid: a frozen read gets a SetPosition nudge", function()
  -- the 18:46 field log: the MPC refused every twist on Cur TRACK
  -- ("Ganzes Stuck") -- the position froze for ten-plus clicks while the
  -- fine-grid assumption ("a dead window is readback lag") kept the step
  -- at one detent. V93 recovered by dropping the grid and escalating --
  -- the 18:56 field log rejected that: transient freezes trip the four-
  -- window threshold constantly, the 3x twists jumped values, and the
  -- recovery path reached the absolute mode, whose SetValue does not
  -- even have position semantics on Cur TRACK (SetValue(32) jumped to
  -- Out 31/32 = track 32). Sets apply while twists are dropped (the
  -- 18:46 and 18:56:21 probes moved it instantly), so V94 keeps the
  -- grid forever and nudges ONE value via SetPosition instead:
  -- read-anchored, idempotent, and the absolute mode can never engage
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 3 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks: the lattice confirms
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- eleven dropped clicks: the step never leaves one detent (no
  -- escalation, no absolute mode), and the frozen read trips the nudge
  -- every fourth window -- read-anchored, so every nudge is identical
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 14, "every click twisted")
  for k = 4, 14 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is still one detent, the grid is never dropped")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (22 * 127 / 31 + 1)) < 0.15, true,
       "the nudge restores all four lost values plus one position up")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages on a fine grid")
end)

H.test("a narrow value without a confirmed grid freezes from the first measured value on", function()
  -- the 19:09 field log: Cur TRACK's whole descent NEVER confirmed the
  -- lattice -- the read stalls kept breaking the 3-observation run --
  -- and V94's protection hung solely on that confirm: the dead evals
  -- ran the raw machinery, the step escalated, and the absolute mode
  -- engaged on a parameter whose SetValue is the 1-based TRACK INDEX
  -- (SetValue(39) -> track 32 = "Out 31/32" within three clicks).
  -- V95 measures the value travel itself: the SECOND observed text
  -- change feeds qsnap (the first has no partner, the mock's instant
  -- text cancels the eval feed), and from there the narrow freeze
  -- holds the step at one detent, confirmed or not. Two healthy
  -- clicks teach qsnap = 528 ring units, the 3-observation confirm
  -- never fires (only two observations), and eleven dropped clicks
  -- must still twist one detent each with only SetPosition nudges
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks: the second observation
    m.pair(0, 8192 + 8)        -- feeds qsnap; the confirm needs a third
    m.ticks(10)
  end
  local one = 127 / 36
  local confirmed = false
  for _, s in ipairs(m.logs) do
    if s:find("confirmed", 1, true) then confirmed = true end
  end
  H.eq(confirmed, false, "the lattice never confirms with only two observations")
  -- eleven dropped clicks: the protection is the measured value travel,
  -- not the confirm -- one detent each, nudges instead of escalation
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 13, "every click twisted")
  for k = 1, 13 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is one detent, the freeze held without the confirm")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (21 * 127 / 31 + 1)) < 0.15, true,
       "the nudge restores all four lost values plus one position up")
  local escalated = false
  for _, s in ipairs(m.logs) do
    if s:find("step escalation", 1, true) then escalated = true end
  end
  H.eq(escalated, false, "an unconfirmed narrow value never escalates")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "an unconfirmed narrow value never takes the absolute mode")
end)

H.test("a dead write path escalates its nudges, then pauses with one hint instead of spamming", function()
  -- the 19:25 field log: Cur TRACK drops EVERY upward write -- Twist of
  -- any size and SetPosition alike -- while downward ones apply in-
  -- stantly. V94/V95 nudged the same read-anchored target every four
  -- frozen windows forever. V96 keeps the first two nudges idempotent
  -- (a transient freeze still heals with one value, 18:46), escalates
  -- the target one value per failure up to four (an undershooting
  -- compressed lattice still crosses, 19:18: qsnap 387 vs interior
  -- 516), and after SIX failed nudges pauses with a single hint --
  -- the native knob remains the only lever there. Any real move
  -- re-arms the ladder
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks teach qsnap = 528
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- 32 dropped clicks: eight nudge windows -- six escalating SetPositions,
  -- then the pause. The step never leaves one detent throughout
  for _ = 1, 32 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 34, "every click twisted")
  for k = 1, 34 do
    H.eq(math.abs(q.twists[k] - one) < 0.01, true,
         "twist " .. k .. " is one detent, the freeze held all the way")
  end
  H.eq(#q.setps, 6, "two idempotent nudges, then 2x, 3x, clamped, clamped -- then no more")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the first two nudges stay read-anchored and idempotent (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (21 * 127 / 31 + 1)) < 0.15, true,
       "nudge 1 restores all four lost values plus one position up")
  H.eq(math.abs(q.setps[3] - (25 * 127 / 31 + 1)) < 0.15, true,
       "nudge 3 doubles the four lost values")
  H.eq(math.abs(q.setps[4] - (29 * 127 / 31 + 1)) < 0.15, true,
       "nudge 4 triples the four lost values")
  H.eq(math.abs(q.setps[5] - 127) < 0.01, true,
       "nudge 5 clamps at the top of the range")
  H.eq(math.abs(q.setps[6] - q.setps[5]) < 0.01, true,
       "the ladder caps there")
  local hints = 0
  for _, s in ipairs(m.logs) do
    if s:find("nudging paused", 1, true) then hints = hints + 1 end
  end
  H.eq(hints, 1, "the pause hint logs exactly once, not per window")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "a dead write path never takes the absolute mode")
end)

H.test("a multi-detent stuck window scales its nudge with the lost detents", function()
  -- the 19:36 field log: fast turning coalesces into multi-detent
  -- windows (d=16..32) while the Cur TRACK read stays frozen, and a
  -- one-value nudge crawls -- one value per four windows at best, too
  -- slow to climb in practice. V100 scales the nudge with ALL the
  -- detents the frozen run lost: eight lost detents set eight values
  -- plus the one-position overshoot, so a turn reaches one value per
  -- click at any pace
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy clicks teach qsnap = 528
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- four dropped multi-detent clicks: the fourth window trips the
  -- threshold and the eight lost detents scale the set eightfold
  for _ = 1, 4 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 16)       -- two detents in one window
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 6, "every click twisted, the healthy ones included")
  for k = 3, 6 do
    H.eq(math.abs(q.twists[k] - 2 * 127 / 36) < 0.01, true,
         "twist " .. k .. " is still the raw two-detent step")
  end
  H.eq(#q.setps, 1, "one scaled nudge after four frozen windows")
  H.eq(math.abs(q.setps[1] - (25 * 127 / 31 + 1)) < 0.15, true,
       "the nudge carries all eight lost values past the frozen read (got "
         .. tostring(q.setps[1]) .. ", expected around " .. tostring(25 * 127 / 31 + 1) .. ")")
  local escalated = false
  for _, s in ipairs(m.logs) do
    if s:find("step escalation", 1, true) then escalated = true end
  end
  H.eq(escalated, false, "a scaled nudge never escalates the twist step")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages")
end)

H.test("a frozen fine grid nudges DOWN one value -- never two", function()
  -- the 19:40:33 field log: a down click on Cur TRACK from track 3
  -- (pos 7) landed, but the lagging read still said 7 -- the frozen
  -- counter fired its nudge, and the V97 down target x - gr - 129
  -- wrote 3.00, which floors into "Nouvel reg", TWO values down: a
  -- single down click jumped straight to track 1. The reads sit one
  -- position UNDER their cell start, so UP must overshoot the next
  -- read but DOWN must stop one position SHORT of the previous one:
  -- x - gr + 129 stays inside the target cell from any read, and it
  -- stays a harmless no-op when the twist had already landed behind
  -- the lagging read
  local texts = {}
  for j = 1, 32 do texts[j] = string.format("Trk %02d", j) end
  local m = qscenario({
    [0] = { name = "Cur TRACK", pos = 61.4516, grid = 32,
            texts = texts, stuckAfter = 2 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 2 do              -- two healthy DOWN clicks teach qsnap = 528
    m.pair(0, 8192 - 8)
    m.ticks(10)
  end
  local one = 127 / 36
  -- eleven dropped down clicks: one detent each, the nudge fires every
  -- fourth window -- read-anchored, so both nudges are identical
  for _ = 1, 11 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 - 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 13, "every click twisted")
  for k = 1, 13 do
    H.eq(math.abs(q.twists[k] + one) < 0.01, true,
         "twist " .. k .. " is one detent down, the freeze held")
  end
  H.eq(#q.setps, 2, "one nudge after four frozen windows, another after eight")
  H.eq(math.abs(q.setps[1] - q.setps[2]) < 0.01, true,
       "the down nudge is idempotent while the read stays frozen (got "
         .. tostring(q.setps[1]) .. " vs " .. tostring(q.setps[2]) .. ")")
  H.eq(math.abs(q.setps[1] - (9 * 127 / 31 + 1)) < 0.15, true,
       "the down nudge carries all four lost values, never past the target cell")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages on a fine grid")
end)

H.test("the CURRENT TRACK selector walks the whole mixer channel list", function()
  -- V113: the lattice is the mixer's WHOLE channel list -- the
  -- sequence's tracks (here 14; the empty normalTracks slots do not
  -- count, only the NAMED ones do), then 8 submixes, 4 returns, 16
  -- masters and ONE main out pair on top = 43 channels; value N =
  -- mixer channel N+1, read = v * 127 / cmax with cmax = tracks + 28
  -- (the old "4 positions per value, clamp at 32" was this top cell
  -- of the V94 project's 4-track list). ONE detent = ONE channel, the
  -- title names the channel (a track is "n name" with its REAL name,
  -- V115; submix/return/master the class label), the encoder slot
  -- carries the compact TOKEN ("T10", "Sub1", "Ret2", "Out1", "O10",
  -- "Main"), ONE SetValue lands after the settle, cell 0 = channel 1 =
  -- track 1 goes through SetPosition. Open loop: no escalation, no
  -- absolute mode, no nudge
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = {} },
  }, 14)
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- one detent up: cell 9 = channel 10 = a track, ONE SetValue -- the
  -- FIRST turn also anchors the shadow (the anchor log and the step
  -- ride the same detent: the anchor derives the count from the NAMED
  -- tracks, 14 + 29 = 43, read 24 -> cell 8, exactly the expected
  -- 12:01 field numbers)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(seen("43 mixer channels, cell 8 from read 24"), true,
      "the anchor counts the named tracks and lands cell 8")
  H.eq(#(q.twists or {}), 0, "no twist is forwarded for the selector")
  H.eq(#(q.setvs or {}), 1, "one detent = one channel = one SetValue")
  H.eq(q.setvs[1], 9, "cell 9 is the 0-based lattice index (mixer channel 10)")
  H.eq(#(q.setps or {}), 0, "no SetPosition while the cell is 1 and up")
  H.eq(seen("cell 9 [10 TrkJ]"), true, "V115: the title reads \"n name\" -- channel number and the track's REAL name")
  H.eq(m.textstr(0), "T10 ", "the encoder slot carries the compact track token")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "10 TrkJ", "the full value keeps the whole \"n name\"")
  -- five channels up: cell 14 = the FIRST SUBMIX (the 11:50 field law:
  -- SetValue(14) = "Submix 1" at 14 tracks)
  m.ticks(16)
  m.pair(0, 8192 + 8 * 5)
  m.ticks(12)
  H.eq(#q.setvs, 2, "one SetValue per settle, however fast the turn")
  H.eq(q.setvs[2], 14, "five detents = five channels: cell 14")
  H.eq(seen("cell 14 [Submix 1]"), true, "channel 15 is Submix 1, not \"Trk 15\"")
  -- V115: the 4-char slot carries the compact TOKEN ("Sub1"), never
  -- valtext's number squeeze ("Submix 1" -> "1"). The token is a
  -- compact form, not a prefix of the label -- the E16 (V115) waives
  -- its prefix-agreement guard for selector slots (empty full name),
  -- so the title keeps the whole class label
  H.eq(m.textstr(0), "Sub1", "the slot text is the class token, not the squeezed number")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Submix 1", "the full value keeps the whole class label")
  -- nine more: cell 23 = Return 2
  m.ticks(16)
  m.pair(0, 8192 + 8 * 9)
  m.ticks(12)
  H.eq(q.setvs[3], 23, "cell 23")
  H.eq(seen("cell 23 [Return 2]"), true, "channel 24 is Return 2")
  H.eq(m.textstr(0), "Ret2", "the return token")
  -- three more: cell 26 = Master 1/2, the first master pair
  m.ticks(16)
  m.pair(0, 8192 + 8 * 3)
  m.ticks(12)
  H.eq(q.setvs[4], 26, "cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true, "channel 27 is the first master pair")
  H.eq(m.textstr(0), "Out1", "the master token is \"Out\" + the pair number")
  -- nine more: cell 35 = Master 10, the first pair whose token no
  -- longer fits 4 characters ("Out10" is 5): "O10"
  m.ticks(16)
  m.pair(0, 8192 + 8 * 9)
  m.ticks(12)
  H.eq(q.setvs[5], 35, "cell 35")
  H.eq(seen("cell 35 [Master 19/20]"), true, "channel 36 is Master 19/20")
  H.eq(m.textstr(0), "O10 ", "master 10 compacts to \"O10\"")
  -- a big burst clamps at the top: cell 42 = the MAIN out pair
  m.ticks(16)
  m.pair(0, 8192 + 8 * 30)
  m.ticks(12)
  H.eq(q.setvs[6], 42, "a 30-detent burst clamps at the top cell")
  H.eq(seen("cell 42 [Out 31/32]"), true, "the top cell is the main out pair")
  H.eq(m.textstr(0), "Main", "the main out pair's token")
  H.eq(seen("settled -> SetValue 42"), true, "the top lands through SetValue")
  -- a big down burst walks to the floor and lands cell 0 = channel 1 =
  -- track 1 through SetPosition: SetValue(0) is unprobed
  m.ticks(16)
  m.pair(0, 8192 - 8 * 45)
  m.ticks(12)
  H.eq(#q.setvs, 6, "cell 0 does not send a SetValue")
  H.eq(#q.setps, 1, "the bottom cell lands via SetPosition")
  H.eq(q.setps[1], 0, "SetPosition 0 for cell 0 = mixer channel 1")
  H.eq(seen("cell 0 [1 TrkA]"), true, "the floor is channel 1 with its real name, never \"Trk 0\" or \"Trk -1\"")
  -- a dead detent at the wall writes nothing
  m.ticks(16)
  m.pair(0, 8192 - 8)
  m.ticks(12)
  H.eq(#q.setvs, 6, "a stray detent at the wall moves nothing")
  H.eq(#q.setps, 1, "no second SetPosition at the wall")
  -- one up detent steps straight off the floor: the shadow is the
  -- base, never the lagging read
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs, 7, "one up detent at the floor steps the cell, no banking")
  H.eq(q.setvs[7], 1, "the shadow is the base, not the lagging read")
  H.eq(seen("cell 1 [2 TrkB]"), true, "channel 2 is \"2 TrkB\"")
  -- the two-detent carry is gone, and the escalation never engages
  H.eq(seen("half step"), false, "no carry: the V111 half steps are gone")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the selector never runs the escalation machinery")
end)

H.test("the selector recalibrates its channel count from the MPC's own texts", function()
  -- the 12:01 field log: the empty normalTracks slots EXIST as objects
  -- (the mock keeps all 16 NAMED), so the name-counted prior says 45
  -- channels while the device lattice really has the 14-track
  -- mixer's 43. The MPC's own settled text names the class and its
  -- number; with the quiet read it pins the track count exactly
  -- (tracks = (28r - 127d) / (127 - r)), the shadow re-anchors and
  -- every later label is right again
  local texts = {}
  for j = 1, 14 do texts[j] = "Track" .. j end
  for j = 1, 8 do texts[14 + j] = string.format("Submix %d", j) end
  for j = 1, 4 do texts[22 + j] = string.format("Return %d", j) end
  for j = 1, 16 do texts[26 + j] = string.format("USBOut%d/%d", j * 2 - 1, j * 2) end
  texts[43] = "Out 31/32 <none>"
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = texts },
  })
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- walk to the first submix cell per the WRONG prior: the title
  -- claims "Submix 1" while the device really sits on channel 17 =
  -- Submix 3 (exactly the user's 12:01 report: tracks right, classes
  -- off). The FIRST turn also anchors the shadow: 16 named slots +
  -- 29 = a WRONG 45-channel prior (the anchor log rides the same
  -- detent)
  m.pair(0, 8192 + 8 * 8)
  m.ticks(12)
  H.eq(seen("45 mixer channels, cell 8 from read 24"), true,
      "16 named slots anchor a 45-channel prior")
  H.eq(#(q.setvs or {}), 1, "the burst settles")
  H.eq(q.setvs[1], 16, "the burst lands cell 16")
  H.eq(seen("cell 16 [Submix 1]"), true, "the wrong prior calls channel 17 \"Submix 1\"")
  -- 5 s of quiet: the settled text "Submix 3" at read 48 pins 14
  -- tracks = 43 channels, and the shadow re-anchors onto the same cell.
  -- The E16 keeps its heartbeat up through the rest: the link timeout
  -- is 150 ticks without a message from the device, and a heartbeat-free
  -- m.ticks(210) would mark the link gone mid-rest, so pollQ would never
  -- reach the quiet re-anchor (found by the first real CI run)
  m.ticks(105)
  m.connect()
  m.ticks(105)
  H.eq(seen("recalibrated 43 mixer channels (Submix 3 at read 48)"), true,
      "the MPC's own class text recalibrates the channel count")
  -- the next detent labels with the CORRECTED model: channel 18 =
  -- Submix 4 (the stale prior would have said "Submix 2")
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs, 2, "the shadow steps on the corrected lattice")
  H.eq(q.setvs[2], 17, "the corrected model keeps the cells aligned")
  H.eq(seen("cell 17 [Submix 4]"), true, "channel 18 is Submix 4 after the recalibration")
end)

H.test("the MPC's own master text never poisons the selector's display", function()
  -- V114, the 12:11 field log: the MPC's own value texts for the
  -- master pairs are "Out 1/2"/"USBOut21/22" -- correct for the MPC,
  -- but NOT the class label ("Master 1/2"). Two poison paths existed:
  -- the sweep's text adoption (one second after every detent the
  -- display flipped onto the MPC's text) and the quiet re-anchor's
  -- name cache (the MPC's text became the cell's display name at the
  -- next detent; V115 removed that cache entirely -- a track's real
  -- name is read from the mixer's track list itself). A selector slot
  -- shows its OWN label everywhere: the adoption is inert, and the
  -- MPC's text feeds only the recalibration
  local texts = {}
  texts[27] = "Out 1/2"                 -- cell 26 = master pair 1: the MPC's own text
  local m = qscenario({
    [0] = { name = "CURRENT TRACK", pos = 8 * 127 / 42, grid = 43, texts = texts },
  }, 14)
  local q = m.qlinks[M.QROT[1]]
  local function seen(pat)
    for _, s in ipairs(m.logs) do if s:find(pat, 1, true) then return true end end
    return false
  end
  -- walk straight to cell 26 = the first master pair
  m.pair(0, 8192 + 8 * 18)
  m.ticks(12)
  H.eq(q.setvs[#q.setvs], 26, "the burst lands cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true, "the class label names the master pair")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Master 1/2", "the full value carries the class label")
  -- 5 s of quiet: the settled MPC text is "Out 1/2" -- the adoption
  -- must not flip the display onto it, and the quiet re-anchor must
  -- not pick it up either (its class parses as nothing, so
  -- it calibrates nothing either). The E16 heartbeats through the
  -- rest like on the device -- 150 link-timeout ticks would otherwise
  -- mark the link gone and the later detents would be ignored
  m.ticks(105)
  m.connect()
  m.ticks(105)
  H.eq(seen("recalibrated"), false, "the MPC's master text calibrates nothing")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "Master 1/2",
      "the display keeps the class label through the quiet re-anchor")
  -- leave the cell and come back: a poisoned adoption would show the
  -- MPC's text ("Out 1/2") as the cell's name at the next detent
  m.pair(0, 8192 - 8)
  m.ticks(12)
  -- the 14-track lattice: returns sit on cells 22..25, so one down from
  -- the first master pair is Return 4 (the old expectation said
  -- "Return 2", the 16-track prior's numbering -- found by the first
  -- real CI run)
  H.eq(seen("cell 25 [Return 4]"), true, "one down: the return class")
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(q.setvs[#q.setvs], 26, "back on cell 26")
  H.eq(seen("cell 26 [Master 1/2]"), true,
      "the class label survived the quiet stay on the master cell")
end)

H.test("the playhead never takes the fine-grid nudge", function()
  -- the 09:32 field log: the PLAYHEAD read creeps one position behind
  -- its own clock while every write lands, and the creep confirmed a
  -- bogus "fine grid" of 129 ring units off slow turning -- the first
  -- fast coalesced burst then stalled the read long enough for the
  -- accumulated nudge to throw the playhead bars past the knob while
  -- its twists were delivering fine. A PLAYHEAD slot never counts a
  -- frozen window at all, and a text change re-arms the run everywhere
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 15, grid = 128,
            texts = texts, stuckAfter = 3, seqBars = 126 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- six dropped clicks: the read stays frozen (the mid-burst stall),
  -- far past the old four-window threshold -- and still no nudge ever
  for _ = 1, 6 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 9, "every click twisted, the healthy ones included")
  H.eq(#(q.setps or {}), 0, "no SetPosition nudge on the playhead, ever")
  local lagged = false
  for _, s in ipairs(m.logs) do
    if s:find("lags its own clock", 1, true) then lagged = true end
  end
  H.eq(lagged, true, "the lag hint logs once instead of nudging")
  local engaged = false
  for _, s in ipairs(m.logs) do
    if s:find("switching to absolute SetValue mode", 1, true) then engaged = true end
  end
  H.eq(engaged, false, "the absolute mode never engages")
end)

H.test("the playhead twist stays raw at the sequence floor", function()
  -- the 09:47 field log: the read-clamped target (pos + step, clamped
  -- to [0, mx]) shrank the down twist near the floor (-3.53 -> -3.0 ->
  -- -2.0 -> -1.0 -> 0.0) because the playhead's read counts BARS while
  -- the twist scale is 3.53 units per bar -- the scrub decelerated and
  -- died mid-bar while the knob kept turning. The raw twist goes
  -- through instead and the MPC's own handler clamps at the ends (the
  -- step is ceil(S*16/nst) integer units per detent since V109)
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 12, grid = 128, texts = texts,
            seqBars = 126 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 3 do              -- three healthy up clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- eight down clicks: the read walks to value 0 and grinds there --
  -- every twist is still the full raw one-detent step, the MPC clamps
  for _ = 1, 8 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 - 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 11, "every click twisted, the floor ones included")
  for k, tw in ipairs(q.twists) do
    H.eq(math.abs(math.abs(tw) - 56) < 0.01, true,
         "twist " .. k .. " stays the raw one-detent step at the floor")
  end
end)

H.test("BARS at a long sequence climbs past Bar 127 (V118)", function()
  -- the 13:47 field log: at Bar 1489 the BARS engage capped its scale
  -- at 127 -- the very FIRST detent clamped its target from 1488 down
  -- to 127 and the knob stayed caged there, every upward detent a
  -- silent noop. The bar scale runs to the SEQUENCE length: an anchor
  -- beyond 128 lifts the cap to the MPC's 999-bar ceiling (floored by
  -- the anchor so a longer project can never re-cage it)
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 300" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the first upward detent sets the bar")
  H.eq(q.setvs[1], 301, "target Bar 301 -- NOT the old 127 cage")
  -- the static mock text makes the settle recalibrate the off-by-one
  -- (the real MPC text follows the set), so the second detent's exact
  -- value wobbles -- but it must stay past the cage either way
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs >= 2, true, "the second detent sets again")
  H.eq(q.setvs[2] > 127, true, "the target keeps climbing, still past 127")
end)

H.test("BARS grows past a short anchor too (V118 day-2)", function()
  -- the 08:51 field log, day two: at a SHORT Bar 126 anchor the 127 cap
  -- let the knob climb to Bar 127 and noop'd right there -- one bar
  -- short of growing the sequence. The cap must never depend on the
  -- anchor: the anchor itself is the boundary, the MPC's own clamp is
  -- the ceiling, the in-flight credit is the leash
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the first upward detent sets the bar")
  H.eq(q.setvs[1], 127, "the target climbs past the short anchor to Bar 127")
  -- the second detent must set AGAIN -- the capped code clamped its
  -- target back to 127 and went noop, the knob was caged one bar short
  m.ticks(16)
  m.pair(0, 8192 + 8)
  m.ticks(12)
  H.eq(#q.setvs >= 2, true, "past Bar 127 the knob still sets -- no cage")
  H.eq(q.setvs[2] > 125, true, "the second target keeps climbing")
end)

H.test("BARS fast windows go coarse, one revolution spans the length (V118 day-3)", function()
  -- the 08:54 field log: winding a long sequence ONE bar per detent is
  -- useless ("runter nur super langsam"). A single slow detent stays
  -- ONE bar (fine -- see the day-2 test), but a two-detent-or-faster
  -- window goes COARSE: ceil(L/36) bars per detent, so one revolution
  -- spans the whole current length, shrinking as L shrinks
  local m = qscenario({
    [0] = { name = "BARS", pos = 127, text = "Bar: 300" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 16)     -- two detents inside one account window
  m.ticks(12)
  H.eq(#(q.setvs or {}) >= 1, true, "the fast window sets")
  H.eq(q.setvs[1], 318, "ceil(300/36) = 9 bars per detent, two detents = +18")
end)

H.test("the BARS ring shows the absolute share of 12600 (V118 day-3)", function()
  -- the user, 09:51: "einfach immer den absolutprozentwert anzeigen" --
  -- at Bar 126/127 the ring must sit at ~1% of the 12600 maximum, not
  -- at the ~98% the old (b-1)/127 share flashed right after the bank
  -- sweep, and not at GetPosition (its scale is the MPC's own, the ring
  -- jumped around during a turn)
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(5)
  H.eq(#(q.setvs or {}) >= 1, true, "the detent set the bar")
  H.eq(m.value(0), math.floor(127 / 12600 * 16383 + 0.5),
      "the ring share is Bar 127 of 12600 -- about one percent")
end)

H.test("the BARS ring sweeps in at its absolute share, not 100% (V118 day-3)", function()
  -- the user, 09:00 field log: after the bank sweep the ring still showed
  -- 100% at the very start -- the SWEEP path (readQ's full pass, a
  -- "Bar: n" text positioning the ring at page entry) still used the
  -- old (tb-1)/127 share: Bar 126 -> 125/127 ~= 98%. The sweep must
  -- show the same absolute share as the detent and the settle
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  m.ticks(5)                -- no detent at all: this is pure page entry
  H.eq(m.value(0), math.floor(126 / 12600 * 16383 + 0.5),
      "the sweep ring is Bar 126 of 12600 -- about one percent, not 98%")
end)

H.test("the BARS title never flashes the Bar: prefix, turn and settle agree (V118 day-3)", function()
  -- the user: "beim drehen blinkt im titel immer mal wieder bar: 126 auf
  -- statt einfach nur 126" -- the full value stream (the title's source)
  -- carried the whole display text "Bar: 126" while the 4-char text
  -- showed "126", so the title flipped between the two on every detent
  -- and settled on the bare number. The stream now strips the prefix:
  -- one text during the turn AND after it
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  local q = m.qlinks[M.QROT[1]]
  m.pair(0, 8192 + 8)
  m.ticks(5)
  H.eq(#(q.setvs or {}) >= 1, true, "the detent set the bar")
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "127",
      "the full value stream carries the bare number, not \"Bar: 127\"")
  -- and the settled read-back shows the same bare number too
  m.ticks(20)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "126",
      "the settle streams the bare number as well -- no prefix flicker")
end)

H.test("a detent's full value streams immediately, the title never lags (V118 day-3)", function()
  -- the user: "geht es irgendwie dass wir generell den titel text nicht dem
  -- encoder text hinterherhinken haben?" -- the full value stream (the
  -- E16 title's source) was rate-limited to one send per 200 ms while
  -- the 4-char text rode every detent: mid-turn the title kept the OLD
  -- value until the limit opened. OUR OWN display texts bypass the rate
  -- limit now; the stream still rides a LONE drip-free tick, it just
  -- no longer waits. The second detent here sits INSIDE the first's
  -- old 200 ms window -- under the old code the stream stayed at "127"
  local m = qscenario({
    [0] = { name = "BARS", pos = 0, text = "Bar: 126" },
  })
  m.pair(0, 8192 + 8)
  m.ticks(2)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "127",
      "the first detent's stream flushed without waiting for the rate limit")
  m.ticks(4)                 -- six ticks on: still inside the old 200 ms window
  m.pair(0, 8192 + 8)
  m.ticks(2)
  H.eq(m.fullvalue(0):gsub("%s+$", ""), "128",
      "the second detent's stream flushed too -- the title tracks the knob")
end)

H.test("one revolution spans the whole playhead read at any sequence length", function()
  -- the 10:50/10:51 field logs: ONE UNIT = 24 TICKS = 1/16 BAR AT ANY
  -- SEQUENCE LENGTH (the S-scaled unit and the 163-bar cap of V104-V108
  -- were analysis artifacts: at BARS 126 the 43.9012 coarse moved 1,056
  -- ticks = 44 units, at BARS 1489 the 661.78 moved 15,888 = 662), and
  -- the READ spans the SEQUENCE (position 127 = [S:4:72] at BARS 126
  -- too), not the 128-bar timeline. So the step counts sequence bars:
  -- ceil(S*16/nst) INTEGER units per detent -- the device rounds to
  -- whole units, an integer step never gets rounded -- and one
  -- revolution = the whole sequence at EVERY length, the 36th detent
  -- clamps at the end (BARS 36 = 16 units = one bar per detent, the
  -- original V104 feel)
  local m = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 126,
            ticks0 = 0 },
  })
  local q = m.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m.ticks(16)                -- past the account reset so each pair is one click
    m.pair(0, 8192 + 8)
    m.ticks(10)                -- the window eval runs here
  end
  H.eq(#q.twists, 36, "every detent twisted")
  H.eq(math.abs(math.abs(q.twists[1]) - 56) < 0.01, true,
       "BARS 126: ceil(126*16/36) = 56 integer units per detent")
  H.eq(q.GetPosition(), 127,
       "one revolution crossed the whole 126-bar sequence, the last detent clamps")
  -- the same knob on a 36-bar sequence: one bar per detent, the V104 feel
  local m2 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 36,
            ticks0 = 0 },
  })
  m2.env.mpc.sequencer.GetEndOrLoop = function() return 36 * 3840 end
  local q2 = m2.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m2.ticks(16)               -- past the account reset so each pair is one click
    m2.pair(0, 8192 + 8)
    m2.ticks(10)               -- the window eval runs here
  end
  H.eq(math.abs(math.abs(q2.twists[1]) - 16) < 0.01, true,
       "a 36-bar sequence steps exactly 16 units = one bar per detent")
  H.eq(q2.GetPosition(), 127,
       "and one revolution still spans the whole sequence")
  -- and on the 1489-bar sequence of the 10:51 log: the read spans the
  -- WHOLE sequence, ceil(1489*16/36) = 662 units, one revolution covers
  local m3 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 1489,
            ticks0 = 0 },
  })
  m3.env.mpc.sequencer.GetEndOrLoop = function() return 1489 * 3840 end
  local q3 = m3.qlinks[M.QROT[1]]
  for _ = 1, 36 do
    m3.ticks(16)               -- past the account reset so each pair is one click
    m3.pair(0, 8192 + 8)
    m3.ticks(10)               -- the window eval runs here
  end
  H.eq(math.abs(math.abs(q3.twists[1]) - 662) < 0.01, true,
       "a 1489-bar sequence steps ceil(1489*16/36) = 662 integer units per detent")
  H.eq(q3.GetPosition(), 127,
       "one revolution spans the whole 1489-bar sequence")
end)

H.test("the playhead ring shows its true bar from the first poll", function()
  -- 09:54: with the scale undetected (mx = 1) qposition mapped the
  -- playhead's second bar (p = 1) onto the ring's far end (FULL) -- the
  -- ring flashed 100% until the detector saw p = 2. The bank-change
  -- sweep sets the playhead's scale (its read IS 0..127) before any
  -- poll can mis-map it
  local texts = {}
  for j = 1, 128 do texts[j] = string.format("Bar %d", j) end
  local m = qscenario({
    [0] = { name = "PLAYHEAD", pos = 1, grid = 128, texts = texts },
  })
  m.ticks(30)                 -- idle polls: two agreeing reads push the ring
  local flashed, truetx = false, false
  for _, c in ipairs(m.out) do
    if c.ch == 0 and c.num == 10 then
      if c.val == 127 then flashed = true end
      if c.val == 1 then truetx = true end
    end
  end
  H.eq(flashed, false, "the ring never renders bar 2 as 100%")
  H.eq(truetx, true, "the ring shows bar 2 at its true position (hi byte 1)")
end)

H.test("playhead fine detents stop on whole beats", function()
  -- the 10:04 field request: the fixed step/8 walked the playhead in
  -- 48-tick half-beat steps, so a scrub that landed mid-beat (the device
  -- text only ever shows 24-tick steps) could never reach a beat
  -- boundary again. One fine detent moves exactly ONE BEAT in the turn
  -- direction, and a start mid-beat first snaps to the boundary -- the
  -- tick offset from the settled value text, the twist from the FLAT
  -- 24-tick unit (the 10:50 log: the S-scaled V108 beat 3.0868 landed
  -- on 3 device units = 72 ticks and the fine detents stuck on x:y:24;
  -- the 10:51 log confirmed 4 units = one exact beat at BARS 1489):
  -- dtk/24 is always an INTEGER 1..4 at any length, the device never
  -- rounds the snap again. Three full detents teach the lattice first,
  -- exactly like the nudge test: their read travels feed qsnap
  -- (narrow), which keeps the dead fine windows on the narrow branch --
  -- without it two dead windows would escalate the generic ladder into
  -- the absolute mode
  local m = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 126,
            ticks0 = 2 * 384 + 96 + 24 },
  })
  local q = m.qlinks[M.QROT[1]]
  H.eq(q.GetValueString(), "3 : 2 : 24", "the scenario starts mid-beat")
  for _ = 1, 3 do              -- three healthy clicks teach the lattice
    m.pair(0, 8192 + 8)
    m.ticks(10)
  end
  -- a full detent spans S/36 bars: here it lands mid-beat on :24
  H.eq(q.GetValueString(), "13 : 4 : 24", "eleven and a half bars up, mid-beat on the grid")
  m.pair(0, 8192 + 8)          -- a full detent lands mid-beat again
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 24", "the full detent keeps the whole-sequence step")
  H.eq(math.abs(math.abs(q.twists[4]) - 56) < 0.01, true,
       "the full detent twists ceil(126*16/36) = 56 units")
  m.pair(0, 8192 - 1)          -- mid-beat: snap onto the beat
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 00", "a mid-beat start snaps down onto the beat")
  H.eq(math.abs(q.twists[5] + 1) < 0.01, true,
       "the 24-tick snap is exactly 1 integer unit")
  m.pair(0, 8192 - 1)          -- on the beat: one full beat down
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 1 : 00", "on a beat, one fine detent crosses exactly one beat")
  H.eq(math.abs(q.twists[6] + 4) < 0.01, true,
       "a whole beat = exactly 4 integer units")
  m.pair(0, 8192 + 1)          -- and back up onto the next beat
  m.ticks(10)
  H.eq(q.GetValueString(), "17 : 2 : 00", "up snaps symmetrically")
  H.eq(math.abs(q.twists[7] - 4) < 0.01, true,
       "the up twist covers the same whole beat")
  m.pair(0, 8192 + 8)          -- a full detent again: this one lands ON a beat
  m.ticks(10)
  H.eq(q.GetValueString(), "20 : 4 : 00", "the full detent lands on a beat by grid luck")
  H.eq(math.abs(math.abs(q.twists[8]) - 56) < 0.01, true,
       "still the whole-sequence step")
  m.pair(0, 8192 - 1)          -- on the beat: one full beat down
  m.ticks(10)
  H.eq(q.GetValueString(), "20 : 3 : 00", "and one beat per fine detent, never a half")
  H.eq(math.abs(q.twists[9] + 4) < 0.01, true,
       "still a whole beat, never a half")
  H.eq(#(q.setps or {}), 0, "and no SetPosition ever fired on the playhead")
  -- the same snap on the 1489-bar sequence of the 10:51 log: the read
  -- spans the WHOLE sequence, the unit is still 24 ticks, and the snap
  -- detents exercise the 3- and 2-unit variants
  local m2 = qscenario({
    [0] = { name = "PLAYHEAD", playhead = true, seqBars = 1489,
            ticks0 = 100 * 384 + 96 + 24 },
  })
  m2.env.mpc.sequencer.GetEndOrLoop = function() return 1489 * 3840 end
  local q2 = m2.qlinks[M.QROT[1]]
  H.eq(q2.GetValueString(), "101 : 2 : 24", "the long scenario starts mid-beat too")
  for _ = 1, 3 do              -- teaching again: ~41 bars per detent
    m2.pair(0, 8192 + 8)
    m2.ticks(10)
  end
  H.eq(q2.GetValueString(), "225 : 2 : 72", "three detents scrubbed ~124 bars, landing mid-beat")
  m2.pair(0, 8192 - 1)          -- mid-beat on :72: a 3-unit snap down
  m2.ticks(10)
  H.eq(q2.GetValueString(), "225 : 2 : 00", "a 72-tick offset snaps down with 3 units")
  H.eq(math.abs(q2.twists[4] + 3) < 0.01, true,
       "the snap is exactly 3 integer units on the long read")
  m2.pair(0, 8192 - 1)
  m2.ticks(10)
  H.eq(q2.GetValueString(), "225 : 1 : 00", "and again: one beat per fine detent, never mid-bar")
  H.eq(math.abs(q2.twists[5] + 4) < 0.01, true,
       "still exactly 4 units")
  m2.pair(0, 8192 + 8)          -- a full detent lands mid-beat again
  m2.ticks(10)
  H.eq(q2.GetValueString(), "266 : 2 : 48", "the full detent lands mid-beat on the long read too")
  H.eq(math.abs(math.abs(q2.twists[6]) - 662) < 0.01, true,
       "the full detent keeps the whole-sequence step: ceil(1489*16/36)")
  m2.pair(0, 8192 - 1)          -- mid-beat on :48: a 2-unit snap down
  m2.ticks(10)
  H.eq(q2.GetValueString(), "266 : 2 : 00", "a 48-tick offset snaps down with 2 units")
  H.eq(math.abs(q2.twists[7] + 2) < 0.01, true,
       "the 48-tick snap is exactly 2 integer units")
  H.eq(#(q2.setps or {}), 0, "no SetPosition on the long read either")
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
  -- the page-1 zero marker sits at LEDs 1 and 16 (the bottom seam), NOT at 8
  -- (that is the PAN centre) -- the first draft checked 8 and failed
  H.triple(m.led(1, 1), { 0, 12, 2 }, "back to the zero marker when the flash ends")
  H.triple(m.led(1, 16), { 0, 12, 2 }, "the marker on the other side of the seam")
  H.triple(m.led(1, 8), { 0, 0, 0 }, "and LED 8 dark again: only the marker is lit")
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

H.test("Q page: a fast spin is sent in chunks of at most 63", function()
  local m = fresh()
  m.page(4)
  m.turn(1, 30, 4)             -- one event of 30 detents = 106 whole units, over the clamp
  m.ticks(1)                   -- the first chunk goes out, the rest waits for its tick
  H.eq(m.value(0), 8192 + 63, "chunk 1: the delta is capped at +63")
  m.ticks(1)
  H.eq(m.value(0), 8192 + 43, "chunk 2: the remainder follows on the next tick")
  m.ticks(1)
  H.eq(m.value(0), 8192 + 43, "no third send: the wire stays quiet once the turn is through")
  m.turn(1, -30, 4)           -- and the same against the clock
  m.ticks(1)
  H.eq(m.value(0), 8192 - 63, "ccw chunk 1: capped at -63")
  m.ticks(1)
  H.eq(m.value(0), 8192 - 43, "ccw chunk 2: the negative remainder keeps its sign")
end)

H.test("Q page: one full rotation of 36 detents sweeps exactly 128 units", function()
  local m = fresh()
  m.page(4)
  local total = 0
  for _ = 1, 36 do
    m.turn(1, 1, 4)
    m.ticks(1)
    total = total + (m.value(0) - 8192)
  end
  H.eq(total, 128, "36 detents = the whole 128-unit range, remainder-free")
  total = 0
  for _ = 1, 36 do
    m.turn(1, -1, 4)
    m.ticks(1)
    total = total + (m.value(0) - 8192)
  end
  H.eq(total, -128, "and back: the negative rotation sweeps -128 exactly")
end)

H.test("Q page: a fine turn below the clamp still goes out whole", function()
  local m = fresh()
  m.page(4)
  m.press(17); m.turn(1, 5, 4); m.release(17)   -- press ids are 17..32 (held[1]), turn ids 1..16
  m.ticks(1)
  H.eq(m.value(0), 8192 + 5, "a held turn of 5 is one untouched send")
  H.eq(m.cccount(127), 0, "a release after a turn is a fine turn, not a toggle")
end)

H.test("title: full name + full value of the last turned slot", function()
  local m = fresh()
  m.page(4)
  m.fullname(0, "Time Cor")   -- slot 0 on the wire = E16 encoder 1 (lastq)
  m.turn(1, 1, 4)
  m.ticks(1)                  -- the turn's own value pair goes out first
  H.eq(m.value(0), 8192 + 3, "one detent hands over 128/36 units: 3 whole units first")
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

H.test("the title budget is 24 (V118 day-4): the launcher clips, the mixer trims the name", function()
  local m = fresh()
  m.page(4)
  m.name(0, "EvMo")
  m.fullname(0, "Ev Mode1")
  m.text(0, "ONE-")
  m.fullvalue(0, "ONE_SHOT")   -- decodes to ONE-SHOT, matches the cut
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "Ev Mode1 ONE-SHOT",
      "17 chars fit whole now -- the V115 cap trimmed the name to 15")
  -- a longer one still caps: the value keeps priority, the name is
  -- trimmed to whatever is left of the 24. Both streams carry 12 chars,
  -- so a full 12-char value leaves 24 - 12 - 1 = 11 name chars
  m.fullname(0, "Seq Env Mode One")   -- the 12-char name stream ends at "Seq Env Mode"
  m.fullvalue(0, "ONE_SHOT_LONG")     -- decodes to "ONE-SHOT-LON", the wire keeps 12
  m.ticks(5)
  H.eq(m.title(), "Seq Env Mod ONE-SHOT-LON",
      "the name is trimmed to fit, the value keeps priority, exactly 24 chars")
end)

H.test("onInit aligns the launcher title LEFT (V118 setTitleAlign)", function()
  -- the patched launcher centers by default (the stock look); the mixer
  -- opts into the left edge, its title is the main display
  local m = fresh()
  m.oninit()
  H.eq(m.titleAlign, "left", "onInit calls page.setTitleAlign('left')")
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
  m.text(0, "ONE-")            -- he turns to ONE-SHOT: the label is fresh, but its
                               -- own confirm stream is still on the wire. V118
                               -- anti-flutter: the left-aligned title must not
                               -- flash the 4-char cut for those few ticks
  m.ticks(5)
  H.eq(m.title(), "EvMo LOOP",
      "within the 40-tick hold the last full text speaks, no Cut flash")
  m.ticks(45)                  -- the confirm stream never came: the hold expires
  H.eq(m.title(), "EvMo ONE-", "after expiry the stale valfull must not override the fresh cut")
  m.fullvalue(0, "ONE_SHOT")  -- the lone retry stream (sweep-end pend): hyphen escaped on the wire
  m.ticks(5)
  H.eq(m.title(), "EvMo ONE-SHOT", "the escaped '_' decodes back to '-' and heals the title")
end)

H.test("a turn's label-then-stream pair never flashes the cut (V118)", function()
  local m = fresh()
  m.page(4)
  m.name(0, "Filt")
  m.text(0, "100")
  m.fullvalue(0, "100")        -- settled: the sweep's stream landed
  m.turn(1, 1, -4)
  m.ticks(5)
  H.eq(m.title(), "Filt 100", "settled state: the full value speaks")
  m.text(0, "90")              -- a detent: the label is fresh, its stream still on the wire
  m.ticks(5)                   -- tk reaches a multiple of 5: the title repaints INSIDE the hold
  H.eq(m.title(), "Filt 100",
      "the hold keeps the title steady -- NO flicker to the 4-char cut")
  m.fullvalue(0, "90")        -- the turn's own stream lands within the 40-tick hold
  m.ticks(5)
  H.eq(m.title(), "Filt 90", "the new full value speaks, agreement as ever")
end)

H.test("a selector slot's full value speaks without prefix agreement (V115)", function()
  local m = fresh()
  m.page(4)
  -- the MPC's CURRENT TRACK selector: an empty full name, the "CurT"
  -- parameter label, the compact channel TOKEN ("Sub1") on the 4-char
  -- slot and the channel's display name ("Submix 1") as the full
  -- value. The token is a compact form of the display name, never its
  -- prefix -- the guard waiver (empty full name + a real parameter
  -- label) must let the whole display name speak anyway
  m.name(0, "CurT")
  m.text(0, "Sub1")
  -- the wire order: the sweep sends the 4-char labels first, the full
  -- streams flush LONE at the sweep's end -- and a label CC DROPS the
  -- cached full name (the decoder's stale mirror), so the empty stream
  -- must land AFTER the label or it is never seen as the marker
  m.fullname(0, "            ")   -- 12 spaces: the selector has no parameter name
  m.fullvalue(0, "Submix 1")
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "CurT Submix 1", "the waived guard lets the full display name speak")
  H.eq(m.slots[1], "Sub1", "the encoder slot keeps its compact token")
end)

H.test("a name-less parameter keeps the stale guard (V115)", function()
  local m = fresh()
  m.page(4)
  -- an empty full name AND an empty 4-char parameter label: not a
  -- selector (a name-less parameter has neither marker), so the
  -- prefix agreement still rules -- a stale full value must not
  -- override the fresh cut
  m.fullname(0, "            ")
  m.name(0, "    ")
  m.text(0, "LOOP")
  m.fullvalue(0, "ONE_SHOT")   -- stale: not a prefix of the fresh cut
  m.turn(1, 1, 4)
  m.ticks(5)
  H.eq(m.title(), "LOOP", "no parameter label, no agreement: the fresh cut alone")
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
| V115: a selector slot (empty full name + real 4-char parameter label) speaks its full value WITHOUT prefix agreement ("CurT Submix 1" next to the "Sub1" token); a name-less parameter (neither marker) keeps the stale guard | the selector's token is a compact form of the display name, never its prefix -- the guard waiver needs its own marker so the stale protection survives everywhere else |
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
| the playhead never counts a frozen read window, a text change re-arms the run | the 09:32 field log: a stalled read crept one position behind its own clock, the accumulated nudge threw the bars past the knob while its twists delivered fine |
| the playhead twist stays raw at the sequence floor, the step is ceil(S*16/nst) INTEGER units per detent (V109) | the 09:47 field log: a read-clamped target shrank the down twist near the floor and the scrub decelerated and died mid-bar while the knob kept turning |
| one revolution spans the whole playhead read at any sequence length; the read spans the SEQUENCE (position 127 = [S:4:72]) | one unit = 24 ticks = 1/16 bar at EVERY length; the S-scaled unit and the 163-bar cap of V104-V108 were analysis artifacts; BARS 36 = 16 units = one bar per detent, BARS 1489 = 662 units = the verified field behaviour |
| the playhead ring shows its true bar from the first poll | the 09:54 flash: with the scale undetected (mx = 1) bar 2 rendered as 100% until the detector saw p = 2 |
| playhead fine detents stop on whole beats; one fine detent = one exact beat, the snap dtk/24 is an INTEGER 1..4 at any length | the 10:04 request: the fixed step/8 walked in 48-tick half-beats so a mid-beat scrub never reached a boundary; the V108 S-scaled beat (3.0868) rounded to 3 device units = 72 ticks and stuck on x:y:24 |
| the CURRENT TRACK selector walks the whole mixer channel list: no twist forwarded, ONE detent = ONE channel (the lattice spans the mixer's whole channel list: the NAMED tracks + 8 submixes + 4 returns + 16 masters + the main out pair on top = tracks + 29 channels, here 43, value N = mixer channel N+1), ONE SetValue (the 0-based lattice index) per settle; the anchor counts the named tracks and the read scale v*127/cmax (read 24 -> cell 8), the title names the channel (a track is "n name" with its REAL name from the mixer's track list, "10 TrkJ", V115; the classes stay "Submix 1" at cell 14, "Return 2", "Master 1/2", "Master 19/20" at cell 35, "Out 31/32" at the top, never "Trk 0"), and the 4-char slot carries the compact TOKEN ("T10", "Sub1", "Ret2", "Out1", "O10" -- a master from 10 on compacts, "Out10" does not fit -- and "Main" at the top; never valtext's number squeeze "1") plus the full value stream ("10 TrkJ", "Submix 1"), a burst clamps at the main-out cell 42, cell 0 = channel 1 lands via SetPosition 0, and a wall detent writes nothing | the 11:50/12:01 field logs: SetValue(14) = "Submix 1", SetValue(25) = "Return 4", SetValue(32) = "USBOut13/14" at 14 tracks; the 12:01 log showed the top "Out 31/32 <none>" as its own channel above master 16 -- the V94-era clamp at 32 was this top cell of a 4-track project (4 + 28 + 1 = 33 cells); the V111 two-detent carry felt wrong in the field, one detent = one channel again (the user: class labels, not track counting) |
| the selector recalibrates its channel count from the MPC's own texts: 16 named mock slots anchor a WRONG 45-channel prior, the title calls channel 17 "Submix 1" while the device really sits on "Submix 3"; 5 s of quiet parse the settled class text and the read (tracks = (28r - 127d)/(127-r): "Submix 3" at read 48 -> 14 tracks), the count becomes 43, and the next detent labels channel 18 correctly as "Submix 4" | the 12:01 field log: the empty normalTracks slots EXIST as objects (the slot-existence count said 16 tracks = 44 channels while the user's mixer has 14 = 43), the user's report "die titel sind nur für die tracks korrekt" -- the count must self-correct from the MPC's own channel names, a wrong prior can never stay wrong |
| the MPC's own master text never poisons the selector's display: cell 26 shows "Master 1/2" (class label) while the MPC's own text for the channel is "Out 1/2"; 5 s of quiet neither recalibrate anything ("Out 1/2" parses as no class) nor flip the full value off "Master 1/2" (the sweep's text adoption never shows the MPC's text for a selector slot), and after leaving and returning to the cell the detent still labels it "Master 1/2" (V115 removed the name cache entirely -- a track's real name is read from the mixer's track list itself, the MPC's texts feed only the recalibration) | the 12:11 field log: the MPC's master texts are "Out 1/2"/"USBOut21/22" (correct for the MPC, the user: "auch der mpc text des q-links ist korrekt"), but the E16 title must keep OUR class label -- the adoption and the quiet name cache were the two poison paths |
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
