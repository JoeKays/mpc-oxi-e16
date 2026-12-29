// Host test: N instances on 5 worker threads, per-cycle barrier, random intra-cycle spread, instance migration,
// bypass windows, start/stop from a control thread at arbitrary moments. Content encodes the cycle position.
#include <thread>
#include <vector>
#include <random>
#include <algorithm>
#include <chrono>
#include <cstdio>
#define MPC_EXPORT
#include "../src/oxie16_stem.h"

static constexpr int N = 10, T = 5, FR = 128, RATE = 44100;
static std::atomic<int> g_cycle{0}, g_arrive{0}, g_gen{0}, g_run{1};
static void barrier()                                    // simple sense-reversing barrier for T threads
{
    const int gen = g_gen.load();
    if (g_arrive.fetch_add(1) == T - 1) { g_arrive.store(0); g_gen.fetch_add(1); }
    else while (g_gen.load() == gen) std::this_thread::yield();
}
static bool skipped(int inst, int c)
{
    if (inst == 3 && c >= 1000 && c < 1088) return true;       // simulate a manually bypassed insert
    if (inst == 7 && c == 1200) return true;                   // single skipped cycle
    if (inst == 9 && c >= 2050) return true;                   // bypassed for good: forced-stop path
    if (inst == 6 && c >= 2400 && c < 2402) return true;       // skipped around the stop
    return false;
}
static void worker(int tid, int total)
{
    std::mt19937 rng(1234 + tid);
    static float L[N][FR], R[N][FR];
    for (int c = 0; c < total; ++c)
    {
        // instance i runs on thread (i + c) % T  -> migrates every cycle
        std::vector<int> mine;
        for (int i = 0; i < N; ++i) if ((i + c) % T == tid) mine.push_back(i);
        std::shuffle(mine.begin(), mine.end(), rng);
        for (int i : mine)
        {
            std::this_thread::sleep_for(std::chrono::microseconds(rng() % 150));
            if (skipped(i, c)) continue;
            for (int j = 0; j < FR; ++j)
            {
                const long pos = (long)c * FR + j;
                const float x = 0.05f + 0.9f * (float)(pos & 0x7FFF) / 32768.0f;
                L[i][j] = x; R[i][j] = -x;
            }
            const int64_t ep = stem::epoch_enter(i);
            stem::on_block(i, ep, L[i], R[i], FR, RATE);
        }
        if (tid == 0) g_cycle.store(c);
        barrier();
        if (tid == 0) std::this_thread::sleep_for(std::chrono::microseconds(300));
        barrier();
    }
}
int main(int argc, char** argv)
{
    const int fmt = argc > 1 ? atoi(argv[1]) : 0;
    const char* dir = argc > 2 ? argv[2] : "/tmp/stem_out";
    setenv("OXIE16_STEM_DIR", dir, 1);
    const int total = 3600;
    std::vector<std::thread> th;
    for (int t = 0; t < T; ++t) th.emplace_back(worker, t, total);
    stem::Target tg[stem::kMax] = {};
    const int64_t slots[N] = {0, 1, 2, 3, 4, 5, 16, 24, 25, 26};
    for (int i = 0; i < N; ++i) tg[i] = { true, slots[i], 100 + i };
    // switched off: left out; all switched off: an error of its own
    stem::Target off[stem::kMax] = {};
    off[0] = { true, 0, 1, true };
    printf("all off: err=%d (8 expected)\n", stem::start(off, 0, fmt));
    if (stem::start(off, 0, fmt) != stem::E_NOARM) return 1;
    tg[N] = { true, 30, 200, true };
    while (g_cycle.load() < 300) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    int e = stem::start(tg, 0, fmt);
    printf("start err=%d (cycle %d)\n", e, g_cycle.load());
    while (g_cycle.load() < 2100) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    stem::stop();
    printf("stop requested at cycle %d\n", g_cycle.load());
    for (auto& t : th) t.join();
    for (int k = 0; k < 400 && stem::state_agg() != stem::IDLE; ++k) std::this_thread::sleep_for(std::chrono::milliseconds(10));
    uint64_t gaps = 0, bytes = 0;
    for (int i = 0; i < N; ++i) { gaps += stem::g_inst[i].gapframes.load(); bytes += stem::g_inst[i].bytes.load();
        printf("  inst %d (%s): frames=%llu gapframes=%llu bytes=%llu\n", i, stem::g_inst[i].label, (unsigned long long)stem::g_inst[i].frames_done.load(),
               (unsigned long long)stem::g_inst[i].gapframes.load(), (unsigned long long)stem::g_inst[i].bytes.load()); }
    printf("final state=%d err=%d\n", stem::state_agg(), stem::g_err.load());
    if (stem::g_inst[N].frames_done.load() != 0 || stem::g_inst[N].label[0]) { printf("FAIL: recorded although off\n"); return 1; }
    return 0;
}
