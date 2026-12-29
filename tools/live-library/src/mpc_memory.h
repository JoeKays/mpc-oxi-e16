// mpc_memory.h - reading the memory of the MPC software from inside it, and finding its objects by their class.
// Everything foreign is read through vstPeek, a wrong address gives nothing instead of a crash. Linux only.
// Used by the Live Library (this folder) and by the Live Track Recorder plugin (../../../track-recorder). One copy per library: build with hidden visibility.
#ifndef MPC_MEMORY_H
#define MPC_MEMORY_H

#include <algorithm>
#include <atomic>
#include <memory>
#include <stdio.h>
#include <string.h>
#include <string>
#include <thread>
#include <utility>
#include <vector>
#include <dlfcn.h>
#include <pthread.h>
#include <sched.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <sys/uio.h>

namespace livelib {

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

inline bool isClass(uint64_t obj, const char* mangled)  // follows the type information of the object
{
    const uint64_t vt = peek(obj), ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    const size_t n = strlen(mangled) + 1;
    char name[48] = {};
    return np && n <= sizeof name && vstPeek(name, (const void*)(uintptr_t)np, n) && !memcmp(name, mangled, n);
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

// The pointer in the track itself comes first: the MPC's own script functions take it for every kind of track (Track + 0xc08). On audio
// tracks the way over X can lead to another program, one without the inserts of the track.
inline uint64_t programOf(uint64_t track)
{
    const uint64_t strip = peek(track + kTrackProgram);
    if (strip && !(strip & 7) && isProgram(strip)) return strip;
    const uint64_t x = peek(track + kTrackX), owner = x ? peek(x + kXOwner) : 0;
    return owner && !(owner & 7) && isProgram(owner) ? owner : 0;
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

// the worker must not outlive this .so: pin it in memory once
inline void pin()
{
    static bool done = false;
    Dl_info info{};
    if (!done && dladdr((const void*)(uintptr_t)&pin, &info) && info.dli_fname)
        done = dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE) != nullptr;
}

// Every library with a scan of its own takes this in its worker thread. One at a time: a scan would find the other's copies of objects.
struct ScanLock
{
    // The name stays: the Live Track Recorder 0.3 has it too, and only one of them may scan at a time.
    int fd = open("/dev/shm/mpclib.scan", O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    ScanLock() { if (fd >= 0) flock(fd, LOCK_EX); }
    ~ScanLock() { if (fd >= 0) close(fd); }
    ScanLock(const ScanLock&) = delete;
};

}   // namespace livelib
#endif
