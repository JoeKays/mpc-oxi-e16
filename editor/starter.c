// starter.c -- live-web-e16.so, the part of the add-in that the MPC loads. The editor is only a page, and "Save to MPC" writes into the folder of the
// E16 script. This makes that folder when the MPC starts, so a mapping can be saved before the script is installed. Nothing else.
#define _GNU_SOURCE
#include <errno.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef ROOT
#define ROOT ""                 // the test puts its own folder here
#endif
#define DOCS ROOT "/nvme/MPC Documents"          // as in web/web.conf

__attribute__((constructor)) static void start(void)            // LD_PRELOAD brings it into every process of the MPC service
{
	char exe[512] = "";
	const int keep = errno;
	const char *name = readlink("/proc/self/exe", exe, sizeof exe - 1) > 0 ? strrchr(exe, '/') : NULL;
	if (name && !strcmp(name, "/MPC") && !access(DOCS, F_OK)) {
		mkdir(DOCS "/Devices", 0755);
		mkdir(DOCS "/Devices/OXIE16", 0755);
	}
	errno = keep;
}
