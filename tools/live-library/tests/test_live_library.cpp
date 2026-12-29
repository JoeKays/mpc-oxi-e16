// Host test for livelib: stand-ins with the class names and field offsets of the MPC, so the scan resolves real RTTI and the calls land
// in functions of this file. The arguments go through a made up lua_State. Linux only. Build and run: sh tools/live-library/test.sh
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>
#include "../src/live-library.cpp"

// like the host: the plugin pointer lives in a secondary base of InsertEffect at +0xa0 ...
struct InsBase { virtual ~InsBase() {} char pad[0x98] = {}; };
struct InsSecond { virtual ~InsSecond() {} uint64_t pad[5] = {}; uint64_t plugin = 0; char tail[0x260] = {}; };
struct InsertEffect : InsBase, InsSecond {};
struct Inserts { virtual ~Inserts() {} char pad[0xb8] = {}; std::vector<InsertEffect*> slots; char tail[0x400] = {}; };
#define V(n) virtual void v##n() {}                      // the destructor takes two places, setParameter is at +0x50
namespace juce { struct VSTPluginInstance { virtual ~VSTPluginInstance() {} char pad[0x160] = {}; const char* name = nullptr; }; }   // +0x168
struct AkaiInsertEffect { virtual ~AkaiInsertEffect() {} char pad[0x1a0] = {}; const char** info = nullptr; };                       // +0x1a8
struct DrumClipperInsertEffect { virtual ~DrumClipperInsertEffect() {} };
struct Effects { virtual ~Effects() {} void* mixable = nullptr; int slot = -1; void* mode = nullptr; int n = 0; };
struct EngineMode { virtual ~EngineMode() {} int x = 0; };
static void openWindow(void* e, void* mixable, int slot, void* mode) { auto* f = (Effects*)e; f->mixable = mixable; f->slot = slot; f->mode = mode; ++f->n; }
struct OtherEffect { virtual ~OtherEffect() {} };
struct Program { virtual ~Program() {} V(0) V(1) V(2) V(3) V(4) V(5) V(6) V(7) virtual void setParameter(uint32_t component, uint32_t parameter, float value); char pad[0x608] = {}; int dest = 2, sub = 0; uint64_t bits = 3; char pad2[0x150] = {}; struct Outputs { char pad[0x1c] = {}; int pairs = 15; }* outputs = new Outputs; char pad3[0x2b8] = {}; Inserts* inserts = nullptr; char tail[0x400] = {}; };
static_assert(sizeof(Program) == 0xa30 + 8 + 0x400, "route at +0x610, inserts at +0xa30");
struct AudioProgram : Program { char more[0x3dc8 - sizeof(Program)] = {}; uint32_t monitor = 2; char more2[0x3f0c - 0x3dcc] = {}; uint32_t input = 0; char end[64] = {}; };
static_assert(sizeof(AudioProgram) > 0x3f10, "input at +0x3f0c");
struct MpcAudioIOChannelTypes { virtual ~MpcAudioIOChannelTypes() {} char pad[0x48] = {}; uint64_t usb = 24, device = 0; bool in = true, out = true; };
struct Block { char b[4096] = {}; template <class T> void put(size_t at, T v) { memcpy(b + at, &v, sizeof v); } };
static int g_saves = 0;
struct Project { virtual ~Project() {} Block at; };
struct MpcEngine { virtual ~MpcEngine() {} V(0) V(1) V(2) V(3) V(4) virtual void load() {} virtual void save() { ++g_saves; } Block at; };   // load at +0x38, save at +0x40
static_assert(offsetof(MpcEngine, at) == 8, "the data right behind the vtable pointer");
// the clip matrix: the state of a slot at +0x20, that of a row at +0x170
#define V8(n) V(n##0) V(n##1) V(n##2) V(n##3) V(n##4) V(n##5) V(n##6) V(n##7)
struct MpcClipLanes { virtual ~MpcClipLanes() {} V(0) V(1) virtual int slot(uint64_t c, uint64_t r) const { return c < 3 && r < 9 ? (int)(c + r + 1) : 0; }
    V(10) virtual std::shared_ptr<void> clip(uint64_t c, uint64_t r) const { return c == 2 && r == 1 ? held : nullptr; } V(12) V(13) V(14) V(15) V(16) V(17) V8(2) V8(3) V8(4) V(50) V(51) V(52) V(53) V(54) V(55) V(56)
    virtual uint64_t colour(uint64_t r) const { return r == 1 ? 0x1ff112233ULL : 0x77; } virtual const char* const& name(uint64_t r) const { static const char* n[2] = { "", "Row one has a rather long name, longer than 32" }; return n[r == 1]; }
    virtual int row(uint64_t r) const { return r < 9 ? 4 : 0; }
    virtual livelib::Follow follow(uint64_t r) const { return r == 1 ? now : livelib::Follow{}; } virtual void setFollow(uint64_t r, const livelib::Follow* f) { last = (int)r; now = *f; }
    virtual void take(uint64_t r) { snap = (int)r; } virtual void forget(uint64_t) { snap = 0; } V(62) V(63) virtual void noTempo(uint64_t) { bpm = 0; }
    virtual bool has(uint64_t r) const { return snap == (int)r; } virtual uint64_t tempo(uint64_t) const { uint32_t x; memcpy(&x, &bpm, 4); return bpm > 0 ? x | 1ULL << 32 : 0; }
    Block at; std::shared_ptr<void> held; livelib::Follow now = {}; int last = 0, snap = 0; float bpm = 0; };
struct Keys { V(0) V(1) V(2) V(3) virtual const void* key(uint64_t c) const { return (const char*)this + c; } };
static struct { void* factory; int value; uint64_t sequence; const void* key; int row; int n; } g_clip;
// Q-Link mode and LEARN: the classes have the names of the MPC, the places are those of its objects
struct QLinkModeController { virtual ~QLinkModeController() {} Block at; };
struct Learn { Block at; };
struct Holder { Block at; };
struct ProjectControlAssignment { virtual ~ProjectControlAssignment() {} void* pad = nullptr; Block* data = new Block; };
struct Control { Block at; std::vector<std::shared_ptr<ProjectControlAssignment>> targets; };
#define V4(n) V(n##0) V(n##1) V(n##2) V(n##3)
struct UndoableAssignableControlGroup                   // getControl +0xe8 = 29th, removeTarget +0x1b0 = 54th; the destructor is the first two
{
    virtual ~UndoableAssignableControlGroup() {}
    V4(a) V4(b) V4(c) V4(d) V4(e) V4(f) V(g0) V(g1) V(g2)
    virtual std::shared_ptr<void> getControl(uint64_t i) { return i < 2 ? control : nullptr; }
    V4(h) V4(i) V4(j) V4(k) V4(l) V4(m)
    virtual void removeTarget(void* c, int n) { if (c == control.get()) { control->targets.erase(control->targets.begin() + n); layout(); } }
    std::shared_ptr<Control> control = std::make_shared<Control>();
    void layout() { control->at.put(0x3b8, control->targets.data()); control->at.put(0x3c0, control->targets.data() + control->targets.size()); }
};
struct Group { char pad[0x138] = {}; UndoableAssignableControlGroup in; };
static Group* g_group = nullptr;
static void qMode(void* c, const int* to) { ((QLinkModeController*)c)->at.put<int>(0xb8 - 8, *to); }
static uint64_t qGroup(void*, int mode) { return mode == 1 ? (uint64_t)(uintptr_t)g_group : 0; }
static void qFlag(void* p, int x) { ((char*)p)[0x1b] = (char)x; }
static void qInt(void* p, int x) { memcpy((char*)p + 0x1c, &x, 4); }
static void setClip(void* f, int value, uint64_t sequence, const void* key, int row) { g_clip = { f, value, sequence, key, row, g_clip.n + 1 }; }
static void setEnd(void* f, int value) { g_clip.factory = f; g_clip.value = value; ++g_clip.n; }
struct MixableMeter { virtual ~MixableMeter() {} virtual void enable(bool x) { on = x; if (!x) l = r = 1e-5f; } char pad[0x2c] = {}; float l = 1e-5f, r = 1e-5f; char pad2[0x10] = {}; bool on = false; char tail[8] = {}; };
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

static Track* volatile g_tracks[2];      // keeps the stand-ins from being optimised away

static Program* programWith(void* fx, size_t slot)
{
    InsertEffect* effect = new InsertEffect; effect->plugin = (uint64_t)fx;
    Inserts* list = new Inserts; list->slots.assign(4, nullptr); list->slots[slot] = effect;
    Program* program = new Program; program->inserts = list;
    return program;
}

static int64_t g_frame[2 * 6];                           // the function and its five arguments, 16 bytes each: value, type
static bool lua(int64_t cmd, int64_t page, int64_t a, int64_t b, int64_t c, int type = 0x13, int more = 0)
{
    const int64_t args[5] = { cmd, page, a, b, c };
    for (int i = 0; i < 5; ++i) { g_frame[2 * i + 2] = args[i]; g_frame[2 * i + 3] = type; }
    struct { void* next; unsigned char tt, rest[7]; void* top; void* global; void* ci; } state = { nullptr, { 8 }, {}, g_frame + 12 + 2 * more, nullptr, nullptr };
    void* func = g_frame; state.ci = &func;
    return live_library_call(&state) == 5;
}
static void call(int64_t page, int64_t* v, int64_t cmd, int64_t a = 0, int64_t b = 0, int64_t c = 0)
{
    if (!lua(cmd, page, a, b, c)) { printf("cmd %d: refused\n", (int)cmd); _exit(1); }
    for (int i = 0; i < 5; ++i) v[i] = g_frame[2 * i + 2];
}

static bool rowIs(const int64_t* v, const char* name)
{
    if (!name) return v[4] == 0;
    uint32_t a = 2166136261u, b = 5381u;
    for (const unsigned char* p = (const unsigned char*)name; *p; ++p) { a = (a ^ *p) * 16777619u; b = b * 33u + *p; }
    return v[4] == 1 && (uint32_t)v[2] == a && (uint32_t)v[3] == b;
}

static int g_sets = 0;
static void setSend(void* property, void* to) { *(void**)((char*)property + 0x20) = to; ++g_sets; }
static void setMonitor(void* property, int x) { *(int*)((char*)property + 0x50) = x; ++g_sets; }
void Program::setParameter(uint32_t component, uint32_t parameter, float value)
{
    const int x = (int)value;
    if (parameter == 0x48a) { static_cast<AudioProgram*>(this)->input = (uint32_t)x; ++g_sets; return; }
    if (component != 0x101 || parameter != 0x145) { printf("wrong parameter\n"); _exit(1); }
    const int pairs = outputs->pairs, one = x - 9 - pairs;   // like 0x2a7d8c0 of the MPC
    dest = x < 9 ? 1 : 2; sub = x < 9 ? x - 1 : one < 0 ? x - 9 : one / 2; bits = x < 9 || one < 0 ? 3 : 1 + one % 2; ++g_sets;
}

int main()
{
    Track* drum = new Track; drum->name = strdup("Drum Track"); drum->x = new TrackX; drum->x->owner = programWith(nullptr, 3);
    Track* submix = new Track; submix->name = strdup("Submix 1"); submix->strip = programWith(nullptr, 0);
    g_tracks[0] = drum; g_tracks[1] = submix;
    {   // an audio track: its own pointer counts, over X there is a program without its inserts
        Track* t = new Track; t->strip = programWith(nullptr, 3); t->x = new TrackX; t->x->owner = new Program;
        const uint64_t view = (uint64_t)static_cast<TrackView*>(t);
        if (livelib::programOf(view) != (uint64_t)t->strip) { printf("program of an audio track\n"); return 1; }
        t->strip = nullptr; if (livelib::programOf(view) != (uint64_t)t->x->owner) { printf("program over X\n"); return 1; }
        delete t;
    }
    int64_t v[5] = {};
    call(0, v, 0); if (v[0] != 1 || v[1] != livelib::kInterface) { printf("version\n"); return 1; }
    if (lua(10, 0, 0, 0, 0) || lua(33, 0, 0, 0, 0) || lua(-1, 0, 0, 0, 0) || lua(17, 0, 0, 0, 0, 4) || lua(17, 0, 0, 0, 0, 0x13, 1)) { printf("not refused\n"); return 1; }
    Block* seq = new Block; Block* rec = new Block; Block* recorder = new Block; Block* head = new Block; Block* metro = new Block; Block* clip = new Block; Block* matrix = new Block;
    static MpcEngine* volatile engine; engine = new MpcEngine; static MpcEngine* volatile empty; empty = new MpcEngine;
    engine->at.put(0x5f8 - 8, seq); engine->at.put(0x4b8 - 8, clip); engine->at.put(0xa80 - 8, matrix); seq->put(0x698, recorder); recorder->put(0x778, head); head->put(0x130, rec); seq->put(0x690, metro);
    rec->put<uint8_t>(603, 1); rec->put<int>(1636, 3); rec->put<int>(780, 1); rec->put<int>(2452, 1); clip->put<int>(104, 7); matrix->put<uint8_t>(168, 1); metro->put<int>(280, 2);
    call(0, v, 17); if (v[0]) { printf("settings before the scan\n"); return 1; }
    // cmd 11: the outputs, also of a track without a meter, and live
    Track* plain = new Track; plain->name = strdup("Plain"); plain->x = new TrackX; plain->x->owner = new Program;
    static Track* volatile keep = plain; (void)keep;
    auto routes = [&](int64_t& n) { int w = 0; do { call(-1, v, 11); usleep(10000); } while (v[0] == -1 && ++w < 6000); n = v[0]; };
    auto out = [&](const char* name) -> int64_t { int64_t r = -1; for (int p = 0; p < 9; ++p) { call(p, v, 11); if (p < v[0] && rowIs(v, name)) r = v[1]; } return r; };
    int64_t n = 0;
    call(-1, v, 11); if (v[0] != -1) { printf("route scan is not asynchronous\n"); return 1; }
    routes(n);
    if (n != 3 || out("Plain") != 9 || out("Drum Track") != 9 || out("Submix 1") != 9) { printf("routes: %lld rows\n", (long long)n); return 1; }
    const struct { int dest, sub; uint64_t bits; int64_t code; } want[] = { { 1, 0, 3, 1 }, { 1, 7, 3, 8 }, { 2, 1, 3, 10 }, { 2, 1, 1, 103 }, { 2, 1, 2, 104 }, { 0, 0, 3, 0 }, { 77, 0, 3, -1 } };
    for (const auto& k : want)
    {
        Program* p = plain->x->owner; p->dest = k.dest; p->sub = k.sub; p->bits = k.bits;
        if (out("Plain") != k.code) { printf("route %d/%d/%d is %lld\n", k.dest, k.sub, (int)k.bits, (long long)out("Plain")); return 1; }
    }
    plain->x->owner->dest = 1; plain->name = strdup("Renamed");
    if (out("Renamed") != 1) { printf("renamed track lost\n"); return 1; }
    // cmd 12: setting it, with a stand-in for the function of the MPC
    int page = -1;
    for (int p = 0; p < 3; ++p) { call(p, v, 11); if (rowIs(v, "Renamed")) { page = p; break; } }
    const int64_t h1 = v[2], h2 = v[3];
    call(page, v, 12, 9, h1, h2);
    if (v[0] != 0) { printf("set without the function: %lld\n", (long long)v[0]); return 1; }
    livelib::g_setter = (*(uint64_t**)plain->x->owner)[10];     // as if its code had been checked
    call(-1, v, 12); if (v[0] != 1) { printf("not possible: %lld\n", (long long)v[0]); return 1; }
    call(page, v, 12, 9, h1 + 1, h2);
    if (v[0] != -2 || g_sets) { printf("set on another track\n"); return 1; }
    for (const int64_t code : { 1, 8, 9, 23, 101, 102, 129, 130, 10 })
    {
        call(page, v, 12, code, h1, h2);
        if (v[0] != 1 || out("Renamed") != code) { printf("set %lld: failed\n", (long long)code); return 1; }
    }
    for (const int64_t code : { 0, 24, 25, 100, 131, 133 }) { call(page, v, 12, code, h1, h2); if (v[0] != -2 || g_sets != 9) { printf("set out of range: %lld\n", (long long)code); return 1; } }
    call(-1, v, 12); if (v[3] != 15) { printf("pairs: %lld\n", (long long)v[3]); return 1; }
    plain->x->owner->outputs->pairs = 77; call(page, v, 12, 101, h1, h2); if (v[0] != -2 || g_sets != 9) { printf("single output without the number of pairs\n"); return 1; }
    plain->x->owner->outputs->pairs = 15;
    std::thread([&] { call(-1, v, 12); }).join();
    if (v[0] != -1) { printf("allowed on another thread\n"); return 1; }
    // cmd 13: the input of an audio track
    AudioProgram* audio = new AudioProgram; audio->input = 3; plain->x->owner = audio;
    static MpcAudioIOChannelTypes* volatile io = new MpcAudioIOChannelTypes; (void)io;
    livelib::g_hardware = 2;
    routes(n);
    call(-1, v, 12); if (v[0] != 1 && v[0] != 0) { printf("inputs: status %lld\n", (long long)v[0]); return 1; }
    livelib::g_setter = (*(uint64_t**)audio)[10];
    call(-1, v, 12); if (v[0] != 1 || v[1] != 2 || v[2] != 24) { printf("inputs: %lld + %lld\n", (long long)v[1], (long long)v[2]); return 1; }
    if (out("Renamed") >> 16 != 4 /* and no monitor without its function */ || out("Drum Track") >> 16) { printf("input is %lld\n", (long long)(out("Renamed") >> 16)); return 1; }
    int drumPage = -1;
    for (int p = 0; p < n; ++p) { call(p, v, 11); if (rowIs(v, "Renamed")) page = p; if (rowIs(v, "Drum Track")) drumPage = p; }
    for (const int64_t raw : { 0, 13, 16, 43 }) { call(page, v, 13, raw, h1, h2); if (v[0] != 1 || (out("Renamed") >> 16) - 1 != raw) { printf("input %lld failed\n", (long long)raw); return 1; } }
    const int sets = g_sets;
    for (const int64_t raw : { -1, 14, 15, 44 }) { call(page, v, 13, raw, h1, h2); if (v[0] != -2) { printf("input out of range\n"); return 1; } }
    call(drumPage, v, 11); { const int64_t a = v[2], b = v[3]; call(drumPage, v, 13, 1, a, b); }
    if (v[0] != -2 || g_sets != sets) { printf("input of a drum track\n"); return 1; }
    // cmd 14: the monitor of an audio track
    call(page, v, 14, 1, h1, h2); if (v[0] != 0 || audio->monitor != 2) { printf("monitor without the function\n"); return 1; }
    livelib::g_monitor = (uint64_t)(uintptr_t)&setMonitor;
    if (out("Renamed") >> 24 != 3 || (out("Renamed") >> 16 & 0xff) != 44 || out("Drum Track") >> 16) { printf("monitor is %lld\n", (long long)(out("Renamed") >> 24)); return 1; }
    for (const int64_t x : { 0, 1, 2, 3 }) { call(page, v, 14, x, h1, h2); if (v[0] != 1 || audio->monitor != x || (out("Renamed") >> 24) - 1 != x) { printf("monitor %lld failed\n", (long long)x); return 1; } }
    const int before = g_sets;
    for (const int64_t x : { -1, 4 }) { call(page, v, 14, x, h1, h2); if (v[0] != -2) { printf("monitor out of range\n"); return 1; } }
    call(page, v, 14, 1, h1 + 1, h2); if (v[0] != -2) { printf("monitor of another track\n"); return 1; }
    call(drumPage, v, 11); { const int64_t a = v[2], b = v[3]; call(drumPage, v, 14, 1, a, b); }
    if (v[0] != -2 || g_sets != before) { printf("monitor of a drum track\n"); return 1; }
    audio->monitor = 77; if (out("Renamed") >> 24) { printf("another layout\n"); return 1; }
    const uint32_t there[3] = { 0xd287af02, 0x8b020000, 0x17e16610 }, other[3] = { 0xd287af02, 0x8b020000, 0x97e16610 };
    if (livelib::monitorCall(there, 0x25ec19c) != 0x1e459e4 - 0 || livelib::monitorCall(other, 0x25ec19c)) { printf("branch %llx\n", (unsigned long long)livelib::monitorCall(there, 0x25ec19c)); return 1; }
    // cmd 15 and 16: Send To
    submix->type = 8;
    int64_t dh1 = 0, dh2 = 0; call(drumPage, v, 11); dh1 = v[2]; dh2 = v[3];
    int subPage = -1; for (int p = 0; p < n; ++p) { call(p, v, 11); if (rowIs(v, "Submix 1")) subPage = p; }
    const int64_t sh1 = (call(subPage, v, 11), v[2]), toDrum = (drumPage + 1) | dh1 << 16, toPlain = (page + 1) | h1 << 16;
    call(page, v, 16); if (v[1] || v[4]) { printf("send without the function\n"); return 1; }
    call(page, v, 15, toDrum, h1, h2); if (v[0] != 0 || plain->sendTo) { printf("send set without the function\n"); return 1; }
    livelib::g_send = (uint64_t)(uintptr_t)&setSend;
    call(page, v, 16); if (v[0] != n || v[1] != 1 || v[4] != 1) { printf("send: none is %lld\n", (long long)v[1]); return 1; }
    call(subPage, v, 16); if (v[1] || v[4]) { printf("a submix sends\n"); return 1; }
    call(page, v, 15, toDrum, h1, h2); if (v[0] != 1 || plain->sendTo != static_cast<TrackView*>(drum)) { printf("send failed: %lld\n", (long long)v[0]); return 1; }
    call(page, v, 16); if (v[1] != 2 || !rowIs(v, "Drum Track")) { printf("send is %lld\n", (long long)v[1]); return 1; }
    const int sent = g_sets;
    call(drumPage, v, 15, toPlain, dh1, dh2); if (v[0] != -3) { printf("a circle: %lld\n", (long long)v[0]); return 1; }
    call(page, v, 15, toPlain, h1, h2); if (v[0] != -3) { printf("to itself\n"); return 1; }
    for (const int64_t bad : { toDrum + ((int64_t)1 << 16), (int64_t)(subPage + 1) | sh1 << 16, (int64_t)500, (int64_t)-1 }) { call(page, v, 15, bad, h1, h2); if (v[0] != -2) { printf("send to nothing: %lld\n", (long long)v[0]); return 1; } }
    call(page, v, 15, 0, h1, h2 + 1); if (v[0] != -2 || g_sets != sent) { printf("send of another track\n"); return 1; }
    plain->type = 6; call(page, v, 15, 0, h1, h2); if (v[0] != -2) { printf("an audio track sends\n"); return 1; } plain->type = 3;
    call(page, v, 15, 0, h1, h2); if (v[0] != 1 || plain->sendTo) { printf("send: not off\n"); return 1; }
    livelib::g_hardware = 4; if (livelib::isInput(14) || livelib::isInput(15) || !livelib::isInput(13) || !livelib::isInput(16) || !livelib::isInput(43) || livelib::isInput(44)) { printf("14 pairs\n"); return 1; }
    if (livelib::hardwareInputs("ACVG") != 2 || livelib::hardwareInputs("ACV8")) { printf("device\n"); return 1; }
    // cmd 17 and 18: the settings
    call(0, v, 18); if (v[0] || g_saves) { printf("saved with a function nobody checked\n"); return 1; }
    livelib::g_save = (*(uint64_t**)(MpcEngine*)engine)[8];
    call(0, v, 17); if (v[0] != 1 || v[1] != (1 | 3 << 4 | 1 << 8 | 1 << 12 | 1 << 16) || v[2] != 7 || v[3] != 2) { printf("settings: %lld %llx %lld\n", (long long)v[0], (long long)v[1], (long long)v[2]); return 1; }
    call(0, v, 18); if (v[0] != 1 || g_saves != 1) { printf("not saved: %lld\n", (long long)v[0]); return 1; }
    std::thread([&] { call(0, v, 18); }).join(); if (v[0] != -1 || g_saves != 1) { printf("saved on another thread\n"); return 1; }
    rec->put<int>(1636, 77); call(0, v, 18); if (v[0] || g_saves != 1) { printf("another layout\n"); return 1; }
    call(0, v, 17); if (v[0] || v[1] != 2) { printf("no reason\n"); return 1; } rec->put<int>(1636, 0);
    // cmd 19 and 20: the clip matrix
    call(0, v, 19, 0); if (v[0]) { printf("no matrix there\n"); return 1; }
    MpcClipLanes* lanes = new MpcClipLanes; Block* tracks = new Block; Block* players = new Block; Block* n1 = new Block; Block* n2 = new Block; Block* player = new Block;
    static uint64_t columns[3] = { 0x1111111, 0x2222222, 0x3333333 }; char* table = new char[0xe0 * 3](); table[0xe0 * 2] = 1;
    engine->at.put(0xdc8 - 8, lanes); lanes->at.put(0x348 - 8, recorder); lanes->at.put(0x370 - 8, tracks); recorder->put(0x788, players);
    tracks->put(8, columns); tracks->put(16, columns + 3); players->put(0x140, n1); players->put(0x158, n2); n1->put(0, players->b + 0x140); n2->put(0, players->b + 0x158);
    n1->put(272, columns[0]); n2->put(272, columns[2]); n2->put(176, 2); n2->put(496, table); n2->put(504, table + 0xe0 * 3); n2->put(544, player);
    n1->put(176, 1); n1->put(496, table); n1->put(504, table + 0xe0 * 3); n1->put(544, player);      // slot 1 has no clip
    player->put<int64_t>(184, 960); player->put<int64_t>(296, 3840); player->put<int64_t>(304, 1920); player->put<int64_t>(392, 2880);
    call(0, v, 19, 0); if (v[0]) { printf("a function nobody checked\n"); return 1; }
    uint64_t* vt = *(uint64_t**)lanes; livelib::g_slotState = vt[4]; livelib::g_rowState = vt[46];
    call(1, v, 19, 2); if (v[0] != 1 || v[1] != 0x54 || v[2] != 0x65 || v[4] != 0x87) { printf("states: %llx %llx\n", (long long)v[1], (long long)v[2]); return 1; }
    auto at = [&](int c) { call(0, v, 20, 0); return (int)((const unsigned char*)(v + 2))[c]; };
    if (at(2) != 62 || at(0) != 255 || at(1) != 255 || at(3) != 255 || v[1] != 0x444444444) { printf("progress: %d, rows %llx\n", at(2), (long long)v[1]); return 1; }
    player->put<char>(480, 1); if (at(2) != 83) { printf("before the loop: %d\n", at(2)); return 1; }
    player->put<char>(136, 1); player->put<char>(176, 1); player->put<int64_t>(184, 2400); if (at(2) != 125) { printf("in the loop: %d\n", at(2)); return 1; }
    player->put<int64_t>(184, 9999); if (at(2) != 250) { printf("past the end\n"); return 1; }
    n2->put(0, n2->b); at(2);                              // a list that never ends
    n2->put(0, (uint64_t)0x4242424242); if (at(2) != 250) { printf("a broken list\n"); return 1; }
    std::thread([&] { call(0, v, 20, 0); }).join(); if (v[0]) { printf("the matrix on another thread\n"); return 1; }
    // cmd 24-28: a clip, a row, the arrangement
    {
        call(2, v, 24, 1); if (v[0]) { printf("a clip from a class nobody checked\n"); return 1; }
        livelib::g_lanes = (uint64_t)vt; lanes->at.put<uint64_t>(0x68 - 8, 3); lanes->at.put<uint64_t>(0x90 - 8, 9);
        auto clip = std::make_shared<Block>(); lanes->held = clip; Block* sign = new Block; Block* node = new Block;
        clip->put<int>(0x328, 0); clip->put<int>(0x3a0, 7680); clip->put<int>(0x418, 960); clip->put<int>(0x490, 3840); clip->put<int>(0x2d0, 5); clip->put<int>(0x5c0, 1); clip->put<uint32_t>(0x618, 0xff40e080); clip->put<char>(0x510, 1);
        call(2, v, 24, 1); if (v[0] != 1 || v[1] != 7680LL << 32 || v[2] != (960 | 3840LL << 32) || v[3] != (0xff40e080LL | 5LL << 32 | 1LL << 40 | 1LL << 44) || v[4]) { printf("a clip: %lld %llx %llx %llx\n", (long long)v[0], (long long)v[1], (long long)v[2], (long long)v[3]); return 1; }
        clip->put(0x268 + 8, sign); sign->put(0x30, node); node->put(0, sign->b + 0x30); node->put<int>(0x10, 7); node->put<int>(0x14, 480);
        call(2, v, 24, 1); if (v[4] != (7 | 480 << 16)) { printf("time signature: %llx\n", (long long)v[4]); return 1; }
        if (clip.use_count() != 2) { printf("the clip is not given back: %ld\n", clip.use_count()); return 1; }
        for (const auto& p : { std::pair<int, int>{ 1, 1 }, { 3, 1 }, { 2, 0 }, { 2, 9 }, { -1, 1 } }) { call(p.first, v, 24, p.second); if (v[0] != -2) { printf("no clip at %d %d\n", p.first, p.second); return 1; } }
        clip->put<int>(0x5c0, 9); call(2, v, 24, 1); if (v[0] != -3) { printf("another kind of clip\n"); return 1; } clip->put<int>(0x5c0, 1);
        lanes->now = { 3840, 5, 0, 1, {} }; lanes->bpm = 98.5f; lanes->snap = 1;
        float bpm; call(1, v, 25); memcpy(&bpm, v + 3, 4); if (v[0] != 1 || v[1] != 0x1ff112233LL || v[2] != (3840 | 6LL << 32) || bpm != 98.5f || (v[3] >> 32) != 3) { printf("a row: %llx %llx %llx\n", (long long)v[1], (long long)v[2], (long long)v[3]); return 1; }
        call(2, v, 25); if (v[0] != 1 || v[1] || v[2] || (v[3] >> 33)) { printf("a plain row\n"); return 1; } call(9, v, 25); if (v[0] != -2) { printf("no such row\n"); return 1; }
        call(1, v, 26); if (v[0] != 1 || memcmp(v + 1, "Row one has a rather long name, longer than 32", 32)) { printf("name of a row\n"); return 1; } call(2, v, 26); if (v[1] || v[4]) { printf("no name\n"); return 1; }
        Block* all = new Block; Block* song = new Block; Block* factory = new Block; Keys* keys = new Keys;
        call(0, v, 27); if (v[0]) { printf("no sequence\n"); return 1; }
        lanes->at.put(0x300 - 8, all); all->put(0x1c8, song); song->put<int>(0x258, 1920); song->put<int>(0x2d0, 9600);
        rec->put<char>(0x4b, 1); rec->put<int>(0xe4, 2); rec->put<int>(0xe8, 1); rec->put<int>(0xec, 30); rec->put<int>(0x12c, 6);
        call(0, v, 27); if (v[0] != 1 || v[1] != (1920 | 9600LL << 32) || v[2] != (2 | 1 << 20 | 30LL << 32 | 1LL << 62) || v[3] != 6) { printf("arrangement: %llx %llx %llx\n", (long long)v[1], (long long)v[2], (long long)v[3]); return 1; }
        auto set = [&](int what, int c, int r, int64_t x, int64_t more = 0) { call(what, v, 28, c | r << 16, x, more); return v[0]; };
        if (set(0, 2, 1, 1)) { printf("set without a factory\n"); return 1; } lanes->at.put(0x2f0 - 8, factory);
        if (set(0, 2, 1, 1)) { printf("set without the function\n"); return 1; }
        for (int i = 0; i < 5; ++i) livelib::g_set[i] = (uint64_t)(uintptr_t)&setClip;
        livelib::g_set[5] = livelib::g_set[6] = (uint64_t)(uintptr_t)&setEnd;
        if (set(0, 2, 1, 1) || g_clip.n) { printf("set without the key of the track\n"); return 1; }
        lanes->at.put(0x178 - 8, *(uint64_t*)keys); livelib::g_trackKey = (*(uint64_t**)keys)[4];
        if (set(0, 2, 1, 1) != 1 || g_clip.factory != factory || g_clip.value != 1 || g_clip.sequence || g_clip.row != 1 || g_clip.key != (char*)lanes + 0x178 + 2) { printf("not set: %lld\n", (long long)v[0]); return 1; }
        if (set(2, 2, 1, 0xff102030) != 1 || (uint32_t)g_clip.value != 0xff102030) { printf("colour\n"); return 1; }
        const int n = g_clip.n;
        if (set(0, 2, 1, 2) != -2 || set(1, 2, 1, 12) != -2 || set(3, 2, 1, -1) != -2 || set(0, 1, 1, 1) != -2 || set(0, 2, 0, 1) != -2 || set(20, 2, 1, 1) != -2 || g_clip.n != n) { printf("nonsense was set\n"); return 1; }
        if (set(5, 0, 0, 960) != 1 || g_clip.value != 960 || set(6, 0, 0, -1) != -2) { printf("loop of the arrangement\n"); return 1; }
        if (set(16, 0, 1, 9 + 3, 1920) != 1 || lanes->now.action != 12 || lanes->now.pos != 1920 || !lanes->now.valid || lanes->last != 1) { printf("follow action\n"); return 1; }
        if (set(16, 0, 1, 9 + 9, 1920) != -2 || set(16, 0, 1, 4, 100) != -2 || set(16, 0, 0, 4, 960) != -2 || set(16, 0, 1, -1) != 1 || lanes->now.valid) { printf("no such follow action\n"); return 1; }
        if (set(17, 0, 4, 0) != 1 || lanes->snap != 4 || set(18, 0, 4, 0) != 1 || lanes->snap || set(19, 0, 1, 0) != 1 || lanes->bpm > 0) { printf("snapshot\n"); return 1; }
        std::thread([&] { set(0, 2, 1, 1); }).join(); if (v[0] != -1) { printf("set on another thread\n"); return 1; }
    }
    // the other firmware: the engine has everything elsewhere
    for (int fw = 0; fw < 2; ++fw)
    {
    const uint64_t moves[2][4][2] = { { { 0x5f8, 0x608 }, { 0x4b8, 0x4c8 }, { 0xa80, 0xaa0 }, { 0xdc8, 0xde8 } }, { { 0x608, 0x610 }, { 0x4c8, 0x4d0 }, { 0xaa0, 0xab0 }, { 0xde8, 0xe00 } } };
    for (const auto& m : moves[fw]) { uint64_t p; memcpy(&p, engine->at.b + m[0] - 8, 8); engine->at.put<uint64_t>(m[0] - 8, 0); engine->at.put(m[1] - 8, p); }
    seq->put<uint64_t>(0x698, 0); seq->put<uint64_t>(0x690, 0); seq->put(0x6b0, recorder); seq->put(0x6a8, metro);
    if (at(2) != 250 || v[0] != 1) { printf("clips of the other firmware\n"); return 1; }
    call(0, v, 17); if (v[0] != 1 || v[2] != 7 || v[3] != 2) { printf("settings of the other firmware\n"); return 1; }
    }
    // cmd 22: the insert effects
    {
        routes(n); int dp = -1; int64_t a = 0, b = 0;
        for (int p = 0; p < n; ++p) { call(p, v, 11); if (rowIs(v, "Drum Track")) { dp = p; a = v[2]; b = v[3]; } }
        Inserts* list = drum->x->owner->inserts; static uint64_t bits = 0x5; const char* info[1] = { "Air Reverb" };
        auto fx = [&](int slot, void* plugin) { InsertEffect* f = new InsertEffect; f->plugin = (uint64_t)plugin; list->slots[slot] = f; };
        call(dp, v, 22, 0, a, b); if (v[0]) { printf("inserts without their switches\n"); return 1; }
        *(uint64_t**)((char*)list + 0x160) = &bits;
        auto* vst = new juce::VSTPluginInstance; vst->name = "A plugin with a very long name, longer than 32"; auto* akai = new AkaiInsertEffect; akai->info = info;
        fx(0, vst); fx(1, akai); fx(2, new DrumClipperInsertEffect); fx(3, new OtherEffect);
        auto is = [&](int slot, int64_t state, const char* name) { call(dp, v, 22, slot, a, b); char t[33] = {}; memcpy(t, v + 1, 32); return v[0] == state && !strcmp(t, name); };
        if (!is(0, 0x304, "A plugin with a very long name, ") || !is(1, 0x204, "Air Reverb") || !is(2, 0x304, "Drum Clipper") || !is(3, 0x204, "")) { printf("inserts: %llx %.32s\n", (long long)v[0], (char*)(v + 1)); return 1; }
        list->slots[1] = nullptr; if (!is(1, 4, "") || !is(4, 4, "") || !is(-1, 4, "")) { printf("an empty insert: %llx\n", (long long)v[0]); return 1; }
        akai->info = (const char**)0x4242424242; fx(1, akai); if (!is(1, 0x204, "")) { printf("a broken name\n"); return 1; }
        call(dp, v, 22, 0, a + 1, b); if (v[0]) { printf("inserts of another track\n"); return 1; }
        // cmd 23: the window of one effect
        call(-1, v, 23); if (v[0] || v[1]) { printf("window without the function\n"); return 1; }
        livelib::g_open = (uint64_t)(uintptr_t)&openWindow; static Effects* volatile effects; effects = new Effects; static EngineMode* volatile mode; mode = new EngineMode;
        call(-1, v, 23); if (v[0] || !v[1] || v[2]) { printf("window without the objects\n"); return 1; }
        livelib::g_engine = (uint64_t)(uintptr_t)(MpcEngine*)engine; engine->at.put(0x700 - 8, (Effects*)effects); engine->at.put(0x720 - 8, (Effects*)effects); engine->at.put(0x210 - 8, (EngineMode*)mode);
        call(-1, v, 23); if (v[0] != 1 || effects->n) { printf("window: %lld %lld %lld\n", (long long)v[1], (long long)v[2], (long long)v[3]); return 1; }
        call(dp, v, 23, 2, a, b); if (v[0] != 1 || effects->n != 1 || effects->slot != 2 || effects->mode != mode || effects->mixable != (char*)drum->x->owner + 0x78) { printf("window of an effect\n"); return 1; }
        list->slots[1] = nullptr; call(dp, v, 23, 1, a, b); if (v[0] != -2) { printf("window of nothing\n"); return 1; }
        call(dp, v, 23, 2, a, b + 1); if (v[0] != -2) { printf("window of another track\n"); return 1; } call(99, v, 23, 2, a, b); if (v[0] != -2 || effects->n != 1) { printf("window of no track\n"); return 1; }
        std::thread([&] { call(dp, v, 23, 2, a, b); }).join(); if (v[0] != -1) { printf("window on another thread\n"); return 1; }
        engine->at.put(0x720 - 8, new Effects); call(dp, v, 23, 2, a, b); if (v[0] || effects->n != 1) { printf("two of them\n"); return 1; }
        engine->at.put<uint64_t>(0x700 - 8, 0); engine->at.put<uint64_t>(0x720 - 8, 0);
        call(99, v, 22, 0, a, b); if (v[0]) { printf("inserts of no track\n"); return 1; }
        call(0, v, 17);
    }
    // cmd 29: the meters of the MPC
    {
        routes(n); int dp = -1, sp = -1;
        for (int p = 0; p < n; ++p) { call(p, v, 11); if (rowIs(v, "Drum Track")) dp = p; if (rowIs(v, "Submix 1")) sp = p; }
        call(dp, v, 29, sp, -1, 999); if (v[0] != 1 || v[1] || v[2] || v[3] || v[4]) { printf("meters where there are none: %llx\n", (long long)v[1]); return 1; }
        auto* post = new ((char*)drum->x->owner + 0x570) MixableMeter; auto* bus = new ((char*)submix->strip + 0x570) MixableMeter;
        MixableMeter* notes[2] = { new ((char*)drum + 0x5c8) MixableMeter, new ((char*)drum + 0x620) MixableMeter };
        call(dp, v, 29, sp, -1, -1); if (v[1] || post->on) { printf("meters without the known function\n"); return 1; }
        livelib::g_meterEnable = (uint64_t)(uintptr_t)+[](void* m, bool x) { ((MixableMeter*)m)->enable(x); };
        call(dp | 1 << 16, v, 29, -1, -1, -1); if (!(v[1] >> 48 & 1) || post->on || notes[0]->on) { printf("switched on while a window is open\n"); return 1; }
        call(dp, v, 29, sp, -1, -1); if (!post->on || !bus->on || !notes[0]->on || !notes[1]->on) { printf("meters are off\n"); return 1; }
        post->l = 0.5f; post->r = 2.0f; notes[0]->l = 0.8f; notes[1]->r = 0.4f; bus->l = NAN; bus->r = 50.0f;
        call(-1, v, 29, dp, sp, -1);
        if (v[1] || v[4] || (v[2] & 0xfffff) != 50000 || (v[2] >> 20 & 0xfffff) != 200000 || (v[2] >> 40 & 0xff) != 102 || v[2] >> 48 != 3) { printf("meters: %llx\n", (long long)v[2]); return 1; }
        if ((v[3] & 0xfffff) || (v[3] >> 20 & 0xfffff) != 1000000 || v[3] >> 40 != 1 << 8) { printf("meters of a submix: %llx\n", (long long)v[3]); return 1; }
        notes[0]->l = 64.0f; call(dp, v, 29, -1, -1, -1); if ((v[1] >> 40 & 0xff) != 64) { printf("velocity like MIDI\n"); return 1; }
        std::thread([&] { call(dp, v, 29, -1, -1, -1); }).join(); if (v[0] != -1 || v[1]) { printf("meters on another thread\n"); return 1; }
        call(0, v, 17);
    }
    // cmd 30-32: Q-Link mode and LEARN
    {
        call(-1, v, 30); if (v[0] || v[1] != 2) { printf("Q-Links without the functions: %lld %lld\n", (long long)v[0], (long long)v[1]); return 1; }
        const uint64_t f[5] = { (uint64_t)(uintptr_t)&qMode, (uint64_t)(uintptr_t)&qGroup, (uint64_t)(uintptr_t)&qInt, (uint64_t)(uintptr_t)&qFlag, (uint64_t)(uintptr_t)&qInt };
        memcpy(livelib::g_q, f, sizeof f);
        call(-1, v, 30); if (v[0] || v[1] != 3) { printf("Q-Links without the objects: %lld %lld\n", (long long)v[0], (long long)v[1]); return 1; }
        auto* holder = new Holder; auto* ctrl = new QLinkModeController; auto* learn = new Learn; g_group = new Group;
        holder->at.put(0x158, ctrl); holder->at.put(0x08, learn); for (const int p : { 0x38, 0x58, 0x78, 0x98 }) learn->at.put(p + 0x10, learn->at.b + p + 8);
        engine->at.put(0xdc0 - 8, holder);
        call(-1, v, 30); if (v[0] != 1 || v[1] != 1 << 9 || v[2] != -1) { printf("Q-Links: %lld %llx\n", (long long)v[0], (long long)v[1]); return 1; }
        call(0, v, 32, 1); call(0, v, 30); if ((v[1] & 255) != 1 || v[2] != -1) { printf("a group nobody checked\n"); return 1; }
        livelib::g_qGroup = *(uint64_t*)&g_group->in;
        call(0, v, 30); if (v[0] != 1 || v[2] != 0) { printf("no assignments: %lld\n", (long long)v[2]); return 1; }
        for (const int id : { 7, 8, 9 }) { auto a = std::make_shared<ProjectControlAssignment>(); a->data->put<int>(8, id); a->data->put<int>(0x18, 257); a->data->put(0x10, drum); g_group->in.control->targets.push_back(a); }
        g_group->in.layout();
        call(1, v, 30); if (v[2] != 3) { printf("assignments: %lld\n", (long long)v[2]); return 1; }
        call(1, v, 31, 1); if (v[0] != 1 || v[1] != 8 || v[2] != 257 || v[3] != (int64_t)(uintptr_t)drum) { printf("assignment: %lld %lld\n", (long long)v[0], (long long)v[1]); return 1; }
        call(1, v, 31, 3); if (v[0] != -3) { printf("an assignment that is not there\n"); return 1; } call(5, v, 31, 0); if (v[0] != -3) { printf("a Q-Link without a control\n"); return 1; }
        call(5, v, 32, 1, 1, 7); if (v[0] != -3 || g_group->in.control->targets.size() != 3) { printf("removed something else\n"); return 1; }
        call(5, v, 32, 1, 1, 8); call(1, v, 31, 1); if (v[1] != 9 || g_group->in.control.use_count() != 1) { printf("not removed, or a reference is left\n"); return 1; }
        call(1, v, 32, 1); call(2, v, 32, 0); call(3, v, 32, 1); call(4, v, 32, 2); call(-1, v, 30); if (v[1] != (1 | 1 << 8 | 1 << 10 | 2 << 12)) { printf("LEARN: %llx\n", (long long)v[1]); return 1; }
        for (const int what : { 0, 1, 2, 3, 4, 6, -1 }) { call(what, v, 32, 15); if (v[0] != -3) { printf("no such change: %d\n", what); return 1; } }
        std::thread([&] { call(0, v, 32, 2); }).join(); if (v[0] != -1) { printf("Q-Links on another thread\n"); return 1; }
        engine->at.put(0xdd0 - 8, holder); call(-1, v, 30); if (v[0] != 1) { printf("the same object twice\n"); return 1; }
        learn->at.put<int>(0x58 + 0x1c, 9); call(-1, v, 30); if (v[0] || v[1] != 3) { printf("nonsense in LEARN\n"); return 1; } learn->at.put<int>(0x58 + 0x1c, 0);
        livelib::g_engine = 0; for (int w = 0; (call(-1, v, 30), v[0] == -2) && w < 6000; ++w) usleep(10000);
        if (v[0] || v[1] != 2 || !livelib::g_engine) { printf("looking for the engine: %lld %lld\n", (long long)v[0], (long long)v[1]); return 1; }
    // somebody starts a scan of the tracks and never comes back for it
    livelib::g_engine = 0; call(-1, v, 11); if (v[0] != -1) { printf("no new scan\n"); return 1; }
    for (int w = 0; (call(-1, v, 30), v[0] == -2) && w < 1000; ++w) usleep(10000);
    if (v[0] || v[1] != 2 || !livelib::g_engine) { printf("a scan nobody takes: %lld %lld\n", (long long)v[0], (long long)v[1]); return 1; }
    call(-1, v, 11); if (v[0] < 1) { printf("the tracks of that scan are gone: %lld\n", (long long)v[0]); return 1; }
        engine->at.put<uint64_t>(0xdc0 - 8, 0); engine->at.put<uint64_t>(0xdd0 - 8, 0); call(0, v, 17);
    }
    // cmd 21: launch quantization
    static Project* volatile project; project = new Project; engine->at.put(0x4c0 - 8, (Project*)project); Block* prop = &project->at; const size_t q = 0xb20 - 8;
    if (v[4] != -1) { printf("quantization without the function\n"); return 1; }
    call(5, v, 21); if (v[0]) { printf("set without the function\n"); return 1; }
    livelib::g_quantise = (uint64_t)(uintptr_t)&setMonitor;
    call(0, v, 17); if (v[0] != 1 || v[4] != -2) { printf("not a property\n"); return 1; }
    prop->put(q + 0x10, prop->b + q + 8); prop->put<int>(q + 0x50, 5);
    call(0, v, 17); if (v[0] != 1 || v[4] != 6) { printf("quantization is %lld\n", (long long)v[4]); return 1; }
    call(8, v, 21); if (v[0] != 1) { printf("not set: %lld\n", (long long)v[0]); return 1; }
    call(0, v, 17); if (v[4] != 9) { printf("quantization is still %lld\n", (long long)v[4]); return 1; }
    for (const int64_t x : { 0, 6, 10, -1 }) { call(x, v, 21); if (v[0] != -2) { printf("no such quantization: %lld\n", (long long)x); return 1; } }
    std::thread([&] { call(5, v, 21); }).join(); if (v[0] != -1) { printf("quantization on another thread\n"); return 1; }
    prop->put<int>(q + 0x50, 5000); call(5, v, 21); if (v[0]) { printf("something else there\n"); return 1; }
    prop->put<int>(q + 0x50, 5); engine->at.put(0x4c0 - 8, seq); call(5, v, 21); if (v[0]) { printf("set in another class\n"); return 1; }
    {   // a second script scans: everybody keeps their places
        using R = livelib::RouteTrack;
        const auto is = [](const std::vector<R>& a, std::initializer_list<uint64_t> b) { size_t i = 0; if (a.size() != b.size()) return false; for (uint64_t x : b) if (a[i++].track != x) return false; return true; };
        const std::vector<R> a = livelib::keepPlaces({}, {{10, 7}, {20, 7}, {30, 8}, {40, 7}});
        if (!is(a, {10, 20, 30, 40}) || !is(livelib::keepPlaces(a, {{40, 7}, {30, 8}, {20, 7}, {10, 7}}), {10, 20, 30, 40})) { printf("places moved\n"); return 1; }
        if (!is(livelib::keepPlaces(a, {{40, 7}, {10, 7}}), {10, 0, 0, 40}) || !is(livelib::keepPlaces(a, {{10, 7}, {20, 7}}), {10, 20})) { printf("tracks gone\n"); return 1; }
        if (!is(livelib::keepPlaces(a, {{50, 7}, {40, 7}, {60, 7}, {10, 7}, {70, 7}}), {10, 50, 60, 40, 70}) || !is(livelib::keepPlaces(a, {}), {})) { printf("new tracks\n"); return 1; }
        livelib::g_routes = {{0, 1}}; call(0, v, 11); if (v[0] != 1 || v[4] != 2) { printf("an empty place\n"); return 1; }
    }
    printf("livelib: ok\n");
    return 0;
}
