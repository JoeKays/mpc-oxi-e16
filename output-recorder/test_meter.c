/*
 * Host self-test for live-output-recorder.so (LD_PRELOAD route, M1' gate). No Lua needed:
 * this builds fake Lua 5.4 call frames with the same layout the MPC
 * interpreter presents (lua_State.top at 16, ci at 32, 16-byte TValues,
 * func slot first, top right above the args) and drives the real exports
 * through them, plus the interposer through a simulated PCM stream.
 *
 * The Lua-access path is the one the device actually uses: no exported Lua
 * C API, argument slots overwritten in place (tools/live-library pattern).
 *
 * Run: make host-test   (the Makefile sets LD_PRELOAD itself)
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stddef.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/ioctl.h>
#include <dlfcn.h>
#include "alsa_abi.h"

/* ---- fake Lua 5.4 frame (mirrors meter.c's lx_ structs) ---- */
struct tv { unsigned long long u; unsigned char tt; };
struct st {
    void *next;
    unsigned char tt, marked, status, allowhook;
    unsigned short nci;
    unsigned char *top;
    void *global;
    unsigned char **ci;
};
_Static_assert(sizeof(struct tv) == 16, "tv");
_Static_assert(offsetof(struct st, top) == 16, "st.top");
_Static_assert(offsetof(struct st, ci) == 32, "st.ci");

#define TV_NUMFLT 0x03
#define TV_NUMINT 0x13
#define TV_THREAD 8
#define MAXSLOTS 20          /* func + up to 16 args + top sentinel */

struct tv slots[MAXSLOTS];    /* [0]=func, [1..n]=args, [n+1]=top sentinel */
struct st L;
unsigned char *func_cell;     /* holds the func slot pointer, ci points here */

/* Frame with exactly nargs number-tagged argument slots. */
static void frame_reset(int nargs, int tag)
{
    memset(&L, 0, sizeof L);
    memset(slots, 0, sizeof slots);
    for (int i = 0; i <= nargs; i++) { slots[i].u = 0; slots[i].tt = (unsigned char)tag; }
    L.tt = TV_THREAD;
    func_cell = (unsigned char *)&slots[0];
    L.ci = (unsigned char **)&func_cell;
    L.top = (unsigned char *)&slots[nargs + 1];
}

static long long sloti(int i) { long long v; memcpy(&v, &slots[i].u, 8); return v; }
static double slotd(int i) { return (double)sloti(i); }   /* the results are integers, levels scaled 1e6 */

static int fails;
#define CHECK(cond, msg) do { \
    if (cond) printf("  ok   %s\n", msg); \
    else { printf("  FAIL %s\n", msg); fails++; } } while (0)
static int feq(double a, double b, double eps)
{ double d = a - b; if (d < 0) d = -d; return d <= eps; }

static void hw_params_fill(struct ox_snd_pcm_hw_params *hp,
                           int fmt, unsigned ch, unsigned rate)
{
    memset(hp, 0, sizeof *hp);
    hp->intervals[OX_HW_PARAM_CHANNELS - OX_HW_PARAM_FIRST_INTERVAL].min = ch;
    hp->intervals[OX_HW_PARAM_CHANNELS - OX_HW_PARAM_FIRST_INTERVAL].max = ch;
    hp->intervals[OX_HW_PARAM_RATE - OX_HW_PARAM_FIRST_INTERVAL].min = rate;
    hp->intervals[OX_HW_PARAM_RATE - OX_HW_PARAM_FIRST_INTERVAL].max = rate;
    hp->masks[OX_HW_PARAM_FORMAT - OX_HW_PARAM_FIRST_MASK].bits[0] = 1u << fmt;
}

int main(void)
{
    const char *dir = "/tmp/live-output-recorder-test";
    char pcmpath[256], plain[256];
    mkdir(dir, 0755);
    snprintf(pcmpath, sizeof pcmpath, "%s/pcmtest0", dir);
    snprintf(plain,  sizeof plain,  "%s/plain.txt", dir);
    setenv("OXIE16_PCM_PREFIX", dir, 1);

    int fd = (int)syscall(SYS_openat, AT_FDCWD, pcmpath, O_CREAT | O_RDWR, 0644);     /* past every hook: the opening must not matter */
    CHECK(fd >= 0, "fake pcm file opened (path contains /pcm)");
    int fd2 = open(plain, O_CREAT | O_RDWR, 0644);
    CHECK(fd2 >= 0, "non-pcm file opened (must stay untracked)");

    int (*getLevels)(void *) = (int (*)(void *))dlsym(RTLD_DEFAULT, "oxie16_getLevels");
    int (*info)(void *)      = (int (*)(void *))dlsym(RTLD_DEFAULT, "oxie16_meter_info");
    CHECK(getLevels != NULL && info != NULL, "exports found (live-output-recorder.so preloaded?)");
    if (!getLevels || !info) return 1;

    /* --- bridge before any audio: all zeros, no crash --- */
    frame_reset(5, TV_NUMFLT);
    int n = getLevels(&L);
    CHECK(n == 5, "getLevels returns 5 before any audio");
    CHECK(slotd(5) == 0.0, "blocks == 0 before any audio");
    CHECK(slotd(1) == 0.0, "peak L == 0 before any audio");
    frame_reset(4, TV_NUMFLT);
    n = info(&L);
    CHECK(n == 4, "info returns 4 before any audio");

    /* --- bad frames must be rejected untouched --- */
    frame_reset(5, TV_NUMFLT);
    L.top = (unsigned char *)&slots[5];            /* top too low */
    n = getLevels(&L);
    CHECK(n == 0 && slotd(5) == 0.0, "wrong top rejected, nothing written");
    frame_reset(5, TV_NUMFLT);                     /* 5 args: one too many */
    n = info(&L);
    CHECK(n == 0 && slotd(1) == 0.0, "wrong arg count rejected, nothing written");
    frame_reset(5, TV_NUMFLT);
    slots[3].tt = 0x44;                            /* a string in arg 3 */
    n = getLevels(&L);
    CHECK(n == 0 && slotd(1) == 0.0, "non-number arg rejected, nothing written");

    /* --- pass 1: S16_LE, 48000 Hz, stereo, current ioctl number --- */
    struct ox_snd_pcm_hw_params hp;
    enum { NFR = 256 };
    int16_t s16[NFR * 2];
    float   f32[NFR * 2];
    struct ox_snd_xferi xi;
    hw_params_fill(&hp, OX_FMT_S16_LE, 2, 48000);
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS, &hp);
    for (int i = 0; i < NFR; i++) {
        s16[2 * i]     = (int16_t)(i & 1 ? -16384 : 16383);  /* L: peak ~0.5 */
        s16[2 * i + 1] = 8192;                               /* R: 0.25     */
    }
    xi.result = 0; xi.buf = s16; xi.frames = NFR;
    ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &xi);

    frame_reset(5, TV_NUMFLT);
    getLevels(&L);
    double blocks_before = slotd(5);
    CHECK(blocks_before >= 1.0, "blocks >= 1 after first writei");

    /* same payload through the UNTRACKED fd must not count */
    ioctl(fd2, OX_PCM_IOCTL_WRITEI_FRAMES, &xi);
    frame_reset(5, TV_NUMFLT);
    getLevels(&L);
    CHECK(slotd(5) == blocks_before, "non-pcm fd not tracked");

    CHECK(feq(slotd(1) / 1e6, 16383.0 / 32768.0, 1e-4), "peak L ~ 0.5");
    CHECK(feq(slotd(2) / 1e6, 0.25, 1e-6), "peak R == 0.25");
    CHECK(feq(slotd(4) / 1e6, 0.25, 1e-4), "rms R ~ 0.25");

    frame_reset(4, TV_NUMFLT);
    n = info(&L);
    CHECK(n == 4, "info returns 4");
    CHECK(slotd(1) == 2.0, "info: ch == 2");
    CHECK(slotd(2) == (double)OX_FMT_S16_LE, "info: fmt == S16_LE");
    CHECK(slotd(3) == 48000.0, "info: rate == 48000");

    /* --- pass 2: FLOAT_LE, 44100 Hz, stereo --- */
    hw_params_fill(&hp, OX_FMT_FLOAT_LE, 2, 44100);
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS, &hp);
    for (int i = 0; i < NFR; i++) { f32[2 * i] = 0.5f; f32[2 * i + 1] = -0.75f; }
    xi.buf = f32; xi.frames = NFR;
    ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &xi);
    frame_reset(5, TV_NUMFLT);
    getLevels(&L);
    CHECK(feq(slotd(1) / 1e6, 0.5, 1e-6), "float peak L == 0.5");
    CHECK(feq(slotd(2) / 1e6, 0.75, 1e-6), "float peak R == 0.75 (abs)");
    CHECK(feq(slotd(3) / 1e6, 0.5, 1e-4), "float rms L == 0.5");
    CHECK(feq(slotd(4) / 1e6, 0.75, 1e-4), "float rms R == 0.75");
    frame_reset(4, TV_NUMFLT);
    info(&L);
    CHECK(slotd(2) == (double)OX_FMT_FLOAT_LE, "info: fmt == FLOAT_LE");
    CHECK(slotd(3) == 44100.0, "info: rate updated by second hw_params");

    /* --- both sides of every pair --- */
    int (*getSides)(void *) = (int (*)(void *))dlsym(RTLD_DEFAULT, "oxie16_getSides");
    CHECK(getSides != NULL, "getSides exported");
    if (!getSides) return 1;
    frame_reset(16, TV_NUMINT);
    n = getSides(&L);
    CHECK(n == 16 && sloti(1) == (500000LL << 24 | 750000), "getSides: left 0.5, right 0.75");
    CHECK(sloti(2) == 0 && sloti(16) >= 2, "getSides: no second pair, blocks last");
    hw_params_fill(&hp, OX_FMT_FLOAT_LE, 4, 44100);
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS, &hp);
    for (int i = 0; i < NFR * 2; i++) f32[i] = 0.25f * (float)(i % 4);
    xi.buf = f32; xi.frames = NFR / 2;
    ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &xi);
    frame_reset(16, TV_NUMINT);
    getSides(&L);
    CHECK(sloti(1) == 250000 && sloti(2) == (500000LL << 24 | 750000), "getSides: the second pair too");
    blocks_before += 1;

    /* --- pass 3: pre-6.1 ioctl number must parse too --- */
    hw_params_fill(&hp, OX_FMT_S32_LE, 1, 96000);
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS_OLD, &hp);
    frame_reset(4, TV_NUMFLT);
    info(&L);
    CHECK(slotd(1) == 1.0, "old hw_params cmd accepted (ch == 1)");
    CHECK(slotd(3) == 96000.0, "old hw_params cmd: rate parsed");

    /* --- integer-tagged args (Lua integer literals) work too --- */
    frame_reset(5, TV_NUMINT);
    n = getLevels(&L);
    CHECK(n == 5, "getLevels accepts integer args");
    CHECK(sloti(5) == (long long)blocks_before + 1, "blocks written as integer");
    CHECK(sloti(2) == 0, "mono stream: R slot zero");

    close(fd); close(fd2);
    printf(fails ? "SELF-TEST FAILED (%d)\n" : "SELF-TEST PASSED\n", fails);
    return fails ? 1 : 0;
}
