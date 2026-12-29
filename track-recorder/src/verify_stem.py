import sys, glob, struct, os, subprocess, array
d = sys.argv[1]
fmt = int(sys.argv[2])
for fl in sorted(glob.glob(d + "/*.flac")):
    subprocess.check_call(["flac", "-t", "-s", fl]); subprocess.check_call(["flac", "-d", "-s", "-f", "-o", fl[:-5] + ".dec.wav", fl])
def load(path):
    b = open(path, "rb").read()
    assert b[:4] == b"RIFF" and b[8:12] == b"WAVE"
    pos = 12; fmtc = None; data = None; fact = None
    while pos < len(b) - 8:
        cid = b[pos:pos+4]; sz = struct.unpack("<I", b[pos+4:pos+8])[0]
        body = b[pos+8:pos+8+sz]
        if cid == b"fmt ": fmtc = struct.unpack("<HHIIHH", body[:16])
        elif cid == b"data": data = body if sz <= len(b) - pos - 8 else b[pos+8:]; dsz = sz
        elif cid == b"fact": fact = struct.unpack("<I", body)[0]
        pos += 8 + sz + (sz & 1)
    tag, ch, rate, _, ba, bits = fmtc
    assert ch == 2
    if bits == 32:
        a = array.array("f"); a.frombytes(data[: len(data) // 8 * 8]); L = a[0::2]; R = a[1::2]
        assert tag == 3 and fact == len(L) and dsz == len(data), (fact, len(L), dsz, len(data))
    else:
        n = len(data) // 6; L = []; R = []
        for i in range(n):
            l = int.from_bytes(data[6*i:6*i+3], "little", signed=True); r = int.from_bytes(data[6*i+3:6*i+6], "little", signed=True)
            L.append(l / 8388608.0); R.append(r / 8388608.0)
        assert dsz == len(data)
    return rate, L, R
files = sorted(glob.glob(d + ("/*.dec.wav" if fmt == 2 else "/*.wav")))
files = [f for f in files if (fmt == 2) == f.endswith(".dec.wav")]
tol = 2.0 / 8388608 if fmt else 1e-7
ok = True; lens = set(); starts = set()
for f in files:
    rate, L, R = load(f)
    lens.add(len(L)); assert rate == 44100
    # first non-gap frame: position of ramp
    first = next(i for i, v in enumerate(L) if v != 0.0)
    def ramp(pos): return 0.05 + 0.9 * (pos & 0x7FFF) / 32768.0
    # find P0 so that L[first] == ramp(P0 + first)
    cand = [p for p in range(0, 32768, 128) if abs(L[first] - ramp(p + first)) < 1e-4]
    p0 = cand[0] if len(cand) == 1 else None
    starts.add(p0)
    bad = 0; zeros = 0
    for k, v in enumerate(L):
        if v == 0.0: zeros += 1; continue
        if p0 is None or abs(v - ramp(p0 + k)) > max(tol, 3e-7): bad += 1
    rbad = sum(1 for a, b in zip(L, R) if a != 0.0 and abs(a + b) > max(tol * 2, 3e-7))
    print("%-34s frames=%d p0=%s zero-frames=%d ramp-mismatch=%d R!=-L:%d" % (os.path.basename(f), len(L), p0, zeros, bad, rbad))
    ok &= (bad == 0 and rbad == 0 and p0 is not None)
print("equal lengths:", len(lens) == 1, lens, "| identical start position in all files:", len(starts) == 1, starts)
print("RESULT:", "OK" if ok and len(lens) == 1 and len(starts) == 1 else "FAIL")
