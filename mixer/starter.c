// starter.c -- live-web-mixer.so, the part of the add-in that the MPC loads. The MPC reads controller scripts only from its Devices folder, so
// this copies WebMixer.lua and .ini from the add-in folder there, before the MPC looks for scripts, when they are not the same already. Nothing else.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef ROOT
#define ROOT ""                 // the test puts its own folder here
#endif
#define SAY(...) fprintf(stderr, "[live-web-mixer]: " __VA_ARGS__)

static int same(const char *a, const char *b)
{
	FILE *f = fopen(a, "re"), *g = fopen(b, "re");
	int r = f && g;
	while (r) {
		char x[4096], y[4096];
		size_t n = fread(x, 1, sizeof x, f), m = fread(y, 1, sizeof y, g);
		r = n == m && !memcmp(x, y, n) && !ferror(f) && !ferror(g);
		if (n < sizeof x) break;
	}
	if (f) fclose(f);
	if (g) fclose(g);
	return r;
}

static int copy(const char *from, const char *to)               // a new file first, so there is never half a script
{
	char part[600], b[4096];
	snprintf(part, sizeof part, "%s.new", to);
	FILE *f = fopen(from, "re"), *g = fopen(part, "we");
	int ok = f && g;
	for (size_t n; ok && (n = fread(b, 1, sizeof b, f)) > 0;) ok = fwrite(b, 1, n, g) == n;
	if (f) { ok = ok && !ferror(f); fclose(f); }
	if (g) { ok = !fflush(g) && !fsync(fileno(g)) && ok; ok = !fclose(g) && ok; }
	if (ok && !rename(part, to)) return 1;
	unlink(part);
	return 0;
}

static void install(const char *so)
{
	static const char *const drives[] = {"/nvme", "/storage", "/data/UserData", "/sdcard"};       // the first with the folder, as the MPC does it
	static const char *const files[] = {"WebMixer.lua", "WebMixer.ini"};
	char dir[300], from[600], to[600];
	const char *end = strrchr(so, '/');
	size_t i = 0;
	for (; i < sizeof drives / sizeof *drives; i++) {
		snprintf(dir, sizeof dir, ROOT "%s/MPC Documents", drives[i]);
		if (!access(dir, F_OK)) break;
	}
	if (!end || i == sizeof drives / sizeof *drives) { SAY("no folder MPC Documents, the script is not installed\n"); return; }
	snprintf(dir, sizeof dir, ROOT "%s/MPC Documents/Devices", drives[i]);
	mkdir(dir, 0755);
	snprintf(dir, sizeof dir, ROOT "%s/MPC Documents/Devices/WebMixer", drives[i]);
	mkdir(dir, 0755);
	for (i = 0; i < 2; i++) {
		snprintf(from, sizeof from, "%.*s/%s", (int)(end - so), so, files[i]);
		snprintf(to, sizeof to, "%s/%s", dir, files[i]);
		if (access(from, R_OK) || same(from, to)) continue;
		if (copy(from, to)) SAY("%s is new in %s\n", files[i], dir);
		else SAY("could not write %s: %s\n", to, strerror(errno));
	}
}

__attribute__((constructor)) static void start(void)            // LD_PRELOAD brings it into every process of the MPC service
{
	char exe[512] = "";
	Dl_info me;
	const int keep = errno;
	const char *name = readlink("/proc/self/exe", exe, sizeof exe - 1) > 0 ? strrchr(exe, '/') : NULL;
	if (name && !strcmp(name, "/MPC") && dladdr((void *)start, &me) && me.dli_fname) install(me.dli_fname);
	errno = keep;
}
