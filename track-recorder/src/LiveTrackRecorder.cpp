// LiveTrackRecorder.cpp - records the tracks it sits on, one file each, and is their peak meter.
//
// SPDX-License-Identifier: MIT
//
// Provenance: written from scratch for the OXIE16 project against the official
// MPC Plugin SDK (github.com/inmusic-software/mpc-plugin-builder-sdk, MIT).
// No code from, or derived from, mpc-recorder/Tributary (GPL-3.0-only) was read
// or used; the only facts taken from that project are unprotectable findings
// (inserts run on Gen2 MPCs, inserts sit pre-fader). The Lua bridge contract
// (in-place integer result slots) comes from this project's own, device-proven
// output-recorder/meter.c / tools/live-library.
//
// Design (see README.md in this folder for the full protocol):
//   * The plugin is a 2-in/2-out pass-through: in-place processing means we
//     measure the inputs and write nothing (out and in share memory); only a
//     non-in-place host path triggers a defensive copy.
//   * Every instance registers itself in a shared registry that lives in the
//     .so's globals (the VST host dlopens this library once; all instances
//     share the mapping). The registry is read from the MPC Lua device script
//     through package.loadlib on this same file (oxie16_meter_* exports), so
//     the data never touches the filesystem or MIDI.
//   * Automatic track mapping is non-invasive: the Lua script lazily asks
//     Cmd10 to follow the host's own objects from each track to this plugin
//     (oxie16_trackmap.h), then stores the matching track slot with the
//     assign export. Insert enable/mute state and track names are never changed.
//   * Presets double as a manual fallback slot marker: selecting the
//     program "Meter N" on the instance in track N makes the instance write
//     slot = N-1 into the registry itself (polled from currentProgram() in
//     process(); program 0, the neutral default, never writes). Works with
//     no MPC Lua API at all. The program index also rides in the plugin
//     chunk (saveExtraState), so the marker survives a project reload even
//     if the host does not re-send effSetProgram.

#ifdef __linux__
  #ifndef _GNU_SOURCE
    #define _GNU_SOURCE        // process_vm_readv, before any include
  #endif
#endif

#include "mpc_plugin.h"

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>

#ifdef __linux__
  #include <sys/uio.h>
  #include <unistd.h>
#endif

// ---------------------------------------------------------------------------
// Shared instance registry (one .so image, all instances, one Lua reader)
// ---------------------------------------------------------------------------

std::atomic<int> g_reg_ok{0}, g_reg_fail{0};
class LiveTrackRecorder;

namespace {

constexpr int kMaxMeterInstances = 48;
constexpr int64_t kMeterMagic = 0x4F584D31;    // "OXM1" (read slot 0)

struct MeterRec
{
    std::atomic<int64_t> id;      // 0 = free slot; unique id per instance
    std::atomic<int64_t> blocks;  // process() calls; frozen = host-bypassed/suspended
    std::atomic<int64_t> peak;    // max |L/R| sample x1e6 since the last read
    std::atomic<int64_t> left, right;   // the same for each side
    std::atomic<int64_t> seenLeft, seenRight;   // and once more for the script that only looks: each one has its own "since the last read"
    std::atomic<int64_t> slot;    // track index assigned by the Lua side, -1 = unknown
    std::atomic<int64_t> seen;    // when process() last ran, ms
    std::atomic<int> armed;       // the parameter "Arm Track": the track recorder takes this instance
    LiveTrackRecorder* owner;           // to set the parameters from Lua; only under g_owner_lock
};

MeterRec g_meter[kMaxMeterInstances];
std::atomic<int64_t> g_meter_next_id{1};
std::mutex g_owner_lock;          // never taken by the audio thread
// Parameter 0 is nudged by the host on every prepare, so "Record Tracks" must not be the first.
constexpr int kArm = 0, kRun = 1, kCount = 2;

// "Record Tracks" was switched by hand: 1 = stop, 2 = start. The Lua script fetches it and
// starts or stops the recorder, so the E16 and the mixer page know about it too. Without a script: oxie16_solo.h.
std::atomic<int> g_run_req{0};
std::atomic<int64_t> g_run_at{0};
int64_t now_ms() { return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

// "5/6 tracks armed" on the page: how many inserts there are and how many of them would record. Only those the MPC lets run count: a
// deleted one can live on in its Undo. One instance counts for all, four times a second.
std::atomic<int64_t> g_count_at{0};
std::atomic<int> g_count{0};      // armed << 8 | all
void count_tracks(int64_t now)
{
    int64_t last = g_count_at.load(std::memory_order_relaxed);
    if (now - last < 250 || !g_count_at.compare_exchange_strong(last, now)) return;
    if (now - last > 500) return;                        // the audio stood still: first let every instance run again
    int all = 0, armed = 0;
    for (const MeterRec& r : g_meter)
        if (r.id.load(std::memory_order_relaxed) != 0 && now - r.seen.load(std::memory_order_relaxed) < 1000)
        {
            ++all;
            armed += r.armed.load(std::memory_order_relaxed) != 0;
        }
    g_count.store(armed << 8 | all, std::memory_order_relaxed);
}

MeterRec* meter_register()
{
    for (MeterRec& r : g_meter)
    {
        int64_t freeSlot = 0;
        if (r.id.compare_exchange_strong(freeSlot, g_meter_next_id.fetch_add(1, std::memory_order_relaxed), std::memory_order_relaxed))
        {
            r.blocks.store(0, std::memory_order_relaxed);
            r.peak.store(0, std::memory_order_relaxed);
            r.left.store(0, std::memory_order_relaxed);
            r.right.store(0, std::memory_order_relaxed);
            r.seenLeft.store(0, std::memory_order_relaxed);
            r.seenRight.store(0, std::memory_order_relaxed);
            r.slot.store(-1, std::memory_order_relaxed);
            r.seen.store(0, std::memory_order_relaxed);
            r.armed.store(1, std::memory_order_relaxed);
            g_reg_ok.fetch_add(1);
            return &r;
        }
    }
    g_reg_fail.fetch_add(1);
    return nullptr;
}


}   // namespace

#ifdef __linux__
  // Track mapping + track recorder are device (Linux) features. Their
  // headers use Linux syscalls and are excluded from the Windows native build.
  #include "oxie16_trackmap.h"
  #include "oxie16_stem.h"
  static_assert(stem::kMax == kMaxMeterInstances, "stem instance count");
#endif


// ---------------------------------------------------------------------------
// The plugin
// ---------------------------------------------------------------------------

class LiveTrackRecorder : public mpc::Plugin
{
public:
    static mpc::PluginInfo makeInfo()
    {
        mpc::PluginInfo i;
        i.name = "Track Rec";                             // short, it has to fit on an insert slot; the project is called Live Track Recorder
        i.vendor = "JoeKays";
        i.uniqueId = MPC_FOURCC('O', 'x', 'M', 't');   // == "uid" in plugin.json; never change it, projects find the plugin by it
        i.version = 310;                                // 0.3.1
        i.isInstrument = false;
        i.numInputs = 2;
        i.numOutputs = 2;
        i.tailSamples = 1;                               // no tail
        return i;
    }

    LiveTrackRecorder() : mpc::Plugin(makeInfo())
    {
        for (mpc::Param p : { mpc::boolParam("stem", "Arm Track", true), mpc::boolParam("run", "Record Tracks", false),
                              mpc::intParam("count", "Tracks", 0, 0xffff, 0) })     // only shown; the text comes from formatValue
        {
            p.automatable = false;                       // nothing for an automation lane
            addParam(p);
        }
        m_rec = meter_register();
        if (m_rec != nullptr)
        {
            const std::lock_guard<std::mutex> hold(g_owner_lock);
            m_rec->owner = this;
        }
        // Program 0 doubles as the marker for the Lua preset-name scan
        // (GetPluginPresetName must find a unique name on a metered track).
        addProgram("Track Rec", {});
        for (int t = 1; t <= 16; ++t)
            addProgram(("Meter " + std::to_string(t)).c_str(), {});
    }

    ~LiveTrackRecorder() override
    {
        if (m_rec != nullptr)
        {
            {
                const std::lock_guard<std::mutex> hold(g_owner_lock);
                m_rec->owner = nullptr;
            }
#ifdef __linux__
            stem::on_destroy((int)(m_rec - g_meter));
#endif
            m_rec->slot.store(-1, std::memory_order_relaxed);
            m_rec->id.store(0, std::memory_order_relaxed);   // free the registry slot
            m_rec = nullptr;
        }
    }

    void parameterChanged(int index, float plain) override
    {
        if (index == kArm && m_rec != nullptr) m_rec->armed.store(plain >= 0.5f, std::memory_order_relaxed);
        // not what a project or a preset brings along: see loadExtraState
        if (index == kRun && !m_following && now_ms() - m_born > 3000)
        {
            g_run_at.store(now_ms(), std::memory_order_relaxed);
            g_run_req.store(plain >= 0.5f ? 2 : 1, std::memory_order_release);
        }
    }

    // A parameter follows the mixer page or the recorder. The host hears of it in process().
    void follow(int index, bool on)
    {
        if (getBool(index) == on) return;
        m_following = true;
        set(index, on ? 1.0f : 0.0f);
        m_following = false;
        m_tell.fetch_or(1 << index);
    }

    bool formatValue(int index, float, std::string& out) override
    {
        if (index != kCount) return false;
        const int n = g_count.load(std::memory_order_relaxed);
        out = std::to_string(n >> 8) + "/" + std::to_string(n & 255) + " tracks armed";
        return true;
    }

    int64_t regId() const { return m_rec ? m_rec->id.load(std::memory_order_relaxed) : 0; }

    void process(mpc::ProcessContext& ctx) override
    {
        if (m_rec != nullptr)
        {
            m_rec->blocks.fetch_add(1, std::memory_order_relaxed);
            
#ifdef __linux__
            const int sidx = (int)(m_rec - g_meter);
            const int64_t sep = stem::epoch_enter(sidx);          // IMMER, auch im Leerlauf: haelt die Zykluszaehlung aktuell
            if (stem::g_inst[sidx].state.load(std::memory_order_relaxed) != stem::IDLE)
                stem::on_block(sidx, sep,
                                ctx.numInputs > 0 ? ctx.inputs[0] : nullptr,
                                ctx.numInputs > 1 ? ctx.inputs[1] : nullptr,
                                ctx.numFrames, ctx.sampleRate);
#endif
            



            const int64_t now = now_ms();
            m_rec->seen.store(now, std::memory_order_relaxed);
            count_tracks(now);
            if (const int n = g_count.load(std::memory_order_relaxed); n != m_count)
            {
                m_count = n;
                set(kCount, (float)n);                   // the MPC reads the text again when the value changes
                m_tell.fetch_or(1 << kCount);
            }
            if (const int tell = m_tell.exchange(0))
                for (int i = 0; i < numParams(); ++i)
                    if (tell >> i & 1) notifyHostParameterChanged(i);

            // Preset marker: "Meter 1".."Meter 16" (program 0 = neutral).
            // Polled every block so the host switching presets at any time is
            // picked up; the staging swap from loadExtraState lands here too.
            const int pr = currentProgram();
            if (pr >= 1 && pr <= 16)
                m_rec->slot.store(pr - 1, std::memory_order_relaxed);
        }

        const float* inL = ctx.numInputs > 0 ? ctx.inputs[0] : nullptr;
        const float* inR = ctx.numInputs > 1 ? ctx.inputs[1] : nullptr;
        const int n = ctx.numFrames;

        // Peak of each side, and of both together (one ring per cell; max(L,R) like the ALSA tap).
        float pl = 0.0f, pr = 0.0f;
        if (inL != nullptr)
            for (int i = 0; i < n; ++i) { float a = inL[i]; if (a < 0.0f) a = -a; if (a > pl) pl = a; }
        if (inR != nullptr)
            for (int i = 0; i < n; ++i) { float a = inR[i]; if (a < 0.0f) a = -a; if (a > pr) pr = a; }

        if (m_rec != nullptr)
        {
            raise(m_rec->peak, pl > pr ? pl : pr);
            raise(m_rec->left, pl); raise(m_rec->seenLeft, pl);
            raise(m_rec->right, inR != nullptr ? pr : pl); raise(m_rec->seenRight, inR != nullptr ? pr : pl);
        }

        // Pass-through. In-place (the MPC host contract for effects) means the
        // output buffers ARE the input buffers: nothing to copy. Copy only if a
        // host ever hands us separate buffers.
        if (ctx.outputs != nullptr && n > 0)
        {
            if (inL != nullptr && ctx.numOutputs > 0 && ctx.outputs[0] != inL)
                for (int i = 0; i < n; ++i) ctx.outputs[0][i] = inL[i];
            if (inR != nullptr && ctx.numOutputs > 1 && ctx.outputs[1] != inR)
                for (int i = 0; i < n; ++i) ctx.outputs[1][i] = inR[i];
        }
    }

private:
    static void raise(std::atomic<int64_t>& to, float p)
    {
        const int64_t q = (int64_t)(p * 1.0e6f + 0.5f);
        int64_t cur = to.load(std::memory_order_relaxed);
        while (q > cur && !to.compare_exchange_weak(cur, q, std::memory_order_relaxed))
            ;
    }
    MeterRec* m_rec = nullptr;
    std::atomic<bool> m_following{false};
    std::atomic<int> m_tell{0};
    std::atomic<int> m_count{0};    // what the page shows
    const int64_t m_born = now_ms();
    int m_stagedProgram = -1;   // from loadExtraState (UI thread), swapped in reset()
public:
    // The program index rides in the chunk so a "Meter N" marker survives a
    // project reload even if the host never re-sends effSetProgram.
    void saveExtraState(std::vector<uint8_t>& out) override
    {
        const uint32_t pr = (uint32_t)currentProgram();
        out.push_back((uint8_t)(pr & 0xff));
        out.push_back((uint8_t)((pr >> 8) & 0xff));
        out.push_back((uint8_t)((pr >> 16) & 0xff));
        out.push_back((uint8_t)((pr >> 24) & 0xff));
    }
    void loadExtraState(const uint8_t* data, size_t size) override
    {
        m_count.store(-1);                               // the count of back then came along
        g_run_req.store(0);                              // "Record Tracks" as it was when the project was saved: no reason to start
        if (size < 4) return;
        uint32_t v = (uint32_t)data[0] | ((uint32_t)data[1] << 8)
                   | ((uint32_t)data[2] << 16) | ((uint32_t)data[3] << 24);
        if (v <= 16) m_stagedProgram = (int)v;   // staging: applied in reset()
    }
    void reset() override
    {
        if (m_stagedProgram >= 0 && m_stagedProgram <= 16)
            setProgram(m_stagedProgram);
        m_stagedProgram = -1;
    }
};

#ifdef __linux__
namespace {

// The switch "Arm Track" of one instance, from the Lua side. The value goes into the
// parameter, so the MPC shows it and saves it with the project.
void meter_arm(int64_t id, bool on)
{
    const std::lock_guard<std::mutex> hold(g_owner_lock);
    for (MeterRec& r : g_meter)
        if (id != 0 && r.id.load(std::memory_order_relaxed) == id && r.owner != nullptr) r.owner->follow(kArm, on);
}

// Called with every read: hands on what was switched by hand, otherwise "Record Tracks"
// of every instance shows whether the recorder runs.
int meter_run()
{
    const int st = stem::state_agg();
    const bool runs = st == stem::ARMED || st == stem::REC;
    const int req = g_run_req.load(std::memory_order_acquire);
    if (req != 0)
    {
        if (now_ms() - g_run_at.load(std::memory_order_relaxed) < 100) return 0;   // a project load takes it back, see loadExtraState
        int mine = req;                                  // a script and our own thread may look at the same time
        if (g_run_req.compare_exchange_strong(mine, 0) && (req == 2) != runs) return req;
    }
    const std::lock_guard<std::mutex> hold(g_owner_lock);
    for (MeterRec& r : g_meter)
        if (r.owner != nullptr) r.owner->follow(kRun, runs);
    return 0;
}

}   // namespace
#endif

#ifdef __linux__
  #include "oxie16_solo.h"
OXIE16_TRACKMAP_ENTRY(LiveTrackRecorder)
#else
MPC_PLUGIN_ENTRY(LiveTrackRecorder)
#endif

// ---------------------------------------------------------------------------
// Lua bridge: in-place integer result slots, the meter.c/livelib
// contract (the MPC exports no Lua C API; the caller passes INTEGER literals,
// we validate the frame and replace only the value unions with lua_Integer
// bits, leaving the caller's type tags alone).
//
// build.py links with tools/exports.map, which by default keeps ONLY
// VSTPluginMain. The SDK checkout's exports.map needs our two symbols added:
//   { global: VSTPluginMain; oxie16_meter_read; oxie16_meter_assign; local: *; };
// (one-line patch in the SDK checkout, see README.md).
// ---------------------------------------------------------------------------

namespace {

// The Lua bridge is ONLY valid on 64-bit targets: the mirrored layout (TValue
// stride 16, lua_State offsets 16/32) was device-proven on the MPC Live III
// (arm64, Lua 5.4). On 32-bit MPCs both differ (different lua_State offsets,
// TValue 12 bytes), so the bridge refuses the call there: lxFrame returns
// null, the exported functions leave the caller's argument slots untouched,
// the Lua side keeps its own (wrong) magic and treats the registry as
// unavailable. The meter itself (process(), registry, presets) runs everywhere.
// Lua 5.4 leading-field mirrors, device-verified in this project's
// tools/live-library and output-recorder/meter.c. LxValue holds no
// pointers, so its layout (16 bytes) is valid on every target.
struct LxValue
{
    unsigned char v[8];    // value union
    unsigned char tt;
    unsigned char pad[7];
};
static_assert(sizeof(LxValue) == 16, "TValue");

#if UINTPTR_MAX == UINT64_MAX

// lua_State prefix mirror: pointer-bearing, only valid on 64-bit (see above).
struct LxState
{
    void* next;
    unsigned char tt, marked, status, allowhook;
    unsigned short nci;
    unsigned char* top;
    void* global;
    unsigned char** ci;
};
static_assert(offsetof(LxState, top) == 16, "lua_State.top");
static_assert(offsetof(LxState, ci) == 32, "lua_State.ci");
constexpr unsigned char kLxThread = 8;    // LUA_TTHREAD
constexpr unsigned char kLxNumFlt = 0x03; // LUA_TNUMBER | (0 << 4)
constexpr unsigned char kLxNumInt = 0x13; // LUA_TNUMBER | (1 << 4)

#ifdef __linux__
static int lxPeek(void* dst, const void* src, unsigned long n)
{
    struct iovec l = {dst, (size_t)n};
    struct iovec r = {(void*)src, (size_t)n};
    return process_vm_readv((int)getpid(), &l, 1, &r, 1, 0) == (long)n;
}
#else
static int lxPeek(void* dst, const void* src, unsigned long n)
{
    if (src == nullptr) return 0;
    memcpy(dst, src, n);
    return 1;
}
#endif

static bool lxIsNumber(unsigned char tt) { return tt == kLxNumFlt || tt == kLxNumInt; }

// Frame layout check: results ARE the arg slots of this very call.
static unsigned char* lxFrame(void* L, int nargs)
{
    LxState s;
    memset(&s, 0, sizeof s);
    if (!lxPeek(&s, L, sizeof s) || s.tt != kLxThread) return nullptr;
    unsigned char* func = nullptr;
    if (!lxPeek(&func, s.ci, sizeof func)) return nullptr;
    if (s.top - func != 16 * (nargs + 1)) return nullptr;
    return func;
}

static bool lxWriteInt(unsigned char* func, int index, int64_t value)
{
    LxValue v;
    if (!lxPeek(&v, func + 16 * (index + 1), sizeof v)) return false;
    memcpy(v.v, &value, 8);                 // value union only; tag stays
    memcpy(func + 16 * (index + 1), &v, sizeof v);
    return true;
}

static bool lxReadInt(unsigned char* func, int index, int64_t* out)
{
    LxValue v;
    if (!lxPeek(&v, func + 16 * (index + 1), sizeof v)) return false;
    if (!lxIsNumber(v.tt)) return false;
    memcpy(out, v.v, 8);
    return true;
}

#else   // 32-bit: Lua bridge disabled (layout unproven there), see above.
        // The exported functions still exist (exports.map, loadlib) but the
        // frame check fails first, so they refuse the call and touch no
        // memory: the caller keeps its own argument slots, the Lua side sees
        // the wrong magic and treats the registry as unavailable.
static int lxPeek(void*, const void*, unsigned long) { return 0; }
static bool lxIsNumber(unsigned char) { return false; }
static unsigned char* lxFrame(void*, int) { return nullptr; }
static bool lxWriteInt(unsigned char*, int, int64_t) { return false; }
static bool lxReadInt(unsigned char*, int, int64_t*) { return false; }
#endif

}   // namespace


#ifdef __linux__
  #define OXIE16_STEM_EXPORT
  #include "oxie16_stem.h"
  #undef OXIE16_STEM_EXPORT

  #define OXIE16_TRACKMAP_EXPORT
  #include "oxie16_trackmap.h"
  #undef OXIE16_TRACKMAP_EXPORT
#endif


extern "C" MPC_EXPORT int oxie16_meter_read(void* L)
{
    // 2 + 16*5 int slots:
    //   [0] magic, [1] instance count,
    //   then per instance i: id, blocks, peak (x1e6, max-since-last-read),
    //   assigned slot (-1 unknown), sides: 1 << 48 | left << 24 | right
    //   (x1e6, at most 24 bits; older builds: always 0). 1 << 49 = there is a
    //   "Arm Track" switch, 1 << 50 = it is on. 1 << 51 / 1 << 52, once: "Record
    //   Stems" was switched off / on by hand on some instance.
    // First argument 1 = only look: peak and that "once" stay for the script in charge, which calls with 0. The sides are counted for
    // both on their own (OXIE16.lua and WebMixer.lua run side by side), so neither misses a peak the other one read.
    constexpr int kN = 2 + kMaxMeterInstances * 5;
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;
    for (int i = 0; i < kN; ++i)
    {
        LxValue v;
        if (!lxPeek(&v, func + 16 * (i + 1), sizeof v) || !lxIsNumber(v.tt)) return 0;
    }
    int64_t mode = 0;
    const bool look = lxReadInt(func, 0, &mode) && mode == 1;
    const auto take = [](std::atomic<int64_t>& x) { return x.exchange(0, std::memory_order_relaxed); };

    int64_t vals[kN];
    vals[0] = kMeterMagic;
    int count = 0;
    int w = 2;
    int64_t run = 0;
#ifdef __linux__
    if (!look) { solo::g_script_at.store(now_ms(), std::memory_order_relaxed); run = meter_run(); }
#endif
    for (int i = 0; i < kMaxMeterInstances; ++i)
    {
        const int64_t id = g_meter[i].id.load(std::memory_order_relaxed);
        vals[w] = id;
        vals[w + 1] = (id != 0) ? g_meter[i].blocks.load(std::memory_order_relaxed) : 0;
        vals[w + 2] = (id != 0) ? (look ? g_meter[i].peak.load(std::memory_order_relaxed) : take(g_meter[i].peak)) : 0;
        vals[w + 3] = (id != 0) ? g_meter[i].slot.load(std::memory_order_relaxed) : -1;
        vals[w + 4] = 0;
        if (id != 0)
        {
            const int64_t top = (1 << 24) - 1;
            const int64_t l = take(look ? g_meter[i].seenLeft : g_meter[i].left), r = take(look ? g_meter[i].seenRight : g_meter[i].right);
            vals[w + 4] = (int64_t)(g_meter[i].armed.load(std::memory_order_relaxed) ? 7 : 3) << 48 | run << 51 | (l < top ? l : top) << 24 | (r < top ? r : top);
            run = 0;
        }
        if (id != 0) ++count;
        w += 5;
    }
    vals[1] = count;

    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;  // the count is REQUIRED: the interpreter hands the caller this
}              // many of the arg slots as results (meter.c's proven contract:
               // out_nums(...) ? 16 : 0). With return 0 the caller gets an
               // empty result set (the 12.12.2026 "mi probe: read bad" lesson).

extern "C" MPC_EXPORT int oxie16_meter_assign(void* L)
{
    // (id, track, placeholder) -> (status, id, track): Lua writes the
    // Cmd10 name-matched instance -> track-slot relation. status: 1 = assigned, 0 =
    // unknown id, -1 = bad call. The caller MUST pass a third dummy integer:
    // results are the arg slots, so lxFrame needs as many arg slots as
    // results; with 2 args it refuses the call (returns 0, caller sees
    // nil,nil,nil -- the 12.12.2026 d5 probe run).
    constexpr int kN = 3;
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;

    int64_t id = 0, slot = 0, status = -1;
    if (!lxReadInt(func, 0, &id) || !lxReadInt(func, 1, &slot))
    {
        // fall through with status -1
    }
    else
    {
        status = 0;
        for (MeterRec& r : g_meter)
        {
            if (r.id.load(std::memory_order_relaxed) == id)
            {
                r.slot.store(slot, std::memory_order_relaxed);
                status = 1;
#ifdef __linux__
                if (slot >= 0 && slot < stem::kMaxSlots)
                {
                    const std::string& nm = trackmap::nameForId(id);
                    if (!nm.empty())
                        stem::sanitize_copy(stem::g_slotname[slot], sizeof stem::g_slotname[slot], nm.c_str());
                }
#endif
                break;
            }
        }
    }

    int64_t vals[kN] = {status, id, slot};
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;  // same as read: the count selects how many arg slots the
}               // caller receives (0 = no results)
