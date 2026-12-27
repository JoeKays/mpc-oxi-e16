// oxie16bridge.c -- file bridge for OXIE16.lua, loaded with package.loadlib.
//
// A fork of bridge/bridge.c from github.com/jhirn/mpc-sidekick (MIT), trimmed
// to what this project needs. The design is that project's: the
// MPC's Lua has no io or os, and the MPC binary doesn't export the Lua C API,
// so oxie16_cmd only READS its string arguments through the Lua 5.4 memory
// layout and never writes interpreter memory. Like the original it "returns"
// by leaving the call's own arguments on the stack: the int it returns IS the
// Lua result count, so the script reads the outcome with select("#", ...).
//
//   oxie16_cmd(dir, line) -> 1 value if "<seq> <line>" was appended to
//     <dir>/panel-cmd, else 0 values.
//
//   oxie16_read(path, offset, mark, 0 x 16) -> path, size, hash, 16 integers
//     The mapping file for S.mp in OXIE16.lua, up to 64 KB. Offset 0 takes a
//     fresh snapshot of the file; size -1 = no such file (or too big), hash =
//     its FNV-1a, for "did it change". The 16 integers are the 128 bytes from
//     offset on, little endian. Results go in place into the caller's own
//     integer argument slots (the contract meter.c proved on the device); a
//     refused call leaves mark where it was.
//
//   oxie16_live(dir, text, 0) -> dir, text, 1 if somebody watches (<dir>/watch exists), else 0
//     Writes text to <dir>/live.json for the web server; "" writes nothing and only asks.
//
//   oxie16_take(dir, mark, 0 x 8) -> dir, 1 if there was one, else 0, 8 integers
//     Takes <dir>/do, 64 bytes the web server left there: what somebody did in the live view.
//
//   oxie16_web(program, dir, mark) -> program, dir, 0 = started, 3 = one is running already, else what went wrong
//     Starts tools/web/oxie16web.c as a process of its own, without the add-ins of the MPC app.
//
// The reader is Sidekick's add-in inside the MPC app (LD_PRELOAD); it runs one
// panel-cmd line per poll and remembers the highest seq it ran, so this
// appends with seq = the highest seq in the file + 1: both writers stay
// monotonic and the add-in never re-runs or skips a line. At most 32 lines
// are kept (the add-in's window), written atomically (.tmp + rename). The
// command this project sends is "qlink mode <1-15>"; the add-in injects the
// panel MIDI itself, one message per read. Nothing here touches the app.
//
// Build (arm64, no sysroot needed, like the original), from WSL in the repo
// root. The gcc:14-bookworm image ships the compiler; the plain debian image
// does NOT (its "gcc not found" is the base image, not your WSL):
//   cd /mnt/c/Users/joe/Documents/MPC_dev/e16-main
//   docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:14-bookworm \
//     gcc -shared -fPIC -O2 -Wall -Wextra -fno-stack-protector \
//     -o tools/oxie16bridge.so tools/oxie16bridge.c
// (-fno-stack-protector matches Sidekick's own cross-build: the MPC processes
//  must not need __stack_chk_* symbols; see mise.toml, build:addin)
// (Alternative with the debian:bookworm you already pulled: sh -c
// "apt-get update && apt-get install -y gcc && gcc -shared -fPIC -O2 -Wall
// -o tools/oxie16bridge.so tools/oxie16bridge.c")

typedef unsigned char u8;
typedef unsigned long size;
typedef long ssize;

extern int creat(const char *, unsigned short);
extern int open(const char *, int, ...);
extern ssize read(int, void *, size);
extern ssize write(int, const void *, size);
extern int close(int);
extern int rename(const char *, const char *);
extern int unlink(const char *);
extern int access(const char *, int);
extern int mkdir(const char *, unsigned);
extern int waitpid(int, int *, int);
extern int posix_spawn(int *, const char *, const void *, const void *, char *const[], char *const[]);

#ifdef __linux__
struct iov {
	void *base;
	size len;
};
extern int getpid(void);
extern ssize process_vm_readv(int, const struct iov *, size, const struct iov *, size, size);
static int peek(void *dst, const void *src, size n) {
	struct iov l = {dst, n}, r = {(void *)src, n};
	return process_vm_readv(getpid(), &l, 1, &r, 1, 0) == (ssize)n;
}
#else
static int peek(void *dst, const void *src, size n) {
	if (!src) return 0;
	for (size i = 0; i < n; i++) ((u8 *)dst)[i] = ((const u8 *)src)[i];
	return 1;
}
#endif

// Lua 5.4 layout (lstate.h, lobject.h), only the leading fields.
struct state {
	void *next;
	u8 tt, marked, status, allowhook;
	unsigned short nci;
	u8 *top;
	void *global;
	u8 **ci;
};
struct value {
	const u8 *gc;
	u8 tt;
};
struct string {
	void *next;
	u8 tt, marked, extra, shrlen;
	unsigned hash;
	size lnglen;
};
_Static_assert(sizeof(struct value) == 16, "TValue");
_Static_assert(sizeof(struct string) == 24, "TString header");
_Static_assert(__builtin_offsetof(struct state, top) == 16, "lua_State.top");
_Static_assert(__builtin_offsetof(struct state, ci) == 32, "lua_State.ci");

#define LUA_THREAD 8
#define IS_NUM(t) ((t) == 0x03 || (t) == 0x13)   // integer and float swapped tags between Lua 5.3 and 5.4
#define SHORT_STR 0x44
#define LONG_STR 0x54

// Argument i (1-based), if there are exactly nargs and it is a string.
static const u8 *arg(const void *L, int nargs, int i, size *len) {
	struct state s;
	struct value v;
	struct string str;
	u8 *func;
	if (!peek(&s, L, sizeof s) || s.tt != LUA_THREAD || !peek(&func, s.ci, sizeof func)) return 0;
	if (s.top - func != 16 * (nargs + 1)) return 0;
	if (!peek(&v, func + 16 * i, sizeof v) || (v.tt != SHORT_STR && v.tt != LONG_STR)) return 0;
	if (!peek(&str, v.gc, sizeof str) || (str.tt | 0x40) != v.tt) return 0;
	*len = v.tt == SHORT_STR ? str.shrlen : str.lnglen;
	return v.gc + sizeof str;
}

// out = <dir argument> + name
static int path(const void *L, int nargs, const char *name, char out[256]) {
	size n;
	const u8 *dir = arg(L, nargs, 1, &n);
	if (!dir || n == 0 || n > 200 || !peek(out, dir, n)) return 0;
	do out[n++] = *name;
	while (*name++);
	return 1;
}

#define MAXLINES 32   // the add-in's window; we keep 31 old lines + the new one

int oxie16_cmd(void *L) {
	char tmp[256], dst[256];
	size llen;
	const u8 *line = arg(L, 2, 2, &llen);
	if (!line || llen == 0 || llen > 48) return 0;
	if (!path(L, 2, "/panel-cmd.tmp", tmp) || !path(L, 2, "/panel-cmd", dst)) return 0;

	static char buf[4096];   // one call at a time (the script's timer thread)
	long have = 0;
	int fd = open(dst, 0);
	if (fd >= 0) {
		ssize r = read(fd, buf, (sizeof buf) - 1);
		close(fd);
		if (r > 0) have = (long)r;
	}
	buf[have] = 0;

	// Split into lines, find the highest leading seq.
	const char *lines[MAXLINES];
	int nl = 0;
	const char *c = buf;
	while (*c && nl < MAXLINES) {
		lines[nl++] = c;
		while (*c && *c != '\n') c++;
		if (*c) c++;
	}
	unsigned long seq = 0;
	for (int i = 0; i < nl; i++) {
		unsigned long s = 0;
		const char *p = lines[i];
		while (*p >= '0' && *p <= '9' && s < 1000000000UL) s = s * 10 + (unsigned long)(*p++ - '0');
		if (s > seq) seq = s;
	}
	int first = nl > MAXLINES - 1 ? nl - (MAXLINES - 1) : 0;

	// Rebuild: the kept lines, then "<seq+1> <line>\n".
	static char out[4096];
	long o = 0;
	for (int i = first; i < nl; i++) {
		const char *p = lines[i];
		while (*p && *p != '\n' && o < (long)sizeof out - 96) out[o++] = *p++;
		out[o++] = '\n';
	}
	unsigned long ns = seq + 1;
	char digits[24];
	int nd = 0;
	do digits[nd++] = (char)('0' + ns % 10);
	while ((ns /= 10) && nd < 20);
	while (nd && o < (long)sizeof out - 64) out[o++] = digits[--nd];
	out[o++] = ' ';
	for (size i = 0; i < llen && o < (long)sizeof out - 2; i++) out[o++] = (char)line[i];
	out[o++] = '\n';

	fd = creat(tmp, 0644);
	if (fd < 0) return 0;
	int ok = write(fd, out, (size)o) == (ssize)o;
	close(fd);
	return ok && rename(tmp, dst) == 0;
}

#define READ_ARGS 19   // path, offset, mark, 16 data slots
#define READ_BYTES 128

int oxie16_read(void *L) {
	static u8 file[65536 + 1];
	static long flen = -1;
	static unsigned hash;
	struct state s;
	struct value v[READ_ARGS];
	u8 *func;
	char name[256];
	size n;
	const u8 *p = arg(L, READ_ARGS, 1, &n);
	if (!p || n == 0 || n >= sizeof name || !peek(name, p, n)) return 0;
	name[n] = 0;
	if (!peek(&s, L, sizeof s) || !peek(&func, s.ci, sizeof func)) return 0;
	if (!peek(v, func + 16, sizeof v)) return 0;
	for (int i = 1; i < READ_ARGS; i++)
		if (!IS_NUM(v[i].tt)) return 0;   // the caller passes integer literals
	long off = (long)v[1].gc;
	if (off < 0) return 0;

	if (off == 0) {
		flen = -1;
		hash = 2166136261u;
		int fd = open(name, 0);
		if (fd >= 0) {
			long have = 0;
			ssize r;
			while (have < (long)sizeof file && (r = read(fd, file + have, sizeof file - (size)have)) > 0) have += r;
			close(fd);
			if (have < (long)sizeof file) flen = have;
			else hash = 1;   // it is there, but too big
		}
		for (long i = 0; i < flen; i++) hash = (hash ^ file[i]) * 16777619u;
	}

	long long out[READ_ARGS - 1] = {flen, hash};
	for (long i = 0; i < READ_BYTES && off + i < flen; i++)
		out[2 + i / 8] |= (long long)((unsigned long long)file[off + i] << (8 * (i % 8)));
	for (int i = 1; i < READ_ARGS; i++) *(long long *)(void *)(func + 16 * (i + 1)) = out[i - 1];   // the tag stays the caller's
	return READ_ARGS;
}

// The third argument's slot, where the result goes; 0 if the call is not (string, string, number).
static long long *result(const void *L) {
	struct state s;
	struct value v;
	u8 *func;
	if (!peek(&s, L, sizeof s) || !peek(&func, s.ci, sizeof func) || s.top - func != 16 * 4) return 0;
	if (!peek(&v, func + 16 * 3, sizeof v) || !IS_NUM(v.tt)) return 0;
	return (long long *)(void *)(func + 16 * 3);
}

int oxie16_live(void *L) {
	static u8 text[32768];
	char tmp[256], dst[256], watch[256], dir[256];
	size n;
	const u8 *t = arg(L, 3, 2, &n);
	long long *r = result(L);
	if (!t || !r || n > sizeof text) return 0;
	if (!path(L, 3, "/live.tmp", tmp) || !path(L, 3, "/live.json", dst) || !path(L, 3, "/watch", watch) || !path(L, 3, "", dir)) return 0;
	if (n) {
		if (!peek(text, t, n)) return 0;
		int fd = creat(tmp, 0644);
		if (fd < 0) {
			mkdir(dir, 0755);
			fd = creat(tmp, 0644);
		}
		if (fd >= 0) {
			int ok = write(fd, text, n) == (ssize)n;
			close(fd);
			if (ok) rename(tmp, dst);
		}
	}
	*r = access(watch, 0) == 0;
	return 3;
}

#define TAKE_ARGS 10
int oxie16_take(void *L) {
	struct state s;
	struct value v[TAKE_ARGS];
	u8 *func;
	char name[256];
	long long out[TAKE_ARGS - 2] = {0};
	if (!path(L, TAKE_ARGS, "/do", name)) return 0;
	if (!peek(&s, L, sizeof s) || !peek(&func, s.ci, sizeof func) || !peek(v, func + 16, sizeof v)) return 0;
	for (int i = 1; i < TAKE_ARGS; i++)
		if (!IS_NUM(v[i].tt)) return 0;
	int fd = open(name, 0), there = 0;
	if (fd >= 0) {
		there = read(fd, out, sizeof out) == (ssize)sizeof out;
		close(fd);
		unlink(name);           // the server leaves the next one only when this is gone
	}
	*(long long *)(void *)(func + 16 * 2) = there;
	for (int i = 0; i < TAKE_ARGS - 2; i++) *(long long *)(void *)(func + 16 * (i + 3)) = there ? out[i] : 0;
	return TAKE_ARGS;
}

int oxie16_web(void *L) {
	char prog[256], dir[256];
	size n;
	const u8 *d = arg(L, 3, 2, &n);
	long long *r = result(L);
	if (!d || !r || n == 0 || n >= sizeof dir || !peek(dir, d, n) || !path(L, 3, "", prog)) return 0;
	dir[n] = 0;
	char *argv[] = {prog, "-d", dir, 0}, *env[] = {"PATH=/usr/bin:/bin", 0};   // no LD_PRELOAD
	int pid = 0, st = 0;
	int e = posix_spawn(&pid, prog, 0, 0, argv, env);
	if (e) { *r = 1000 + e; return 3; }
	// it detaches at once and this first process ends; if the app collects its children itself, waitpid fails and that is fine
	*r = waitpid(pid, &st, 0) == pid ? (st & 0x7f ? 2000 + (st & 0x7f) : (st >> 8) & 255) : 0;
	return 3;
}
