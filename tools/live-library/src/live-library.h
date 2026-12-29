// live-library.h - what the script API of the MPC does not offer: outputs and inputs, insert effects, meters, the clip matrix with its
// rows and settings, the Q-Link mode and LEARN. It follows the objects of the MPC software by their class and calls its own functions,
// each only after its code was compared. What does not match reports "not in this firmware". How it was found, and how to check a new
// MPC OS: docs/HOST_INTERNALS.md, tools/re/mpcre.py. Seen in 3.10.0.49, 3.10.1.12 and 3.11.0.12, tested on an MPC Live III.
// A script does not call this directly but through live-library.lua, which has a function for each of these commands.
//
// Lua: live_library_call(0, 0, 0, 0, 0) -> (1, version of this interface, 0, 0, 0)
// Lua: live_library_call(11, page, 0, 0, 0) -> (rows, output, nameHash1, nameHash2, valid)
//   The audio output of every track, read-only, for tracks without a meter too. page -1 starts a scan and
//   reports rows = -1 until it is finished. The other pages read the memory of that moment, so a new output
//   shows without a scan; valid = 0: the track is gone, scan again; 2: nothing is at this place, that is fine.
//   A track keeps its page in every later scan, so scripts that use this side by side do not disturb each other.
//   Program +0x610: int destination (1 submix, 2 outputs), int number, uint64 channels (1 left, 2 right).
// Lua: live_library_call(12, page, output, nameHash1, nameHash2) -> (status, 0, 0, 0, 0)
//   Sets the output of the track of that page (output 1-24, 101-132 as in cmd 11) with the function of the MPC that its own screen uses.
//   The audio thread does it a moment later, cmd 11 shows it then. page -1 only asks whether that is possible.
//   status 1 sent / possible, 0 the function looks different in this firmware, -1 not the main thread, -2 another track.
// Lua: live_library_call(13, page, input, nameHash1, nameHash2): the same for the input of an audio track
//   Input: first the stereo pairs, then the single channels; hardware inputs first, then USB. cmd 12 with page -1 also
//   returns the number of hardware and USB input channels (0 = unknown, then inputs cannot be set) and of the output pairs
//   (0 = unknown, then single outputs cannot be set). cmd 11 returns the
//   input in bits 16-23 of the output, plus 1; 0 = no audio track.
// Lua: live_library_call(14, page, monitor, nameHash1, nameHash2): the same for the monitor of an audio track, 0 off, 1 in,
//   2 auto, 3 merge. cmd 11 returns it in bits 24 and up, plus 1; 0 = no audio track, or it cannot be set.
//   output: 1-8 submix, 9-24 output pair 1/2 .. 31/32, 101-132 one output, 0 none of these
// Lua: live_library_call(16, page, 0, 0, 0) -> (rows, state, nameHash1, nameHash2, valid): "Send To", the track this one sends
//   its MIDI to. state 0 = unknown, or a track that cannot send; 1 = none; 2 = the track with that name
// Lua: live_library_call(15, page, target, nameHash1, nameHash2) -> (status, 0, 0, 0, 0): sets it. target 0 = none, else the
//   page of that track + 1, with its nameHash1 from bit 16 up. status as above, -3 = it would send to itself in the end
// Lua: live_library_call(17, 0, 0, 0, 0) -> (status, settings, bars, metronome mode, 0): settings of the MPC no script function can read.
//   settings: fixed length recording, record launch << 4, clip record to << 8, record arm << 12, a tap selects << 16,
//   arrangement in the matrix << 20. status 1 = found (by the scan of cmd 11), 0 = not; then the second value says why
//   (1 no engine, 2 a value out of range, 3 the function that saves looks different) and the third how many engines there were
// Lua: live_library_call(19, column, row, 0, 0) -> (status, s0, s1, s2, s3): the states of 16 columns (4 bits each) in 4 rows of the
//   clip matrix, with the numbers of the MPC (docs/PROTOCOL.md). status 1 = there, 0 = not
// Lua: live_library_call(20, column, row, 0, 0) -> (status, r, p0, p1, p2): r = the states of 16 rows; p = where the clip that
//   plays is, 8 columns in each, 8 bits per column: 0-250 of its length, 255 = nothing plays there
// Lua: live_library_call(18, 0, 0, 0, 0) -> (status, 0, 0, 0, 0): the MPC writes all its settings into its store. Do this before
//   engine.SetUserSetting: that loads ALL settings from the store again, and what was changed since would be lost.
// Lua: live_library_call(22, page, slot, nameHash1, nameHash2) -> (state, n0, n1, n2, n3): insert effect `slot` (0 = first) of the
//   track of that page, read-only. state: number of slots | on << 8 | filled << 9, 0 = not known or another track; n = its name,
//   32 bytes with zeros at the end. An effect of an unknown class is filled and has no name.
// Lua: live_library_call(23, page, slot, nameHash1, nameHash2) -> (status, code, effects, mode, 0): the MPC opens the window of that
//   effect. status 1 done, 0 not in this firmware (then the next three say what was found), -1 not the main thread, -2 another track
//   or an empty slot. page -1 only asks
// Lua: live_library_call(24, column, row, 0, 0), (25, row, 0, 0, 0), (26, row, 0, 0, 0), (27, 0, 0, 0, 0): a clip, a row, its name and the
//   arrangement; live_library_call(28, what, column | row << 16, value, extra) -> (status, 0, 0, 0, 0): sets something there. See clip(),
//   row(), arrangement() and change() below
// Lua: live_library_call(29, page, page2, page3, page4) -> (status, m1, m2, m3, m4): the meters of up to four tracks, page -1 = none.
//   m = left | right << 20, after the fader, 1.0 = 100000 | velocity of the notes 0-127 << 40 | 1 << 48 if there is audio | 1 << 49
//   if there are notes. 0 = not known. A page with bit 16 set is only read. status 1 = fine, -1 not the main thread
// Lua: live_library_call(30, Q-Link 0-15 or -1, 0, 0, 0) -> (status, mode | LEARN on << 8 | Add << 9 | Range << 10 | behaviour << 12, assignments)
//   mode 0-14: Screen, Project 1, Project 2, Track, PadScene, PadParameter, Track FX, MIDI, Volume, Pan, Send 1-4, Step Sequencer.
//   behaviour 0 none, 1 Toggle, 2 Trigger. assignments -1 = the mode has none. status 1 = fine, 0 not in this firmware (second value: 1 no
//   engine, 2 functions, 3 objects), -1 not the main thread, -2 still looking, ask again
// Lua: live_library_call(31, Q-Link, n, 0, 0) -> (status, parameter, type, track): one assignment, -3 = no such
// Lua: live_library_call(32, what, value, n, parameter) -> status: 0 mode, 1 LEARN, 2 Add, 3 Range, 4 behaviour, 5 remove assignment n of
//   Q-Link `value`, only if it has this parameter
#ifndef LIVE_LIBRARY_H
#define LIVE_LIBRARY_H

#include "mpc_memory.h"

namespace livelib {

constexpr int64_t kInterface = 3;                       // goes up with every new command. What is there never changes its meaning

// A std::shared_ptr<void> as the MPC returns it (libstdc++: object, control block, its use count an int at +8). Written out here, so
// the C++ library this file is built with does not matter. The last reference is never ours; if it were, the object is kept.
struct HostRef
{
    void* object = nullptr;
    void* control = nullptr;
    HostRef() {}
    HostRef(HostRef&& o) : object(o.object), control(o.control) { o.object = o.control = nullptr; }
    HostRef(const HostRef&) = delete;
    HostRef& operator=(const HostRef&) = delete;
    ~HostRef()
    {
        if (!control) return;
        int* use = (int*)((char*)control + 8);
        int n = __atomic_load_n(use, __ATOMIC_RELAXED);
        while (n > 1 && !__atomic_compare_exchange_n(use, &n, n - 1, false, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {}
    }
    void* get() const { return object; }
    explicit operator bool() const { return object != nullptr; }
};
static_assert(sizeof(HostRef) == 16, "returned through memory");

// ---- audio outputs -----------------------------------------------------------------------------------
struct RouteTrack { uint64_t track, vt; };

inline bool readRoute(uint64_t prog, int64_t& out)
{
    struct { int32_t dest, sub; uint64_t bits; } r = {};
    if (!prog || !vstPeek(&r, (const void*)(uintptr_t)(prog + kProgramRoute), sizeof r)) return false;
    if (r.dest < 0 || r.dest > 8 || r.sub < 0 || r.sub > 31) return false;      // another layout
    out = 0;
    if (r.dest == 1 && r.sub < 8) out = r.sub + 1;
    else if (r.dest == 2 && r.sub < 16)
        out = (r.bits & 3) == 3 ? r.sub + 9 : r.bits & 1 ? r.sub * 2 + 101 : r.bits & 2 ? r.sub * 2 + 102 : 0;
    return true;
}

// The input channels: hardware first (a fixed number per device), then USB (24, or 8 by a setting of the MPC).
// MpcAudioIOChannelTypes: size_t USB channels at +0x50, bool at +0x60: the inputs are those of the MPC itself.
inline int hardwareInputs(const char* product)
{
    static const struct { const char* code; int n; } known[] = { { "ACVG", 2 }, { "ACVC", 4 } };      // only those with 28 channels
    for (const auto& k : known) if (!strcmp(product, k.code)) return k.n;       // Live III, XL
    return 0;
}

inline int g_hardware = -1;                             // -1 = not looked at yet
inline int64_t scannedUsb = 0, g_usb = 0;

inline int64_t usbInputs(const std::vector<uint64_t>& channels)
{
    int64_t n = 0;
    for (const uint64_t c : channels)
    {
        uint8_t own = 0;
        const uint64_t usb = peek(c + 0x50);
        if (!vstPeek(&own, (const void*)(uintptr_t)(c + 0x60), 1) || own != 1 || usb > 64 || (usb & 1)) continue;
        if (n && n != (int64_t)usb) return 0;
        n = (int64_t)usb;
    }
    return n;
}

inline bool isInput(int64_t raw)
{
    // the MPC always counts 28 channels: 0-13 pairs, 14 and 15 nothing, 16-43 single ones. Those the device
    // has not are "<none>" in its list, but can be chosen there too.
    return g_hardware > 0 && g_usb > 0 && raw >= 0 && raw < 44 && raw != 14 && raw != 15;
}

inline bool isAudioProgram(uint64_t prog)
{
    const uint64_t vt = peek(prog), ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    char name[15] = {};
    return np && vstPeek(name, (const void*)(uintptr_t)np, sizeof name) && !memcmp(name, "12AudioProgram", 15);
}

constexpr uint64_t kAudioProgramInput = 0x3f0c;

// ---- the monitor of audio tracks ----------------------------------------------------------------------
// A property of the AudioProgram that is no mixer parameter. The screen of the MPC sets it directly, on the main thread,
// with Property::set(this, value). That function is not virtual and exists many times with the same code, so the place
// where the screen calls it is searched: mov x2, #0x3d78; add x0, x0, x2; b set. It has to be there exactly once, and
// the function has to look as expected. If the offset moves the place is not found, and the monitor stays hidden.
constexpr uint64_t kAudioMonitor = 0x3d78, kPropertyValue = 0x50;
constexpr uint32_t kMonitorSetter[68] = {
    0xd503233f, 0xd101c3ff, 0xd002fce2, 0xf9467842, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4,
    0xa9045bf5, 0x2a0103f6, 0xa90563f7, 0x91008018, 0x910023f7, 0xa9066bf9, 0xaa1803e0, 0x910043f9,
    0xf9400041, 0xf9000fe1, 0xd2800001, 0xa900dff9, 0x97b7f948, 0x35000840, 0xb9405280, 0x6b16001f,
    0x54000340, 0xf9400a93, 0x91002295, 0x79c03280, 0xb9005296, 0x11000401, 0x79003281, 0xeb1302bf,
    0x540001e0, 0xf0fffffa, 0x9117035a, 0xb40008d3, 0xf9400e62, 0x927ef440, 0xf240045f, 0xfa400804,
    0x540003a1, 0xf9400673, 0xeb1302bf, 0x54ffff01, 0x79403280, 0x51000400, 0x13003c00, 0x39406a81,
    0x79003280, 0x37000441, 0xaa1803e0, 0x97b7f921, 0xaa1703e0, 0x9420c21b, 0xd002fce0, 0xf9467800,
    0xf9400fe2, 0xf9400001, 0xeb010042, 0xd2800001, 0x54000581, 0xa9427bfd, 0xa94353f3, 0xa9445bf5,
    0xa94563f7, 0xa9466bf9, 0x9101c3ff, 0xd50323bf,
};
constexpr uint32_t kMonitorSetterMask[68] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};

inline uint64_t scannedMonitor = 0, g_monitor = 0;      // Property::set, 0 = not found

inline bool isMonitorSetter(const uint32_t* v)
{
    for (int i = 0; i < 68; ++i)
        if ((v[i] & kMonitorSetterMask[i]) != (kMonitorSetter[i] & kMonitorSetterMask[i])) return false;
    return true;
}

// the target of the branch in these three instructions at `at`, 0 = something else
inline uint64_t monitorCall(const uint32_t* w, uint64_t at)
{
    if (w[0] != (0xd2800002 | (uint32_t)kAudioMonitor << 5) || w[1] != 0x8b020000 || (w[2] & 0xfc000000) != 0x14000000) return 0;
    const int64_t words = (int64_t)(w[2] & 0x3ffffff) - (w[2] & 0x2000000 ? 0x4000000 : 0);
    return at + 8 + (uint64_t)(words * 4);
}

// after readRegions()
inline uint64_t findMonitorSetter()
{
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return 0;
    std::vector<unsigned char> buf(kChunk);
    uint64_t fn = 0;
    int hits = 0;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, buf.data(), 8, [&](uint64_t base, const unsigned char* b, size_t n)
            {
                uint32_t w[3];
                for (size_t o = 0; o + 12 <= n; o += 4)
                {
                    memcpy(w, b + o, 12);
                    if (const uint64_t to = monitorCall(w, base + o)) { fn = to; ++hits; }
                }
            });
    uint32_t v[68];
    if (hits == 1 && vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) && isMonitorSetter(v)) return fn;
#endif
    return 0;
}

inline bool readMonitor(uint64_t prog, uint32_t& x)
{
    return isAudioProgram(prog) && vstPeek(&x, (const void*)(uintptr_t)(prog + kAudioMonitor + kPropertyValue), 4) && x < 4;
}

// ---- Send To -------------------------------------------------------------------------------------------
// The track a track sends its MIDI to: a property of the track that holds a pointer to the other one, and to the very base
// we know a track by. The command of the MPC for it (SetTrackMidiSendCommand) looks both tracks up by name and calls
// Property::set(this, pointer) on the main thread. We take the function from there; its code has the offsets in it, too.
constexpr uint64_t kSendProperty = 0x38, kSendValue = 0x18;     // before our base: Track +0x7e0 and +0x800, the base is at +0x818
constexpr uint64_t kTrackType = 0x3f8;                  // 0-5 drum, keygroup, plugin, MIDI ..., 6 audio, then submixes and more
constexpr uint64_t kCommandDo = 0x40;                   // the place in the vtable of the command
constexpr uint32_t kSendCommand[23] = {
    0xd503233f, 0xa9be7bfd, 0x91018001, 0x910003fd, 0xa90153f3, 0xaa0003f3, 0xf9402c00, 0x9432dae7,
    0xaa0003f4, 0xf9402a60, 0x9101a261, 0x9432bc5b, 0xaa0003e1, 0xf100003f, 0x91206022, 0x911f8280,
    0x9a811041, 0x9400258b, 0xa94153f3, 0x52800000, 0xa8c27bfd, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSendCommandMask[23] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};
constexpr uint32_t kSendSetter[59] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4, 0xf002edc0, 0xf9467800,
    0xa9045bf5, 0xaa0103f6, 0xf9401281, 0xa90563f7, 0x910023f7, 0xf9400002, 0xf9000fe2, 0xd2800002,
    0x910043f8, 0xa900dff8, 0xeb16003f, 0x54000300, 0xf9400a93, 0x91002295, 0x79c03280, 0xf9001296,
    0x11000401, 0x79003281, 0xeb15027f, 0x540001a0, 0xb40006f3, 0xf9400e62, 0x927ef440, 0xf240045f,
    0xfa400804, 0x54000341, 0xf9400673, 0xeb15027f, 0x54ffff01, 0x79403280, 0x51000400, 0x13003c00,
    0x39406a81, 0x79003280, 0x370002c1, 0xaa1703e0, 0x94193784, 0xf002edc0, 0xf9467800, 0xf9400fe2,
    0xf9400001, 0xeb010042, 0xd2800001, 0x540003e1, 0xa9427bfd, 0xa94353f3, 0xa9445bf5, 0xa94563f7,
    0x910183ff, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSendSetterMask[59] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0x9f00001f, 0xffc003ff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff,
};

inline uint64_t scannedSend = 0, g_send = 0;            // Property::set, 0 = not found

inline bool looksLike(const uint32_t* v, const uint32_t* want, const uint32_t* mask, int n)
{
    for (int i = 0; i < n; ++i)
        if ((v[i] & mask[i]) != (want[i] & mask[i])) return false;
    return true;
}

// after readRegions()
inline uint64_t findSendSetter()
{
#if defined(__aarch64__)
    std::vector<unsigned char> buf(kChunk);
    for (const uint64_t vt : findVtables("23SetTrackMidiSendCommand", buf.data()))
    {
        const uint64_t fn = peek(vt + kCommandDo);
        uint32_t c[23], v[59];
        if (!fn || (fn & 3) || !vstPeek(c, (const void*)(uintptr_t)fn, sizeof c) || !looksLike(c, kSendCommand, kSendCommandMask, 23)) continue;
        const int64_t words = (int64_t)(c[17] & 0x3ffffff) - (c[17] & 0x2000000 ? 0x4000000 : 0);
        const uint64_t set = fn + 17 * 4 + (uint64_t)(words * 4);
        if (vstPeek(v, (const void*)(uintptr_t)set, sizeof v) && looksLike(v, kSendSetter, kSendSetterMask, 59)) return set;
    }
#endif
    return 0;
}

inline bool canSend(const RouteTrack& r)
{
    int32_t type = -1;
    return peek(r.track) == r.vt && vstPeek(&type, (const void*)(uintptr_t)(r.track + kTrackType), 4) && type >= 0 && type < 6;
}

// ---- settings ------------------------------------------------------------------------------------------
// engine.SetUserSetting(key, value) puts one value into the store and then loads all settings from it (vtable +0x38 of
// MpcEngine). The store has what the MPC saved last, so everything changed since jumps back: record launch, metronome...
// The function next to it (+0x40) saves them all. Called right before, nothing is lost. Both have only `this`.
constexpr uint64_t kEngineSave = 0x40;
constexpr uint64_t kRecorderHead = 0x778, kRecorderSettings = 0x130;     // the settings are not in the recorder itself
// where things are in the engine; a firmware moves them, all behind them stayed the same so far
struct Layout { uint64_t sequencer, recorder, metronome, newClip, matrix, project, lanes; };
constexpr Layout kLayouts[] = {
    { 0x610, 0x6b0, 0x6a8, 0x4d0, 0xab0, 0x4c0, 0xe00 },       // MPC 3.11.0.12
    { 0x608, 0x6b0, 0x6a8, 0x4c8, 0xaa0, 0x4b8, 0xde8 },       // MPC 3.10.1.12
    { 0x5f8, 0x698, 0x690, 0x4b8, 0xa80, 0x4a8, 0xdc8 },       // MPC 3.10.0.49
};
constexpr uint32_t kSaveSettings[32] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f3, 0xd0033de0, 0xf9467800,
    0xa9045bf5, 0x910003f5, 0xa90563f7, 0xf940da61, 0xf9400002, 0xf9000fe2, 0xd2800002, 0xf9425660,
    0x945a99a7, 0xaa1303e0, 0x941335b6, 0xf940da60, 0x97eaf193, 0xaa0003f4, 0xf9439676, 0xaa1503e0,
    0x97e86810, 0xaa1503e2, 0xaa1403e1, 0xaa1603e0, 0x941d1f59, 0xaa1503e0, 0x97e81f6f, 0xf944c677,
};
constexpr uint32_t kSaveSettingsMask[32] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff,
    0xfc000000, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0xffffffff, 0xffc003ff, 0xffffffff,
    0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xfc000000, 0xffc003ff,
};

inline uint64_t scannedEngine = 0, g_engine = 0, g_save = 0;    // g_save: the function that was checked
inline int64_t scannedEngines = 0, g_engines = 0;       // how many were found, for the log

// Launch quantization: a property of the Project, the same type as the monitor of audio tracks, so its setter has the
// same code. We take it from the command that sets the quantization of one clip: that one calls it at word 35.
constexpr uint64_t kQuantise = 0xb20;
constexpr int kQuantiseCall = 35;
inline uint64_t scannedQuantise = 0, g_quantise = 0;    // Property::set, 0 = not found

inline bool isQuantise(int64_t x) { return x > 0 && x < 10 && x != 6; }      // 1 off, 2-5 8 4 2 1 bars, 7-9 1/4 1/8 1/16

// after readRegions()
inline uint64_t findQuantiseSetter()
{
#if defined(__aarch64__)
    std::vector<unsigned char> buf(kChunk);
    for (const uint64_t vt : findVtables("28SetClipLaunchQuantiseCommand", buf.data()))
    {
        const uint64_t at = peek(vt + kCommandDo) + kQuantiseCall * 4;
        uint32_t c, v[68];
        if ((at & 3) || !vstPeek(&c, (const void*)(uintptr_t)at, 4) || c >> 26 != 0x25) continue;
        const int64_t words = (int64_t)(c & 0x3ffffff) - (c & 0x2000000 ? 0x4000000 : 0);
        const uint64_t set = at + (uint64_t)(words * 4);
        if (vstPeek(v, (const void*)(uintptr_t)set, sizeof v) && isMonitorSetter(v)) return set;
    }
#endif
    return 0;
}

// the property, 0 = it does not look like one
inline uint64_t quantiseOf(uint64_t engine, const Layout& l, int32_t& x)
{
    const uint64_t o = peek(engine + l.project), vt = o ? peek(o) : 0, ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0, p = o + kQuantise;
    char name[9] = {};
    int16_t busy = -1;
    if (!np || !vstPeek(name, (const void*)(uintptr_t)np, sizeof name) || memcmp(name, "7Project", 9) || peek(p + 0x10) < 0x10000 || !vstPeek(&busy, (const void*)(uintptr_t)(p + 0x18), 2) || busy < 0 || busy > 99) return 0;
    return vstPeek(&x, (const void*)(uintptr_t)(p + kPropertyValue), 4) && x >= 0 && x < 16 ? p : 0;
}

struct Settings { uint8_t fixed = 9, tap = 9, arrange = 9; int32_t launch = -1, to = -1, arm = -1, bars = -1, metronome = -1; };

inline bool readSettings(uint64_t engine, const Layout& l, Settings& s)
{
    auto get = [](uint64_t at, auto& v) { return at >= 0x10000 && vstPeek(&v, (const void*)(uintptr_t)at, sizeof v); };
    const uint64_t seq = engine ? peek(engine + l.sequencer) : 0, all = seq ? peek(seq + l.recorder) : 0, head = all ? peek(all + kRecorderHead) : 0;
    const uint64_t rec = head ? peek(head + kRecorderSettings) : 0, metro = seq ? peek(seq + l.metronome) : 0;
    const uint64_t clip = engine ? peek(engine + l.newClip) : 0, matrix = engine ? peek(engine + l.matrix) : 0;
    if (!rec || !metro || !clip || !matrix) return false;
    return get(rec + 603, s.fixed) && get(rec + 1636, s.launch) && get(rec + 780, s.to) && get(rec + 2452, s.arm)
        && get(clip + 104, s.bars) && get(matrix + 168, s.tap) && get(matrix + 344, s.arrange) && get(metro + 280, s.metronome)
        && s.fixed < 2 && s.tap < 2 && s.arrange < 2 && s.launch >= 0 && s.launch < 4 && s.to >= 0 && s.to < 2
        && s.arm >= 0 && s.arm < 2 && s.bars > 0 && s.bars < 1000 && s.metronome >= 0 && s.metronome < 8;
}

// ---- the clip matrix -----------------------------------------------------------------------------------
// MpcClipLanes is what clipMatrix.ClipIsPlaying and the others of the script API ask: a virtual function tells the state of
// any slot, another one that of a row. Both only look it up. The API gives three of the twelve states away, and the
// aperture has them all but is a window of 16 x 16 the MPC shows on its screen.
constexpr uint64_t kSlotState = 0x20, kRowState = 0x170;
constexpr uint64_t kLanesColumns = 0x68, kLanesRecorder = 0x348, kLanesTracks = 0x370, kRecorderPlayers = 0x788;
constexpr uint32_t kSlotCode[11] = {
    0xd503245f, 0xf9403404, 0xeb01009f, 0x54000089, 0xf9404804, 0xeb04005f, 0x54000063, 0x52800000,
    0xd65f03c0, 0x910e0000, 0x14000000,
};
constexpr uint32_t kSlotCodeMask[11] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000,
};
constexpr uint32_t kRowCode[8] = { 0xd503245f, 0xf9404802, 0xeb01005f, 0x54000068, 0x52800000, 0xd65f03c0, 0x910e0000, 0x14000000 };
constexpr uint32_t kRowCodeMask[8] = { 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000 };

inline uint64_t g_slotState = 0, g_rowState = 0;        // the functions that were checked

inline uint64_t lanesOf(uint64_t engine, const Layout& a)
{
    const uint64_t l = engine ? peek(engine + a.lanes) : 0, vt = l ? peek(l) : 0, ti = vt ? peek(vt - 8) : 0, np = ti ? peek(ti + 8) : 0;
    char name[15] = {};
    return np && vstPeek(name, (const void*)(uintptr_t)np, sizeof name) && !memcmp(name, "12MpcClipLanes", 15) ? l : 0;
}

// the layout that fits this engine, nullptr = none
inline const Layout* layoutOf(uint64_t engine)
{
    Settings s;
    for (const Layout& l : kLayouts) if (lanesOf(engine, l)) return &l;
    for (const Layout& l : kLayouts) if (readSettings(engine, l, s)) return &l;
    return nullptr;
}

inline bool checked(uint64_t fn, uint64_t& known, const uint32_t* want, const uint32_t* mask, int n)
{
    if (!fn || fn == known) return fn != 0;
#if defined(__aarch64__)
    uint32_t v[16];
    if ((fn & 3) || n > 16 || !vstPeek(v, (const void*)(uintptr_t)fn, (size_t)n * 4) || !looksLike(v, want, mask, n)) return false;
    known = fn;
    return true;
#else
    (void)want; (void)mask; (void)n;
    return false;
#endif
}

// How far a player is, 0-250. The same sum as the MPC (0x243d840); without a loop it runs from 0 to the end of the clip.
inline int progressOf(uint64_t player)
{
    unsigned char b[488];
    if (!player || !vstPeek(b, (const void*)(uintptr_t)player, sizeof b)) return 255;
    auto at = [&](size_t o) { int64_t v; memcpy(&v, b + o, 8); return v; };
    int64_t pos = at(184), from = 0, to = at(296);
    if (b[480])
    {
        const int64_t loop = at(304);
        to = at(392);
        from = b[136] && b[176] && pos >= loop ? loop : std::min(loop, at(288));
    }
    if (to <= from) return 0;
    pos = std::max<int64_t>(0, std::min(pos - from, to - from));
    return (int)((double)pos / (double)(to - from) * 250.0);
}

// The players are in two lists of the recorder, one node per track. Another thread changes them: only peek, and never endlessly.
inline void progress(uint64_t lanes, int64_t first, unsigned char* out, int n)
{
    uint64_t track[32] = {};
    const uint64_t rec = peek(lanes + kLanesRecorder), players = rec ? peek(rec + kRecorderPlayers) : 0, list = peek(lanes + kLanesTracks);
    const uint64_t a = list ? peek(list + 8) : 0, b = list ? peek(list + 16) : 0;
    memset(out, 255, (size_t)n);
    if (!players || !a || b <= a || b - a > 8 * 1024) return;
    for (int i = 0; i < n && i < 32 && a + 8 * (uint64_t)(first + i) < b; ++i) track[i] = peek(a + 8 * (uint64_t)(first + i));
    for (const uint64_t head : { players + 0x140, players + 0x158 })
    {
        uint64_t node = peek(head);
        for (int k = 0; node && node != head && k < 300; ++k)
        {
            unsigned char d[560];
            if (!vstPeek(d, (const void*)(uintptr_t)node, sizeof d)) return;
            auto at = [&](size_t o) { uint64_t v; memcpy(&v, d + o, 8); return v; };
            uint32_t slot;
            memcpy(&slot, d + 176, 4);
            const uint64_t slots = at(496), end = at(504);
            for (int i = 0; i < n && i < 32; ++i)
                if (track[i] && track[i] == at(272) && slots && end > slots && slot < (end - slots) / 0xe0 && peek(slots + 0xe0 * (uint64_t)slot))
                    out[i] = (unsigned char)progressOf(at(slot ? 544 : 552));
            node = at(0);
        }
    }
}

inline bool engineThere()
{
    return g_engine && !vtEngine.empty() && std::find(vtEngine.begin(), vtEngine.end(), peek(g_engine)) != vtEngine.end();
}

// cmd 19 and 20. The functions of the MPC run on its main thread, as the script does.
inline void clips(int cmd, int64_t col, int64_t row, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if (col < 0 || row < 0 || col > 4096 || row > 4096 || (pid_t)syscall(SYS_gettid) != getpid() || !engineThere()) return;
    const Layout* l = layoutOf(g_engine);
    const uint64_t lanes = l ? lanesOf(g_engine, *l) : 0, vt = lanes ? peek(lanes) : 0;
    if (!vt) return;
    void* self = (void*)(uintptr_t)lanes;
    if (cmd == 19)
    {
        const uint64_t fn = peek(vt + kSlotState);
        if (!checked(fn, g_slotState, kSlotCode, kSlotCodeMask, 11)) return;
        for (int r = 0; r < 4; ++r)
            for (int c = 0; c < 16; ++c)
                vals[r + 1] |= (int64_t)((uint64_t)(((int (*)(const void*, uint64_t, uint64_t))(uintptr_t)fn)(self, (uint64_t)(col + c), (uint64_t)(row + r)) & 15) << (4 * c));
    }
    else
    {
        const uint64_t fn = peek(vt + kRowState);
        if (!checked(fn, g_rowState, kRowCode, kRowCodeMask, 8)) return;
        for (int r = 0; r < 16; ++r)
            vals[1] |= (int64_t)((uint64_t)(((int (*)(const void*, uint64_t))(uintptr_t)fn)(self, (uint64_t)(row + r)) & 15) << (4 * r));
        unsigned char p[24];
        progress(lanes, col, p, 24);
        memcpy(vals + 2, p, 24);
    }
    vals[0] = 1;
}

inline uint64_t theEngine(const std::vector<uint64_t>& found)
{
    uint64_t one = 0;
    for (const uint64_t e : found)
    {
        if (!layoutOf(e)) continue;                     // an old copy of the pointer somewhere
        if (one && one != e) return 0;
        one = e;
    }
    return one;
}

inline void settings(int cmd, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Settings s;
    vals[1] = 1; vals[2] = g_engines;
    if (!engineThere()) return;
    vals[1] = 2;
    const Layout* l = layoutOf(g_engine);
    if (!l || !readSettings(g_engine, *l, s)) return;
    vals[1] = 3;
    const uint64_t fn = peek(peek(g_engine) + kEngineSave);
    if (!fn) return;
    if (fn != g_save)
    {
#if defined(__aarch64__)
        uint32_t v[32];
        if ((fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) || !looksLike(v, kSaveSettings, kSaveSettingsMask, 32)) return;
        g_save = fn;
#else
        return;
#endif
    }
    vals[1] = vals[2] = 0;
    if (cmd == 18)
    {
        if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
        ((void (*)(void*))(uintptr_t)fn)((void*)(uintptr_t)g_engine);
    }
    else
    {
        vals[1] = s.fixed | s.launch << 4 | s.to << 8 | s.arm << 12 | s.tap << 16 | s.arrange << 20;
        vals[2] = s.bars; vals[3] = s.metronome;
        int32_t q = 0;
        vals[4] = !g_quantise ? -1 : quantiseOf(g_engine, *l, q) ? q + 1 : -2;      // -1 no function to set it, -2 not where it should be
    }
    vals[0] = 1;
}

// cmd 21: sets the launch quantization. 1 done, 0 not possible here, -1 wrong thread, -2 no such value
inline void setQuantise(int64_t to, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    const Layout* l = engineThere() ? layoutOf(g_engine) : nullptr;
    int32_t x = 0;
    const uint64_t p = l && g_quantise ? quantiseOf(g_engine, *l, x) : 0;
    if (!p) return;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (!isQuantise(to)) { vals[0] = -2; return; }
    ((void (*)(void*, int))(uintptr_t)g_quantise)((void*)(uintptr_t)p, (int)to);
    vals[0] = 1;
}

enum { kQSetMode, kQGroupOf, kQSetAdd, kQSetFlag, kQSetBehaviour, kQCount };    // places in g_q
inline uint64_t scannedQ[kQCount] = {}, g_q[kQCount] = {};
inline bool g_scanMine = false;                         // the scan was started by cmd 30-32, nobody else waits for its tracks

inline uint64_t scannedOpen = 0, g_open = 0;            // the function that opens the window of an effect, 0 = not found
inline uint64_t findOpenEffect();
constexpr int kSetCount = 7;
inline uint64_t scannedSet[kSetCount] = {}, g_set[kSetCount] = {};      // the functions that set something in a clip, 0 = not found
inline void findSetters();

inline void collectRoutes(std::vector<RouteTrack>& rows)
{
    readRegions();
    std::vector<uint64_t> tracks, inserts, channels, engines;
    findObjects(tracks, inserts, &channels, &engines);
    scannedEngine = theEngine(engines);
    scannedEngines = (int64_t)engines.size();
    scannedUsb = usbInputs(channels);
    static bool looked = false;                         // once is enough, the program does not change
    if (!looked) { looked = true; scannedMonitor = findMonitorSetter(); scannedSend = findSendSetter(); scannedQuantise = findQuantiseSetter(); scannedOpen = findOpenEffect(); findSetters(); }
    if (g_hardware < 0)
    {
        char code[16] = {};
        if (FILE* f = fopen("/sys/firmware/devicetree/base/inmusic,product-code", "r")) { if (!fgets(code, sizeof code, f)) code[0] = 0; fclose(f); }
        g_hardware = hardwareInputs(code);
    }
    rows.clear();
    std::string name;
    int64_t out = 0;
    for (const uint64_t t : tracks)
        if (rows.size() < 400 && readName(t, name) && readRoute(programOf(t), out)) rows.push_back({ t, peek(t) });
}

// ---- setting an output --------------------------------------------------------------------------------
// The output is mixer parameter 0x145 of a Program, like the volume (7) and pan (10): 1-8 submix, 9-24 output pair.
// Program::setParameter(component, parameter, value) hands it to the audio thread through a queue with a lock, the
// audio thread sets it and tells the screen. (The value at +0x610 is only the copy for the screen: never write that.)
// It is a virtual function, so the object itself says where it is. Before the first call its code has to look as
// expected; offsets in calls and page addresses are masked out. Seen in MPC 3.10.0.49 at 0x2c7a804.
constexpr uint64_t kSetParameterSlot = 0x50;
constexpr uint32_t kMixer = 0x101, kAudioRoute = 0x145, kAudioInput = 0x48a;       // the input: audio tracks only
constexpr uint32_t kSetter[96] = {
    0xd503233f, 0xd10483ff, 0xb0028b43, 0xf9467863, 0xa90d7bfd, 0x910343fd, 0xa90e53f3, 0x2a0203f3,
    0xaa0003f4, 0xa90f5bf5, 0x2a0103f5, 0xf9400062, 0xf90067e2, 0xd2800002, 0x7110967f, 0x540002ec,
    0x51103661, 0x7110327f, 0x540003cd, 0x3200c3e0, 0x9ac12400, 0x36000360, 0xb0028b40, 0xf9467800,
    0xf94067e2, 0xf9400001, 0xeb010042, 0xd2800001, 0x540008e1, 0xa94d7bfd, 0x2a1303e2, 0x2a1503e1,
    0xaa1403e0, 0xa94e53f3, 0xa94f5bf5, 0x910483ff, 0xd50323bf, 0x17ffff52, 0x51301e61, 0x7100603f,
    0x54fffd69, 0x51324260, 0x71001c1f, 0x54fffd69, 0x71113a7f, 0x52808b80, 0x7a401264, 0x54fffce0,
    0xa91063f7, 0x91022296, 0x91020298, 0xf9008bf9, 0x52800020, 0xbd000fe0, 0xb8a002c0, 0xf9404299,
    0x9108a337, 0xaa1703e0, 0x978fa5bd, 0xbd400fe0, 0xf0000044, 0xd0ffffe3, 0x91000084, 0x91330063,
    0x927ef702, 0x91078320, 0x910043e1, 0xa9010fe4, 0xa90253f8, 0x29064ff5, 0xbd003be0, 0x940fce98,
    0xf9400fe3, 0x910083e1, 0xd2800002, 0x12001c13, 0x52800020, 0xd63f0060, 0xaa1703e0, 0x978fa5b3,
    0x36000213, 0xb0028b40, 0xf9467800, 0xf94067e2, 0xf9400001, 0xeb010042, 0xd2800001, 0x540003e1,
    0xa94d7bfd, 0xa94e53f3, 0xa94f5bf5, 0xa95063f7, 0xf9408bf9, 0x910483ff, 0xd50323bf, 0xd65f03c0,
};
constexpr uint32_t kSetterMask[96] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0x9f00001f, 0x9f00001f, 0xffc003ff, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
};

inline bool isSetter(const uint32_t* v)
{
    for (int i = 0; i < 96; ++i)
        if ((v[i] & kSetterMask[i]) != (kSetter[i] & kSetterMask[i])) return false;
    return true;
}

inline uint64_t g_setter = 0;                           // the one that was checked; script thread only

// The single outputs follow the pairs in the list of the MPC, so their numbers depend on how many pairs there are. The MPC
// takes that from here when it turns a route into its number (0x2b73030): an object at +0x770 of the program, int at +0x1c.
constexpr uint64_t kOutputs = 0x770, kOutputPairs = 0x1c;

inline int64_t outputPairs(uint64_t prog)
{
    const uint64_t o = prog ? peek(prog + kOutputs) : 0;
    int32_t n = 0;
    return o && vstPeek(&n, (const void*)(uintptr_t)(o + kOutputPairs), 4) && n > 0 && n <= 16 ? n : 0;
}

inline uint64_t setterOf(uint64_t prog)
{
    const uint64_t vt = prog ? peek(prog) : 0, fn = vt ? peek(vt + kSetParameterSlot) : 0;
    if (!fn || fn == g_setter) return fn;
#if defined(__aarch64__)
    uint32_t v[96];
    if (!(fn & 3) && vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) && isSetter(v)) return g_setter = fn;
#endif
    return 0;
}

// ---- worker ------------------------------------------------------------------------------------------
// The scan walks the whole heap, far too long for the script thread (the MPC UI stalls).
// state: 0 idle, 1 scanning, 2 result waiting in `scanned`.
inline std::atomic<int> routeState{0};                  // of the scan: 0 none, 1 running, 2 done
inline std::vector<RouteTrack> scannedRoutes, g_routes;

inline void workRoutes()
{
    sched_param sp{};
    pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 10);
    const ScanLock lock;
    collectRoutes(scannedRoutes);
    routeState.store(2, std::memory_order_release);
}

// A track that is still there keeps its place, new ones fill the holes: several scripts remember these places, and any of them may scan
inline std::vector<RouteTrack> keepPlaces(std::vector<RouteTrack> old, const std::vector<RouteTrack>& now)
{
    std::vector<RouteTrack> add;
    std::vector<bool> stays(old.size());
    for (const RouteTrack& t : now)
    {
        size_t i = 0;
        while (i < old.size() && (old[i].track != t.track || old[i].vt != t.vt)) ++i;
        if (i < old.size()) stays[i] = true; else add.push_back(t);
    }
    size_t next = 0;
    for (size_t i = 0; i < old.size(); ++i)
        if (!stays[i]) old[i] = next < add.size() ? add[next++] : RouteTrack{0, 1};      // no memory at 0, so this one is never valid
    old.insert(old.end(), add.begin() + (long)next, add.end());
    while (!old.empty() && !old.back().track) old.pop_back();
    return old;
}

inline void takeScan(bool tracks)                       // without the tracks the pages of cmd 11 stay what they were
{
    if (tracks) g_routes = keepPlaces(std::move(g_routes), scannedRoutes);
    g_usb = scannedUsb;
    g_monitor = scannedMonitor;
    g_send = scannedSend; g_quantise = scannedQuantise; g_open = scannedOpen; memcpy(g_set, scannedSet, sizeof g_set); memcpy(g_q, scannedQ, sizeof g_q);
    g_engine = scannedEngine;
    g_engines = scannedEngines;
    g_scanMine = false;
}

// vals: rows, output, hash1, hash2, valid
inline void readRoutes(int page, int64_t* vals)
{
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    if (page < 0)
    {
        const int now = routeState.load(std::memory_order_acquire);
        if (now != 2)
        {
            if (now == 0)
            {
                pin();
                routeState.store(1);
                try { std::thread(workRoutes).detach(); } catch (...) { routeState.store(0); }
            }
            vals[0] = -1;
            return;
        }
        takeScan(true);
        routeState.store(0);
    }
    vals[0] = (int64_t)g_routes.size();
    if (page < 0 || page >= (int)g_routes.size()) return;
    const RouteTrack& r = g_routes[page];
    if (!r.track) { vals[4] = 2; return; }
    char s[129] = {};
    const uint64_t np = peek(r.track) == r.vt ? peek(r.track + kNameOff) : 0;
    size_t want = 128;
    while (np && want >= 16 && !vstPeek(s, (const void*)(uintptr_t)np, want)) want /= 2;
    if (!s[0] || strnlen(s, 128) >= 128 || !readRoute(programOf(r.track), vals[1])) return;
    hashes(s, vals);
    vals[4] = 1;
    uint32_t in = 0;
    const uint64_t prog = programOf(r.track);
    if (isAudioProgram(prog) && vstPeek(&in, (const void*)(uintptr_t)(prog + kAudioProgramInput), 4) && in < 200) vals[1] |= (int64_t)(in + 1) << 16;
    if (g_monitor && readMonitor(prog, in)) vals[1] |= (int64_t)(in + 1) << 24;
}

// vals in: 12, 13 or 14, page, output, input or monitor, hash1, hash2; out: status
inline void writeRoute(int page, int cmd, int64_t code, int64_t h1, int64_t h2, int64_t* vals)
{
    const bool input = cmd == 13;
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (page < 0)
    {
        for (const RouteTrack& r : g_routes)
            if (peek(r.track) == r.vt && setterOf(programOf(r.track))) { vals[0] = 1; vals[1] = g_hardware > 0 ? g_hardware : 0; vals[2] = g_usb; vals[3] = outputPairs(programOf(r.track)); return; }
        return;
    }
    vals[0] = -2;
    if (cmd == 14 ? code < 0 || code > 3 : input ? !isInput(code) : code < 1 || code > 132 || (code > 24 && code < 101)) return;
    readRoutes(page, now);
    if (now[4] != 1 || now[2] != h1 || now[3] != h2) return;
    const uint64_t prog = programOf(g_routes[page].track);
    if (cmd == 14)
    {
        uint32_t x = 0;
        if (!readMonitor(prog, x)) return;
        vals[0] = g_monitor ? 1 : 0;
        if (g_monitor && x != (uint32_t)code) ((void (*)(void*, int))(uintptr_t)g_monitor)((void*)(uintptr_t)(prog + kAudioMonitor), (int)code);
        return;
    }
    if (!input && code > 8)
    {
        const int64_t pairs = outputPairs(prog);
        if (code > 100 ? code - 101 >= 2 * pairs : pairs && code - 9 >= pairs) return;
        if (code > 100) code += 9 + pairs - 101;        // from here on the number in the list of the MPC
    }
    const uint64_t set = setterOf(prog);
    if (input && !isAudioProgram(prog)) return;
    vals[0] = set ? 1 : 0;
    if (set) ((void (*)(void*, uint32_t, uint32_t, float))(uintptr_t)set)((void*)(uintptr_t)prog, kMixer, input ? kAudioInput : kAudioRoute, (float)code);
}

// the hashes of the name of a track into vals[2] and [3]
inline bool nameHashes(uint64_t track, uint64_t vt, int64_t* vals)
{
    char s[129] = {};
    const uint64_t np = track && peek(track) == vt ? peek(track + kNameOff) : 0;
    size_t want = 128;
    while (np && want >= 16 && !vstPeek(s, (const void*)(uintptr_t)np, want)) want /= 2;
    if (!s[0] || strnlen(s, 128) >= 128) return false;
    hashes(s, vals);
    return true;
}

inline void readSend(int page, int64_t* vals)
{
    vals[0] = (int64_t)g_routes.size();
    vals[1] = vals[2] = vals[3] = vals[4] = 0;
    if (!g_send || page < 0 || page >= (int)g_routes.size() || !canSend(g_routes[page])) return;
    const RouteTrack& r = g_routes[page];
    uint64_t to = 0;
    if (!vstPeek(&to, (const void*)(uintptr_t)(r.track - kSendValue), 8)) return;
    vals[4] = 1;
    vals[1] = !to ? 1 : nameHashes(to, r.vt, vals) ? 2 : 0;
}

inline void writeSend(int page, int64_t code, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    if (!g_send) return;
    vals[0] = -2;
    const int64_t n = (int64_t)g_routes.size(), to = (code & 0xffff) - 1;
    if (code < 0 || page < 0 || page >= n || to >= n || !canSend(g_routes[page])) return;
    const RouteTrack& r = g_routes[page];
    if (!nameHashes(r.track, r.vt, now) || now[2] != h1 || now[3] != h2) return;
    uint64_t target = 0;
    if (to >= 0)
    {
        const RouteTrack& t = g_routes[to];
        if (t.vt != r.vt || !canSend(t) || !nameHashes(t.track, t.vt, now) || now[2] != code >> 16) return;
        target = t.track;
        uint64_t at = target;
        for (int i = 0; at && i < 600; ++i)             // no circles, the list of the MPC does not offer them either
        {
            if (at == r.track) { vals[0] = -3; return; }
            if (!vstPeek(&at, (const void*)(uintptr_t)(at - kSendValue), 8)) return;
        }
        if (at) return;
    }
    vals[0] = 1;
    ((void (*)(void*, void*))(uintptr_t)g_send)((void*)(uintptr_t)(r.track - kSendProperty), (void*)(uintptr_t)target);
}

// ---- meters ------------------------------------------------------------------------------------------
// The meters of the mixer of the MPC. Every Mixable has four of the class MixableMeter: at the input, before and after the inserts, and
// after the fader. Every Track has two more for its notes, fed with their velocity, before and after the volume. The MPC lets
// them fall by itself. They only measure while something shows them: MixableMeter::enable(bool), virtual, sets one atomic byte.
// We switch on what we read and never off, the MPC does that when it leaves its mixer.
constexpr uint64_t kProgramMeter = 0x570;               // Mixable at +0x78, its fourth meter at +0x4f8
constexpr uint64_t kTrackNotes[2] = { 0x250, 0x1f8 };   // before our base of the Track: +0x5c8 and +0x620
constexpr uint64_t kMeterLevel = 0x34, kMeterOn = 0x4c, kMeterEnable = 0x10;    // float left, float right; byte; place in the vtable
constexpr uint32_t kMeterEnableCode[5] = { 0xd503245f, 0x12001c21, 0x91013002, 0x089ffc41, 0x36000041 };

inline uint64_t g_meterVt = 0, g_meterEnable = 0;       // the class once it was seen, and its function if the code is the known one

inline bool readMeter(uint64_t m, bool enable, float& l, float& r)
{
    const uint64_t vt = peek(m);
    if (!vt) return false;
    if (vt != g_meterVt)
    {
        if (!isClass(m, "12MixableMeter")) return false;
        g_meterVt = vt;
#if defined(__aarch64__)
        uint32_t c[5];
        const uint64_t fn = peek(vt + kMeterEnable);
        g_meterEnable = fn && !(fn & 3) && vstPeek(c, (const void*)(uintptr_t)fn, sizeof c) && !memcmp(c, kMeterEnableCode, sizeof c) ? fn : 0;
#endif
    }
    struct { float l, r; } v = {};
    unsigned char on = 0;
    if (!g_meterEnable || !vstPeek(&v, (const void*)(uintptr_t)(m + kMeterLevel), sizeof v) || !vstPeek(&on, (const void*)(uintptr_t)(m + kMeterOn), 1) || on > 1) return false;
    if (!on && enable) ((void (*)(void*, bool))(uintptr_t)g_meterEnable)((void*)(uintptr_t)m, true);
    l = v.l > 0.0f && v.l < 1e6f ? v.l : 0.0f;          // not for NaN either
    r = v.r > 0.0f && v.r < 1e6f ? v.r : 0.0f;
    return true;
}

inline void meters(const int64_t* pages, int64_t* vals)
{
    vals[0] = (pid_t)syscall(SYS_gettid) == getpid() ? 1 : -1;
    if (vals[0] < 0) return;
    for (int i = 0; i < 4; ++i)
    {
        const int64_t page = pages[i] & 0xffff;
        if (pages[i] < 0 || page >= (int64_t)g_routes.size() || peek(g_routes[page].track) != g_routes[page].vt) continue;
        const uint64_t track = g_routes[page].track, prog = programOf(track);
        const bool enable = !(pages[i] >> 16 & 1);
        float l = 0, r = 0, notes = 0;
        if (prog && readMeter(prog + kProgramMeter, enable, l, r))
            vals[i + 1] = (int64_t)(std::min(l, 10.0f) * 100000.0f + 0.5f) | (int64_t)(std::min(r, 10.0f) * 100000.0f + 0.5f) << 20 | (int64_t)1 << 48;
        for (const uint64_t at : kTrackNotes)
            if (readMeter(track - at, enable, l, r)) { notes = std::max(notes, std::max(l, r)); vals[i + 1] |= (int64_t)1 << 49; }
        if (notes > 1.001f) notes /= 127.0f;            // in case a firmware counts like MIDI
        vals[i + 1] |= (int64_t)(std::min(notes, 1.0f) * 127.0f + 0.5f) << 40;
    }
}

// ---- insert effects ----------------------------------------------------------------------------------
// Inserts: the effects at kSlotVec, one bit per slot at kInsertsOn (set = on). What an effect is called depends on the class of
// its plugin; these are the places its getName() takes the name from, the same in 3.10.0.49, 3.10.1.12 and 3.11.0.12.
constexpr uint64_t kInsertsOn = 0x160;
struct EffectClass { const char* mangled; int kind; uint64_t at; const char* name; };    // kind 0 = always `name`, 1 = String at `at`, 2 = char** at `at`
constexpr EffectClass kEffects[] = {
    { "N4juce17VSTPluginInstanceE", 1, 0x168, "" }, { "16AkaiInsertEffect", 2, 0x1a8, "" }, { "13XpandInsertFX", 1, 0x1c0, "" },
    { "23DrumClipperInsertEffect", 0, 0, "Drum Clipper" }, { "22TouchStripInsertEffect", 0, 0, "TouchFX" },
};

inline void readInsert(int page, int64_t slot, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if (page < 0 || page >= (int)g_routes.size()) return;
    const RouteTrack& r = g_routes[page];
    if (!nameHashes(r.track, r.vt, now) || now[2] != h1 || now[3] != h2) return;
    const uint64_t prog = programOf(r.track), ins = prog ? peek(prog + kProgramInserts) : 0;
    if (!ins || !isClass(ins, "7Inserts")) return;
    const uint64_t a = peek(ins + kSlotVec), b = peek(ins + kSlotVec + 8), bits = peek(ins + kInsertsOn);
    if (!a || b <= a || b - a > 8 * 16 || (b - a) % 8 || !bits) return;
    const int64_t n = (int64_t)((b - a) / 8);
    vals[0] = n;
    if (slot < 0 || slot >= n) return;
    vals[0] |= (int64_t)(peek(bits) >> slot & 1) << 8;
    const uint64_t fx = peek(a + 8 * (uint64_t)slot), plugin = fx ? peek(fx + kPluginOff) : 0;
    if (!plugin) return;
    vals[0] |= 1 << 9;
    char name[33] = {};
    for (const EffectClass& c : kEffects)
    {
        if (!isClass(plugin, c.mangled)) continue;
        uint64_t at = c.kind ? peek(plugin + c.at) : 0;
        if (c.kind == 2 && at) at = peek(at);
        if (!c.kind) snprintf(name, sizeof name, "%s", c.name);
        else for (int i = 0; at && i < 32; ++i)         // byte by byte: a short text may be the last thing in its page
            if (!vstPeek(name + i, (const void*)(uintptr_t)(at + (uint64_t)i), 1) || !name[i]) break;
        break;
    }
    const size_t len = strnlen(name, 32);
    for (size_t i = 0; i < len; ++i) if ((unsigned char)name[i] < 32 || name[i] == 127) return;
    char out[32] = {};
    memcpy(out, name, len);
    memcpy(vals + 1, out, 32);
}

// ---- the window of one effect --------------------------------------------------------------------------
// Effects::open(Mixable&, slot, EngineMode&): what a tap on an insert in the mixer of the MPC calls (3.11.0.12: 0x2e5b54c, 3.10.1.12:
// 0x2dc8e8c, 3.10.0.49: 0x2d80fec). It is not virtual, so it is searched by its code, which has to be there exactly once.
// Both objects hang in the engine and are recognised by their class, wherever a firmware puts them.
constexpr uint64_t kMixable = 0x78;                     // this base of a Program is what the function wants
constexpr uint32_t kOpenEffect[46] = {
    0xd503233f, 0xd10243ff, 0x90029244, 0xf9442c84, 0xa9057bfd, 0x910143fd, 0x3941e005, 0xa90653f3,
    0xaa0003f3, 0xf9400080, 0xf90027e0, 0xd2800000, 0x360001a5, 0x90029240, 0xf9442c00, 0xf94027e2,
    0xf9400001, 0xeb010042, 0xd2800001, 0x540039a1, 0xa9457bfd, 0xa94653f3, 0x910243ff, 0xd50323bf,
    0xd65f03c0, 0xa9075bf5, 0xaa0103f6, 0x52800021, 0xa90863f7, 0xaa0303f5, 0x2a0203f7, 0xf944dec0,
    0x3901e261, 0x2a0203e1, 0x97f754d7, 0xaa0003f4, 0xf9401a60, 0xb4000080, 0x97d5509f, 0xeb00029f,
    0x540016e0, 0xaa1503e0, 0x52861f42, 0x52800001, 0x97b6b5e9, 0x910063f8,
};
constexpr uint32_t kOpenEffectMask[46] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff,
};


inline uint64_t findOpenEffect()                        // after readRegions()
{
    uint64_t hit = 0;
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return 0;
    std::vector<unsigned char> buf(kChunk);
    int n = 0;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, buf.data(), sizeof kOpenEffect - 4, [&](uint64_t base, const unsigned char* b, size_t size)
            {
                for (size_t o = 0; o + sizeof kOpenEffect <= size; o += 4)
                {
                    uint32_t v[46];
                    memcpy(v, b + o, 8);
                    if (v[0] != kOpenEffect[0] || v[1] != kOpenEffect[1]) continue;
                    memcpy(v, b + o, sizeof v);
                    if (looksLike(v, kOpenEffect, kOpenEffectMask, 46)) { hit = base + o; ++n; }
                }
            });
    if (n != 1) hit = 0;
#endif
    return hit;
}

// the one object of this class the engine points to, 0 = none or several
inline uint64_t inEngine(const char* mangled)
{
    uint64_t found = 0;
    for (uint64_t o = 8; g_engine && o < 0x1800; o += 8)
    {
        const uint64_t p = peek(g_engine + o);
        if (p < 0x10000 || (p & 7) || p == found || !isClass(p, mangled)) continue;
        if (found) return 0;
        found = p;
    }
    return found;
}

// 1 done or possible (page -1), 0 not in this firmware, -1 wrong thread, -2 another track or no effect there
inline void openEffect(int page, int64_t slot, int64_t h1, int64_t h2, int64_t* vals)
{
    int64_t now[5] = {};
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    if ((pid_t)syscall(SYS_gettid) != getpid()) { vals[0] = -1; return; }
    const uint64_t effects = g_open ? inEngine("7Effects") : 0, mode = effects ? inEngine("10EngineMode") : 0;
    vals[1] = g_open != 0; vals[2] = effects != 0; vals[3] = mode != 0;
    if (!mode) return;
    if (page < 0) { vals[0] = 1; return; }
    readInsert(page, slot, h1, h2, now);
    vals[0] = -2;
    if (!(now[0] & 1 << 9)) return;
    const uint64_t prog = programOf(g_routes[page].track);
    vals[0] = 1;
    ((void (*)(void*, void*, int, void*))(uintptr_t)g_open)((void*)(uintptr_t)effects, (void*)(uintptr_t)(prog + kMixable), (int)slot, (void*)(uintptr_t)mode);
}

// ---- one clip, one row, the arrangement ------------------------------------------------------------------
// cmd 24-28. Reading: MpcClipLanes hands out the clip itself (+0x30) and what a row has. The values are properties of the clip,
// at the same places in 3.10.0.49, 3.10.1.12 and 3.11.0.12. Setting: the functions the screen of the MPC calls, so Undo knows
// them. Those of a clip are not virtual. They are searched by their code (three look the same, two others too); which is which
// says the command each of them makes.
constexpr uint64_t kLanesClip = 0x30, kRowColour = 0x160, kRowName = 0x168, kFollowGet = 0x178, kFollowSet = 0x180;
constexpr uint64_t kSnapTake = 0x188, kSnapClear = 0x190, kTempoClear = 0x1a8, kSnapHas = 0x1b0, kTempoGet = 0x1b8;
constexpr uint64_t kLanesRows = 0x90, kLanesFactory = 0x2f0, kLanesSequences = 0x300, kSequenceNow = 0x1c8, kLanesKeys = 0x178;
constexpr uint64_t kClipSignature = 0x268, kSequenceSignature = 0xe0, kPunch = 0x4b, kPunchIn = 0xe4, kPunchOut = 0x12c;
constexpr int kCommandCall = 38;                        // the word that calls the constructor of the command
constexpr uint32_t kClipSet[40] = {
    0xd503233f, 0xd10203ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4, 0xb0030460, 0xf9442c00,
    0xa9045bf5, 0x2a0103f6, 0xf9401685, 0xa90563f7, 0xaa0303f8, 0xa9066bf9, 0xaa0203f7, 0x2a0403f9,
    0xf949f8ba, 0xf9003bfb, 0xf949fcbb, 0xf9400001, 0xf9000fe1, 0xd2800001, 0xd2801200, 0x97b13ad6,
    0xaa0003f3, 0xaa0003f5, 0xb20003e1, 0xf002e520, 0x91014000, 0xf9000661, 0x2a1903e6, 0xf80106a0,
    0xaa1803e5, 0xaa1b03e4, 0xaa1a03e3, 0xaa1703e2, 0x2a1603e1, 0xaa1503e0, 0x97ffc05a, 0xd0030461,
};
constexpr uint32_t kClipSetMask[40] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0x9f00001f,
};
constexpr uint32_t kClipSwitch[40] = {
    0xd503233f, 0xd10203ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f4, 0xb0030460, 0xf9442c00,
    0xa9045bf5, 0xaa0203f6, 0xf9401685, 0xa90563f7, 0xaa0303f7, 0xa9066bf9, 0x12001c39, 0x2a0403f8,
    0xf949f8ba, 0xf9003bfb, 0xf949fcbb, 0xf9400001, 0xf9000fe1, 0xd2800001, 0xd2801100, 0x97b13b3f,
    0xaa0003f3, 0xaa1303f5, 0xb20003e1, 0xf002e520, 0x91006000, 0xf9000661, 0x2a1803e6, 0xf80106a0,
    0xaa1703e5, 0xaa1b03e4, 0xaa1a03e3, 0xaa1603e2, 0x2a1903e1, 0xaa1503e0, 0x97ffc15a, 0xd0030461,
};
constexpr uint32_t kClipSwitchMask[40] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0x9f00001f,
};
constexpr uint32_t kLoopStart[40] = {
    0xd503233f, 0xd101c3ff, 0xa9037bfd, 0x9100c3fd, 0xa90453f3, 0xaa0003f3, 0xb0030400, 0xf9442c00,
    0xa9055bf5, 0x2a0103f5, 0xf9401663, 0xf9400001, 0xf90017e1, 0xd2800001, 0xf940e474, 0xb4000094,
    0xb942d280, 0x6b15001f, 0x540001cc, 0xb0030400, 0xf9442c00, 0xf94017e2, 0xf9400001, 0xeb010042,
    0xd2800001, 0x54000a01, 0xa9437bfd, 0xa94453f3, 0xa9455bf5, 0x9101c3ff, 0xd50323bf, 0xd65f03c0,
    0xf9405260, 0xa90663f7, 0x910063f8, 0xaa1803e8, 0x97f65b7b, 0xf9400fe0, 0xb4000100, 0xf9401660,
};
constexpr uint32_t kLoopStartMask[40] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffffffff, 0xffffffff,
};
constexpr uint32_t kLoopEnd[34] = {
    0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd, 0xa90353f3, 0xaa0003f3, 0x2a0103f4, 0xd0030460,
    0xf9442c00, 0xa9045bf5, 0xf9401661, 0xf9400002, 0xf9000fe2, 0xd2800002, 0xf940e435, 0xb4000095,
    0xb9425aa0, 0x6b14001f, 0x540001cb, 0xd0030460, 0xf9442c00, 0xf9400fe2, 0xf9400001, 0xeb010042,
    0xd2800001, 0x540006c1, 0xa9427bfd, 0xa94353f3, 0xa9445bf5, 0x910183ff, 0xd50323bf, 0xd65f03c0,
    0xd2800e00, 0xf9002bf7,
};
constexpr uint32_t kLoopEndMask[34] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f,
    0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff,
};
constexpr uint32_t kTrackKey[14] = {
    0xd503245f, 0xd1402002, 0xf97f7842, 0xeb02003f, 0x54000142, 0xf940fc00, 0xa9408002, 0xcb020000,
    0xeb800c3f, 0x540000a2, 0xf8617840, 0xb4000060, 0x9121c000, 0xd65f03c0,
};

enum { kSetMode, kSetQuantise, kSetColour, kSetLegato, kSetLoop, kSetLoopStart, kSetLoopEnd };       // places in g_set
inline uint64_t g_lanes = 0, g_trackKey = 0;            // the vtable and the function that were checked

// ---- Q-Link mode and LEARN ------------------------------------------------------------------------------
// cmd 30-32. The engine holds an object that has the QLinkModeController at +0x158 and the ControlAssignmentProperties (LEARN with its
// boxes) at +0x08. The same places in 3.10.0.49, 3.10.1.12 and 3.11.0.12, only that object moves in the engine, so it is looked up by
// class. The functions are searched by their code, each is there once. What the settings of LEARN mean and how an assignment is
// laid out: found by the authors of MPC Sidekick (https://github.com/jhirn/mpc-sidekick, MIT).
constexpr uint64_t kOwnerController = 0x158, kOwnerLearn = 0x08, kModeNow = 0xb8;
constexpr uint64_t kLearnOn = 0x38, kLearnAdd = 0x58, kLearnRange = 0x78, kLearnBehaviour = 0x98, kFlagValue = 0x1b, kIntValue = 0x1c;
constexpr uint64_t kGroupTargets = 0x138, kGroupControl = 0xe8, kGroupRemove = 0x1b0, kControlTargets = 0x3b8;
constexpr int kLoadAdd = 35, kLoadRange = 46, kLoadBehaviour = 57;      // the words of kQLoad that call the setters
constexpr uint32_t kQMode[31] = {
    0xd503233f, 0xa9be7bfd, 0x910003fd, 0xa90153f3, 0xaa0003f3, 0xaa0103f4, 0xf944d000, 0xb9400021,
    0xb9405000, 0x7100383f, 0x540000c0, 0x9101a260, 0xa94153f3, 0xa8c27bfd, 0xd50323bf, 0x17ff07b9,
    0x94235e10, 0x360000e0, 0xb9400281, 0x9101a260, 0xa94153f3, 0xa8c27bfd, 0xd50323bf, 0x17ff07b1,
    0xf944ee60, 0xb9401c01, 0x9101a260, 0xa94153f3, 0xa8c27bfd, 0xd50323bf, 0x17ff07aa,
};
constexpr uint32_t kQModeMask[31] = {
    0xffffffff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xfc000000, 0xffffffff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
    0xffc003ff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff, 0xffffffff, 0xfc000000,
};
constexpr uint32_t kQLoad[58] = {
    0xd503233f, 0xd10103ff, 0x900313e2, 0xf9442c42, 0xa9017bfd, 0x910043fd, 0xa90253f3, 0xaa0003f3,
    0xaa0103f4, 0xf9001bf5, 0x910003f5, 0x90018cc1, 0x910c0021, 0xf9400040, 0xf90007e0, 0xd2800000,
    0xaa1503e0, 0x97c94601, 0xf94003e1, 0x52800022, 0xaa1403e0, 0x97c9bab3, 0x2a0003e1, 0x91006260,
    0x97e40000, 0xaa1503e0, 0x90018cc1, 0x910ce021, 0x97c945f6, 0xf94003e1, 0x52800002, 0xaa1403e0,
    0x97c9baa8, 0x2a0003e1, 0x91016260, 0x94000195, 0xaa1503e0, 0x90018cc1, 0x910da021, 0x97c945eb,
    0xf94003e1, 0x52800002, 0xaa1403e0, 0x97c9bacf, 0x2a0003e1, 0x9101e260, 0x97daea82, 0xaa1503e0,
    0x90018cc1, 0x910e4021, 0x97c945e0, 0xf94003e1, 0x52800002, 0xaa1403e0, 0x97c9ba92, 0x2a0003e1,
    0x91026260, 0x940001d7,
};
constexpr uint32_t kQLoadMask[58] = {
    0xffffffff, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xffffffff, 0xffc003ff, 0x9f00001f, 0xffc003ff, 0xffc003ff, 0xffffffff, 0xffffffff,
    0xffffffff, 0xfc000000, 0xffc003ff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffc003ff,
    0xfc000000, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xfc000000, 0xffc003ff, 0xffffffff, 0xffffffff,
    0xfc000000, 0xffffffff, 0xffc003ff, 0xfc000000, 0xffffffff, 0x9f00001f, 0xffc003ff, 0xfc000000,
    0xffc003ff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff, 0xffc003ff, 0xfc000000, 0xffffffff,
    0x9f00001f, 0xffc003ff, 0xfc000000, 0xffc003ff, 0xffffffff, 0xffffffff, 0xfc000000, 0xffffffff,
    0xffc003ff, 0xfc000000,
};
constexpr uint32_t kQGroup[30] = {
    0xd503245f, 0x51000821, 0x71002c3f, 0x54000069, 0xf940d000, 0x17ffe59c, 0xd001afa2, 0x912d5042,
    0x38614842, 0x10000061, 0x8b228822, 0xd61f0040, 0xd503249f, 0xf940f400, 0xd65f03c0, 0xd503249f,
    0xf940f800, 0xd65f03c0, 0xd503249f, 0xf940d400, 0x17ffe58d, 0xd503249f, 0xf940cc00, 0x17ffe58a,
    0xd503249f, 0xf940c800, 0x17ffe587, 0xd503249f, 0xf940c400, 0x17ffe584,
};
constexpr uint32_t kQGroupMask[30] = {
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff, 0xfc000000, 0x9f00001f, 0xffc003ff,
    0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffc003ff, 0xffffffff, 0xffffffff,
    0xffc003ff, 0xffffffff, 0xffffffff, 0xffc003ff, 0xfc000000, 0xffffffff, 0xffc003ff, 0xfc000000,
    0xffffffff, 0xffc003ff, 0xfc000000, 0xffffffff, 0xffc003ff, 0xfc000000,
};

inline uint64_t g_qGroup = 0;                           // the vtable of a group whose functions were checked

struct QLinks { uint64_t controller = 0, learn = 0; int32_t mode = -1, add = -1, behaviour = -1; uint8_t on = 9, range = 9; };

inline bool readQLinks(uint64_t owner, QLinks& q)
{
    auto get = [](uint64_t at, auto& v) { return vstPeek(&v, (const void*)(uintptr_t)at, sizeof v); };
    q.controller = peek(owner + kOwnerController); q.learn = peek(owner + kOwnerLearn);
    if (q.controller < 0x10000 || q.learn < 0x10000 || (q.controller & 7) || (q.learn & 7) || !isClass(q.controller, "19QLinkModeController")) return false;
    for (const uint64_t p : { kLearnOn, kLearnAdd, kLearnRange, kLearnBehaviour }) if (peek(q.learn + p + 0x10) < 0x10000) return false;   // its listeners
    return get(q.controller + kModeNow, q.mode) && get(q.learn + kLearnOn + kFlagValue, q.on) && get(q.learn + kLearnRange + kFlagValue, q.range)
        && get(q.learn + kLearnAdd + kIntValue, q.add) && get(q.learn + kLearnBehaviour + kIntValue, q.behaviour)
        && q.mode >= 0 && q.mode < 15 && q.on < 2 && q.range < 2 && q.add >= 0 && q.add < 2 && q.behaviour >= 0 && q.behaviour < 3;
}

// 1 fine, 0 not in this firmware (vals[1] says why), -1 wrong thread, -2 still looking for the engine
inline int qlinks(QLinks& q, int64_t* vals)
{
    static uint64_t at = 0;                             // where the engine keeps that object
    if ((pid_t)syscall(SYS_gettid) != getpid()) return -1;
    if (!engineThere())
    {
        const int now = routeState.load(std::memory_order_acquire);
        if (now == 2)                                   // a scan of cmd 11 stays there for whoever asked for it
        {
            const bool mine = g_scanMine;
            takeScan(false);
            if (mine) routeState.store(0);
        }
        else
        {
            if (now == 0)
            {
                pin();
                g_scanMine = true;
                routeState.store(1);
                try { std::thread(workRoutes).detach(); } catch (...) { routeState.store(0); }
            }
            return -2;
        }
        vals[1] = 1;
        if (!engineThere()) return 0;
    }
    vals[1] = 2;
    for (const uint64_t fn : g_q) if (!fn) return 0;
    if (at && readQLinks(peek(g_engine + at), q)) return 1;
    int n = 0;
    uint64_t last = 0;
    for (uint64_t o = 8; o < 0x1800; o += 8)
    {
        const uint64_t p = peek(g_engine + o);
        QLinks x;
        if (p < 0x10000 || (p & 7) || p == last || !readQLinks(p, x)) continue;
        q = x; at = o; last = p; ++n;
    }
    vals[1] = 3;
    if (n != 1) at = 0;
    return n == 1;
}

inline uint64_t groupOf(const QLinks& q)                // where the Q-Links of the mode now have their assignments, 0 = it has none
{
    if (q.mode < 1 || q.mode > 6) return 0;
    const uint64_t g = ((uint64_t (*)(void*, int))(uintptr_t)g_q[kQGroupOf])((void*)(uintptr_t)q.controller, q.mode), i = g ? g + kGroupTargets : 0, vt = i ? peek(i) : 0;
    if (!vt || vt == g_qGroup) return vt ? i : 0;
#if defined(__aarch64__)
    uint32_t c[3], r[9];
    const uint64_t get = peek(vt + kGroupControl), remove = peek(vt + kGroupRemove);
    if (!isClass(i, "30UndoableAssignableControlGroup") || !get || !remove || (get & 3) || (remove & 3)
        || !vstPeek(c, (const void*)(uintptr_t)get, sizeof c) || !vstPeek(r, (const void*)(uintptr_t)remove, sizeof r)
        || c[0] != 0xd503233f || c[1] != 0xd100c3ff || c[2] != 0x91028000 || r[0] != 0xd503233f || r[1] != 0xa9bd7bfd || r[8] != 0xf941b675) return 0;
    g_qGroup = vt;
    return i;
#else
    return 0;
#endif
}

inline HostRef controlOf(uint64_t group, int64_t i)
{
    if (!group || i < 0 || i > 15) return {};
    return ((HostRef (*)(const void*, uint64_t))(uintptr_t)peek(peek(group) + kGroupControl))((const void*)(uintptr_t)group, (uint64_t)i);
}

inline int64_t targetsOf(const void* control, uint64_t& first)
{
    first = peek((uint64_t)(uintptr_t)control + kControlTargets);
    const uint64_t end = peek((uint64_t)(uintptr_t)control + kControlTargets + 8);
    return first && end >= first && (end - first) % 16 == 0 && end - first <= 16 * 64 ? (int64_t)(end - first) / 16 : 0;
}

inline bool readTarget(uint64_t first, int64_t n, int64_t* vals)        // vals[1] parameter, [2] type, [3] which track
{
    int32_t param = 0, type = 0;
    const uint64_t w = peek(first + (uint64_t)n * 16), d = w && isClass(w, "24ProjectControlAssignment") ? peek(w + 0x10) : 0;
    if (!d || !vstPeek(&param, (const void*)(uintptr_t)(d + 0x08), 4) || !vstPeek(&type, (const void*)(uintptr_t)(d + 0x18), 4)) return false;
    vals[1] = param; vals[2] = type; vals[3] = (int64_t)peek(d + 0x10);
    return true;
}

// cmd 30: Q-Link i (0-15, -1 = none)
inline void readLearn(int64_t i, int64_t* vals)
{
    for (int k = 0; k < 5; ++k) vals[k] = 0;
    QLinks q;
    if ((vals[0] = qlinks(q, vals)) != 1) return;
    vals[1] = q.mode | q.on << 8 | (q.add == 0) << 9 | q.range << 10 | q.behaviour << 12;
    vals[2] = -1;
    const uint64_t group = i < 0 ? 0 : groupOf(q);
    uint64_t first = 0;
    if (const HostRef c = controlOf(group, i)) vals[2] = targetsOf(c.get(), first);
}

// cmd 31: one assignment
inline void readAssignment(int64_t i, int64_t n, int64_t* vals)
{
    for (int k = 0; k < 5; ++k) vals[k] = 0;
    QLinks q;
    if ((vals[0] = qlinks(q, vals)) != 1) return;
    vals[1] = 0;
    uint64_t first = 0;
    const HostRef c = controlOf(groupOf(q), i);
    if (!c || n < 0 || n >= targetsOf(c.get(), first) || !readTarget(first, n, vals)) vals[0] = -3;
}

// cmd 32: one change. status as above, -3 no such value or assignment
inline void changeLearn(int64_t what, int64_t value, int64_t n, int64_t param, int64_t* vals)
{
    for (int k = 0; k < 5; ++k) vals[k] = 0;
    QLinks q;
    if ((vals[0] = qlinks(q, vals)) != 1) return;
    vals[1] = 0;
    auto set = [&](int fn, uint64_t property) { ((void (*)(void*, int))(uintptr_t)g_q[fn])((void*)(uintptr_t)(q.learn + property), (int)value); };
    vals[0] = -3;
    if (what == 0 && value >= 0 && value < 15)
    {
        const int to = (int)value;
        ((void (*)(void*, const int*))(uintptr_t)g_q[kQSetMode])((void*)(uintptr_t)q.controller, &to);
    }
    else if (what == 1 && (value == 0 || value == 1)) set(kQSetFlag, kLearnOn);
    else if (what == 2 && (value == 0 || value == 1)) { value = !value; set(kQSetAdd, kLearnAdd); }     // the MPC keeps 0 = Add
    else if (what == 3 && (value == 0 || value == 1)) set(kQSetFlag, kLearnRange);
    else if (what == 4 && value >= 0 && value < 3) set(kQSetBehaviour, kLearnBehaviour);
    else if (what == 5)
    {
        uint64_t first = 0;
        int64_t is[5] = {};
        const uint64_t group = groupOf(q);
        const HostRef c = controlOf(group, value);
        if (!c || n < 0 || n >= targetsOf(c.get(), first) || !readTarget(first, n, is) || is[1] != param) return;
        ((void (*)(void*, void*, int))(uintptr_t)peek(peek(group) + kGroupRemove))((void*)(uintptr_t)group, c.get(), (int)n);
    }
    else return;
    vals[0] = 1;
}

#if defined(__aarch64__)
inline uint64_t callAt(uint64_t at)                     // where the bl at this address goes
{
    uint32_t c = 0;
    if (!vstPeek(&c, (const void*)(uintptr_t)at, 4) || c >> 26 != 0x25) return 0;
    const int64_t words = (int64_t)(c & 0x3ffffff) - (c & 0x2000000 ? 0x4000000 : 0);
    return at + (uint64_t)(words * 4);
}
inline bool makes(uint64_t fn, const std::vector<uint64_t>& vts)        // does this code load the address of one of these vtables?
{
    uint32_t v[80];
    uint64_t page[32] = {};
    if (!fn || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v)) return false;
    for (int i = 0; i < 80; ++i)
    {
        const uint32_t w = v[i];
        if ((w & 0x9f000000) == 0x90000000)
        {
            const int64_t imm = (int64_t)((uint64_t)((w >> 5 & 0x7ffff) << 2 | (w >> 29 & 3)) << 43) >> 31;
            page[w & 31] = ((fn + (uint64_t)i * 4) & ~0xfffULL) + (uint64_t)imm;
        }
        else if ((w & 0xffc00000) == 0x91000000 && page[w >> 5 & 31]
                 && std::find(vts.begin(), vts.end(), page[w >> 5 & 31] + (w >> 10 & 0xfff)) != vts.end()) return true;
    }
    return false;
}
#endif

inline void findSetters()                               // after readRegions()
{
#if defined(__aarch64__)
    char exe[160] = {};
    if (readlink("/proc/self/exe", exe, sizeof exe - 1) <= 0) return;
    std::vector<unsigned char> buf(kChunk);
    std::vector<uint64_t> ints, bools, start, end, qmode, qload, qgroup;
    for (const Region& r : regions())
        if (r.readable && !strcmp(r.name, exe))
            chunks(r, buf.data(), sizeof kClipSet - 4, [&](uint64_t base, const unsigned char* b, size_t size)
            {
                for (size_t o = 0; o + sizeof kClipSet <= size; o += 4)
                {
                    uint32_t v[40];
                    memcpy(v, b + o, 8);
                    if (v[0] == kQGroup[0] && v[1] == kQGroup[1])
                    {
                        memcpy(v, b + o, sizeof v);
                        if (looksLike(v, kQGroup, kQGroupMask, 30)) qgroup.push_back(base + o);
                    }
                    if (v[0] != kClipSet[0] || (v[1] != kClipSet[1] && v[1] != kLoopStart[1] && v[1] != kLoopEnd[1] && v[1] != kQMode[1] && v[1] != kQLoad[1])) continue;
                    memcpy(v, b + o, sizeof v);
                    if (looksLike(v, kClipSet, kClipSetMask, 40)) ints.push_back(base + o);
                    else if (looksLike(v, kClipSwitch, kClipSwitchMask, 40)) bools.push_back(base + o);
                    else if (looksLike(v, kLoopStart, kLoopStartMask, 40)) start.push_back(base + o);
                    else if (looksLike(v, kLoopEnd, kLoopEndMask, 34)) end.push_back(base + o);
                    else if (looksLike(v, kQMode, kQModeMask, 31)) qmode.push_back(base + o);
                    else if (looksLike(v, kQLoad, kQLoadMask, 40))      // another one begins like it
                    {
                        uint32_t all[58];
                        if (vstPeek(all, (const void*)(uintptr_t)(base + o), sizeof all) && looksLike(all, kQLoad, kQLoadMask, 58)) qload.push_back(base + o);
                    }
                }
            });
    if (qmode.size() == 1 && qload.size() == 1 && qgroup.size() == 1)
    {
        const uint64_t f[kQCount] = { qmode[0], qgroup[0], callAt(qload[0] + kLoadAdd * 4), callAt(qload[0] + kLoadRange * 4), callAt(qload[0] + kLoadBehaviour * 4) };
        // How the three setters begin. MPC Sidekick replaces the first four words of one with a jump to its own code and goes on behind
        // them, so either is fine; the words after that are never touched. Word 12 reads the old value: a byte or an int.
        const uint32_t head[4] = { 0xd503233f, 0xd10183ff, 0xa9027bfd, 0x910083fd }, jump[2] = { 0x58000050, 0xd61f0200 };
        bool good = true;
        for (int i = kQSetAdd; i < kQCount; ++i)
        {
            uint32_t v[13];
            good = good && f[i] && vstPeek(v, (const void*)(uintptr_t)f[i], sizeof v) && (!memcmp(v, head, sizeof head) || !memcmp(v, jump, sizeof jump))
                && v[4] == 0xa90353f3 && v[5] == 0xaa0003f4 && v[8] == 0xa9045bf5 && v[10] == 0xa90563f7 && v[12] == (i == kQSetFlag ? 0x39406e81 : 0xb9401e81);
        }
        if (good) memcpy(scannedQ, f, sizeof scannedQ);
    }
    if (start.size() == 1 && end.size() == 1) { scannedSet[kSetLoopStart] = start[0]; scannedSet[kSetLoopEnd] = end[0]; }
    const struct { int what; const char* command; const std::vector<uint64_t>& in; } all[] = {
        { kSetMode, "24SetClipLaunchModeCommand", ints }, { kSetQuantise, "28SetClipLaunchQuantiseCommand", ints },
        { kSetColour, "20SetClipColourCommand", ints }, { kSetLegato, "20SetClipLegatoCommand", bools }, { kSetLoop, "18SetClipLoopCommand", bools } };
    for (const auto& a : all)
    {
        const std::vector<uint64_t> vts = findVtables(a.command, buf.data());
        int n = 0;
        for (const uint64_t fn : a.in) if (makes(callAt(fn + kCommandCall * 4), vts)) { scannedSet[a.what] = fn; ++n; }
        if (n != 1) scannedSet[a.what] = 0;
    }
#endif
}

// the functions of MpcClipLanes used here are where they should be
inline bool lanesKnown(uint64_t vt)
{
    if (vt && vt == g_lanes) return true;
#if defined(__aarch64__)
    static const struct { uint64_t slot; int word; uint32_t is; } known[] = {
        { kLanesClip, 0, 0xd503233f }, { kLanesClip, 6, 0xf9403404 }, { kRowColour, 5, 0xf9404800 }, { kRowName, 5, 0xf9404800 },
        { kFollowGet, 6, 0xf9418c00 }, { kFollowSet, 6, 0xf941bc00 } };
    uint32_t v[8];
    for (const auto& k : known)
    {
        const uint64_t fn = peek(vt + k.slot);
        if (!fn || (fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) || v[k.word] != k.is) return false;
    }
    // five that only hand on to the object with the snapshots: ldr x0, [x0, #784]; ldr x2, [x0]; ldr x2, [x2, #its slot]; br
    for (const uint64_t slot : { kSnapTake, kSnapClear, kTempoClear, kSnapHas })
    {
        const uint32_t want[6] = { 0xd503245f, 0xf9418800, 0xf9400002, (uint32_t)(0xf9400042 | ((slot - kSnapTake + 16) / 8) << 10), 0xaa0203f0, 0xd61f0200 };
        const uint64_t fn = peek(vt + slot);
        if (!fn || (fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof want) || memcmp(v, want, sizeof want)) return false;
    }
    const uint32_t tempo[8] = { 0xd503245f, 0xf9418800, 0xd10043ff, 0xf9400002, 0xf9402042, 0x910043ff, 0xaa0203f0, 0xd61f0200 };
    const uint64_t fn = peek(vt + kTempoGet);
    if (!fn || (fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) || memcmp(v, tempo, sizeof v)) return false;
    g_lanes = vt;
    return true;
#else
    return false;
#endif
}

struct Follow { int64_t pos; int32_t action; int32_t pad; uint8_t valid; uint8_t rest[7]; };     // std::optional of 24 bytes, comes back through x8
static_assert(sizeof(Follow) == 24, "returned through memory");
struct Bbt { int32_t bar, beat, pulse; };

struct Matrix { uint64_t lanes = 0, vt = 0; const Layout* layout = nullptr; void* self() const { return (void*)(uintptr_t)lanes; } };

// 1 there, 0 not in this firmware, -1 wrong thread
inline int matrix(Matrix& m)
{
    if ((pid_t)syscall(SYS_gettid) != getpid()) return -1;
    m.layout = engineThere() ? layoutOf(g_engine) : nullptr;
    m.lanes = m.layout ? lanesOf(g_engine, *m.layout) : 0;
    m.vt = m.lanes ? peek(m.lanes) : 0;
    return m.vt && lanesKnown(m.vt);
}

// beats of a bar | pulses of a beat << 16: the first entry of the list of time signatures; 0 = not known
inline int64_t signatureOf(uint64_t map)
{
    const uint64_t list = peek(map + 8), node = list ? peek(list + 0x30) : 0;
    int32_t v[2] = {};
    if (!node || node == list + 0x30 || !vstPeek(v, (const void*)(uintptr_t)(node + 0x10), sizeof v)) return 0;
    return v[0] > 0 && v[0] < 100 && v[1] >= 30 && v[1] <= 3840 ? v[0] | v[1] << 16 : 0;
}

constexpr uint64_t kClipLoop = 0x510, kClipLegato = 0x568;

inline uint64_t rowsOf(const Matrix& m) { const uint64_t n = peek(m.lanes + kLanesRows); return n < 4096 ? n : 0; }

inline HostRef clipAt(const Matrix& m, int64_t col, int64_t row)
{
    if (col < 0 || row < 1 || (uint64_t)col >= peek(m.lanes + kLanesColumns) || row >= (int64_t)rowsOf(m)) return {};
    return ((HostRef (*)(const void*, uint64_t, uint64_t))(uintptr_t)peek(m.vt + kLanesClip))(m.self(), (uint64_t)col, (uint64_t)row);
}

struct Clip { int32_t start = 0, end = 0, loopStart = 0, loopEnd = 0, quantise = -1, mode = -1; uint32_t colour = 0; uint8_t loop = 9, legato = 9; };

inline bool readClip(const void* clip, Clip& c)
{
    const uint64_t p = (uint64_t)(uintptr_t)clip;
    auto get = [&](uint64_t at, auto& v) { return vstPeek(&v, (const void*)(uintptr_t)(p + at), sizeof v); };
    return p && get(0x328, c.start) && get(0x3a0, c.end) && get(0x418, c.loopStart) && get(0x490, c.loopEnd) && get(0x2d0, c.quantise)
        && get(0x5c0, c.mode) && get(0x618, c.colour) && get(kClipLoop, c.loop) && get(kClipLegato, c.legato)
        && c.quantise >= 0 && c.quantise < 12 && c.mode >= 0 && c.mode < 2 && c.loop < 2 && c.legato < 2 && c.end >= c.start;
}

// cmd 24: a clip. vals: status, start | end << 32, loop start | loop end << 32, colour | quantization << 32 | mode << 40 | loop << 44 |
// legato << 45 | what can be set << 48 (one bit for each of kSet...), time signature. status -2 = no clip, -3 = it looks different
inline void clip(int64_t col, int64_t row, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Matrix m;
    if ((vals[0] = matrix(m)) != 1) return;
    const HostRef p = clipAt(m, col, row);
    Clip c;
    if (!p) { vals[0] = -2; return; }
    if (!readClip(p.get(), c)) { vals[0] = -3; return; }
    int64_t can = 0;
    for (int i = 0; i < kSetCount; ++i) can |= (int64_t)(g_set[i] != 0) << i;
    vals[1] = (int64_t)(uint32_t)c.start | (int64_t)c.end << 32;
    vals[2] = (int64_t)(uint32_t)c.loopStart | (int64_t)c.loopEnd << 32;
    vals[3] = (int64_t)c.colour | (int64_t)c.quantise << 32 | (int64_t)c.mode << 40 | (int64_t)c.loop << 44 | (int64_t)c.legato << 45 | can << 48;
    vals[4] = signatureOf((uint64_t)(uintptr_t)p.get() + kClipSignature);
}

// cmd 25: a row. vals: status, colour | known << 32, follow action: pulses | (action + 1) << 32 (0 = none), tempo as float | set << 32 |
// snapshot << 33, 0.  cmd 26: its name, 32 bytes with zeros at the end
inline void row(int cmd, int64_t r, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Matrix m;
    if ((vals[0] = matrix(m)) != 1) return;
    if (r < 0 || r >= (int64_t)rowsOf(m)) { vals[0] = -2; return; }
    if (cmd == 26)
    {
        const uint64_t s = ((uint64_t (*)(const void*, uint64_t))(uintptr_t)peek(m.vt + kRowName))(m.self(), (uint64_t)r), text = s ? peek(s) : 0;
        char name[33] = {};
        if (text) for (int i = 0; i < 32 && vstPeek(name + i, (const void*)(uintptr_t)(text + (uint64_t)i), 1) && name[i]; ++i) {}
        const size_t len = strnlen(name, 32);
        memset(name + len, 0, sizeof name - len);
        memcpy(vals + 1, name, 32);
        return;
    }
    const uint64_t colour = ((uint64_t (*)(const void*, uint64_t))(uintptr_t)peek(m.vt + kRowColour))(m.self(), (uint64_t)r);
    const Follow f = ((Follow (*)(const void*, uint64_t))(uintptr_t)peek(m.vt + kFollowGet))(m.self(), (uint64_t)r);
    vals[1] = colour >> 32 & 1 ? (int64_t)(colour & 0x1ffffffffULL) : 0;
    if (f.valid == 1 && f.action >= 0 && f.action < 9 + 4096) vals[2] = (int64_t)((uint64_t)f.pos & 0xffffffffULL) | (int64_t)(f.action + 1) << 32;
    if (r > 0)                                          // the arrangement has neither
    {
        const uint64_t tempo = ((uint64_t (*)(const void*, uint64_t))(uintptr_t)peek(m.vt + kTempoGet))(m.self(), (uint64_t)r);
        const uint64_t snap = ((uint64_t (*)(const void*, uint64_t))(uintptr_t)peek(m.vt + kSnapHas))(m.self(), (uint64_t)r) & 1;
        vals[3] = (tempo >> 32 & 1 ? (int64_t)(tempo & 0x1ffffffffULL) : 0) | (int64_t)snap << 33;
    }
}

inline uint64_t sequenceOf(const Matrix& m)
{
    const uint64_t all = peek(m.lanes + kLanesSequences);
    return all ? peek(all + kSequenceNow) : 0;
}

// cmd 27: the arrangement. vals: status, loop start | loop end << 32, punch in, punch out (bar | beat << 20 | pulse << 32, from 0; punch in
// has the switch in bit 62), time signature
inline void arrangement(int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Matrix m;
    if ((vals[0] = matrix(m)) != 1) return;
    const uint64_t s = sequenceOf(m);
    int32_t from = 0, to = 0;
    if (!s || !vstPeek(&from, (const void*)(uintptr_t)(s + 0x258), 4) || !vstPeek(&to, (const void*)(uintptr_t)(s + 0x2d0), 4)) { vals[0] = 0; return; }
    vals[1] = (int64_t)(uint32_t)from | (int64_t)to << 32;
    vals[4] = signatureOf(s + kSequenceSignature);
    const uint64_t seq = peek(g_engine + m.layout->sequencer), all = seq ? peek(seq + m.layout->recorder) : 0, head = all ? peek(all + kRecorderHead) : 0;
    const uint64_t rec = head ? peek(head + kRecorderSettings) : 0;
    uint8_t on = 9;
    Bbt a = {}, b = {};
    auto fine = [](const Bbt& x) { return x.bar >= 0 && x.bar < 1 << 20 && x.beat >= 0 && x.beat < 100 && x.pulse >= 0 && x.pulse < 4000; };
    auto pack = [](const Bbt& x) { return (int64_t)x.bar | (int64_t)x.beat << 20 | (int64_t)x.pulse << 32; };
    vals[2] = vals[3] = -1;
    if (!rec || !vstPeek(&on, (const void*)(uintptr_t)(rec + kPunch), 1) || on > 1 || !vstPeek(&a, (const void*)(uintptr_t)(rec + kPunchIn), sizeof a)
        || !vstPeek(&b, (const void*)(uintptr_t)(rec + kPunchOut), sizeof b) || !fine(a) || !fine(b)) return;
    vals[2] = pack(a) | (int64_t)on << 62;
    vals[3] = pack(b);
}

inline uint64_t keyOf(const Matrix& m, int64_t col)     // how the commands name a track
{
    const uint64_t part = m.lanes + kLanesKeys, vt = peek(part), fn = vt ? peek(vt + 0x20) : 0;
#if defined(__aarch64__)
    uint32_t v[14];
    if (fn != g_trackKey && (!fn || (fn & 3) || !vstPeek(v, (const void*)(uintptr_t)fn, sizeof v) || memcmp(v, kTrackKey, sizeof v))) return 0;
    g_trackKey = fn;
#endif
    return fn && fn == g_trackKey ? ((uint64_t (*)(const void*, uint64_t))(uintptr_t)fn)((const void*)(uintptr_t)part, (uint64_t)col) : 0;
}

// cmd 28: sets one of these. what: 0-4 of the clip (kSet...), 5 and 6 start and end of the loop of the arrangement, 16 follow action
// (value = action, extra = pulses; value -1 = none), 17 take a snapshot, 18 clear it, 19 no tempo of its own. where = column | row << 16.
// status 1 sent, 0 not in this firmware, -1 wrong thread, -2 no such clip, row or value
inline void change(int64_t what, int64_t where, int64_t value, int64_t extra, int64_t* vals)
{
    for (int i = 0; i < 5; ++i) vals[i] = 0;
    Matrix m;
    if ((vals[0] = matrix(m)) != 1) return;
    const int64_t col = where & 0xffff, r = where >> 16;
    const uint64_t factory = peek(m.lanes + kLanesFactory);
    vals[0] = 0;
    if (!factory) return;
    if (what >= 0 && what < kSetLoopStart)
    {
        if (!g_set[what]) return;
        vals[0] = -2;
        Clip c;
        const HostRef p = clipAt(m, col, r);
        if (!p || !readClip(p.get(), c)) return;
        if (what == kSetQuantise ? value < 0 || value > 11 : what == kSetColour ? value < 0 || value > 0xffffffffLL : value < 0 || value > 1) return;
        const uint64_t key = keyOf(m, col);
        vals[0] = 0;
        if (!key) return;
        ((void (*)(void*, int, uint64_t, const void*, int))(uintptr_t)g_set[what])((void*)(uintptr_t)factory, (int)(uint32_t)value, 0, (const void*)(uintptr_t)key, (int)r);
    }
    else if (what == kSetLoopStart || what == kSetLoopEnd)
    {
        const uint64_t s = sequenceOf(m);
        if (!g_set[what] || !s) return;
        vals[0] = -2;
        if (value < 0 || value > 0x7fffffff) return;
        ((void (*)(void*, int))(uintptr_t)g_set[what])((void*)(uintptr_t)factory, (int)value);
    }
    else
    {
        vals[0] = -2;
        if (r < 1 || r >= (int64_t)rowsOf(m)) return;
        if (what == 16)
        {
            Follow f = {};
            if (value >= 0)
            {
                if (value > 8 && value - 9 >= (int64_t)rowsOf(m)) return;
                if (extra < 120 || extra > 0x7fffffff) return;      // the MPC does not take less than 1/32
                f.pos = extra; f.action = (int32_t)value; f.valid = 1;
            }
            ((void (*)(void*, uint64_t, const Follow*))(uintptr_t)peek(m.vt + kFollowSet))(m.self(), (uint64_t)r, &f);
        }
        else if (what >= 17 && what <= 19)
            ((void (*)(void*, uint64_t))(uintptr_t)peek(m.vt + (what == 17 ? kSnapTake : what == 18 ? kSnapClear : kTempoClear)))(m.self(), (uint64_t)r);
        else return;
    }
    vals[0] = 1;
}

}   // namespace livelib
#endif
