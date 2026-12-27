// The two switches of the insert: "Arm Track" and "Record Stems". See README.md for the command.
#include "../src/OXIE16Meter.cpp"

#include <cstdio>
#include <thread>

static int g_failed = 0, g_told = 0;
static void check(bool ok, const char* what)
{
    printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
    g_failed += !ok;
}
static void wait(int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); }
static intptr_t host(AEffect*, int32_t opcode, int32_t, intptr_t, void*, float)
{
    g_told += opcode == audioMasterAutomate;
    return 0;
}
static void block(OXIE16Meter& p)
{
    static float l[128], r[128];
    float* io[2] = { l, r };
    p.internalProcess(io, io, 128);
}

int main()
{
    AEffect fx{};
    OXIE16Meter a, b;
    a.effect_ = b.effect_ = &fx;
    a.host_ = b.host_ = host;
    check(a.getBool(kArm) && !a.getBool(kRun), "new: armed, not recording");
    check(!a.param(kArm).automatable && !a.param(kRun).automatable, "nothing to automate");

    meter_arm(a.regId(), false);
    check(!a.getBool(kArm) && b.getBool(kArm), "the mixer page switches one of them off");
    block(a); block(a); block(b);
    check(g_told == 1, "the host hears of it once");
    const std::vector<uint8_t> saved = a.internalSaveState();
    { OXIE16Meter c; c.internalLoadState(saved.data(), saved.size()); check(!c.getBool(kArm), "saved with the project"); }

    a.set(kRun, 1.0f); wait(150);
    check(meter_run() == 0, "ignored right after the start");
    check(!a.getBool(kRun), "and it falls back");
    wait(3000);
    a.set(kRun, 1.0f);
    check(meter_run() == 0, "not at once");
    wait(150);
    check(meter_run() == 2, "switched on by hand: start");
    check(meter_run() == 0 && !a.getBool(kRun), "once; it did not start: off again");

    stem::g_inst[0].state.store(stem::REC);
    check(meter_run() == 0 && a.getBool(kRun) && b.getBool(kRun), "it records: on in every insert");
    const std::vector<uint8_t> during = a.internalSaveState();
    b.set(kRun, 0.0f); wait(150);
    check(meter_run() == 1, "switched off in another insert: stop");
    stem::g_inst[0].state.store(stem::IDLE);
    check(meter_run() == 0 && !a.getBool(kRun) && !b.getBool(kRun), "off in every insert");

    a.internalLoadState(during.data(), during.size()); wait(150);
    check(meter_run() == 0 && !a.getBool(kRun), "a project saved while recording does not start one");

    a.setNormalised(kArm, 1.0f); a.setNormalised(kArm, 0.0f); wait(150);
    check(meter_run() == 0, "the host nudges parameter 0: nothing starts");
    printf("%d failed\n", g_failed);
    return g_failed != 0;
}
