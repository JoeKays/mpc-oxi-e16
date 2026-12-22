/*
 * oxie16_rec.h - stage 1 recorder for the oxie16-meter tap.
 *
 * Included by oxie16_meter.c right before the interposers (see the 5 hooks
 * listed in README-rec.txt). Records one or two stereo pairs of the live
 * playback stream to 24-bit WAV files (one stereo file per pair).
 *
 * Threading model:
 *  - audio thread (inside the WRITEI ioctl wrapper, AFTER the real ioctl
 *    returned): rec_after_writei() converts the selected channels to
 *    left-justified int32 and copies them into a preallocated lock-free
 *    SPSC ring. No malloc, no file I/O, no logging, no locks.
 *  - writer thread (detached, nice +10): drains the ring, converts to
 *    24-bit packed, writes with raw syscalls (bypasses every libc wrapper,
 *    including the sidekick add-in's), refreshes the WAV header every ~2 s
 *    of audio, finalizes on stop.
 *  - control thread (the Lua caller): rec_start() / rec_stop() / status via
 *    oxie16_rec(), same in-place INTEGER slot contract as the other bridge
 *    functions. Inputs are read from the argument slots, results are written
 *    back into the same slots.
 *
 * Stop protocol: stop_req + inflight counter (both seq_cst). The audio thread
 * increments inflight, THEN checks stop_req; the writer sets stop_req, THEN
 * waits for inflight == 0 and drains the ring. So the last block is never
 * lost and a push can never run into a finished recording.
 *
 * Overrun: if the ring is full the block is dropped and counted (drops, in
 * frames); the file simply continues, so the file is shorter than wall time
 * by exactly `drops` frames.
 *
 * Env: OXIE16_REC_DIR       output dir (default /data/tmp; one level is created)
 *      OXIE16_REC_RING_SECS ring length in seconds (default 16)
 */
#ifndef OXIE16_REC_H
#define OXIE16_REC_H

#include <pthread.h>
#include <time.h>
#include <errno.h>
#include <stddef.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/resource.h>
#include <sys/syscall.h>

#define REC_MAXFILES 2
#define REC_CHUNK    4096          /* frames per writer iteration */
#define REC_BPF      6             /* bytes per frame per file: 2 ch * 24 bit */

enum { REC_IDLE = 0, REC_RUN = 1, REC_FIN = 2 };   /* FIN = stop requested, draining */
enum {
    REC_E_NONE = 0, REC_E_NOSTREAM = 1, REC_E_FORMAT = 2, REC_E_PAIR = 3,
    REC_E_ALLOC = 4, REC_E_OPEN = 5, REC_E_THREAD = 6, REC_E_WRITE = 7,
    REC_E_STREAM = 9   /* playback stream closed/reconfigured; files are valid */
};

/* Kernel snd_xferi layout (result, buf, frames). Own view so we do not
 * depend on alsa_abi.h having a `result` member; the asserts tie it to it. */
struct rec_xferi { long result; void *buf; unsigned long frames; };
_Static_assert(offsetof(struct rec_xferi, buf) == offsetof(struct ox_snd_xferi, buf),
               "xferi.buf offset differs from alsa_abi.h");
_Static_assert(offsetof(struct rec_xferi, frames) == offsetof(struct ox_snd_xferi, frames),
               "xferi.frames offset differs from alsa_abi.h");

typedef struct {
    _Atomic int  state;
    _Atomic int  stop_req;
    _Atomic int  inflight;
    _Atomic int  err;
    Slot        *slot;                       /* bound playback stream */
    unsigned     nfiles, pair[REC_MAXFILES];
    unsigned     rate, srcch, fmt, physbytes;
    int32_t     *ring;                       /* cap frames * nfiles*2 int32 */
    size_t       ring_alloc;                  /* bytes ever allocated (never freed) */
    unsigned long long cap;                  /* power of two, in frames */
    _Atomic unsigned long long head, tail, drops, written;
    int          fd[REC_MAXFILES];
    char         path[REC_MAXFILES][320];
    unsigned char obuf[REC_MAXFILES * REC_CHUNK * REC_BPF];
} Rec;

static Rec g_rec;

/* ------------------------------------------------------------------ */
static inline int32_t rec_s32(const unsigned char *p, int fmt)
{
    uint32_t u;
    float f;
    switch (fmt) {
    case OX_FMT_S16_LE:
        return (int32_t)((uint32_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8)) << 16);
    case OX_FMT_S24_3LE:
        return (int32_t)(((uint32_t)p[0] << 8) | ((uint32_t)p[1] << 16) |
                         ((uint32_t)p[2] << 24));
    case OX_FMT_S24_LE:          /* 24 valid bits in the low 3 bytes of the slot */
        u = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
            ((uint32_t)p[3] << 24);
        return (int32_t)(u << 8);
    case OX_FMT_S32_LE:
        u = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
            ((uint32_t)p[3] << 24);
        return (int32_t)u;
    case OX_FMT_FLOAT_LE: {
        memcpy(&f, p, 4);
        if (f != f) return 0;
        double d = (double)f * 2147483648.0;
        if (d >= 2147483647.0) return INT32_MAX;
        if (d <= -2147483648.0) return INT32_MIN;
        return (int32_t)d;
    }
    }
    return 0;
}

static int rec_fmt_ok(int fmt)
{
    return fmt == OX_FMT_S16_LE || fmt == OX_FMT_S24_3LE || fmt == OX_FMT_S24_LE ||
           fmt == OX_FMT_S32_LE || fmt == OX_FMT_FLOAT_LE;
}

/* ---- audio thread -------------------------------------------------- */
static void rec_after_writei(Slot *s, void *arg)
{
    Rec *r = &g_rec;
    if (atomic_load(&r->state) != REC_RUN) return;
    atomic_fetch_add(&r->inflight, 1);
    if (r->slot == s && !atomic_load(&r->stop_req)) {
        const struct rec_xferi *x = (const struct rec_xferi *)arg;
        long res = x->result;
        if (res > 0 && x->buf) {
            unsigned long long n = (unsigned long long)res;
            if (n > x->frames) n = x->frames;
            const unsigned nch = r->nfiles * 2, srcch = r->srcch, pb = r->physbytes;
            const int fmt = (int)r->fmt;
            const unsigned long long mask = r->cap - 1;
            unsigned long long head = atomic_load_explicit(&r->head, memory_order_relaxed);
            unsigned long long tail = atomic_load_explicit(&r->tail, memory_order_acquire);
            if (n > r->cap - (head - tail)) {
                atomic_fetch_add_explicit(&r->drops, n, memory_order_relaxed);
            } else {
                const unsigned char *src = (const unsigned char *)x->buf;
                for (unsigned long long i = 0; i < n; i++, src += (size_t)srcch * pb) {
                    int32_t *dst = r->ring + ((head + i) & mask) * nch;
                    for (unsigned f = 0; f < r->nfiles; f++) {
                        unsigned c0 = r->pair[f] * 2;
                        dst[2 * f]     = rec_s32(src + (size_t)c0 * pb, fmt);
                        dst[2 * f + 1] = rec_s32(src + (size_t)(c0 + 1) * pb, fmt);
                    }
                }
                atomic_store_explicit(&r->head, head + n, memory_order_release);
            }
        }
    }
    atomic_fetch_sub(&r->inflight, 1);
}

/* stream went away or was reconfigured: stop gracefully, files stay valid */
static void rec_halt_for_stream(Slot *s)
{
    Rec *r = &g_rec;
    if (r->slot != s || atomic_load(&r->state) != REC_RUN || atomic_load(&r->stop_req)) return;
    int exp = REC_E_NONE;
    atomic_compare_exchange_strong(&r->err, &exp, REC_E_STREAM);
    atomic_store(&r->stop_req, 1);
}
static void rec_on_close(Slot *s)     { rec_halt_for_stream(s); }
static void rec_on_hw_params(Slot *s) { rec_halt_for_stream(s); }

/* ---- writer thread ------------------------------------------------- */
static void put_le16(unsigned char *p, unsigned v) { p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8); }
static void put_le32(unsigned char *p, uint32_t v)
{
    p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8);
    p[2] = (unsigned char)(v >> 16); p[3] = (unsigned char)(v >> 24);
}

static void rec_wav_header(unsigned char h[44], unsigned rate, unsigned long long frames)
{
    unsigned long long db = frames * REC_BPF;
    if (db > 0xFFFFFFD2ULL) db = 0xFFFFFFD2ULL;     /* header can't describe >4 GiB */
    db -= db % REC_BPF;
    memcpy(h, "RIFF", 4);  put_le32(h + 4, (uint32_t)(36 + db));
    memcpy(h + 8, "WAVEfmt ", 8);
    put_le32(h + 16, 16);  put_le16(h + 20, 1);   put_le16(h + 22, 2);
    put_le32(h + 24, rate); put_le32(h + 28, rate * REC_BPF);
    put_le16(h + 32, REC_BPF); put_le16(h + 34, 24);
    memcpy(h + 36, "data", 4); put_le32(h + 40, (uint32_t)db);
}

static int rec_fullwrite(int fd, const unsigned char *b, size_t n)
{
    while (n) {
        long w = syscall(SYS_write, fd, b, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        b += w; n -= (size_t)w;
    }
    return 0;
}

static void rec_hdr_update(Rec *r, unsigned long long frames, int sync)
{
    unsigned char h[44];
    rec_wav_header(h, r->rate, frames);
    for (unsigned f = 0; f < r->nfiles; f++) {
        if (syscall(SYS_pwrite64, r->fd[f], h, 44, 0) < 0) { /* best effort */ }
        if (sync) syscall(SYS_fdatasync, r->fd[f]);
    }
}

static void rec_msleep(long ms)
{
    struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

static void *rec_writer(void *unused)
{
    (void)unused;
    Rec *r = &g_rec;
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    const unsigned nf = r->nfiles, nch = nf * 2;
    const unsigned long long mask = r->cap - 1;
    const unsigned long long hdr_every = (unsigned long long)r->rate * 2;
    unsigned long long tail = 0, hdr_at = 0, written = 0;
    int werr = 0;

    for (;;) {
        unsigned long long head = atomic_load_explicit(&r->head, memory_order_acquire);
        unsigned long long avail = head - tail;
        if (!avail) {
            if (atomic_load(&r->stop_req) && atomic_load(&r->inflight) == 0) {
                if (atomic_load_explicit(&r->head, memory_order_acquire) == tail) break;
                continue;                       /* last block landed meanwhile */
            }
            rec_msleep(5);
            continue;
        }
        unsigned m = avail > REC_CHUNK ? REC_CHUNK : (unsigned)avail;
        for (unsigned f = 0; f < nf; f++) {
            unsigned char *o = r->obuf + (size_t)f * REC_CHUNK * REC_BPF;
            for (unsigned i = 0; i < m; i++, o += REC_BPF) {
                const int32_t *fr = r->ring + ((tail + i) & mask) * nch + 2 * f;
                int32_t l = fr[0] >> 8, rr = fr[1] >> 8;     /* 32 -> 24 bit */
                o[0] = (unsigned char)l;  o[1] = (unsigned char)(l >> 8);  o[2] = (unsigned char)(l >> 16);
                o[3] = (unsigned char)rr; o[4] = (unsigned char)(rr >> 8); o[5] = (unsigned char)(rr >> 16);
            }
            if (!werr &&
                rec_fullwrite(r->fd[f], r->obuf + (size_t)f * REC_CHUNK * REC_BPF,
                              (size_t)m * REC_BPF) < 0)
                werr = 1;
        }
        tail += m;
        atomic_store_explicit(&r->tail, tail, memory_order_release);
        if (werr) {
            atomic_store(&r->err, REC_E_WRITE);
            atomic_store(&r->stop_req, 1);      /* keep draining, stop the producer */
        } else {
            written += m;
            atomic_store_explicit(&r->written, written, memory_order_relaxed);
            if (written - hdr_at >= hdr_every) { rec_hdr_update(r, written, 1); hdr_at = written; }
        }
    }
    rec_hdr_update(r, written, 1);
    for (unsigned f = 0; f < nf; f++) real_close(r->fd[f]);
    atomic_store(&r->state, REC_IDLE);
    return NULL;
}

/* ---- control thread ------------------------------------------------ */
static int rec_fail(int code) { dbg("rec: start failed, code=%d\n", code); atomic_store(&g_rec.err, code); return 0; }

static int rec_start(int64_t p0, int64_t p1)
{
    Rec *r = &g_rec;
    init_syms();
    if (atomic_load(&r->state) != REC_IDLE) return 0;      /* busy: caller sees state */
    if (p0 < 0 || p0 > 14 || p1 > 14 || p1 == p0) return rec_fail(REC_E_PAIR);
    unsigned nf = (p1 >= 0) ? 2 : 1;

    Slot *s = pick_slot();
    if (!s || !s->playback || !s->channels || !s->rate ||
        atomic_load_explicit(&s->blocks, memory_order_relaxed) == 0)
        return rec_fail(REC_E_NOSTREAM);
    if (!s->physbytes || !rec_fmt_ok(s->fmt)) return rec_fail(REC_E_FORMAT);
    unsigned pair[2] = { (unsigned)p0, (unsigned)(p1 >= 0 ? p1 : 0) };
    for (unsigned f = 0; f < nf; f++)
        if (pair[f] * 2 + 1 >= s->channels) return rec_fail(REC_E_PAIR);

    /* ring: power-of-two frames, allocated here (control thread), reused,
     * never freed so a late audio-thread reader can't touch freed memory */
    const char *e = getenv("OXIE16_REC_RING_SECS");
    double secs = e ? strtod(e, NULL) : 16.0;
    if (!(secs >= 0.01) || secs > 120.0) secs = 16.0;
    unsigned long long cap = 4096;
    while (cap < (unsigned long long)(secs * s->rate)) cap <<= 1;
    size_t need = (size_t)(cap * nf * 2 * sizeof(int32_t));
    if (!r->ring || r->ring_alloc < need) {
        int32_t *nr = malloc(need);
        if (!nr) return rec_fail(REC_E_ALLOC);
        r->ring = nr;                       /* old ring (if any) intentionally leaked */
        r->ring_alloc = need;
    }

    const char *dir = getenv("OXIE16_REC_DIR");
    if (!dir || !*dir) dir = "/data/tmp";
    mkdir(dir, 0755);
    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    int opened = 0;
    for (unsigned f = 0; f < nf; f++) {
        snprintf(r->path[f], sizeof r->path[f],
                 "%s/oxie16_%04d%02d%02d-%02d%02d%02d_ch%02u-%02u.wav", dir,
                 tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min,
                 tm.tm_sec, pair[f] * 2, pair[f] * 2 + 1);
        r->fd[f] = real_open(r->path[f], O_WRONLY | O_CREAT | O_EXCL, 0644);
        if (r->fd[f] < 0) {
            for (int k = 0; k < opened; k++) real_close(r->fd[k]);
            return rec_fail(REC_E_OPEN);
        }
        opened++;
    }
    unsigned char h[44];
    rec_wav_header(h, s->rate, 0);
    for (unsigned f = 0; f < nf; f++)
        if (rec_fullwrite(r->fd[f], h, 44) < 0) {
            for (unsigned k = 0; k < nf; k++) real_close(r->fd[k]);
            return rec_fail(REC_E_OPEN);
        }

    r->slot = s; r->nfiles = nf;
    r->pair[0] = pair[0]; r->pair[1] = pair[1];
    r->rate = s->rate; r->srcch = s->channels; r->fmt = (unsigned)s->fmt;
    r->physbytes = s->physbytes; r->cap = cap;
    atomic_store(&r->head, 0); atomic_store(&r->tail, 0);
    atomic_store(&r->drops, 0); atomic_store(&r->written, 0);
    atomic_store(&r->err, REC_E_NONE);
    atomic_store(&r->stop_req, 0);
    atomic_store(&r->state, REC_RUN);        /* publishes everything above */

    pthread_t th;
    pthread_attr_t at;
    pthread_attr_init(&at);
    pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
    int rc = pthread_create(&th, &at, rec_writer, NULL);
    pthread_attr_destroy(&at);
    if (rc != 0) {
        atomic_store(&r->stop_req, 1);
        while (atomic_load(&r->inflight)) rec_msleep(1);
        for (unsigned f = 0; f < nf; f++) real_close(r->fd[f]);
        atomic_store(&r->state, REC_IDLE);
        return rec_fail(REC_E_THREAD);
    }
    return 1;
}

static void rec_stop(void)
{
    if (atomic_load(&g_rec.state) == REC_RUN) atomic_store(&g_rec.stop_req, 1);
}

/* ---- Lua bridge ---------------------------------------------------- */
/* Read n integer-or-float argument slots (same validated frame walk as
 * out_nums). Floats are truncated to integers. */
static int in_nums(const void *L, int nargs, int64_t *vals)
{
    struct lx_state s;
    unsigned char *func;
    memset(&s, 0, sizeof s);
    if (!peek(&s, L, sizeof s) || s.tt != LX_THREAD) return 0;
    if (!peek(&func, s.ci, sizeof func)) return 0;
    if (s.top - func != 16 * (nargs + 1)) return 0;
    for (int i = 0; i < nargs; i++) {
        struct lx_value v;
        if (!peek(&v, func + 16 * (i + 1), sizeof v)) return 0;
        if (v.tt != LX_TNUMINT && v.tt != LX_TNUMFLT) return 0;
        /* Integer or float? Decided by the BITS, not the tag byte: Lua 5.3 and
         * 5.4 number their int/float variants the other way round (0x13/0x03 vs
         * 0x03/0x13) and the MPC's version is not certain. A float argument has
         * a normal exponent; our integer args (small, or small negative) have
         * exponent field 0 or 0x7FF when viewed as a double. */
        uint64_t bits;
        memcpy(&bits, &v.gc, 8);
        unsigned ex = (unsigned)((bits >> 52) & 0x7FF);
        if (ex == 0 || ex == 0x7FF) {
            vals[i] = (int64_t)bits;
        } else {
            double d;
            memcpy(&d, &bits, 8);
            vals[i] = (int64_t)d;
        }
    }
    return 1;
}

/* rec(cmd, pairA, pairB, 0, 0) -> state, secs, kib, drops, err   (5 int slots)
 *   cmd 0 = status only, 1 = start, 2 = stop
 *   pairA = first stereo pair (device channels 2p/2p+1), pairB = second pair
 *   or -1 for none. Ignored for cmd 0/2.
 *   state: 0 idle, 1 recording, 2 finalizing. secs/kib/drops describe the
 *   running or most recent recording. err: see REC_E_* (0 = ok). */
int oxie16_rec(const void *L)
{
    int64_t a[5];
    if (!in_nums(L, 5, a)) return 0;
    if (a[0] == 1) rec_start(a[1], a[2]);
    else if (a[0] == 2) rec_stop();

    Rec *r = &g_rec;
    if (a[0] != 0) dbg("rec: cmd=%ld a1=%ld a2=%ld a3=%ld a4=%ld state=%d\n", (long)a[0], (long)a[1],
                       (long)a[2], (long)a[3], (long)a[4], atomic_load(&r->state));
    int st = atomic_load(&r->state);
    if (st == REC_RUN && atomic_load(&r->stop_req)) st = REC_FIN;
    unsigned long long w = atomic_load_explicit(&r->written, memory_order_relaxed);
    int64_t v[5] = { st, 0, 0, 0, atomic_load(&r->err) };
    if (r->rate) v[1] = (int64_t)(w / r->rate);
    v[2] = (int64_t)(w * REC_BPF * (r->nfiles ? r->nfiles : 1) / 1024);
    v[3] = (int64_t)atomic_load_explicit(&r->drops, memory_order_relaxed);
    if (a[0] != 0) dbg("rec: -> state=%d secs=%ld drops=%ld err=%d\n", st, (long)v[1], (long)v[3], (int)v[4]);
    return out_nums(L, 5, v) ? 5 : 0;
}

#endif /* OXIE16_REC_H */