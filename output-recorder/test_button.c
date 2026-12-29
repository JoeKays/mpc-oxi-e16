/*
 * Host test for oxie16_button.h: Shift + "Rec to Arrange" records, the button alone stays the MPC's.
 * Run: make host-test. libfake.so stands in for libasound; it is this file too, built with -DFAKE.
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

#ifdef FAKE
#include <pthread.h>
static unsigned char in[64], out[4096];
static size_t nin, nout;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
int fake_panel, fake_din;
void fake_press(const void *b, size_t n) { memcpy(in, b, n); nin = n; }
size_t fake_sent(unsigned char *b)
{ pthread_mutex_lock(&lock); size_t n = nout; memcpy(b, out, n); nout = 0; pthread_mutex_unlock(&lock); return n; }
int snd_rawmidi_open(void **i, void **o, const char *name, int mode)
{ void *h = strcmp(name, "hw:1,0,1") ? (void *)&fake_din : (void *)&fake_panel; (void)mode; if (i) *i = h; if (o) *o = h; return 0; }
int snd_rawmidi_close(void *h) { (void)h; return 0; }
ssize_t snd_rawmidi_read(void *h, void *b, size_t n)
{ (void)h; size_t k = nin < n ? nin : n; memcpy(b, in, k); nin -= k; memmove(in, in + k, nin); return (ssize_t)k; }
ssize_t snd_rawmidi_write(void *h, const void *b, size_t n)
{ (void)h; pthread_mutex_lock(&lock); if (nout + n <= sizeof out) { memcpy(out + nout, b, n); nout += n; } pthread_mutex_unlock(&lock); return (ssize_t)n; }
size_t snd_rawmidi_info_sizeof(void) { return 8; }
int snd_rawmidi_info(void *h, void *i) { *(void **)i = h; return 0; }
const char *snd_rawmidi_info_get_subdevice_name(const void *i) { return *(void *const *)i == (void *)&fake_panel ? "MPC LIVE III Private" : "MIDI DIN"; }
const char *snd_rawmidi_info_get_name(const void *i) { (void)i; return "x"; }
#else
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include "alsa_abi.h"

int snd_rawmidi_open(void **, void **, const char *, int);
int snd_rawmidi_close(void *);
ssize_t snd_rawmidi_read(void *, void *, size_t);
ssize_t snd_rawmidi_write(void *, const void *, size_t);
void fake_press(const void *, size_t);
size_t fake_sent(unsigned char *);

static int fails;
#define CHECK(c, msg) do { int ok_ = (c); printf("  %s %s\n", ok_ ? "ok  " : "FAIL", msg); fails += !ok_; } while (0)

/* the function and its five arguments, like the interpreter of the MPC has them */
static int status(int64_t *v, int64_t cmd)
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

static void *panel, *din;
static int sends(void *h, const char *b, size_t n, const char *want)     /* what the MPC gets to see */
{
    unsigned char got[64];
    fake_press(b, n);
    return snd_rawmidi_read(h, got, sizeof got) == (ssize_t)n && !memcmp(got, want, n);
}
static int until(int want)
{
    int64_t v[5];
    for (int i = 0; i < 300; i++) { if (status(v, 0) == want) return 1; usleep(10000); }
    return 0;
}
static int files(const char *dir)
{
    int n = 0;
    DIR *d = opendir(dir);
    for (struct dirent *e; d && (e = readdir(d));) n += strstr(e->d_name, ".flac") != NULL;
    if (d) closedir(d);
    return n;
}

int main(void)
{
    char dir[] = "/tmp/lor-button-XXXXXX", path[300];
    if (!mkdtemp(dir)) return 1;
    setenv("OXIE16_PCM_PREFIX", dir, 1);
    setenv("OXIE16_REC_DIR", dir, 1);
    setenv("OXIE16_REC_BUTTON", "0x20", 1);
    unsigned char b[4096];
    int64_t v[5];
    snd_rawmidi_open(&din, NULL, "hw:2,0,0", 0);
    snd_rawmidi_open(&panel, &panel, "hw:1,0,1", 0);
    snd_rawmidi_write(panel, "\xB0\x20\x01", 3);                 /* Rec to Arrange is off: dimmed */

    CHECK(sends(panel, "\x90\x20\x7F\x90\x20\0", 6, "\x90\x20\x7F\x90\x20\0"), "the button alone goes to the MPC");
    CHECK(sends(din, "\x90\x31\x7F\x90\x20\x7F\x90\x31\0", 9, "\x90\x31\x7F\x90\x20\x7F\x90\x31\0"), "another port is left alone");
    usleep(50000); fake_sent(b);
    CHECK(status(v, 0) == 0 && v[4] == 0, "nothing was started");

    CHECK(sends(panel, "\x90\x31\x7F\x90\x20\x7F", 6, "\x90\x31\x7F\x90\x20\0"), "with Shift the MPC gets no press");
    for (int i = 0; i < 100 && (status(v, 0), v[4] == 0); i++) usleep(10000);
    CHECK(v[0] == 0 && v[4] == 1, "without a stream: the reason, no recording");
    usleep(1100000);
    size_t n = fake_sent(b);
    CHECK(n >= 12 && !memcmp(b, "\xB0\x20\x01\xB0\x20\0", 6) && !memcmp(b + n - 3, "\xB0\x20\x01", 3), "the light flickers, then shows what the MPC wants");

    /* a stream with four channels */
    snprintf(path, sizeof path, "%s/pcmtest0p", dir);
    int fd = open(path, O_CREAT | O_RDWR, 0644);
    struct ox_snd_pcm_hw_params hp;
    memset(&hp, 0, sizeof hp);
    hp.intervals[OX_HW_PARAM_CHANNELS - OX_HW_PARAM_FIRST_INTERVAL].min = 4;
    hp.intervals[OX_HW_PARAM_RATE - OX_HW_PARAM_FIRST_INTERVAL].min = 44100;
    hp.masks[0 + OX_HW_PARAM_FORMAT - OX_HW_PARAM_FIRST_MASK].bits[0] = 1u << OX_FMT_S32_LE;
    ioctl(fd, OX_PCM_IOCTL_HW_PARAMS, &hp);
    static int32_t s[4 * 256];
    struct ox_snd_xferi x;
    memset(&x, 0, sizeof x);
    x.buf = s; x.frames = 256;
    ioctl(fd, OX_PCM_IOCTL_WRITEI_FRAMES, &x);

    CHECK(sends(panel, "\x90\x20\0\x90\x20", 5, "\x90\x20\0\x90\x20") && sends(panel, "\x7F", 1, "\0"), "a message in two parts, Shift still held");
    CHECK(until(1) && files(dir) == 1, "it records, silent outputs get no file");
    snd_rawmidi_write(panel, "\xF0\x47", 2);                      /* the MPC is in the middle of a long message */
    usleep(50000); fake_sent(b);
    usleep(900000);
    CHECK(fake_sent(b) == 0, "nothing of ours inside a message of the MPC");
    snd_rawmidi_write(panel, "\x01\xF7", 2);
    fake_sent(b);
    usleep(1000000);
    n = fake_sent(b);
    CHECK(n >= 6 && n % 3 == 0 && !memcmp(b, "\xB0\x20", 2) && b[2] + b[5] == 1, "the light blinks dimmed while Rec to Arrange is off");
    snd_rawmidi_write(panel, "\xB0\x20\x03", 3);                 /* switched on while it records */
    fake_sent(b);
    usleep(1000000);
    n = fake_sent(b);
    CHECK(n >= 6 && n % 3 == 0 && !memcmp(b, "\xB0\x20", 2) && b[2] + b[5] == 3, "and bright while it is on");
    CHECK(sends(panel, "\x90\x20\x7F", 3, "\x90\x20\0") && until(0), "the same again stops it");
    usleep(500000);
    n = fake_sent(b);
    CHECK(n >= 3 && !memcmp(b + n - 3, "\xB0\x20\x03", 3), "the light shows the newest value of the MPC");
    CHECK(sends(panel, "\x90\x31\0\x90\x20\x7F", 6, "\x90\x31\0\x90\x20\x7F"), "without Shift it is the MPC's again");

    sleep(1);                                                      /* file names have seconds */
    status(v, 1);
    usleep(500000);
    CHECK(until(1) && fake_sent(b) >= 3, "started by a script: the light blinks too");
    status(v, 2);
    CHECK(until(0) && files(dir) == 2, "and stopped by it");
    snd_rawmidi_close(panel);
    close(fd);
    snprintf(path, sizeof path, "rm -rf %s", dir);
    unsetenv("LD_PRELOAD");
    if (system(path)) { }
    printf(fails ? "BUTTON TEST FAILED (%d)\n" : "BUTTON TEST PASSED\n", fails);
    return fails != 0;
}
#endif
