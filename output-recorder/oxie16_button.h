/*
 * oxie16_button.h - Shift + "Rec to Arrange" starts and stops the recorder, without any script or page.
 *
 * Included by meter.c after oxie16_rec.h. The MPC reads its own buttons from the ALSA port "... Private": notes on
 * channel 1, velocity 0 = let go. We sit between the two (like hwremap and MPC Remap Control do) and
 *  - watch Shift; the button alone does what it always did,
 *  - turn the press with Shift into a release, so the MPC does not switch "Rec to Arrange" as well,
 *  - hand the work to a thread of our own: files are opened there, never in the thread that reads the buttons.
 * While it records, however it was started, the light of the button blinks: control change on channel 1, number = the
 * button. It blinks between off and what the MPC itself wants to show, bright while Rec to Arrange is on, dimmed while it
 * is off, so one can still see that. Afterwards the value of the MPC is put back. If the start fails it flickers for a moment.
 *
 * Other add-ins on the same port keep working: everything goes on through RTLD_NEXT.
 * File `button` next to the .so (read when the MPC starts): `off`, or the note of another button, e.g. 0x20.
 */
#ifndef OXIE16_BUTTON_H
#define OXIE16_BUTTON_H

#include <pthread.h>
#include <errno.h>
#include <time.h>
#include <sys/types.h>

typedef struct _snd_rawmidi snd_rawmidi_t;

enum { BTN_SHIFT = 0x31, BTN_BLINK_MS = 400, BTN_ERROR_MS = 80, BTN_DIM = 1 };

static int     (*btn_open)(snd_rawmidi_t **, snd_rawmidi_t **, const char *, int);
static int     (*btn_close)(snd_rawmidi_t *);
static ssize_t (*btn_read)(snd_rawmidi_t *, void *, size_t);
static ssize_t (*btn_write)(snd_rawmidi_t *, const void *, size_t);

static _Atomic(snd_rawmidi_t *) btn_in, btn_out;
static _Atomic int btn_note = -1;                 /* -1 = this model has no known button, or it is switched off */
static _Atomic int btn_shift, btn_led;            /* btn_led = what the MPC wants the light to show */

static pthread_once_t  btn_once = PTHREAD_ONCE_INIT, btn_thread_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t btn_lock = PTHREAD_MUTEX_INITIALIZER;       /* btn_presses, btn_cond */
static pthread_mutex_t btn_wlock = PTHREAD_MUTEX_INITIALIZER;      /* the output: one message after the other */
static pthread_cond_t  btn_cond;
static int btn_presses;

static void btn_load(void)
{
    *(void **)&btn_open  = dlsym(RTLD_NEXT, "snd_rawmidi_open");
    *(void **)&btn_close = dlsym(RTLD_NEXT, "snd_rawmidi_close");
    *(void **)&btn_read  = dlsym(RTLD_NEXT, "snd_rawmidi_read");
    *(void **)&btn_write = dlsym(RTLD_NEXT, "snd_rawmidi_write");
}

static int btn_file(const char *path, char *b, size_t n)
{
    int fd = real_open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    long r = syscall(SYS_read, fd, b, n - 1);
    real_close(fd);
    b[r > 0 ? r : 0] = 0;
    return r > 0;
}

/* Which note is "Rec to Arrange"? Live III and XL have it, elsewhere the same number can be another button. */
static int btn_find(void)
{
    char b[64];
    const char *p = getenv("OXIE16_REC_BUTTON");             /* for the host test */
    if (p) { snprintf(b, sizeof b, "%s", p); }
    else if (!btn_file("/data/mpc-addins/live-output-recorder/button", b, sizeof b)) {
        if (!btn_file("/sys/firmware/devicetree/base/inmusic,product-code", b, sizeof b)) return -1;
        return !strncmp(b, "ACVG", 4) ? 0x20 : !strncmp(b, "ACVC", 4) ? 0x2F : -1;
    }
    char *end;
    long n = strtol(b, &end, 0);
    return end != b && n >= 0 && n < 128 && n != BTN_SHIFT ? (int)n : -1;
}

static int btn_private(snd_rawmidi_t *h)
{
    size_t (*size)(void);
    int (*info)(snd_rawmidi_t *, void *);
    const char *(*sub)(const void *), *(*name)(const void *);
    *(void **)&size = dlsym(RTLD_DEFAULT, "snd_rawmidi_info_sizeof");
    *(void **)&info = dlsym(RTLD_DEFAULT, "snd_rawmidi_info");
    *(void **)&sub  = dlsym(RTLD_DEFAULT, "snd_rawmidi_info_get_subdevice_name");
    *(void **)&name = dlsym(RTLD_DEFAULT, "snd_rawmidi_info_get_name");
    if (!h || !size || !info || !sub || !name) return 0;
    void *i = calloc(1, size());
    int ok = 0;
    if (i && info(h, i) == 0) {
        const char *a = sub(i), *b = name(i);
        ok = (a && strstr(a, "Private")) || (b && strstr(b, "Private"));
    }
    free(i);
    return ok;
}

/* ---- the light ------------------------------------------------------ */
/* What went to the MPC's panel so far: only between two messages may ours go out. */
static struct { unsigned char status, d1; int have, sysex, bare; } btn_o;

static void btn_follow(const unsigned char *b, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        unsigned char c = b[i];
        if (c >= 0xF8) continue;
        if (c == 0xF0) { btn_o.sysex = 1; btn_o.status = 0; btn_o.have = 0; continue; }
        if (c >= 0x80) { btn_o.sysex = 0; btn_o.status = c < 0xF0 ? c : 0; btn_o.have = 0; continue; }
        if (btn_o.sysex || !btn_o.status) continue;
        if ((btn_o.status & 0xE0) == 0xC0) continue;                 /* one data byte */
        if (!btn_o.have) { btn_o.d1 = c; btn_o.have = 1; continue; }
        btn_o.have = 0;
        if (btn_o.status == 0xB0 && btn_o.d1 == atomic_load(&btn_note)) atomic_store(&btn_led, c);
    }
}

static void btn_show(int value)
{
    unsigned char m[3] = { 0xB0, (unsigned char)atomic_load(&btn_note), (unsigned char)value };
    pthread_mutex_lock(&btn_wlock);
    snd_rawmidi_t *h = atomic_load(&btn_out);
    /* bare: the MPC leaves out the status byte across two writes, then ours would change what its next one means */
    if (h && btn_write && !btn_o.sysex && !btn_o.have && !btn_o.bare) btn_write(h, m, 3);
    pthread_mutex_unlock(&btn_wlock);
}

static int btn_light(void) { int v = atomic_load(&btn_led); return v ? v : BTN_DIM; }     /* dark on the MPC: at least dimmed */

/* ---- the thread that does the work ---------------------------------- */
static void btn_wake(void)
{
    pthread_mutex_lock(&btn_lock);
    pthread_cond_signal(&btn_cond);
    pthread_mutex_unlock(&btn_lock);
}

static void *btn_work(void *unused)
{
    (void)unused;
    int lit = 0, blinks = 0;
    for (;;) {
        int run = atomic_load(&g_rec.state) != REC_IDLE;
        pthread_mutex_lock(&btn_lock);
        if (!btn_presses) {
            if (run) {
                struct timespec t;
                clock_gettime(CLOCK_MONOTONIC, &t);
                t.tv_nsec += BTN_BLINK_MS * 1000000L;
                if (t.tv_nsec >= 1000000000L) { t.tv_nsec -= 1000000000L; t.tv_sec++; }
                pthread_cond_timedwait(&btn_cond, &btn_lock, &t);
            } else if (!blinks) {
                pthread_cond_wait(&btn_cond, &btn_lock);
            }
        }
        int press = btn_presses;
        btn_presses = 0;
        pthread_mutex_unlock(&btn_lock);
        if (press) {
            int st = atomic_load(&g_rec.state);
            if (st == REC_RUN) rec_stop();
            else if (st == REC_IDLE && !rec_start(0, -1))
                for (int i = 0; i < 10; i++) { btn_show(i & 1 ? 0 : btn_light()); rec_msleep(BTN_ERROR_MS); }
            dbg("button: state was %d, now %d, err=%d\n", st, atomic_load(&g_rec.state), atomic_load(&g_rec.err));
            blinks = 1;
        }
        if (atomic_load(&g_rec.state) != REC_IDLE) { lit = !lit; blinks = 1; btn_show(lit ? btn_light() : 0); }
        else if (blinks) { blinks = lit = 0; btn_show(atomic_load(&btn_led)); }
    }
    return NULL;
}

static void btn_start(void)
{
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(&btn_cond, &a);
    pthread_condattr_destroy(&a);
    init_syms();
    int note = btn_find();
    pthread_t th;
    if (note >= 0 && pthread_create(&th, NULL, btn_work, NULL) == 0) {
        pthread_detach(th);
        atomic_store(&btn_note, note);
    }
    dbg("button: note %d\n", atomic_load(&btn_note));
}

/* called by rec_start(), so that the light also blinks when a script started it */
static void rec_started(void) { if (atomic_load(&btn_note) >= 0) btn_wake(); }

/* ---- the buttons ---------------------------------------------------- */
static struct { unsigned char status, d1; int have, sysex; } btn_i;

static void btn_filter(unsigned char *b, size_t n)
{
    int note = atomic_load(&btn_note);
    if (note < 0) return;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = b[i];
        if (c >= 0xF8) continue;
        if (c == 0xF0) { btn_i.sysex = 1; btn_i.status = 0; btn_i.have = 0; continue; }
        if (c >= 0x80) { btn_i.sysex = 0; btn_i.status = c < 0xF0 ? c : 0; btn_i.have = 0; continue; }
        if (btn_i.sysex || !btn_i.status || (btn_i.status & 0xE0) == 0xC0) continue;
        if (!btn_i.have) { btn_i.d1 = c; btn_i.have = 1; continue; }
        btn_i.have = 0;
        int on = btn_i.status == 0x90 && c > 0;
        if (!on && btn_i.status != 0x80 && btn_i.status != 0x90) continue;
        if (btn_i.d1 == BTN_SHIFT) atomic_store(&btn_shift, on);
        else if (btn_i.d1 == note && on && atomic_load(&btn_shift)) {
            b[i] = 0;                                        /* the MPC sees a release it can ignore */
            pthread_mutex_lock(&btn_lock);
            btn_presses = 1;
            pthread_cond_signal(&btn_cond);
            pthread_mutex_unlock(&btn_lock);
        }
    }
}

int snd_rawmidi_open(snd_rawmidi_t **in, snd_rawmidi_t **out, const char *name, int mode)
{
    pthread_once(&btn_once, btn_load);
    if (!btn_open) return -ENOSYS;
    int r = btn_open(in, out, name, mode);
    if (r < 0) return r;
    int i = in && *in && btn_private(*in), o = out && *out && btn_private(*out);
    if (i || o) pthread_once(&btn_thread_once, btn_start);
    if (i) { memset(&btn_i, 0, sizeof btn_i); atomic_store(&btn_shift, 0); atomic_store(&btn_in, *in); }
    if (o) {
        pthread_mutex_lock(&btn_wlock);
        memset(&btn_o, 0, sizeof btn_o);
        atomic_store(&btn_out, *out);
        pthread_mutex_unlock(&btn_wlock);
    }
    return r;
}

int snd_rawmidi_close(snd_rawmidi_t *h)
{
    pthread_once(&btn_once, btn_load);
    if (!btn_close) return -ENOSYS;
    if (h && h == atomic_load(&btn_in)) atomic_store(&btn_in, NULL);
    if (h && h == atomic_load(&btn_out)) {
        pthread_mutex_lock(&btn_wlock);                      /* not while our thread writes to it */
        atomic_store(&btn_out, NULL);
        pthread_mutex_unlock(&btn_wlock);
    }
    return btn_close(h);
}

ssize_t snd_rawmidi_read(snd_rawmidi_t *h, void *buf, size_t n)
{
    pthread_once(&btn_once, btn_load);
    if (!btn_read) return -ENOSYS;
    ssize_t r = btn_read(h, buf, n);
    if (r > 0 && buf && h == atomic_load(&btn_in)) btn_filter(buf, (size_t)r);
    return r;
}

ssize_t snd_rawmidi_write(snd_rawmidi_t *h, const void *buf, size_t n)
{
    pthread_once(&btn_once, btn_load);
    if (!btn_write) return -ENOSYS;
    if (!h || h != atomic_load(&btn_out)) return btn_write(h, buf, n);
    pthread_mutex_lock(&btn_wlock);
    if (n && buf && *(const unsigned char *)buf < 0x80 && !btn_o.sysex && !btn_o.have) btn_o.bare = 1;
    ssize_t r = btn_write(h, buf, n);
    if (r > 0 && buf) btn_follow(buf, (size_t)r);
    pthread_mutex_unlock(&btn_wlock);
    return r;
}

#endif /* OXIE16_BUTTON_H */
