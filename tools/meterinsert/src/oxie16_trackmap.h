// oxie16_trackmap.h - which mixer track does each meter instance sit on? Read-only: it follows the
// host's own objects (no bypass, mute, rename or label guessing). The VST2 API passes no track context.
//
// Chain (MPC 3.x, Live III; from static analysis and device dumps):
//   Track        : name (juce::String) at +0x58. These fields sit in a secondary base of 5Track.
//   normal track : X* at +0x178, X+0xa0 = the Program that carries the mixer strip
//   submix/return: Program* at +0x3f0
//   Program      : Inserts* (DrumProgram, SubmixProgram: +0xa30)
//   Inserts      : std::vector<InsertEffect*> at +0xc0
//   InsertEffect : AudioPluginInstance* at +0xd0 == AEffect.resvd2 of the instance
// A firmware update may move these offsets. Every foreign read goes through vstPeek, so a changed layout
// leaves instances unmapped (the "Meter N" preset still works) and /data/tmp/oxie16-map.txt shows where
// the chain stopped.
//
// Use (OXIE16Meter.cpp), Linux only:
//   1) include after the registry; the plugin class needs  int64_t regId() const
//   2) OXIE16_TRACKMAP_ENTRY(PluginClass) instead of MPC_PLUGIN_ENTRY
//   3) after the lx* Lua helpers: #define OXIE16_TRACKMAP_EXPORT, include again, #undef
// Lua: oxie16_meter_vst(10, page, 0, 0, 0) -> (rows, id, nameHash1, nameHash2, valid)
//   page 0 starts a scan and reports rows = -1 until it is finished; later pages read the result.
//   The hashes are 32-bit FNV-1a and DJB2 of the track name.
#ifndef OXIE16_TRACKMAP_EXPORT
#ifndef OXIE16_TRACKMAP_H
#define OXIE16_TRACKMAP_H

#include <algorithm>
#include <atomic>
#include <stdio.h>
#include <string.h>
#include <string>
#include <thread>
#include <utility>
#include <vector>
#include <dlfcn.h>
#include <pthread.h>
#include <sched.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <sys/uio.h>

namespace trackmap {

// ---- live instances: AEffect -> registry id ----------------------------------------------------------
struct Live { std::atomic<uint64_t> aeff{0}; std::atomic<int64_t> id{0}; };
inline Live g_live[32];
inline AEffectDispatcherProc g_real = nullptr;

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

// ---- safe access to host memory ----------------------------------------------------------------------
constexpr uint64_t kNameOff = 0x58, kTrackX = 0x178, kXOwner = 0xa0, kTrackProgram = 0x3f0;
constexpr uint64_t kSlotVec = 0xc0, kPluginOff = 0xd0;
constexpr uint64_t kWindow = 0x1800;                    // how far behind an owner its Inserts* may lie
constexpr size_t kChunk = 1u << 18;
constexpr int kMaxRows = 32;                            // the Lua side rejects more

// a bad pointer fails the syscall instead of crashing the host
inline bool vstPeek(void* dst, const void* src, size_t n)
{
    struct iovec l = { dst, n }, r = { (void*)src, n };
    return process_vm_readv((int)getpid(), &l, 1, &r, 1, 0) == (ssize_t)n;
}

inline uint64_t peek(uint64_t at)
{
    uint64_t v = 0;
    return at >= 0x10000 && vstPeek(&v, (const void*)(uintptr_t)at, 8) ? v : 0;
}

struct Region { uint64_t s, e; bool readable; char name[160]; };

// snapshot of /proc/self/maps, sorted by address; only the scan worker touches it
inline std::vector<Region>& regions()
{
    static std::vector<Region> regs;
    return regs;
}

inline void readRegions()
{
    regions().clear();
    FILE* maps = fopen("/proc/self/maps", "r");
    if (!maps) return;
    char line[512];
    while (fgets(line, sizeof line, maps))
    {
        unsigned long long s = 0, e = 0;
        char perms[16] = {0}, name[255] = {0};
        if (sscanf(line, "%llx-%llx %15s %*x %*x:%*x %*u %254[^\n]", &s, &e, perms, name) < 3) continue;
        Region r{ (uint64_t)s, (uint64_t)e, perms[0] == 'r', {} };
        snprintf(r.name, sizeof r.name, "%s", name);
        regions().push_back(r);
    }
    fclose(maps);
    std::sort(regions().begin(), regions().end(), [](const Region& a, const Region& b) { return a.s < b.s; });
}

inline bool mapped(uint64_t v)
{
    const auto& regs = regions();
    auto it = std::upper_bound(regs.begin(), regs.end(), v, [](uint64_t x, const Region& r) { return x < r.s; });
    return it != regs.begin() && (it - 1)->e > v;
}

// fn(address, pointer to readable copy, bytes) over one region, in chunks with `keep` bytes overlap
template <class F> void chunks(const Region& r, unsigned char* buf, size_t keep, F&& fn)
{
    for (uint64_t cur = r.s; cur < r.e;)
    {
        const size_t n = (size_t)std::min<uint64_t>(kChunk, r.e - cur);
        if (vstPeek(buf, (const void*)(uintptr_t)cur, n)) fn(cur, buf, n);
        if (cur + n >= r.e) break;
        cur += n - keep;
    }
}

// ---- RTTI --------------------------------------------------------------------------------------------
// every vtable pointer value (primary and secondary bases) of the class with this mangled name,
// searched in the host executable
inline std::vector<uint64_t> findVtables(const char* mangled, unsigned char* buf)
{
    std::vector<uint64_t> found;
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return found;
    std::vector<const Region*> image;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe)) image.push_back(&r);

    auto words = [&](uint64_t value, std::vector<uint64_t>& out)
    {
        for (const Region* r : image)
            chunks(*r, buf, 0, [&](uint64_t base, const unsigned char* b, size_t n)
            {
                for (size_t o = 0; o + 8 <= n; o += 8)
                {
                    uint64_t w;
                    memcpy(&w, b + o, 8);
                    if (w == value && out.size() < 64) out.push_back(base + o);
                }
            });
    };
    const size_t len = strlen(mangled) + 1;
    std::vector<uint64_t> names;
    for (const Region* r : image)
        chunks(*r, buf, len + 1, [&](uint64_t base, const unsigned char* b, size_t n)
        {
            for (size_t o = 1; o + len <= n; )
            {
                const void* hit = memmem(b + o, n - o, mangled, len);
                if (!hit) break;
                const size_t p = (size_t)((const unsigned char*)hit - b);
                const uint64_t at = base + p;
                if (b[p - 1] == 0 && names.size() < 8 && std::find(names.begin(), names.end(), at) == names.end())
                    names.push_back(at);
                o = p + 1;
            }
        });
    for (const uint64_t name : names)
    {
        std::vector<uint64_t> nameRefs;                 // typeinfo + 8
        words(name, nameRefs);
        for (const uint64_t ref : nameRefs)
        {
            std::vector<uint64_t> tiRefs;               // vtable - 8, preceded by offset-to-top (<= 0)
            words(ref - 8, tiRefs);
            for (const uint64_t t : tiRefs)
            {
                int64_t top = 1;
                if (vstPeek(&top, (const void*)(uintptr_t)(t - 8), 8) && top <= 0 && top > -0x10000 && !(top & 7))
                    found.push_back(t + 8);
            }
        }
    }
    return found;
}

inline bool isProgram(uint64_t obj)
{
    const uint64_t vt = peek(obj), ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    char name[48] = {};
    size_t n = sizeof name - 1;
    while (np && n >= 8 && !vstPeek(name, (const void*)(uintptr_t)np, n)) n /= 2;
    return strstr(name, "Program") != nullptr;
}

// ---- the scan ----------------------------------------------------------------------------------------
inline bool readName(uint64_t track, std::string& out)
{
    const uint64_t np = peek(track + kNameOff);
    char s[129] = {};
    if (!np || !mapped(np)) return false;
    size_t want = 128;
    while (want >= 16 && !vstPeek(s, (const void*)(uintptr_t)np, want)) want /= 2;
    const size_t len = strnlen(s, 128);
    if (len == 0 || len >= 128) return false;
    for (size_t i = 0; i < len; ++i)
        if ((unsigned char)s[i] < 32 || s[i] == 127) return false;
    out.assign(s, len);
    return true;
}

// usable bytes of the heap allocation that starts at obj (plain new, or make_shared); 0 = unknown
inline uint64_t allocSize(uint64_t obj)
{
    for (const uint64_t lead : { (uint64_t)0, (uint64_t)0x10 })
    {
        const uint64_t w = peek(obj - lead - 8), c = w & ~7ULL;
        if (c >= 32 && c <= 0x40000 && (c & 15) == 0 && c > lead + 8) return c - 8 - lead;
    }
    return 0;
}

struct Row { int64_t id = 0; std::string name; };       // empty name = track unknown

inline void collect(std::vector<Row>& rows)
{
    // Track: name and pointers sit in a secondary base, so all its vtables count (readName filters)
    static std::vector<uint64_t> vtTrack, vtInserts;
    readRegions();

    struct Inst { uint64_t plugin; int64_t id; };
    std::vector<Inst> inst;
    for (Live& l : g_live)
    {
        const uint64_t ea = l.aeff.load(std::memory_order_relaxed);
        AEffect e{};
        if (!ea || !vstPeek(&e, (const void*)(uintptr_t)ea, sizeof e) || !e.resvd2) continue;
        inst.push_back({ (uint64_t)e.resvd2, l.id.load(std::memory_order_relaxed) });
    }

    // one pass over the heap collects all Track and Inserts objects
    void* mem = mmap(nullptr, kChunk, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    std::vector<uint64_t> tracks, inserts;
    if (mem != MAP_FAILED && !inst.empty())
    {
        unsigned char* buf = (unsigned char*)mem;
        if (vtTrack.empty()) vtTrack = findVtables("5Track", buf);
        if (vtInserts.empty()) vtInserts = findVtables("7Inserts", buf);
        const uint64_t own = (uint64_t)(uintptr_t)mem;
        if (!vtTrack.empty() && !vtInserts.empty())
            for (const Region& r : regions())
            {
                if (!r.readable || (r.name[0] && !strstr(r.name, "anon") && !strstr(r.name, "[heap]"))) continue;
                if (r.s < own + kChunk && r.e > own) continue;
                chunks(r, buf, 0, [&](uint64_t base, const unsigned char* b, size_t n)
                {
                    for (size_t o = 0; o + 8 <= n; o += 8)
                    {
                        uint64_t w;
                        memcpy(&w, b + o, 8);
                        if (w < 0x10000) continue;
                        const uint64_t at = base + o;   // not our own copies of the vtable values
                        if (at - (uint64_t)(uintptr_t)vtTrack.data() < vtTrack.size() * 8
                            || at - (uint64_t)(uintptr_t)vtInserts.data() < vtInserts.size() * 8) continue;
                        if (std::find(vtTrack.begin(), vtTrack.end(), w) != vtTrack.end())
                        { if (tracks.size() < 4096) tracks.push_back(at); }
                        else if (std::find(vtInserts.begin(), vtInserts.end(), w) != vtInserts.end())
                        { if (inserts.size() < 4096) inserts.push_back(at); }
                    }
                });
            }
    }
    if (mem != MAP_FAILED) munmap(mem, kChunk);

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

    // who owns them: the track's Program (rank 0); X and the track itself only as a fallback
    struct Cand { uint64_t obj, len; std::string name; int rank; };
    std::vector<Cand> cands;
    size_t named = 0;
    auto program = [&](uint64_t p, const std::string& name, int rank)
    {
        const uint64_t n = allocSize(p);
        cands.push_back({ p, n ? std::min(n, kWindow) : kWindow, name, rank });
    };
    for (const uint64_t t : tracks)
    {
        std::string name;
        if (held.empty() || !readName(t, name)) continue;
        ++named;
        const uint64_t x = peek(t + kTrackX);
        const uint64_t owner = x && mapped(x) ? peek(x + kXOwner) : 0;
        // rank 0 = owner path (the track's own Program), rank 1 = strip path
        // (may be a cross-reference to a submix/routing target); when both
        // paths compete for the same Inserts object the owner wins
        if (owner && !(owner & 7) && mapped(owner)) program(owner, name, 0);
        const uint64_t strip = peek(t + kTrackProgram);
        if (strip && strip != owner && !(strip & 7) && mapped(strip) && isProgram(strip))
            program(strip, name, owner ? 1 : 0);
        if (const uint64_t n = allocSize(t)) cands.push_back({ t, std::min(n, kWindow), name, 2 });
        if (x) if (const uint64_t n = allocSize(x)) cands.push_back({ x, std::min(n, kWindow), name, 2 });
    }

    struct Claim { int rank = 9; uint64_t off = ~0ULL; std::vector<std::string> names; };
    std::vector<Claim> claims(held.size());
    for (const Cand& c : cands)
    {
        std::vector<uint64_t> words(c.len / 8, 0);
        for (size_t o = 0; o < words.size() * 8; o += 0x100)       // stop at the first unreadable piece
            if (!vstPeek(words.data() + o / 8, (const void*)(uintptr_t)(c.obj + o),
                         std::min<size_t>(0x100, words.size() * 8 - o))) break;
        for (size_t i = 0; i < words.size(); ++i)
            for (size_t k = 0; k < held.size(); ++k)
            {
                if (words[i] != held[k].obj) continue;
                Claim& m = claims[k];
                const uint64_t off = i * 8;
                // smallest offset wins: a window may reach into the neighbouring object
                const bool sameField = !m.names.empty() && c.rank == m.rank && off == m.off;
                if (c.rank < m.rank || (c.rank == m.rank && off < m.off)) { m.rank = c.rank; m.off = off; m.names.clear(); }
                else if (!sameField) continue;
                if (std::find(m.names.begin(), m.names.end(), c.name) == m.names.end()) m.names.push_back(c.name);
            }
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
                    if (f) fprintf(f, "id=%lld track='%s' insert=%d offset=0x%llx rank=%d\n", (long long)i.id,
                                   n.c_str(), h.second + 1, (unsigned long long)claims[k].off, claims[k].rank);
                }
                if (claims[k].names.empty() && f) fprintf(f, "id=%lld has no owning track\n", (long long)i.id);
            }
        if (!any && (int)rows.size() < kMaxRows) rows.push_back({ i.id, std::string() });
    }
    if (f)
    {
        fprintf(f, "instances=%zu trackObjects=%zu insertsObjects=%zu used=%zu namedTracks=%zu vtables=%zu/%zu\n",
                inst.size(), tracks.size(), inserts.size(), held.size(), named, vtTrack.size(), vtInserts.size());
        fclose(f);
    }
}

// ---- worker ------------------------------------------------------------------------------------------
// The scan walks the whole heap, far too long for the script thread (the MPC UI stalls).
// state: 0 idle, 1 scanning, 2 result waiting in `scanned`.
inline std::atomic<int> state{0};
inline std::vector<Row> scanned;

// the worker must not outlive this .so: pin it in memory once
inline void pin()
{
    static bool done = false;
    Dl_info info{};
    if (!done && dladdr((const void*)&state, &info) && info.dli_fname)
        done = dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE) != nullptr;
}

inline void work()
{
    // do not inherit a realtime priority from the caller, and stay out of the way of audio and UI
    sched_param sp{};
    pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    collect(scanned);
    state.store(2, std::memory_order_release);
}

// vals: rows, id, hash1, hash2, valid
inline void read(int page, int64_t* vals)
{
    static std::vector<Row> rows;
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
        rows.swap(scanned);
        state.store(0);
    }
    const int count = (int)rows.size();
    vals[0] = count;
    if (page < 0 || page >= count) return;
    uint32_t a = 2166136261u, b = 5381u;
    for (unsigned char c : rows[page].name)
    {
        a = (a ^ c) * 16777619u;
        b = b * 33u + c;
    }
    vals[1] = rows[page].id;
    if (!rows[page].name.empty()) { vals[2] = a; vals[3] = b; vals[4] = 1; }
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
    if (!lxReadInt(func, 0, &cmd) || cmd != 10 || !lxReadInt(func, 1, &page)) return 0;
    trackmap::read((int)page, vals);
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}

#endif
