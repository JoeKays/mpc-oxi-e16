#!/usr/bin/env python3
"""Look things up in the MPC program (arm64 ELF, stripped). Used for docs/HOST_INTERNALS.md.

    python3 mpcre.py check                  does the Live Library fit this firmware?
    python3 mpcre.py strings REGEX          strings and the code that uses them
    python3 mpcre.py class 12AudioProgram   vtables of a class (mangled name) and their functions
    python3 mpcre.py callers 0x2c7a804      calls and jumps to an address
    python3 mpcre.py const 0x145            code that loads or compares a number (parameter ids)
    python3 mpcre.py dis 0x2c7a804 0x80     disassembly with strings (needs aarch64-linux-gnu-objdump)

The program is the file in $MPC_BIN, or MPC-from-image in the root of the repository. It is read only and never part
of the repository. Needs numpy.
"""
import os
import re
import struct
import subprocess
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = os.environ.get("MPC_BIN") or os.path.join(ROOT, "MPC-from-image")
HEADERS = [os.path.join(ROOT, "tools", "live-library", "src", n) for n in ("mpc_memory.h", "live-library.h")]


class Elf:
    def __init__(self, path):
        with open(path, "rb") as f:
            self.d = f.read()
        if self.d[:4] != b"\x7fELF" or struct.unpack_from("<H", self.d, 18)[0] != 183:
            raise SystemExit("not an arm64 ELF file: " + path)
        phoff, phn = struct.unpack_from("<Q", self.d, 32)[0], struct.unpack_from("<H", self.d, 56)[0]
        self.seg, dyn = [], None
        for i in range(phn):
            t, flags, off, va, _, size, _, _ = struct.unpack_from("<IIQQQQQQ", self.d, phoff + 56 * i)
            if t == 1:
                self.seg.append((off, va, size, flags))
            elif t == 2:
                dyn = (off, size)
        off, self.base, size, _ = next(s for s in self.seg if s[3] & 1)
        self.code = np.frombuffer(self.d, dtype="<u4", count=size // 4, offset=off)
        tags = {}
        for o in range(dyn[0], dyn[0] + dyn[1], 16):
            tag, value = struct.unpack_from("<QQ", self.d, o)
            tags.setdefault(tag, value)
        rela = np.frombuffer(self.d, dtype="<u8", count=tags[8] // 8, offset=self.offset(tags[7])).reshape(-1, 3)
        rela = rela[(rela[:, 1] & 0xFFFFFFFF) == 1027]          # R_AARCH64_RELATIVE: every pointer in the data
        self.pointer = dict(zip(rela[:, 0].tolist(), rela[:, 2].tolist()))
        self.pointed = {}
        for at, to in self.pointer.items():
            self.pointed.setdefault(to, []).append(at)
        self._refs = None

    def offset(self, va):
        for off, start, size, _ in self.seg:
            if start <= va < start + size:
                return va - start + off
        return None

    def address(self, offset):
        for off, start, size, _ in self.seg:
            if off <= offset < off + size:
                return offset - off + start
        return None

    def text(self, va):
        o = self.offset(va) if va else None
        if o is None:
            return None
        s = self.d[o:self.d.find(b"\0", o, o + 400)]
        return s.decode() if s and all(32 <= c < 127 for c in s) else None

    def refs(self):
        """address -> code that builds it with adrp + add"""
        if self._refs is None:
            code, self._refs = self.code, {}
            at = np.nonzero((code & 0x9F000000) == 0x90000000)[0]
            w = code[at].astype(np.int64)
            imm = ((w >> 5) & 0x7FFFF) << 2 | ((w >> 29) & 3)
            imm = np.where(imm >= 1 << 20, imm - (1 << 21), imm)
            page, reg = ((self.base + at * 4) & ~0xFFF) + (imm << 12), w & 31
            for delta in range(1, 9):
                k = np.minimum(at + delta, len(code) - 1)
                c = code[k].astype(np.int64)
                m = ((c & 0xFFC00000) == 0x91000000) & (((c >> 5) & 31) == reg)
                for a, t in zip(k[m], (page + ((c >> 10) & 0xFFF))[m]):
                    self._refs.setdefault(int(t), []).append(int(self.base + a * 4))
        return self._refs

    def vtables(self, name):
        """(address, offset to top) of all vtables of a class: name <- typeinfo + 8, typeinfo <- vtable - 8"""
        out, i, want = [], -1, b"\0" + name.encode() + b"\0"
        while (i := self.d.find(want, i + 1)) >= 0:
            for ref in self.pointed.get(self.address(i + 1), []):
                for t in self.pointed.get(ref - 8, []):
                    o = self.offset(t - 8)
                    top = struct.unpack_from("<q", self.d, o)[0] if o is not None else 1
                    if top <= 0 and top > -0x10000 and not top & 7:
                        out.append((t + 8, top))
        return out

    def callers(self, va):
        at = np.nonzero((self.code & 0x7C000000) == 0x14000000)[0]
        imm = (self.code[at] & 0x3FFFFFF).astype(np.int64)
        imm = np.where(imm >= 1 << 25, imm - (1 << 26), imm)
        return [int(self.base + a * 4) for a in at[at + imm == (va - self.base) // 4]]

    def const(self, n):
        c = self.code
        m = (c & 0xFFFFFFE0) == (0x52800000 | (n & 0xFFFF) << 5)                    # mov w, #n
        if n < 4096:
            m |= (c & 0xFFFFFC1F) == (0x7100001F | n << 10)                         # cmp w, #n
        return [int(self.base + a * 4) for a in np.nonzero(m)[0]]


def disassemble(e, va, size):
    known = {a: t for t, l in e.refs().items() for a in l}
    r = subprocess.run(["aarch64-linux-gnu-objdump", "-d", "--no-show-raw-insn", "--start-address=%#x" % va,
                        "--stop-address=%#x" % (va + size), BIN], capture_output=True, text=True, check=True).stdout
    for l in r.split("\n"):
        m = re.match(r"\s*([0-9a-f]+):\s*(.*)", l)
        if m:
            t = known.get(int(m[1], 16))
            print("%s: %s%s" % (m[1], re.sub(r"\s*<[^>]*>", "", m[2]).split("//")[0].rstrip().replace("\t", " "),
                                "   ; %#x %r" % (t, e.text(t) or "") if t else ""))


def check(e):
    """the same tests the Live Library makes before it calls Program::setParameter, and the classes it looks for"""
    src = ""
    for path in HEADERS:
        with open(path, encoding="utf-8") as f:
            src += f.read()
    table = lambda name: [int(x, 16) for x in re.search(name + r"\[\d+\] = \{(.*?)\}", src, re.S)[1].split(",") if x.strip()]
    want, mask, slot = table("kSetter"), table("kSetterMask"), int(re.search(r"kSetParameterSlot = (\w+)", src)[1], 16)
    good = True
    for name in ("5Track", "7Inserts", "22MpcAudioIOChannelTypes"):
        n = len(e.vtables(name))
        good &= n > 0
        print("%-26s %d vtables%s" % (name, n, "" if n else "   MISSING"))
    for name in ("11DrumProgram", "15KeygroupProgram", "13PluginProgram", "12AudioProgram", "13SubmixProgram", "11SendProgram"):
        main = [v for v, top in e.vtables(name) if top == 0]
        fn = e.pointer.get(main[0] + slot) if main else None
        i = (fn - e.base) // 4 if fn else None
        same = fn is not None and all((int(x) & m) == (w & m) for x, w, m in zip(e.code[i:i + 96], want, mask))
        good &= same
        print("%-26s setParameter at %s: %s" % (name, hex(fn) if fn else "-", "as expected" if same else "DIFFERENT, outputs and inputs stay read only"))
    c, m = e.code, re.search(r"kAudioMonitor = (\w+)", src)
    at = np.nonzero((c[:-2] == (0xD2800002 | int(m[1], 16) << 5)) & (c[1:-1] == 0x8B020000) & ((c[2:] & 0xFC000000) == 0x14000000))[0]
    same = False
    if len(at) == 1:
        imm = int(c[at[0] + 2]) & 0x3FFFFFF
        i = int(at[0]) + 2 + imm - (1 << 26 if imm >> 25 else 0)
        same = all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + 68], table("kMonitorSetter"), table("kMonitorSetterMask")))
    good &= same
    print("audio monitor              called at %s: %s" % ([hex(e.base + 4 * int(a)) for a in at], "as expected" if same else "DIFFERENT, the monitor of audio tracks is hidden"))
    same = False
    for v, top in e.vtables("23SetTrackMidiSendCommand"):
        fn = e.pointer.get(v + 0x40)
        i = (fn - e.base) // 4
        if all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + 23], table("kSendCommand"), table("kSendCommandMask"))):
            imm = int(c[i + 17]) & 0x3FFFFFF
            i += 17 + imm - (1 << 26 if imm >> 25 else 0)
            same = all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + 59], table("kSendSetter"), table("kSendSetterMask")))
    good &= same
    print("Send To                    %s" % ("as expected" if same else "DIFFERENT, Send To is hidden"))
    main = [v for v, top in e.vtables("9MpcEngine") if top == 0]
    fn = e.pointer.get(main[0] + 0x40) if main else None
    i = (fn - e.base) // 4 if fn else 0
    same = fn is not None and all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + 32], table("kSaveSettings"), table("kSaveSettingsMask")))
    good &= same
    print("saving the settings        at %s: %s" % (hex(fn) if fn else "-", "as expected" if same else "DIFFERENT, the record settings are hidden"))
    same = False
    for v, top in e.vtables("28SetClipLaunchQuantiseCommand"):
        fn = e.pointer.get(v + 0x40)
        i = (fn - e.base) // 4 + int(re.search(r"kQuantiseCall = (\d+)", src)[1])
        if int(c[i]) >> 26 == 0x25:
            imm = int(c[i]) & 0x3FFFFFF
            i += imm - (1 << 26 if imm >> 25 else 0)
            same = all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + 68], table("kMonitorSetter"), table("kMonitorSetterMask")))
    good &= same
    want = [[int(x, 16) for x in l.split(",")] for l in re.findall(r"\{ (0x[^}]*?) \}", re.search(r"kLayouts\[\] = \{(.*?)\n\};", src, re.S)[1])]
    held = set()                                         # the engine keeps the Project: bl constructor; str xN, [x19, #offset]
    for v in [v for v, top in e.vtables("7Project") if top == 0]:
        for r in e.refs().get(v, []):
            f = next(a for a in range(r, r - 0x4000, -4) if int(c[(a - e.base) // 4]) == 0xd503233f)
            for x in e.callers(f):
                w = int(c[(x - e.base) // 4 + 1])
                if w >> 22 == 0x3e4 and w >> 5 & 31 == 19: held.add((w >> 10 & 4095) * 8)
    same = same and any(l[5] in held for l in want)
    print("project in the engine      at %s" % [hex(x) for x in sorted(held)])
    print("launch quantization        %s" % ("as expected" if same else "DIFFERENT, it is greyed out"))
    main = [v for v, top in e.vtables("12MpcClipLanes") if top == 0]
    for what, at, n in (("kSlotCode", 0x20, 11), ("kRowCode", 0x170, 8)):
        fn = e.pointer.get(main[0] + at) if main else None
        i = (fn - e.base) // 4 if fn else 0
        same = fn is not None and all((int(x) & k) == (w & k) for x, w, k in zip(c[i:i + n], table(what), table(what + "Mask")))
        good &= same
        print("%-26s at %s: %s" % ("state of a clip" if n == 11 else "state of a row", hex(fn) if fn else "-", "as expected" if same else "DIFFERENT, the states are read slot by slot"))
    lay = [int(x, 16) for x in re.findall(r"0x(\w+) \},", re.search(r"kLayouts\[\] = \{(.*?)\n\};", src, re.S)[1])]
    at = set()
    for v in main:                                       # the engine keeps what the constructor made: str xN, [xM, #offset]
        for r in e.refs().get(v, []):
            f = next(a for a in range(r, r - 0x4000, -4) if int(c[(a - e.base) // 4]) == 0xd503233f)
            for x in e.callers(f):
                w = int(c[(x - e.base) // 4 + 1])
                if w >> 22 == 0x3e4: at.add((w >> 10 & 4095) * 8)
    same = bool(at) and min(at) in lay
    good &= same
    print("clip matrix in the engine  at %s: %s" % (hex(min(at)) if at else "-", "a known layout" if same else "UNKNOWN LAYOUT, kLayouts needs a new line"))
    # what a clip and a row can be told: the functions by their code, which one is which by the command they make
    same = bool(main)
    for slot, word, want in re.findall(r"\{ (k\w+), (\d), (0x\w+) \}", re.search(r"known\[\] = \{(.*?)\};", src, re.S)[1]):
        fn = e.pointer.get(main[0] + int(re.search(r"\b" + slot + r" = (0x\w+)", src)[1], 16)) if main else None
        same = same and fn is not None and int(c[(fn - e.base) // 4 + int(word)]) == int(want, 16)
    for at in (0x188, 0x190, 0x1a8, 0x1b0):
        i = (e.pointer[main[0] + at] - e.base) // 4 if main else 0
        same = same and [int(x) for x in c[i:i + 6]] == [0xd503245f, 0xf9418800, 0xf9400002, 0xf9400042 | (at - 0x188 + 16) // 8 << 10, 0xaa0203f0, 0xd61f0200]
    good &= same
    print("clips and rows             %s" % ("as expected" if same else "DIFFERENT, the panel beside the clips stays empty"))
    def find(name):
        w, m = table(name), table(name + "Mask")
        ok = np.nonzero((c[:-len(w)] == w[0]) & (c[1:1 - len(w)] == w[1]))[0]
        return [int(i) for i in ok if all((int(x) & k) == (y & k) for x, y, k in zip(c[i:i + len(w)], w, m))]
    def makes(i):                                        # the vtables whose address the function called at word 38 loads
        imm = int(c[i + 38]) & 0x3FFFFFF
        i, page, out = i + 38 + imm - (1 << 26 if imm >> 25 else 0), {}, set()
        for k in range(i, i + 80):
            w = int(c[k])
            if w & 0x9F000000 == 0x90000000:
                x = (w >> 5 & 0x7FFFF) << 2 | w >> 29 & 3
                page[w & 31] = (e.base + 4 * k & ~0xFFF) + (x - (1 << 21 if x >> 20 else 0) << 12)
            elif w & 0xFFC00000 == 0x91000000 and w >> 5 & 31 in page: out.add(page[w >> 5 & 31] + (w >> 10 & 0xFFF))
        return out
    ints, bools = find("kClipSet"), find("kClipSwitch")
    for name, cmd, where in (("launch mode", "24SetClipLaunchModeCommand", ints), ("launch quantization", "28SetClipLaunchQuantiseCommand", ints), ("colour", "20SetClipColourCommand", ints),
                             ("legato", "20SetClipLegatoCommand", bools), ("loop", "18SetClipLoopCommand", bools), ("loop start", None, find("kLoopStart")), ("loop end", None, find("kLoopEnd"))):
        hit = [i for i in where if cmd is None or makes(i) & {v for v, top in e.vtables(cmd)}]
        good &= len(hit) == 1
        print("%-26s at %s: %s" % ("set " + name, [hex(e.base + 4 * i) for i in hit], "as expected" if len(hit) == 1 else "NOT FOUND, it is greyed out"))
    mode, load, group = find("kQMode"), find("kQLoad"), find("kQGroup")
    same = len(mode) == len(load) == len(group) == 1
    for word in re.findall(r"kLoad\w+ = (\d+)", src) if same else ():     # the setters of LEARN, all begin the same
        i = load[0] + int(word)
        imm = int(c[i]) & 0x3FFFFFF
        i += imm - (1 << 26 if imm >> 25 else 0)
        same = same and [int(x) for x in c[i:i + 6]] == [0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4]
        same = same and [int(c[i + k]) for k in (8, 10)] == [0xa9045bf5, 0xa90563f7] and int(c[i + 12]) in (0x39406e81, 0xb9401e81)
    main = [v for v, top in e.vtables("30UndoableAssignableControlGroup") if top == 0]
    for at, words in ((0xe8, {0: 0xd503233f, 1: 0xd100c3ff, 2: 0x91028000}), (0x1b0, {0: 0xd503233f, 1: 0xa9bd7bfd, 8: 0xf941b675})):
        i = (e.pointer[main[0] + at] - e.base) // 4 if main else 0
        same = same and bool(main) and all(int(c[i + k]) == w for k, w in words.items())
    same = same and bool(e.vtables("19QLinkModeController")) and bool(e.vtables("24ProjectControlAssignment"))
    good &= same
    print("Q-Link mode and LEARN      at %s: %s" % ([hex(e.base + 4 * i) for i in mode + load + group], "as expected" if same else "DIFFERENT, no mode sync and no quick learn"))
    main = [v for v, top in e.vtables("12MixableMeter") if top == 0]
    fn = e.pointer.get(main[0] + 0x10) if main else None
    i = (fn - e.base) // 4 if fn else 0
    same = fn is not None and [int(x) for x in c[i:i + 5]] == table("kMeterEnableCode")
    good &= same
    print("meters and notes           at %s: %s" % (hex(fn) if fn else "-", "as expected" if same else "DIFFERENT, only channels with the insert have a meter"))
    print("The offsets of the data (docs/HOST_INTERNALS.md) cannot be checked here, look at the mixer on the device.")
    return 0 if good else 1


def main(a):
    if not a or a[0] not in ("check", "strings", "class", "callers", "const", "dis") or (a[0] != "check" and len(a) < 2):
        print(__doc__)
        return 2
    if not os.path.exists(BIN):
        raise SystemExit("no program: set MPC_BIN or put MPC-from-image into " + ROOT)
    e = Elf(BIN)
    if a[0] == "check":
        return check(e)
    if a[0] == "strings":
        for m in re.finditer(rb"[\x20-\x7e]{3,}", e.d):
            s, va = m.group().decode(), e.address(m.start())
            if re.search(a[1], s) and va:
                print(hex(va), repr(s[:160]), [hex(x) for x in e.refs().get(va, [])][:8])
    elif a[0] == "class":
        for v, top in e.vtables(a[1]):
            print("vtable %#x, offset to top %d, used at %s" % (v, top, [hex(x) for x in e.refs().get(v, []) + e.refs().get(v - 16, [])][:6]))
            for i in range(128):
                fn = e.pointer.get(v + 8 * i)
                if fn is None or not e.base <= fn < e.base + 4 * len(e.code):
                    break
                print("  +%#04x %#x" % (8 * i, fn))
    elif a[0] == "callers":
        print("\n".join(hex(x) for x in e.callers(int(a[1], 16))))
    elif a[0] == "const":
        print("\n".join(hex(x) for x in e.const(int(a[1], 0))))
    else:
        disassemble(e, int(a[1], 16), int(a[2], 16) if len(a) > 2 else 0x100)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
