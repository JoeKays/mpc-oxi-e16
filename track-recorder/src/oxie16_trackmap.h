// oxie16_trackmap.h - which mixer track does each meter instance sit on? Read-only: it follows the
// host's own objects (no bypass, mute, rename or label guessing). The VST2 API passes no track context.
//
// Chain (MPC 3.x, Live III; from static analysis and device dumps):
//   Track        : name (juce::String) at +0x58. These fields sit in a secondary base of 5Track.
//                  Program* at +0x3f0, for every kind of track; the script functions of the MPC take this one
//                  X* at +0x178, X+0xa0 = a Program too, on audio tracks it can be another one
//   Program      : Inserts* (DrumProgram, SubmixProgram: +0xa30)
//   Inserts      : std::vector<InsertEffect*> at +0xc0
//   InsertEffect : AudioPluginInstance* at +0xd0 == AEffect.resvd2 of the instance
// A firmware update may move these offsets. Every foreign read goes through vstPeek, so a changed layout
// leaves instances unmapped (the "Meter N" preset still works) and /data/tmp/oxie16-map.txt shows where
// the chain stopped.
//
// Use (LiveTrackRecorder.cpp), Linux only:
//   1) include after the registry; the plugin class needs  int64_t regId() const
//   2) OXIE16_TRACKMAP_ENTRY(PluginClass) instead of MPC_PLUGIN_ENTRY
//   3) after the lx* Lua helpers: #define OXIE16_TRACKMAP_EXPORT, include again, #undef
// Lua: oxie16_meter_vst(10, page, 0, 0, 0) -> (rows, id, nameHash1, nameHash2, valid)
//   page 0 starts a scan and reports rows = -1 until it is finished; later pages read the result.
//   The hashes are 32-bit FNV-1a and DJB2 of the track name.
#ifndef OXIE16_TRACKMAP_EXPORT
#ifndef OXIE16_TRACKMAP_H
#define OXIE16_TRACKMAP_H

#include "../../tools/live-library/src/mpc_memory.h"

extern std::atomic<int> g_reg_ok, g_reg_fail;

namespace trackmap {
using namespace livelib;

// ---- live instances: AEffect -> registry id ----------------------------------------------------------
struct Live { std::atomic<uint64_t> aeff{0}; std::atomic<int64_t> id{0}; };
inline Live g_live[48];
inline AEffectDispatcherProc g_real = nullptr;
inline void (*g_created)() = nullptr;                   // called for every new instance, on the thread of the host

inline void add(AEffect* e, int64_t id)
{
    for (Live& l : g_live)
    {
        uint64_t none = 0;
        if (l.aeff.compare_exchange_strong(none, (uint64_t)(uintptr_t)e)) { l.id.store(id); return; }
    }
}

inline VstIntPtr dispatch(AEffect* e, VstInt32 opcode, VstInt32 index, VstIntPtr value, void* ptr, float opt)
{
    if (opcode == 1)                                    // effClose: the effect is freed by the call below
        for (Live& l : g_live)
        {
            uint64_t me = (uint64_t)(uintptr_t)e;
            l.aeff.compare_exchange_strong(me, 0);
        }
    return g_real ? g_real(e, opcode, index, value, ptr, opt) : 0;
}

struct Row { int64_t id = 0; std::string name; };       // empty name = track unknown

inline void collect(std::vector<Row>& rows)
{
    readRegions();

    struct Inst { uint64_t plugin; int64_t id; };
    std::vector<Inst> inst;
    int live_total = 0, live_noid = 0, live_noresvd = 0;
    for (Live& l : g_live)
    {
        const uint64_t ea = l.aeff.load(std::memory_order_relaxed);
        if (!ea) continue;
        ++live_total;
        AEffect e{};
        if (!vstPeek(&e, (const void*)(uintptr_t)ea, sizeof e) || !e.resvd2) { ++live_noresvd; continue; }
        const int64_t lid = l.id.load(std::memory_order_relaxed);
        if (!lid) ++live_noid;
        inst.push_back({ (uint64_t)e.resvd2, lid });
    }

    std::vector<uint64_t> tracks, inserts;
    if (!inst.empty()) findObjects(tracks, inserts);

    // the Inserts objects that hold one of our instances
    struct Held { uint64_t obj; std::vector<std::pair<int64_t, int>> ids; };   // id, insert slot
    std::vector<Held> held;
    for (const uint64_t obj : inserts)
    {
        const uint64_t a = peek(obj + kSlotVec), b = peek(obj + kSlotVec + 8);
        if (!a || b <= a || b - a > 8 * 16 || (b - a) % 8) continue;
        Held h{ obj, {} };
        for (uint64_t el = a; el < b; el += 8)
        {
            const uint64_t fx = peek(el);
            const uint64_t plugin = fx ? peek(fx + kPluginOff) : 0;
            for (const Inst& i : inst)
                if (plugin == i.plugin) h.ids.push_back({ i.id, (int)((el - a) / 8) });
        }
        if (!h.ids.empty()) held.push_back(h);
    }

    // Direct pointer following: Program + kProgramInserts -> Inserts*.
    // Two chains per Track: its own pointer (strip, rank 0) and, as a fallback, the one over X (owner, rank 1).
    struct Claim { int rank = 9; std::vector<std::string> names; };
    std::vector<Claim> claims(held.size());
    size_t named = 0;
    auto tryProgram = [&](uint64_t prog, const std::string& name, int rank)
    {
        const uint64_t ins = peek(prog + kProgramInserts);
        if (!ins) return;
        for (size_t k = 0; k < held.size(); ++k)
        {
            if (ins != held[k].obj) continue;
            Claim& m = claims[k];
            if (rank < m.rank) { m.rank = rank; m.names.clear(); }
            else if (rank > m.rank) continue;
            if (std::find(m.names.begin(), m.names.end(), name) == m.names.end()) m.names.push_back(name);
        }
    };
    for (const uint64_t t : tracks)
    {
        std::string name;
        if (held.empty() || !readName(t, name)) continue;
        ++named;
        const uint64_t x = peek(t + kTrackX);
        const uint64_t owner = x && mapped(x) ? peek(x + kXOwner) : 0;
        if (owner && !(owner & 7) && mapped(owner)) tryProgram(owner, name, 1);
        const uint64_t strip = peek(t + kTrackProgram);
        if (strip && !(strip & 7) && mapped(strip) && isProgram(strip)) tryProgram(strip, name, 0);
    }

    // one row per (instance, track); several tracks can share one Program
    FILE* f = fopen("/data/tmp/oxie16-map.txt", "w");
    rows.clear();
    for (const Inst& i : inst)
    {
        if (!i.id) continue;
        bool any = false;
        for (size_t k = 0; k < held.size(); ++k)
            for (const auto& h : held[k].ids)
            {
                if (h.first != i.id) continue;
                for (const std::string& n : claims[k].names)
                {
                    if ((int)rows.size() < kMaxRows) rows.push_back({ i.id, n });
                    any = true;
                    if (f) fprintf(f, "id=%lld track='%s' insert=%d rank=%d\n", (long long)i.id,
                                   n.c_str(), h.second + 1, claims[k].rank);
                }
                if (claims[k].names.empty() && f) fprintf(f, "id=%lld has no owning track\n", (long long)i.id);
            }
        if (!any && (int)rows.size() < kMaxRows) rows.push_back({ i.id, std::string() });
    }
    if (f)
    {
        fprintf(f, "instances=%zu trackObjects=%zu insertsObjects=%zu used=%zu namedTracks=%zu vtables=%zu/%zu"
                   " live=%d noresvd=%d noid=%d reg_ok=%d reg_fail=%d\n",
                inst.size(), tracks.size(), inserts.size(), held.size(), named, vtTrack.size(), vtInserts.size(),
                live_total, live_noresvd, live_noid, g_reg_ok.load(), g_reg_fail.load());
        fclose(f);
    }
}

inline std::atomic<int> state{0};
inline std::vector<Row> scanned;
inline std::vector<Row> g_rows;

inline void work()
{
    // do not inherit a realtime priority from the caller, and stay out of the way of audio and UI
    sched_param sp{};
    pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    const ScanLock lock;
    collect(scanned);
    state.store(2, std::memory_order_release);
}

// vals: rows, id, hash1, hash2, valid
inline void read(int page, int64_t* vals)
{
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    if (page == 0)
    {
        const int now = state.load(std::memory_order_acquire);
        if (now != 2)
        {
            if (now == 0)
            {
                pin();
                state.store(1);
                try { std::thread(work).detach(); } catch (...) { state.store(0); }
            }
            vals[0] = -1;
            return;
        }
        g_rows.swap(scanned);
        state.store(0);
    }
    const int count = (int)g_rows.size();
    vals[0] = count;
    if (page < 0 || page >= count) return;
    vals[1] = g_rows[page].id;
    if (!g_rows[page].name.empty()) { hashes(g_rows[page].name, vals); vals[4] = 1; }
}

inline const std::string& nameForId(int64_t id)
{
    static const std::string empty;
    for (const Row& r : g_rows)
        if (r.id == id && !r.name.empty()) return r.name;
    return empty;
}

}   // namespace trackmap

// own VSTPluginMain instead of MPC_PLUGIN_ENTRY: identical, plus the instance is registered
#define OXIE16_TRACKMAP_ENTRY(PluginClass)                                                         \
    extern "C" MPC_EXPORT AEffect* VSTPluginMain(audioMasterCallback host)                         \
    {                                                                                              \
        if (host != nullptr && host(nullptr, audioMasterVersion, 0, 0, nullptr, 0.0f) == 0)        \
            return nullptr;                                                                        \
        AEffect* e = mpc::detail::createEffect(new PluginClass(), host);                           \
        if (e != nullptr)                                                                          \
        {                                                                                          \
            trackmap::g_real = e->dispatcher;                                                      \
            e->dispatcher = &trackmap::dispatch;                                                   \
            trackmap::add(e, static_cast<PluginClass*>(e->object)->regId());                       \
            if (trackmap::g_created != nullptr) trackmap::g_created();                             \
        }                                                                                          \
        return e;                                                                                  \
    }
#endif   // OXIE16_TRACKMAP_H

#else    // ---------------------------------------------------------------- Lua export

extern "C" MPC_EXPORT int oxie16_meter_vst(void* L)
{
    constexpr int kN = 5;                       // results replace the argument slots
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;
    int64_t cmd = 0, page = 0, vals[kN] = {};
    if (!lxReadInt(func, 0, &cmd) || cmd != 10 || !lxReadInt(func, 1, &page)) return 0;     // 11 and up are in livelib now
    trackmap::read((int)page, vals);
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}

#endif
