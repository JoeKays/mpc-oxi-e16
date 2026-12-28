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
// Lua: oxie16_meter_vst(12, page, output, nameHash1, nameHash2) -> (status, 0, 0, 0, 0)
//   Sets the output of the track of that page (output 1-24, 101-132 as in cmd 11) with the function of the MPC that its own screen uses.
//   The audio thread does it a moment later, cmd 11 shows it then. page -1 only asks whether that is possible.
//   status 1 sent / possible, 0 the function looks different in this firmware, -1 not the main thread, -2 another track.
// Lua: oxie16_meter_vst(13, page, input, nameHash1, nameHash2): the same for the input of an audio track
//   Input: first the stereo pairs, then the single channels; hardware inputs first, then USB. cmd 12 with page -1 also
//   returns the number of hardware and USB input channels (0 = unknown, then inputs cannot be set) and of the output pairs
//   (0 = unknown, then single outputs cannot be set). cmd 11 returns the
//   input in bits 16-23 of the output, plus 1; 0 = no audio track.
// Lua: oxie16_meter_vst(14, page, monitor, nameHash1, nameHash2): the same for the monitor of an audio track, 0 off, 1 in,
//   2 auto, 3 merge. cmd 11 returns it in bits 24 and up, plus 1; 0 = no audio track, or it cannot be set.
//   output: 1-8 submix, 9-24 output pair 1/2 .. 31/32, 101-132 one output, 0 none of these
// Lua: oxie16_meter_vst(16, page, 0, 0, 0) -> (rows, state, nameHash1, nameHash2, valid): "Send To", the track this one sends
//   its MIDI to. state 0 = unknown, or a track that cannot send; 1 = none; 2 = the track with that name
// Lua: oxie16_meter_vst(15, page, target, nameHash1, nameHash2) -> (status, 0, 0, 0, 0): sets it. target 0 = none, else the
//   page of that track + 1, with its nameHash1 from bit 16 up. status as above, -3 = it would send to itself in the end
// Lua: oxie16_meter_vst(17, 0, 0, 0, 0) -> (status, settings, bars, metronome mode, 0): settings of the MPC no script function can read.
//   settings: fixed length recording, record launch << 4, clip record to << 8, record arm << 12, a tap selects << 16,
//   arrangement in the matrix << 20. status 1 = found (by the scan of cmd 11), 0 = not; then the second value says why
//   (1 no engine, 2 a value out of range, 3 the function that saves looks different) and the third how many engines there were
// Lua: oxie16_meter_vst(19, column, row, 0, 0) -> (status, s0, s1, s2, s3): the states of 16 columns (4 bits each) in 4 rows of the
//   clip matrix, with the numbers of the MPC (docs/PROTOCOL.md). status 1 = there, 0 = not
// Lua: oxie16_meter_vst(20, column, row, 0, 0) -> (status, r, p0, p1, p2): r = the states of 16 rows; p = where the clip that
//   plays is, 8 columns in each, 8 bits per column: 0-250 of its length, 255 = nothing plays there
// Lua: oxie16_meter_vst(18, 0, 0, 0, 0) -> (status, 0, 0, 0, 0): the MPC writes all its settings into its store. Do this before
//   engine.SetUserSetting: that loads ALL settings from the store again, and what was changed since would be lost.
// Lua: oxie16_meter_vst(22, page, slot, nameHash1, nameHash2) -> (state, n0, n1, n2, n3): insert effect `slot` (0 = first) of the
//   track of that page, read-only. state: number of slots | on << 8 | filled << 9, 0 = not known or another track; n = its name,
//   32 bytes with zeros at the end. An effect of an unknown class is filled and has no name.
// Lua: oxie16_meter_vst(23, page, slot, nameHash1, nameHash2) -> (status, code, effects, mode, 0): the MPC opens the window of that
//   effect. status 1 done, 0 not in this firmware (then the next three say what was found), -1 not the main thread, -2 another track
//   or an empty slot. page -1 only asks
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
inline std::vector<uint64_t> vtTrack, vtInserts, vtChannels, vtEngine;

// one pass over the heap collects all Track and Inserts objects; after readRegions()
inline void findObjects(std::vector<uint64_t>& tracks, std::vector<uint64_t>& inserts, std::vector<uint64_t>* channels = nullptr,
                        std::vector<uint64_t>* engines = nullptr)
{
    void* mem = mmap(nullptr, kChunk, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mem != MAP_FAILED)
    {
        unsigned char* buf = (unsigned char*)mem;
        if (vtTrack.empty()) vtTrack = findVtables("5Track", buf);
        if (vtInserts.empty()) vtInserts = findVtables("7Inserts", buf);
        if (channels && vtChannels.empty()) vtChannels = findVtables("22MpcAudioIOChannelTypes", buf);
        if (engines && vtEngine.empty())
            for (const uint64_t v : findVtables("9MpcEngine", buf))
                if (peek(v - 16) == 0) vtEngine.push_back(v);       // the main one only: offset to top 0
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
                            || at - (uint64_t)(uintptr_t)vtInserts.data() < vtInserts.size() * 8
                            || at - (uint64_t)(uintptr_t)vtEngine.data() < vtEngine.size() * 8
                            || at - (uint64_t)(uintptr_t)vtChannels.data() < vtChannels.size() * 8) continue;
                        if (std::find(vtTrack.begin(), vtTrack.end(), w) != vtTrack.end())
                        { if (tracks.size() < 4096) tracks.push_back(at); }
                        else if (std::find(vtInserts.begin(), vtInserts.end(), w) != vtInserts.end())
                        { if (inserts.size() < 4096) inserts.push_back(at); }
                        else if (channels && std::find(vtChannels.begin(), vtChannels.end(), w) != vtChannels.end())
                        { if (channels->size() < 16) channels->push_back(at); }
                        else if (engines && std::find(vtEngine.begin(), vtEngine.end(), w) != vtEngine.end())
                        { if (engines->size() < 64) engines->push_back(at); }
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

// The input channels: hardware first (a fixed number per device), then USB (24, or 8 by a setting of the MPC).
// MpcAudioIOChannelTypes: size_t USB channels at +0x50, bool at +0x60: the inputs are those of the MPC itself.
inline int hardwareInputs(const char* product)
{
    static const struct { const char* code; int n; } known[] = { { "ACVG", 2 }, { "ACVC", 4 } };      // only those with 28 channels
    for (const auto& k : known) if (!strcmp(product, k.code)) return k.n;       // Live III, XL
    return 0;
}

inline int g_hardware = -1;                             // -1 = not looked at yet
inline int64_t scannedUsb = 0, g_usb = 0;

inline int64_t usbInputs(const std::vector<uint64_t>& channels)
{
    int64_t n = 0;
    for (const uint64_t c : channels)
    {
        uint8_t own = 0;
        const uint64_t usb = peek(c + 0x50);
        if (!vstPeek(&own, (const void*)(uintptr_t)(c + 0x60), 1) || own != 1 || usb > 64 || (usb & 1)) continue;
        if (n && n != (int64_t)usb) return 0;
        n = (int64_t)usb;
    }
    return n;
}

inline bool isInput(int64_t raw)
{
    // the MPC always counts 28 channels: 0-13 pairs, 14 and 15 nothing, 16-43 single ones. Those the device
    // has not are "<none>" in its list, but can be chosen there too.
    return g_hardware > 0 && g_usb > 0 && raw >= 0 && raw < 44 && raw != 14 && raw != 15;
}

inline bool isAudioProgram(uint64_t prog)
{
    const uint64_t vt = peek(prog), ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    char name[15] = {};
    return np && vstPeek(name, (const void*)(uintptr_t)np, sizeof name) && !memcmp(name, "12AudioProgram", 15);
}

constexpr uint64_t kAudioProgramInput = 0x3f0c;

// ---- the monitor of audio tracks ----------------------------------------------------------------------
// A property of the AudioProgram that is no mixer parameter. The screen of the MPC sets it directly, on the main thread,
// with Property::set(this, value). That function is not virtual and exists many times with the same code, so the place
// where the screen calls it is searched: mov x2, #0x3d78; add x0, x0, x2; b set. It has to be there exactly once, and
// the function has to look as expected. If the offset moves the place is not found, and the monitor stays hidden.
constexpr uint64_t kAudioMonitor = 0x3d78, kPropertyValue = 0x50;
constexpr uint32_t kMonitorSetter[68] = {
    0xd503233f, 0xd101c3ff, 0xd002fce2, 0xf9467842, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4,
    0xa9045bf5, 0x2a0103f6, 0xa90563f7, 0x91008018, 0x910023f7, 0xa9066bf9, 0xaa1803e0, 0x910043f9,
    0xf9400041, 0xf9000fe1, 0xd2800001, 0xa900dff9, 0x97b7f948, 0x35000840, 0xb9405280, 0x6b16001f,
    0x54000340, 0xf9400a93, 0x91002295, 0x79c03280, 0xb9005296, 0x11000401, 0x79003281, 0xeb1302bf,
    0x540001e0, 0xf0fffffa, 0x9117035a, 0xb40008d3, 0xf9400e62, 0x927ef440, 0xf240045f, 0xfa400804,
    0x540003a1, 0xf9400673, 0xeb1302bf, 0x54ffff01, 0x79403280, 0x51000400, 0x13003c00, 0x39406a81,
    0x79003280, 0x37000441, 0xaa1803e0, 0x97b7f921, 0xaa1703e0, 0x9420c21b, 0xd002fce0, 0xf9467800,
    0xf9400fe2, 0xf9400001, 0xeb010042, 0xd2800001, 0x54000581, 0xa9427bfd, 0xa94353f3, 0xa9445bf5,
    0xa94563f7, 0xa9466bf9, 0x9101c3ff, 0xd50323bf,
};
constexpr uint32_t kMonitorSetterMask[68] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};

inline uint64_t scannedMonitor = 0, g_monitor = 0;      // Property::set, 0 = not found

inline bool isMonitorSetter(const uint32_t* v)
{
    for (int i = 0; i < 68; ++i)
        if ((v[i] & kMonitorSetterMask[i]) != (kMonitorSetter[i] & kMonitorSetterMask[i])) return false;
    return true;
}

// the target of the branch in these three instructions at `at`, 0 = something else
inline uint64_t monitorCall(const uint32_t* w, uint64_t at)
{
    if (w[0] != (0xd2800002 | (uint32_t)kAudioMonitor << 5) || w[1] != 0x8b020000 || (w[2] & 0xfc000000) != 0x14000000) return 0;
    const int64_t words = (int64_t)(w[2] & 0x3ffffff) - (w[2] & 0x2000000 ? 0x4000000 : 0);
    return at + 8 + (uint64_t)(words * 4);
}

// after readRegions()
inline uint64_t findMonitorSetter()
{
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return 0;
    std::vector<unsigned char> buf(kChunk);
    uint64_t fn = 0;
    int hits = 0;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, buf.data(), 8, [&](uint64_t base, const unsigned char* b, size_t n)
            {
                uint32_t w[3];
                for (size_t o = 0; o + 12 <= n; o += 4)
                {
                    memcpy(w, b + o, 12);
                    if (const uint64_t to = monitorCall(w, base + o)) { fn = to; ++hits; }
                }
            });
    uint32_t v[68];
    if (hits == 1 && vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) && isMonitorSetter(v)) return fn;
#endif
    return 0;
}

inline bool readMonitor(uint64_t prog, uint32_t& x)
{
    return isAudioProgram(prog) && vstPeek(&x, (const void*)(uintptr_t)(prog + kAudioMonitor + kPropertyValue), 4) && x < 4;
}

// ---- Send To -------------------------------------------------------------------------------------------
// The track a track sends its MIDI to: a property of the track that holds a pointer to the other one, and to the very base
// we know a track by. The command of the MPC for it (SetTrackMidiSendCommand) looks both tracks up by name and calls
// Property::set(this, pointer) on the main thread. We take the function from there; its code has the offsets in it, too.
constexpr uint64_t kSendProperty = 0x38, kSendValue = 0x18;     // before our base: Track +0x7e0 and +0x800, the base is at +0x818
constexpr uint64_t kTrackType = 0x3f8;                  // 0-5 drum, keygroup, plugin, MIDI ..., 6 audio, then submixes and more
constexpr uint64_t kCommandDo = 0x40;                   // the place in the vtable of the command
constexpr uint32_t kSendCommand[23] = {
    0xd503233f, 0xa9be7bfd, 0x91018001, 0x910003fd, 0xa90153f3, 0xaa0003f3, 0xf9402c00, 0x9432dae7,
    0xaa0003f4, 0xf9402a60, 0x9101a261, 0x9432bc5b, 0xaa0003e1, 0xf100003f, 0x91206022, 0x911f8280,
    0x9a811041, 0x9400258b, 0xa94153f3, 0x52800000, 0xa8c27bfd, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSendCommandMask[23] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};
constexpr uint32_t kSendSetter[59] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4, 0xf002edc0, 0xf9467800,
    0xa9045bf5, 0xaa0103f6, 0xf9401281, 0xa90563f7, 0x910023f7, 0xf9400002, 0xf9000fe2, 0xd2800002,
    0x910043f8, 0xa900dff8, 0xeb16003f, 0x54000300, 0xf9400a93, 0x91002295, 0x79c03280, 0xf9001296,
    0x11000401, 0x79003281, 0xeb15027f, 0x540001a0, 0xb40006f3, 0xf9400e62, 0x927ef440, 0xf240045f,
    0xfa400804, 0x54000341, 0xf9400673, 0xeb15027f, 0x54ffff01, 0x79403280, 0x51000400, 0x13003c00,
    0x39406a81, 0x79003280, 0x370002c1, 0xaa1703e0, 0x94193784, 0xf002edc0, 0xf9467800, 0xf9400fe2,
    0xf9400001, 0xeb010042, 0xd2800001, 0x540003e1, 0xa9427bfd, 0xa94353f3, 0xa9445bf5, 0xa94563f7,
    0x910183ff, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSendSetterMask[59] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0x9f00001f, 0xffc003ff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff,
};

inline uint64_t scannedSend = 0, g_send = 0;            // Property::set, 0 = not found

inline bool looksLike(const uint32_t* v, const uint32_t* want, const uint32_t* mask, int n)
{
    for (int i = 0; i < n; ++i)
        if ((v[i] & mask[i]) != (want[i] & mask[i])) return false;
    return true;
}

// after readRegions()
inline uint64_t findSendSetter()
{
#if defined(__aarch64__)
    std::vector<unsigned char> buf(kChunk);
    for (const uint64_t vt : findVtables("23SetTrackMidiSendCommand", buf.data()))
    {
        const uint64_t fn = peek(vt + kCommandDo);
        uint32_t c[23], v[59];
        if (!fn || (fn & 3) || !vstPeek(c, (const void*)(uintptr_t)fn, sizeof c) || !looksLike(c, kSendCommand, kSendCommandMask, 23)) continue;
        const int64_t words = (int64_t)(c[17] & 0x3ffffff) - (c[17] & 0x2000000 ? 0x4000000 : 0);
        const uint64_t set = fn + 17 * 4 + (uint64_t)(words * 4);
        if (vstPeek(v, (const void*)(uintptr_t)set, sizeof v) && looksLike(v, kSendSetter, kSendSetterMask, 59)) return set;
    }
#endif
    return 0;
}

inline bool canSend(const RouteTrack& r)
{
    int32_t type = -1;
    return peek(r.track) == r.vt && vstPeek(&type, (const void*)(uintptr_t)(r.track + kTrackType), 4) && type >= 0 && type < 6;
}

// ---- settings ------------------------------------------------------------------------------------------
// engine.SetUserSetting(key, value) puts one value into the store and then loads all settings from it (vtable +0x38 of
// MpcEngine). The store has what the MPC saved last, so everything changed since jumps back: record launch, metronome...
// The function next to it (+0x40) saves them all. Called right before, nothing is lost. Both have only `this`.
constexpr uint64_t kEngineSave = 0x40;
constexpr uint64_t kRecorderHead = 0x778, kRecorderSettings = 0x130;     // the settings are not in the recorder itself
// where things are in the engine; a firmware moves them, all behind them stayed the same so far
struct Layout { uint64_t sequencer, recorder, metronome, newClip, matrix, project, lanes; };
constexpr Layout kLayouts[] = {
    { 0x610, 0x6b0, 0x6a8, 0x4d0, 0xab0, 0x4c0, 0xe00 },       // MPC 3.11.0.12
    { 0x608, 0x6b0, 0x6a8, 0x4c8, 0xaa0, 0x4b8, 0xde8 },       // MPC 3.10.1.12
    { 0x5f8, 0x698, 0x690, 0x4b8, 0xa80, 0x4a8, 0xdc8 },       // MPC 3.10.0.49
};
constexpr uint32_t kSaveSettings[32] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f3, 0xd0033de0, 0xf9467800,
    0xa9045bf5, 0x910003f5, 0xa90563f7, 0xf940da61, 0xf9400002, 0xf9000fe2, 0xd2800002, 0xf9425660,
    0x945a99a7, 0xaa1303e0, 0x941335b6, 0xf940da60, 0x97eaf193, 0xaa0003f4, 0xf9439676, 0xaa1503e0,
    0x97e86810, 0xaa1503e2, 0xaa1403e1, 0xaa1603e0, 0x941d1f59, 0xaa1503e0, 0x97e81f6f, 0xf944c677,
};
constexpr uint32_t kSaveSettingsMask[32] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff,
    0xfc000000, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0xffffffff, 0xffc003ff, 0xffffffff,
    0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0xffc003ff,
};

inline uint64_t scannedEngine = 0, g_engine = 0, g_save = 0;    // g_save: the function that was checked
inline int64_t scannedEngines = 0, g_engines = 0;       // how many were found, for the log

// Launch quantization: a property of the Project, the same type as the monitor of audio tracks, so its setter has the
// same code. We take it from the command that sets the quantization of one clip: that one calls it at word 35.
constexpr uint64_t kQuantise = 0xb20;
constexpr int kQuantiseCall = 35;
inline uint64_t scannedQuantise = 0, g_quantise = 0;    // Property::set, 0 = not found

inline bool isQuantise(int64_t x) { return x > 0 && x < 10 && x != 6; }      // 1 off, 2-5 8 4 2 1 bars, 7-9 1/4 1/8 1/16

// after readRegions()
inline uint64_t findQuantiseSetter()
{
#if defined(__aarch64__)
    std::vector<unsigned char> buf(kChunk);
    for (const uint64_t vt : findVtables("28SetClipLaunchQuantiseCommand", buf.data()))
    {
        const uint64_t at = peek(vt + kCommandDo) + kQuantiseCall * 4;
        uint32_t c, v[68];
        if ((at & 3) || !vstPeek(&c, (const void*)(uintptr_t)at, 4) || c >> 26 != 0x25) continue;
        const int64_t words = (int64_t)(c & 0x3ffffff) - (c & 0x2000000 ? 0x4000000 : 0);
        const uint64_t set = at + (uint64_t)(words * 4);
        if (vstPeek(v, (const void*)(uintptr_t)set, sizeof v) && isMonitorSetter(v)) return set;
    }
#endif
    return 0;
}

// the property, 0 = it does not look like one
inline uint64_t quantiseOf(uint64_t engine, const Layout& l, int32_t& x)
{
    const uint64_t o = peek(engine + l.project), vt = o ? peek(o) : 0, ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0, p = o + kQuantise;
    char name[9] = {};
    int16_t busy = -1;
    if (!np || !vstPeek(name, (const void*)(uintptr_t)np, sizeof name) || memcmp(name, "7Project", 9) || peek(p + 0x10) < 0x10000 || !vstPeek(&busy, (const void*)(uintptr_t)(p + 0x18), 2) || busy < 0 || busy > 99) return 0;
    return vstPeek(&x, (const void*)(uintptr_t)(p + kPropertyValue), 4) && x >= 0 && x < 16 ? p : 0;
}

struct Settings { uint8_t fixed = 9, tap = 9, arrange = 9; int32_t launch = -1, to = -1, arm = -1, bars = -1, metronome = -1; };

inline bool readSettings(uint64_t engine, const Layout& l, Settings& s)
{
    auto get = [](uint64_t at, auto& v) { return at >= 0x10000 && vstPeek(&v, (const void*)(uintptr_t)at, sizeof v); };
    const uint64_t seq = engine ? peek(engine + l.sequencer) : 0, all = seq ? peek(seq + l.recorder) : 0, head = all ? peek(all + kRecorderHead) : 0;
    const uint64_t rec = head ? peek(head + kRecorderSettings) : 0, metro = seq ? peek(seq + l.metronome) : 0;
    const uint64_t clip = engine ? peek(engine + l.newClip) : 0, matrix = engine ? peek(engine + l.matrix) : 0;
    if (!rec || !metro || !clip || !matrix) return false;
    return get(rec + 603, s.fixed) && get(rec + 1636, s.launch) && get(rec + 780, s.to) && get(rec + 2452, s.arm)
        && get(clip + 104, s.bars) && get(matrix + 168, s.tap) && get(matrix + 344, s.arrange) && get(metro + 280, s.metronome)
        && s.fixed < 2 && s.tap < 2 && s.arrange < 2 && s.launch >= 0 && s.launch < 4 && s.to >= 0 && s.to < 2
        && s.arm >= 0 && s.arm < 2 && s.bars > 0 && s.bars < 1000 && s.metronome >= 0 && s.metronome < 8;
}

// ---- the clip matrix -----------------------------------------------------------------------------------
// MpcClipLanes is what clipMatrix.ClipIsPlaying and the others of the script API ask: a virtual function tells the state of
// any slot, another one that of a row. Both only look it up. The API gives three of the twelve states away, and the
// aperture has them all but is a window of 16 x 16 the MPC shows on its screen.
constexpr uint64_t kSlotState = 0x20, kRowState = 0x170;
constexpr uint64_t kLanesColumns = 0x68, kLanesRecorder = 0x348, kLanesTracks = 0x370, kRecorderPlayers = 0x788;
constexpr uint32_t kSlotCode[11] = {
    0xd503245f, 0xf9403404, 0xeb01009f, 0x54000089, 0xf9404804, 0xeb04005f, 0x54000063, 0x52800000,
    0xd65f03c0, 0x910e0000, 0x14000000,
};
constexpr uint32_t kSlotCodeMask[11] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000,
};
constexpr uint32_t kRowCode[8] = { 0xd503245f, 0xf9404802, 0xeb01005f, 0x54000068, 0x52800000, 0xd65f03c0, 0x910e0000, 0x14000000 };
constexpr uint32_t kRowCodeMask[8] = { 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000 };

inline uint64_t g_slotState = 0, g_rowState = 0;        // the functions that were checked

inline uint64_t lanesOf(uint64_t engine, const Layout& a)
{
    const uint64_t l = engine ? peek(engine + a.lanes) : 0, vt = l ? peek(l) : 0, ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    char name[15] = {};
    return np && vstPeek(name, (const void*)(uintptr_t)np, sizeof name) && !memcmp(name, "12MpcClipLanes", 15) ? l : 0;
}

// the layout that fits this engine, nullptr = none
inline const Layout* layoutOf(uint64_t engine)
{
    Settings s;
    for (const Layout& l : kLayouts) if (lanesOf(engine, l)) return &l;
    for (const Layout& l : kLayouts) if (readSettings(engine, l, s)) return &l;
    return nullptr;
}

inline bool checked(uint64_t fn, uint64_t& known, const uint32_t* want, const uint32_t* mask, int n)
{
    if (!fn || fn == known) return fn != 0;
#if defined(__aarch64__)
    uint32_t v[16];
    if ((fn & 3) || n > 16 || !vstPeek(v, (const void*)(uintptr_t)fn, (size_t)n * 4) || !looksLike(v, want, mask, n)) return false;
    known = fn;
    return true;
#else
    (void)want; (void)mask; (void)n;
    return false;
#endif
}

// How far a player is, 0-250. The same sum as the MPC (0x243d840); without a loop it runs from 0 to the end of the clip.
inline int progressOf(uint64_t player)
{
    unsigned char b[488];
    if (!player || !vstPeek(b, (const void*)(uintptr_t)player, sizeof b)) return 255;
    auto at = [&](size_t o) { int64_t v; memcpy(&v, b + o, 8); return v; };
    int64_t pos = at(184), from = 0, to = at(296);
    if (b[480])
    {
        const int64_t loop = at(304);
        to = at(392);
        from = b[136] && b[176] && pos >= loop ? loop : std::min(loop, at(288));
    }
    if (to <= from) return 0;
    pos = std::max<int64_t>(0, std::min(pos - from, to - from));
    return (int)((double)pos / (double)(to - from) * 250.0);
}

// The players are in two lists of the recorder, one node per track. Another thread changes them: only peek, and never endlessly.
inline void progress(uint64_t lanes, int64_t first, unsigned char* out, int n)
{
    uint64_t track[32] = {};
    const uint64_t rec = peek(lanes + kLanesRecorder), players = rec ? peek(rec + kRecorderPlayers) : 0, list = peek(lanes + kLanesTracks);
    const uint64_t a = list ? peek(list + 8) : 0, b = list ? peek(list + 16) : 0;
    memset(out, 255, (size_t)n);
    if (!players || !a || b <= a || b - a > 8 * 1024) return;
    for (int i = 0; i < n && i < 32 && a + 8 * (uint64_t)(first + i) < b; ++i) track[i] = peek(a + 8 * (uint64_t)(first + i));
    for (const uint64_t head : { players + 0x140, players + 0x158 })
    {
        uint64_t node = peek(head);
        for (int k = 0; node && node != head && k < 300; ++k)
        {
            unsigned char d[560];
            if (!vstPeek(d, (const void*)(uintptr_t)node, sizeof d)) return;
            auto at = [&](size_t o) { uint64_t v; memcpy(&v, d + o, 8); return v; };
            uint32_t slot;
            memcpy(&slot, d + 176, 4);
            const uint64_t slots = at(496), end = at(504);
            for (int i = 0; i < n && i < 32; ++i)
                if (track[i] && track[i] == at(272) && slots && end > slots && slot < (end - slots) / 0xe0 && peek(slots + 0xe0 * (uint64_t)slot))
                    out[i] = (unsigned char)progressOf(at(slot ? 544 : 552));
            node = at(0);
        }
    }
}

inline bool engineThere()
{
    return g_engine && !vtEngine.empty() && std::find(vtEngine.begin(), vtEngine.end(), peek(g_engine)) != vtEngine.end();
}

// cmd 19 and 20. The functions of the MPC run on its main thread, as the script does.
inline void clips(int cmd, int64_t col, int64_t row, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if (col < 0 || row < 0 || col > 4096 || row > 4096 || (pid_t)syscall(SYS_gettid) != getpid() || !engineThere()) return;
    const Layout* l = layoutOf(g_engine);
    const uint64_t lanes = l ? lanesOf(g_engine, *l) : 0, vt = lanes ? peek(lanes) : 0;
    if (!vt) return;
    void* self = (void*)(uintptr_t)lanes;
    if (cmd == 19)
    {
        const uint64_t fn = peek(vt + kSlotState);
        if (!checked(fn, g_slotState, kSlotCode, kSlotCodeMask, 11)) return;
        for (int r = 0; r < 4; ++r)
            for (int c = 0; c < 16; ++c)
                vals[r + 1] |= (int64_t)((uint64_t)(((int (*)(const void*, uint64_t, uint64_t))(uintptr_t)fn)(self, (uint64_t)(col + c), (uint64_t)(row + r)) & 15) << (4 * c));
    }
    else
    {
        const uint64_t fn = peek(vt + kRowState);
        if (!checked(fn, g_rowState, kRowCode, kRowCodeMask, 8)) return;
        for (int r = 0; r < 16; ++r)
            vals[1] |= (int64_t)((uint64_t)(((int (*)(const void*, uint64_t))(uintptr_t)fn)(self, (uint64_t)(row + r)) & 15) << (4 * r));
        unsigned char p[24];
        progress(lanes, col, p, 24);
        memcpy(vals + 2, p, 24);
    }
    vals[0] = 1;
}

inline uint64_t theEngine(const std::vector<uint64_t>& found)
{
    uint64_t one = 0;
    for (const uint64_t e : found)
    {
        if (!layoutOf(e)) continue;                     // an old copy of the pointer somewhere
        if (one && one != e) return 0;
        one = e;
    }
    return one;
}

inline void settings(int cmd, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Settings s;
    vals[1] = 1; vals[2] = g_engines;
    if (!engineThere()) return;
    vals[1] = 2;
    const Layout* l = layoutOf(g_engine);
    if (!l || !readSettings(g_engine, *l, s)) return;
    vals[1] = 3;
    const uint64_t fn = peek(peek(g_engine) + kEngineSave);
    if (!fn) return;
    if (fn != g_save)
    {
#if defined(__aarch64__)
        uint32_t v[32];
        if ((fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) || !looksLike(v, kSaveSettings, kSaveSettingsMask, 32)) return;
        g_save = fn;
#else
        return;
#endif
    }
    vals[1] = vals[2] = 0;
    if (cmd == 18)
    {
        if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
        ((void (*)(void*))(uintptr_t)fn)((void*)(uintptr_t)g_engine);
    }
    else
    {
        vals[1] = s.fixed | s.launch << 4 | s.to << 8 | s.arm << 12 | s.tap << 16 | s.arrange << 20;
        vals[2] = s.bars; vals[3] = s.metronome;
        int32_t q = 0;
        vals[4] = !g_quantise ? -1 : quantiseOf(g_engine, *l, q) ? q + 1 : -2;      // -1 no function to set it, -2 not where it should be
    }
    vals[0] = 1;
}

// cmd 21: sets the launch quantization. 1 done, 0 not possible here, -1 wrong thread, -2 no such value
inline void setQuantise(int64_t to, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    const Layout* l = engineThere() ? layoutOf(g_engine) : nullptr;
    int32_t x = 0;
    const uint64_t p = l && g_quantise ? quantiseOf(g_engine, *l, x) : 0;
    if (!p) return;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (!isQuantise(to)) { vals[0] = -2; return; }
    ((void (*)(void*, int))(uintptr_t)g_quantise)((void*)(uintptr_t)p, (int)to);
    vals[0] = 1;
}

inline uint64_t scannedOpen = 0, g_open = 0;            // the function that opens the window of an effect, 0 = not found
inline uint64_t findOpenEffect();

inline void collectRoutes(std::vector<RouteTrack>& rows)
{
    readRegions();
    std::vector<uint64_t> tracks, inserts, channels, engines;
    findObjects(tracks, inserts, &channels, &engines);
    scannedEngine = theEngine(engines);
    scannedEngines = (int64_t)engines.size();
    scannedUsb = usbInputs(channels);
    static bool looked = false;                         // once is enough, the program does not change
    if (!looked) { looked = true; scannedMonitor = findMonitorSetter(); scannedSend = findSendSetter(); scannedQuantise = findQuantiseSetter(); scannedOpen = findOpenEffect(); }
    if (g_hardware < 0)
    {
        char code[16] = {};
        if (FILE* f = fopen("/sys/firmware/devicetree/base/inmusic,product-code", "r")) { if (!fgets(code, sizeof code, f)) code[0] = 0; fclose(f); }
        g_hardware = hardwareInputs(code);
    }
    rows.clear();
    std::string name;
    int64_t out = 0;
    for (const uint64_t t : tracks)
        if (rows.size() < 400 && readName(t, name) && readRoute(programOf(t), out)) rows.push_back({ t, peek(t) });
}

// ---- setting an output --------------------------------------------------------------------------------
// The output is mixer parameter 0x145 of a Program, like the volume (7) and pan (10): 1-8 submix, 9-24 output pair.
// Program::setParameter(component, parameter, value) hands it to the audio thread through a queue with a lock, the
// audio thread sets it and tells the screen. (The value at +0x610 is only the copy for the screen: never write that.)
// It is a virtual function, so the object itself says where it is. Before the first call its code has to look as
// expected; offsets in calls and page addresses are masked out. Seen in MPC 3.10.0.49 at 0x2c7a804.
constexpr uint64_t kSetParameterSlot = 0x50;
constexpr uint32_t kMixer = 0x101, kAudioRoute = 0x145, kAudioInput = 0x48a;       // the input: audio tracks only
constexpr uint32_t kSetter[96] = {
    0xd503233f, 0xd10483ff, 0xb0028b43, 0xf9467863, 0xa90d7bfd, 0x910343fd, 0xa90e53f3, 0x2a0203f3,
    0xaa0003f4, 0xa90f5bf5, 0x2a0103f5, 0xf9400062, 0xf90067e2, 0xd2800002, 0x7110967f, 0x540002ec,
    0x51103661, 0x7110327f, 0x540003cd, 0x3200c3e0, 0x9ac12400, 0x36000360, 0xb0028b40, 0xf9467800,
    0xf94067e2, 0xf9400001, 0xeb010042, 0xd2800001, 0x540008e1, 0xa94d7bfd, 0x2a1303e2, 0x2a1503e1,
    0xaa1403e0, 0xa94e53f3, 0xa94f5bf5, 0x910483ff, 0xd50323bf, 0x17ffff52, 0x51301e61, 0x7100603f,
    0x54fffd69, 0x51324260, 0x71001c1f, 0x54fffd69, 0x71113a7f, 0x52808b80, 0x7a401264, 0x54fffce0,
    0xa91063f7, 0x91022296, 0x91020298, 0xf9008bf9, 0x52800020, 0xbd000fe0, 0xb8a002c0, 0xf9404299,
    0x9108a337, 0xaa1703e0, 0x978fa5bd, 0xbd400fe0, 0xf0000044, 0xd0ffffe3, 0x91000084, 0x91330063,
    0x927ef702, 0x91078320, 0x910043e1, 0xa9010fe4, 0xa90253f8, 0x29064ff5, 0xbd003be0, 0x940fce98,
    0xf9400fe3, 0x910083e1, 0xd2800002, 0x12001c13, 0x52800020, 0xd63f0060, 0xaa1703e0, 0x978fa5b3,
    0x36000213, 0xb0028b40, 0xf9467800, 0xf94067e2, 0xf9400001, 0xeb010042, 0xd2800001, 0x540003e1,
    0xa94d7bfd, 0xa94e53f3, 0xa94f5bf5, 0xa95063f7, 0xf9408bf9, 0x910483ff, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSetterMask[96] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0x9f00001f, 0x9f00001f, 0xffc003ff, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};

inline bool isSetter(const uint32_t* v)
{
    for (int i = 0; i < 96; ++i)
        if ((v[i] & kSetterMask[i]) != (kSetter[i] & kSetterMask[i])) return false;
    return true;
}

inline uint64_t g_setter = 0;                           // the one that was checked; script thread only

// The single outputs follow the pairs in the list of the MPC, so their numbers depend on how many pairs there are. The MPC
// takes that from here when it turns a route into its number (0x2b73030): an object at +0x770 of the program, int at +0x1c.
constexpr uint64_t kOutputs = 0x770, kOutputPairs = 0x1c;

inline int64_t outputPairs(uint64_t prog)
{
    const uint64_t o = prog ? peek(prog + kOutputs) : 0;
    int32_t n = 0;
    return o && vstPeek(&n, (const void*)(uintptr_t)(o + kOutputPairs), 4) && n > 0 && n <= 16 ? n : 0;
}

inline uint64_t setterOf(uint64_t prog)
{
    const uint64_t vt = prog ? peek(prog) : 0, fn = vt ? peek(vt + kSetParameterSlot) : 0;
    if (!fn || fn == g_setter) return fn;
#if defined(__aarch64__)
    uint32_t v[96];
    if (!(fn & 3) && vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) && isSetter(v)) return g_setter = fn;
#endif
    return 0;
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
        g_usb = scannedUsb;
        g_monitor = scannedMonitor;
        g_send = scannedSend; g_quantise = scannedQuantise; g_open = scannedOpen;
        g_engine = scannedEngine;
        g_engines = scannedEngines;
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
    uint32_t in = 0;
    const uint64_t prog = programOf(r.track);
    if (isAudioProgram(prog) && vstPeek(&in, (const void*)(uintptr_t)(prog + kAudioProgramInput), 4) && in < 200) vals[1] |= (int64_t)(in + 1) << 16;
    if (g_monitor && readMonitor(prog, in)) vals[1] |= (int64_t)(in + 1) << 24;
}

// vals in: 12, 13 or 14, page, output, input or monitor, hash1, hash2; out: status
inline void writeRoute(int page, int cmd, int64_t code, int64_t h1, int64_t h2, int64_t* vals)
{
    const bool input = cmd == 13;
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (page < 0)
    {
        for (const RouteTrack& r : g_routes)
            if (peek(r.track) == r.vt && setterOf(programOf(r.track))) { vals[0] = 1; vals[1] = g_hardware > 0 ? g_hardware : 0; vals[2] = g_usb; vals[3] = outputPairs(programOf(r.track)); return; }
        return;
    }
    vals[0] = -2;
    if (cmd == 14 ? code < 0 || code > 3 : input ? !isInput(code) : code < 1 || code > 132 || (code > 24 && code < 101)) return;
    readRoutes(page, now);
    if (now[4] != 1 || now[2] != h1 || now[3] != h2) return;
    const uint64_t prog = programOf(g_routes[page].track);
    if (cmd == 14)
    {
        uint32_t x = 0;
        if (!readMonitor(prog, x)) return;
        vals[0] = g_monitor ? 1 : 0;
        if (g_monitor && x != (uint32_t)code) ((void (*)(void*, int))(uintptr_t)g_monitor)((void*)(uintptr_t)(prog + kAudioMonitor), (int)code);
        return;
    }
    if (!input && code > 8)
    {
        const int64_t pairs = outputPairs(prog);
        if (code > 100 ? code - 101 >= 2 * pairs : pairs && code - 9 >= pairs) return;
        if (code > 100) code += 9 + pairs - 101;        // from here on the number in the list of the MPC
    }
    const uint64_t set = setterOf(prog);
    if (input && !isAudioProgram(prog)) return;
    vals[0] = set ? 1 : 0;
    if (set) ((void (*)(void*, uint32_t, uint32_t, float))(uintptr_t)set)((void*)(uintptr_t)prog, kMixer, input ? kAudioInput : kAudioRoute, (float)code);
}

// the hashes of the name of a track into vals[2] and [3]
inline bool nameHashes(uint64_t track, uint64_t vt, int64_t* vals)
{
    char s[129] = {};
    const uint64_t np = track && peek(track) == vt ? peek(track + kNameOff) : 0;
    size_t want = 128;
    while (np && want >= 16 && !vstPeek(s, (const void*)(uintptr_t)np, want)) want /= 2;
    if (!s[0] || strnlen(s, 128) >= 128) return false;
    hashes(s, vals);
    return true;
}

inline void readSend(int page, int64_t* vals)
{
    vals[0] = (int64_t)g_routes.size();
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    if (!g_send || page < 0 || page >= (int)g_routes.size() || !canSend(g_routes[page])) return;
    const RouteTrack& r = g_routes[page];
    uint64_t to = 0;
    if (!vstPeek(&to, (const void*)(uintptr_t)(r.track - kSendValue), 8)) return;
    vals[4] = 1;
    vals[1] = !to ? 1 : nameHashes(to, r.vt, vals) ? 2 : 0;
}

inline void writeSend(int page, int64_t code, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (!g_send) return;
    vals[0] = -2;
    const int64_t n = (int64_t)g_routes.size(), to = (code & 0xffff) - 1;
    if (code < 0 || page < 0 || page >= n || to >= n || !canSend(g_routes[page])) return;
    const RouteTrack& r = g_routes[page];
    if (!nameHashes(r.track, r.vt, now) || now[2] != h1 || now[3] != h2) return;
    uint64_t target = 0;
    if (to >= 0)
    {
        const RouteTrack& t = g_routes[to];
        if (t.vt != r.vt || !canSend(t) || !nameHashes(t.track, t.vt, now) || now[2] != code >> 16) return;
        target = t.track;
        uint64_t at = target;
        for (int i = 0; at && i < 600; ++i)             // no circles, the list of the MPC does not offer them either
        {
            if (at == r.track) { vals[0] = -3; return; }
            if (!vstPeek(&at, (const void*)(uintptr_t)(at - kSendValue), 8)) return;
        }
        if (at) return;
    }
    vals[0] = 1;
    ((void (*)(void*, void*))(uintptr_t)g_send)((void*)(uintptr_t)(r.track - kSendProperty), (void*)(uintptr_t)target);
}

// ---- insert effects ----------------------------------------------------------------------------------
// Inserts: the effects at kSlotVec, one bit per slot at kInsertsOn (set = on). What an effect is called depends on the class of
// its plugin; these are the places its getName() takes the name from, the same in 3.10.0.49, 3.10.1.12 and 3.11.0.12.
constexpr uint64_t kInsertsOn = 0x160;
struct EffectClass { const char* mangled; int kind; uint64_t at; const char* name; };    // kind 0 = always `name`, 1 = String at `at`, 2 = char** at `at`
constexpr EffectClass kEffects[] = {
    { "N4juce17VSTPluginInstanceE", 1, 0x168, "" }, { "16AkaiInsertEffect", 2, 0x1a8, "" }, { "13XpandInsertFX", 1, 0x1c0, "" },
    { "23DrumClipperInsertEffect", 0, 0, "Drum Clipper" }, { "22TouchStripInsertEffect", 0, 0, "TouchFX" },
};

inline bool isClass(uint64_t obj, const char* mangled)  // follows the type information of the object
{
    const uint64_t vt = peek(obj), ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    const size_t n = strlen(mangled) + 1;
    char name[48] = {};
    return np && n <= sizeof name && vstPeek(name, (const void*)(uintptr_t)np, n) && !memcmp(name, mangled, n);
}

inline void readInsert(int page, int64_t slot, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if (page < 0 || page >= (int)g_routes.size()) return;
    const RouteTrack& r = g_routes[page];
    if (!nameHashes(r.track, r.vt, now) || now[2] != h1 || now[3] != h2) return;
    const uint64_t prog = programOf(r.track), ins = prog ? peek(prog + kProgramInserts) : 0;
    if (!ins || !isClass(ins, "7Inserts")) return;
    const uint64_t a = peek(ins + kSlotVec), b = peek(ins + kSlotVec + 8), bits = peek(ins + kInsertsOn);
    if (!a || b <= a || b - a > 8 * 16 || (b - a) % 8 || !bits) return;
    const int64_t n = (int64_t)((b - a) / 8);
    vals[0] = n;
    if (slot < 0 || slot >= n) return;
    vals[0] |= (int64_t)(peek(bits) >> slot & 1) << 8;
    const uint64_t fx = peek(a + 8 * (uint64_t)slot), plugin = fx ? peek(fx + kPluginOff) : 0;
    if (!plugin) return;
    vals[0] |= 1 << 9;
    char name[33] = {};
    for (const EffectClass& c : kEffects)
    {
        if (!isClass(plugin, c.mangled)) continue;
        uint64_t at = c.kind ? peek(plugin + c.at) : 0;
        if (c.kind == 2 && at) at = peek(at);
        if (!c.kind) snprintf(name, sizeof name, "%s", c.name);
        else for (int i = 0; at && i < 32; ++i)         // byte by byte: a short text may be the last thing in its page
            if (!vstPeek(name + i, (const void*)(uintptr_t)(at + (uint64_t)i), 1) || !name[i]) break;
        break;
    }
    const size_t len = strnlen(name, 32);
    for (size_t i = 0; i < len; ++i) if ((unsigned char)name[i] < 32 || name[i] == 127) return;
    char out[32] = {};
    memcpy(out, name, len);
    memcpy(vals + 1, out, 32);
}

// ---- the window of one effect --------------------------------------------------------------------------
// Effects::open(Mixable&, slot, EngineMode&): what a tap on an insert in the mixer of the MPC calls (3.11.0.12: 0x2e5b54c, 3.10.1.12:
// 0x2dc8e8c, 3.10.0.49: 0x2d80fec). It is not virtual, so it is searched by its code, which has to be there exactly once.
// Both objects hang in the engine and are recognised by their class, wherever a firmware puts them.
constexpr uint64_t kMixable = 0x78;                     // this base of a Program is what the function wants
constexpr uint32_t kOpenEffect[46] = {
    0xd503233f, 0xd10243ff, 0x90029244, 0xf9442c84, 0xa9057bfd, 0x910143fd, 0x3941e005, 0xa90653f3,
    0xaa0003f3, 0xf9400080, 0xf90027e0, 0xd2800000, 0x360001a5, 0x90029240, 0xf9442c00, 0xf94027e2,
    0xf9400001, 0xeb010042, 0xd2800001, 0x540039a1, 0xa9457bfd, 0xa94653f3, 0x910243ff, 0xd50323bf,
    0xd65f03c0, 0xa9075bf5, 0xaa0103f6, 0x52800021, 0xa90863f7, 0xaa0303f5, 0x2a0203f7, 0xf944dec0,
    0x3901e261, 0x2a0203e1, 0x97f754d7, 0xaa0003f4, 0xf9401a60, 0xb4000080, 0x97d5509f, 0xeb00029f,
    0x540016e0, 0xaa1503e0, 0x52861f42, 0x52800001, 0x97b6b5e9, 0x910063f8,
};
constexpr uint32_t kOpenEffectMask[46] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff,
};


inline uint64_t findOpenEffect()                        // after readRegions()
{
    uint64_t hit = 0;
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return 0;
    std::vector<unsigned char> buf(kChunk);
    int n = 0;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, buf.data(), sizeof kOpenEffect - 4, [&](uint64_t base, const unsigned char* b, size_t size)
            {
                for (size_t o = 0; o + sizeof kOpenEffect <= size; o += 4)
                {
                    uint32_t v[46];
                    memcpy(v, b + o, 8);
                    if (v[0] != kOpenEffect[0] || v[1] != kOpenEffect[1]) continue;
                    memcpy(v, b + o, sizeof v);
                    if (looksLike(v, kOpenEffect, kOpenEffectMask, 46)) { hit = base + o; ++n; }
                }
            });
    if (n != 1) hit = 0;
#endif
    return hit;
}

// the one object of this class the engine points to, 0 = none or several
inline uint64_t inEngine(const char* mangled)
{
    uint64_t found = 0;
    for (uint64_t o = 8; g_engine && o < 0x1800; o += 8)
    {
        const uint64_t p = peek(g_engine + o);
        if (p < 0x10000 || (p & 7) || p == found || !isClass(p, mangled)) continue;
        if (found) return 0;
        found = p;
    }
    return found;
}

// 1 done or possible (page -1), 0 not in this firmware, -1 wrong thread, -2 another track or no effect there
inline void openEffect(int page, int64_t slot, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    const uint64_t effects = g_open ? inEngine("7Effects") : 0, mode = effects ? inEngine("10EngineMode") : 0;
    vals[1] = g_open != 0; vals[2] = effects != 0; vals[3] = mode != 0;
    if (!mode) return;
    if (page < 0) { vals[0] = 1; return; }
    readInsert(page, slot, h1, h2, now);
    vals[0] = -2;
    if (!(now[0] & 1 << 9)) return;
    const uint64_t prog = programOf(g_routes[page].track);
    vals[0] = 1;
    ((void (*)(void*, void*, int, void*))(uintptr_t)g_open)((void*)(uintptr_t)effects, (void*)(uintptr_t)(prog + kMixable), (int)slot, (void*)(uintptr_t)mode);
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
    if (!lxReadInt(func, 0, &cmd) || cmd < 10 || cmd > 23 || !lxReadInt(func, 1, &page)) return 0;
    if (cmd > 21)
    {
        int64_t slot = 0, h1 = 0, h2 = 0;
        if (!lxReadInt(func, 2, &slot) || !lxReadInt(func, 3, &h1) || !lxReadInt(func, 4, &h2)) return 0;
        if (cmd == 23) trackmap::openEffect((int)page, slot, h1, h2, vals);
        else trackmap::readInsert((int)page, slot, h1, h2, vals);
    }
    else if (cmd == 21) trackmap::setQuantise(page, vals);
    else if (cmd > 18)
    {
        int64_t row = 0;
        if (!lxReadInt(func, 2, &row)) return 0;
        trackmap::clips((int)cmd, page, row, vals);
    }
    else if (cmd > 16) trackmap::settings((int)cmd, vals);
    else if (cmd == 16) trackmap::readSend((int)page, vals);
    else if (cmd >= 12)
    {
        int64_t code = 0, h1 = 0, h2 = 0;
        if (!lxReadInt(func, 2, &code) || !lxReadInt(func, 3, &h1) || !lxReadInt(func, 4, &h2)) return 0;
        if (cmd == 15) trackmap::writeSend((int)page, code, h1, h2, vals);
        else trackmap::writeRoute((int)page, (int)cmd, code, h1, h2, vals);
    }
    else if (cmd == 11) trackmap::readRoutes((int)page, vals);
    else trackmap::read((int)page, vals);
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}

#endif
