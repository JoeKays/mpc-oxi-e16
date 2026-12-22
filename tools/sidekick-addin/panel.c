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
// When the gate is closed the add-in only observes. It also copies the controller
// script (unsigned: MPC OS 3.11 loads it with Unverified Controller Scripts on) from its folder into MPC's Devices folder when MPC starts (install_script). Everything it learns goes to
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
extern long pread(int, void *, unsigned long, long);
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
static const char *const TESTED[] = {"20261129170449"}; // MPC OS 3.11
static const char *const TESTED_DEVICES[] = {"ACVG"};

#ifndef VERSION
#define VERSION "dev" // the build passes the VERSION file's (mise run build:addin)
#endif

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
	int scripts_allowed;   // MPC's Unverified Controller Scripts enhancement: 1 on, 0 off, -1 unknown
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
// Step sequencer Previous / Next (Live III, top right above the Q-Link button): the edited bar.
#define NOTE_STEP_NEXT 0x6c
#define NOTE_STEP_PREV 0x6d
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

// The last Q-Link knob touched (real or injected): knob 0-3 in bank 1-4, and a count of touches,
// so the page sees a touch of the same knob again (Q-Link Learn assigns to it).
static volatile int last_knob = -1, last_knob_bank;
static volatile unsigned knob_touches;
static volatile unsigned ss_notices;

// Q-Link button state from what the app reads from the panel (real and injected).
static void watch_panel_in(const u8 *b, ssize n) {
	for (ssize i = 0; i + 2 < n; i++) {
		if ((b[i] & 0xf0) != 0x80 && (b[i] & 0xf0) != 0x90) continue;
		if ((b[i] & 0xf0) == 0x90 && b[i + 2] && b[i + 1] >= 0x54 && b[i + 1] <= 0x57) { // NOTE_KNOB_TOUCH
			last_knob = b[i + 1] - 0x54, last_knob_bank = st.bank;
			__atomic_add_fetch(&knob_touches, 1, __ATOMIC_RELEASE);
			__atomic_add_fetch(&ss_notices, 1, __ATOMIC_RELEASE); // the status goes out at once
			i += 2;
			continue;
		}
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
// readable, so the app reads it and gets the queued bytes from read() above. On MPC's main
// thread the direct Q-Link mode route's eventfd is in the set too (qm_main_fd), so a mode
// request is served here when that thread is the one waiting on the panel.
#define MAXPOLL 32
static int qm_main_fd(void);    // below (MPC OS 3.11): its eventfd on the main thread, else -1
static void qm_main_fired(void); // below: clear it and run the pending request
static int hooked_poll(struct pollfd *fds, nfds_t n, int idx, const struct timespec *ts, const void *ss, int ms) {
	st.polls_hooked++;
	int qfd = qm_main_fd();
	for (;;) {
		if (q_has()) {
			for (nfds_t i = 0; i < n; i++) fds[i].revents = 0;
			fds[idx].revents = POLLIN;
			return 1;
		}
		struct pollfd l[MAXPOLL + 2];
		for (nfds_t i = 0; i < n; i++) l[i] = fds[i];
		l[n].fd = wake_fd, l[n].events = POLLIN, l[n].revents = 0;
		nfds_t extra = 1;
		if (qfd >= 0) l[n + 1].fd = qfd, l[n + 1].events = POLLIN, l[n + 1].revents = 0, extra = 2;
		int r = ts || ss || ms == -2 ? r_ppoll(l, n + extra, ts, ss) : r_poll(l, n + extra, ms);
		for (nfds_t i = 0; i < n; i++) fds[i].revents = l[i].revents;
		if (r > 0 && extra == 2 && (l[n + 1].revents & POLLIN)) {
			qm_main_fired();
			r--;
			if (r == 0) continue; // only the mode request: wait on
		}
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

static int qm_main_poll(struct pollfd *fds, nfds_t n, int ms); // below (prototype)
int poll(struct pollfd *fds, nfds_t n, int ms) {
	resolve();
	int idx = n <= MAXPOLL ? panel_index(fds, n) : -1;
	if (idx >= 0) return hooked_poll(fds, n, idx, 0, 0, ms < 0 ? -1 : ms); // the panel first
	if (ms != 0) {
		int r = qm_main_poll(fds, n, ms);
		if (r != -2) return r;
	}
	return r_poll(fds, n, ms);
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
static int qm_ready(void); // below (MPC OS 3.11)
static int can_select_mode(void) { return qm_ready() || (can_select() && touch_ep >= 0); }

static int qm_exact(void); // below (MPC OS 3.11): 1 when the mode comes from MPC's own setter
static void ss_json(char *out, int n); // below (MPC OS 3.11)
static volatile long lm_prop; // below: MPC's Q-Link learn properties
static void (*lb_set)(long, int), (*mo_set)(long, int);
// MPC's LEARN: 1 on, 0 off, -1 unknown.
// Learn's whole state (LEARN, type, MOMENTARY) as one number, to see a change.
static int learn_sig(void);
static int qc_ready(void); // below (MPC OS 3.11): Q-Link clear is available
static int qc_mode(void);  // below: MPC's enum of the current Q-Link mode, -1 unknown
static int qmo[16];        // below: each Q-Link's momentary setting, -1 unknown
static const char *qa_json(void); // below: the picked Q-Link's assignments, as JSON
static unsigned qa_sig(void);
// All 16 momentary settings in one number (2 bits each), so a change goes out at once.
static unsigned qmo_sig(void) {
	unsigned s = 0;
	for (int q = 0; q < 16; q++) s = s << 2 | (unsigned)(qmo[q] & 3);
	return s;
}
static int learn_state(void) { return lm_prop && lb_set ? *(volatile u8 *)(lm_prop - 0x20 + 0x1b) != 0 : -1; }
// ss_notices: step sequencer notices, learn and knob touches seen; the status goes out at once
static void write_status(void) {
	char ss[96], knob[64] = "null";
	const char *ladd = "null", *lrange = "null", *lbeh = "null";
	if (lm_prop) {
		static const char *const BEH[] = {"\"none\"", "\"toggle\"", "\"trigger\""};
		int bh = mo_set ? *(volatile int *)(lm_prop + 0x40 + 0x1c) : -1;
		ladd = *(volatile int *)(lm_prop + 0x1c) == 0 ? "true" : "false";
		if (lb_set) lrange = *(volatile u8 *)(lm_prop + 0x20 + 0x1b) ? "true" : "false";
		if (bh >= 0 && bh <= 2) lbeh = BEH[bh];
	}
	ss_json(ss, sizeof ss);
	if (last_knob >= 0 && last_knob_bank)
		snprintf(knob, sizeof knob, "{\"bank\":%d,\"knob\":%d,\"n\":%u}", last_knob_bank, last_knob + 1, knob_touches);
	char mo[80] = "null";
	if (qc_ready() && qmo[0] >= 0) {
		int k = 0;
		for (int q = 0; q < 16; q++) k += snprintf(mo + k, sizeof mo - k, "%c%d", q ? ',' : '[', qmo[q]);
		snprintf(mo + k, sizeof mo - k, "]");
	}
	char b[2600], bankstr[8] = "null", modestr[8] = "null";
	if (st.bank) snprintf(bankstr, sizeof bankstr, "%d", st.bank);
	if (st.mode) snprintf(modestr, sizeof modestr, "%d", st.mode);
	int n = snprintf(b, sizeof b,
	                 "{\"version\":\"%s\",\"firmware\":\"%s\",\"device\":\"%s\",\"tested\":%s,\"control\":%s,"
	                 "\"panel_found\":%s,\"can_inject\":%s,\"trace\":%s,\"reads\":%ld,\"writes\":%ld,"
	                 "\"injected\":%ld,\"delivered\":%ld,\"pending\":%u,\"polls_hooked\":%ld,"
	                 "\"bank\":%s,\"can_select_bank\":%s,\"mode\":%s,\"mode_exact\":%s,\"can_select_mode\":%s,\"scripts_allowed\":%s,\"learn\":%s,\"learn_add\":%s,\"learn_range\":%s,\"learn_behaviour\":%s,\"learn_clear\":%s,\"qmode_enum\":%d,\"momentary\":%s,\"assign\":%s,\"knob\":%s%s,\"t\":%ld}\n",
	                 VERSION, st.fw, st.device, st.tested ? "true" : "false", st.control ? "true" : "false",
	                 panel_in >= 0 ? "true" : "false",
	                 st.inject_ok ? "true" : "false", trace_on ? "true" : "false", st.reads, st.writes,
	                 st.injected, st.delivered, (qt - qh) % (unsigned)sizeof q, st.polls_hooked, bankstr,
	                 can_select() ? "true" : "false", modestr, qm_exact() ? "true" : "false", can_select_mode() ? "true" : "false",
	                 st.scripts_allowed < 0 ? "null" : st.scripts_allowed ? "true" : "false",
	                 learn_state() < 0 ? "null" : learn_state() ? "true" : "false", ladd, lrange, lbeh,
	                 qc_ready() ? "true" : "false", qc_mode(), mo, qc_ready() && qa_json()[0] ? qa_json() : "null", knob, ss, now_ms());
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

// Q-Link mode notes. No current MPC has these buttons, but every model's firmware takes them:
// they're in the control-surface table Akai's SDK lists as shared by all models
// (controller-mode-midi maps, "Shared MPC assignments"; first found in QEngine's mpcsurface).
// They switch at once, with no overlay. Used when the direct route (below) isn't available. Project opens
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

static int qm_ready(void);    // below (MPC OS 3.11)
static void qm_request(int v); // below
static int qm_enum_of(int mode); // below
static void select_mode(int mode) {
	char m[96];
	if (mode >= 1 && mode <= NMODES && qm_ready()) { // MPC's own setMode: any mode, no overlay
		qm_request(qm_enum_of(mode));
		snprintf(m, sizeof m, "qlink mode %d: set directly (MPC mode %d)", mode, qm_enum_of(mode));
		say(m);
		return;
	}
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
static void lm_command(const char *arg); // below (MPC OS 3.11)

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
	if (prefix(arg, "learn ")) {
		lm_command(arg + 6);
		return;
	}
	if (prefix(arg, "mode ")) {
		int v = 0;
		for (const char *p = arg + 5; *p >= '0' && *p <= '9'; p++) v = v * 10 + (*p - '0');
		if (v >= 1 && v <= NMODES) select_mode(v);
		else say("qlink mode: expects 1-15");
		return;
	}
	if (same(arg, "page next") || same(arg, "page prev")) {
		u8 note = arg[5] == 'n' ? NOTE_STEP_NEXT : NOTE_STEP_PREV;
		u8 on[] = {0x90, note, 0x7f}, off[] = {0x80, note, 0x00};
		if (overlay() < 0) {
			say("qlink page: a popup is open on the MPC; not touching it");
			return;
		}
		if (inject(on, 3)) sleep_ms(30), inject(off, 3);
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

static void qm_command(const char *arg); // below (prototype)
static void run(const char *c) {
	char m[160];
	if (prefix(c, "qmode ")) {
		qm_command(c + 6);
		return;
	}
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
	unsigned shown_notices = 0;
	int shown_learn = -2;
	unsigned shown_momentary = 0, shown_assign = 0;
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
		if (now_ms() >= next_status || st.bank != shown_bank || ss_notices != shown_notices || learn_sig() != shown_learn ||
		    qmo_sig() != shown_momentary || qa_sig() != shown_assign) {
			shown_learn = learn_sig();
			shown_momentary = qmo_sig();
			shown_assign = qa_sig();
			shown_bank = st.bank;
			shown_notices = ss_notices;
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

// MPC loads the unsigned script only with Preferences > Enhancements > Unverified Controller
// Scripts on (and Enhancements on). MPC reads its settings at start and writes them on a clean
// exit, so the file shows what's in effect now.
static int has(const char *s, const char *needle) {
	for (; *s; s++) {
		int i = 0;
		while (needle[i] && s[i] == needle[i]) i++;
		if (!needle[i]) return 1;
	}
	return 0;
}
static void check_scripts_allowed(void) {
	static char b[256 * 1024];
	st.scripts_allowed = -1;
	if (read_file("/data/Settings/MPC/MPC.settings", b, sizeof b) <= 0) return;
	st.scripts_allowed = has(b, "\"Enhancements.Enabled\" val=\"1\"") &&
	                     has(b, "\"Enhancements.UnverifiedControllerScripts\" val=\"1\"");
	if (!st.scripts_allowed)
		say("Unverified Controller Scripts is off (Preferences > Enhancements): MPC won't load the script");
}

// The addin folder holds the script; MPC only loads it from its Devices folder, which is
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
	check_scripts_allowed();
	const char *ext[] = {".lua", ".ini"};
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

// ----------------------------------------------- Q-Link mode, direct (MPC OS 3.11 only) ---
// MPC keeps the Q-Link mode in one property of its QLinkModeController (controller + 0x68), an
// enum 0-14: Screen, Project 1, Project 2, Program (Track), PadScene, PadParameter, Track FX,
// MIDI, Volume (ClipGridLevel), Pan, Send 1-4, Step Sequencer. The overlay's tiles, the mode
// notes, MIDI Learn and project load all change it through the property's setter, on MPC's main
// thread ("MPC 3 Main", JUCE's message thread). Found in the 3.11 binary (Ghidra project in
// ~/src/mpc/ghidra; docs/findings/FINDINGS.md).
//
//   * Reading: the setter's first 16 bytes are replaced by a jump here (an inline hook). The
//     controller's own functions call it at project load, which shows the property; from then
//     on every change, whoever makes it, updates st.mode. The overwritten instructions run in a
//     trampoline (its adrp rewritten as a literal load) that jumps back into the setter.
//   * Setting: QLinkModeController::setMode(this, &mode), MPC's own (it also guards Step
//     Sequencer), called at the top of the main thread's event loop: while that thread waits in
//     poll(), qm_wake is in its set, so a request wakes it and the call runs between MPC's
//     tasks. Called from anywhere else (inside libinput's read, say) the Q-Links don't follow
//     and MPC can crash later (measured).
//
// Addresses are this build's: nothing is patched unless /etc/version is QM_BUILD and every
// function starts with the instructions checked here. Then the overlay route below takes over.
#define QM_BUILD "20261129170449"
#define QM_PROP_SET 0x1e25880ul    // Property<QLinkMode>::set(prop, int)  (Ghidra 0x1f25880)
#define QM_SET_MODE 0x1e63960ul    // QLinkModeController::setMode(this, const int *)  (Ghidra 0x1f63960)
#define QM_CTRL_CODE 0x1e639e0ul   // the controller's own small functions that call the setter...
#define QM_CTRL_CODE_END 0x1e63cd8ul // ...including the project-load listener (0x1e63ca0)
#define QM_PROP_OFF 0x68
#define QM_ADRP_PAGE 0x80a3000ul // what the setter's adrp (its 3rd instruction) computes
static const unsigned QM_PROP_SET_INS[4] = {0xd503233f, 0xd101c3ff, 0xd00313e2, 0xf9442c42};
static const unsigned QM_SET_MODE_INS[4] = {0xd503233f, 0xa9be7bfd, 0x910003fd, 0xa90153f3};
// Sidekick's mode numbers (1-15, the overlay's tiles in order: web/src/lib/modes.ts) <-> MPC's enum.
static const signed char QM_ENUM_OF[NMODES + 1] = {-1, 8, 10, 12, 1, 3, 4, 7, 14, 9, 11, 13, 2, 6, 5, 0};
static const signed char QM_MODE_OF[15] = {15, 4, 12, 5, 6, 14, 13, 7, 1, 9, 2, 10, 3, 11, 8};
static int qm_enum_of(int mode) { return QM_ENUM_OF[mode]; }
extern unsigned long getauxval(unsigned long);
extern void *mmap(void *, usize, int, int, int, long);
extern int mprotect(void *, usize, int);
extern long syscall(long, ...);
extern int getpid(void);
static unsigned long qm_base;
static void (*qm_prop_set_orig)(long, int);
static void (*qm_set_mode)(long, const int *);
static volatile long qm_prop; // the controller's mode property, once project load shows it
static int qm_wake = -1;      // eventfd in the main thread's poll set
static volatile int qm_pending; // MPC enum + 1, 0 = none

// Make freshly written code visible to the instruction fetch (no compiler-rt here).
static void qm_flush(void *start, void *end) {
	for (unsigned long a = (unsigned long)start & ~63ul; a < (unsigned long)end; a += 64)
		__asm__ volatile("dc cvau, %0" ::"r"(a) : "memory");
	__asm__ volatile("dsb ish" ::: "memory");
	for (unsigned long a = (unsigned long)start & ~63ul; a < (unsigned long)end; a += 64)
		__asm__ volatile("ic ivau, %0" ::"r"(a) : "memory");
	__asm__ volatile("dsb ish\n\tisb" ::: "memory");
}

static void qm_prop_set_hook(long prop, int value) {
	if (!qm_prop) {
		unsigned long lr = (unsigned long)__builtin_return_address(0);
		if (lr >= qm_base + QM_CTRL_CODE && lr < qm_base + QM_CTRL_CODE_END) {
			qm_prop = prop;
			say("qmode: found the Q-Link mode; switching modes directly");
		}
	}
	if (prop == qm_prop && value >= 0 && value < 15) {
		int m = QM_MODE_OF[value];
		if (__atomic_exchange_n(&st.mode, m, __ATOMIC_ACQ_REL) != m) {
			char msg[64];
			snprintf(msg, sizeof msg, "qlink mode is now %d (MPC mode %d)", m, value);
			say(msg);
		}
	}
	qm_prop_set_orig(prop, value);
}

// Replace the first 4 instructions of fn with a jump to hook; returns a trampoline that runs
// them (an adrp at index adrp_at is turned into a literal load of its value) and jumps back.
static void *qm_patch(unsigned long fn, int adrp_at, unsigned long adrp_value, void *hook) {
	unsigned *code = (unsigned *)fn;
	unsigned *t = mmap(0, 4096, 3, 0x22, -1, 0); // RW, private anonymous
	if (t == (void *)-1l) return 0;
	for (int i = 0; i < 4; i++) t[i] = code[i];
	if (adrp_at >= 0) t[adrp_at] = 0x58000000u | ((unsigned)(8 - adrp_at) << 5) | (code[adrp_at] & 31); // ldr xN, t[8]
	t[4] = 0x58000000u | (6u << 5) | 16; // ldr x16, t[10]
	t[5] = 0xd61f0200u;                  // br x16
	t[6] = t[7] = 0xd503201fu;           // nop
	*(unsigned long *)(t + 8) = adrp_value;
	*(unsigned long *)(t + 10) = fn + 16;
	if (mprotect(t, 4096, 5) != 0) return 0; // RX
	qm_flush(t, t + 12);
	unsigned long page = fn & ~4095ul;
	if (mprotect((void *)page, 8192, 7) != 0) return 0;
	code[0] = 0x58000050u; // ldr x16, #8
	code[1] = 0xd61f0200u; // br x16
	*(unsigned long *)(code + 2) = (unsigned long)hook;
	mprotect((void *)page, 8192, 5);
	qm_flush(code, code + 4);
	return t;
}

static int qm_matches(unsigned long fn, const unsigned *expect) {
	for (int i = 0; i < 4; i++)
		if (((unsigned *)fn)[i] != expect[i]) return 0;
	return 1;
}

// Runs in the constructor, before MPC starts any thread.
static void qm_install(void) {
	char fw[32];
	first_line("/etc/version", fw, sizeof fw);
	if (!same(fw, QM_BUILD)) return; // another build: the overlay route
	unsigned long base = getauxval(3 /* AT_PHDR */) - 64;
	if (*(unsigned *)base != 0x464c457fu) {
		say("qmode: program header not where expected; not hooking");
		return;
	}
	if (!qm_matches(base + QM_PROP_SET, QM_PROP_SET_INS) || !qm_matches(base + QM_SET_MODE, QM_SET_MODE_INS)) {
		say("qmode: MPC's Q-Link mode code isn't as expected; not hooking");
		return;
	}
	qm_wake = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
	if (qm_wake < 0) return;
	qm_base = base;
	qm_set_mode = (void (*)(long, const int *))(base + QM_SET_MODE);
	void *t = qm_patch(base + QM_PROP_SET, 2, base + QM_ADRP_PAGE, (void *)qm_prop_set_hook);
	if (!t) {
		say("qmode: couldn't patch MPC's Q-Link mode setter; not hooking");
		qm_set_mode = 0;
		return;
	}
	qm_prop_set_orig = (void (*)(long, int))t;
	say("qmode: hooked MPC's Q-Link mode setter");
}

// Step sequencer: the bar being edited. MPC's "Editing bar 2, page 1" notice (Ghidra 0x2213890)
// is handed the step sequencer, and reads it there: the bar at +0x160, the 16-step page at
// +0x10b70, steps per bar at +0x138 (more than 16: pages). Hooked, the first notice shows us
// the object; from then on its fields are read for the page.
#define SS_NOTICE 0x2113890ul
static const unsigned SS_NOTICE_INS[4] = {0xd503233f, 0xd10143ff, 0xaa0103e3, 0x9002fc82};
static volatile long ss_obj;
static void (*ss_notice_orig)(long, long);
static void ss_notice_hook(long self, long obj) {
	ss_obj = obj;
	ss_notice_orig(self, obj);
	__atomic_add_fetch(&ss_notices, 1, __ATOMIC_RELEASE);
}
static void ss_install(void) {
	if (!qm_base || !qm_matches(qm_base + SS_NOTICE, SS_NOTICE_INS)) return;
	void *t = qm_patch(qm_base + SS_NOTICE, 3, qm_base + QM_ADRP_PAGE, (void *)ss_notice_hook);
	if (t) ss_notice_orig = (void (*)(long, long))t;
}
// ,"step_seq":{...} for panel.json, or "" before the first notice.
static void ss_json(char *out, int n) {
	out[0] = 0;
	long o = ss_obj;
	if (!o) return;
	long bar = *(long *)(o + 0x160), page = *(long *)(o + 0x10b70), steps = *(long *)(o + 0x138);
	if (bar < 0 || bar > 9999 || page < 0 || steps < 1 || steps > 4096) return;
	long pages = (steps + 15) / 16;
	snprintf(out, n, ",\"step_seq\":{\"bar\":%ld,\"page\":%ld,\"pages\":%ld}", bar + 1, page + 1, pages);
}

// Q-Link Learn. ControlAssignmentProperties holds, among others:
//   +0x38  a bool property: MPC's LEARN button (value at +0x1b of it; measured: a tap of LEARN
//          flips the byte at +0x53 and nothing else);
//   +0x58  CurrentLearnMode: LEARN's Add box, 0 checked, 1 not (value at +0x1c);
//   +0x78  LearnRange: the Range box, a bool property (value at +0x1b);
//   +0x98  LearnBehaviour: the Toggle / Trigger boxes, 0 neither, 1 Toggle, 2 Trigger (value
//          at +0x1c; its setter Ghidra 0x1f28480).
// Measured by ticking each box on the MPC; set from here, the MPC's menu shows it.
// The int property setter (Ghidra 0x1f28320) is hooked: the settings loader (Ghidra 0x1f27c40)
// calls it for CurrentLearnMode at start, which shows us the object. LEARN is set with a bool
// property setter (Ghidra 0x15e2700; every copy notifies listeners the same, virtually), on the
// main thread like the mode.
#define LM_SET 0x1e28320ul
#define LB_SET 0x14e2700ul
#define MO_SET 0x1e28480ul
#define MO_PROP_OFF 0x40 // LearnBehaviour's property, from CurrentLearnMode's
#define LR_PROP_OFF 0x20 // LearnRange's
static const unsigned MO_SET_INS[4] = {0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd};
static void (*mo_set)(long, int);
static volatile int lt_pending, mo_pending, lr_pending; // value + 1, 0 = none
#define LB_PROP_OFF (-0x20) // LEARN's property, from CurrentLearnMode's
static const unsigned LB_SET_INS[4] = {0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd};
#define LM_LOAD 0x1e27c40ul
#define LM_LOAD_END 0x1e27d40ul
static const unsigned LM_SET_INS[4] = {0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd};
static volatile long lm_prop;
static volatile int lm_pending; // value + 1, 0 = none
static void (*lm_set_orig)(long, int);
static void lm_set_hook(long prop, int value) {
	if (!lm_prop) {
		unsigned long lr = (unsigned long)__builtin_return_address(0);
		if (lr >= qm_base + LM_LOAD && lr < qm_base + LM_LOAD_END) lm_prop = prop, say("learn: found the learn mode property");
	}
	int changed = prop == lm_prop && lm_prop && *(int *)(prop + 0x1c) != value;
	lm_set_orig(prop, value);
	if (changed) {
		char m[48];
		snprintf(m, sizeof m, "learn type %d", value);
		say(m);
	}
}
static void lm_install(void) {
	if (!qm_base || !qm_matches(qm_base + LM_SET, LM_SET_INS)) return;
	void *t = qm_patch(qm_base + LM_SET, -1, 0, (void *)lm_set_hook);
	if (t) lm_set_orig = (void (*)(long, int))t;
	if (t && qm_matches(qm_base + LB_SET, LB_SET_INS)) lb_set = (void (*)(long, int))(qm_base + LB_SET);
	if (t && qm_matches(qm_base + MO_SET, MO_SET_INS)) mo_set = (void (*)(long, int))(qm_base + MO_SET);
}

// Clear a Q-Link: remove every assignment from it, as MPC does before a learn with Add off.
// QLinkModeController's Q-Link-touched handler (Ghidra 0x1f672a8, its vtable slot 7) does, with
// LEARN on, Add off and a learnable mode (MPC enum 1-6: Project 1 and 2, Track, Pad Scene,
// Pad Param, Track FX):
//   group = assignableGroupFor(this, this->mode)   Ghidra 0x1f628c0 (mode at this + 0xb8)
//   removeAllAssignments(group, qlink, true)        Ghidra 0x1f726ec
// then MPC's notice "Removed assignments from ...". The same calls here, on the main thread.
#define QC_GROUP 0x1e628c0ul
#define QC_CLEAR 0x1e726ecul
#define QC_MODE_OFF 0xb8
static const unsigned QC_GROUP_INS[4] = {0xd503245f, 0x51000821, 0x71002c3f, 0x54000069};
static const unsigned QC_CLEAR_INS[4] = {0xd503233f, 0xd10143ff, 0xb0031183, 0xf9442c63};
static long (*qc_group)(long, int);
static void (*qc_clear)(long, long, int);
static volatile int qc_pending; // Q-Link (0-15) + 1, 0 = none
static void qc_install(void) {
	if (!qm_base) return;
	if (qm_matches(qm_base + QC_GROUP, QC_GROUP_INS) && qm_matches(qm_base + QC_CLEAR, QC_CLEAR_INS))
		qc_group = (long (*)(long, int))(qm_base + QC_GROUP), qc_clear = (void (*)(long, long, int))(qm_base + QC_CLEAR);
}
// The MPC enum of the current Q-Link mode, from the controller, or -1.
static int qc_mode(void) { return qm_prop ? *(volatile int *)(qm_prop - QM_PROP_OFF + QC_MODE_OFF) : -1; }
static int qc_ready(void) { return qc_clear && qm_prop && qm_wake >= 0 && st.control; }
static void qc_run(int q) {
	int mode = qc_mode();
	if (mode < 1 || mode > 6) return say("learn clear: not a mode with assignable Q-Links");
	long g = qc_group(qm_prop - QM_PROP_OFF, mode);
	if (!g) return say("learn clear: no Q-Link group");
	qc_clear(g, q, 1);
	char m[48];
	snprintf(m, sizeof m, "learn clear: Q-Link %d (mode %d)", q + 1, mode);
	say(m);
}

// Momentary, per Q-Link: what a Q-Link does when it's let go: 0 off, 1 back to where it was
// (go to previous), 2 back to its minimum (go to minimum). MPC's Momentary button runs SetAssignableControlMomentaryCommand, which calls
// the Q-Link group's setMomentary(qlink, value) (virtual, +0x168 on the group interface at
// group + 0x138; Ghidra 0x20571c0): getControl(qlink) (virtual, +0xe8; returns a shared_ptr), then
// the int property at control + 0x1a8 (value at +0x1c), which notifies MPC's screen.
#define QG_IFACE_OFF 0x138
#define QG_VTABLE 0x7cbb440ul // UndoableAssignableControlGroup: changes go through MPC's commands (undoable)
#define QG_GET 0xe8
#define QG_SET_MOMENTARY 0x168
#define QC_MOMENTARY_OFF (0x1a8 + 0x1c)
static int qmo[16] = {-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1}; // read on the main thread
static volatile int qmo_pending; // (Q-Link 0-15) * 16 + value + 1, 0 = none
// The current mode's Q-Link group interface, if it is the class these offsets are for.
static long qc_iface(void) {
	int mode = qc_mode();
	if (!qc_group || mode < 1 || mode > 6) return 0;
	long g = qc_group(qm_prop - QM_PROP_OFF, mode);
	if (!g) return 0;
	long i = g + QG_IFACE_OFF;
	if (*(unsigned long *)i == qm_base + QG_VTABLE) return i;
	static int told;
	if (!told++) {
		char m[96];
		snprintf(m, sizeof m, "momentary: group vtable %#lx, +0x138 %#lx, expected %#lx", *(unsigned long *)g - qm_base,
		         *(unsigned long *)i - qm_base, QG_VTABLE);
		say(m);
	}
	return 0;
}
// A virtual call that returns a C++ object through x8 (here a shared_ptr: object, control block).
static void call_sret(void *fn, long out[2], long a0, long a1) {
	register long x0 __asm__("x0") = a0;
	register long x1 __asm__("x1") = a1;
	register long *x8 __asm__("x8") = out;
	register void *x16 __asm__("x16") = fn;
	__asm__ volatile("blr x16"
	                 : "+r"(x0), "+r"(x1), "+r"(x8), "+r"(x16)
	                 :
	                 : "x2", "x3", "x4", "x5", "x6", "x7", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x17", "x30",
	                   "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v16", "v17", "v18", "v19", "v20", "v21", "v22",
	                   "v23", "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31", "memory", "cc");
}
// Q-Link q's control object, or 0. The reference it came with is given back at once: the group
// keeps the control alive (and if ours were the last reference, it is kept rather than freed).
static long qc_control(long iface, int q) {
	long out[2] = {0, 0};
	call_sret(*(void **)(*(long *)iface + QG_GET), out, iface, q);
	if (out[1]) {
		volatile int *use = (volatile int *)(out[1] + 8);
		int u = __atomic_load_n(use, __ATOMIC_RELAXED);
		while (u > 1 && !__atomic_compare_exchange_n(use, &u, u - 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
		}
	}
	return out[0];
}
// The assignments of one Q-Link (the one the page has picked), read on the main thread with the
// momentary settings. A control's targets: shared_ptrs at control + 0x3b8 .. + 0x3c0, each to a
// ProjectControlAssignment whose data is at its + 0x60 (docs/findings/qlink-assignments.md).
static int peek(unsigned long a, void *b, int n);       // below: memory read that fails safely
static int peek_text(unsigned long a, char *out, int n); // below
#define QA_VECTOR 0x3b8
#define QA_PCA_VTABLE 0x7d9a538ul   // ProjectControlAssignment (as objects point to it)
#define QA_TRACK_VTABLE 0x7e11fe8ul // Track
#define QA_TRACK_NAME 0x870
#define QA_MAX 8
static volatile int qa_sel = -1;    // the Q-Link to report (0-15), from the page
// Parameter names: MPC's parameter registry, an unordered_map<int id, descriptor *> MPC fills at start
// (Ghidra 0x2c494e0; its holder's pointer in a global, the map 0x10 into the holder). A node:
// next, key (the id), descriptor; a descriptor: id, then a pointer to its name.
#define QN_GLOBAL 0x81a2ff0ul
static unsigned long qa_desc(int id); // below: a parameter's descriptor, 0 if none
static int qa_name(int id, char *out, int n) {
	unsigned long desc = qa_desc(id), name = 0;
	out[0] = 0;
	return desc && peek(desc + 8, &name, 8) && peek_text(name, out, n);
}
static unsigned long qa_desc(int id) {
	unsigned long holder = 0, buckets = 0, count = 0, prev = 0, node = 0;
	if (id < 0 || !peek(qm_base + QN_GLOBAL, &holder, 8) || !holder) return 0;
	if (!peek(holder + 0x10, &buckets, 8) || !peek(holder + 0x18, &count, 8) || !buckets || !count || count > 1000000) return 0;
	unsigned long bucket = (unsigned long)id % count;
	if (!peek(buckets + 8 * bucket, &prev, 8) || !prev || !peek(prev, &node, 8)) return 0;
	for (int hops = 0; node && hops < 64; hops++) {
		int key = 0;
		unsigned long desc = 0, next = 0;
		if (!peek(node + 8, &key, 4)) return 0;
		if (key == id) return peek(node + 0x10, &desc, 8) ? desc : 0;
		if ((unsigned long)key % count != bucket || !peek(node, &next, 8)) return 0;
		node = next;
	}
	return 0;
}
static char qa_buf[2][1400];        // double-buffered: written here, read by the status writer
static volatile int qa_cur;         // which one is complete
static unsigned qa_hash[2];
static const char *qa_json(void) { return qa_buf[__atomic_load_n(&qa_cur, __ATOMIC_ACQUIRE)]; }
static unsigned qa_sig(void) { return qa_hash[__atomic_load_n(&qa_cur, __ATOMIC_ACQUIRE)]; }
static void qa_read(long iface) {
	int q = qa_sel, nb = !qa_cur;
	char *o = qa_buf[nb];
	int k;
	long c = iface && q >= 0 && q < 16 ? qc_control(iface, q) : 0;
	if (!c) {
		k = snprintf(o, sizeof qa_buf[0], "null");
	} else {
		long b = *(long *)(c + QA_VECTOR), e = *(long *)(c + QA_VECTOR + 8);
		int n = e > b && (e - b) % 16 == 0 ? (int)((e - b) / 16) : 0;
		k = snprintf(o, sizeof qa_buf[0], "{\"q\":%d,\"targets\":[", q);
		for (int t = 0; t < n && t < QA_MAX; t++) {
			unsigned long w = *(unsigned long *)(b + 16 * t), d = 0, tr = 0;
			if (!w || *(unsigned long *)w != qm_base + QA_PCA_VTABLE) continue;
			d = *(unsigned long *)(w + 0x10); // the data: often right after the wrapper (+0x60), not always
			unsigned char db[0x148];
			if (!d || !peek(d, db, sizeof db)) continue;
#define QA_I(o) (*(int *)(db + (o)))
#define QA_F(o) (*(float *)(db + (o)))
			char name[48] = "";
			tr = *(unsigned long *)(db + 0x10);
			unsigned long trv = 0;
			if (tr && peek(tr, &trv, 8) && trv == qm_base + QA_TRACK_VTABLE) {
				unsigned long np = 0;
				if (peek(tr + QA_TRACK_NAME, &np, 8) && !peek_text(np, name, sizeof name)) name[0] = 0;
			}
			char pname[48];
			if (!qa_name(QA_I(0x08), pname, sizeof pname)) pname[0] = 0;
			for (char *x = name; *x; x++)
				if (*x == '"' || *x == '\\') *x = '\'';
			for (char *x = pname; *x; x++)
				if (*x == '"' || *x == '\\') *x = '\'';
			k += snprintf(o + k, sizeof qa_buf[0] - k,
			              "%s{\"track\":\"%s\",\"name\":\"%s\",\"param\":%d,\"type\":%d,\"in\":[%.4g,%.4g],\"range\":[%.4g,%.4g],\"curve\":%.3g,\"flip\":%d,"
			              "\"toggle\":%d}",
			              t ? "," : "", name, pname, QA_I(0x08), QA_I(0x18), QA_F(0x20), QA_F(0x24), QA_F(0xb0), QA_F(0xb4), QA_F(0xbc),
			              db[0x138], db[0x140]); // Flip and Toggle are bytes: the rest of each word is never cleared
#undef QA_I
#undef QA_F
			if (k >= (int)sizeof qa_buf[0] - 200) break;
		}
		k += snprintf(o + k, sizeof qa_buf[0] - k, "]}");
	}
	unsigned h = 2166136261u;
	for (int j = 0; j < k; j++) h = (h ^ (unsigned char)o[j]) * 16777619u;
	qa_hash[nb] = h;
	__atomic_store_n(&qa_cur, nb, __ATOMIC_RELEASE);
}

// Toggle (Behaviour) of one assignment: the group interface's setBehaviour(q, target, value) at
// +0x1f0 (Ghidra 0x2060120), which runs MPC's SetAssignableControlBehaviourCommand (undoable).
#define QG_SET_BEHAVIOUR 0x1f0
static long qmo_read_at;
static volatile int qt_pending; // q * 100 + target * 10 + value + 1, 0 = none
// Ranges of one assignment, as Q-Link Edit's panel sets them: the group interface's setters take
// (q, target, const Range *), a 0x90-byte argument that is exactly what the assignment's data holds:
// Control Input from data + 0x20 (setter +0x1d8, Ghidra 0x20623e4), Parameter Range from data + 0xb0
// (+0x1e8, Ghidra 0x20629e4). In it: min +0x00, max +0x04, skew +0x0c (the Control Input scale; mirrored
// at +0x8c), and for the Parameter Range, Flip at +0x88. MPC's own bytes are copied (they hold
// callbacks, which the setter clones) and only those fields change.
#define QG_SET_INPUT_RANGE 0x1d8
#define QG_SET_PARAM_RANGE 0x1e8
#define QA_INPUT_OFF 0x20
#define QA_PARAM_OFF 0xb0
static struct {
	int q, t, param, lo, hi, flip, curve; // lo, hi: 0-1000; flip -1 keep; curve -1 keep, 0 linear, 1 log, 2 exp
} qg_req;
static volatile int qg_pending;
static void qg_run(void) {
	int q = qg_req.q, t = qg_req.t, param = qg_req.param;
	long i = qc_iface();
	long c = i ? qc_control(i, q) : 0;
	if (!c) return say("learn range: not a mode with assignable Q-Links");
	long b = *(long *)(c + 0x3b8), e = *(long *)(c + 0x3c0);
	if (t < 0 || t >= (e - b) / 16) return say("learn range: no such assignment");
	unsigned long w = *(unsigned long *)(b + 16 * t), d = 0;
	if (!w || *(unsigned long *)w != qm_base + QA_PCA_VTABLE || !peek(w + 0x10, &d, 8) || !d) return say("learn range: not an assignment");
	unsigned char arg[0x90] __attribute__((aligned(16)));
	if (!peek(d + (param ? QA_PARAM_OFF : QA_INPUT_OFF), arg, sizeof arg)) return say("learn range: unreadable");
	if (qg_req.lo >= 0) *(float *)(arg + 0x00) = qg_req.lo / 1000.0f;
	if (qg_req.hi >= 0) *(float *)(arg + 0x04) = qg_req.hi / 1000.0f;
	if (param && qg_req.flip >= 0) arg[0x88] = (unsigned char)qg_req.flip;
	if (param && qg_req.curve >= 0) {
		static const float SKEW[3] = {1.0f, 1.8f, 0.5f};
		*(float *)(arg + 0x0c) = *(float *)(arg + 0x8c) = SKEW[qg_req.curve];
	}
	((void (*)(long, long, long, void *))(*(void **)(*(long *)i + (param ? QG_SET_PARAM_RANGE : QG_SET_INPUT_RANGE))))(i, q, t, arg);
	qmo_read_at = 0;
	char m[96];
	snprintf(m, sizeof m, "learn range: Q-Link %d target %d %s %d-%d flip %d curve %d", q + 1, t + 1, param ? "param" : "input", qg_req.lo,
	         qg_req.hi, qg_req.flip, qg_req.curve);
	say(m);
}

// Remove one assignment, as the trash can in Q-Link Edit does: the group interface's
// removeTarget(control, index) at +0x1b0 (Ghidra 0x205eccc): MPC's RemoveAssignableControlTargetCommand.
#define QG_REMOVE_TARGET 0x1b0
static volatile int qr_pending; // q * 10 + target + 1, 0 = none
static void qr_run(int q, int t) {
	long i = qc_iface();
	long c = i ? qc_control(i, q) : 0;
	if (!c) return say("learn remove: not a mode with assignable Q-Links");
	long b = *(long *)(c + 0x3b8), e = *(long *)(c + 0x3c0);
	if (t < 0 || t >= (e - b) / 16) return say("learn remove: no such assignment");
	((void (*)(long, long, long))(*(void **)(*(long *)i + QG_REMOVE_TARGET)))(i, c, t);
	qmo_read_at = 0;
	char m[64];
	snprintf(m, sizeof m, "learn remove: Q-Link %d target %d", q + 1, t + 1);
	say(m);
}
static void qt_run(int q, int t, int v) {
	long i = qc_iface();
	if (!i) return say("learn toggle: not a mode with assignable Q-Links");
	((void (*)(long, long, long, int))(*(void **)(*(long *)i + QG_SET_BEHAVIOUR)))(i, q, t, v);
	qmo_read_at = 0;
	char m[64];
	snprintf(m, sizeof m, "learn toggle: Q-Link %d target %d = %d", q + 1, t + 1, v);
	say(m);
}

static void qmo_read(void) { // main thread, at most 10 times a second
	if (now_ms() - qmo_read_at < 100) return;
	qmo_read_at = now_ms();
	long i = qc_iface();
	for (int q = 0; q < 16; q++) {
		long c = i ? qc_control(i, q) : 0;
		qmo[q] = c ? *(volatile int *)(c + QC_MOMENTARY_OFF) : -1;
	}
	qa_read(i);
}
// Development: log Q-Link q's control object (0x300 bytes), to find its fields.
static void qc_dump(int q) {
	long i = qc_iface();
	long c = i ? (q == 99 ? i : q >= 100 ? *(long *)(i + 0xa0 + (q - 100) * 8) : qc_control(i, q)) : 0; // 99: the group; 100+n: the pointer at group + 0xa0 + 8n
	if (!c) return say("learn dump: no control");
	char m[200];
	if (q < 16) { // its targets: shared_ptrs at control + 0x3b8 .. + 0x3c0
		long b0 = *(long *)(c + 0x3b8), e0 = *(long *)(c + 0x3c0);
		snprintf(m, sizeof m, "dump targets: %ld", (e0 - b0) / 16);
		say(m);
		if (e0 > b0) {
			long t = *(long *)(*(long *)b0 + 0x10); // the target's data (Ghidra 0x201d9e4)
			snprintf(m, sizeof m, "dump target 0: wrapper %lx, data %lx", *(long *)b0, t);
			say(m);
			for (int o = 0; o < 0x300; o += 32) {
				int k = snprintf(m, sizeof m, "dump t0 %03x:", o);
				for (int j = 0; j < 32; j += 8) k += snprintf(m + k, sizeof m - k, " %016lx", *(unsigned long *)(t + o + j));
				say(m);
			}
		}
		return;
	}
	for (int o = 0; o < (q == 99 ? 0x400 : 0x300); o += 32) {
		int k = snprintf(m, sizeof m, "dump %03x:", o);
		for (int j = 0; j < 32; j += 8) k += snprintf(m + k, sizeof m - k, " %016lx", *(unsigned long *)(c + o + j));
		say(m);
	}
}
static volatile int qd_pending;
// Development: read memory through /proc/self/mem, so a bad address fails instead of crashing MPC.
static int peek_fd = -1;
static int peek(unsigned long a, void *b, int n) {
	if (peek_fd < 0) peek_fd = r_open("/proc/self/mem", 0 /* O_RDONLY */ | O_CLOEXEC, 0);
	return peek_fd >= 0 && pread(peek_fd, b, (unsigned long)n, (long)a) == n;
}
// The text a value points to, if it starts with 3 or more printable characters.
static int peek_text(unsigned long a, char *out, int n) {
	char t[48];
	if (a < 0x10000 || !peek(a, t, sizeof t)) return 0;
	int k = 0;
	while (k < (int)sizeof t - 1 && k < n - 1 && t[k] >= 32 && t[k] < 127) out[k] = t[k], k++;
	out[k] = 0;
	return k >= 3 && (k == (int)sizeof t - 1 || t[k] == 0);
}
static volatile unsigned long qp_pending; // an address to dump (development)
static void qp_dump(unsigned long a) {
	char m[200], txt[48];
	unsigned long v[4];
	for (int o = 0; o < 0x180; o += 32) {
		if (!peek(a + o, v, sizeof v)) {
			snprintf(m, sizeof m, "peek %lx+%03x: unreadable", a, o);
			say(m);
			return;
		}
		snprintf(m, sizeof m, "peek %03x: %016lx %016lx %016lx %016lx", o, v[0], v[1], v[2], v[3]);
		say(m);
		for (int j = 0; j < 4; j++)
			if (peek_text(v[j], txt, sizeof txt)) {
				snprintf(m, sizeof m, "peek %03x -> \"%s\"", o + j * 8, txt);
				say(m);
			}
	}
}
static void qmo_run(int q, int v) {
	long i = qc_iface();
	if (!i) return say("learn momentary: not a mode with assignable Q-Links");
	((void (*)(long, long, int))(*(void **)(*(long *)i + QG_SET_MOMENTARY)))(i, q, v);
	qmo_read_at = 0;
	char m[48];
	snprintf(m, sizeof m, "learn momentary: Q-Link %d = %d", q + 1, v);
	say(m);
}

static int qm_ready(void) { return qm_prop && qm_set_mode && qm_wake >= 0 && st.control; }
static int qm_exact(void) { return qm_prop != 0; }

// On the main thread, at the top of its loop (qm_main_poll).
static void qm_run_pending(void) {
	int l = __atomic_exchange_n(&lm_pending, 0, __ATOMIC_ACQ_REL);
	if (l && lm_prop && lb_set) lb_set(lm_prop + LB_PROP_OFF, l - 1);
	int t = __atomic_exchange_n(&lt_pending, 0, __ATOMIC_ACQ_REL);
	if (t && lm_prop && lm_set_orig) lm_set_hook(lm_prop, t - 1);
	int b = __atomic_exchange_n(&mo_pending, 0, __ATOMIC_ACQ_REL);
	if (b && lm_prop && mo_set) mo_set(lm_prop + MO_PROP_OFF, b - 1);
	int r = __atomic_exchange_n(&lr_pending, 0, __ATOMIC_ACQ_REL);
	if (r && lm_prop && lb_set) lb_set(lm_prop + LR_PROP_OFF, r - 1);
	int c = __atomic_exchange_n(&qc_pending, 0, __ATOMIC_ACQ_REL);
	if (c && qc_ready()) qc_run(c - 1);
	int mo = __atomic_exchange_n(&qmo_pending, 0, __ATOMIC_ACQ_REL);
	if (mo && qc_ready()) qmo_run((mo - 1) / 16, (mo - 1) % 16);
	unsigned long pa = __atomic_exchange_n(&qp_pending, 0, __ATOMIC_ACQ_REL);
	if (pa) qp_dump(pa);
	if (__atomic_exchange_n(&qg_pending, 0, __ATOMIC_ACQ_REL) && qc_ready()) qg_run();
	int rq = __atomic_exchange_n(&qr_pending, 0, __ATOMIC_ACQ_REL);
	if (rq && qc_ready()) qr_run((rq - 1) / 10, (rq - 1) % 10);
	int tq = __atomic_exchange_n(&qt_pending, 0, __ATOMIC_ACQ_REL);
	if (tq && qc_ready()) qt_run((tq - 1) / 100, (tq - 1) / 10 % 10, (tq - 1) % 10);
	int dq = __atomic_exchange_n(&qd_pending, 0, __ATOMIC_ACQ_REL);
	if (dq && qc_ready()) qc_dump(dq - 1);
	if (qc_clear && qm_prop) qmo_read();
	int p = __atomic_exchange_n(&qm_pending, 0, __ATOMIC_ACQ_REL);
	if (!p || !qm_prop) return;
	int v = p - 1;
	qm_set_mode(qm_prop - QM_PROP_OFF, &v);
}

static __thread int qm_is_main = -1;
// poll() on the main thread: also wait on qm_wake, and run a pending request when it fires.
// Returns -2 for any other thread (the caller polls as usual).
static int qm_main_poll(struct pollfd *fds, nfds_t n, int ms) {
	if (qm_wake < 0) return -2;
	if (qm_is_main < 0) qm_is_main = syscall(178 /* gettid */) == getpid();
	if (!qm_is_main || n >= 63) return -2;
	qm_run_pending();
	struct pollfd all[64];
	for (nfds_t i = 0; i < n; i++) all[i] = fds[i];
	all[n].fd = qm_wake, all[n].events = POLLIN, all[n].revents = 0;
	int r = r_poll(all, n + 1, ms);
	if (r > 0 && all[n].revents) {
		unsigned long v;
		r_read(qm_wake, &v, 8);
		qm_run_pending();
		r--;
	}
	for (nfds_t i = 0; i < n; i++) fds[i].revents = all[i].revents;
	return r;
}

static int qm_main_fd(void) {
	if (qm_wake < 0) return -1;
	if (qm_is_main < 0) qm_is_main = syscall(178 /* gettid */) == getpid();
	if (!qm_is_main) return -1;
	qm_run_pending(); // a request that came in while this thread was busy
	return qm_wake;
}
static void qm_main_fired(void) {
	unsigned long v;
	r_read(qm_wake, &v, 8);
	qm_run_pending();
}

// Ask the main thread to switch to MPC enum value v (0-14).
static void qm_request(int v) {
	__atomic_store_n(&qm_pending, v + 1, __ATOMIC_RELEASE);
	unsigned long one = 1;
	r_write(qm_wake, &one, 8);
}

static int learn_sig(void) {
	if (!lm_prop) return -1;
	return learn_state() + 4 * *(volatile int *)(lm_prop + 0x1c) + 4096 * (mo_set ? *(volatile int *)(lm_prop + 0x40 + 0x1c) : 0) +
	       65536 * *(volatile u8 *)(lm_prop + 0x20 + 0x1b);
}

// Queue a learn setting for the main thread.
static void lm_queue(volatile int *pending, int v) {
	__atomic_store_n(pending, v + 1, __ATOMIC_RELEASE);
	unsigned long one = 1;
	r_write(qm_wake, &one, 8);
}

// qlink learn on|off: MPC's LEARN button.
static void lm_command(const char *arg) {
	// qlink learn add on|off, range on|off, behaviour none|toggle|trigger: LEARN's ▼ boxes.
	if (lm_prop && qm_wake >= 0 && st.control) {
		if (same(arg, "add on") || same(arg, "add off")) return lm_queue(&lt_pending, same(arg, "add off"));
		if (prefix(arg, "clear ")) { // learn clear <1-16>: remove every assignment from that Q-Link
			int q = 0;
			for (const char *c = arg + 6; *c >= '0' && *c <= '9'; c++) q = q * 10 + (*c - '0');
			if (q < 1 || q > 16 || !qc_ready()) return say("learn clear: expects 1-16 (MPC OS 3.11, a learnable mode)");
			return lm_queue(&qc_pending, q - 1);
		}
		// Not "range": that's LEARN's own Range box ("range on|off", below).
		if (prefix(arg, "span ")) { // learn span <q 1-16> <target 1-8> <p|i> <lo 0-1000|-> <hi 0-1000|-> <flip 0|1|-> <curve 0|1|2|->
			int v[7] = {0, 0, 0, -1, -1, -1, -1}, n = 0;
			const char *c = arg + 5;
			while (*c && n < 7) {
				while (*c == ' ') c++;
				if (n == 2) v[n] = *c == 'p' ? 1 : *c == 'i' ? 0 : -2, c++;
				else if (*c == '-') v[n] = -1, c++;
				else {
					int x = 0, any = 0;
					while (*c >= '0' && *c <= '9') x = x * 10 + (*c++ - '0'), any = 1;
					v[n] = any ? x : -2;
				}
				n++;
			}
			if (n != 7 || v[0] < 1 || v[0] > 16 || v[1] < 1 || v[1] > 8 || v[2] < 0 || v[3] < -1 || v[3] > 1000 || v[4] < -1 ||
			    v[4] > 1000 || v[5] < -1 || v[5] > 1 || v[6] < -1 || v[6] > 2 || !qc_ready())
				return say("learn span: expects <q> <target> <p|i> <lo|-> <hi|-> <flip|-> <curve|->");
			qg_req.q = v[0] - 1, qg_req.t = v[1] - 1, qg_req.param = v[2], qg_req.lo = v[3], qg_req.hi = v[4], qg_req.flip = v[5],
			qg_req.curve = v[6];
			return lm_queue(&qg_pending, 0);
		}
		if (prefix(arg, "remove ")) { // learn remove <q 1-16> <target 1-8>
			int q = 0, t = 0;
			const char *c = arg + 7;
			while (*c >= '0' && *c <= '9') q = q * 10 + (*c++ - '0');
			if (*c == ' ') c++;
			while (*c >= '0' && *c <= '9') t = t * 10 + (*c++ - '0');
			if (*c || q < 1 || q > 16 || t < 1 || t > 8 || !qc_ready()) return say("learn remove: expects <1-16> <1-8>");
			return lm_queue(&qr_pending, (q - 1) * 10 + (t - 1));
		}
		if (prefix(arg, "toggle ")) { // learn toggle <q 1-16> <target 1-8> <0 off|1 toggle|2 trigger max>
			int q = 0, t = 0, v = -1;
			const char *c = arg + 7;
			while (*c >= '0' && *c <= '9') q = q * 10 + (*c++ - '0');
			if (*c == ' ') c++;
			while (*c >= '0' && *c <= '9') t = t * 10 + (*c++ - '0');
			if (*c == ' ' && c[1] >= '0' && c[1] <= '2' && !c[2]) v = c[1] - '0';
			if (q < 1 || q > 16 || t < 1 || t > 8 || v < 0 || !qc_ready()) return say("learn toggle: expects <1-16> <1-8> <0-2>");
			return lm_queue(&qt_pending, (q - 1) * 100 + (t - 1) * 10 + v);
		}
		if (prefix(arg, "select ")) { // learn select <1-16>: report that Q-Link's assignments; 0: none
			int q = 0;
			for (const char *c = arg + 7; *c >= '0' && *c <= '9'; c++) q = q * 10 + (*c - '0');
			qa_sel = q >= 1 && q <= 16 ? q - 1 : -1;
			qmo_read_at = 0;
			return;
		}
		if (prefix(arg, "desc ")) { // learn desc <parameter id>: its descriptor's address (development)
			int id = 0;
			for (const char *c = arg + 5; *c >= '0' && *c <= '9'; c++) id = id * 10 + (*c - '0');
			char m[64];
			snprintf(m, sizeof m, "desc %d at %lx", id, qa_desc(id));
			say(m);
			return;
		}
		if (prefix(arg, "peek ")) { // learn peek <hex address> (development)
			unsigned long a = 0;
			for (const char *c = arg + 5; *c; c++) {
				int h = *c >= '0' && *c <= '9' ? *c - '0' : (*c | 32) >= 'a' && (*c | 32) <= 'f' ? (*c | 32) - 'a' + 10 : -1;
				if (h < 0) break;
				a = a * 16 + (unsigned long)h;
			}
			if (a) {
				__atomic_store_n(&qp_pending, a, __ATOMIC_RELEASE);
				unsigned long one = 1;
				r_write(qm_wake, &one, 8);
			}
			return;
		}
		if (prefix(arg, "dump ")) { // learn dump <1-16> (development)
			int q = 0;
			for (const char *c = arg + 5; *c >= '0' && *c <= '9'; c++) q = q * 10 + (*c - '0');
			if ((q >= 1 && q <= 16) || q >= 100) return lm_queue(&qd_pending, q - 1);
		}
		if (prefix(arg, "momentary ")) { // learn momentary <1-16> <0-2>
			const char *c = arg + 10;
			int q = 0, v = -1;
			while (*c >= '0' && *c <= '9') q = q * 10 + (*c++ - '0');
			if (*c == ' ' && c[1] >= '0' && c[1] <= '2' && !c[2]) v = c[1] - '0';
			if (q < 1 || q > 16 || v < 0 || !qc_ready()) return say("learn momentary: expects <1-16> <0-2>");
			return lm_queue(&qmo_pending, (q - 1) * 16 + v);
		}
		if (lb_set && (same(arg, "range on") || same(arg, "range off"))) return lm_queue(&lr_pending, same(arg, "range on"));
		if (mo_set && prefix(arg, "behaviour ")) {
			const char *b = arg + 10;
			int v = same(b, "none") ? 0 : same(b, "toggle") ? 1 : same(b, "trigger") ? 2 : -1;
			if (v >= 0) return lm_queue(&mo_pending, v);
		}
	}
	int v = same(arg, "on") ? 1 : same(arg, "off") ? 0 : -1;
	if (v < 0) {
		say("qlink learn: expects on or off");
		return;
	}
	if (!lm_prop || !lb_set || qm_wake < 0 || !st.control) {
		say("learn: not found yet");
		return;
	}
	__atomic_store_n(&lm_pending, v + 1, __ATOMIC_RELEASE);
	unsigned long one = 1;
	r_write(qm_wake, &one, 8);
}

// qmode <0-14>: MPC's enum directly (development).
static void qm_command(const char *arg) {
	int v = 0;
	while (*arg >= '0' && *arg <= '9') v = v * 10 + (*arg++ - '0');
	if (!qm_ready() || v > 14) {
		say("qmode: not ready");
		return;
	}
	qm_request(v);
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
	qm_install();
	ss_install();
	lm_install();
	qc_install();
	install_script();
	start_relay();
}
