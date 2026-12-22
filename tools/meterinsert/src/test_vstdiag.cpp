#define _GNU_SOURCE
#include "mpc_plugin.h"
#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>
#include "oxie16_vstdiag.h"
struct MeterRec { std::atomic<int64_t> id{0}; };
static MeterRec g_meter[4];
class Meter : public mpc::Plugin
{
public:
    static mpc::PluginInfo info() { mpc::PluginInfo i; i.name = "T"; i.vendor = "v"; i.uniqueId = MPC_FOURCC('T','e','s','t'); i.numInputs = 2; i.numOutputs = 2; return i; }
    Meter() : mpc::Plugin(info()) { static int next = 1; rec_ = &g_meter[(next - 1) % 4]; rec_->id = next++; }
    int64_t regId() const { return rec_ ? rec_->id.load() : 0; }
    void process(mpc::ProcessContext&) override {}
private: MeterRec* rec_;
};
OXIE16_VSTDIAG_ENTRY(Meter)
static unsigned char g_frame[16 * 8];
static unsigned char* lxFrame(void*, int) { return g_frame; }
static bool lxReadInt(unsigned char* f, int i, int64_t* o) { memcpy(o, f + 16 * (i + 1), 8); return true; }
static bool lxWriteInt(unsigned char* f, int i, int64_t v) { memcpy(f + 16 * (i + 1), &v, 8); return true; }
#define OXIE16_VSTDIAG_EXPORT
#include "oxie16_vstdiag.h"
static VstIntPtr host(AEffect*, VstInt32 op, VstInt32, VstIntPtr, void* ptr, float)
{
    if (op == audioMasterVersion) return 2400;
    if (op == 32 && ptr) { strcpy((char*)ptr, "MockHost"); return 1; }
    if (op == 41) { static char d[] = "/mock/dir"; return (VstIntPtr)d; }
    if (op == 38) return 1;
    return 0;
}
int main()
{
    std::vector<AEffect*> fx;
    for (int i = 0; i < 3; ++i) fx.push_back(VSTPluginMain(host));
    static struct HostTrack { char name[16]; int idx; } tracks[3] = { {"Kick", 1}, {"Bass", 2}, {"Pad", 3} };
    static struct HostObj { uint64_t vt; HostTrack* track; int32_t counter; char pad[4]; } hobj[3];
    for (int i = 0; i < 3; ++i) { hobj[i].vt = 0x0000aaaabbbb0000ULL; hobj[i].track = &tracks[i]; hobj[i].counter = 40 + i; }
    int hi = 0;
    for (AEffect* e : fx) { e->resvd2 = (VstIntPtr)&hobj[hi++]; e->dispatcher(e, 0, 0, 0, nullptr, 0.0f); }      // host fills resvd2 and opens
    unsigned char chunk[4] = { 7, 0, 0, 0 };
    for (AEffect* e : fx) { e->dispatcher(e, 24, 0, 4, chunk, 0.0f); e->dispatcher(e, 2, 0, 3, nullptr, 0.0f); e->dispatcher(e, 12, 0, 1, nullptr, 0.0f); }
    for (AEffect* e : fx) (void)e;
    { memset(g_frame, 0, sizeof g_frame); int64_t c3 = 3; memcpy(g_frame + 16, &c3, 8); oxie16_meter_vst(nullptr); }
    for (AEffect* e : fx) e->dispatcher(e, 1, 0, 0, nullptr, 0.0f);
    memset(g_frame, 0, sizeof g_frame); int64_t c = 2; memcpy(g_frame + 16, &c, 8);
    int r = oxie16_meter_vst(nullptr);
    int64_t n = 0; memcpy(&n, g_frame + 16, 8);
    printf("returned %d slots, events now %lld\n", r, (long long)n);
    return 0;
}
