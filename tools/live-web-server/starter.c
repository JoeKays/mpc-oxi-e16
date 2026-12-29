// starter.c -- live-web-server.so, the part of the add-in that the MPC loads. It starts the program next to it, once, and does nothing else.
//
// LD_PRELOAD brings it into every process of the MPC service, so it looks whether this is the MPC app. A script can start the server too
// (live-web-server.lua), for example when the preload is gone after a reboot; the second one finds the port taken and leaves.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

__attribute__((constructor)) static void start(void)
{
	char exe[512] = "", path[512];
	Dl_info me;
	const int keep = errno;
	if (readlink("/proc/self/exe", exe, sizeof exe - 1) < 5 || !dladdr((void *)start, &me) || !me.dli_fname) return;
	const char *name = strrchr(exe, '/');
	if (!name || strcmp(name, "/MPC")) { errno = keep; return; }
	const char *end = strrchr(me.dli_fname, '/');
	if (!end || snprintf(path, sizeof path, "%.*s/live-web-server", (int)(end - me.dli_fname), me.dli_fname) >= (int)sizeof path) return;
	char *argv[] = {path, NULL}, *env[] = {(char[]){"PATH=/usr/bin:/bin"}, NULL};       // no LD_PRELOAD
	pid_t pid;
	int st;
	if (posix_spawn(&pid, path, NULL, NULL, argv, env) == 0)
		while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}                         // it goes to the background at once
	errno = keep;
}
