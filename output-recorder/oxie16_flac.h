/*
 * oxie16_flac.h - minimal self-contained FLAC encoder for the oxie16 recorder.
 *
 * 24-bit stereo, fixed block size 4096 (the last frame may be shorter).
 * Subframes: CONSTANT (digital silence costs ~4 bytes), FIXED predictors of
 * order 0..4, VERBATIM fallback; Rice-2 residual coding with partition orders
 * 0..6; stereo mode picked per frame among L/R, L/S, S/R, M/S by exact size.
 * No LPC, no wasted-bits detection, no MD5 (STREAMINFO md5 = 0 = "not set",
 * valid per spec): ~5-10 % bigger than `flac -5` on music, no dependencies,
 * cheap enough for a background thread on the device.
 *
 * Output is a valid stream: "fLaC" + STREAMINFO (42 bytes, rewritten in place
 * with totals while recording) + frames. A cut stream (power loss) is still
 * decodable up to the last complete frame.
 */
#ifndef OXIE16_FLAC_H
#define OXIE16_FLAC_H

#include <stdint.h>
#include <stddef.h>
#include <string.h>

#define FLAC_BS      4096
#define FLAC_BPS     24
#define FL_MAXPO     6                       /* max partition order tried */
#define FL_BUFSZ     (2 * (FLAC_BS * 25 / 8 + 64) + 64)

typedef struct {
    int32_t  ch[4][FLAC_BS];                 /* 0 = L, 1 = R, 2 = mid, 3 = side */
    int32_t  res[FLAC_BS];
    uint32_t u[FLAC_BS];
    uint8_t  out[FL_BUFSZ];
} flac_work;

/* ---- bit writer ---- */
typedef struct { uint8_t *p; size_t n; uint64_t acc; unsigned na; } fl_bw;

static inline void fl_put(fl_bw *w, uint64_t v, unsigned n)        /* n <= 32 */
{
    if (!n) return;
    w->acc = (w->acc << n) | (v & ((1ULL << n) - 1));
    w->na += n;
    while (w->na >= 8) { w->na -= 8; w->p[w->n++] = (uint8_t)(w->acc >> w->na); }
}
static inline void fl_unary(fl_bw *w, uint32_t q)                   /* q zeros, then a one */
{
    while (q >= 32) { fl_put(w, 0, 32); q -= 32; }
    fl_put(w, 1, q + 1);
}
static inline void fl_align(fl_bw *w) { if (w->na) fl_put(w, 0, 8 - w->na); }

/* ---- CRCs ---- */
static uint8_t  fl_t8[256];
static uint16_t fl_t16[256];
static int      fl_tinit;
static void fl_tables(void)
{
    if (fl_tinit) return;
    for (unsigned i = 0; i < 256; i++) {
        uint8_t c8 = (uint8_t)i;
        for (int k = 0; k < 8; k++) c8 = (uint8_t)((c8 & 0x80) ? (c8 << 1) ^ 0x07 : (c8 << 1));
        fl_t8[i] = c8;
        uint16_t c16 = (uint16_t)(i << 8);
        for (int k = 0; k < 8; k++) c16 = (uint16_t)((c16 & 0x8000) ? (c16 << 1) ^ 0x8005 : (c16 << 1));
        fl_t16[i] = c16;
    }
    fl_tinit = 1;
}
static uint8_t fl_crc8(const uint8_t *p, size_t n)
{ uint8_t c = 0; while (n--) c = fl_t8[c ^ *p++]; return c; }
static uint16_t fl_crc16(const uint8_t *p, size_t n)
{ uint16_t c = 0; while (n--) c = (uint16_t)((c << 8) ^ fl_t16[(c >> 8) ^ *p++]); return c; }

/* ---- predictor residuals (fixed order 0..4), r[order..n-1] ---- */
static void fl_resid(const int32_t *x, unsigned n, unsigned order, int32_t *r)
{
    for (unsigned i = order; i < n; i++) {
        int64_t v;
        switch (order) {
        case 0:  v = x[i]; break;
        case 1:  v = (int64_t)x[i] - x[i-1]; break;
        case 2:  v = (int64_t)x[i] - 2*(int64_t)x[i-1] + x[i-2]; break;
        case 3:  v = (int64_t)x[i] - 3*(int64_t)x[i-1] + 3*(int64_t)x[i-2] - x[i-3]; break;
        default: v = (int64_t)x[i] - 4*(int64_t)x[i-1] + 6*(int64_t)x[i-2]
                     - 4*(int64_t)x[i-3] + x[i-4]; break;
        }
        r[i] = (int32_t)v;
    }
}
static inline uint32_t fl_zz(int32_t r) { return ((uint32_t)r << 1) ^ (uint32_t)(r >> 31); }

/* ---- rice parameter / cost helpers ---- */
static unsigned fl_k0(uint64_t sum, unsigned cnt)                   /* estimate from the mean */
{
    uint64_t m = (sum * 7 / 10) / cnt;
    unsigned k = 0;
    while (m > 1 && k < 30) { m >>= 1; k++; }
    return k;
}
static uint64_t fl_est(uint64_t sum, unsigned cnt, unsigned k)
{ return (uint64_t)cnt * (k + 1) + (sum >> k); }

/* max partition order allowed for n samples and predictor order */
static unsigned fl_maxpo(unsigned n, unsigned order)
{
    unsigned po = 0;
    while (po < FL_MAXPO && (n % (2u << po)) == 0 && (n >> (po + 1)) > order) po++;
    return po;
}

/* estimate: best partition order + total bits (partition params included) */
static uint64_t fl_est_part(const uint32_t *u, unsigned n, unsigned order, unsigned *bpo)
{
    unsigned mp = fl_maxpo(n, order), P = 1u << mp, psz = n >> mp;
    uint64_t sums[1u << FL_MAXPO];
    for (unsigned p = 0; p < P; p++) {
        unsigned s = p ? p * psz : order, e = (p + 1) * psz;
        uint64_t t = 0;
        for (unsigned i = s; i < e; i++) t += u[i];
        sums[p] = t;
    }
    uint64_t best = ~0ULL;
    *bpo = 0;
    for (int po = (int)mp; po >= 0; po--) {
        unsigned parts = 1u << po, sz = n >> po;
        uint64_t tot = 0;
        for (unsigned p = 0; p < parts; p++) {
            unsigned cnt = sz - (p ? 0 : order);
            unsigned k = fl_k0(sums[p], cnt);
            uint64_t b = fl_est(sums[p], cnt, k);
            if (k > 0 && fl_est(sums[p], cnt, k - 1) < b) b = fl_est(sums[p], cnt, k - 1);
            if (k < 30 && fl_est(sums[p], cnt, k + 1) < b) b = fl_est(sums[p], cnt, k + 1);
            tot += b + 5;
        }
        if (tot < best) { best = tot; *bpo = (unsigned)po; }
        for (unsigned p = 0; p < parts / 2; p++) sums[p] = sums[2 * p] + sums[2 * p + 1];
    }
    return best + 6;                                              /* method(2) + partition order(4) */
}

/* exact partition coding: chooses each k exactly among k0-1..k0+1, returns exact bits */
static uint64_t fl_part_exact(const uint32_t *u, unsigned n, unsigned order, unsigned po, uint8_t *ks)
{
    unsigned parts = 1u << po, sz = n >> po;
    uint64_t tot = 6;
    for (unsigned p = 0; p < parts; p++) {
        unsigned s = p ? p * sz : order, e = (p + 1) * sz, cnt = e - s;
        uint64_t sum = 0;
        for (unsigned i = s; i < e; i++) sum += u[i];
        unsigned k0 = fl_k0(sum, cnt), lo = k0 ? k0 - 1 : 0, hi = k0 < 30 ? k0 + 1 : 30;
        uint64_t bestb = ~0ULL;
        unsigned bk = k0;
        for (unsigned k = lo; k <= hi; k++) {
            uint64_t b = (uint64_t)cnt * (k + 1);
            for (unsigned i = s; i < e; i++) b += u[i] >> k;
            if (b < bestb) { bestb = b; bk = k; }
        }
        ks[p] = (uint8_t)bk;
        tot += bestb + 5;
    }
    return tot;
}

/* ---- subframe selection ---- */
typedef struct { int type; unsigned order, po; uint64_t bits; uint8_t ks[1u << FL_MAXPO]; } fl_sf;
enum { FL_CONST = 0, FL_VERB = 1, FL_FIXED = 2 };

static void fl_choose(flac_work *w, const int32_t *x, unsigned n, unsigned bps, fl_sf *sf)
{
    unsigned i;
    for (i = 1; i < n; i++) if (x[i] != x[0]) break;
    if (i == n) { sf->type = FL_CONST; sf->bits = 8 + bps; return; }

    sf->type = FL_VERB;
    sf->bits = 8 + (uint64_t)n * bps;
    if (n <= 4) return;

    uint64_t bestest = ~0ULL;
    unsigned bo = 0, bpo = 0;
    for (unsigned o = 0; o <= 4 && o < n; o++) {
        if (fl_maxpo(n, o) == 0 && (n <= o)) continue;
        fl_resid(x, n, o, w->res);
        for (unsigned j = o; j < n; j++) w->u[j] = fl_zz(w->res[j]);
        unsigned po;
        uint64_t e = fl_est_part(w->u, n, o, &po) + 8 + (uint64_t)o * bps;
        if (e < bestest) { bestest = e; bo = o; bpo = po; }
    }
    /* exact size of the winner */
    fl_resid(x, n, bo, w->res);
    for (unsigned j = bo; j < n; j++) w->u[j] = fl_zz(w->res[j]);
    fl_sf t;
    t.type = FL_FIXED; t.order = bo; t.po = bpo;
    t.bits = 8 + (uint64_t)bo * bps + fl_part_exact(w->u, n, bo, bpo, t.ks);
    if (t.bits < sf->bits) *sf = t;
}

static void fl_write_sub(fl_bw *bw, flac_work *w, const int32_t *x, unsigned n, unsigned bps, const fl_sf *sf)
{
    const uint32_t mask = (bps >= 32) ? 0xFFFFFFFFu : ((1u << bps) - 1);
    if (sf->type == FL_CONST) {
        fl_put(bw, 0, 8);
        fl_put(bw, (uint32_t)x[0] & mask, bps);
    } else if (sf->type == FL_VERB) {
        fl_put(bw, 0x02, 8);                                       /* 0 | 000001 | 0 */
        for (unsigned i = 0; i < n; i++) fl_put(bw, (uint32_t)x[i] & mask, bps);
    } else {
        fl_put(bw, (uint64_t)(((8 + sf->order) << 1)), 8);          /* 0 | 001ooo | 0 */
        for (unsigned i = 0; i < sf->order; i++) fl_put(bw, (uint32_t)x[i] & mask, bps);
        fl_resid(x, n, sf->order, w->res);
        for (unsigned j = sf->order; j < n; j++) w->u[j] = fl_zz(w->res[j]);
        fl_put(bw, 1, 2);                                          /* rice method 2 (5-bit params) */
        fl_put(bw, sf->po, 4);
        unsigned parts = 1u << sf->po, sz = n >> sf->po;
        for (unsigned p = 0; p < parts; p++) {
            unsigned s = p ? p * sz : sf->order, e = (p + 1) * sz, k = sf->ks[p];
            fl_put(bw, k, 5);
            for (unsigned i = s; i < e; i++) {
                uint32_t v = w->u[i];
                fl_unary(bw, v >> k);
                fl_put(bw, v & ((1u << k) - 1), k);
            }
        }
    }
}

/* ---- frame header helpers ---- */
static unsigned fl_utf8(uint32_t v, uint8_t *o)
{
    if (v < 0x80)      { o[0] = (uint8_t)v; return 1; }
    unsigned n = v < 0x800 ? 2 : v < 0x10000 ? 3 : v < 0x200000 ? 4 : v < 0x4000000 ? 5 : 6;
    static const uint8_t lead[7] = { 0, 0, 0xC0, 0xE0, 0xF0, 0xF8, 0xFC };
    for (unsigned i = n - 1; i > 0; i--) { o[i] = (uint8_t)(0x80 | (v & 0x3F)); v >>= 6; }
    o[0] = (uint8_t)(lead[n] | v);
    return n;
}
static unsigned fl_ratecode(unsigned r)
{
    switch (r) { case 88200: return 1; case 176400: return 2; case 192000: return 3; case 8000: return 4;
                 case 16000: return 5; case 22050: return 6; case 24000: return 7; case 32000: return 8;
                 case 44100: return 9; case 48000: return 10; case 96000: return 11; }
    return 0;                                                     /* take it from STREAMINFO */
}

/* STREAMINFO block incl. "fLaC": 42 bytes. total = samples per channel so far. */
static void fl_streaminfo(uint8_t h[42], unsigned rate, unsigned bsmin, unsigned bsmax,
                          unsigned fsmin, unsigned fsmax, uint64_t total)
{
    memset(h, 0, 42);
    memcpy(h, "fLaC", 4);
    h[4] = 0x80; h[5] = 0; h[6] = 0; h[7] = 34;                  /* last block, STREAMINFO, 34 bytes */
    h[8] = (uint8_t)(bsmin >> 8);  h[9] = (uint8_t)bsmin;
    h[10] = (uint8_t)(bsmax >> 8); h[11] = (uint8_t)bsmax;
    h[12] = (uint8_t)(fsmin >> 16); h[13] = (uint8_t)(fsmin >> 8); h[14] = (uint8_t)fsmin;
    h[15] = (uint8_t)(fsmax >> 16); h[16] = (uint8_t)(fsmax >> 8); h[17] = (uint8_t)fsmax;
    uint64_t v = ((uint64_t)rate << 44) | (1ULL << 41) | ((uint64_t)(FLAC_BPS - 1) << 36) | (total & 0xFFFFFFFFFULL);
    for (int i = 0; i < 8; i++) h[18 + i] = (uint8_t)(v >> (56 - 8 * i));
}

/* Encode one frame of n (1..4096) stereo frames given as 24-bit values in L/R.
 * Returns the frame size in bytes (written to w->out). */
static size_t fl_encode_frame(flac_work *w, const int32_t *L, const int32_t *R, unsigned n,
                              unsigned rate, uint32_t frameno)
{
    fl_tables();
    for (unsigned i = 0; i < n; i++) {
        w->ch[0][i] = L[i];
        w->ch[1][i] = R[i];
        w->ch[2][i] = (int32_t)(((int64_t)L[i] + R[i]) >> 1);
        w->ch[3][i] = L[i] - R[i];
    }
    fl_sf sf[4];
    fl_choose(w, w->ch[0], n, FLAC_BPS,     &sf[0]);
    fl_choose(w, w->ch[1], n, FLAC_BPS,     &sf[1]);
    fl_choose(w, w->ch[2], n, FLAC_BPS,     &sf[2]);
    fl_choose(w, w->ch[3], n, FLAC_BPS + 1, &sf[3]);

    /* assignment: 1 = L/R, 8 = L/S, 9 = S/R, 10 = M/S */
    uint64_t c[4] = { sf[0].bits + sf[1].bits, sf[0].bits + sf[3].bits,
                      sf[3].bits + sf[1].bits, sf[2].bits + sf[3].bits };
    static const unsigned assign[4] = { 1, 8, 9, 10 };
    static const int a0[4] = { 0, 0, 3, 2 }, a1[4] = { 1, 3, 1, 3 };
    unsigned m = 0;
    for (unsigned i = 1; i < 4; i++) if (c[i] < c[m]) m = i;

    uint8_t *o = w->out;
    size_t hn = 0;
    o[hn++] = 0xFF; o[hn++] = 0xF8;                               /* sync, fixed blocksize */
    unsigned bsc = (n == FLAC_BS) ? 12 : 7;                       /* 12 = 4096, 7 = 16-bit (n-1) follows */
    o[hn++] = (uint8_t)((bsc << 4) | fl_ratecode(rate));
    o[hn++] = (uint8_t)((assign[m] << 4) | (6 << 1));             /* 24 bit */
    hn += fl_utf8(frameno, o + hn);
    if (bsc == 7) { o[hn++] = (uint8_t)((n - 1) >> 8); o[hn++] = (uint8_t)(n - 1); }
    o[hn] = fl_crc8(o, hn); hn++;

    fl_bw bw = { o, hn, 0, 0 };
    fl_write_sub(&bw, w, w->ch[a0[m]], n, (a0[m] == 3) ? FLAC_BPS + 1 : FLAC_BPS, &sf[a0[m]]);
    fl_write_sub(&bw, w, w->ch[a1[m]], n, (a1[m] == 3) ? FLAC_BPS + 1 : FLAC_BPS, &sf[a1[m]]);
    fl_align(&bw);
    uint16_t crc = fl_crc16(o, bw.n);
    o[bw.n++] = (uint8_t)(crc >> 8);
    o[bw.n++] = (uint8_t)crc;
    return bw.n;
}

/* A full frame of digital silence, the same bytes fl_encode_frame() makes of zeros (at most 21). */
#define FL_SILENCE_MAX 24
static inline size_t fl_silence(uint8_t *o, unsigned rate, uint32_t frameno)
{
    fl_tables();
    size_t n = 0;
    o[n++] = 0xFF; o[n++] = 0xF8;
    o[n++] = (uint8_t)((12 << 4) | fl_ratecode(rate));
    o[n++] = (uint8_t)((1 << 4) | (6 << 1));
    n += fl_utf8(frameno, o + n);
    o[n] = fl_crc8(o, n); n++;
    memset(o + n, 0, 8); n += 8;                                  /* two CONSTANT subframes: type + 24 bit */
    uint16_t crc = fl_crc16(o, n);
    o[n++] = (uint8_t)(crc >> 8); o[n++] = (uint8_t)crc;
    return n;
}

#endif /* OXIE16_FLAC_H */
