// "Record Tracks" without any script: records at once, and the files have the names of the tracks. See src/oxie16_solo.h.
#include "../src/LiveTrackRecorder.cpp"
#include "standins.h"

#include <dirent.h>

static int g_failed = 0;
static void check(bool ok, const char* what) { printf("%s  %s\n", ok ? "PASS" : "FAIL", what); g_failed += !ok; }
static VstIntPtr host(AEffect*, VstInt32 op, VstInt32, VstIntPtr, void*, float) { return op == audioMasterVersion ? 2400 : 0; }
static Track* volatile g_tracks[4];
static std::vector<std::string> files(const char* dir)
{
    std::vector<std::string> v;
    if (DIR* d = opendir(dir)) { while (dirent* e = readdir(d)) if (strstr(e->d_name, ".flac")) v.push_back(e->d_name + 16); closedir(d); }
    std::sort(v.begin(), v.end());
    return v;
}
static bool until(int st) { for (int i = 0; i < 500; ++i) { if (stem::state_agg() == st) return true; usleep(10000); } return false; }

int main()
{
    char dir[] = "/tmp/track-rec-XXXXXX";
    if (!mkdtemp(dir)) return 1;
    setenv("OXIE16_STEM_DIR", dir, 1);
    solo::g_quiet = 300;
    static char wrapper[4][64];
    const char* names[4] = { "Drum Track", "Audio 001", "Audio 001", "Bass/Sub" };
    AEffect* fx[4];
    for (int i = 0; i < 4; ++i)
    {
        fx[i] = VSTPluginMain(host);
        fx[i]->resvd2 = (VstIntPtr)wrapper[i];
        Track* t = new Track; t->name = strdup(names[i]); t->strip = programWith(fx[i], 3); g_tracks[i] = t;
    }
    fx[3]->setParameter(fx[3], kArm, 0.0f);
    std::atomic<bool> end{false};
    std::thread audio([&] {
        static float l[128], r[128];
        for (int i = 0; i < 128; ++i) l[i] = r[i] = 0.25f * (float)((i % 32) - 16) / 16.0f;
        float* io[2] = { l, r };
        while (!end) { for (AEffect* e : fx) e->processReplacing(e, io, io, 128); usleep(2900); }
    });
    usleep(3200000);                                     // the switch is ignored right after the start

    fx[0]->setParameter(fx[0], kRun, 1.0f);
    check(until(stem::REC), "the switch starts it, without a script");
    usleep(700000);
    check(fx[1]->getParameter(fx[1], kRun) >= 0.5f, "it is on in the other inserts too");
    fx[1]->setParameter(fx[1], kRun, 0.0f);
    check(until(stem::IDLE), "and any of them stops it");
    const auto f = files(dir);
    for (const std::string& n : f) printf("      %s\n", n.c_str());
    check(f.size() == 3 && f[0] == "Audio 001.flac" && f[1] == "Audio 001_2.flac" && f[2] == "Drum Track.flac", "one file per armed track, with its name");
    struct stat st{};
    int empty = 0;
    if (DIR* d = opendir(dir)) { while (dirent* e = readdir(d)) if (e->d_name[0] != '.') empty += stat((std::string(dir) + "/" + e->d_name).c_str(), &st) || st.st_size < 1000; closedir(d); }
    check(empty == 0, "with sound in it");

    // a script is there: hands off
    std::atomic<bool> script{true};
    std::thread reads([&] { while (script) { solo::g_script_at.store(now_ms()); usleep(20000); } });
    usleep(200000);
    fx[0]->setParameter(fx[0], kRun, 1.0f);
    usleep(1000000);
    check(stem::state_agg() == stem::IDLE && g_run_req.load() == 2, "with a script the request waits for it");
    script = false; reads.join();
    check(until(stem::REC), "the script is gone: we take over");
    fx[2]->setParameter(fx[2], kRun, 0.0f);
    check(until(stem::IDLE), "stopped");

    for (AEffect* e : fx) e->setParameter(e, kArm, 0.0f);
    usleep(400000);
    fx[0]->setParameter(fx[0], kRun, 1.0f);
    usleep(1000000);
    check(stem::state_agg() == stem::IDLE && fx[0]->getParameter(fx[0], kRun) < 0.5f, "nothing armed: the switch falls back");
    end = true; audio.join();
    if (system((std::string("rm -rf ") + dir).c_str())) {}
    printf("%d failed\n", g_failed);
    fflush(stdout);
    _exit(g_failed != 0);
}
