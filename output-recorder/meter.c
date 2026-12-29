/*
 * live-output-recorder: master audio metering tap for Akai MPC Gen2 (aarch64, glibc).
 *
 * Two roles in one shared object, installed as an LD_PRELOAD add-in (open-mpc
 * addin pattern; install.sh/addin-lib.sh are the generic upstream ones):
 *
 *  1) LD_PRELOAD interposer: wraps open/open64/openat/openat64/close/ioctl,
 *     tracks the /dev/snd/pcm* playback stream by path, parses the final
 *     SNDRV_PCM_IOCTL_HW_PARAMS (channels/rate/format) and computes
 *     per-channel peak and RMS for every SNDRV_PCM_IOCTL_WRITEI_FRAMES
 *     block. Works regardless of whether the app uses libasound (dynamic or
 *     static) or tinyALSA: all of them funnel playback through this kernel
 *     ioctl on /dev/snd/pcmC<card>D<device>p.
 *
 *  2) Lua bridge for package.loadlib: the MPC binary does not export the
 *     Lua C API (proven in this repo: tools/live-library and the sidekick
 *     bridge.c), so this follows that proven pattern. Empirically proven on
 *     the device (12.12.2026): the interpreter reads a C function's results
 *     from the ORIGINAL top, i.e. the argument slots; an L->top bump is NOT
 *     honored (a diagnostic 5-arg call returned the arguments verbatim).
 *     So results are written IN-PLACE into the argument slots, as INTEGERS:
 *     the caller passes exactly n INTEGER literals as output slots and gets
 *     the same n back, typed by its own literals (the interpreter ignores
 *     the tag byte we store; the slot keeps the caller's type, so the
 *     contract is integer-typed and float quantities are scaled 1e6 in C).
 *     Each write replaces only the value union of the existing TValue; v1
 *     of this trick already proved the bits land and read back exactly. The
 *     frame is
 *     validated before any write (top - func must match and every target
 *     slot must hold a number) via the production-proven readv peeks, then
 *     the writes themselves are plain in-process stores: process_vm_writev
 *     pokes proved unusable in the MPC process (they never landed), while
 *     process_vm_readv reads are proven daily by tools/live-library.
 *
 *        local getLevels = package.loadlib(so, "oxie16_getLevels")
 *        local pl, pr, rl, rr, blocks = getLevels(0, 0, 0, 0, 0)  -- 5 int slots
 *        pl, pr, rl, rr = pl / 1e6, pr / 1e6, rl / 1e6, rr / 1e6  -- float again
 *        local info = package.loadlib(so, "oxie16_meter_info")
 *        local ch, fmt, rate, blocks = info(0, 0, 0, 0)            -- 4 int slots
 *        local pairs = package.loadlib(so, "oxie16_getPairs")
 *        local p0, p1, ..., p14, blocks = pairs(0, 0, ..., 0)      -- 16 int slots
 *
 *     blocks > 0 means the tap sees playback. blocks == 0 while audio
 *     plays means the app transfers via mmap: this tap needs a follow-up.
 *
 * Constraints honored (project knowledge Runde 108 / Nachtraege 11-13):
 *  - zero Lua calls per audio block; all computation in C, atomics only
 *  - coexists with the sidekick add-in: it wraps read/write/poll/ppoll/
 *    epoll_ctl, we wrap ioctl; the open and close overlap chains via RTLD_NEXT
 *
 * Path filter is overridable via OXIE16_PCM_PREFIX (for the host self-test).
 *
 * Build (aarch64, WSL docker):  make aarch64   (gcc:14-bookworm arm64 image)
 * Build (aarch64, cross gcc):   make aarch64-cc
 * Build (host test):            make host-test
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include "alsa_abi.h"

#define MAXCH   32   /* internal per-channel state (device hw: 30 ch); Lua API returns 2 */
#define MAXFDS  4

typedef struct {
    volatile int active;               /* slot in use (benign races ok) */
    int      fd;
    int      playback;                 /* pcm*p (playback) vs pcm*c (capture) */
    int      fmt;                      /* OX_FMT_* or -1 */
    unsigned channels, rate;
    unsigned physbytes;                /* bytes per sample slot (3/4) */
    _Atomic unsigned long long blocks, frames;
    _Atomic float peak[MAXCH], rms[MAXCH];
} Slot;

static Slot g_slots[MAXFDS];

static void rec_on_close(Slot *s);
static void rec_on_hw_params(Slot *s);

static const char *pcm_prefix(void)
{
    const char *p = getenv("OXIE16_PCM_PREFIX");
    return (p && *p) ? p : "/dev/snd/pcm";
}

static Slot *slot_for_fd(int fd)
{
    for (int i = 0; i < MAXFDS; i++)
        if (g_slots[i].active && g_slots[i].fd == fd)
            return &g_slots[i];
    return NULL;
}

static Slot *slot_alloc(int fd, int playback)
{
    for (int i = 0; i < MAXFDS; i++) {
        if (!g_slots[i].active) {
            memset(&g_slots[i], 0, sizeof(Slot));
            g_slots[i].active = 1;
            g_slots[i].fd = fd;
            g_slots[i].playback = playback;
            return &g_slots[i];
        }
    }
    return NULL;
}

static void slot_free(int fd)
{
    Slot *s = slot_for_fd(fd);
    if (s) { rec_on_close(s); s->active = 0; }
}

static int is_pcm_path(const char *path)
{
    if (!path) return 0;
    const char *pre = pcm_prefix();
    if (strncmp(path, pre, strlen(pre)) != 0) return 0;
    return strstr(path, "/pcm") != NULL;   /* pcmC0D0p yes, midiC0D0 no */
}

/* Debug trace: on while the marker file exists at load time
 * (touch /data/tmp/meter-debug), then appends to meter-debug.log. */
static void dbg(const char *fmt, ...);
static void dbg_raw(const char *b, size_t n);

/* ---- hw params: capture the final negotiated stream format ---- */
static void on_hw_params(Slot *s, void *arg, int fd)
{
    struct ox_snd_pcm_hw_params *hp = arg;
    if (!s) return;
    rec_on_hw_params(s);
    s->rate = hp->intervals[OX_HW_PARAM_RATE - OX_HW_PARAM_FIRST_INTERVAL].min;
    uint32_t m = hp->masks[OX_HW_PARAM_FORMAT - OX_HW_PARAM_FIRST_MASK].bits[0];
    s->fmt = (m == 0) ? -1 : __builtin_ffs((int)m) - 1;   /* chosen single format */
    s->channels = hp->intervals[OX_HW_PARAM_CHANNELS - OX_HW_PARAM_FIRST_INTERVAL].min;
    s->physbytes = 0;
    switch (s->fmt) {
    case OX_FMT_S16_LE:    s->physbytes = 2; break;
    case OX_FMT_S24_LE:    s->physbytes = 4; break; /* 24 valid bits, 4-byte slot */
    case OX_FMT_S24_3LE:   s->physbytes = 3; break; /* packed */
    case OX_FMT_S32_LE:    s->physbytes = 4; break;
    case OX_FMT_FLOAT_LE:  s->physbytes = 4; break;
    default: break;                                   /* unknown: count blocks only */
    }
    if (s->channels == 0 || s->channels > MAXCH) s->physbytes = 0;
    dbg("hw_params fd=%d ch=%u rate=%u fmt=%d phys=%u\n",
        fd, s->channels, s->rate, s->fmt, s->physbytes);
}

/* ---- one interleaved sample, normalized to float (abs may exceed 1.0) ---- */
static float samp_at(const unsigned char *p, int fmt)
{
    uint32_t u; int64_t v; float f;
    switch (fmt) {
    case OX_FMT_S16_LE:
        v = (int16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
        return (float)v / 32768.0f;
    case OX_FMT_S24_3LE:
        v = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
        if (v & 0x800000) v -= 0x1000000;
        return (float)v / 8388608.0f;
    case OX_FMT_S24_LE:   /* 24 valid bits in the low three bytes of the slot:
                             read raw, then shift left 8 so bit 23 lands on bit 31 --
                             restores full scale (a plain /2^31 reads 48.2 dB too quiet:
                             2^24 max vs 2^31 full scale) AND the sign (the plain read
                             sees the zero pad byte as the sign bits, never negative) */
        u = (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
            ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
        v = (int32_t)(u << 8);
        return (float)v / 2147483648.0f;
    case OX_FMT_S32_LE:
        u = (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
            ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
        v = (int32_t)u;
        return (float)v / 2147483648.0f;
    case OX_FMT_FLOAT_LE:
        memcpy(&f, p, 4);
        return f;
    }
    return 0.0f;
}

static void on_writei(Slot *s, void *arg, int fd)
{
    struct ox_snd_xferi *x = arg;
    if (!s || !x || !x->buf) return;
    unsigned long long n = (unsigned long long)x->frames;
    unsigned long long nb =
        atomic_fetch_add_explicit(&s->blocks, 1, memory_order_relaxed) + 1;
    if (nb <= 3) dbg("writei fd=%d frames=%lu blocks=%llu\n", fd, x->frames, nb);
    atomic_fetch_add_explicit(&s->frames, n, memory_order_relaxed);
    unsigned ch = s->channels, pb = s->physbytes;
    if (!ch || !pb || ch > MAXCH || !n) return;

    const unsigned char *p = (const unsigned char *)x->buf;
    unsigned long long total = n * ch;
    float pk[MAXCH]; double ss[MAXCH];
    for (unsigned c = 0; c < ch; c++) { pk[c] = 0.0f; ss[c] = 0.0; }

    for (unsigned long long i = 0; i < total; i++, p += pb) {
        float v = samp_at(p, s->fmt);
        if (v != v) continue;                 /* NaN guard (float fmt) */
        float a = v < 0 ? -v : v;
        unsigned c = (unsigned)(i % ch);
        if (a > pk[c]) pk[c] = a;
        ss[c] += (double)v * (double)v;
    }
    for (unsigned c = 0; c < ch; c++) {
        float r = (float)sqrt(ss[c] / (double)n);
        atomic_store_explicit(&s->peak[c], pk[c], memory_order_relaxed);
        atomic_store_explicit(&s->rms[c], r, memory_order_relaxed);
    }
    if ((nb & 1023) == 0) {            /* every ~3 s: all-channel peak dump */
        char pb[800];
        int len = snprintf(pb, sizeof pb, "peaks fd=%d blocks=%llu ch=%u:",
                           fd, nb, ch);
        for (unsigned c = 0; c < ch && len > 0 && len < (int)sizeof pb - 16; c++)
            len += snprintf(pb + len, sizeof pb - len, " %u=%.3f", c, (double)pk[c]);
        if (len > 0 && len < (int)sizeof pb - 2) {
            pb[len++] = '\n';
            dbg_raw(pb, (size_t)len);
        }
    }
}

/* ---- Lua bridge (tools/live-library pattern) -------------------- */
/* Safe reads via process_vm_readv, like the proven bridge: a bad pointer
 * fails the syscall instead of crashing. Writes happen only into this
 * call's own, already-validated argument slots. */
#ifdef __linux__
struct ox_iov { void *base; unsigned long len; };
extern long process_vm_readv(int, const struct ox_iov *, unsigned long,
                             const struct ox_iov *, unsigned long, unsigned long);
static int peek(void *dst, const void *src, unsigned long n)
{
    struct ox_iov l = {dst, n}, r = {(void *)src, n};
    return process_vm_readv((int)getpid(), &l, 1, &r, 1, 0) == (long)n;
}
#else
static int peek(void *dst, const void *src, unsigned long n)
{
    if (!src) return 0;
    memcpy(dst, src, n);
    return 1;
}
#endif

/* Lua 5.4 layout (lstate.h, lobject.h), only the leading fields; the same
 * mirror tools/live-library asserts and the device verified. */
struct lx_state {
    void *next;
    unsigned char tt, marked, status, allowhook;
    unsigned short nci;
    unsigned char *top;
    void *global;
    unsigned char **ci;
};
struct lx_value {                 /* TValue: value union, then type tag */
    unsigned char *gc;            /* union's first 8 bytes (n / i / b / f) */
    unsigned char tt;
};
#define LX_THREAD   8             /* LUA_TTHREAD */
#define LX_TNUMFLT  0x03          /* LUA_TNUMBER | (0 << 4) */
#define LX_TNUMINT  0x13          /* LUA_TNUMBER | (1 << 4) */

_Static_assert(sizeof(struct lx_value) == 16, "TValue");
_Static_assert(__builtin_offsetof(struct lx_state, top) == 16, "lua_State.top");
_Static_assert(__builtin_offsetof(struct lx_state, ci) == 32, "lua_State.ci");

/* Results go IN-PLACE into this call's argument slots, as INTEGERS.
 * Device-proven facts (12.2026):
 *  - After a C call the interpreter takes the results from func+1 up to the
 *    UNMOVED L->top, so with n results expected from an n-arg call the
 *    results ARE the arg slots; the C function's return count does not
 *    select them (a 5-arg DIAG call returned all five args even when the
 *    C function returned 0). A push-plus-top-bump is therefore useless.
 *  - Value-union writes into the slots land and are read back with exact
 *    bit fidelity (proven twice: v1's mis-tagged doubles and the 12.2026
 *    full-TValue experiment, whose double bits came back verbatim as huge
 *    integers while real audio played: bits(2^-31) for a silent stream,
 *    bits(~0.9) with a sequence running).
 *  - Writing our own tag byte (LUA_TNUMFLT) did NOT change how the
 *    interpreter typed the slots: the values still came back as integers,
 *    i.e. the slots keep the type of the caller's literals regardless of
 *    what we store in the tag byte. This version embraces that as the
 *    contract: the caller passes INTEGER literals, we keep the existing
 *    tag byte and replace only the value union with lua_Integer bits
 *    (float quantities are scaled 1e6 by the callers).
 * Validation stays the production-proven readv chain from
 * tools/live-library arg(); every bail-out logs its stage (marker-gated),
 * and the first successful call logs the real argument tags for the docs. */
static int out_nums(const void *L, int nargs, const int64_t *vals)
{
    struct lx_state s;
    unsigned char *func;
    memset(&s, 0, sizeof s);
    if (!peek(&s, L, sizeof s) || s.tt != LX_THREAD) {
        dbg("out_nums: state peek failed tt=%u\n", s.tt);
        return 0;
    }
    if (!peek(&func, s.ci, sizeof func)) {
        dbg("out_nums: ci peek failed\n");
        return 0;
    }
    if (s.top - func != 16 * (nargs + 1)) {
        dbg("out_nums: frame dist=%ld slots, want %d\n",
            (long)((s.top - func) / 16), nargs + 1);
        return 0;
    }
    static int tags_logged = 0;
    for (int i = 0; i < nargs; i++) {
        struct lx_value v;
        if (!peek(&v, func + 16 * (i + 1), sizeof v)) {
            dbg("out_nums: slot %d peek failed\n", i);
            return 0;
        }
        if (v.tt != LX_TNUMFLT && v.tt != LX_TNUMINT) {
            dbg("out_nums: slot %d tag=0x%02x not a number\n", i, v.tt);
            return 0;
        }
        if (!tags_logged) dbg("out_nums: slot %d tag=0x%02x\n", i, v.tt);
    }
    tags_logged = 1;
    for (int i = 0; i < nargs; i++) {
        struct lx_value v;
        if (!peek(&v, func + 16 * (i + 1), sizeof v)) return 0;
        memcpy(&v, &vals[i], 8);   /* value union = lua_Integer bits; tag stays */
        *(struct lx_value *)(void *)(func + 16 * (i + 1)) = v;
    }
    dbg("out_nums: wrote %d int slots at %p\n", nargs, (void *)(func + 16));
    return nargs;
}

/* The playback slot with the most WRITEI blocks = the live playback stream;
 * capture slots are a fallback only (device opens pcmC0D0p AND pcmC0D0c). */
static Slot *pick_slot(void)
{
    Slot *bestpb = NULL, *best = NULL;
    unsigned long long pb = 0, bb = 0;
    for (int i = 0; i < MAXFDS; i++) {
        unsigned long long b =
            atomic_load_explicit(&g_slots[i].blocks, memory_order_relaxed);
        if (!g_slots[i].active) continue;
        if (g_slots[i].playback) {
            if (b >= pb) { pb = b; bestpb = &g_slots[i]; }
        } else {
            if (b >= bb) { bb = b; best = &g_slots[i]; }
        }
    }
    return bestpb ? bestpb : best;
}

/* Configurable meter pair. MAIN L/R = device channels 0/1 (verified
 * 12.12.2026 on the Live III: MPC main routing lands on 0/1, and MPC
 * output pair n maps to device channels 2n-2 / 2n-1). */
static unsigned ch_index(const char *env, unsigned def)
{
    const char *e = getenv(env);
    long v = e ? strtol(e, NULL, 10) : (long)def;
    if (v < 0 || v >= MAXCH) v = (long)def;
    return (unsigned)v;
}

/* getLevels(0,0,0,0,0) -> pl, pr, rl, rr, blocks, all INTEGERS (in-place
 * contract, see the file header: pass 5 integer literals). pl/pr = MAIN pair
 * per-block peak scaled by 1e6 (1e6 == 0 dBFS, may exceed), rl/rr = RMS of
 * the same pair scaled by 1e6, blocks = total WRITEI count (0 until the tap
 * saw audio). Pair override via OXIE16_METER_CH_L / OXIE16_METER_CH_R. */
int oxie16_getLevels(const void *L)
{
    Slot *s = pick_slot();
    int64_t v[5] = {0, 0, 0, 0, 0};
    if (s) {
        v[4] = (int64_t)atomic_load_explicit(&s->blocks, memory_order_relaxed);
        unsigned ch = (s->channels <= MAXCH) ? s->channels : 0;
        unsigned cl = ch_index("OXIE16_METER_CH_L", 0);
        unsigned cr = ch_index("OXIE16_METER_CH_R", 1);
        if (ch > cl) v[0] = (int64_t)(atomic_load_explicit(&s->peak[cl], memory_order_relaxed) * 1e6);
        if (ch > cr) v[1] = (int64_t)(atomic_load_explicit(&s->peak[cr], memory_order_relaxed) * 1e6);
        if (ch > cl) v[2] = (int64_t)(atomic_load_explicit(&s->rms[cl], memory_order_relaxed) * 1e6);
        if (ch > cr) v[3] = (int64_t)(atomic_load_explicit(&s->rms[cr], memory_order_relaxed) * 1e6);
    }
    return out_nums(L, 5, v) ? 5 : 0;
}

/* info(0,0,0,0) -> ch, fmt, rate, blocks, all INTEGERS (4 integer output
 * slots). fmt is the OX_FMT_* constant (-1 unknown), rate Hz, 0s until
 * hw_params was seen. */
int oxie16_meter_info(const void *L)
{
    Slot *s = pick_slot();
    int64_t v[4] = {0, -1, 0, 0};
    if (s) {
        v[0] = (int64_t)((s->channels <= MAXCH) ? s->channels : 0);
        v[1] = s->fmt;
        v[2] = s->rate;
        v[3] = (int64_t)atomic_load_explicit(&s->blocks, memory_order_relaxed);
    }
    return out_nums(L, 4, v) ? 4 : 0;
}

/* getPairs(0,0,..,0) -> p0..p14, blocks, all INTEGERS (16 integer output
 * slots). p<i> = the peak of device channel pair i (max of the pair's two
 * channels), scaled 1e6; the Live III exposes 15 playback pairs (30
 * channels), pairs beyond that read 0. Pair 0 = Out 1/2 = MAIN, pair n
 * follows the device's 2n-2/2n-1 channel matrix. */
int oxie16_getPairs(const void *L)
{
    Slot *s = pick_slot();
    int64_t v[16];
    for (int i = 0; i < 16; i++) v[i] = 0;
    if (s) {
        v[15] = (int64_t)atomic_load_explicit(&s->blocks, memory_order_relaxed);
        unsigned ch = (s->channels <= MAXCH) ? s->channels : 0;
        for (unsigned p = 0; p < 15; p++) {
            if (ch > p * 2) {
                float a = atomic_load_explicit(&s->peak[p * 2], memory_order_relaxed);
                if (ch > p * 2 + 1) {
                    float b = atomic_load_explicit(&s->peak[p * 2 + 1], memory_order_relaxed);
                    if (b > a) a = b;
                }
                v[p] = (int64_t)(a * 1e6);
            }
        }
    }
    return out_nums(L, 16, v) ? 16 : 0;
}

/* getSides(0,0,..,0) -> s0..s14, blocks: like getPairs, but both channels of
 * the pair, packed as left << 24 | right (each scaled 1e6, at most 24 bits). */
int oxie16_getSides(const void *L)
{
    Slot *s = pick_slot();
    int64_t v[16] = {0};
    if (s) {
        v[15] = (int64_t)atomic_load_explicit(&s->blocks, memory_order_relaxed);
        unsigned ch = (s->channels <= MAXCH) ? s->channels : 0;
        for (unsigned c = 0; c < 30 && c < ch; c++) {
            float p = atomic_load_explicit(&s->peak[c], memory_order_relaxed);
            int64_t x = p > 0 ? (p < 16.0f ? (int64_t)(p * 1e6) : 16000000) : 0;
            v[c / 2] |= (c & 1) ? x : x << 24;
        }
    }
    return out_nums(L, 16, v) ? 16 : 0;
}

/* ---- interposers --------------------------------------------------- */
static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_openat)(int, const char *, int, ...);
static int (*real_openat64)(int, const char *, int, ...);
static int (*real_close)(int);
static int (*real_ioctl)(int, unsigned long, ...);
static int (*real_dup)(int);
static int (*real_dup2)(int, int);
static int (*real_dup3)(int, int, int);

static void init_syms(void)
{
    if (!real_open)     real_open     = dlsym(RTLD_NEXT, "open");
    if (!real_open64)   real_open64   = dlsym(RTLD_NEXT, "open64");
    if (!real_openat)   real_openat   = dlsym(RTLD_NEXT, "openat");
    if (!real_openat64) real_openat64 = dlsym(RTLD_NEXT, "openat64");
    if (!real_openat64) real_openat64 = real_openat;   /* sidekick-style fallback */
    if (!real_close)    real_close    = dlsym(RTLD_NEXT, "close");
    if (!real_ioctl)    real_ioctl    = dlsym(RTLD_NEXT, "ioctl");
    if (!real_dup)      real_dup      = dlsym(RTLD_NEXT, "dup");
    if (!real_dup2)     real_dup2     = dlsym(RTLD_NEXT, "dup2");
    if (!real_dup3)     real_dup3     = dlsym(RTLD_NEXT, "dup3");
}

static void dbg_raw(const char *b, size_t n)
{
    static int on = -1;
    if (on < 0) on = (access("/data/tmp/meter-debug", F_OK) == 0);
    if (!on) return;
    int fd = real_open("/data/tmp/meter-debug.log",
                       O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        if (write(fd, b, n) < 0) { /* ignore */ }
        close(fd);
    }
}

static void dbg(const char *fmt, ...)
{
    char b[256];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    if (n > (int)sizeof b - 1) n = (int)sizeof b - 1;
    dbg_raw(b, (size_t)n);
}

#include "oxie16_flac.h"
#include "oxie16_rec.h"
#include "oxie16_button.h"

#define OPEN_COMMON(flags)                                            \
    int mode = 0;                                                      \
    if (flags & (O_CREAT | O_TMPFILE)) {                               \
        va_list ap; va_start(ap, flags);                               \
        mode = va_arg(ap, int);                                        \
        va_end(ap);                                                    \
    }

int open(const char *path, int flags, ...)
{
    init_syms();
    OPEN_COMMON(flags)
    int fd = real_open(path, flags, mode);
    if (fd >= 0 && is_pcm_path(path)) { slot_alloc(fd, path[strlen(path) - 1] == 'p'); dbg("open fd=%d %s\n", fd, path); }
    return fd;
}

int open64(const char *path, int flags, ...)
{
    init_syms();
    OPEN_COMMON(flags)
    int fd = real_open64(path, flags, mode);
    if (fd >= 0 && is_pcm_path(path)) { slot_alloc(fd, path[strlen(path) - 1] == 'p'); dbg("open fd=%d %s\n", fd, path); }
    return fd;
}

int openat(int dirfd, const char *path, int flags, ...)
{
    init_syms();
    OPEN_COMMON(flags)
    int fd = real_openat(dirfd, path, flags, mode);
    if (fd >= 0 && is_pcm_path(path)) { slot_alloc(fd, path[strlen(path) - 1] == 'p'); dbg("open fd=%d %s\n", fd, path); }
    return fd;
}

int openat64(int dirfd, const char *path, int flags, ...)
{
    init_syms();
    OPEN_COMMON(flags)
    int fd = real_openat64(dirfd, path, flags, mode);
    if (fd >= 0 && is_pcm_path(path)) { slot_alloc(fd, path[strlen(path) - 1] == 'p'); dbg("open fd=%d %s\n", fd, path); }
    return fd;
}

int close(int fd)
{
    init_syms();
    if (fd >= 0) slot_free(fd);
    return real_close(fd);
}

int dup(int f)
{
    init_syms();
    int n = real_dup(f);
    if (slot_for_fd(f)) dbg("dup %d->%d\n", f, n);
    return n;
}

int dup2(int f, int t)
{
    init_syms();
    int n = real_dup2(f, t);
    if (slot_for_fd(f)) dbg("dup2 %d->%d\n", f, n);
    return n;
}

int dup3(int f, int t, int fl)
{
    init_syms();
    int n = real_dup3(f, t, fl);
    if (slot_for_fd(f)) dbg("dup3 %d->%d\n", f, n);
    return n;
}

int ioctl(int fd, unsigned long req, ...)
{
    init_syms();
    void *arg = NULL;
    va_list ap; va_start(ap, req);
    arg = va_arg(ap, void *);
    va_end(ap);
    Slot *s = (fd >= 0) ? slot_for_fd(fd) : NULL;
    unsigned magic = (unsigned)((req >> 8) & 0xFF);
    if (magic >= 'A' && magic <= 'Z')
        dbg("ioctl fd=%d req=%08lx %s\n", fd, req, s ? "slot" : "noslot");
    if (s && arg) {
        if (req == OX_PCM_IOCTL_HW_PARAMS || req == OX_PCM_IOCTL_HW_PARAMS_OLD)
            on_hw_params(s, arg, fd);    /* offsets identical in both layouts */
        else if (req == OX_PCM_IOCTL_WRITEI_FRAMES)
            on_writei(s, arg, fd);
    }
    int ret = real_ioctl(fd, req, arg);
    if (s && arg && ret == 0 && req == OX_PCM_IOCTL_WRITEI_FRAMES)
        rec_after_writei(s, arg);
    return ret;
}
