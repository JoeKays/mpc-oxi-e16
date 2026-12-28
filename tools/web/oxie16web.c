// oxie16web.c -- the small web server of the OXIE16 editor on the MPC.
//
// A program of its own, not a library in the MPC app: whatever happens here, the
// project keeps running. OXIE16.lua starts it through oxie16bridge.so
// (oxie16_web). It lives in the control group of the MPC service, so it ends
// with it; a second copy finds the port taken and leaves.
//
//   GET /             the editor (the files of web/, built in by embed.py)
//   GET /api/info     {"app":"oxie16","api":2}
//   GET /api/live     the last picture of the E16, once
//   GET /api/mapping  mapping.json; its ETag is "<size>:<FNV-1a>", what OXIE16.lua calls its signature
//   PUT /api/mapping  replaces it (the one before stays as mapping.json.bak). If-Match: only if nobody
//                     else changed it, If-None-Match: * only if there is none; otherwise 412
//   POST /api/do      what the reader did in the live view, one per line: "t <encoder 0-15> <detents> <1 = fine>",
//                     "p <encoder>" press, "h <encoder>" hold, "g <page 1-16>"; goes to OXIE16.lua as <dir>/do.
//                     The mixer: "m <what> <channel> <value>", see "Mixer" in docs/PROTOCOL.md
//   GET, PUT /api/qlinks  the same for qlinks.json, the Q-Link layouts
//   GET /api/ports   the MIDI ports of the connected devices, by the number the MPC uses for them
//   GET /api/templates  the kinds of tracks there is a template of: ["Drum",...]
//   GET /api/log     what is installed (compared with build.txt next to this program) and the messages of OXIE16 in the journal
//   GET /api/events   the same as a stream (server-sent events), up to 25 a second
//
// The picture is <dir>/live.json, written by OXIE16.lua while <dir>/watch exists;
// that file is there exactly while somebody looks at the stream.
//
// Web pages may use the API only if this server sent them or if they come from the
// reader's own computer (http://localhost).
//
//   oxie16web [-p port] [-d dir] [-m folder] [-w webroot] [-s file] [-f]
//     -m  the folder of mapping.json
//     -w  serve files from a folder instead of the built-in ones (development)
//     -s  the list of MIDI ports (tests)
//     -f  stay in the foreground
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

struct asset { const char *name, *type; const unsigned char *data; unsigned size; };
#include "assets.h"   // static const struct asset ASSETS[]; made by embed.py

#define MAXC 24
#define LIVEMAX 32768
#define REQMAX 4096
#define FILEMAX 65536           // what oxie16_read can take

struct client {
	int fd;                 // -1 = free
	int stream;             // reads /api/events
	char req[REQMAX];
	int have;
	char origin[128];
	char *body;             // of a PUT, malloc'd
	long want, got;
	const char *file;       // where the body of a PUT goes, NULL: it is for /api/do
	char *out;              // what is still to be sent, malloc'd
	size_t len, off;
	int closing;            // close once out is empty
	long long since;        // last sign of life, ms
};
static struct client C[MAXC];
static const char *dir = "/dev/shm/oxie16", *root, *data = "/nvme/MPC Documents/Devices/OXIE16";
static char etag[48];           // goes out with the next reply
static char live[LIVEMAX + 1];
static int livelen;
static struct stat livest;
static int watching = -1;

static long long now(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static void drop(struct client *c) {
	close(c->fd);
	free(c->out);
	free(c->body);
	memset(c, 0, sizeof *c);
	c->fd = -1;
}

static void flush(struct client *c) {
	while (c->off < c->len) {
		ssize_t n = send(c->fd, c->out + c->off, c->len - c->off, MSG_NOSIGNAL | MSG_DONTWAIT);
		if (n > 0) { c->off += (size_t)n; c->since = now(); continue; }
		if (n < 0 && errno == EINTR) continue;
		if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
		drop(c);
		return;
	}
	free(c->out);
	c->out = NULL;
	c->len = c->off = 0;
	if (c->closing) { shutdown(c->fd, SHUT_WR); drop(c); }
}

static void put(struct client *c, const char *head, size_t hn, const void *body, size_t bn) {
	c->out = malloc(hn + bn);
	if (!c->out) { drop(c); return; }
	memcpy(c->out, head, hn);
	if (bn) memcpy(c->out + hn, body, bn);
	c->len = hn + bn;
	c->off = 0;
	flush(c);
}

static void reply(struct client *c, const char *status, const char *type, const void *body, size_t n, int headonly) {
	char head[900], cors[400] = "", tag[70] = "";
	if (c->origin[0]) snprintf(cors, sizeof cors, "Access-Control-Allow-Origin: %s\r\nVary: Origin\r\nAccess-Control-Expose-Headers: ETag\r\n"
		"Access-Control-Allow-Methods: GET, PUT, POST\r\nAccess-Control-Allow-Headers: Content-Type, If-Match, If-None-Match\r\n", c->origin);
	if (etag[0]) snprintf(tag, sizeof tag, "ETag: %s\r\n", etag);
	etag[0] = 0;
	int h = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\nCache-Control: no-cache\r\n"
		"X-Content-Type-Options: nosniff\r\n%s%sConnection: close\r\n\r\n", status, type, n, cors, tag);
	c->closing = 1;
	put(c, head, (size_t)h, body, headonly ? 0 : n);
}
static void fail(struct client *c, const char *status) { reply(c, status, "text/plain", status, strlen(status), 0); }

static int readlive(void) {     // 1 = there is a new picture
	char name[256];
	struct stat s;
	snprintf(name, sizeof name, "%s/live.json", dir);
	int fd = open(name, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return 0;
	if (fstat(fd, &s) || (s.st_ino == livest.st_ino && s.st_mtim.tv_sec == livest.st_mtim.tv_sec && s.st_mtim.tv_nsec == livest.st_mtim.tv_nsec)) { close(fd); return 0; }
	ssize_t n = read(fd, live, LIVEMAX);
	close(fd);
	if (n <= 0) return 0;
	livest = s;
	livelen = (int)n;
	for (int i = 0; i < livelen; i++) if ((unsigned char)live[i] < 32) live[i] = ' ';   // one event = one line
	live[livelen] = 0;
	return 1;
}

static void event(struct client *c) {   // a slow reader skips pictures, it never gets a queue of old ones
	if (!c->stream || c->len || !livelen) return;
	static char buf[LIVEMAX + 16];
	int n = snprintf(buf, sizeof buf, "data: %s\n\n", live);
	put(c, buf, (size_t)n, NULL, 0);
}

static void watch(int on) {
	char name[256];
	if (on == watching) return;
	watching = on;
	snprintf(name, sizeof name, "%s/watch", dir);
	if (!on) { unlink(name); return; }
	mkdir(dir, 0755);
	int fd = open(name, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd >= 0) close(fd); else watching = -1;
}

// the value of a header line, "" if there is none
static void header(const char *req, const char *name, char *out, size_t max) {
	size_t n = strlen(name);
	out[0] = 0;
	for (const char *p = strstr(req, "\r\n"); p; p = strstr(p, "\r\n")) {
		p += 2;
		if (strncasecmp(p, name, n) || p[n] != ':') continue;
		p += n + 1;
		while (*p == ' ') p++;
		size_t k = strcspn(p, "\r\n");
		if (k >= max) k = max - 1;
		memcpy(out, p, k);
		out[k] = 0;
		return;
	}
}
// "1.2.3.4:80", "[::1]", "mpc", "mpc.local": how a device in the house is called. A public name that points here is a trick (DNS rebinding).
static int goodhost(char *h) {
	if (h[0] == '[') return 1;
	h[strcspn(h, ":")] = 0;
	size_t n = strlen(h);
	if (!n) return 0;
	if (strspn(h, "0123456789.") == n || !strchr(h, '.')) return 1;
	const char *ends[] = {".local", ".lan", ".home", ".box", ".internal", ".home.arpa"};
	for (size_t i = 0; i < sizeof ends / sizeof *ends; i++) {
		size_t k = strlen(ends[i]);
		if (n > k && !strcasecmp(h + n - k, ends[i])) return 1;
	}
	return 0;
}
static int goodorigin(const char *o) {
	const char *ok[] = {"http://localhost", "http://127.0.0.1"};
	for (int i = 0; i < 2; i++) {
		size_t k = strlen(ok[i]);
		if (!strncmp(o, ok[i], k) && (o[k] == 0 || (o[k] == ':' && strspn(o + k + 1, "0123456789") == strlen(o + k + 1)))) return 1;
	}
	return 0;
}

static const char *typeof_(const char *n) {
	const char *e = strrchr(n, '.');
	return !e ? "text/plain" : !strcmp(e, ".html") ? "text/html; charset=utf-8" : !strcmp(e, ".js") ? "text/javascript; charset=utf-8"
		: !strcmp(e, ".css") ? "text/css; charset=utf-8" : "text/plain; charset=utf-8";
}
static void file(struct client *c, const char *name, int headonly) {
	if (!*name) name = "index.html";
	if (name[0] == '.' || strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != strlen(name)) { fail(c, "404 Not Found"); return; }
	if (root) {
		char p[512];
		struct stat s;
		snprintf(p, sizeof p, "%s/%s", root, name);
		int fd = open(p, O_RDONLY | O_CLOEXEC);
		if (fd < 0 || fstat(fd, &s) || !S_ISREG(s.st_mode) || s.st_size > 4 << 20) { if (fd >= 0) close(fd); fail(c, "404 Not Found"); return; }
		char *b = malloc((size_t)s.st_size + 1);
		ssize_t n = b ? read(fd, b, (size_t)s.st_size) : -1;
		close(fd);
		if (n < 0) fail(c, "500 Internal Server Error"); else reply(c, "200 OK", typeof_(name), b, (size_t)n, headonly);
		free(b);
		return;
	}
	for (size_t i = 0; i < sizeof ASSETS / sizeof *ASSETS; i++)
		if (!strcmp(ASSETS[i].name, name)) { reply(c, "200 OK", ASSETS[i].type, ASSETS[i].data, ASSETS[i].size, headonly); return; }
	fail(c, "404 Not Found");
}

// ---- mapping.json
static const char *filefor(const char *path) {
	return !strcmp(path, "/api/mapping") ? "mapping.json" : !strcmp(path, "/api/qlinks") ? "qlinks.json" : NULL;
}
static long readmap(const char *file, char *b) {  // -> size, -1 = no such file; sets etag
	char name[300];
	snprintf(name, sizeof name, "%s/%s", data, file);
	int fd = open(name, O_RDONLY | O_CLOEXEC);
	etag[0] = 0;
	if (fd < 0) return -1;
	long have = 0;
	ssize_t n;
	while (have <= FILEMAX && (n = read(fd, b + have, (size_t)(FILEMAX + 1 - have))) > 0) have += n;
	close(fd);
	if (have > FILEMAX) have = FILEMAX;
	unsigned h = 2166136261u;
	for (long i = 0; i < have; i++) h = (h ^ (unsigned char)b[i]) * 16777619u;
	snprintf(etag, sizeof etag, "\"%ld:%u\"", have, h);
	return have;
}
static int writeall(const char *name, const char *b, long n) {
	int fd = open(name, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644), ok = 1;
	if (fd < 0) return 0;
	for (long o = 0; ok && o < n;) {
		ssize_t k = write(fd, b + o, (size_t)(n - o));
		if (k > 0) o += k; else if (errno != EINTR) ok = 0;
	}
	if (fsync(fd)) ok = 0;
	if (close(fd)) ok = 0;
	return ok;
}
static void store(struct client *c) {
	static char old[FILEMAX + 1];
	char match[64], none[8], name[300], tmp[310], bak[310];
	header(c->req, "If-Match", match, sizeof match);
	header(c->req, "If-None-Match", none, sizeof none);
	c->body[c->got] = 0;
	if (c->body[0] != '{' || (long)strlen(c->body) != c->got || !strstr(c->body, *c->file == 'm' ? "oxie16-mapping" : "oxie16-qlayout")) { fail(c, "400 Bad Request"); return; }
	long n = readmap(c->file, old);
	if ((match[0] && strcmp(match, etag)) || (none[0] == '*' && n >= 0)) { fail(c, "412 Precondition Failed"); return; }
	snprintf(name, sizeof name, "%s/%s", data, c->file);
	snprintf(tmp, sizeof tmp, "%s.new", name);
	snprintf(bak, sizeof bak, "%s.bak", name);
	if ((n > 0 && (n != c->got || memcmp(old, c->body, (size_t)n)) && !writeall(bak, old, n)) || !writeall(tmp, c->body, c->got) || rename(tmp, name)) {
		fprintf(stderr, "[OXIE16] web server: %s not written: %s\n", name, strerror(errno));
		unlink(tmp);
		etag[0] = 0;
		fail(c, "507 Insufficient Storage");
		return;
	}
	readmap(c->file, old);
	reply(c, "200 OK", "text/plain", "saved", 5, 0);
}

// ---- hands on the MPC: collected here until OXIE16.lua has taken the last ones
static int turns[2][16], evn;           // [1] = fine
static signed char ev[8][2];
static struct mixop { unsigned char op, ch; unsigned short x; } mix[64];   // the same setting twice: only the newer one counts
static int mixn;
static long long left;                  // when <dir>/do was written, 0 = it is taken
static int clampi(int x, int a, int b) { return x < a ? a : x > b ? b : x; }
static int todo(void) {                 // 1 = something waits
	char name[256], tmp[260];
	signed char r[64] = {0};
	int any = evn || mixn;
	snprintf(name, sizeof name, "%s/do", dir);
	if (left && access(name, F_OK)) left = 0;
	if (left && now() - left > 1000) {  // nobody takes it (no E16 script running): better lost than late
		unlink(name);
		memset(turns, 0, sizeof turns);
		evn = mixn = 0;
		left = 0;
		return 0;
	}
	for (int i = 0; i < 32; i++) any |= turns[i / 16][i % 16];
	if (left || !any) return left || any;
	for (int i = 0; i < 32; i++) {
		int *t = &turns[i / 16][i % 16], x = clampi(*t, -127, 127);
		r[i] = (signed char)x;
		*t -= x;
	}
	memcpy(r + 32, ev, sizeof ev);
	memset(ev, 0, sizeof ev);
	evn = 0;
	int m = mixn < 4 ? mixn : 4;
	for (int i = 0; i < m; i++) {
		r[48 + 4 * i] = (signed char)mix[i].op;
		r[49 + 4 * i] = (signed char)mix[i].ch;
		r[50 + 4 * i] = (signed char)(mix[i].x & 255);
		r[51 + 4 * i] = (signed char)(mix[i].x >> 8);
	}
	mixn -= m;
	memmove(mix, mix + m, (size_t)mixn * sizeof *mix);
	snprintf(tmp, sizeof tmp, "%s.new", name);
	int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0) return 0;
	int ok = write(fd, r, sizeof r) == (ssize_t)sizeof r;
	close(fd);
	if (ok && !rename(tmp, name)) left = now();
	return 1;
}
static void mixer(int op, int ch, int x) {
	int i = 0;
	if (op < 1 || op > 36 || ch < 0 || ch > 155 || x < 0 || x > 16383) return;
	while (i < mixn && (mix[i].op != op || (op != 1 && mix[i].ch != ch))) i++;
	if (i == 64) return;
	if (i == mixn) mixn++;
	mix[i] = (struct mixop){(unsigned char)op, (unsigned char)ch, (unsigned short)x};
}
static void act(struct client *c) {
	c->body[c->got] = 0;
	for (char *p = c->body; p && *p; p = strchr(p, '\n'), p += p != NULL) {
		int k = 0, n = 0, fine = 0;
		char what = 0;
		int f = sscanf(p, "%c %d %d %d", &what, &k, &n, &fine);
		if (what == 'm' && f == 4) { mixer(k, n, fine); continue; }
		if (f < 2 || k < 0 || k > 16) continue;
		if (what == 't' && f == 4 && k < 16) turns[fine == 1][k] = clampi(turns[fine == 1][k] + clampi(n, -500, 500), -500, 500);
		else if ((((what == 'p' || what == 'h') && k < 16) || (what == 'g' && k > 0)) && evn < 8) { ev[evn][0] = what; ev[evn++][1] = (signed char)k; }
	}
	todo();
	reply(c, "200 OK", "text/plain", "", 0, 0);
}

// The MPC app calls a MIDI port std::hash(name + "Input" or "Output"), cut to 32 bits; this is that hash (libstdc++, 64 bit).
static int portid(const char *name, const char *way) {
	const unsigned long long mul = 0xc6a4a7935bd1e995ULL;
	char s[200] = "";
	size_t n = (size_t)snprintf(s, sizeof s, "%s%s", name, way);
	if (n >= sizeof s) n = sizeof s - 1;
	unsigned long long h = 0xc70f6907ULL ^ (n * mul), w;
	for (size_t i = 0; i < n; i += 8) {
		size_t k = n - i < 8 ? n - i : 8;
		w = 0;
		memcpy(&w, s + i, k);
		if (k == 8) { w *= mul; w ^= w >> 47; w *= mul; }
		h = (h ^ w) * mul;
	}
	h = (h ^ h >> 47) * mul;
	return (int)(unsigned)(h ^ h >> 47);
}
static const char *seq = "/proc/asound/seq/clients";
static void ports(struct client *c, int head) {
	static char b[16384];
	int n = snprintf(b, sizeof b, "{\"in\":{");
	for (int out = 0; out < 2; out++) {
		FILE *f = fopen(seq, "r");
		char line[300], who[80] = "", name[200];
		int use = 0, first = 1;
		if (out) n += snprintf(b + n, sizeof b - (size_t)n, "},\"out\":{");
		while (f && fgets(line, sizeof line, f) && n < (int)sizeof b - 400) {
			char *a = strchr(line, '"'), *z = strrchr(line, '"');
			if (!a || z <= a) continue;
			*z++ = 0;
			a++;
			if (!strncmp(line, "Client", 6)) {             // not the MPC app itself, nor what is only inside
				snprintf(who, sizeof who, "%s", a);
				use = strcmp(a, "System") && strcmp(a, "Midi Through") && !(strstr(z, "[User") && !strncmp(a, "MPC", 3));
				continue;
			}
			char *caps = strchr(z, '(');
			if (!use || !a[0] || !caps || !memchr(caps, out ? 'W' : 'R', strcspn(caps, ")")) || !strcmp(a, "Private") || !strcmp(a, "Public")) continue;
			if (strncmp(a, who, strlen(who))) snprintf(name, sizeof name, "%s %.110s", who, a);   // the name as the app (JUCE) makes it
			else snprintf(name, sizeof name, "%.190s", a);
			if (strpbrk(name, "\"\\\t")) continue;
			// Names the app changes. The USB ports before it makes the number, the others only on its screen.
			char shown[200];
			const char *din = strstr(name, " DIN-");
			if (!strcmp(name, "f_midi-0")) strcpy(name, "USB MIDI Port 1");
			else if (!strcmp(name, "f_midi-1")) strcpy(name, "USB MIDI Port 2");
			else if (!strcmp(name, "f_midi")) strcpy(name, "USB MIDI Port");
			else if (!strncmp(name, "f_midi", 6)) continue;    // the app does not offer it
			strcpy(shown, name);
			if (!strncmp(name, "JUCE Virtual", 12)) {
				if (strcmp(name, out ? "JUCE Virtual MIDI Output 2" : "JUCE Virtual MIDI Input 2")) continue;
				strcpy(shown, "Remote");
			} else if (!strncmp(name, "MPC", 3) && din && din[5] >= 'A' && din[5] <= 'D' && !din[6])
				snprintf(shown, sizeof shown, "MPC %c", out ? din[5] : din[5] - 'A' + '1');
			n += snprintf(b + n, sizeof b - (size_t)n, "%s\"%d\":\"%s\"", first ? "" : ",", portid(name, out ? "Output" : "Input"), shown);
			first = 0;
		}
		if (f) fclose(f);
	}
	n += snprintf(b + n, sizeof b - (size_t)n, "}}");
	reply(c, "200 OK", "application/json", b, (size_t)n, head);
}

static void templates(struct client *c, int head) {            // written by OXIE16.lua, KINDS there
	static const char *kind[][2] = { { "Drum", "xtd" }, { "Keygroup", "xty" }, { "Plugin", "xtp" }, { "MIDI", "xtm" }, { "CV", "xtc" }, { "Audio", "xta" } };
	char b[120] = "[", p[512];
	size_t n = 1;
	for (int i = 0; i < 6; i++) {
		snprintf(p, sizeof p, "%s/track-template.%s", data, kind[i][1]);
		if (!access(p, R_OK)) n += (size_t)snprintf(b + n, sizeof b - n, "%s\"%s\"", n > 1 ? "," : "", kind[i][0]);
	}
	b[n++] = ']';
	reply(c, "200 OK", "application/json", b, n, head);
}

// ---- the log: versions and journal, for /log.html. A process of its own writes the answer, the streams go on meanwhile.
static int mpcpid(void) {
	DIR *d = opendir("/proc");
	int pid = 0;
	if (!d) return 0;
	for (struct dirent *e; !pid && (e = readdir(d));) {
		char p[280], n[256] = "";
		if (atoi(e->d_name) < 1) continue;
		snprintf(p, sizeof p, "/proc/%s/exe", e->d_name);
		if (readlink(p, n, sizeof n - 1) < 1) continue;           // not its name: a program can change that, the MPC does
		char *end = strrchr(n, '/');
		if (end && !strcmp(end, "/MPC")) pid = atoi(e->d_name);
	}
	closedir(d);
	return pid;
}
static int num(const char **p) { const char *a = *p; while (**p >= '0' && **p <= '9') ++*p; return *p > a && *p - a < 4; }
// "3.11.0.12" is a string of the program; it has 135 MB, so the answer is kept until another MPC process runs
static void mpcversion(int pid, char *out, size_t max) {
	char name[256], p[64];
	int was = 0;
	snprintf(out, max, "?");
	snprintf(name, sizeof name, "%s/mpc-version", dir);
	FILE *f = fopen(name, "r");
	if (f) { char v[32]; int k = fscanf(f, "%d %31s", &was, v); fclose(f); if (k == 2 && was == pid) { snprintf(out, max, "%s", v); return; } }
	snprintf(p, sizeof p, "/proc/%d/exe", pid);
	int fd = open(p, O_RDONLY | O_CLOEXEC);
	static char b[(1 << 20) + 33];
	size_t keep = 0;
	for (ssize_t n; fd >= 0 && out[0] == '?' && (n = read(fd, b + keep, (1 << 20) - keep)) > 0;) {
		size_t have = keep + (size_t)n;
		b[have] = 0;
		for (char *q = b, *end = b + have; (q = memmem(q, (size_t)(end - q), "\0003.", 3)); q++) {
			const char *s = q + 3;
			if (num(&s) && *s == '.' && num((s++, &s)) && *s == '.' && num((s++, &s)) && !*s && s < end) { snprintf(out, max, "%s", q + 1); break; }
		}
		keep = have < 32 ? have : 32;
		memmove(b, b + have - keep, keep);
	}
	if (fd >= 0) close(fd);
	if ((f = fopen(name, "w"))) { fprintf(f, "%d %s\n", pid, out); fclose(f); }
}
static const char LOGSH[] =
	"b=\"$1/build.txt\"\n"
	"if [ -f \"$b\" ]; then\n"
	"  echo \"OXIE16 $(head -n 1 \"$b\")\"\n"
	"else echo 'OXIE16: no build.txt, installed by hand'; fi\n"
	"echo \"MPC software $2\"\n"
	"[ -f \"$b\" ] && tail -n +2 \"$b\" | while read -r h f; do\n"
	"  if [ ! -f \"$f\" ]; then echo \"MISSING   $f\"\n"
	"  else n=$(sha256sum \"$f\"); if [ \"${n%% *}\" = \"$h\" ]; then echo \"ok        $f\"; else echo \"DIFFERENT $f (not from this package)\"; fi; fi\n"
	"done\n"
	"[ \"$3\" != 0 ] && grep -i oxie16 \"/proc/$3/maps\" 2>/dev/null | grep '(deleted)' | sed 's/^[^/]*//' | sort -u | while read -r l; do echo \"OLD VERSION STILL LOADED, restart the MPC: $l\"; done\n"
	"for f in /media/*/'VST2 Plugins/JoeKays - VST - OXIE16 Meter'; do [ -d \"$f\" ] && echo \"SECOND COPY of the plugin: $f\"; done\n"
	"echo \"now: $(date '+%b %d %H:%M:%S')\"\n"
	"echo '--- log'\n"
	"journalctl -u acvs -b --no-pager 2>&1 | grep -a OXIE16 | sed 's/ [^ ]* [^ ]*\\[\\([0-9]*\\)\\]: \\[OXIE16\\]/ [\\1]/' | grep -avE '\\] (VU main=|link: connected=|track meter: instances=)' | tail -n 500\n";
static void logs(struct client *c, int headonly) {
	static long long last = -1000;
	if (now() - last < 300) { fail(c, "503 Service Unavailable"); return; }
	last = now();
	char head[400], cors[200] = "", here[256];
	if (c->origin[0]) snprintf(cors, sizeof cors, "Access-Control-Allow-Origin: %s\r\nVary: Origin\r\n", c->origin);
	int n = snprintf(head, sizeof head, "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n%sConnection: close\r\n\r\n", cors);
	signal(SIGCHLD, SIG_IGN);                                // nobody waits for it
	pid_t p = fork();
	if (p < 0) { fail(c, "500 Internal Server Error"); return; }
	if (p) { drop(c); return; }
	struct timeval t = {10, 0};
	fcntl(c->fd, F_SETFL, 0);
	setsockopt(c->fd, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t);
	int z = open("/dev/null", O_RDWR);
	dup2(z, 0); dup2(c->fd, 1); dup2(z, 2);
	alarm(30);
	if (write(1, head, (size_t)n) != n || headonly) _exit(0);
	ssize_t k = readlink("/proc/self/exe", here, sizeof here - 1);
	here[k > 0 ? k : 0] = 0;
	char *e = strrchr(here, '/'), version[32], pid[12];
	if (e) *e = 0;
	int m = mpcpid();
	mpcversion(m, version, sizeof version);
	snprintf(pid, sizeof pid, "%d", m);
	signal(SIGCHLD, SIG_DFL);
	signal(SIGPIPE, SIG_DFL);
	setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1);
	execl("/bin/sh", "sh", "-c", LOGSH, "sh", here, version, pid, (char *)NULL);
	_exit(1);
}

static void request(struct client *c) {
	char method[8] = "", path[256] = "", host[128], origin[128];
	if (sscanf(c->req, "%7s %255s", method, path) != 2 || path[0] != '/') { fail(c, "400 Bad Request"); return; }
	int head = !strcmp(method, "HEAD");
	header(c->req, "Host", host, sizeof host);
	header(c->req, "Origin", origin, sizeof origin);
	if (!goodhost(host)) { fail(c, "403 Forbidden"); return; }
	int own = 0;
	if (goodorigin(origin)) { strcpy(c->origin, origin); own = 1; }
	else if (!origin[0]) own = 1;                             // not a web page of somebody else
	else if (!strncmp(origin, "http://", 7)) { header(c->req, "Host", host, sizeof host); own = !strcasecmp(origin + 7, host); }
	if (!strcmp(method, "OPTIONS") && c->origin[0]) { reply(c, "200 OK", "text/plain", "", 0, 0); return; }
	int hands = !strcmp(method, "POST") && !strcmp(path, "/api/do");
	if (hands || (!strcmp(method, "PUT") && filefor(path))) {
		c->file = hands ? NULL : filefor(path);
		char len[24];
		header(c->req, "Content-Length", len, sizeof len);
		long n = strtol(len, NULL, 10);
		if (!own) { fail(c, "403 Forbidden"); return; }
		if (n <= 0) { fail(c, "411 Length Required"); return; }
		if (n > (hands ? 2000 : FILEMAX)) { fail(c, "413 Content Too Large"); return; }
		if (!(c->body = malloc((size_t)n + 1))) { fail(c, "500 Internal Server Error"); return; }
		const char *b = strstr(c->req, "\r\n\r\n") + 4;
		long k = c->have - (b - c->req);
		c->want = n;
		c->got = k > n ? n : k;
		memcpy(c->body, b, (size_t)c->got);
		if (c->got == c->want) { if (c->file) store(c); else act(c); }
		return;
	}
	if (strcmp(method, "GET") && !head) { fail(c, "405 Method Not Allowed"); return; }
	path[strcspn(path, "?#")] = 0;
	if (!strcmp(path, "/api/info")) {
		static const char info[] = "{\"app\":\"oxie16\",\"api\":5}";
		reply(c, "200 OK", "application/json", info, sizeof info - 1, head);
	} else if (filefor(path)) {
		static char b[FILEMAX + 1];
		long n = readmap(filefor(path), b);
		if (n >= 0) reply(c, "200 OK", "application/json", b, (size_t)n, head); else fail(c, "404 Not Found");
	} else if (!strcmp(path, "/api/live")) {
		readlive();
		if (livelen) reply(c, "200 OK", "application/json", live, (size_t)livelen, head); else fail(c, "404 Not Found");
	} else if (!strcmp(path, "/api/ports")) ports(c, head);
	else if (!strcmp(path, "/api/templates")) templates(c, head);
	else if (!strcmp(path, "/api/log")) logs(c, head);
	else if (!strcmp(path, "/api/events") && !head) {
		char h[500], cors[200] = "";
		if (c->origin[0]) snprintf(cors, sizeof cors, "Access-Control-Allow-Origin: %s\r\nVary: Origin\r\n", c->origin);
		int n = snprintf(h, sizeof h, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n%sConnection: close\r\n\r\nretry: 1000\n\n", cors);
		c->stream = 1;
		put(c, h, (size_t)n, NULL, 0);
	} else file(c, path + 1, head);
}

static void input(struct client *c) {
	char junk[512];
	if (c->body && !c->closing) {
		ssize_t n = recv(c->fd, c->body + c->got, (size_t)(c->want - c->got), MSG_DONTWAIT);
		if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) { drop(c); return; }
		if (n > 0) { c->got += n; c->since = now(); }
		if (c->got == c->want) { if (c->file) store(c); else act(c); }
		return;
	}
	ssize_t n = c->stream || c->closing ? recv(c->fd, junk, sizeof junk, MSG_DONTWAIT) : recv(c->fd, c->req + c->have, (size_t)(REQMAX - 1 - c->have), MSG_DONTWAIT);
	if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) { drop(c); return; }
	if (n < 0 || c->stream || c->closing) return;
	c->have += (int)n;
	c->req[c->have] = 0;
	if (strstr(c->req, "\r\n\r\n")) request(c);
	else if (c->have >= REQMAX - 1) fail(c, "431 Request Header Fields Too Large");
}

static void closefds(void) {    // the MPC app's audio and MIDI devices came along: let go of them
	DIR *d = opendir("/proc/self/fd");
	if (!d) { for (int i = 3; i < 4096; i++) close(i); return; }
	int list[4096], n = 0;
	for (struct dirent *e; (e = readdir(d)) && n < 4096;) if (atoi(e->d_name) > 2 && atoi(e->d_name) != dirfd(d)) list[n++] = atoi(e->d_name);
	closedir(d);
	while (n) close(list[--n]);
}

int main(int argc, char **argv) {
	int port = 8616, fg = 0;
	for (int o; (o = getopt(argc, argv, "p:d:m:w:s:f")) != -1;) {
		if (o == 'p') port = atoi(optarg);
		else if (o == 'd') dir = optarg;
		else if (o == 'm') data = optarg;
		else if (o == 'w') root = optarg;
		else if (o == 's') seq = optarg;
		else if (o == 'f') fg = 1;
		else return 2;
	}
	closefds();
	// started from the MPC's timer thread: give back its priority and its signal settings
	struct sched_param sp = {0};
	sched_setscheduler(0, SCHED_OTHER, &sp);
	setpriority(PRIO_PROCESS, 0, 10);
	sigset_t none;
	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, NULL);
	for (int s = 1; s < 32; s++) signal(s, SIG_DFL);
	signal(SIGPIPE, SIG_IGN);

	int one = 1, off = 0, ls = socket(AF_INET6, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0), bad;
	if (ls >= 0) {
		struct sockaddr_in6 a = {.sin6_family = AF_INET6, .sin6_port = htons((unsigned short)port)};
		setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
		setsockopt(ls, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
		bad = bind(ls, (struct sockaddr *)&a, sizeof a);
	} else bad = 1;
	if (bad && !(ls >= 0 && errno == EADDRINUSE)) {          // no IPv6 here
		struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((unsigned short)port)};
		if (ls >= 0) close(ls);
		ls = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
		setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
		bad = bind(ls, (struct sockaddr *)&a, sizeof a);
	}
	if (bad || listen(ls, 16)) {
		int e = errno;
		fprintf(stderr, "[OXIE16] web server: port %d: %s\n", port, strerror(e));
		return e == EADDRINUSE ? 3 : 4;                       // 3 = one is already running
	}
	if (!fg) {
		pid_t p = fork();
		if (p < 0) return 5;
		if (p) return 0;                                      // the bridge waits for this exit, a moment
		setsid();
		int z = open("/dev/null", O_RDWR);                     // stderr stays: it is the journal
		if (z >= 0) { dup2(z, 0); dup2(z, 1); if (z > 2) close(z); }
	}
	if (chdir("/")) {}
	fprintf(stderr, "[OXIE16] web server: listening on port %d\n", port);
	for (int i = 0; i < MAXC; i++) C[i].fd = -1;
	mkdir(dir, 0755);
	watch(0);

	long long beat = 0;
	left = now() - 2000;
	todo();                                                  // one from before is not meant any more
	for (;;) {
		struct pollfd p[MAXC + 1] = {{ls, POLLIN, 0}};
		int who[MAXC + 1], n = 1, streams = 0;
		for (int i = 0; i < MAXC; i++) {
			if (C[i].fd < 0) continue;
			streams += C[i].stream;
			who[n] = i;
			p[n++] = (struct pollfd){C[i].fd, (short)(POLLIN | (C[i].len ? POLLOUT : 0)), 0};
		}
		watch(streams > 0);
		int busy = todo();
		if (poll(p, (nfds_t)n, busy ? 8 : streams ? 40 : n > 1 ? 1000 : -1) < 0 && errno != EINTR) return 6;
		long long t = now();
		for (int k = 1; k < n; k++) {
			struct client *c = &C[who[k]];
			if (p[k].revents & (POLLERR | POLLNVAL)) { drop(c); continue; }
			if (p[k].revents & POLLOUT) flush(c);
			if (c->fd >= 0 && p[k].revents & (POLLIN | POLLHUP)) {
				int was = c->stream;
				input(c);
				if (c->fd >= 0 && c->stream && !was) { readlive(); event(c); }
			}
			if (c->fd >= 0 && t - c->since > (c->stream ? 30000 : 10000)) drop(c);   // gone without a word
		}
		if (p[0].revents & POLLIN) {
			int fd = accept4(ls, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK), i = 0;
			while (i < MAXC && C[i].fd >= 0) i++;
			if (fd >= 0 && i == MAXC) close(fd);
			else if (fd >= 0) { setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); C[i].fd = fd; C[i].since = t; }
		}
		if (streams && readlive()) for (int i = 0; i < MAXC; i++) if (C[i].fd >= 0) event(&C[i]);
		if (t - beat > 5000) {                                // finds out about readers that vanished
			beat = t;
			for (int i = 0; i < MAXC; i++) if (C[i].fd >= 0 && C[i].stream && !C[i].len) put(&C[i], ":\n\n", 3, NULL, 0);
		}
	}
}
