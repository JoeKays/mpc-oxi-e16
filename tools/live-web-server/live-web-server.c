// live-web-server.c -- a small web server on the MPC for the pages of controller scripts and add-ins.
//
// A program of its own, not a library in the MPC app: whatever happens here, the project keeps running. The MPC starts
// it (starter.c), or a script does with live-web-server.lua. It lives in the control group of the MPC service, so it ends with it; a second copy finds the port taken and
// leaves, so every script that needs it just starts it.
//
// An add-in folder with a web.conf (/data/mpc-addins/<id>/web.conf) is an app here, its page is /<id>/. README.md next to this
// file describes web.conf, the way to the script and back, and live-web-server.lua.
//
//   GET /                      the page of the only app, or a list
//   GET /api/info              {"app":"live-web-server","api":1,"apps":[{"id":"...","name":"..."}]}
//   GET /api/ports             the MIDI ports of the connected devices, by the number the MPC uses for them
//   GET /<id>/<file>           .html, .js, .css, pictures and fonts from the folder of the app; index.html without a name
//   GET /<id>/api/info         {"app":"<id>","api":1}
//   GET /<id>/api/ports        as /api/ports; behind MPC Gateway only addresses under /<id>/ get here
//   GET /<id>/api/live         the last picture the script sent, once
//   GET /<id>/api/events       the same as a stream (server-sent events), up to 25 a second
//   POST /<id>/api/do          lines for the script, see "hands"
//   GET, PUT /<id>/api/file/<name>  a file named in web.conf; its ETag is "<size>:<FNV-1a>", what live-library.lua calls the signature.
//                              PUT keeps the one before as .bak. If-Match: only if nobody else changed it, If-None-Match: * only if
//                              there is none; otherwise 412
//   GET /<id>/api/dir/<name>   names of files, as web.conf says: ["a.xtd",...]
//   GET /<id>/api/log          what is installed (compared with build.txt of the app) and its messages in the journal
//
// The picture is /dev/shm/live-web-server/<id>/live.json, written by the script while <...>/watch exists; that file is there exactly
// while somebody looks at the stream.
//
// Web pages may use the API only if this server sent them or if they come from the reader's own computer (http://localhost).
//
// or through MPC Gateway (a password and HTTPS in front of the add-ins) from its own address.
//
// live-web-server.conf next to the program: bind=0.0.0.0 (everybody in the network) or bind=127.0.0.1 (only the MPC itself).
//
//   live-web-server [-p port] [-b address] [-d dir] [-a folder] [-s file] [-f]
//     -b  instead of live-web-server.conf
//     -d  the folder of the pictures, /dev/shm/live-web-server
//     -a  the folder of the add-ins, /data/mpc-addins
//     -s  the list of MIDI ports (tests)
//     -f  stay in the foreground
//   For live-web-server.lua, which asks on the MPC who may open the pages:
//     -q  is the question open? Ends with 10 = yes, and it is yours: nobody else gets a 10 until the MPC starts again; 0 = no
//     -n  the answer is no: "asked=1" in live-web-server.conf, nobody asks again
//     -o  the answer is yes: bind=0.0.0.0 too, and this copy takes the place of the running one. <dir>/address has the addresses of the MPC
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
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

#define MAXC 24
#define LIVEMAX 32768
#define REQMAX 4096
#define FILEMAX 65536           // what livelib can read
#define MAXAPPS 16
#define MAXQ 96                 // lines that wait for a script
#define TAKE 12                 // lines it gets at once

struct entry { char name[32], path[256], more[64]; };       // a file (more = text that has to be in it) or a list (more = how the names begin)
struct line { char kind, key[24], text[64]; long n; };
struct app {
	char id[40], name[64], log[32], hide[200], plugin[100], moved[40];
	struct entry files[8], dirs[4];
	int nfiles, ndirs;
	struct stat conf;
	char live[LIVEMAX + 1];
	int livelen, watching;
	struct stat livest;
	struct line q[MAXQ];
	int nq;
	long long left;         // when <dir>/do was written, 0 = it is taken
};
static struct app *A[MAXAPPS];

struct client {
	int fd;                 // -1 = free
	int stream;             // reads /api/events
	char req[REQMAX];
	int have;
	char origin[128];
	int local;              // comes from the MPC itself, so MPC Gateway may be in front
	char *body;             // of a PUT, malloc'd
	long want, got;
	struct app *app;
	const struct entry *file;   // where the body of a PUT goes, NULL: it is for the script
	char *out;              // what is still to be sent, malloc'd
	size_t len, off;
	int closing;            // close once out is empty
	long long since;        // last sign of life, ms
};
static struct client C[MAXC];
static const char *dir = "/dev/shm/live-web-server", *addins = "/data/mpc-addins";
static char etag[48];           // goes out with the next reply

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

static int readlive(struct app *a) {     // 1 = there is a new picture
	char name[256];
	struct stat s;
	snprintf(name, sizeof name, "%s/%s/live.json", dir, a->id);
	int fd = open(name, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return 0;
	if (fstat(fd, &s) || (s.st_ino == a->livest.st_ino && s.st_mtim.tv_sec == a->livest.st_mtim.tv_sec && s.st_mtim.tv_nsec == a->livest.st_mtim.tv_nsec)) { close(fd); return 0; }
	ssize_t n = read(fd, a->live, LIVEMAX);
	close(fd);
	if (n <= 0) return 0;
	a->livest = s;
	a->livelen = (int)n;
	for (int i = 0; i < a->livelen; i++) if ((unsigned char)a->live[i] < 32) a->live[i] = ' ';   // one event = one line
	a->live[a->livelen] = 0;
	return 1;
}

static void event(struct client *c) {   // a slow reader skips pictures, it never gets a queue of old ones
	if (!c->stream || c->len || !c->app->livelen) return;
	static char buf[LIVEMAX + 16];
	int n = snprintf(buf, sizeof buf, "data: %s\n\n", c->app->live);
	put(c, buf, (size_t)n, NULL, 0);
}

static void watch(struct app *a, int on) {
	char name[256];
	if (on == a->watching) return;
	a->watching = on;
	snprintf(name, sizeof name, "%s/%s", dir, a->id);
	mkdir(dir, 0755);
	mkdir(name, 0755);
	snprintf(name, sizeof name, "%s/%s/watch", dir, a->id);
	if (!on) { unlink(name); return; }
	int fd = open(name, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd >= 0) close(fd); else a->watching = -1;
}

// ---- the apps
static char *trim(char *s) {
	while (isspace((unsigned char)*s)) s++;
	for (char *e = s + strlen(s); e > s && isspace((unsigned char)e[-1]);) *--e = 0;
	return s;
}
static int plain(const char *s, size_t max) {    // a name that can stand in an address, a path and a shell pattern
	size_t n = strlen(s);
	return n && n < max && s[0] != '.' && strspn(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") == n;
}
static void entry(struct entry *e, int *n, int max, const char *name, char *value) {    // <path> | <more>
	char *bar = strrchr(value, '|');
	if (bar) *bar++ = 0;
	value = trim(value);
	if (*n >= max || !plain(name, sizeof e->name) || value[0] != '/' || strlen(value) >= sizeof e->path) return;
	snprintf(e[*n].name, sizeof e->name, "%s", name);
	snprintf(e[*n].path, sizeof e->path, "%s", value);
	snprintf(e[*n].more, sizeof e->more, "%s", bar ? trim(bar) : "");
	++*n;
}
static void drop_script(struct app *a);
// The app of a folder, NULL if it is none. web.conf is read again when it changed.
static struct app *getapp(const char *id) {
	char name[512], l[600];
	struct stat s;
	int i = 0;
	if (!plain(id, sizeof A[0]->id) || !strcmp(id, "api")) return NULL;
	while (i < MAXAPPS && A[i] && strcmp(A[i]->id, id)) i++;
	snprintf(name, sizeof name, "%s/%s/web.conf", addins, id);
	if (i == MAXAPPS || stat(name, &s) || !S_ISREG(s.st_mode)) return NULL;
	struct app *a = A[i];
	if (a && a->conf.st_ino == s.st_ino && a->conf.st_size == s.st_size && a->conf.st_mtim.tv_sec == s.st_mtim.tv_sec && a->conf.st_mtim.tv_nsec == s.st_mtim.tv_nsec) return a;
	FILE *f = fopen(name, "re");
	if (!f) return NULL;
	if (!a) {
		if (!(a = calloc(1, sizeof *a))) { fclose(f); return NULL; }
		snprintf(a->id, sizeof a->id, "%s", id);
		a->watching = -1;
		A[i] = a;
		watch(a, 0);
		drop_script(a);                      // what is left from before is not meant any more
	}
	for (int k = 0; k < MAXC; k++) if (C[k].fd >= 0 && C[k].app == a && C[k].file) drop(&C[k]);   // it points into the old list
	a->conf = s;
	a->nfiles = a->ndirs = 0;
	snprintf(a->name, sizeof a->name, "%s", id);
	a->log[0] = a->hide[0] = a->plugin[0] = a->moved[0] = 0;
	while (fgets(l, sizeof l, f)) {
		char *v = strchr(l, '='), *k = trim(l);
		if (*k == '#' || !v) continue;
		*v++ = 0;
		k = trim(k);
		v = trim(v);
		if (!strcmp(k, "name")) snprintf(a->name, sizeof a->name, "%.63s", v);
		else if (!strcmp(k, "log") && plain(v, sizeof a->log)) strcpy(a->log, v);
		else if (!strcmp(k, "moved") && plain(v, sizeof a->moved) && strcmp(v, id)) strcpy(a->moved, v);
		else if (!strcmp(k, "hide")) snprintf(a->hide, sizeof a->hide, "%.199s", v);
		else if (!strcmp(k, "plugin")) snprintf(a->plugin, sizeof a->plugin, "%.99s", v);
		else if (!strncmp(k, "file ", 5)) entry(a->files, &a->nfiles, 8, trim(k + 5), v);
		else if (!strncmp(k, "dir ", 4)) entry(a->dirs, &a->ndirs, 4, trim(k + 4), v);
	}
	fclose(f);
	return a;
}
static int byname(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }
// the names in a folder that begin like this, sorted, malloc'd -> how many
static int names(const char *folder, const char *begin, char **out, int max) {
	DIR *d = opendir(folder);
	int n = 0;
	for (struct dirent *e; d && n < max && (e = readdir(d));)
		if (e->d_name[0] != '.' && !strncmp(e->d_name, begin, strlen(begin)) && (out[n] = strdup(e->d_name))) n++;
	if (d) closedir(d);
	qsort(out, (size_t)n, sizeof *out, byname);
	return n;
}
static int apps(struct app **out) {      // all that are installed now, without those that moved
	char *n[200];
	int k = 0, all = names(addins, "", n, 200);
	for (int i = 0; i < all; i++) {
		struct app *a = k < MAXAPPS ? getapp(n[i]) : NULL;
		if (a && !a->moved[0]) out[k++] = a;
		free(n[i]);
	}
	return k;
}
// text for JSON or HTML
static size_t quote(char *out, size_t max, const char *s, int html) {
	size_t n = 0;
	for (; *s && n + 8 < max; s++) {
		if (strchr("\"\\<>&", *s) || (unsigned char)*s < 32) n += (size_t)snprintf(out + n, max - n, html ? "&#%d;" : "\\u%04x", (unsigned char)*s);
		else out[n++] = *s;
	}
	out[n] = 0;
	return n;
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
static int loopback(const struct sockaddr_storage *s) {
	const struct sockaddr_in6 *six = (const struct sockaddr_in6 *)s;
	if (s->ss_family == AF_INET) return ntohl(((const struct sockaddr_in *)s)->sin_addr.s_addr) >> 24 == 127;
	return s->ss_family == AF_INET6 && (IN6_IS_ADDR_LOOPBACK(&six->sin6_addr) || (IN6_IS_ADDR_V4MAPPED(&six->sin6_addr) && six->sin6_addr.s6_addr[12] == 127));
}
static int goodorigin(const char *o) {
	const char *ok[] = {"http://localhost", "http://127.0.0.1"};
	for (int i = 0; i < 2; i++) {
		size_t k = strlen(ok[i]);
		if (!strncmp(o, ok[i], k) && (o[k] == 0 || (o[k] == ':' && strspn(o + k + 1, "0123456789") == strlen(o + k + 1)))) return 1;
	}
	return 0;
}

static const char *typeof_(const char *n) {      // NULL = nothing for a browser
	static const char *t[][2] = { { ".html", "text/html; charset=utf-8" }, { ".js", "text/javascript; charset=utf-8" }, { ".css", "text/css; charset=utf-8" },
		{ ".svg", "image/svg+xml" }, { ".png", "image/png" }, { ".jpg", "image/jpeg" }, { ".ico", "image/x-icon" }, { ".woff2", "font/woff2" },
		{ ".webmanifest", "application/manifest+json" } };
	const char *e = strrchr(n, '.');
	for (size_t i = 0; e && i < sizeof t / sizeof *t; i++) if (!strcmp(e, t[i][0])) return t[i][1];
	return NULL;
}
static void file(struct client *c, const char *name, int headonly) {
	char p[512];
	struct stat s;
	if (!*name) name = "index.html";
	snprintf(p, sizeof p, "%s/%s/%s", addins, c->app->id, name);
	int fd = plain(name, 100) && typeof_(name) ? open(p, O_RDONLY | O_CLOEXEC) : -1;
	if (fd < 0 || fstat(fd, &s) || !S_ISREG(s.st_mode) || s.st_size > 4 << 20) { if (fd >= 0) close(fd); fail(c, "404 Not Found"); return; }
	char *b = malloc((size_t)s.st_size + 1);
	ssize_t n = b ? read(fd, b, (size_t)s.st_size) : -1;
	close(fd);
	if (n < 0) fail(c, "500 Internal Server Error"); else reply(c, "200 OK", typeof_(name), b, (size_t)n, headonly);
	free(b);
}
static void moved(struct client *c, const char *to) {     // the browser keeps the #part of the address
	char head[600];
	int n = snprintf(head, sizeof head, "HTTP/1.1 302 Found\r\nLocation: %s\r\nContent-Length: 0\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n", to);
	c->closing = 1;
	put(c, head, (size_t)n, NULL, 0);
}
static void list(struct client *c, int html, int headonly) {
	static char b[8000];
	struct app *a[MAXAPPS];
	char t[400];
	int k = apps(a);
	if (html && k == 1) { snprintf(t, sizeof t, "/%s/", a[0]->id); moved(c, t); return; }
	int n = snprintf(b, sizeof b, "%s", html ? "<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content='width=device-width'><title>MPC</title>"
		"<style>body{font:18px system-ui;background:#16181d;color:#e8eaf0;max-width:32em;margin:3em auto;padding:0 1em}a{display:block;margin:.6em 0;padding:1em;"
		"border-radius:8px;background:#252932;color:inherit;text-decoration:none}a:hover{background:#323845}</style><h1>On this MPC</h1>" : "{\"app\":\"live-web-server\",\"api\":1,\"apps\":[");
	if (html && !k) n += snprintf(b + n, sizeof b - (size_t)n, "<p>No app with a page is installed.");
	for (int i = 0; i < k; i++) {
		quote(t, sizeof t, a[i]->name, html);
		n += snprintf(b + n, sizeof b - (size_t)n, html ? "<a href='/%s/'>%s</a>" : "%s{\"id\":\"%s\",\"name\":\"%s\"}", html ? a[i]->id : i ? "," : "", html ? t : a[i]->id, t);
	}
	if (!html) n += snprintf(b + n, sizeof b - (size_t)n, "]}");
	reply(c, "200 OK", html ? "text/html; charset=utf-8" : "application/json", b, (size_t)n, headonly);
}

// ---- files of an app
static const struct entry *find(const struct entry *e, int n, const char *name) {
	for (int i = 0; i < n; i++) if (!strcmp(e[i].name, name)) return e + i;
	return NULL;
}
static long readfile(const char *name, char *b) {  // -> size, -1 = no such file; sets etag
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
	char match[64], none[8], tmp[310], bak[310];
	const char *name = c->file->path;
	header(c->req, "If-Match", match, sizeof match);
	header(c->req, "If-None-Match", none, sizeof none);
	c->body[c->got] = 0;
	if (c->body[0] != '{' || (long)strlen(c->body) != c->got || !strstr(c->body, c->file->more)) { fail(c, "400 Bad Request"); return; }
	long n = readfile(name, old);
	if ((match[0] && strcmp(match, etag)) || (none[0] == '*' && n >= 0)) { fail(c, "412 Precondition Failed"); return; }
	snprintf(tmp, sizeof tmp, "%s.new", name);
	snprintf(bak, sizeof bak, "%s.bak", name);
	if ((n > 0 && (n != c->got || memcmp(old, c->body, (size_t)n)) && !writeall(bak, old, n)) || !writeall(tmp, c->body, c->got) || rename(tmp, name)) {
		fprintf(stderr, "[live-web-server]: %s not written: %s\n", name, strerror(errno));
		unlink(tmp);
		etag[0] = 0;
		fail(c, "507 Insufficient Storage");
		return;
	}
	readfile(name, old);
	reply(c, "200 OK", "text/plain", "saved", 5, 0);
}

// ---- hands: lines from the page for the script, collected here until it has taken the last ones. A line begins with
//   +<key> <number>   numbers of one key add up (a knob that is turned)
//   =<key> <text>     only the newest of a key counts (a fader), in the place of the first
//   !<text>           nothing is left out (a button)
// <dir>/<id>/do has up to TAKE of them, in this order; the script deletes it.
static void drop_script(struct app *a) {
	char name[256];
	snprintf(name, sizeof name, "%s/%s/do", dir, a->id);
	unlink(name);
	a->nq = 0;
	a->left = 0;
}
static int todo(struct app *a) {         // 1 = something waits
	char name[256], tmp[260], b[TAKE * 100];
	int n = 0, k = 0;
	if (!a->left && !a->nq) return 0;
	snprintf(name, sizeof name, "%s/%s/do", dir, a->id);
	if (a->left && access(name, F_OK)) a->left = 0;
	if (a->left && now() - a->left > 1000) { drop_script(a); return 0; }    // nobody takes it (no script running): better lost than late
	if (a->left || !a->nq) return a->left || a->nq;
	for (; k < a->nq && k < TAKE; k++) {
		struct line *l = &a->q[k];
		if (l->kind == '+') n += snprintf(b + n, sizeof b - (size_t)n, "+%s %ld\n", l->key, l->n);
		else if (l->kind == '=') n += snprintf(b + n, sizeof b - (size_t)n, "=%s %s\n", l->key, l->text);
		else n += snprintf(b + n, sizeof b - (size_t)n, "!%s\n", l->text);
	}
	snprintf(tmp, sizeof tmp, "%s.new", name);
	int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0) return 0;
	int ok = write(fd, b, (size_t)n) == n;
	close(fd);
	if (!ok || rename(tmp, name)) return 1;
	a->left = now();
	a->nq -= k;
	memmove(a->q, a->q + k, (size_t)a->nq * sizeof *a->q);
	return 1;
}
static void act(struct client *c) {
	struct app *a = c->app;
	c->body[c->got] = 0;
	for (char *p = c->body, *next; p && *p; p = next) {
		if ((next = strchr(p, '\n'))) *next++ = 0;
		struct line l = { .kind = *p };
		int bad = 0, i = 0;
		for (char *q = p; *q; q++) bad |= (unsigned char)*q < 32;
		if (bad) continue;
		if (l.kind == '!') { if (!p[1] || strlen(p + 1) >= sizeof l.text) continue; strcpy(l.text, p + 1); i = a->nq; }
		else if (l.kind == '+' || l.kind == '=') {
			char *v = strchr(++p, ' '), *end;
			if (!v || v == p || v - p >= (long)sizeof l.key || strlen(v + 1) >= sizeof l.text) continue;
			memcpy(l.key, p, (size_t)(v - p));
			strcpy(l.text, v + 1);
			if (l.kind == '+' && ((l.n = strtol(l.text, &end, 10)) < -100000 || l.n > 100000 || end == l.text || *end)) continue;
			while (i < a->nq && (a->q[i].kind != l.kind || strcmp(a->q[i].key, l.key))) i++;
			if (i < a->nq && l.kind == '+') l.n = l.n + a->q[i].n < -100000 ? -100000 : l.n + a->q[i].n > 100000 ? 100000 : l.n + a->q[i].n;
		} else continue;
		if (i == MAXQ) continue;
		if (i == a->nq) a->nq++;
		a->q[i] = l;
	}
	todo(a);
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

static void folder(struct client *c, const struct entry *e, int head) {
	static char b[16384];
	char *f[200];
	int k = names(e->path, e->more, f, 200);
	size_t n = 1;
	b[0] = '[';
	for (int i = 0; i < k; i++) {
		char t[300];
		quote(t, sizeof t, f[i], 0);
		if (n < sizeof b - 400) n += (size_t)snprintf(b + n, sizeof b - n, "%s\"%s\"", n > 1 ? "," : "", t);
		free(f[i]);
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
static const char LOGSH[] =     // $1 folder of the app, $2 version of the MPC, $3 its process, $4 name, $5 mark in the journal, $6 lines to leave out, $7 plugin folder
	"b=\"$1/build.txt\"\n"
	"if [ -f \"$b\" ]; then echo \"$4 $(head -n 1 \"$b\")\"\n"
	"else echo \"$4: no build.txt, installed by hand\"; fi\n"
	"echo \"MPC software $2\"\n"
	"[ -f \"$b\" ] && tail -n +2 \"$b\" | while read -r h f; do\n"
	"  if [ ! -f \"$f\" ]; then echo \"MISSING   $f\"\n"
	"  else n=$(sha256sum \"$f\"); if [ \"${n%% *}\" = \"$h\" ]; then echo \"ok        $f\"; else echo \"DIFFERENT $f (not from this package)\"; fi; fi\n"
	"done\n"
	"[ \"$3\" != 0 ] && grep -F -e \"$1/\" -e \"${7:-$1/}\" \"/proc/$3/maps\" 2>/dev/null | grep '(deleted)' | sed 's/^[^/]*//' | sort -u | while read -r l; do echo \"OLD VERSION STILL LOADED, restart the MPC: $l\"; done\n"
	"[ -n \"$7\" ] && for f in /media/*/'VST2 Plugins'/\"$7\"; do [ -d \"$f\" ] && echo \"SECOND COPY of the plugin: $f\"; done\n"
	"echo \"now: $(date '+%b %d %H:%M:%S')\"\n"
	"echo '--- log'\n"
	"[ -n \"$5\" ] && journalctl -u acvs -b --no-pager 2>&1 | grep -aF -e \"$5\" -e '[live-web-server]' | sed \"s/ [^ ]* [^ ]*\\[\\([0-9]*\\)\\]: \\[$5\\]/ [\\1]/\" | grep -avE \"${6:-^$}\" | tail -n 500\n";
static void logs(struct client *c, int headonly) {
	static long long last = -1000;
	if (now() - last < 300) { fail(c, "503 Service Unavailable"); return; }
	last = now();
	char head[400], cors[200] = "", here[300];
	const struct app *a = c->app;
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
	char version[32], pid[12];
	snprintf(here, sizeof here, "%s/%s", addins, a->id);
	int m = mpcpid();
	mpcversion(m, version, sizeof version);
	snprintf(pid, sizeof pid, "%d", m);
	signal(SIGCHLD, SIG_DFL);
	signal(SIGPIPE, SIG_DFL);
	setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1);
	execl("/bin/sh", "sh", "-c", LOGSH, "sh", here, version, pid, a->name, a->log, a->hide, a->plugin, (char *)NULL);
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
	else if (!strncmp(origin, "https://", 8)) {               // MPC Gateway: it asks for the password and says how the browser called it
		char proto[16];
		header(c->req, "X-Forwarded-Proto", proto, sizeof proto);
		header(c->req, "X-Forwarded-Host", host, sizeof host);
		own = c->local && !strcmp(proto, "https") && !strcasecmp(origin + 8, host) && goodhost(host);
	} else if (!strncmp(origin, "http://", 7)) { header(c->req, "Host", host, sizeof host); own = !strcasecmp(origin + 7, host); }
	if (!strcmp(method, "OPTIONS") && c->origin[0]) { reply(c, "200 OK", "text/plain", "", 0, 0); return; }
	path[strcspn(path, "?#")] = 0;
	char *in = strchr(path + 1, '/');                         // /<id>/<in>
	if (in) *in++ = 0;
	c->app = getapp(path + 1);
	if (c->app && c->app->moved[0]) {                         // old links and bookmarks
		char to[320];
		snprintf(to, sizeof to, "/%s/%s", c->app->moved, in ? in : "");
		if (head || !strcmp(method, "GET")) moved(c, to); else fail(c, "404 Not Found");
		return;
	}
	int api = in && !strncmp(in, "api/", 4);
	const struct entry *stored = c->app && api && !strncmp(in, "api/file/", 9) ? find(c->app->files, c->app->nfiles, in + 9) : NULL;
	int hands = c->app && api && !strcmp(method, "POST") && !strcmp(in, "api/do");
	if (hands || (stored && !strcmp(method, "PUT"))) {
		c->file = hands ? NULL : stored;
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
	if (!c->app) {
		if (!path[1] && !in) list(c, 1, head);
		else if (in && !strcmp(path, "/api") && !strcmp(in, "info")) list(c, 0, head);
		else if (in && !strcmp(path, "/api") && !strcmp(in, "ports")) ports(c, head);
		else fail(c, "404 Not Found");
	} else if (!in) {
		char to[64];
		snprintf(to, sizeof to, "/%s/", c->app->id);
		moved(c, to);
	} else if (!api) file(c, in, head);
	else if (!strcmp(in += 4, "info")) {
		char b[100];
		reply(c, "200 OK", "application/json", b, (size_t)snprintf(b, sizeof b, "{\"app\":\"%s\",\"api\":1}", c->app->id), head);
	} else if (stored) {
		static char b[FILEMAX + 1];
		long n = readfile(stored->path, b);
		if (n >= 0) reply(c, "200 OK", "application/json", b, (size_t)n, head); else fail(c, "404 Not Found");
	} else if (!strcmp(in, "live")) {
		readlive(c->app);
		if (c->app->livelen) reply(c, "200 OK", "application/json", c->app->live, (size_t)c->app->livelen, head); else fail(c, "404 Not Found");
	} else if (!strncmp(in, "dir/", 4) && find(c->app->dirs, c->app->ndirs, in + 4)) folder(c, find(c->app->dirs, c->app->ndirs, in + 4), head);
	else if (!strcmp(in, "log")) logs(c, head);
	else if (!strcmp(in, "ports")) ports(c, head);
	else if (!strcmp(in, "events") && !head) {
		char h[500], cors[200] = "";
		if (c->origin[0]) snprintf(cors, sizeof cors, "Access-Control-Allow-Origin: %s\r\nVary: Origin\r\n", c->origin);
		int n = snprintf(h, sizeof h, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n%sConnection: close\r\n\r\nretry: 1000\n\n", cors);
		c->stream = 1;
		put(c, h, (size_t)n, NULL, 0);
	} else fail(c, "404 Not Found");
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

// bind= in live-web-server.conf next to the program. Without the file, or with a line nobody understands, only the MPC itself may in.
static int confname(char *name, size_t max) {
	ssize_t n = readlink("/proc/self/exe", name, max - 12);
	if (n <= 0) return 0;
	snprintf(name + n, max - (size_t)n, ".conf");
	return 1;
}
static int address(char *out, size_t max) {                  // -> has somebody answered the question? (asked=1)
	char name[512], l[200];
	int asked = 0;
	snprintf(out, max, "127.0.0.1");
	if (!confname(name, sizeof name)) return 0;
	FILE *f = fopen(name, "re");
	while (f && fgets(l, sizeof l, f)) {
		char *v = strchr(l, '=');
		if (!v) continue;
		*v++ = 0;
		if (!strcmp(trim(l), "bind")) snprintf(out, max, "%s", trim(v));
		else if (!strcmp(trim(l), "asked")) asked = atoi(v) > 0;
	}
	if (f) fclose(f);
	return asked;
}
static int answer(const char *at) {                          // into the settings, the rest of the file stays. at = NULL: bind stays too
	char name[512], tmp[520], l[200], k[200];
	int bound = !at, whole = 1;
	if (!confname(name, sizeof name)) return 0;
	snprintf(tmp, sizeof tmp, "%s.tmp", name);
	FILE *f = fopen(name, "re"), *o = fopen(tmp, "we");
	if (!o) { if (f) fclose(f); return 0; }
	while (f && fgets(l, sizeof l, f)) {
		snprintf(k, sizeof k, "%s", l);
		char *v = strchr(k, '=');
		if (v) *v = 0;
		const char *key = v && whole ? trim(k) : "";
		whole = strchr(l, '\n') != NULL;
		if (!strcmp(key, "asked")) continue;
		if (at && !strcmp(key, "bind")) { if (!bound) fprintf(o, "bind=%s\n", at); bound = 1; continue; }
		fputs(l, o);
		if (!whole && feof(f)) { fputc('\n', o); whole = 1; }
	}
	if (f) fclose(f);
	if (!bound) fprintf(o, "bind=%s\n", at);
	fprintf(o, "asked=1\n");
	int bad = ferror(o) || fflush(o) || fsync(fileno(o));
	if (fclose(o) || bad || rename(tmp, name)) { unlink(tmp); return 0; }
	return 1;
}
static int claim(void) {                                     // two scripts, one question: the first one gets it, once for every start of the MPC app
	char name[256];
	int was = 0;
	mkdir(dir, 0755);
	snprintf(name, sizeof name, "%s/asking", dir);
	FILE *f = fopen(name, "re");
	if (f) { if (fscanf(f, "%d", &was) != 1) was = 0; fclose(f); }
	if (was == (int)getppid() || !(f = fopen(name, "we"))) return 0;
	fprintf(f, "%d\n", (int)getppid());
	fclose(f);
	return 1;
}
static void replace(void) {                                  // ends the copy that runs, this one takes over
	char me[300], p[280], n[300];
	pid_t old[16];
	int k = 0;
	ssize_t len = readlink("/proc/self/exe", me, sizeof me - 1);
	DIR *d = len > 0 ? opendir("/proc") : NULL;
	if (!d) return;
	me[len] = 0;
	for (struct dirent *e; k < 16 && (e = readdir(d));) {
		pid_t pid = atoi(e->d_name);
		if (pid < 1 || pid == getpid()) continue;
		snprintf(p, sizeof p, "/proc/%s/exe", e->d_name);
		ssize_t m = readlink(p, n, sizeof n - 1);
		if (m < len) continue;
		n[m] = 0;
		if (!strncmp(n, me, (size_t)len) && (!n[len] || !strcmp(n + len, " (deleted)")) && !kill(pid, SIGTERM)) old[k++] = pid;
	}
	closedir(d);
	for (int i = 0; i < 100; i++) {
		int left = 0;
		for (int j = 0; j < k; j++) left += !kill(old[j], 0);
		if (!left) return;
		usleep(10000);
	}
}
static void addresses(void) {                                // of the MPC in the network, one per line, and its name at the end
	char name[256], t[INET_ADDRSTRLEN], host[65] = "";
	struct ifaddrs *all;
	mkdir(dir, 0755);
	snprintf(name, sizeof name, "%s/address", dir);
	FILE *f = fopen(name, "we");
	if (!f) return;
	if (!getifaddrs(&all)) {
		for (struct ifaddrs *a = all; a; a = a->ifa_next)
			if (a->ifa_addr && a->ifa_addr->sa_family == AF_INET && (a->ifa_flags & IFF_RUNNING) && !(a->ifa_flags & IFF_LOOPBACK))
				fprintf(f, "%s\n", inet_ntop(AF_INET, &((struct sockaddr_in *)a->ifa_addr)->sin_addr, t, sizeof t));
		freeifaddrs(all);
	}
	if (!gethostname(host, sizeof host - 1) && host[0] && strncmp(host, "localhost", 9)) fprintf(f, "%s\n", host);
	fclose(f);
}

int main(int argc, char **argv) {
	char at[64];
	int asked = address(at, sizeof at), what = 0;
	int port = 8616, fg = 0;
	for (int o; (o = getopt(argc, argv, "p:b:d:a:s:fqno")) != -1;) {
		if (o == 'p') port = atoi(optarg);
		else if (o == 'b') snprintf(at, sizeof at, "%s", optarg);
		else if (o == 'd') dir = optarg;
		else if (o == 'a') addins = optarg;
		else if (o == 's') seq = optarg;
		else if (o == 'f') fg = 1;
		else if (o == 'q' || o == 'n' || o == 'o') what = o;
		else return 2;
	}
	if (what == 'q') return !asked && !strncmp(at, "127.", 4) && claim() ? 10 : 0;
	if (what == 'n') return answer(NULL) ? 0 : 1;
	closefds();
	if (what == 'o') {
		snprintf(at, sizeof at, "0.0.0.0");
		if (!answer(at)) return 1;
		addresses();
		replace();
	}
	// started from the MPC's timer thread: give back its priority and its signal settings
	struct sched_param sp = {0};
	sched_setscheduler(0, SCHED_OTHER, &sp);
	setpriority(PRIO_PROCESS, 0, 10);
	sigset_t none;
	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, NULL);
	for (int s = 1; s < 32; s++) signal(s, SIG_DFL);
	signal(SIGPIPE, SIG_IGN);

	struct in_addr ip;
	if (inet_pton(AF_INET, at, &ip) != 1) {
		fprintf(stderr, "[live-web-server]: bind=%s is no address, only the MPC itself can open the pages\n", at);
		snprintf(at, sizeof at, "127.0.0.1");
		inet_pton(AF_INET, at, &ip);
	}
	int one = 1, off = 0, ls = ip.s_addr ? -1 : socket(AF_INET6, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0), bad;
	if (ls >= 0) {
		struct sockaddr_in6 a = {.sin6_family = AF_INET6, .sin6_port = htons((unsigned short)port)};
		setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
		setsockopt(ls, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
		bad = bind(ls, (struct sockaddr *)&a, sizeof a);
	} else bad = 1;
	if (bad && !(ls >= 0 && errno == EADDRINUSE)) {          // one address, or no IPv6 here
		struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((unsigned short)port), .sin_addr = ip};
		if (ls >= 0) close(ls);
		ls = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
		setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
		bad = bind(ls, (struct sockaddr *)&a, sizeof a);
	}
	if (bad || listen(ls, 16)) {
		int e = errno;
		fprintf(stderr, "[live-web-server]: port %d: %s\n", port, strerror(e));
		return e == EADDRINUSE ? 3 : 4;                       // 3 = one is already running
	}
	if (!fg) {
		pid_t p = fork();
		if (p < 0) return 5;
		if (p) return 0;                                      // the script waits for this exit, a moment
		setsid();
		int z = open("/dev/null", O_RDWR);                     // stderr stays: it is the journal
		if (z >= 0) { dup2(z, 0); dup2(z, 1); if (z > 2) close(z); }
	}
	if (chdir("/")) {}
	fprintf(stderr, "[live-web-server]: listening on port %d%s\n", port, ip.s_addr ? ", not for the whole network (bind in live-web-server.conf)" : "");
	for (int i = 0; i < MAXC; i++) C[i].fd = -1;
	mkdir(dir, 0755);
	struct app *found[MAXAPPS];
	apps(found);                                             // clears what is left from before

	long long beat = 0;
	for (;;) {
		struct pollfd p[MAXC + 1] = {{ls, POLLIN, 0}};
		int who[MAXC + 1], n = 1, streams = 0, busy = 0;
		for (int i = 0; i < MAXC; i++) {
			if (C[i].fd < 0) continue;
			streams += C[i].stream;
			who[n] = i;
			p[n++] = (struct pollfd){C[i].fd, (short)(POLLIN | (C[i].len ? POLLOUT : 0)), 0};
		}
		for (int i = 0; i < MAXAPPS && A[i]; i++) {
			int look = 0;
			for (int k = 0; k < MAXC; k++) look |= C[k].fd >= 0 && C[k].stream && C[k].app == A[i];
			watch(A[i], look);
			busy |= todo(A[i]);
		}
		if (poll(p, (nfds_t)n, busy ? 8 : streams ? 40 : n > 1 ? 1000 : -1) < 0 && errno != EINTR) return 6;
		long long t = now();
		for (int k = 1; k < n; k++) {
			struct client *c = &C[who[k]];
			if (p[k].revents & (POLLERR | POLLNVAL)) { drop(c); continue; }
			if (p[k].revents & POLLOUT) flush(c);
			if (c->fd >= 0 && p[k].revents & (POLLIN | POLLHUP)) {
				int was = c->stream;
				input(c);
				if (c->fd >= 0 && c->stream && !was) { readlive(c->app); event(c); }
			}
			if (c->fd >= 0 && t - c->since > (c->stream ? 30000 : 10000)) drop(c);   // gone without a word
		}
		if (p[0].revents & POLLIN) {
			struct sockaddr_storage who_;
			socklen_t wn = sizeof who_;
			int fd = accept4(ls, (struct sockaddr *)&who_, &wn, SOCK_CLOEXEC | SOCK_NONBLOCK), i = 0;
			while (i < MAXC && C[i].fd >= 0) i++;
			if (fd >= 0 && i == MAXC) close(fd);
			else if (fd >= 0) { setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); C[i].fd = fd; C[i].since = t; C[i].local = loopback(&who_); }
		}
		for (int k = 0; streams && k < MAXAPPS && A[k]; k++)
			if (A[k]->watching == 1 && readlive(A[k])) for (int i = 0; i < MAXC; i++) if (C[i].fd >= 0 && C[i].app == A[k]) event(&C[i]);
		if (t - beat > 5000) {                                // finds out about readers that vanished
			beat = t;
			for (int i = 0; i < MAXC; i++) if (C[i].fd >= 0 && C[i].stream && !C[i].len) put(&C[i], ":\n\n", 3, NULL, 0);
		}
	}
}
