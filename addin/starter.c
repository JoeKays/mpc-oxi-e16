// starter.c -- oxi-e16.so, the part of the add-in that the MPC loads. The MPC reads controller scripts only from its Devices folder, so this copies
// OXIE16.lua and .ini from the add-in folder there, before the MPC looks for scripts, when they are not the same already. The MIDI port in the .ini
// is a choice of the user: the input= and output= lines that are there stay. Nothing else.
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
#define SAY(...) fprintf(stderr, "[oxi-e16]: " __VA_ARGS__)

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

// the new .ini with the ports of the old one, in a file next to the old one; 0 = there is no old one, or it cannot be read
static int ports(const char *from, const char *old, const char *out)
{
	static const char *const keys[] = {"input=", "output="};
	char line[300], mine[2][300] = {"", ""};
	FILE *f = fopen(old, "re");
	if (!f) return 0;
	while (fgets(line, sizeof line, f))
		for (int k = 0; k < 2; k++)
			if (!strncmp(line, keys[k], strlen(keys[k]))) {
				line[strcspn(line, "\r\n")] = 0;
				if (line[strlen(keys[k])]) snprintf(mine[k], sizeof mine[k], "%s", line);
			}
	fclose(f);
	FILE *g = fopen(out, "we");
	f = fopen(from, "re");
	int ok = f && g;
	while (ok && fgets(line, sizeof line, f)) {
		const char *put = line;
		for (int k = 0; k < 2; k++)
			if (*mine[k] && !strncmp(line, keys[k], strlen(keys[k]))) put = mine[k];
		ok = fputs(put, g) >= 0 && (put == line || fputc('\n', g) != EOF);
	}
	if (f) { ok = ok && !ferror(f); fclose(f); }
	if (g) ok = !fclose(g) && ok;
	return ok;
}

static void install(const char *so)
{
	static const char *const drives[] = {"/nvme", "/storage", "/data/UserData", "/sdcard"};       // the first with the folder, as the MPC does it
	static const char *const files[] = {"OXIE16.lua", "OXIE16.ini"};
	char dir[300], from[600], to[600], mix[600];
	const char *end = strrchr(so, '/');
	size_t i = 0;
	for (; i < sizeof drives / sizeof *drives; i++) {
		snprintf(dir, sizeof dir, ROOT "%s/MPC Documents", drives[i]);
		if (!access(dir, F_OK)) break;
	}
	if (!end || i == sizeof drives / sizeof *drives) { SAY("no folder MPC Documents, the script is not installed\n"); return; }
	snprintf(dir, sizeof dir, ROOT "%s/MPC Documents/Devices", drives[i]);
	mkdir(dir, 0755);
	snprintf(dir, sizeof dir, ROOT "%s/MPC Documents/Devices/OXIE16", drives[i]);
	mkdir(dir, 0755);
	for (i = 0; i < 2; i++) {
		snprintf(from, sizeof from, "%.*s/%s", (int)(end - so), so, files[i]);
		snprintf(to, sizeof to, "%s/%s", dir, files[i]);
		if (access(from, R_OK)) continue;
		snprintf(mix, sizeof mix, "%s/OXIE16.ini.mix", dir);
		const char *src = i == 1 && ports(from, to, mix) ? mix : from;
		if (!same(src, to)) {
			if (copy(src, to)) SAY("%s is new in %s\n", files[i], dir);
			else SAY("could not write %s: %s\n", to, strerror(errno));
		}
		if (i == 1) unlink(mix);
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
