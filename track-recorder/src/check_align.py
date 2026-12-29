#!/usr/bin/env python3
"""Alignment check for stem WAVs (float32 / 24-bit PCM, stereo).
usage: check_align.py a.wav b.wav [c.wav ...] [--at FRAME] [--dump N]
  --dump N: also print the raw samples N frames around each file's strongest transient (to look at the click itself)
  --at FRAME: first file is the reference, compare all files in a window around FRAME (use it for tracks that share one event)
The reference is the file whose strongest transient stands out most from its own level. For every file it prints:
  frames, peak (dBFS), NaN/Inf count, first non-zero frame, strongest transient position, and the
  cross-correlation lag of a window around the reference's strongest transient (positive = file lags).
A block misalignment shows up as a lag that is a multiple of the block size (128 frames on the MPC).
All lags 0 = sample-aligned."""
import sys, struct, numpy as np

def load(path):
    b = open(path, "rb").read()
    pos, fmt, data = 12, None, None
    while pos < len(b) - 8:
        cid, sz = b[pos:pos+4], struct.unpack("<I", b[pos+4:pos+8])[0]
        if cid == b"fmt ": fmt = struct.unpack("<HHIIHH", b[pos+8:pos+24])
        elif cid == b"data": data = b[pos+8:pos+8+sz] if pos + 8 + sz <= len(b) else b[pos+8:]
        pos += 8 + sz + (sz & 1)
    tag, ch, rate, _, _, bits = fmt
    assert ch == 2, "stereo only"
    if bits == 32:
        a = np.frombuffer(data[: len(data) // 8 * 8], dtype="<f4").reshape(-1, 2).astype(np.float64)
    else:
        raw = np.frombuffer(data[: len(data) // 6 * 6], dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        v = raw[:, 0] | (raw[:, 1] << 8) | (raw[:, 2] << 16)
        a = np.where(v & 0x800000, v - 0x1000000, v).reshape(-1, 2) / 8388608.0
    return rate, a

def analyse(path):
    rate, a = load(path)
    bad = int((~np.isfinite(a)).sum())
    a = np.nan_to_num(a, nan=0.0, posinf=0.0, neginf=0.0)
    m = np.abs(a).max(axis=1)
    pk = float(m.max())
    nz = np.flatnonzero(m)
    return dict(path=path, rate=rate, a=a, m=m, pk=pk, bad=bad, n=len(a),
                first_nz=int(nz[0]) if len(nz) else None, peak_at=int(np.argmax(m)) if pk > 0 else None)

def mono(a):
    """one channel for the correlation: the louder of L/R (a mean would cancel an out-of-phase stereo click)"""
    return a[:, 0] if np.abs(a[:, 0]).sum() >= np.abs(a[:, 1]).sum() else a[:, 1]

def lag_around(ref, x, centre, W=4096, L=2048):
    """returns [(lag, score), ...] best three, score = normalised correlation (1.0 = identical shape)"""
    lo, hi = max(0, centre - W), min(ref["n"], centre + W)
    r = mono(ref["a"][lo:hi])
    lo2, hi2 = max(0, lo - L), min(x["n"], hi + L)
    s = mono(x["a"][lo2:hi2])
    if not r.any() or not s.any(): return None
    N = 1 << (len(r) + len(s)).bit_length()
    c = np.fft.irfft(np.fft.rfft(s, N) * np.conj(np.fft.rfft(r, N)), N)
    lags = np.arange(-(len(r) - 1), len(s))
    c = np.concatenate([c[-(len(r) - 1):], c[:len(s)]]) if len(r) > 1 else c[:len(s)]
    # normalise by the energy of the overlapping part of s
    e = np.sqrt(np.convolve(s * s, np.ones(len(r)), mode="full")[len(r) - 1 - (len(r) - 1):][:0].sum() + 1) if False else None
    cs = np.cumsum(np.concatenate([[0.0], s * s]))
    en = np.array([np.sqrt(max(cs[min(len(s), max(0, int(l) + len(r)))] - cs[min(len(s), max(0, int(l)))], 1e-30)) for l in lags])
    sc = c / (np.sqrt((r * r).sum()) * en + 1e-30)
    order = np.argsort(np.abs(c))[::-1]
    out = []
    for i in order:
        l = int(lags[i] + lo2 - lo)
        if all(abs(l - o[0]) > 8 for o in out): out.append((l, float(sc[i])))      # score keeps its sign: negative = polarity inverted
        if len(out) == 3: break
    return out

argv = sys.argv[1:]
at = None
dump = None
if "--dump" in argv:
    i = argv.index("--dump"); dump = int(argv[i + 1]); del argv[i:i + 2]
if "--at" in argv:
    i = argv.index("--at"); at = int(argv[i + 1]); del argv[i:i + 2]
files = [analyse(p) for p in argv]

def score(f):                         # how much does the strongest transient stand out of the file's own level?
    if f["pk"] == 0: return 0.0
    return f["pk"] / (float(np.median(f["m"])) + 1e-6)
if at is None:
    ref = max(files, key=score)
    if score(ref) == 0: sys.exit("no file contains any signal")
    centre = ref["peak_at"]
else:
    ref = files[0]; centre = at                       # --at N: first file is the reference, window around frame N
for f in files:
    db = "-inf" if f["pk"] == 0 else "%.1f" % (20 * np.log10(f["pk"]))
    if f is ref: lag = "ref"
    elif f["pk"] == 0: lag = None
    else:
        r = lag_around(ref, f, centre)
        lag = "; ".join("%+d (%.2f)" % (l, s) for l, s in r) if r else None
    print("%-36s frames=%-9d peak=%6s dB  nonfinite=%d  first_nonzero=%s  peak_at=%s\n    lag (corr): %s" %
          (f["path"].split("/")[-1], f["n"], db, f["bad"], f["first_nz"], f["peak_at"], lag))
if dump:
    print("\nraw samples (L channel, x1e4) around each file's strongest transient, +-%d frames:" % dump)
    for f in files:
        if f["peak_at"] is None: continue
        c0 = f["peak_at"]; seg = f["a"][max(0, c0 - dump):c0 + dump + 1, 0]
        print("%s  (peak at %d)\n  %s" % (f["path"].split("/")[-1], c0, " ".join("%d" % round(v * 1e4) for v in seg)))
print("\nreference:", ref["path"].split("/")[-1], "| window (+-4096 frames) around frame", centre)
print("Only trust a lag whose correlation is high (>0.8) and clearly ahead of the 2nd candidate.")