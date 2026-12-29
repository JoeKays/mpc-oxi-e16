// Host test for cmd 10: stand-ins with the host's class names and field offsets, so the scan resolves
// real RTTI. Checks a drum track, a mixer channel (submix), an instance in no insert list and effClose.
// Linux only; writes /data/tmp/oxie16-map.txt if that folder exists.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "mpc_plugin.h"
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>
#include "../src/oxie16_trackmap.h"

std::atomic<int> g_reg_ok{0}, g_reg_fail{0};      // LiveTrackRecorder.cpp has them

class Meter : public mpc::Plugin
{
public:
    static mpc::PluginInfo info() { mpc::PluginInfo i; i.name = "Track Rec"; i.vendor = "JoeKays"; i.uniqueId = MPC_FOURCC('O', 'x', 'M', 't'); i.numInputs = 2; i.numOutputs = 2; return i; }
    Meter() : mpc::Plugin(info()) { static int next = 1; id_ = next++; }
    int64_t regId() const { return id_; }
    void process(mpc::ProcessContext&) override {}
private: int64_t id_;
};
OXIE16_TRACKMAP_ENTRY(Meter)

static unsigned char g_frame[16 * 8];
static unsigned char* lxFrame(void*, int) { return g_frame; }
static bool lxReadInt(unsigned char* f, int i, int64_t* o) { memcpy(o, f + 16 * (i + 1), 8); return true; }
static bool lxWriteInt(unsigned char* f, int i, int64_t v) { memcpy(f + 16 * (i + 1), &v, 8); return true; }
#define OXIE16_TRACKMAP_EXPORT
#include "../src/oxie16_trackmap.h"

static VstIntPtr host(AEffect*, VstInt32 op, VstInt32, VstIntPtr, void*, float) { return op == audioMasterVersion ? 2400 : 0; }

// like the host: the plugin pointer lives in a secondary base of InsertEffect at +0xa0 ...
struct InsBase { virtual ~InsBase() {} char pad[0x98] = {}; };
struct InsSecond { virtual ~InsSecond() {} uint64_t pad[5] = {}; uint64_t plugin = 0; char tail[0x260] = {}; };
struct InsertEffect : InsBase, InsSecond {};
struct Inserts { virtual ~Inserts() {} char pad[0xb8] = {}; std::vector<InsertEffect*> slots; char tail[0x400] = {}; };
struct Program { virtual ~Program() {} char pad[0xa28] = {}; Inserts* inserts = nullptr; char tail[0x400] = {}; };
static_assert(sizeof(Program) == 0xa30 + 8 + 0x400, "inserts at +0xa30");
struct TrackX { uint64_t pad[20] = {}; Program* owner = nullptr; };
// ... and name, X and the program of a mixer channel live in a secondary base of 5Track
struct TrackView;
struct TrackHead { virtual ~TrackHead() {} char pad[0x7f8] = {}; TrackView* sendTo = nullptr; char pad2[0x10] = {}; };   // the pointer at +0x800
static_assert(sizeof(TrackHead) == 0x818, "the second base at +0x818");
struct TrackView
{
    virtual ~TrackView() {}
    char pad0[0x50] = {};
    const char* name = nullptr;          // +0x58
    char pad1[0x118] = {};
    TrackX* x = nullptr;                 // +0x178
    char pad2[0x270] = {};
    Program* strip = nullptr;            // +0x3f0
    int type = 0;                        // +0x3f8
    char tail[0x7c] = {};
};
struct Track : TrackHead, TrackView {};

static Track* volatile g_tracks[3];      // keeps the stand-ins from being optimised away

static Program* programWith(AEffect* fx, size_t slot)
{
    InsertEffect* effect = new InsertEffect; effect->plugin = (uint64_t)fx->resvd2;
    Inserts* list = new Inserts; list->slots.assign(4, nullptr); list->slots[slot] = effect;
    Program* program = new Program; program->inserts = list;
    return program;
}

static void call(int64_t page, int64_t* v, int64_t cmd = 10, int64_t a = 0, int64_t b = 0, int64_t c = 0, bool refused = false)
{
    memset(g_frame, 0, sizeof g_frame);
    const int64_t args[5] = { cmd, page, a, b, c };
    for (int i = 0; i < 5; ++i) lxWriteInt(g_frame, i, args[i]);
    if ((oxie16_meter_vst(nullptr) != 5) != refused) { printf("cmd %d: refused or not\n", (int)cmd); _exit(1); }
    for (int i = 0; i < 5; ++i) lxReadInt(g_frame, i, &v[i]);
}

static int64_t snapshot(int64_t* v)
{
    call(0, v);
    if (v[0] != -1) { printf("scan is not asynchronous\n"); _exit(1); }
    for (int wait = 0; wait < 6000 && v[0] == -1; ++wait) { usleep(10000); call(0, v); }
    return v[0];
}

static bool rowIs(const int64_t* v, const char* name)
{
    if (!name) return v[4] == 0;
    uint32_t a = 2166136261u, b = 5381u;
    for (const unsigned char* p = (const unsigned char*)name; *p; ++p) { a = (a ^ *p) * 16777619u; b = b * 33u + *p; }
    return v[4] == 1 && (uint32_t)v[2] == a && (uint32_t)v[3] == b;
}

int main()
{
    static char wrapper[4][64];
    std::vector<AEffect*> fx;
    for (int i = 0; i < 4; ++i)
    {
        fx.push_back(VSTPluginMain(host));
        fx.back()->resvd2 = (VstIntPtr)wrapper[i];       // the host's per-instance object
    }
    Track* drum = new Track; drum->name = strdup("Drum Track"); drum->x = new TrackX; drum->x->owner = programWith(fx[0], 3);
    Track* submix = new Track; submix->name = strdup("Submix 1"); submix->strip = programWith(fx[1], 0);
    Track* audio = new Track; audio->name = strdup("Audio 001"); audio->strip = programWith(fx[3], 3);     // over X: a program without its inserts
    audio->x = new TrackX; audio->x->owner = new Program;
    g_tracks[0] = drum; g_tracks[1] = submix; g_tracks[2] = audio;

    const char* expected[4] = { "Drum Track", "Submix 1", nullptr, "Audio 001" };
    int64_t v[5] = {};
    if (snapshot(v) != 4) { printf("rows=%lld, expected 4\n", (long long)v[0]); return 1; }
    for (int page = 0; page < 4; ++page)
    {
        if (page) call(page, v);
        if (v[1] != page + 1 || !rowIs(v, expected[page]))
        { printf("wrong row: page=%d id=%lld valid=%lld\n", page, (long long)v[1], (long long)v[4]); return 1; }
    }
    fx[2]->dispatcher(fx[2], 1, 0, 0, nullptr, 0.0f);    // effClose removes the instance
    if (snapshot(v) != 3) { printf("rows=%lld after effClose, expected 3\n", (long long)v[0]); return 1; }
    call(0, v, 11, 0, 0, 0, true);
    printf("track map: ok\n");
    return 0;
}
