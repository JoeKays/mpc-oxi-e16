// live-library.cpp - the library itself: two functions for package.loadlib of a controller script, see live-library.h and mpc_files.h.
// The MPC does not export the Lua API, so the arguments are read from the frame of the call and the results written back over them.
// Lua 5.4 on 64 bit, proven on the MPC Live III. Anything else is refused: no results.
#include "live-library.h"

static_assert(sizeof(void*) == 8, "64 bit only");

namespace {

struct LxValue
{
    unsigned char v[8];    // value union
    unsigned char tt;
    unsigned char pad[7];
};
static_assert(sizeof(LxValue) == 16, "TValue");

// lua_State prefix mirror: pointer-bearing, only valid on 64-bit (see above).
struct LxState
{
    void* next;
    unsigned char tt, marked, status, allowhook;
    unsigned short nci;
    unsigned char* top;
    void* global;
    unsigned char** ci;
};
static_assert(offsetof(LxState, top) == 16, "lua_State.top");
static_assert(offsetof(LxState, ci) == 32, "lua_State.ci");
constexpr unsigned char kLxThread = 8;    // LUA_TTHREAD
constexpr unsigned char kLxNumFlt = 0x03; // LUA_TNUMBER | (0 << 4)
constexpr unsigned char kLxNumInt = 0x13; // LUA_TNUMBER | (1 << 4)

static int lxPeek(void* dst, const void* src, unsigned long n)
{
    struct iovec l = {dst, (size_t)n};
    struct iovec r = {(void*)src, (size_t)n};
    return process_vm_readv((int)getpid(), &l, 1, &r, 1, 0) == (long)n;
}

static bool lxIsNumber(unsigned char tt) { return tt == kLxNumFlt || tt == kLxNumInt; }

// Frame layout check: results ARE the arg slots of this very call.
static unsigned char* lxFrame(void* L, int nargs)
{
    LxState s;
    memset(&s, 0, sizeof s);
    if (!lxPeek(&s, L, sizeof s) || s.tt != kLxThread) return nullptr;
    unsigned char* func = nullptr;
    if (!lxPeek(&func, s.ci, sizeof func)) return nullptr;
    if (s.top - func != 16 * (nargs + 1)) return nullptr;
    return func;
}

static bool lxWriteInt(unsigned char* func, int index, int64_t value)
{
    LxValue v;
    if (!lxPeek(&v, func + 16 * (index + 1), sizeof v)) return false;
    memcpy(v.v, &value, 8);                 // value union only; tag stays
    memcpy(func + 16 * (index + 1), &v, sizeof v);
    return true;
}

static bool lxReadInt(unsigned char* func, int index, int64_t* out)
{
    LxValue v;
    if (!lxPeek(&v, func + 16 * (index + 1), sizeof v)) return false;
    if (!lxIsNumber(v.tt)) return false;
    memcpy(out, v.v, 8);
    return true;
}

}   // namespace

extern "C" __attribute__((visibility("default"))) int live_library_call(void* L)
{
    constexpr int kN = 5;                       // results replace the argument slots
    unsigned char* func = lxFrame(L, kN);
    if (func == nullptr) return 0;
    int64_t cmd = 0, page = 0, vals[kN] = {};
    if (!lxReadInt(func, 0, &cmd) || cmd < 0 || (cmd > 0 && cmd < 11) || cmd > 32 || !lxReadInt(func, 1, &page)) return 0;
    if (cmd > 23)
    {
        int64_t a = 0, b = 0, c = 0;
        if (!lxReadInt(func, 2, &a) || !lxReadInt(func, 3, &b) || !lxReadInt(func, 4, &c)) return 0;
        if (cmd == 24) livelib::clip(page, a, vals);
        else if (cmd == 30) livelib::readLearn(page, vals);
        else if (cmd == 31) livelib::readAssignment(page, a, vals);
        else if (cmd == 32) livelib::changeLearn(page, a, b, c, vals);
        else if (cmd < 27) livelib::row((int)cmd, page, vals);
        else if (cmd == 27) livelib::arrangement(vals);
        else if (cmd == 29) { const int64_t pages[4] = { page, a, b, c }; livelib::meters(pages, vals); }
        else livelib::change(page, a, b, c, vals);
    }
    else if (cmd > 21)
    {
        int64_t slot = 0, h1 = 0, h2 = 0;
        if (!lxReadInt(func, 2, &slot) || !lxReadInt(func, 3, &h1) || !lxReadInt(func, 4, &h2)) return 0;
        if (cmd == 23) livelib::openEffect((int)page, slot, h1, h2, vals);
        else livelib::readInsert((int)page, slot, h1, h2, vals);
    }
    else if (cmd == 21) livelib::setQuantise(page, vals);
    else if (cmd > 18)
    {
        int64_t row = 0;
        if (!lxReadInt(func, 2, &row)) return 0;
        livelib::clips((int)cmd, page, row, vals);
    }
    else if (cmd > 16) livelib::settings((int)cmd, vals);
    else if (cmd == 16) livelib::readSend((int)page, vals);
    else if (cmd >= 12)
    {
        int64_t code = 0, h1 = 0, h2 = 0;
        if (!lxReadInt(func, 2, &code) || !lxReadInt(func, 3, &h1) || !lxReadInt(func, 4, &h2)) return 0;
        if (cmd == 15) livelib::writeSend((int)page, code, h1, h2, vals);
        else livelib::writeRoute((int)page, (int)cmd, code, h1, h2, vals);
    }
    else if (cmd == 11) livelib::readRoutes((int)page, vals);
    else { vals[0] = 1; vals[1] = livelib::kInterface; }
    func = lxFrame(L, kN);                      // what the MPC did may have run a script and moved the stack of Lua
    if (func == nullptr) return 0;
    for (int i = 0; i < kN; ++i)
        if (!lxWriteInt(func, i, vals[i])) return 0;
    return kN;
}

#include "mpc_files.h"
