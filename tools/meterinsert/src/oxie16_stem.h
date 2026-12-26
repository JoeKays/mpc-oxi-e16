// oxie16_stem.h - per-track stem recorder for OXIE16Meter.cpp (header only).
//
// Records the stereo input of every selected meter instance (one file per
// instance) with SAMPLE-ALIGNED starts, independent of the transport.
//
// Why epochs: on the device (diag captures 18.12.2026, 10 instances, 5 worker
// threads, 44.1 kHz / 128 frames) transport.samplePos is frozen at 0 while
// stopped, quantised and looping while playing, so it cannot align anything.
// What does hold in BOTH states: every instance is called exactly once per host
// cycle and no call of cycle n+1 starts before every call of cycle n has begun
// (measured: next cycle starts >= 1.3 ms after the last call of the previous
// one, intra-cycle spread <= 0.53 ms of a 2.9 ms period). So a cycle boundary is
// simply "an instance shows up again": epoch_enter() keeps a 16-bit "seen in
// this cycle" mask next to a cycle counter in ONE 64-bit atomic. Every
// instance gets the same epoch number for the same host cycle.
//   * start: the control thread arms the instances with start_ep = epoch + 4;
//     each instance begins at its first block with epoch >= start_ep, so all
//     files start in the same cycle.
//   * stop: same idea with stop_ep.
//   * gaps: an instance that is skipped by the host (for example, a manually
//     bypassed insert) or whose block was dropped (ring full) shows an epoch
//     jump; the producer then records a GAP (frames to insert, position in the
//     ring) and the writer emits that many zero frames at the right place, so
//     all files keep the same timeline and the same length.
//
// Threads: producer = the host's audio worker (an instance may migrate between
// workers, but never runs concurrently with itself); writer = one detached
// thread alive only while something records; control = the Lua caller.
// The producer never allocates, locks or does I/O.
#ifndef OXIE16_STEM_H
#define OXIE16_STEM_H

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <ctime>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include "oxie16_flac.h"

namespace stem {

constexpr int      kMax       = 32;          // == kMaxMeterInstances
constexpr unsigned kChunk     = FLAC_BS;     // writer granularity, frames
constexpr int      kGapSlots  = 64;

enum State { IDLE = 0, ARMED = 1, REC = 2, DRAIN = 3 };
enum Fmt   { F_FLOAT = 0, F_PCM24 = 1, F_FLAC = 2 };
enum Err   { E_NONE = 0, E_NOINST = 1, E_FILE = 2, E_ALLOC = 3, E_THREAD = 4, E_WRITE = 5, E_BUSY = 6, E_FMT = 7 };

struct Gap { uint64_t at; uint64_t frames; };

struct Inst
{
    std::atomic<int>      state{IDLE};
    std::atomic<int>      inflight{0};
    std::atomic<int64_t>  start_ep{0};
    std::atomic<int64_t>  stop_ep{INT64_MAX};
    // producer-only
    int64_t               next_ep = 0;
    int                   last_frames = 128;
    uint32_t              rate = 0;
    // ring (frames, interleaved L/R float); allocated on the control thread, never freed
    float*                ring = nullptr;
    size_t                ring_alloc = 0;      // bytes
    uint64_t              cap = 0;             // frames, power of two
    std::atomic<uint64_t> head{0}, tail{0};
    Gap                   gaps[kGapSlots];
    std::atomic<uint32_t> ghead{0}, gtail{0};
    // counters
    std::atomic<uint64_t> gapframes{0};        // silence inserted (host skips + dropped blocks)
    std::atomic<uint64_t> frames_done{0};      // frames in the file (incl. gap fill)
    std::atomic<uint64_t> bytes{0};
    std::atomic<int64_t>  last_block_ns{0};
    // naming / writer-only
    int                   fmt = F_FLOAT;
    char                  label[24] = {0};     // "trk03", "sub1", "ret2", "inst57"
    char                  stamp[24] = {0};
    char                  path[360] = {0};
    int                   fd = -1;
    uint32_t              fl_frameno = 0, fl_min = ~0u, fl_max = 0;
    int32_t*              acc = nullptr;       // [2][kChunk] for PCM24 / FLAC
    unsigned              accn = 0;
    float*                fbuf = nullptr;      // kChunk*2 floats (float WAV) 
    uint8_t*              pbuf = nullptr;      // kChunk*6 bytes (PCM24)
};

inline Inst                g_inst[kMax];
inline std::atomic<uint64_t> g_epoch{0};       // epoch << 16 | seen-mask
inline std::atomic<int>    g_err{0};
inline std::atomic<int>    g_writer{0};        // writer thread alive
#ifndef OXIE16_STEM_DEFAULT_DIR
#define OXIE16_STEM_DEFAULT_DIR "/nvme/MPC Documents/Recordings"
#endif
inline char                g_dir[256] = OXIE16_STEM_DEFAULT_DIR;
inline char                g_project[128] = {0};
constexpr int              kMaxSlots = 140;   // 128 normal + 8 submix + 4 return
inline char                g_slotname[kMaxSlots][64] = {{0}};
inline flac_work           g_flw;

// --------------------------------------------------------------------- epochs
inline int64_t epoch_enter(int idx)
{
    const uint64_t bit = 1ull << idx;
    uint64_t cur = g_epoch.load(std::memory_order_relaxed), nw;
    do {
        nw = (cur & bit) ? ((((cur >> 32) + 1) << 32) | bit) : (cur | bit);
    } while (!g_epoch.compare_exchange_weak(cur, nw));
    return (int64_t)(nw >> 32);
}
inline int64_t epoch_now() { return (int64_t)(g_epoch.load() >> 32); }

inline int64_t mono_ns()
{
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

// ------------------------------------------------------------ producer (audio)
inline void push_gap(Inst& s, uint64_t at, uint64_t frames)
{
    const uint32_t gh = s.ghead.load(std::memory_order_relaxed), gt = s.gtail.load(std::memory_order_acquire);
    if (gh - gt >= (uint32_t)kGapSlots) return;         // overflow: the timeline shifts by `frames` (counted in gapframes anyway)
    s.gaps[gh % kGapSlots] = { at, frames };
    s.ghead.store(gh + 1, std::memory_order_release);
}

inline void on_block(int idx, int64_t ep, const float* L, const float* R, int n, double rate)
{
    Inst& s = g_inst[idx];
    int st = s.state.load();
    if (st != ARMED && st != REC) return;
    s.inflight.fetch_add(1);
    st = s.state.load();                                  // re-read after announcing ourselves
    if (st == ARMED && ep >= s.start_ep.load(std::memory_order_relaxed))
    {
        s.rate = (uint32_t)(rate + 0.5);
        s.next_ep = s.start_ep.load(std::memory_order_relaxed);   // missed cycles before our first call become a leading gap
        s.last_frames = n;
        int exp = ARMED;
        if (s.state.compare_exchange_strong(exp, REC)) st = REC;
    }
    if (st == REC)
    {
        if (ep >= s.stop_ep.load(std::memory_order_relaxed))
        {
            const int64_t sep = s.stop_ep.load(std::memory_order_relaxed);
            if (s.next_ep < sep)                           // skipped cycles right before the stop: keep the length equal
            {
                const uint64_t fill = (uint64_t)(sep - s.next_ep) * (uint64_t)s.last_frames;
                push_gap(s, s.head.load(std::memory_order_relaxed), fill);
                s.gapframes.fetch_add(fill, std::memory_order_relaxed);
                s.next_ep = sep;
            }
            int exp = REC;
            s.state.compare_exchange_strong(exp, DRAIN);  // writer finalises after draining
        }
        else if (n > 0 && L != nullptr && R != nullptr)
        {
            const uint64_t head = s.head.load(std::memory_order_relaxed);
            const uint64_t tail = s.tail.load(std::memory_order_acquire);
            if ((uint64_t)n > s.cap - (head - tail))
            {
                // ring full: drop this block; the epoch jump at the next block becomes a gap
                s.last_block_ns.store(mono_ns(), std::memory_order_relaxed);
            }
            else
            {
                if (ep > s.next_ep)
                {
                    const uint64_t fill = (uint64_t)(ep - s.next_ep) * (uint64_t)s.last_frames;
                    push_gap(s, head, fill);
                    s.gapframes.fetch_add(fill, std::memory_order_relaxed);
                }
                const uint64_t mask = s.cap - 1;
                for (int i = 0; i < n; ++i)
                {
                    float* d = s.ring + ((head + (uint64_t)i) & mask) * 2;
                    d[0] = L[i]; d[1] = R[i];
                }
                s.head.store(head + (uint64_t)n, std::memory_order_release);
                s.next_ep = ep + 1;
                s.last_frames = n;
                s.last_block_ns.store(mono_ns(), std::memory_order_relaxed);
            }
        }
    }
    s.inflight.fetch_sub(1);
}

// instance destroyed while recording (track deleted / project closed): finish gracefully
inline void on_destroy(int idx)
{
    Inst& s = g_inst[idx];
    int exp = REC;
    if (s.state.compare_exchange_strong(exp, DRAIN)) { while (s.inflight.load() != 0) usleep(200); }
    exp = ARMED;
    s.state.compare_exchange_strong(exp, IDLE);
}

// ----------------------------------------------------------------- file sinks
inline void put_le16(uint8_t* p, unsigned v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
inline void put_le32(uint8_t* p, uint32_t v) { for (int i = 0; i < 4; ++i) p[i] = (uint8_t)(v >> (8 * i)); }

// float WAV needs a fact chunk: 12 + (8+16) + (8+4) + 8 = 56 byte header
inline size_t wav_header(uint8_t* h, int fmt, uint32_t rate, uint64_t frames)
{
    const unsigned bytesPer = fmt == F_FLOAT ? 8 : 6, bits = fmt == F_FLOAT ? 32 : 24;
    uint64_t db = frames * bytesPer;
    if (db > 0xFFFFFF00ull) db = 0xFFFFFF00ull - (0xFFFFFF00ull % bytesPer);
    size_t n = 0;
    memcpy(h + n, "RIFF", 4); n += 4;
    const size_t riffAt = n; n += 4;
    memcpy(h + n, "WAVEfmt ", 8); n += 8;
    put_le32(h + n, 16); n += 4;
    put_le16(h + n, fmt == F_FLOAT ? 3 : 1); n += 2;
    put_le16(h + n, 2); n += 2;
    put_le32(h + n, rate); n += 4;
    put_le32(h + n, rate * bytesPer); n += 4;
    put_le16(h + n, bytesPer); n += 2;
    put_le16(h + n, bits); n += 2;
    if (fmt == F_FLOAT) { memcpy(h + n, "fact", 4); n += 4; put_le32(h + n, 4); n += 4; put_le32(h + n, (uint32_t)frames); n += 4; }
    memcpy(h + n, "data", 4); n += 4;
    put_le32(h + n, (uint32_t)db); n += 4;
    put_le32(h + riffAt, (uint32_t)(n - 8 + db));
    return n;
}

inline int fullwrite(int fd, const void* b, size_t n)
{
    const uint8_t* p = (const uint8_t*)b;
    while (n)
    {
        long w = syscall(SYS_write, fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w; n -= (size_t)w;
    }
    return 0;
}

inline int32_t to24(float x)
{
    if (!(x == x)) return 0;
    double d = (double)x * 8388608.0;
    if (d >= 8388607.0) return 8388607;
    if (d <= -8388608.0) return -8388608;
    return (int32_t)d;
}

inline void sink_header(Inst& s, uint64_t frames, bool sync)
{
    uint8_t h[64];
    if (s.fmt == F_FLAC)
    {
        fl_streaminfo(h, s.rate, frames >= FLAC_BS ? FLAC_BS : (frames < 16 ? 16 : (unsigned)frames),
                      frames >= FLAC_BS ? FLAC_BS : (frames < 16 ? 16 : (unsigned)frames),
                      s.fl_min == ~0u ? 0 : s.fl_min, s.fl_max, frames);
        if (syscall(SYS_pwrite64, s.fd, h, 42, 0) < 0) {}
    }
    else
    {
        const size_t n = wav_header(h, s.fmt, s.rate, frames);
        if (syscall(SYS_pwrite64, s.fd, h, n, 0) < 0) {}
    }
    if (sync) syscall(SYS_fdatasync, s.fd);
}

inline bool sink_open(Inst& s)
{
    const char* ext = s.fmt == F_FLAC ? "flac" : "wav";
    if (g_project[0])
        snprintf(s.path, sizeof s.path, "%s/%s_%s_%s.%s", g_dir, s.stamp, g_project, s.label, ext);
    else
        snprintf(s.path, sizeof s.path, "%s/%s_%s.%s", g_dir, s.stamp, s.label, ext);
    s.fd = open(s.path, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (s.fd < 0) return false;
    s.fl_frameno = 0; s.fl_min = ~0u; s.fl_max = 0; s.accn = 0;
    s.acc  = (int32_t*)malloc(sizeof(int32_t) * 2 * kChunk);
    s.fbuf = (float*)malloc(sizeof(float) * 2 * kChunk);
    s.pbuf = (uint8_t*)malloc(kChunk * 6);
    if (!s.acc || !s.fbuf || !s.pbuf) return false;
    uint8_t h[64];
    size_t n;
    if (s.fmt == F_FLAC) { fl_streaminfo(h, s.rate, FLAC_BS, FLAC_BS, 0, 0, 0); n = 42; }
    else n = wav_header(h, s.fmt, s.rate, 0);
    return fullwrite(s.fd, h, n) == 0;
}

// consume `n` frames (interleaved float or zeros when src == nullptr)
inline bool sink_put(Inst& s, const float* src, unsigned n)
{
    if (s.fmt == F_FLOAT)
    {
        if (src) { if (fullwrite(s.fd, src, (size_t)n * 8) < 0) return false; }
        else { memset(s.fbuf, 0, (size_t)n * 8); if (fullwrite(s.fd, s.fbuf, (size_t)n * 8) < 0) return false; }
        s.bytes.fetch_add((uint64_t)n * 8, std::memory_order_relaxed);
        s.frames_done.fetch_add(n, std::memory_order_relaxed);
        return true;
    }
    if (s.fmt == F_PCM24)
    {
        for (unsigned i = 0; i < n; ++i)
        {
            const int32_t l = src ? to24(src[2 * i]) : 0, r = src ? to24(src[2 * i + 1]) : 0;
            uint8_t* o = s.pbuf + (size_t)i * 6;
            o[0] = (uint8_t)l; o[1] = (uint8_t)(l >> 8); o[2] = (uint8_t)(l >> 16);
            o[3] = (uint8_t)r; o[4] = (uint8_t)(r >> 8); o[5] = (uint8_t)(r >> 16);
        }
        if (fullwrite(s.fd, s.pbuf, (size_t)n * 6) < 0) return false;
        s.bytes.fetch_add((uint64_t)n * 6, std::memory_order_relaxed);
        s.frames_done.fetch_add(n, std::memory_order_relaxed);
        return true;
    }
    // FLAC: accumulate 4096-frame blocks
    int32_t* L = s.acc; int32_t* R = s.acc + kChunk;
    for (unsigned i = 0; i < n; ++i)
    {
        L[s.accn] = src ? to24(src[2 * i]) : 0;
        R[s.accn] = src ? to24(src[2 * i + 1]) : 0;
        if (++s.accn == kChunk)
        {
            const size_t sz = fl_encode_frame(&g_flw, L, R, kChunk, s.rate, s.fl_frameno++);
            if (fullwrite(s.fd, g_flw.out, sz) < 0) return false;
            if (sz < s.fl_min) s.fl_min = (unsigned)sz;
            if (sz > s.fl_max) s.fl_max = (unsigned)sz;
            s.bytes.fetch_add(sz, std::memory_order_relaxed);
            s.accn = 0;
        }
    }
    s.frames_done.fetch_add(n, std::memory_order_relaxed);
    return true;
}

inline bool sink_flush_tail(Inst& s)
{
    if (s.fmt != F_FLAC || s.accn == 0) return true;
    const size_t sz = fl_encode_frame(&g_flw, s.acc, s.acc + kChunk, s.accn, s.rate, s.fl_frameno++);
    s.accn = 0;
    if (sz < s.fl_min) s.fl_min = (unsigned)sz;
    if (sz > s.fl_max) s.fl_max = (unsigned)sz;
    s.bytes.fetch_add(sz, std::memory_order_relaxed);
    return fullwrite(s.fd, g_flw.out, sz) == 0;
}

inline void sink_close(Inst& s)
{
    if (s.fd >= 0)
    {
        sink_flush_tail(s);
        sink_header(s, s.frames_done.load(), true);
        close(s.fd);
        s.fd = -1;
    }
    free(s.acc);  s.acc = nullptr;
    free(s.fbuf); s.fbuf = nullptr;
    free(s.pbuf); s.pbuf = nullptr;
}

// ----------------------------------------------------------------- writer thread
// returns true if it moved any data
inline bool drain(Inst& s, bool& werr)
{
    bool did = false;
    uint64_t tail = s.tail.load(std::memory_order_relaxed);
    for (;;)
    {
        const uint64_t head = s.head.load(std::memory_order_acquire);
        // pending gap exactly at our read position: emit the silence first
        const uint32_t gt = s.gtail.load(std::memory_order_relaxed);
        if (gt != s.ghead.load(std::memory_order_acquire) && s.gaps[gt % kGapSlots].at == tail)
        {
            Gap& g = s.gaps[gt % kGapSlots];
            const unsigned m = g.frames > kChunk ? kChunk : (unsigned)g.frames;
            if (!werr && !sink_put(s, nullptr, m)) { werr = true; g_err.store(E_WRITE); }
            g.frames -= m;
            if (g.frames == 0) s.gtail.store(gt + 1, std::memory_order_release);
            did = true;
            continue;
        }
        uint64_t avail = head - tail;
        // do not run past a gap that sits inside the available data
        if (gt != s.ghead.load(std::memory_order_acquire))
        {
            const uint64_t at = s.gaps[gt % kGapSlots].at;
            if (at > tail && at - tail < avail) avail = at - tail;
        }
        if (!avail) break;
        const unsigned m = avail > kChunk ? kChunk : (unsigned)avail;
        const uint64_t mask = s.cap - 1;
        const uint64_t pos = tail & mask;
        unsigned first = (unsigned)((s.cap - pos) < m ? (s.cap - pos) : m);       // contiguous part before the wrap
        if (!werr)
        {
            bool ok = sink_put(s, s.ring + pos * 2, first);
            if (ok && first < m) ok = sink_put(s, s.ring, m - first);
            if (!ok) { werr = true; g_err.store(E_WRITE); }
        }
        tail += m;
        s.tail.store(tail, std::memory_order_release);
        did = true;
    }
    return did;
}

inline void* writer_main(void*)
{
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    static bool werr[kMax];
    for (int i = 0; i < kMax; ++i) werr[i] = false;
    bool open_[kMax] = {false};
    int idle_rounds = 0;
    for (;;)
    {
        bool any = false, did = false;
        const int64_t now = mono_ns();
        for (int i = 0; i < kMax; ++i)
        {
            Inst& s = g_inst[i];
            const int st = s.state.load();
            if (st == IDLE) continue;
            any = true;
            if (st == ARMED) continue;
            // forced stop: a stop was requested but this instance is not being called any more (bypassed)
            if (st == REC && s.stop_ep.load() != INT64_MAX && now - s.last_block_ns.load(std::memory_order_relaxed) > 400000000LL
                && epoch_now() >= s.stop_ep.load() + 2)
            {
                int exp = REC;
                if (s.state.compare_exchange_strong(exp, DRAIN))
                {
                    for (int k = 0; k < 2000 && s.inflight.load(); ++k) usleep(100);
                    const int64_t sep = s.stop_ep.load();
                    if (s.inflight.load() == 0 && s.next_ep < sep)
                    {
                        const uint64_t fill = (uint64_t)(sep - s.next_ep) * (uint64_t)s.last_frames;
                        push_gap(s, s.head.load(), fill);
                        s.gapframes.fetch_add(fill, std::memory_order_relaxed);
                        s.next_ep = sep;
                    }
                }
                continue;
            }
            if (!open_[i] && s.head.load(std::memory_order_acquire) > 0)
            {
                werr[i] = false;
                if (!sink_open(s)) { werr[i] = true; g_err.store(E_FILE); }
                open_[i] = true;
            }
            if (open_[i]) did |= drain(s, werr[i]);
            if (st == DRAIN && s.inflight.load() == 0)
            {
                // final: nothing left in ring or gap queue -> close
                const bool ringEmpty = s.head.load() == s.tail.load() && s.gtail.load() == s.ghead.load();
                if (ringEmpty)
                {
                    if (open_[i]) sink_close(s);
                    open_[i] = false;
                    s.state.store(IDLE);
                }
            }
            else if (st == REC)
            {
                static int64_t lastHdr[kMax];
                if (open_[i] && now - lastHdr[i] > 2000000000LL && s.fd >= 0) { lastHdr[i] = now; sink_header(s, s.frames_done.load(), true); }
            }
        }
        if (!any) { if (++idle_rounds > 20) break; } else idle_rounds = 0;
        if (!did) usleep(5000);
    }
    g_writer.store(0);
    return nullptr;
}

// ----------------------------------------------------------------- control thread
struct Target { bool live; int64_t slot; int64_t id; };

inline void sanitize(char* s)
{
    for (char* p = s; *p; ++p)
        if (*p == '/' || *p == '\\' || *p == ':' || *p == '*' ||
            *p == '?' || *p == '"'  || *p == '<' || *p == '>' || *p == '|')
            *p = '_';
    size_t len = strlen(s);
    while (len > 0 && s[len - 1] == ' ') s[--len] = '\0';
}

inline void sanitize_copy(char* dst, size_t n, const char* src)
{
    snprintf(dst, n, "%s", src);
    sanitize(dst);
}

inline void read_names()
{
    g_project[0] = '\0';
    for (int i = 0; i < kMaxSlots; ++i) g_slotname[i][0] = '\0';
    char path[300];
    snprintf(path, sizeof path, "%s/.oxie16_names", g_dir);
    FILE* f = fopen(path, "r");
    if (!f) return;
    char line[256];
    while (fgets(line, (int)sizeof line, f))
    {
        char* nl = strchr(line, '\n'); if (nl) *nl = '\0';
        nl = strchr(line, '\r'); if (nl) *nl = '\0';
        if (strncmp(line, "project=", 8) == 0)
        {
            snprintf(g_project, sizeof g_project, "%s", line + 8);
            sanitize(g_project);
        }
        else
        {
            int slot = -1; char name[64] = {0};
            if (sscanf(line, "%d=%63[^\n]", &slot, name) == 2 && slot >= 0 && slot < kMaxSlots)
            {
                sanitize(name);
                snprintf(g_slotname[slot], sizeof g_slotname[slot], "%s", name);
            }
        }
    }
    fclose(f);
}

inline void label_for(char* out, size_t n, int idx, int64_t slot, int64_t id)
{
    char prefix[24];
    if (slot >= 0 && slot < 128)       snprintf(prefix, sizeof prefix, "trk%02d", (int)slot + 1);
    else if (slot >= 128 && slot < 136) snprintf(prefix, sizeof prefix, "sub%d", (int)slot - 127);
    else if (slot >= 136 && slot < 140) snprintf(prefix, sizeof prefix, "ret%d", (int)slot - 135);
    else                               snprintf(prefix, sizeof prefix, "inst%lld", (long long)id);
    if (slot >= 0 && slot < kMaxSlots && g_slotname[slot][0])
        snprintf(out, n, "%s_%s", prefix, g_slotname[slot]);
    else
        snprintf(out, n, "%s", prefix);
    (void)idx;
}

inline int state_agg(int* nrec = nullptr)
{
    int armed = 0, rec = 0, drain = 0;
    for (int i = 0; i < kMax; ++i)
    {
        const int st = g_inst[i].state.load();
        armed += st == ARMED; rec += st == REC; drain += st == DRAIN;
    }
    if (nrec) *nrec = rec;
    return drain && !rec && !armed ? DRAIN : rec ? REC : armed ? ARMED : drain ? DRAIN : IDLE;
}

// mask: bit s selects registry slot s (track 0..15, submix 16..23, return 24..27); 0 = every mapped instance
inline int start(const Target* t, int64_t mask, int fmt)
{
    if (state_agg() != IDLE) return E_BUSY;
    if (fmt < 0 || fmt > 2) return E_FMT;
    const char* d = getenv("OXIE16_STEM_DIR");
    if (d && *d) snprintf(g_dir, sizeof g_dir, "%s", d);
    { char tmp[256]; snprintf(tmp, sizeof tmp, "%s", g_dir);
      for (char* p = tmp + 1; *p; ++p)
          if (*p == '/') { *p = '\0'; mkdir(tmp, 0755); *p = '/'; }
      mkdir(tmp, 0755); }
    if (access(g_dir, W_OK) != 0) return E_FILE;
    read_names();

    const double secs = 8.0;                        // ring length; rate assumed <= 96 kHz
    int chosen[kMax], nc = 0;
    for (int i = 0; i < kMax; ++i)
    {
        if (!t[i].live || t[i].slot < 0) continue;  // unmapped instances have no name: skipped
        if (mask != 0 && !((mask >> t[i].slot) & 1)) continue;
        chosen[nc++] = i;
    }
    if (nc == 0) return E_NOINST;

    char stamp[24];
    time_t tt = time(nullptr);
    struct tm tmv;
    localtime_r(&tt, &tmv);
    snprintf(stamp, sizeof stamp, "%04d%02d%02d-%02d%02d%02d", tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday, tmv.tm_hour, tmv.tm_min, tmv.tm_sec);

    for (int k = 0; k < nc; ++k)
    {
        Inst& s = g_inst[chosen[k]];
        uint64_t cap = 4096;
        while (cap < (uint64_t)(secs * 96000.0)) cap <<= 1;           // frames, power of two
        const size_t need = (size_t)cap * 2 * sizeof(float);
        if (!s.ring || s.ring_alloc < need)
        {
            float* nr = (float*)malloc(need);
            if (!nr) return E_ALLOC;
            s.ring = nr; s.ring_alloc = need;                          // an older ring is leaked on purpose
        }
        s.cap = cap;
        s.head.store(0); s.tail.store(0);
        s.ghead.store(0); s.gtail.store(0);
        s.gapframes.store(0); s.frames_done.store(0); s.bytes.store(0);
        s.last_block_ns.store(mono_ns());
        s.fmt = fmt;
        label_for(s.label, sizeof s.label, chosen[k], t[chosen[k]].slot, t[chosen[k]].id);
        // deduplicate: if another chosen instance has the same label, append the instance index
        for (int j = 0; j < k; ++j)
            if (strcmp(g_inst[chosen[j]].label, s.label) == 0)
                { size_t L = strlen(s.label); snprintf(s.label + L, sizeof s.label - L, "_%d", chosen[k]); break; }
        snprintf(s.stamp, sizeof s.stamp, "%s", stamp);
        s.stop_ep.store(INT64_MAX);
    }
    g_err.store(E_NONE);
    // arm everyone for the SAME future cycle
    const int64_t startEp = epoch_now() + 4;
    for (int k = 0; k < nc; ++k) g_inst[chosen[k]].start_ep.store(startEp);
    if (!g_writer.exchange(1))
    {
        pthread_t th; pthread_attr_t at;
        pthread_attr_init(&at); pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
        const int rc = pthread_create(&th, &at, writer_main, nullptr);
        pthread_attr_destroy(&at);
        if (rc != 0) { g_writer.store(0); return E_THREAD; }
    }
    for (int k = 0; k < nc; ++k) g_inst[chosen[k]].state.store(ARMED);   // publishes the fields above
    return E_NONE;
}

inline void stop()
{
    const int64_t stopEp = epoch_now() + 4;
    for (int i = 0; i < kMax; ++i)
    {
        Inst& s = g_inst[i];
        int exp = ARMED;
        if (s.state.compare_exchange_strong(exp, IDLE)) continue;     // never started: cancel
        if (s.state.load() == REC) s.stop_ep.store(stopEp);
    }
}

}   // namespace stem
#endif   // OXIE16_STEM_H

#ifdef OXIE16_STEM_EXPORT
// ---------------------------------------------------------------------------
// Lua bridge (include AFTER the lx* helpers and g_meter of OXIE16Meter.cpp):
//   rec(cmd, mask, fmt, 0, 0, mark) -> state, n, secs, kib, gapframes, err      (6 integer slots)
//   cmd 0 = status, 1 = start, 2 = stop;  mask: bit s = registry slot s (0 = all mapped);
//   fmt 0 = float32 WAV, 1 = 24-bit WAV, 2 = 24-bit FLAC (slot 3 of the call; the mark in slot 6 is ignored here)
//   state 0 idle, 1 armed, 2 recording, 3 finalising;  n = instances recording
extern "C" MPC_EXPORT int oxie16_meter_rec(void* L)
{
    constexpr int kN = 6;
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;
    int64_t a[kN];
    for (int i = 0; i < kN; ++i)
        if (!lxReadInt(func, i, &a[i])) return 0;

    if (a[0] == 1 || a[0] == 2)
    {
        if (a[0] == 1)
        {
            stem::Target t[stem::kMax];
            for (int i = 0; i < stem::kMax; ++i)
            {
                const int64_t id = g_meter[i].id.load(std::memory_order_relaxed);
                t[i] = { id != 0, g_meter[i].slot.load(std::memory_order_relaxed), id };
            }
            const int e = stem::start(t, a[1], (int)a[2]);
            if (e != stem::E_NONE) stem::g_err.store(e);
        }
        else stem::stop();
    }
    int nrec = 0;
    const int st = stem::state_agg(&nrec);
    uint64_t frames = 0, bytes = 0, gaps = 0;
    for (int i = 0; i < stem::kMax; ++i)
    {
        const stem::Inst& s = stem::g_inst[i];
        if (s.frames_done.load() > frames) { frames = s.frames_done.load(); }
        bytes += s.bytes.load(); gaps += s.gapframes.load();
    }
    uint32_t rate = 0;
    for (int i = 0; i < stem::kMax; ++i) if (stem::g_inst[i].rate) { rate = stem::g_inst[i].rate; break; }
    int64_t v[kN] = { st, nrec, rate ? (int64_t)(frames / rate) : 0, (int64_t)(bytes / 1024), (int64_t)gaps, stem::g_err.load() };
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, v[i])) return 0;
    return kN;
}
#endif
