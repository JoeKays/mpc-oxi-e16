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
// Lua: oxie16_meter_vst(11, page, 0, 0, 0) -> (rows, output, nameHash1, nameHash2, valid)
//   The audio output of every track, read-only, for tracks without a meter too. page -1 starts a scan and
//   reports rows = -1 until it is finished. The other pages read the memory of that moment, so a new output
//   shows without a scan; valid = 0: the track is gone, scan again.
//   Program +0x610: int destination (1 submix, 2 outputs), int number, uint64 channels (1 left, 2 right).
// Lua: oxie16_meter_vst(12, page, output, nameHash1, nameHash2) -> (status, output now, 0, 0, 0)
//   Sets the output of the track of that page (output 1-24) with the function of the MPC that its own mixer uses
//   (it tells the audio engine and the screen). page -1 only asks whether that is possible.
//   status 1 done / possible, 0 the function was not found in this firmware, -1 not the main thread, -2 another track.
//   output: 1-8 submix, 9-24 output pair 1/2 .. 31/32, 101-132 one output, 0 none of these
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

extern std::atomic<int> g_reg_ok, g_reg_fail;

namespace trackmap {

// ---- live instances: AEffect -> registry id ----------------------------------------------------------
struct Live { std::atomic<uint64_t> aeff{0}; std::atomic<int64_t> id{0}; };
inline Live g_live[48];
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
constexpr uint64_t kSlotVec = 0xc0, kPluginOff = 0xd0, kProgramInserts = 0xa30;
constexpr uint64_t kProgramRoute = 0x610;
constexpr uint64_t kWindow = 0x1800;                    // how far behind an owner its Inserts* may lie
constexpr size_t kChunk = 1u << 18;
constexpr int kMaxRows = 48;                            // the Lua side rejects more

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

// Track: name and pointers sit in a secondary base, so all its vtables count (readName filters)
inline std::vector<uint64_t> vtTrack, vtInserts;

// one pass over the heap collects all Track and Inserts objects; after readRegions()
inline void findObjects(std::vector<uint64_t>& tracks, std::vector<uint64_t>& inserts)
{
    void* mem = mmap(nullptr, kChunk, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mem != MAP_FAILED)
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
    // Two chains per Track: owner (normal tracks) and strip (submix/return, or fallback).
    // Rank 0 = owner path, rank 1 = strip path when owner also exists.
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
        if (owner && !(owner & 7) && mapped(owner)) tryProgram(owner, name, 0);
        const uint64_t strip = peek(t + kTrackProgram);
        if (strip && strip != owner && !(strip & 7) && mapped(strip) && isProgram(strip))
            tryProgram(strip, name, owner ? 1 : 0);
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

// ---- audio outputs -----------------------------------------------------------------------------------
struct RouteTrack { uint64_t track, vt; };

inline uint64_t programOf(uint64_t track)
{
    const uint64_t x = peek(track + kTrackX), owner = x ? peek(x + kXOwner) : 0;
    if (owner && !(owner & 7) && isProgram(owner)) return owner;
    const uint64_t strip = peek(track + kTrackProgram);
    return strip && !(strip & 7) && isProgram(strip) ? strip : 0;
}

inline bool readRoute(uint64_t prog, int64_t& out)
{
    struct { int32_t dest, sub; uint64_t bits; } r = {};
    if (!prog || !vstPeek(&r, (const void*)(uintptr_t)(prog + kProgramRoute), sizeof r)) return false;
    if (r.dest < 0 || r.dest > 8 || r.sub < 0 || r.sub > 31) return false;      // another layout
    out = 0;
    if (r.dest == 1 && r.sub < 8) out = r.sub + 1;
    else if (r.dest == 2 && r.sub < 16)
        out = (r.bits & 3) == 3 ? r.sub + 9 : r.bits & 1 ? r.sub * 2 + 101 : r.bits & 2 ? r.sub * 2 + 102 : 0;
    return true;
}

inline void collectRoutes(std::vector<RouteTrack>& rows)
{
    readRegions();
    std::vector<uint64_t> tracks, inserts;
    findObjects(tracks, inserts);
    rows.clear();
    std::string name;
    int64_t out = 0;
    for (const uint64_t t : tracks)
        if (rows.size() < 400 && readName(t, name) && readRoute(programOf(t), out)) rows.push_back({ t, peek(t) });
}

// ---- setting an output --------------------------------------------------------------------------------
// Property<AudioOutputRoute>::set(property, const value&), found by its code: first the one place that sets the
// output pair of a program (kCaller, it ends with the call), then the function itself has to look as expected.
// Offsets in calls and page addresses are masked out. Seen in MPC 3.10.0.49 at 0x23e149c and 0x20e8140.
constexpr uint32_t kCaller[7] = { 0x2a1503e1, 0xaa1303e0, 0x94000000, 0xf941ae80, 0xaa1303e1, 0x9117c000, 0x94000000 };
constexpr uint64_t kProgramRouteProperty = 0x5f0;       // the add in kCaller; the value sits at +0x20
constexpr uint32_t kSetter[92] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4, 0xf002e7c0, 0xf9467800,
    0xa9045bf5, 0xaa0103f6, 0xa90563f7, 0x910023f7, 0x910043f8, 0xf9400021, 0xf9400002, 0xf9000fe2,
    0xd2800002, 0xf9401280, 0xa900dff8, 0xeb00003f, 0x54000600, 0xad4006c0, 0x91002295, 0xf9400a93,
    0x79c03280, 0xad010680, 0x11000401, 0x79003281, 0xeb15027f, 0x540001e0, 0xd503201f, 0xd503201f,
    0xb4000793, 0xf9400e62, 0x927ef440, 0xf240045f, 0xfa400804, 0x54000341, 0xf9400673, 0xeb15027f,
    0x54ffff01, 0x79403280, 0x51000400, 0x13003c00, 0x39406a81, 0x79003280, 0x37000361, 0xaa1703e0,
    0x94163848, 0xf002e7c0, 0xf9467800, 0xf9400fe2, 0xf9400001, 0xeb010042, 0xd2800001, 0x54000481,
    0xa9427bfd, 0xa94353f3, 0xa9445bf5, 0xa94563f7, 0x910183ff, 0xd50323bf, 0xd65f03c0, 0xf9400002,
    0xaa1603e1, 0xf9401442, 0xd63f0040, 0x17ffffe3, 0xf94006c1, 0xf9401680, 0xeb00003f, 0x54fff9c1,
    0x17ffffe7, 0xaa1803e1, 0xaa1403e0, 0x94164858, 0x17ffffe3, 0xd503249f, 0x79403281, 0xaa0003f3,
    0xaa1703e0, 0x51000421, 0x79003281, 0x94163825, 0xf002e7c0, 0xf9467800, 0xf9400fe2, 0xf9400001,
    0xeb010042, 0xd2800001, 0x54000080, 0x97ad6e5d,
};
constexpr uint32_t kSetterMask[92] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xfc000000, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xfc000000, 0xffffffff, 0xffffffff, 0xfc000000, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
};

// counts the callers in b (4-byte aligned) and gives the function the last one calls
inline int findCaller(const unsigned char* b, size_t n, uint64_t base, uint64_t& target)
{
    int hits = 0;
    for (size_t o = 0; o + sizeof kCaller <= n; o += 4)
    {
        uint32_t v[7];
        memcpy(v, b + o + 12, 4);
        if (v[0] != kCaller[3]) continue;
        memcpy(v, b + o, sizeof v);
        bool same = true;
        for (int i = 0; i < 7; ++i) same = same && (v[i] & (kCaller[i] == 0x94000000 ? 0xfc000000 : 0xffffffff)) == kCaller[i];
        if (!same) continue;
        ++hits;
        target = base + o + 24 + (uint64_t)((int64_t)(int32_t)(v[6] << 6) >> 4);
    }
    return hits;
}

inline bool isSetter(const uint32_t* v)
{
    for (int i = 0; i < 92; ++i)
        if ((v[i] & kSetterMask[i]) != (kSetter[i] & kSetterMask[i])) return false;
    return true;
}

inline std::atomic<uint64_t> g_setter{0};

inline void findSetter()                                // worker thread, after readRegions()
{
    static bool done = false;
    if (done) return;
    done = true;
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return;
    void* mem = mmap(nullptr, kChunk, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mem == MAP_FAILED) return;
    int hits = 0;
    uint64_t target = 0;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, (unsigned char*)mem, sizeof kCaller - 4, [&](uint64_t base, const unsigned char* b, size_t n) { hits += findCaller(b, n, base, target); });
    munmap(mem, kChunk);
    uint32_t v[92];
    if (hits == 1 && vstPeek(v, (const void*)(uintptr_t)target, sizeof v) && isSetter(v)) g_setter.store(target, std::memory_order_release);
#endif
}

struct RouteValue { int32_t dest, sub; uint64_t bits; int32_t a, b; float gain; int32_t pad; };   // as the MPC makes it for a stereo output
static_assert(sizeof(RouteValue) == 32, "route");

// the listeners are a ring through the property, nobody walks it now
inline bool isProperty(uint64_t p)
{
    int16_t busy = 1;
    if (!vstPeek(&busy, (const void*)(uintptr_t)(p + 24), 2) || busy != 0) return false;
    uint64_t node = peek(p + 16);
    for (int i = 0; i < 256 && node; ++i)
    {
        if (node == p + 8) return true;
        node = peek(node + 8);
    }
    return false;
}

// ---- worker ------------------------------------------------------------------------------------------
// The scan walks the whole heap, far too long for the script thread (the MPC UI stalls).
// state: 0 idle, 1 scanning, 2 result waiting in `scanned`.
inline std::atomic<int> state{0};
inline std::vector<Row> scanned;
inline std::vector<Row> g_rows;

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

inline std::atomic<int> routeState{0};                  // like `state`; only one of the two scans at a time
inline std::vector<RouteTrack> scannedRoutes, g_routes;

inline void workRoutes()
{
    sched_param sp{};
    pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    collectRoutes(scannedRoutes);
    findSetter();
    routeState.store(2, std::memory_order_release);
}

inline void hashes(const std::string& name, int64_t* vals)
{
    uint32_t a = 2166136261u, b = 5381u;
    for (unsigned char c : name)
    {
        a = (a ^ c) * 16777619u;
        b = b * 33u + c;
    }
    vals[2] = a; vals[3] = b;
}

// vals: rows, output, hash1, hash2, valid
inline void readRoutes(int page, int64_t* vals)
{
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    if (page < 0)
    {
        const int now = routeState.load(std::memory_order_acquire);
        if (now != 2)
        {
            if (now == 0 && state.load(std::memory_order_acquire) != 1)
            {
                pin();
                routeState.store(1);
                try { std::thread(workRoutes).detach(); } catch (...) { routeState.store(0); }
            }
            vals[0] = -1;
            return;
        }
        g_routes.swap(scannedRoutes);
        routeState.store(0);
    }
    vals[0] = (int64_t)g_routes.size();
    if (page < 0 || page >= (int)g_routes.size()) return;
    const RouteTrack& r = g_routes[page];
    char s[129] = {};
    const uint64_t np = peek(r.track) == r.vt ? peek(r.track + kNameOff) : 0;
    size_t want = 128;
    while (np && want >= 16 && !vstPeek(s, (const void*)(uintptr_t)np, want)) want /= 2;
    if (!s[0] || strnlen(s, 128) >= 128 || !readRoute(programOf(r.track), vals[1])) return;
    hashes(s, vals);
    vals[4] = 1;
}

// vals in: 12, page, output, hash1, hash2; out: status, output now
inline void writeRoute(int page, int64_t code, int64_t h1, int64_t h2, int64_t* vals)
{
    const uint64_t set = g_setter.load(std::memory_order_acquire);
    int64_t now[5] = {};
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    vals[0] = !set ? 0 : (pid_t)syscall(SYS_gettid) != getpid() ? -1 : 1;
    if (vals[0] != 1 || page < 0) return;
    vals[0] = -2;
    if (code < 1 || code > 24) return;
    readRoutes(page, now);
    if (now[4] != 1 || now[2] != h1 || now[3] != h2) return;
    const uint64_t property = programOf(g_routes[page].track) + kProgramRouteProperty;
    if (!isProperty(property)) return;
    const RouteValue v{ code < 9 ? 1 : 2, (int32_t)(code < 9 ? code - 1 : code - 9), 3, 0, 1, 1.0f, 0 };
    ((void (*)(void*, const RouteValue*))(uintptr_t)set)((void*)(uintptr_t)property, &v);
    readRoutes(page, now);
    vals[0] = 1;
    vals[1] = now[1];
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
            if (now == 0 && routeState.load(std::memory_order_acquire) != 1)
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
    if (!lxReadInt(func, 0, &cmd) || cmd < 10 || cmd > 12 || !lxReadInt(func, 1, &page)) return 0;
    if (cmd == 12)
    {
        int64_t code = 0, h1 = 0, h2 = 0;
        if (!lxReadInt(func, 2, &code) || !lxReadInt(func, 3, &h1) || !lxReadInt(func, 4, &h2)) return 0;
        trackmap::writeRoute((int)page, code, h1, h2, vals);
    }
    else if (cmd == 11) trackmap::readRoutes((int)page, vals);
    else trackmap::read((int)page, vals);
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}

#endif
