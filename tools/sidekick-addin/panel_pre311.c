// sidekick-panel: an LD_PRELOAD add-in for the MPC app.
//
// The MPC owns the front panel's rawmidi device (/dev/snd/midiC0D0) exclusively, so no
// other process can see or send panel MIDI. This library runs inside the MPC app and wraps
// the libc calls the app uses on that device:
//
//   open*/close   remember which fds are the panel (by path)
//   read/write    see panel traffic: button notes in, LED updates out
//   ppoll/poll    wake the app's MIDI thread when we have bytes to inject
//
// It only wraps libc symbols, never addresses inside the MPC binary, so a firmware update
// can't make it jump into the wrong code. What an update CAN change is the panel's note
// map, so injecting is gated:
//
//   * the firmware build (/etc/version) and the device (product code) must be ones we tested,
//     or sidekick.conf says untested_firmware=1;
//   * the panel input fd must have been found;
//   * sidekick.conf must not say control=0.
//
// When the gate is closed the add-in only observes. It also copies the signed controller
// script from its folder into MPC's Devices folder when MPC starts (install_script). Everything it learns goes to
// /dev/shm/mpc-sidekick/panel.json, which the relay reads; the controller script and its
// Q-Link rendering don't depend on this library at all.
//
// The panel map (Live III, firmware 20261106132031):
//   in   note 0x00 ch1   Q-Link button (press cycles banks 1-4; with Shift, backwards)
//   in   note 0x31 ch1   Shift
//   out  CC 0x5a-0x5d    bank 1-4 LEDs: non-zero = the active bank
// Bank selection also needs a runtime check: it stays off until a bank LED write has been
// seen, so a firmware that moved the LEDs (and likely the button) never gets injected into.
//
// Q-Link modes are picked on the touchscreen while the Q-Link button is held: a grid of
// tiles, 8 on the top row and 7 below (MODES[]). The add-in sees touches by wrapping read()
// on the touchscreen's evdev fd (found by its ABS_MT axes), so a touch while the button is
// held tells it the mode. To pick one it injects a held button, a tap on the tile and the
// release. The app reads touches through libinput's own epoll set, so the add-in adds a
// second eventfd to that set under the touchscreen's registration (epoll_ctl wrapper):
// when it fires, libinput reads the touch fd and gets the queued events from read().
//
// Commands: /dev/shm/mpc-sidekick/panel-cmd (from the relay) and panel-dev-cmd (from
// mise run mpc:panel-cmd), "<seq> <command>" per line, newest last, replaced by rename. Lines with a seq at or below the last one run are skipped.
//   qlink next | qlink prev | qlink bank <1-4> | qlink mode <1-15>
//   raw <hex bytes>    inject into the panel input (development)
//   trace 1|0          log panel traffic to /dev/shm/mpc-sidekick/panel.trace
//
// No headers but the compiler's own: it is cross-compiled without a Linux sysroot, like
// bridge/bridge.c. Constants and layouts below are Linux aarch64 (asm-generic).

#include <stdarg.h>

typedef unsigned char u8;
typedef unsigned long usize;
typedef long ssize;
typedef unsigned long nfds_t;

struct pollfd {
	int fd;
	short events, revents;
};
struct timespec {
	long sec, nsec;
};

#define POLLIN 0x1
#define O_WRONLY 01
#define O_RDWR 02
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_APPEND 02000
#define O_NONBLOCK 04000
#define O_CLOEXEC 02000000
#define AT_FDCWD (-100)
#define EFD_NONBLOCK 04000
#define EFD_CLOEXEC 02000000
#define IN_CLOSE_WRITE 0x8
#define IN_MOVED_TO 0x80
#define IN_NONBLOCK 04000
#define IN_CLOEXEC 02000000
#define CLOCK_MONOTONIC 1
#define RTLD_NEXT ((void *)-1l)

extern void *dlsym(void *, const char *);
extern int *__errno_location(void);
extern int eventfd(unsigned, int);
extern int inotify_init1(int);
extern int inotify_add_watch(int, const char *, unsigned);
extern int mkdir(const char *, unsigned);
extern int rename(const char *, const char *);
extern int access(const char *, int);
extern int clock_gettime(int, struct timespec *);
extern int snprintf(char *, usize, const char *, ...);
extern int pthread_create(void *, const void *, void *(*)(void *), void *);
extern int pthread_detach(unsigned long);
extern int ioctl(int, unsigned long, ...);

struct epoll_event { // aarch64: not packed, data at offset 8
	unsigned events;
	unsigned long data;
};
#define EPOLLIN 0x1
#define EPOLL_CTL_ADD 1
#define EPOLL_CTL_DEL 2

#define DIR "/dev/shm/mpc-sidekick"
#define CMD_FILE DIR "/panel-cmd"
#define DEV_CMD_FILE DIR "/panel-dev-cmd" // mise run mpc:panel-cmd; its own seqs
#define STATUS_FILE DIR "/panel.json"
#define STATE_FILE DIR "/state.json" // the controller script's; names an open popup
#define TRACE_FILE DIR "/panel.trace"
#define MODE_FILE DIR "/panel-mode" // last Q-Link mode seen, kept across MPC app restarts
#define CONF_NAME "sidekick.conf"     // next to this library: the addin's settings
#define SCRIPT_NAME "MpcSidekick"     // the controller script, also next to this library
#define TRACE_MAX (4 << 20)

// Firmware builds (/etc/version) and devices (device tree inmusic,product-code) the panel
// note map and the mode tiles were checked on. ACVG is the MPC Live III.
static const char *const TESTED[] = {"20261106132031"};
static const char *const TESTED_DEVICES[] = {"ACVG"};

#define VERSION "0.5.0"

// ------------------------------------------------------------- real calls ---

typedef int (*open_fn)(const char *, int, ...);
typedef int (*openat_fn)(int, const char *, int, ...);
typedef int (*close_fn)(int);
typedef ssize (*rw_fn)(int, void *, usize);
typedef ssize (*w_fn)(int, const void *, usize);
typedef int (*ppoll_fn)(struct pollfd *, nfds_t, const struct timespec *, const void *);
typedef int (*poll_fn)(struct pollfd *, nfds_t, int);
typedef int (*epctl_fn)(int, int, int, struct epoll_event *);

static open_fn r_open, r_open64;
static openat_fn r_openat, r_openat64;
static close_fn r_close;
static rw_fn r_read;
static w_fn r_write;
static ppoll_fn r_ppoll;
static poll_fn r_poll;
static epctl_fn r_epoll_ctl;

static void resolve(void) {
	if (__atomic_load_n(&r_read, __ATOMIC_ACQUIRE)) return;
	r_open = (open_fn)dlsym(RTLD_NEXT, "open");
	r_open64 = (open_fn)dlsym(RTLD_NEXT, "open64");
	r_openat = (openat_fn)dlsym(RTLD_NEXT, "openat");
	r_openat64 = (openat_fn)dlsym(RTLD_NEXT, "openat64");
	r_close = (close_fn)dlsym(RTLD_NEXT, "close");
	r_write = (w_fn)dlsym(RTLD_NEXT, "write");
	r_ppoll = (ppoll_fn)dlsym(RTLD_NEXT, "ppoll");
	r_poll = (poll_fn)dlsym(RTLD_NEXT, "poll");
	r_epoll_ctl = (epctl_fn)dlsym(RTLD_NEXT, "epoll_ctl");
	if (!r_open64) r_open64 = r_open;
	if (!r_openat64) r_openat64 = r_openat;
	__atomic_store_n(&r_read, (rw_fn)dlsym(RTLD_NEXT, "read"), __ATOMIC_RELEASE);
}

// ------------------------------------------------------------------ utils ---

static usize slen(const char *s) {
	usize n = 0;
	while (s[n]) n++;
	return n;
}
static int prefix(const char *s, const char *p) {
	while (*p)
		if (*s++ != *p++) return 0;
	return 1;
}
static int same(const char *a, const char *b) {
	while (*a && *a == *b) a++, b++;
	return *a == *b;
}
static long now_ms(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.sec * 1000 + t.nsec / 1000000;
}
static void say(const char *msg) { // to the acvs journal
	char b[256];
	int n = snprintf(b, sizeof b, "MpcSidekick-panel: %s\n", msg);
	if (n > 0) r_write(2, b, (usize)n < sizeof b ? (usize)n : sizeof b - 1);
}

// --------------------------------------------------------------- fd roles ---

#define MAXFD 4096
enum { ROLE_NONE, ROLE_IN, ROLE_OUT, ROLE_INOUT, ROLE_TOUCH };
static u8 role[MAXFD];
static int panel_in = -1; // the fd the app reads the panel from

static int role_of(int fd) { return fd >= 0 && fd < MAXFD ? role[fd] : ROLE_NONE; }

// ------------------------------------------------------------------ state ---

static struct {
	long reads, writes, injected, delivered, polls_hooked;
	int tested, inject_ok;
	int control;           // settings: control=1 (default) lets the page switch banks and modes
	int untested_firmware; // settings: untested_firmware=1 switches on untested builds/devices too
	char device[16];
	int bank; // 1-4 from the bank LEDs, 0 until one is seen
	int mode; // 1-15 from touches while the Q-Link button is held, 0 if unknown
	char fw[32];
} st;

static int trace_fd = -1;
static long trace_size;
static int trace_on;

static void trace(char dir, int fd, const u8 *b, ssize n) {
	if (!trace_on || trace_fd < 0 || n <= 0 || trace_size > TRACE_MAX) return;
	char line[1024];
	int o = snprintf(line, sizeof line, "%ld %c%d", now_ms(), dir, fd);
	for (ssize i = 0; i < n && o < (int)sizeof line - 4; i++) o += snprintf(line + o, sizeof line - o, " %02x", b[i]);
	line[o++] = '\n';
	trace_size += o;
	r_write(trace_fd, line, (usize)o);
}

// struct input_event on aarch64: 16-byte timeval, u16 type, u16 code, s32 value.
static void trace_input(int fd, const u8 *b, ssize n) {
	if (!trace_on || trace_fd < 0 || trace_size > TRACE_MAX) return;
	char line[1024];
	int o = snprintf(line, sizeof line, "%ld T%d", now_ms(), fd);
	for (ssize i = 0; i + 24 <= n && o < (int)sizeof line - 24; i += 24) {
		unsigned short type = b[i + 16] | b[i + 17] << 8, code = b[i + 18] | b[i + 19] << 8;
		int value = (int)(b[i + 20] | b[i + 21] << 8 | b[i + 22] << 16 | (unsigned)b[i + 23] << 24);
		if (type) o += snprintf(line + o, sizeof line - o, " %x:%x:%d", type, code, value);
	}
	line[o++] = '\n';
	trace_size += o;
	r_write(trace_fd, line, (usize)o);
}

static void trace_set(int on) {
	if (on && trace_fd < 0) {
		trace_fd = r_open(TRACE_FILE, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0644);
		trace_size = 0;
	}
	trace_on = on && trace_fd >= 0;
}

// ------------------------------------------------------------ bank detection ---

#define NOTE_QLINK 0x00
#define NOTE_SHIFT 0x31
#define CC_BANK1 0x5a

// Scan what the app sends the panel for bank LED changes. Sysex is skipped; running
// status is followed within one write (the app sends whole messages per write).
static void watch_leds(const u8 *b, ssize n) {
	u8 status = 0;
	for (ssize i = 0; i < n;) {
		u8 c = b[i];
		if (c == 0xf0) {
			while (i < n && b[i] != 0xf7) i++;
			i++;
			continue;
		}
		if (c >= 0xf8) { // realtime, can sit anywhere
			i++;
			continue;
		}
		if (c & 0x80) status = c, i++;
		if (!status) {
			i++;
			continue;
		}
		u8 kind = status & 0xf0;
		int len = kind == 0xc0 || kind == 0xd0 ? 1 : status >= 0xf0 ? 0 : 2;
		if (i + len > n) break;
		if (status == 0xb0 && b[i] >= CC_BANK1 && b[i] < CC_BANK1 + 4 && b[i + 1])
			__atomic_store_n(&st.bank, b[i] - CC_BANK1 + 1, __ATOMIC_RELEASE);
		i += len;
	}
}

// ------------------------------------------------------------- mode tiles ---

// Tile centers in raw touchscreen units (Live III): columns every 207 from x=303,
// rows at y=1782 (tiles 1-8) and y=1332 (tiles 9-15).
#define TILE_X0 303
#define TILE_DX 207
static const int TILE_ROW_Y[2] = {1782, 1332};
#define NMODES 15
static void tile_center(int mode, int *x, int *y) {
	int i = mode - 1, row = i / 8, col = i % 8;
	*x = TILE_X0 + col * TILE_DX;
	*y = TILE_ROW_Y[row];
}
static int tile_at(int x, int y) {
	int row = y > (TILE_ROW_Y[0] + TILE_ROW_Y[1]) / 2 ? 0 : 1;
	int dy = y - TILE_ROW_Y[row];
	if (dy < -230 || dy > 230) return 0;
	int col = (x - TILE_X0 + TILE_DX / 2) / TILE_DX;
	if (x < TILE_X0 - TILE_DX / 2 || col > 7 || (row == 1 && col > 6)) return 0;
	return row * 8 + col + 1;
}

static int qlink_held, tapped_in_hold;
static int overlay(void); // below
static long qlink_released_at; // ms, last time the button went up (real or injected)

// Q-Link button state from what the app reads from the panel (real and injected).
static void watch_panel_in(const u8 *b, ssize n) {
	for (ssize i = 0; i + 2 < n; i++) {
		if ((b[i] & 0xf0) != 0x80 && (b[i] & 0xf0) != 0x90) continue;
		if (b[i + 1] != 0x00) continue; // NOTE_QLINK
		int on = (b[i] & 0xf0) == 0x90 && b[i + 2];
		if (on && !qlink_held) tapped_in_hold = 0;
		if (!on && qlink_held) qlink_released_at = now_ms();
		qlink_held = on;
		i += 2;
	}
}

// Touches the app reads (real and injected): a tap on a mode tile of the Q-Link overlay
// picks the mode.
static int touch_x, touch_y, touch_down;
static void watch_touch(const u8 *b, ssize n) {
	for (ssize i = 0; i + 24 <= n; i += 24) {
		unsigned short type = b[i + 16] | b[i + 17] << 8, code = b[i + 18] | b[i + 19] << 8;
		int v = (int)(b[i + 20] | b[i + 21] << 8 | b[i + 22] << 16 | (unsigned)b[i + 23] << 24);
		if (type == 3 && (code == 0x35 || code == 0)) touch_x = v;
		else if (type == 3 && (code == 0x36 || code == 1)) touch_y = v;
		else if (type == 1 && code == 0x14a) touch_down = v;
		else if (type == 0 && touch_down == 1) {
			touch_down = 2; // handled
			// The first tap of a hold, or any tap while the overlay is open (opened without
			// holding, or a second mode picked in one hold).
			if ((qlink_held && !tapped_in_hold) || overlay() > 0) {
				tapped_in_hold = 1;
				int m = tile_at(touch_x, touch_y);
				if (m) __atomic_store_n(&st.mode, m, __ATOMIC_RELEASE);
			}
		}
	}
}

// ---------------------------------------------------------- injection queue ---

static u8 q[512];
static unsigned qh, qt; // head (read), tail (write), modulo sizeof q
static int qlock;
static int wake_fd = -1; // eventfd: readable while q has bytes

static void lock(void) {
	while (__atomic_exchange_n(&qlock, 1, __ATOMIC_ACQUIRE))
		;
}
static void unlock(void) { __atomic_store_n(&qlock, 0, __ATOMIC_RELEASE); }
static int q_has(void) { return __atomic_load_n(&qh, __ATOMIC_ACQUIRE) != __atomic_load_n(&qt, __ATOMIC_ACQUIRE); }

static int inject(const u8 *b, int n) {
	if (!st.inject_ok || wake_fd < 0 || n <= 0) return 0;
	lock();
	unsigned used = (qt - qh) % sizeof q;
	if (used + n >= sizeof q) {
		unlock();
		return 0;
	}
	for (int i = 0; i < n; i++) q[(qt + i) % sizeof q] = b[i];
	__atomic_store_n(&qt, (qt + n) % sizeof q, __ATOMIC_RELEASE);
	unsigned long one = 1;
	r_write(wake_fd, &one, 8);
	unlock();
	st.injected += n;
	return 1;
}

// Length of the MIDI message starting at q[qh]: the real panel delivers one per read, and
// the app handles only the first message of a read (a burst of knob turns in one read
// counted as a single tick).
static usize q_msg_len(void) {
	usize avail = (qt - qh) % sizeof q;
	u8 s = q[qh];
	if (s == 0xf0) {
		for (usize i = 1; i < avail; i++)
			if (q[(qh + i) % sizeof q] == 0xf7) return i + 1;
		return avail;
	}
	usize len = s >= 0xc0 && s <= 0xdf ? 2 : s >= 0x80 && s <= 0xef ? 3 : 1;
	return len < avail ? len : avail;
}

// Called instead of the real read when injected bytes are waiting: one message per call.
static ssize q_read(u8 *buf, usize cap) {
	lock();
	usize n = 0, len = qh != qt ? q_msg_len() : 0;
	while (qh != qt && n < cap && n < len) {
		buf[n++] = q[qh];
		qh = (qh + 1) % sizeof q;
	}
	if (qh == qt) {
		unsigned long v;
		r_read(wake_fd, &v, 8); // nonblocking: reset the eventfd
	}
	unlock();
	st.delivered += n;
	trace('I', panel_in, buf, (ssize)n);
	return (ssize)n;
}

// The touch queue: whole input_events, read by libinput from the touch fd.
static u8 tq[24 * 32];
static unsigned tqh, tqt;
static int touch_fd = -1, touch_wake = -1, touch_ep = -1;
static unsigned long touch_data;
static int tq_has(void) { return __atomic_load_n(&tqh, __ATOMIC_ACQUIRE) != __atomic_load_n(&tqt, __ATOMIC_ACQUIRE); }

static void put_event(u8 *e, unsigned short type, unsigned short code, int value) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	long sec = t.sec, usec = t.nsec / 1000;
	for (int i = 0; i < 8; i++) e[i] = (u8)(sec >> (8 * i)), e[8 + i] = (u8)(usec >> (8 * i));
	e[16] = (u8)type, e[17] = (u8)(type >> 8), e[18] = (u8)code, e[19] = (u8)(code >> 8);
	for (int i = 0; i < 4; i++) e[20 + i] = (u8)((unsigned)value >> (8 * i));
}

static int inject_touch(const int (*ev)[3], int count) {
	if (!st.inject_ok || touch_ep < 0 || touch_wake < 0) return 0;
	lock();
	unsigned used = (tqt - tqh) % sizeof tq;
	if (used + count * 24 >= sizeof tq) {
		unlock();
		return 0;
	}
	for (int k = 0; k < count; k++) {
		u8 e[24];
		put_event(e, (unsigned short)ev[k][0], (unsigned short)ev[k][1], ev[k][2]);
		for (int i = 0; i < 24; i++) tq[(tqt + k * 24 + i) % sizeof tq] = e[i];
	}
	__atomic_store_n(&tqt, (tqt + count * 24) % sizeof tq, __ATOMIC_RELEASE);
	unsigned long one = 1;
	r_write(touch_wake, &one, 8);
	unlock();
	return 1;
}

static ssize tq_read(u8 *buf, usize cap) {
	lock();
	usize n = 0;
	while (tqh != tqt && n + 24 <= cap) {
		for (int i = 0; i < 24; i++) buf[n + i] = tq[(tqh + i) % sizeof tq];
		tqh = (tqh + 24) % sizeof tq;
		n += 24;
	}
	if (tqh == tqt) {
		unsigned long v;
		r_read(touch_wake, &v, 8);
	}
	unlock();
	return (ssize)n;
}

// Tap the touchscreen at (x, y), as the panel's ILI210x reports it.
static int tap_seq;
static int tap(int x, int y, int down) {
	if (down) {
		int ev[][3] = {{3, 0x39, 5000 + (tap_seq++ & 0xfff)}, {3, 0x35, x}, {3, 0x36, y}, {1, 0x14a, 1},
		               {3, 0, x},   {3, 1, y},  {0, 0, 0}};
		return inject_touch(ev, 7);
	}
	int ev[][3] = {{3, 0x39, -1}, {1, 0x14a, 0}, {0, 0, 0}};
	return inject_touch(ev, 3);
}

// ------------------------------------------------------------ the wrappers ---

static void start(void);

// EVIOCGBIT(EV_ABS, 8): which absolute axes the device has.
#define EVIOCGBIT_ABS8 ((2ul << 30) | (8ul << 16) | ('E' << 8) | (0x20 + 3))

static void untouch(void) { // the touchscreen went away: take our eventfd out of libinput's set
	if (touch_ep >= 0 && touch_wake >= 0) r_epoll_ctl(touch_ep, EPOLL_CTL_DEL, touch_wake, 0);
	touch_ep = -1;
	touch_fd = -1;
}

int epoll_ctl(int ep, int op, int fd, struct epoll_event *ev) {
	resolve();
	int r = r_epoll_ctl(ep, op, fd, ev);
	if (r || fd < 0 || fd != touch_fd) return r;
	if (op == EPOLL_CTL_DEL) {
		int keep = touch_fd;
		untouch();
		touch_fd = keep;
	} else if (op == EPOLL_CTL_ADD && ev && touch_wake >= 0) {
		struct epoll_event ours = {EPOLLIN, ev->data};
		if (r_epoll_ctl(ep, EPOLL_CTL_ADD, touch_wake, &ours) == 0) {
			touch_ep = ep;
			touch_data = ev->data;
			say("touchscreen registered");
		}
	}
	return r;
}

static void note_open(int fd, const char *path, int flags) {
	if (fd >= 0 && fd < MAXFD && path && prefix(path, "/dev/input/event")) {
		role[fd] = ROLE_TOUCH; // traced; the touchscreen is the one with multitouch X
		unsigned long abs = 0;
		if (ioctl(fd, EVIOCGBIT_ABS8, &abs) >= 0 && (abs >> 0x35 & 1)) {
			if (touch_wake < 0) touch_wake = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
			touch_fd = fd;
		}
		return;
	}
	if (fd < 0 || fd >= MAXFD || !path || !prefix(path, "/dev/snd/midiC")) return;
	int acc = flags & 3;
	role[fd] = acc == O_WRONLY ? ROLE_OUT : acc == O_RDWR ? ROLE_INOUT : ROLE_IN;
	if (role[fd] != ROLE_OUT && panel_in < 0) panel_in = fd;
	char m[128];
	snprintf(m, sizeof m, "panel fd %d %s (%s)", fd, path, role[fd] == ROLE_OUT ? "out" : "in");
	say(m);
	start();
}

// The mode argument is only passed with O_CREAT or O_TMPFILE (__O_TMPFILE is 020000000).
static int mode_of(int flags, va_list ap) { return flags & (O_CREAT | 020000000) ? va_arg(ap, int) : 0; }

int open(const char *p, int f, ...) {
	resolve();
	va_list ap;
	va_start(ap, f);
	int m = mode_of(f, ap);
	va_end(ap);
	int fd = r_open(p, f, m);
	note_open(fd, p, f);
	return fd;
}
int open64(const char *p, int f, ...) {
	resolve();
	va_list ap;
	va_start(ap, f);
	int m = mode_of(f, ap);
	va_end(ap);
	int fd = r_open64(p, f, m);
	note_open(fd, p, f);
	return fd;
}
int openat(int d, const char *p, int f, ...) {
	resolve();
	va_list ap;
	va_start(ap, f);
	int m = mode_of(f, ap);
	va_end(ap);
	int fd = r_openat(d, p, f, m);
	note_open(fd, p, f);
	return fd;
}
int openat64(int d, const char *p, int f, ...) {
	resolve();
	va_list ap;
	va_start(ap, f);
	int m = mode_of(f, ap);
	va_end(ap);
	int fd = r_openat64(d, p, f, m);
	note_open(fd, p, f);
	return fd;
}
// Fortified callers (_FORTIFY_SOURCE) use these.
int __open_2(const char *p, int f) { return open(p, f); }
int __open64_2(const char *p, int f) { return open64(p, f); }

int close(int fd) {
	resolve();
	if (fd >= 0 && fd < MAXFD && role[fd]) {
		role[fd] = ROLE_NONE;
		if (fd == panel_in) panel_in = -1;
		if (fd == touch_fd) untouch();
	}
	return r_close(fd);
}

ssize read(int fd, void *buf, usize n) {
	resolve();
	if (fd < 0 || (fd != panel_in && fd != touch_fd)) {
		ssize r = r_read(fd, buf, n);
		if (r > 0 && role_of(fd) == ROLE_TOUCH) trace_input(fd, buf, r);
		return r;
	}
	if (fd == touch_fd) {
		ssize r = tq_has() ? tq_read(buf, n) : r_read(fd, buf, n);
		if (r > 0) watch_touch(buf, r), trace_input(fd, buf, r);
		return r;
	}
	if (q_has()) {
		ssize r = q_read(buf, n);
		watch_panel_in(buf, r);
		return r;
	}
	ssize r = r_read(fd, buf, n);
	if (r > 0) {
		st.reads++;
		watch_panel_in(buf, r);
		trace('<', fd, buf, r);
	}
	return r;
}

ssize write(int fd, const void *buf, usize n) {
	resolve();
	ssize r = r_write(fd, buf, n);
	if (r > 0 && (role_of(fd) == ROLE_OUT || role_of(fd) == ROLE_INOUT)) {
		st.writes++;
		watch_leds(buf, r);
		trace('>', fd, buf, r);
	}
	return r;
}

static int panel_index(struct pollfd *fds, nfds_t n) {
	if (panel_in < 0 || !st.inject_ok) return -1;
	for (nfds_t i = 0; i < n; i++)
		if (fds[i].fd == panel_in && (fds[i].events & POLLIN)) return (int)i;
	return -1;
}

// Poll the caller's fds plus our eventfd. When the eventfd fires, report the panel fd as
// readable, so the app reads it and gets the queued bytes from read() above.
#define MAXPOLL 32
static int hooked_poll(struct pollfd *fds, nfds_t n, int idx, const struct timespec *ts, const void *ss, int ms) {
	st.polls_hooked++;
	for (;;) {
		if (q_has()) {
			for (nfds_t i = 0; i < n; i++) fds[i].revents = 0;
			fds[idx].revents = POLLIN;
			return 1;
		}
		struct pollfd l[MAXPOLL + 1];
		for (nfds_t i = 0; i < n; i++) l[i] = fds[i];
		l[n].fd = wake_fd, l[n].events = POLLIN, l[n].revents = 0;
		int r = ts || ss || ms == -2 ? r_ppoll(l, n + 1, ts, ss) : r_poll(l, n + 1, ms);
		for (nfds_t i = 0; i < n; i++) fds[i].revents = l[i].revents;
		if (r <= 0 || !(l[n].revents & POLLIN)) return r;
		r--; // our eventfd counted
		if (q_has()) {
			if (!fds[idx].revents) r++;
			fds[idx].revents |= POLLIN;
		}
		if (r > 0) return r;
		// The queue drained between the wakeup and now: poll again. A timeout restarts,
		// so this wait can run a little long; the app only uses it to idle.
	}
}

int ppoll(struct pollfd *fds, nfds_t n, const struct timespec *ts, const void *ss) {
	resolve();
	int idx = n <= MAXPOLL ? panel_index(fds, n) : -1;
	if (idx < 0) return r_ppoll(fds, n, ts, ss);
	return hooked_poll(fds, n, idx, ts, ss, -2);
}

int poll(struct pollfd *fds, nfds_t n, int ms) {
	resolve();
	int idx = n <= MAXPOLL ? panel_index(fds, n) : -1;
	if (idx < 0) return r_poll(fds, n, ms);
	return hooked_poll(fds, n, idx, 0, 0, ms < 0 ? -1 : ms);
}

// Fortified callers (_FORTIFY_SOURCE) use these.
int __poll_chk(struct pollfd *fds, nfds_t n, int ms, usize len) {
	(void)len;
	return poll(fds, n, ms);
}
int __ppoll_chk(struct pollfd *fds, nfds_t n, const struct timespec *ts, const void *ss, usize len) {
	(void)len;
	return ppoll(fds, n, ts, ss);
}
ssize __read_chk(int fd, void *buf, usize n, usize len) {
	(void)len;
	return read(fd, buf, n);
}

// ------------------------------------------------------------ the control thread ---

static int read_file(const char *path, char *buf, int cap) {
	int fd = r_open(path, O_CLOEXEC);
	if (fd < 0) return -1;
	int n = 0;
	for (;;) {
		ssize r = r_read(fd, buf + n, cap - 1 - n);
		if (r <= 0) break;
		n += (int)r;
	}
	r_close(fd);
	buf[n] = 0;
	return n;
}

static int can_select(void) { return st.inject_ok && panel_in >= 0 && st.bank; }
static int can_select_mode(void) { return can_select() && touch_ep >= 0; }

static void write_status(void) {
	char b[700], bankstr[8] = "null", modestr[8] = "null";
	if (st.bank) snprintf(bankstr, sizeof bankstr, "%d", st.bank);
	if (st.mode) snprintf(modestr, sizeof modestr, "%d", st.mode);
	int n = snprintf(b, sizeof b,
	                 "{\"version\":\"%s\",\"firmware\":\"%s\",\"device\":\"%s\",\"tested\":%s,\"control\":%s,"
	                 "\"panel_found\":%s,\"can_inject\":%s,\"trace\":%s,\"reads\":%ld,\"writes\":%ld,"
	                 "\"injected\":%ld,\"delivered\":%ld,\"pending\":%u,\"polls_hooked\":%ld,"
	                 "\"bank\":%s,\"can_select_bank\":%s,\"mode\":%s,\"can_select_mode\":%s,\"t\":%ld}\n",
	                 VERSION, st.fw, st.device, st.tested ? "true" : "false", st.control ? "true" : "false",
	                 panel_in >= 0 ? "true" : "false",
	                 st.inject_ok ? "true" : "false", trace_on ? "true" : "false", st.reads, st.writes,
	                 st.injected, st.delivered, (qt - qh) % (unsigned)sizeof q, st.polls_hooked, bankstr,
	                 can_select() ? "true" : "false", modestr, can_select_mode() ? "true" : "false", now_ms());
	int fd = r_open(STATUS_FILE ".tmp", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0) return;
	r_write(fd, b, (usize)n);
	r_close(fd);
	rename(STATUS_FILE ".tmp", STATUS_FILE);
}

static int hexval(char c) {
	return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
}

static void sleep_ms(int ms) { r_poll(0, 0, ms); }

// Press and release, as two reads like the real button. Then wait for the app to light
// the next bank LED, so a following press isn't lost.
static int press(u8 note, int shifted) {
	int before = st.bank;
	u8 sh_on[] = {0x90, NOTE_SHIFT, 0x7f}, sh_off[] = {0x80, NOTE_SHIFT, 0x00};
	u8 on[] = {0x90, note, 0x7f}, off[] = {0x80, note, 0x00};
	if (shifted && !inject(sh_on, 3)) return 0;
	if (shifted) sleep_ms(20);
	int ok = inject(on, 3);
	sleep_ms(30);
	ok = inject(off, 3) && ok;
	if (shifted) sleep_ms(20), inject(sh_off, 3);
	for (int t = 0; ok && t < 30 && st.bank == before; t++) sleep_ms(10);
	return ok && st.bank != before;
}

// Hold the Q-Link button, tap the mode's tile once the overlay is up, release.
// Shorter than ~200 ms and the app also takes the press as a tap, nudging the bank
// (measured on the Live III); 250 ms and up are clean.
//
// A new hold must also start well after the last release. Within ~2 s of a mode change the
// overlay still opens, but the tap is often lost (seen as Pan -> Screen not switching);
// 2 s apart was reliable on the Live III. Mode commands that queue up in the meantime
// collapse to the newest, so tapping through several modes ends on the last one.
static int hold_ms = 300; // "hold <ms>" changes it (development)
static int gap_ms = 2000; // "gap <ms>" changes it (development)
// The controller script marks state.json with the open popup ({"popup":"Q-Links",...}).
// Returns 1 if the Q-Link overlay is open, 0 if not, -1 if another popup is.
static int overlay(void) {
	static char b[64];
	if (read_file(STATE_FILE, b, sizeof b) < 0 || !prefix(b, "{\"popup\":")) return 0;
	return prefix(b, "{\"popup\":\"Q-Links\"") ? 1 : -1;
}

// Q-Link mode buttons. The Live III has none, but its firmware takes the MPC One Gen 2's
// (notes from QEngine's mpcsurface): they switch at once, with no overlay. Project opens
// Project 1 from any other mode and toggles 1 <-> 2 when pressed again. The other modes
// have no button and go through the overlay.
static u8 mode_button(int mode) {
	switch (mode) {
	case 4: case 12: return 0x3b; // Project 1, Project 2
	case 5: return 0x3c;          // Track
	case 6: return 0x3d;          // Pad Scene
	case 14: return 0x3e;         // Pad Param
	case 15: return 0x3f;         // Screen
	}
	return 0;
}
static int button_gap_ms = 150; // between Project presses; "bgap <ms>" changes it (development)

static void press_mode_button(int mode) {
	u8 note = mode_button(mode);
	u8 on[] = {0x90, note, 0x7f}, off[] = {0x80, note, 0x00};
	// Project 2 needs Project 1 first, unless that's where the MPC already is.
	int presses = mode == 12 && st.mode != 4 ? 2 : 1;
	for (int i = 0; i < presses; i++) {
		if (i) sleep_ms(button_gap_ms);
		if (!inject(on, 3)) return;
		sleep_ms(30);
		inject(off, 3);
	}
	__atomic_store_n(&st.mode, mode, __ATOMIC_RELEASE);
	qlink_released_at = now_ms(); // an overlay switch right after waits its gap from here
	char m[64];
	snprintf(m, sizeof m, "qlink mode %d: pressed its mode button x%d", mode, presses);
	say(m);
}

static void select_mode(int mode) {
	char m[96];
	if (mode_button(mode) && can_select()) {
		if (qlink_held) {
			say("qlink mode: the Q-Link button is held on the MPC; not touching it");
			return;
		}
		// Let a switch through the overlay finish first.
		for (long t = now_ms(); overlay() > 0 && now_ms() - t < 1500;) sleep_ms(15);
		press_mode_button(mode);
		return;
	}
	if (!can_select_mode()) {
		say("qlink mode: mode selection is off (gate closed, or no touchscreen registered)");
		return;
	}
	if (qlink_held) {
		say("qlink mode: the Q-Link button is held on the MPC; not touching it");
		return;
	}
	if (overlay() < 0) {
		say("qlink mode: another popup is open on the MPC; not touching it");
		return;
	}
	long wait = qlink_released_at + gap_ms - now_ms();
	if (wait > 0) sleep_ms((int)wait);
	// The last switch's overlay must have closed, or its marker would read as this one's.
	for (long t = now_ms(); overlay() != 0 && now_ms() - t < 1500;) sleep_ms(15);
	if (overlay() != 0) {
		say("qlink mode: a popup is still open on the MPC; not touching it");
		return;
	}
	int x, y;
	tile_center(mode, &x, &y);
	u8 on[] = {0x90, NOTE_QLINK, 0x7f}, off[] = {0x80, NOTE_QLINK, 0x00};
	if (!inject(on, 3)) return;
	// Tap only once the overlay is really up: on some screens it opens late or not at all,
	// and a tap there would land on whatever is underneath.
	long t0 = now_ms();
	int open = 0;
	while (!(open = overlay() > 0) && now_ms() - t0 < 1500) sleep_ms(15);
	long open_after = now_ms() - t0;
	long left = hold_ms - (now_ms() - t0);
	if (left > 0) sleep_ms((int)left);
	int ok = 0;
	if (open) {
		ok = tap(x, y, 1);
		sleep_ms(80);
		ok = tap(x, y, 0) && ok;
		sleep_ms(100);
	}
	inject(off, 3); // after 1.5 s held, the release doesn't count as a bank press
	if (!open) {
		snprintf(m, sizeof m, "qlink mode %d: the Q-Link overlay didn't open; nothing tapped", mode);
		say(m);
		return;
	}
	for (int t = 0; t < 30 && st.mode != mode; t++) sleep_ms(10);
	snprintf(m, sizeof m, "qlink mode %d: %s; overlay open after %ld ms", mode, ok ? "tapped" : "tap not queued",
	         open_after);
	say(m);
}

// Q-Link knobs k = 0-3, top to bottom (Live III): touching sends note 0x54+k, turning sends
// CC 0x10+k with a relative value (1-63 clockwise, 127 down counter-clockwise). The app only
// counts turns once the touch has registered, and one message can carry several steps.
#define NOTE_KNOB_TOUCH 0x54
#define CC_KNOB 0x10
#define KNOB_TOUCH_MS 120 // touch -> first turn
#define KNOB_IDLE_MS 400  // last turn -> release
#define KNOB_MAX_STEP 10  // steps per message
static int knob_touched = -1;
static long knob_release_at;

static void knob_release(void) {
	if (knob_touched < 0) return;
	u8 off[] = {0x80, (u8)(NOTE_KNOB_TOUCH + knob_touched), 0x00};
	inject(off, 3);
	knob_touched = -1;
}

static void qlink(const char *arg);

// Turn knob (1-4) of bank (1-4) by steps, as a hand on the knob would: select the bank,
// touch the knob, turn, and let go after KNOB_IDLE_MS without turns.
static void turn(int bank, int knob, int steps) {
	char m[64];
	if (qlink_held) {
		say("qlink turn: the Q-Link button is held on the MPC; not touching it");
		return;
	}
	if (overlay() < 0) {
		say("qlink turn: a popup is open on the MPC; not touching it");
		return;
	}
	if (st.bank != bank) {
		knob_release();
		snprintf(m, sizeof m, "bank %d", bank);
		qlink(m);
		if (st.bank != bank) return;
	}
	int k = knob - 1;
	if (knob_touched != k) {
		knob_release();
		u8 on[] = {0x90, (u8)(NOTE_KNOB_TOUCH + k), 0x7f};
		if (!inject(on, 3)) return;
		knob_touched = k;
		sleep_ms(KNOB_TOUCH_MS);
	}
	while (steps) {
		int n = steps > KNOB_MAX_STEP ? KNOB_MAX_STEP : steps < -KNOB_MAX_STEP ? -KNOB_MAX_STEP : steps;
		u8 cc[] = {0xb0, (u8)(CC_KNOB + k), (u8)(n > 0 ? n : 128 + n)};
		if (!inject(cc, 3)) break;
		steps -= n;
	}
	knob_release_at = now_ms() + KNOB_IDLE_MS;
}

static void qlink(const char *arg) {
	char m[96];
	if (prefix(arg, "mode ")) {
		int v = 0;
		for (const char *p = arg + 5; *p >= '0' && *p <= '9'; p++) v = v * 10 + (*p - '0');
		if (v >= 1 && v <= NMODES) select_mode(v);
		else say("qlink mode: expects 1-15");
		return;
	}
	if (!can_select()) {
		say("qlink: bank selection is off (gate closed, or no bank LED seen yet)");
		return;
	}
	if (prefix(arg, "turn ")) { // turn <bank 1-4> <knob 1-4> <steps -127..127, not 0>
		const char *p = arg + 5;
		int bank = *p >= '1' && *p <= '4' && p[1] == ' ' ? *p - '0' : 0;
		int knob = bank && p[2] >= '1' && p[2] <= '4' && p[3] == ' ' ? p[2] - '0' : 0;
		int sign = 1, n = 0;
		p += 4;
		if (*p == '-') sign = -1, p++;
		for (; *p >= '0' && *p <= '9' && n < 1000; p++) n = n * 10 + (*p - '0');
		if (!knob || *p || n < 1 || n > 127) {
			say("qlink turn: expects <bank 1-4> <knob 1-4> <steps -127..127>");
			return;
		}
		turn(bank, knob, sign * n);
		return;
	}
	int steps = 0; // forward presses; negative = backward
	if (same(arg, "next")) steps = 1;
	else if (same(arg, "prev")) steps = -1;
	else if (prefix(arg, "bank ") && arg[5] >= '1' && arg[5] <= '4' && !arg[6]) {
		steps = (arg[5] - '0' - st.bank + 4) % 4;
		if (steps == 3) steps = -1;
	} else {
		snprintf(m, sizeof m, "qlink: unknown '%s'", arg);
		say(m);
		return;
	}
	for (int i = 0; i < (steps < 0 ? -steps : steps); i++)
		if (!press(NOTE_QLINK, steps < 0)) {
			snprintf(m, sizeof m, "qlink %s: the bank LED didn't move (bank %d)", arg, st.bank);
			say(m);
			break;
		}
}

static void run(const char *c) {
	char m[160];
	if (prefix(c, "qlink ")) {
		qlink(c + 6);
		return;
	}
	if (prefix(c, "raw ")) {
		u8 b[64];
		int n = 0;
		for (const char *p = c + 4; *p && n < (int)sizeof b;) {
			if (*p == ' ') {
				p++;
				continue;
			}
			int hi = hexval(p[0]), lo = hexval(p[1]);
			if (hi < 0 || lo < 0) return;
			b[n++] = (u8)(hi << 4 | lo);
			p += 2;
		}
		snprintf(m, sizeof m, "inject %d bytes: %s", n, inject(b, n) ? "queued" : "refused (gate closed or full)");
		say(m);
	} else if (prefix(c, "hold ")) {
		int v = 0;
		for (const char *p = c + 5; *p >= '0' && *p <= '9'; p++) v = v * 10 + (*p - '0');
		if (v >= 50 && v <= 3000) hold_ms = v;
	} else if (prefix(c, "gap ")) {
		int v = 0;
		for (const char *p = c + 4; *p >= '0' && *p <= '9'; p++) v = v * 10 + (*p - '0');
		if (v <= 3000) gap_ms = v;
	} else if (prefix(c, "bgap ")) {
		int v = 0;
		for (const char *p = c + 5; *p >= '0' && *p <= '9'; p++) v = v * 10 + (*p - '0');
		if (v <= 3000) button_gap_ms = v;
	} else if (prefix(c, "trace ")) {
		trace_set(c[6] == '1');
	}
}

// Each command file has one writer and its own seq numbers.
static long last_seq[2] = {-1, -1};

// New commands from one read of both files. Mode commands collapse to the newest: tapping
// through several modes quickly should end on the last one, not replay them all.
#define MAXBATCH 32
static char batch[MAXBATCH][96];
static int nbatch;

static void read_cmd_file(int which, int skip) {
	static char buf[4096];
	if (read_file(which ? DEV_CMD_FILE : CMD_FILE, buf, sizeof buf) < 0) return;
	for (char *line = buf; *line;) {
		char *end = line;
		while (*end && *end != '\n') end++;
		char save = *end;
		*end = 0;
		long seq = 0;
		char *p = line;
		while (*p >= '0' && *p <= '9') seq = seq * 10 + (*p++ - '0');
		if (p > line && *p == ' ' && seq > last_seq[which]) {
			last_seq[which] = seq;
			if (!skip && nbatch < MAXBATCH) {
				int k = 0;
				for (const char *c = p + 1; *c && k < 95; c++) batch[nbatch][k++] = *c;
				batch[nbatch++][k] = 0;
			}
		}
		*end = save;
		line = *end ? end + 1 : end;
	}
}

static void read_cmds(int skip) {
	nbatch = 0;
	read_cmd_file(0, skip);
	read_cmd_file(1, skip);
	for (int i = 0; i < nbatch; i++) {
		if (prefix(batch[i], "qlink mode ")) {
			int later = 0;
			for (int j = i + 1; j < nbatch; j++) later |= prefix(batch[j], "qlink mode ");
			if (later) continue;
		}
		run(batch[i]);
	}
}

static void *control(void *arg) {
	(void)arg;
	mkdir(DIR, 0755);
	int in = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (in >= 0) inotify_add_watch(in, DIR, IN_CLOSE_WRITE | IN_MOVED_TO);
	read_cmds(1); // skip anything queued before this start
	long next_status = 0;
	int shown_bank = -1, saved_mode = st.mode;
	for (;;) {
		struct pollfd p = {in, POLLIN, 0};
		r_poll(&p, in >= 0 ? 1 : 0, 40);
		if (p.revents & POLLIN) {
			static char ev[4096];
			while (r_read(in, ev, sizeof ev) > 0)
				;
			read_cmds(0);
		}
		if (in < 0) read_cmds(0);
		if (knob_touched >= 0 && now_ms() >= knob_release_at) knob_release();
		if (st.mode != saved_mode) {
			saved_mode = st.mode;
			char b[8];
			int n = snprintf(b, sizeof b, "%d\n", saved_mode);
			int fd = r_open(MODE_FILE, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
			if (fd >= 0) r_write(fd, b, (usize)n), r_close(fd);
			next_status = 0;
		}
		if (now_ms() >= next_status || st.bank != shown_bank) {
			shown_bank = st.bank;
			write_status();
			next_status = now_ms() + 1000;
		}
	}
	return 0;
}

// ---------------------------------------------------------------- settings ---

static char addin_dir[256]; // this library's folder: /data/mpc-addins/sidekick

// "key=value" from sidekick.conf, or def. Comments (#) and blanks are skipped.
static int conf_int(const char *conf, const char *key, int def) {
	for (const char *l = conf; *l;) {
		while (*l == ' ' || *l == '\t') l++;
		if (prefix(l, key) && l[slen(key)] == '=') {
			const char *v = l + slen(key) + 1;
			if (*v >= '0' && *v <= '9') {
				int n = 0;
				while (*v >= '0' && *v <= '9') n = n * 10 + (*v++ - '0');
				return n;
			}
		}
		while (*l && *l != '\n') l++;
		if (*l) l++;
	}
	return def;
}

static void first_line(const char *path, char *out, int cap) {
	char b[64];
	out[0] = 0;
	if (read_file(path, b, sizeof b) <= 0) return;
	int i = 0;
	while (b[i] && b[i] != '\n' && i < cap - 1) out[i] = b[i], i++;
	out[i] = 0;
}

static int started;

static void start(void) {
	if (__atomic_exchange_n(&started, 1, __ATOMIC_ACQ_REL)) return;
	char b[64];
	first_line("/etc/version", st.fw, sizeof st.fw);
	first_line("/proc/device-tree/inmusic,product-code", st.device, sizeof st.device);
	int fw_ok = 0, dev_ok = 0;
	for (usize i = 0; i < sizeof TESTED / sizeof *TESTED; i++) fw_ok |= same(st.fw, TESTED[i]);
	for (usize i = 0; i < sizeof TESTED_DEVICES / sizeof *TESTED_DEVICES; i++) dev_ok |= same(st.device, TESTED_DEVICES[i]);
	st.tested = fw_ok && dev_ok;
	static char conf[2048];
	char path[300];
	snprintf(path, sizeof path, "%s/" CONF_NAME, addin_dir);
	if (read_file(path, conf, sizeof conf) < 0) conf[0] = 0;
	st.control = conf_int(conf, "control", 1);
	st.untested_firmware = conf_int(conf, "untested_firmware", 0);
	if (read_file(MODE_FILE, b, sizeof b) > 0 && b[0] >= '1' && b[0] <= '9') {
		int v = b[0] - '0';
		if (b[1] >= '0' && b[1] <= '9') v = v * 10 + b[1] - '0';
		if (v <= NMODES) st.mode = v;
	}
	wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
	st.inject_ok = st.control && (st.tested || st.untested_firmware) && wake_fd >= 0;
	trace_set(conf_int(conf, "trace", 0) == 1);
	char m[200];
	snprintf(m, sizeof m, "v%s firmware %s, device %s %s; control %s%s", VERSION, st.fw, st.device,
	         st.tested ? "(tested)" : "(untested)", st.inject_ok ? "on" : "off", trace_on ? "; tracing" : "");
	say(m);
	unsigned long th;
	if (pthread_create(&th, 0, control, 0) == 0) pthread_detach(th);
}

// ------------------------------------------------- installing the controller script ---

typedef struct {
	const char *fname;
	void *fbase;
	const char *sname;
	void *saddr;
} dl_info;
extern int dladdr(const void *, dl_info *);
extern ssize readlink(const char *, char *, usize);
extern int fork(void);
extern int execv(const char *, char *const[]);
extern int waitpid(int, int *, int);
#define WAIT_NOHANG 1 // WNOHANG
extern void _exit(int);

// MPC looks for controller scripts in "<user root>/MPC Documents/Devices"; the user root is the
// first of these the device has (mpc-controllers FINDINGS 1; /nvme on the Live III).
static const char *const USER_ROOTS[] = {"/nvme", "/storage", "/data/UserData", "/sdcard"};

static int same_file(const char *a, const char *b) {
	static char x[65536], y[65536];
	int n = read_file(a, x, sizeof x), m = read_file(b, y, sizeof y);
	if (n < 0 || n != m) return 0;
	for (int i = 0; i < n; i++)
		if (x[i] != y[i]) return 0;
	return 1;
}

static int copy_file(const char *from, const char *to) {
	static char buf[65536];
	int n = read_file(from, buf, sizeof buf);
	if (n < 0) return 0;
	char tmp[400];
	snprintf(tmp, sizeof tmp, "%s.new", to);
	int fd = r_open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0) return 0;
	int ok = r_write(fd, buf, (usize)n) == n;
	r_close(fd);
	return ok && rename(tmp, to) == 0;
}

// The addin folder holds the signed script; MPC only loads it from its Devices folder, which is
// on exFAT (no symlinks). So it is copied there, before MPC scans for scripts. After an
// uninstall the copy stays but does nothing: the bridge it loads is gone with the addin.
static void install_script(void) {
	const char *root = 0;
	char docs[200];
	for (usize i = 0; i < sizeof USER_ROOTS / sizeof *USER_ROOTS && !root; i++) {
		snprintf(docs, sizeof docs, "%s/MPC Documents", USER_ROOTS[i]);
		if (access(docs, 0) == 0) root = USER_ROOTS[i];
	}
	if (!root) {
		say("no MPC Documents folder found; the controller script isn't installed");
		return;
	}
	char dev[300], from[400], to[400];
	snprintf(dev, sizeof dev, "%s/Devices", docs);
	mkdir(dev, 0755);
	snprintf(dev, sizeof dev, "%s/Devices/" SCRIPT_NAME, docs);
	mkdir(dev, 0755);
	int changed = 0;
	const char *ext[] = {".lua", ".ini"}; // the .lua first: a new .ini signs the new .lua
	for (int i = 0; i < 2; i++) {
		snprintf(from, sizeof from, "%s/" SCRIPT_NAME "%s", addin_dir, ext[i]);
		snprintf(to, sizeof to, "%s/" SCRIPT_NAME "%s", dev, ext[i]);
		if (access(from, 0) != 0 || same_file(from, to)) continue;
		if (!copy_file(from, to)) {
			say("couldn't copy the controller script to the Devices folder");
			return;
		}
		changed = 1;
	}
	if (changed) {
		char m[360];
		snprintf(m, sizeof m, "controller script installed in %s", dev);
		say(m);
	}
}

// Is the relay's MIDI port ("MPC Sidekick") registered with the ALSA sequencer?
static int relay_port_up(void) {
	static char b[16384];
	int n = read_file("/proc/asound/seq/clients", b, sizeof b);
	for (int i = 0; i + 15 <= n; i++)
		if (prefix(b + i, "\"MPC Sidekick\"")) return 1;
	return 0;
}

// Start the relay as the MPC app starts. The controller script only loads once the relay's
// MIDI port ("MPC Sidekick") exists, so the script can't be the one to start it any more.
// relay.sh start never starts a second relay.
static void start_relay(void) {
	char sh[300];
	snprintf(sh, sizeof sh, "%s/relay.sh", addin_dir);
	if (access(sh, 0) != 0) return;
	int pid = fork();
	if (pid < 0) return;
	if (pid == 0) {
		char *const argv[] = {"sh", sh, "start", 0};
		execv("/bin/sh", argv);
		_exit(127);
	}
	// Wait for relay.sh to finish before looking for the port: after an upgrade it restarts the
	// relay still running the old binary, and the old relay's port must not pass for the new
	// one (the script would bind to it and unload when it goes). relay.sh returns at once when
	// the relay is already running, and in about a second when it starts one. Past 10 s, stop
	// waiting: the app shouldn't hang on it.
	for (long t0 = now_ms(); waitpid(pid, 0, WAIT_NOHANG) == 0 && now_ms() - t0 < 10000;) sleep_ms(50);
	// The MPC binds controller scripts to MIDI ports only while it starts up, so the relay's
	// port must exist before the app looks.
	for (long t0 = now_ms(); !relay_port_up() && now_ms() - t0 < 3000;) sleep_ms(50);
	if (!relay_port_up()) say("the relay's MIDI port didn't appear; Q-Links turn through the add-in");
}

__attribute__((constructor)) static void on_load(void) {
	resolve();
	char exe[256];
	ssize n = readlink("/proc/self/exe", exe, sizeof exe - 1);
	if (n <= 0) return;
	exe[n] = 0;
	if (n < 4 || !same(exe + n - 4, "/MPC")) return; // a helper MPC started (a shell), not the app
	dl_info info;
	if (!dladdr((void *)on_load, &info) || !info.fname) return;
	int i = 0, last = -1;
	for (; info.fname[i] && i < (int)sizeof addin_dir - 1; i++) {
		addin_dir[i] = info.fname[i];
		if (info.fname[i] == '/') last = i;
	}
	addin_dir[last > 0 ? last : 0] = 0;
	install_script();
	start_relay();
}
