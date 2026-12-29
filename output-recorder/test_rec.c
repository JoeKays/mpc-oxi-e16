/*
 * Host test for oxie16_rec.h: 30 channels, a file for Out 1/2 and for every pair that plays, all of the same length and in time.
 * Each file must have the bytes that encoding the whole signal from the start gives. Run: make host-test. KEEP=1 leaves the files.
 */
#define _GNU_SOURCE
#ifdef FAKE                                                       /* libfakepcm.so: a sound card that takes everything */
#include <stdarg.h>
#include "alsa_abi.h"
int ioctl(int fd, unsigned long req, ...)
{
    va_list ap;
    va_start(ap, req);
    struct ox_snd_xferi *x = va_arg(ap, void *);
    va_end(ap);
    (void)fd;
    if (req == OX_PCM_IOCTL_WRITEI_FRAMES) *(long *)(void *)x = (long)x->frames;
    return 0;
}
#else
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include "alsa_abi.h"
#include "oxie16_flac.h"

enum { CH = 30, N = 128, BLOCKS = 1100, TOTAL = N * BLOCKS };     /* 3.2 s, the last FLAC block is a short one */
static int fails;
#define CHECK(c, ...) do { int ok_ = (c); printf("  %s ", ok_ ? "ok  " : "FAIL"); printf(__VA_ARGS__); puts(""); fails += !ok_; } while (0)

static int call(int64_t *v, int64_t cmd)
{
    static int (*rec)(void *);
    if (!rec) *(void **)&rec = dlsym(RTLD_DEFAULT, "oxie16_rec");
    int64_t f[12] = {0};
    struct { void *next; unsigned char tt, rest[7]; void *top, *global, *ci; } L = { 0, { 0 }, { 0 }, f + 12, 0, 0 };
    void *func = f;
    L.tt = 8; L.ci = &func;
    f[2] = cmd;
    for (int i = 0; i < 6; i++) f[2 * i + 1] = 0x13;
    int n = rec(&L);
    for (int i = 0; i < 5; i++) v[i] = f[2 * i + 2];
    return n == 5 ? (int)v[0] : -1;
}

/* the signal, 24 bit: which pair plays from when on */
static int32_t sig(int pair, int side, int i)
{
    int32_t x = (int32_t)(((int64_t)i * (977 + 31 * side + pair)) % 400001) - 200000;
    switch (pair) {
    case 1:  return i >= 50000 ? x : 0;                           /* starts inside a block */
    case 4:  return i >= 8192 && i < 20000 && side ? x : 0;       /* only the right side, and it ends again */
    case 9:  return i % 3 - 1;                                    /* the last bit moves: that is silence */
    case 14: return i >= TOTAL - 100 ? x : 0;                     /* only in the last, short block */
    }
    return 0;                                                     /* Out 1/2 too */
}

int main(void)
{
    char dir[] = "/tmp/lor-rec-XXXXXX", path[600];
    if (!mkdtemp(dir)) return 1;
    setenv("OXIE16_PCM_PREFIX", dir, 1);
    setenv("OXIE16_REC_DIR", dir, 1);
    snprintf(path, sizeof path, "%s/pcmtest0p", dir);
    int fd = open(path, O_CREAT | O_RDWR, 0644);
    struct ox_snd_pcm_hw_params hp;
    memset(&hp, 0, sizeof hp);
    hp.intervals[OX_HW_PARAM_CHANNELS - OX_HW_PARAM_FIRST_INTERVAL].min = CH;
    hp.intervals[OX_HW_PARAM_RATE - OX_HW_PARAM_FIRST_INTERVAL].min = 44100;
    hp.masks[0 + OX_HW_PARAM_FORMAT - OX_HW_PARAM_FIRST_MASK].bits[0] = 1u << OX_FMT_S32_LE;
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS, &hp);
    static int32_t s[CH * N];
    struct ox_snd_xferi x;
    memset(&x, 0, sizeof x);
    x.buf = s; x.frames = N;
    ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &x);
    int64_t v[5];
    CHECK(call(v, 1) == 1, "it starts");
    for (int b = 0; b < BLOCKS; b++) {
        for (int i = 0; i < N; i++) for (int c = 0; c < CH; c++) s[i * CH + c] = (int32_t)((uint32_t)sig(c / 2, c & 1, b * N + i) << 8);
        ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &x);
    }
    call(v, 2);
    for (int i = 0; i < 500 && call(v, 0); i++) usleep(10000);
    CHECK(v[0] == 0 && v[3] == 0 && v[4] == 0 && v[1] == TOTAL / 44100, "it stops, nothing dropped, %d s", (int)v[1]);

    static const struct { int pair; const char *name; } want[] = { {0, "out1-2"}, {1, "out3-4"}, {4, "out9-10"}, {14, "out29-30"} };
    int files = 0, found = 0;
    static flac_work w;
    static uint8_t got[1 << 22], ref[1 << 22];
    static int32_t l[FLAC_BS], r[FLAC_BS];
    DIR *d = opendir(dir);
    for (struct dirent *e; d && (e = readdir(d));) {
        if (!strstr(e->d_name, ".flac")) continue;
        files++;
        for (unsigned k = 0; k < 4; k++) {
            char end[32];
            snprintf(end, sizeof end, "_%s.flac", want[k].name);
            if (!strstr(e->d_name, end)) continue;
            found++;
            snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
            FILE *f = fopen(path, "rb");
            size_t n = fread(got, 1, sizeof got, f), m = 42;
            fclose(f);
            unsigned no = 0;
            for (int at = 0; at < TOTAL; at += FLAC_BS) {
                int c = TOTAL - at < FLAC_BS ? TOTAL - at : FLAC_BS;
                for (int i = 0; i < c; i++) { l[i] = sig(want[k].pair, 0, at + i); r[i] = sig(want[k].pair, 1, at + i); }
                size_t z = fl_encode_frame(&w, l, r, (unsigned)c, 44100, no++);
                memcpy(ref + m, w.out, z); m += z;
            }
            unsigned total = (unsigned)got[22] << 24 | (unsigned)got[23] << 16 | (unsigned)got[24] << 8 | got[25];
            CHECK(n == m && !memcmp(got + 42, ref + 42, n - 42) && !memcmp(got, "fLaC", 4) && total == TOTAL, "%s: whole, in time, %u frames", want[k].name, total);
        }
    }
    if (d) closedir(d);
    CHECK(files == 4 && found == 4, "a file for Out 1/2 and for the three that play, none for the others (%d)", files);
    uint8_t a[64];
    int same = 1;
    fl_streaminfo(a, 48000, FLAC_BS, FLAC_BS, 0, 0, 0);
    memset(l, 0, sizeof l);
    for (unsigned no = 0; no < 3000000; no = no * 2 + 1) {
        size_t z = fl_encode_frame(&w, l, l, FLAC_BS, 48000, no);
        same &= fl_silence(a, 48000, no) == z && z <= FL_SILENCE_MAX && !memcmp(a, w.out, z);
    }
    CHECK(same, "the short way to a silent block gives the same bytes");
    close(fd);
    if (getenv("KEEP")) printf("files in %s\n", dir);
    else { snprintf(path, sizeof path, "rm -rf %s", dir); unsetenv("LD_PRELOAD"); if (system(path)) { } }
    printf(fails ? "RECORDER TEST FAILED (%d)\n" : "RECORDER TEST PASSED\n", fails);
    return fails != 0;
}
#endif
