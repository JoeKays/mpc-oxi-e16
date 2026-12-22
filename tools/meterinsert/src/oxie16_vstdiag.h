// oxie16_vstdiag.h - TEMPORARY: record everything the MPC host says to each meter instance.
//
// Question: does the host tell a plugin instance anything that identifies its track? The standard VST2
// API has no track field, but the host may (a) pass something in a non-standard opcode / value / ptr,
// (b) fill the "reserved for host" AEffect fields resvd1/resvd2 (often a pointer to its own wrapper
// object), (c) answer plugin->host queries differently per instance, or (d) simply call the instances in
// track order (effOpen / effSetProgram / effSetChunk / effMainsChanged sequence at project load).
// The capture starts when the library is loaded (the project load happens before any script can ask).
//
// Use (OXIE16Meter.cpp):
//   1) add to the class (public):   int64_t regId() const { return m_rec ? m_rec->id.load(std::memory_order_relaxed) : 0; }
//   2) include this header after <atomic>/mpc_plugin.h and after the registry namespace
//   3) replace   MPC_PLUGIN_ENTRY(OXIE16Meter)   by   OXIE16_VSTDIAG_ENTRY(OXIE16Meter)
//   4) before oxie16_meter_read:  #define OXIE16_VSTDIAG_EXPORT  /  #include "oxie16_vstdiag.h"  /  #undef ...
//   5) exports.map: oxie16_meter_vst;
// Lua: vst(cmd, 0, 0, 0, 0) -> (events, dumps, 0, 0, 0)   cmd 0 = status, 1 = clear, 2 = dump + clear
// Dumps go to /data/tmp/oxie16-vst-<n>.csv (n = 1, 2, ...).
#ifndef OXIE16_VSTDIAG_EXPORT
#ifndef OXIE16_VSTDIAG_H
#define OXIE16_VSTDIAG_H

#include <time.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/syscall.h>

namespace vstdiag {

struct Ev
{
    uint64_t seq; int64_t t_ns, tid;
    uint64_t aeff, ptr; int64_t id, value, r1, r2;
    int32_t op, idx; float opt;
    char text[56];
};
constexpr int kMax = 16384;
inline Ev                  g_ev[kMax];
inline std::atomic<int>    g_n{0};
inline std::atomic<int>    g_dumps{0};
inline std::atomic<uint64_t> g_seq{0};
inline audioMasterCallback g_host = nullptr;
inline int64_t           (*g_id_fn)(void*) = nullptr;
inline AEffectDispatcherProc g_real = nullptr;

inline Ev* slot()
{
    const int i = g_n.fetch_add(1, std::memory_order_relaxed);
    if (i >= kMax) return nullptr;
    Ev* e = &g_ev[i];
    memset(e, 0, sizeof *e);
    timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    e->seq = g_seq.fetch_add(1, std::memory_order_relaxed);
    e->t_ns = (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
    e->tid = (int64_t)syscall(SYS_gettid);
    return e;
}

inline void hexbytes(char* out, size_t cap, const void* p, size_t n)
{
    const unsigned char* b = (const unsigned char*)p;
    size_t o = 0;
    for (size_t i = 0; i < n && o + 3 < cap; ++i) o += (size_t)snprintf(out + o, cap - o, "%02x", b[i]);
}

// plugin -> host queries, asked once per instance at effOpen with THAT instance's AEffect: a host that
// answers per instance would show it here
inline void query_host(AEffect* e, int64_t id)
{
    if (!g_host) return;
    struct Q { int op; bool str; const char* what; };
    static const Q qs[] = { {32, true, "vendor"}, {33, true, "product"}, {34, false, "vendorVersion"}, {38, false, "language"},
                            {41, true, "directory"}, {23, false, "processLevel"}, {24, false, "automationState"},
                            {2, false, "currentId"}, {16, false, "sampleRate"}, {17, false, "blockSize"}, {1, false, "version"} };
    for (const Q& q : qs)
    {
        char buf[256] = {0};
        const VstIntPtr r = g_host(e, q.op, 0, 0, q.str ? (void*)buf : nullptr, 0.0f);
        Ev* ev = slot();
        if (!ev) return;
        ev->aeff = (uint64_t)(uintptr_t)e; ev->id = id; ev->op = 1000 + q.op; ev->value = (int64_t)r;
        if (q.str) snprintf(ev->text, sizeof ev->text, "%s=%.40s", q.what, (r != 0 && q.op == 41) ? (const char*)(uintptr_t)r : buf);
        else snprintf(ev->text, sizeof ev->text, "%s=%lld", q.what, (long long)r);
    }
    static const char* cando[] = { "sendVstEvents", "sendVstMidiEvent", "sendVstTimeInfo", "receiveVstEvents", "receiveVstMidiEvent",
                                   "reportConnectionChanges", "acceptIOChanges", "sizeWindow", "offline", "supplyIdle", "startStopProcess", "shellCategory" };
    static std::atomic<int> once{0};
    if (once.exchange(1) == 0)
        for (const char* c : cando)
        {
            const VstIntPtr r = g_host(e, 37, 0, 0, (void*)c, 0.0f);
            Ev* ev = slot();
            if (!ev) return;
            ev->aeff = (uint64_t)(uintptr_t)e; ev->id = id; ev->op = 1037; ev->value = (int64_t)r;
            snprintf(ev->text, sizeof ev->text, "canDo(%s)", c);
        }
}

inline VstIntPtr dispatch(AEffect* e, VstInt32 opcode, VstInt32 index, VstIntPtr value, void* ptr, float opt)
{
    // read everything we need BEFORE forwarding: effClose frees the effect
    const int64_t id = (g_id_fn && e && e->object) ? g_id_fn(e->object) : -1;
    Ev* ev = slot();
    if (ev)
    {
        ev->aeff = (uint64_t)(uintptr_t)e; ev->id = id; ev->op = opcode; ev->idx = index; ev->value = (int64_t)value;
        ev->ptr = (uint64_t)(uintptr_t)ptr; ev->opt = opt;
        if (e) { ev->r1 = (int64_t)e->resvd1; ev->r2 = (int64_t)e->resvd2; }
        if (opcode == 24 && ptr && value > 0)                                   // effSetChunk: the saved state we get back
            hexbytes(ev->text, sizeof ev->text, ptr, value < 16 ? (size_t)value : 16);
    }
    const VstIntPtr r = g_real ? g_real(e, opcode, index, value, ptr, opt) : 0;
    if (opcode == 0) query_host(e, id);                                         // effOpen: ask the host about this instance
    if (opcode == 12 || opcode == 2) { /* mainsChanged / setProgram: already logged with their arguments */ }
    return r;
}

}   // namespace vstdiag

// own VSTPluginMain instead of MPC_PLUGIN_ENTRY: identical, plus the dispatcher is wrapped
#define OXIE16_VSTDIAG_ENTRY(PluginClass)                                                          \
    extern "C" MPC_EXPORT AEffect* VSTPluginMain(audioMasterCallback host)                         \
    {                                                                                              \
        if (host != nullptr && host(nullptr, audioMasterVersion, 0, 0, nullptr, 0.0f) == 0)        \
            return nullptr;                                                                        \
        AEffect* e = mpc::detail::createEffect(new PluginClass(), host);                           \
        if (e != nullptr)                                                                          \
        {                                                                                          \
            vstdiag::g_host = host;                                                                \
            vstdiag::g_id_fn = [](void* p) -> int64_t { return static_cast<PluginClass*>(p)->regId(); }; \
            vstdiag::g_real = e->dispatcher;                                                       \
            e->dispatcher = &vstdiag::dispatch;                                                    \
            if (vstdiag::Ev* ev = vstdiag::slot())                                                 \
            {                                                                                      \
                ev->aeff = (uint64_t)(uintptr_t)e; ev->op = 999; ev->r1 = (int64_t)e->resvd1; ev->r2 = (int64_t)e->resvd2; \
                ev->id = static_cast<PluginClass*>(e->object)->regId();                            \
                snprintf(ev->text, sizeof ev->text, "VSTPluginMain");                              \
            }                                                                                      \
        }                                                                                          \
        return e;                                                                                  \
    }
#endif   // OXIE16_VSTDIAG_H

#else    // ---------------------------------------------------------------- (B) Lua export
extern "C" MPC_EXPORT int oxie16_meter_vst(void* L)
{
    constexpr int kN = 5;
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;
    int64_t cmd = 0;
    if (!lxReadInt(func, 0, &cmd)) return 0;
    if (cmd == 1) { vstdiag::g_n.store(0); }
    else if (cmd == 2)
    {
        const int n = vstdiag::g_n.load() < vstdiag::kMax ? vstdiag::g_n.load() : vstdiag::kMax;
        char path[96];
        const int k = vstdiag::g_dumps.fetch_add(1) + 1;
        snprintf(path, sizeof path, "/data/tmp/oxie16-vst-%d.csv", k);
        if (FILE* f = fopen(path, "w"))
        {
            fprintf(f, "seq,t_ns,tid,aeff,id,op,index,value,ptr,opt,resvd1,resvd2,text\n");
            for (int i = 0; i < n; ++i)
            {
                const vstdiag::Ev& e = vstdiag::g_ev[i];
                fprintf(f, "%llu,%lld,%lld,%llx,%lld,%d,%d,%lld,%llx,%g,%llx,%llx,%s\n", (unsigned long long)e.seq, (long long)e.t_ns, (long long)e.tid,
                        (unsigned long long)e.aeff, (long long)e.id, e.op, e.idx, (long long)e.value, (unsigned long long)e.ptr, (double)e.opt,
                        (unsigned long long)e.r1, (unsigned long long)e.r2, e.text);
            }
            fclose(f);
        }
        vstdiag::g_n.store(0);
    }
    const int n = vstdiag::g_n.load();
    int64_t vals[kN] = { n < vstdiag::kMax ? n : vstdiag::kMax, vstdiag::g_dumps.load(), 0, 0, 0 };
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}
#endif
