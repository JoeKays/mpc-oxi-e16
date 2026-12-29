// oxie16_solo.h - "Record Tracks" without a script: the insert works on its own.
//
// With the Live Web Mixer or OXIE16 on the MPC their script reads the registry all the time and starts the recorder when the switch is
// pressed (it knows the numbers of the tracks, and shows errors). If no script has done that for a while, a thread of our own does it.
// It starts at once and looks for the names of the tracks afterwards: that walks through the memory of the MPC and takes a moment.
// Until then stem::g_named keeps the files closed. Files are called after the track only, the number is not known here.
#ifndef OXIE16_SOLO_H
#define OXIE16_SOLO_H

namespace solo {

inline std::atomic<int64_t> g_script_at{0};             // when a script in charge last read the registry, ms
inline int64_t g_quiet = 8000;                          // that long without one: we are alone. Longer than the 6 s after which the mixer takes over from OXIE16

inline void name_files()
{
    if (sizeof(void*) != 8) return;                     // the objects of the MPC are only known on 64 bit: "inst1" and so on
    std::vector<trackmap::Row> rows;
    {
        const trackmap::ScanLock lock;
        trackmap::collect(rows);
    }
    for (int i = 0; i < stem::kMax; ++i)
    {
        stem::Inst& s = stem::g_inst[i];
        if (s.state.load() == stem::IDLE) continue;
        const int64_t id = g_meter[i].id.load(std::memory_order_relaxed);
        for (const trackmap::Row& r : rows)
            if (id != 0 && r.id == id && !r.name.empty()) { stem::sanitize_copy(s.label, sizeof s.label, r.name.c_str()); break; }
        for (int j = 0; j < i; ++j)
            if (stem::g_inst[j].state.load() != stem::IDLE && strcmp(stem::g_inst[j].label, s.label) == 0)
            {
                const std::string base(s.label, strnlen(s.label, sizeof s.label - 5));
                snprintf(s.label, sizeof s.label, "%s_%d", base.c_str(), i);
                break;
            }
    }
}

inline void start()
{
    stem::Target t[stem::kMax];
    for (int i = 0; i < stem::kMax; ++i)
    {
        const int64_t id = g_meter[i].id.load(std::memory_order_relaxed);
        t[i] = { id != 0, 1000, id, g_meter[i].armed.load(std::memory_order_relaxed) == 0 };      // 1000 = no known place
    }
    if (stem::state_agg() != stem::IDLE) return;
    stem::g_named.store(0);
    const int e = stem::start(t, 0, stem::F_FLAC);
    if (e != stem::E_NONE) stem::g_err.store(e);
    else name_files();
    stem::g_named.store(1, std::memory_order_release);
}

inline void work()
{
    sched_param sp{};                                   // not the priority of the thread that made us
    pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    for (;;)
    {
        usleep(100000);
        if (now_ms() - g_script_at.load(std::memory_order_relaxed) < g_quiet) continue;
        const int req = meter_run();
        if (req == 2) start();
        else if (req == 1) stem::stop();
    }
}

inline void created()
{
    static std::once_flag once;
    std::call_once(once, [] {
        g_script_at.store(now_ms());                    // a script gets its chance first
        trackmap::pin();                                // the thread stays, so the library has to
        try { std::thread(work).detach(); } catch (...) {}
    });
}

inline const bool g_hooked = (trackmap::g_created = created, true);

}   // namespace solo
#endif
