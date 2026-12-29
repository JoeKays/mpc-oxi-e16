// mpc_files.h - files and programs for controller scripts: the Lua of the MPC has no io and no os. Included by live-library.cpp.
//
// Lua: live_library_file(op, path, text, a, mark, 0 x 16) -> the same 21 values, from the fourth on with the results:
//   op 1 read     a = offset. -> size (-1 = no such file, or too big), FNV-1a of it (1 = there, but too big), 128 bytes as 16 integers,
//                 little endian. Offset 0 takes a fresh copy of the file, the other offsets read that copy. Up to 64 KB.
//   op 2 write    replaces the file in one go (<path>.new, then renamed). a = 1: makes its folder if there is none. -> 1 done, 0 not
//   op 3 exists   -> 1 or 0
//   op 4 remove   -> 1 or 0
//   op 5 start    a program as a process of its own, without the add-ins of the MPC app; text = its arguments, one per line.
//                 -> what its first process returned, 1000 + errno = not started, 2000 + signal = it crashed. That process has to end at once
//                 (a server detaches itself), the MPC waits for it.
// How the strings are found comes from bridge/bridge.c of github.com/jhirn/mpc-sidekick (MIT).
// Results go into the caller's own number slots, a string is only read. From the script thread only, one call at a time.
#ifndef MPC_FILES_H
#define MPC_FILES_H

#include <errno.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>

namespace {

struct LxString
{
    void* next;
    unsigned char tt, marked, extra, shrlen;
    unsigned hash;
    size_t len;
};
static_assert(sizeof(LxString) == 24, "TString header");

static const char* lxText(unsigned char* func, int index, size_t* n)
{
    LxValue v;
    LxString s;
    if (!lxPeek(&v, func + 16 * (index + 1), sizeof v) || (v.tt != 0x44 && v.tt != 0x54)) return nullptr;     // short and long string
    const char* at;
    memcpy(&at, v.v, sizeof at);
    if (!lxPeek(&s, at, sizeof s) || (s.tt | 0x40) != v.tt) return nullptr;
    *n = v.tt == 0x44 ? s.shrlen : s.len;
    return at + sizeof s;
}

constexpr size_t kFileMax = 65536;
static char g_file[kFileMax + 1];       // the copy op 1 reads from
static long g_fileSize = -1;
static unsigned g_fileHash = 0;

static void fileLoad(const char* path)
{
    g_fileSize = -1;
    g_fileHash = 2166136261u;
    const int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    size_t have = 0;
    for (ssize_t n; have < sizeof g_file && (n = read(fd, g_file + have, sizeof g_file - have)) > 0;) have += (size_t)n;
    close(fd);
    if (have > kFileMax) { g_fileHash = 1; return; }
    g_fileSize = (long)have;
    for (size_t i = 0; i < have; ++i) g_fileHash = (g_fileHash ^ (unsigned char)g_file[i]) * 16777619u;
}

static bool fileStore(const char* path, const char* text, size_t n, bool folder)
{
    static char copy[kFileMax];
    char tmp[310];
    if (n > sizeof copy || (n && !lxPeek(copy, text, n))) return false;
    snprintf(tmp, sizeof tmp, "%s.new", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0 && folder)
    {
        char dir[300];
        snprintf(dir, sizeof dir, "%s", path);
        for (char* p = dir + 1; *p; ++p) if (*p == '/') { *p = 0; mkdir(dir, 0755); *p = '/'; }
        fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    }
    if (fd < 0) return false;
    bool ok = write(fd, copy, n) == (ssize_t)n;
    if (close(fd)) ok = false;
    if (ok && rename(tmp, path) == 0) return true;
    unlink(tmp);
    return false;
}

static int64_t programStart(char* path, const char* text, size_t n)
{
    char args[1000];
    char* argv[18] = { path };
    int k = 1;
    if (n >= sizeof args || (n && !lxPeek(args, text, n))) return 1000 + E2BIG;
    args[n] = 0;
    for (char* p = args; *p && k < 17;)
    {
        argv[k++] = p;
        while (*p && *p != '\n') ++p;
        if (*p) *p++ = 0;
    }
    char where[] = "PATH=/usr/bin:/bin";
    char* env[] = { where, nullptr };                      // no LD_PRELOAD
    pid_t pid = 0;
    int st = 0;
    if (const int e = posix_spawn(&pid, path, nullptr, nullptr, argv, env)) return 1000 + e;
    if (waitpid(pid, &st, 0) != pid) return 0;             // the app collects its children itself, that is fine
    return WIFSIGNALED(st) ? 2000 + WTERMSIG(st) : WEXITSTATUS(st);
}

}   // namespace

extern "C" __attribute__((visibility("default"))) int live_library_file(void* L)
{
    constexpr int kN = 21, kOut = 3;
    unsigned char* func = lxFrame(L, kN);
    int64_t op = 0, a = 0, vals[kN - kOut] = {};
    size_t len = 0, n = 0;
    char path[300];
    if (!func || !lxReadInt(func, 0, &op) || op < 1 || op > 5) return 0;
    for (int i = kOut; i < kN; ++i) if (!lxReadInt(func, i, &a)) return 0;           // the caller passes integers
    lxReadInt(func, kOut, &a);
    const char* p = lxText(func, 1, &len);
    const char* text = lxText(func, 2, &n);
    if (!p || !text || !len || len >= sizeof path || !lxPeek(path, p, len) || memchr(path, 0, len)) return 0;
    path[len] = 0;
    if (op == 1)
    {
        if (a < 0) return 0;
        if (a == 0) fileLoad(path);
        vals[0] = g_fileSize;
        vals[1] = g_fileHash;
        if (a < g_fileSize) memcpy(vals + 2, g_file + a, (size_t)(g_fileSize - a < 128 ? g_fileSize - a : 128));
    }
    else if (op == 2) vals[0] = fileStore(path, text, n, a == 1);
    else if (op == 3) vals[0] = access(path, F_OK) == 0;
    else if (op == 4) vals[0] = unlink(path) == 0;
    else vals[0] = programStart(path, text, n);
    for (int i = kOut; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i - kOut])) return 0;
    return kN;
}

#endif
