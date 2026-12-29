/*
 * oxie16_rec.h - stage 1 recorder for the live-output-recorder tap.
 *
 * Included by oxie16_meter.c right before the interposers (see the 5 hooks
 * listed in README-rec.txt). Records the live playback stream to 24-bit
 * FLAC files, one stereo file per output pair. Out 1/2 has its file from the
 * start; another pair gets one with its first block that is not silent
 * (REC_SIGNAL), with silence in front of it, so all files start together and
 * have the same length.
 *
 * Threading model:
 *  - audio thread (inside the WRITEI ioctl wrapper, AFTER the real ioctl
 *    returned): rec_after_writei() converts all channel pairs to
 *    left-justified int32 and copies them into a preallocated lock-free
 *    SPSC ring. No malloc, no file I/O, no logging, no locks.
 *  - writer thread (detached, nice +10): drains the ring, converts to
 *    24-bit packed, writes with raw syscalls (bypasses every libc wrapper,
 *    including the sidekick add-in's), refreshes the FLAC header every ~2 s
 *    of audio, finalizes on stop.
 *  - control thread (the Lua caller, or the one of oxie16_button.h): rec_start() / rec_stop() / status via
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
 *      OXIE16_REC_RING_SECS ring length in seconds (default 8)
 */
#ifndef OXIE16_REC_H
#define OXIE16_REC_H

#include <pthread.h>
#include <time.h>
#include <errno.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include "oxie16_flac.h"

#define REC_MAXFILES (MAXCH / 2)
#define REC_SIGNAL   8                /* of 2^23, -120 dBFS: below it a pair counts as silent */
#define REC_USB      24               /* channels of the USB outputs, after those of the jacks */
#define REC_CHUNK    FLAC_BS          /* frames per writer/encoder iteration */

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
    /* FLAC encoding state (writer thread only) */
    flac_work    flw;
    int32_t     *facc;                       /* malloc'd: [nfiles*2*FLAC_BS] int32 */
    unsigned     faccn;
    unsigned     fl_frameno[REC_MAXFILES];
    unsigned     fl_min[REC_MAXFILES], fl_max[REC_MAXFILES];
    uint64_t     fbytes[REC_MAXFILES];
    char         project[128];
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
    case OX_FMT_S24_LE:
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

static void rec_sanitize(char *s)
{
    for (char *p = s; *p; ++p)
        if (*p == '/' || *p == '\\' || *p == ':' || *p == '*' ||
            *p == '?' || *p == '"'  || *p == '<' || *p == '>' || *p == '|')
            *p = '_';
    size_t len = strlen(s);
    while (len > 0 && s[len - 1] == ' ') s[--len] = '\0';
}

static void rec_read_names(Rec *r, const char *dir)
{
    r->project[0] = '\0';
    char path[320];
    snprintf(path, sizeof path, "%s/.oxie16_names", dir);
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[256];
    while (fgets(line, (int)sizeof line, f)) {
        char *nl = strchr(line, '\n'); if (nl) *nl = '\0';
        nl = strchr(line, '\r'); if (nl) *nl = '\0';
        if (strncmp(line, "project=", 8) == 0) {
            snprintf(r->project, sizeof r->project, "%s", line + 8);
            rec_sanitize(r->project);
        }
    }
    fclose(f);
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

/* ---- writer thread (FLAC) ------------------------------------------ */
static int rec_fullwrite(int fd, const void *b, size_t n)
{
    const unsigned char *p = (const unsigned char *)b;
    while (n) {
        long w = syscall(SYS_write, fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w; n -= (size_t)w;
    }
    return 0;
}

static inline int32_t rec_to24(int32_t v) { return v >> 8; }

static void rec_flush_flac(Rec *r, unsigned f, unsigned n, int *werr)
{
    int32_t *base = r->facc + (size_t)f * 2 * FLAC_BS;
    int32_t *L = base, *R = base + FLAC_BS;
    size_t sz = fl_encode_frame(&r->flw, L, R, n, r->rate, r->fl_frameno[f]++);
    if (!*werr && rec_fullwrite(r->fd[f], r->flw.out, sz) < 0) *werr = 1;
    if (sz < r->fl_min[f]) r->fl_min[f] = (unsigned)sz;
    if (sz > r->fl_max[f]) r->fl_max[f] = (unsigned)sz;
    r->fbytes[f] += sz;
}

/* the file of a pair: header, then as many silent blocks as the others already have */
static int rec_open_pair(Rec *r, unsigned f, unsigned blocks)
{
    unsigned char b[4096];
    r->fl_frameno[f] = blocks; r->fl_min[f] = ~0u; r->fl_max[f] = 0; r->fbytes[f] = 0;
    int fd = real_open(r->path[f], O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) return 0;
    fl_streaminfo(b, r->rate, FLAC_BS, FLAC_BS, 0, 0, 0);
    size_t n = 42;
    for (unsigned i = 0; i < blocks; i++) {
        size_t k = fl_silence(b + n, r->rate, i);
        if (k < r->fl_min[f]) r->fl_min[f] = (unsigned)k;
        if (k > r->fl_max[f]) r->fl_max[f] = (unsigned)k;
        r->fbytes[f] += k; n += k;
        if (n > sizeof b - FL_SILENCE_MAX) { if (rec_fullwrite(fd, b, n) < 0) { real_close(fd); return 0; } n = 0; }
    }
    if (rec_fullwrite(fd, b, n) < 0) { real_close(fd); return 0; }
    r->fd[f] = fd;
    return 1;
}

static int rec_silent(const Rec *r, unsigned f, unsigned n)
{
    const int32_t *b = r->facc + (size_t)f * 2 * FLAC_BS;
    for (unsigned i = 0; i < n; i++)
        if (b[i] >= REC_SIGNAL || b[i] <= -REC_SIGNAL || b[FLAC_BS + i] >= REC_SIGNAL || b[FLAC_BS + i] <= -REC_SIGNAL) return 0;
    return 1;
}

/* one block of every pair; `blocks` = blocks before it */
static void rec_flush_all(Rec *r, unsigned n, unsigned blocks, int *werr)
{
    for (unsigned f = 0; f < r->nfiles; f++) {
        if (r->fd[f] < 0) {
            if (*werr || rec_silent(r, f, n)) continue;
            if (!rec_open_pair(r, f, blocks)) { *werr = 1; continue; }
        }
        rec_flush_flac(r, f, n, werr);
    }
}

static void rec_hdr_update(Rec *r, unsigned long long frames, int sync)
{
    unsigned char h[42];
    for (unsigned f = 0; f < r->nfiles; f++) {
        if (r->fd[f] < 0) continue;
        fl_streaminfo(h, r->rate,
                      r->fl_min[f] == ~0u ? FLAC_BS : (r->fl_min[f] < 16 ? 16 : r->fl_min[f]),
                      r->fl_max[f] ? r->fl_max[f] : FLAC_BS,
                      0, 0, frames);
        if (syscall(SYS_pwrite64, r->fd[f], h, 42, 0) < 0) { /* best effort */ }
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
    unsigned blocks = 0;
    int werr = 0;
    r->faccn = 0;

    for (;;) {
        unsigned long long head = atomic_load_explicit(&r->head, memory_order_acquire);
        unsigned long long avail = head - tail;
        if (!avail) {
            if (atomic_load(&r->stop_req) && atomic_load(&r->inflight) == 0) {
                if (atomic_load_explicit(&r->head, memory_order_acquire) == tail) break;
                continue;
            }
            rec_msleep(5);
            continue;
        }
        unsigned m = avail > REC_CHUNK ? REC_CHUNK : (unsigned)avail;
        for (unsigned i = 0; i < m; i++) {
            const int32_t *src = r->ring + ((tail + i) & mask) * nch;
            for (unsigned f = 0; f < nf; f++) {
                int32_t *base = r->facc + (size_t)f * 2 * FLAC_BS;
                base[r->faccn]            = rec_to24(src[2 * f]);
                base[FLAC_BS + r->faccn]  = rec_to24(src[2 * f + 1]);
            }
            if (++r->faccn >= FLAC_BS) {
                rec_flush_all(r, FLAC_BS, blocks++, &werr);
                r->faccn = 0;
            }
        }
        tail += m;
        atomic_store_explicit(&r->tail, tail, memory_order_release);
        if (werr) {
            atomic_store(&r->err, REC_E_WRITE);
            atomic_store(&r->stop_req, 1);
        } else {
            written += m;
            atomic_store_explicit(&r->written, written, memory_order_relaxed);
            if (written - hdr_at >= hdr_every) { rec_hdr_update(r, written, 1); hdr_at = written; }
        }
    }
    if (r->faccn > 0) {
        rec_flush_all(r, r->faccn, blocks, &werr);
        r->faccn = 0;
    }
    rec_hdr_update(r, written, 1);
    for (unsigned f = 0; f < nf; f++) if (r->fd[f] >= 0) { real_close(r->fd[f]); r->fd[f] = -1; }
    free(r->facc); r->facc = NULL;
    atomic_store(&r->state, REC_IDLE);
    return NULL;
}

/* ---- control thread ------------------------------------------------ */
static int rec_fail(int code) { dbg("rec: start failed, code=%d\n", code); atomic_store(&g_rec.err, code); return 0; }

static int rec_begin(int64_t p0, int64_t p1)
{
    Rec *r = &g_rec;
    init_syms();
    if (atomic_load(&r->state) != REC_IDLE) return 0;

    Slot *s = pick_slot();
    if (!s || !s->playback || !s->channels || !s->rate ||
        atomic_load_explicit(&s->blocks, memory_order_relaxed) == 0)
        return rec_fail(REC_E_NOSTREAM);
    if (!s->physbytes || !rec_fmt_ok(s->fmt)) return rec_fail(REC_E_FORMAT);

    unsigned nf = s->channels / 2;
    if (nf > REC_MAXFILES) nf = REC_MAXFILES;
    if (nf == 0) return rec_fail(REC_E_PAIR);
    unsigned pair[REC_MAXFILES];
    for (unsigned f = 0; f < nf; f++) pair[f] = f;

    (void)p0; (void)p1;

    const char *e = getenv("OXIE16_REC_RING_SECS");
    double secs = e ? strtod(e, NULL) : 8.0;
    if (!(secs >= 0.01) || secs > 120.0) secs = 8.0;
    unsigned long long cap = 4096;
    while (cap < (unsigned long long)(secs * s->rate)) cap <<= 1;
    size_t need = (size_t)(cap * nf * 2 * sizeof(int32_t));
    if (!r->ring || r->ring_alloc < need) {
        int32_t *nr = malloc(need);
        if (!nr) return rec_fail(REC_E_ALLOC);
        r->ring = nr;
        r->ring_alloc = need;
    }

    /* FLAC accumulation buffer */
    size_t acc_need = (size_t)nf * 2 * FLAC_BS * sizeof(int32_t);
    r->facc = (int32_t *)malloc(acc_need);
    if (!r->facc) return rec_fail(REC_E_ALLOC);

    const char *dir = getenv("OXIE16_REC_DIR");
    if (!dir || !*dir) dir = "/nvme/MPC Documents/Recordings";
    { char tmp[320]; snprintf(tmp, sizeof tmp, "%s", dir);
      for (char *p = tmp + 1; *p; ++p)
          if (*p == '/') { *p = '\0'; mkdir(tmp, 0755); *p = '/'; }
      mkdir(tmp, 0755); }
    rec_read_names(r, dir);

    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    char stamp[32];
    snprintf(stamp, sizeof stamp, "%04d%02d%02d-%02d%02d%02d",
             tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             tm.tm_hour, tm.tm_min, tm.tm_sec);

    /* The last 24 channels are USB, which the MPC counts from 1 again. Live III: 30 channels, Out 1-6 and USB 1-24. */
    const unsigned jacks = s->channels > REC_USB ? (s->channels - REC_USB) / 2 : nf;
    r->slot = s; r->nfiles = nf;
    for (unsigned f = 0; f < nf; f++) {
        r->pair[f] = pair[f];
        r->fd[f] = -1; r->fbytes[f] = 0;
        const int usb = pair[f] >= jacks;
        const unsigned no = 2 * (usb ? pair[f] - jacks : pair[f]) + 1;
        snprintf(r->path[f], sizeof r->path[f], "%s/%s_%s%s%s%u-%u.flac", dir, stamp,
                 r->project, r->project[0] ? "_" : "", usb ? "usb" : "out", no, no + 1);
    }
    r->rate = s->rate; r->srcch = s->channels; r->fmt = (unsigned)s->fmt;
    r->physbytes = s->physbytes; r->cap = cap;
    if (!rec_open_pair(r, 0, 0)) {
        free(r->facc); r->facc = NULL;
        return rec_fail(REC_E_OPEN);
    }
    atomic_store(&r->head, 0); atomic_store(&r->tail, 0);
    atomic_store(&r->drops, 0); atomic_store(&r->written, 0);
    atomic_store(&r->err, REC_E_NONE);
    atomic_store(&r->stop_req, 0);
    atomic_store(&r->state, REC_RUN);

    pthread_t th;
    pthread_attr_t at;
    pthread_attr_init(&at);
    pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
    int rc = pthread_create(&th, &at, rec_writer, NULL);
    pthread_attr_destroy(&at);
    if (rc != 0) {
        atomic_store(&r->stop_req, 1);
        while (atomic_load(&r->inflight)) rec_msleep(1);
        real_close(r->fd[0]); r->fd[0] = -1;
        free(r->facc); r->facc = NULL;
        atomic_store(&r->state, REC_IDLE);
        return rec_fail(REC_E_THREAD);
    }
    return 1;
}

/* a script and the button may ask at the same time */
static void rec_started(void);                       /* oxie16_button.h */
static int rec_start(int64_t p0, int64_t p1)
{
    static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&one);
    int ok = rec_begin(p0, p1);
    pthread_mutex_unlock(&one);
    if (ok) rec_started();
    return ok;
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
 *   pairA/pairB ignored (every output pair that plays is recorded).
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
    { uint64_t tb = 0; for (unsigned f = 0; f < r->nfiles; f++) tb += r->fbytes[f]; v[2] = (int64_t)(tb / 1024); }
    v[3] = (int64_t)atomic_load_explicit(&r->drops, memory_order_relaxed);
    if (a[0] != 0) dbg("rec: -> state=%d secs=%ld drops=%ld err=%d\n", st, (long)v[1], (long)v[3], (int)v[4]);
    return out_nums(L, 5, v) ? 5 : 0;
}

#endif /* OXIE16_REC_H */