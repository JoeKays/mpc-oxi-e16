// Stand-ins for the objects of the MPC, with its class names and offsets. Include after oxie16_trackmap.h.
#pragma once

// like the host: the plugin pointer lives in a secondary base of InsertEffect at +0xa0 ...
struct InsBase { virtual ~InsBase() {} char pad[0x98] = {}; };
struct InsSecond { virtual ~InsSecond() {} uint64_t pad[5] = {}; uint64_t plugin = 0; char tail[0x260] = {}; };
struct InsertEffect : InsBase, InsSecond {};
struct Inserts { virtual ~Inserts() {} char pad[0xb8] = {}; std::vector<InsertEffect*> slots; char tail[0x400] = {}; };
struct Program { virtual ~Program() {} char pad[0xa28] = {}; Inserts* inserts = nullptr; char tail[0x400] = {}; };
static_assert(sizeof(Program) == 0xa30 + 8 + 0x400, "inserts at +0xa30");
struct TrackX { uint64_t pad[20] = {}; Program* owner = nullptr; };
// ... and name, X and the program of a mixer channel live in a secondary base of 5Track
struct TrackView;
struct TrackHead { virtual ~TrackHead() {} char pad[0x7f8] = {}; TrackView* sendTo = nullptr; char pad2[0x10] = {}; };   // the pointer at +0x800
static_assert(sizeof(TrackHead) == 0x818, "the second base at +0x818");
struct TrackView
{
    virtual ~TrackView() {}
    char pad0[0x50] = {};
    const char* name = nullptr;          // +0x58
    char pad1[0x118] = {};
    TrackX* x = nullptr;                 // +0x178
    char pad2[0x270] = {};
    Program* strip = nullptr;            // +0x3f0
    int type = 0;                        // +0x3f8
    char tail[0x7c] = {};
};
struct Track : TrackHead, TrackView {};

static Program* programWith(AEffect* fx, size_t slot)
{
    InsertEffect* effect = new InsertEffect; effect->plugin = (uint64_t)fx->resvd2;
    Inserts* list = new Inserts; list->slots.assign(4, nullptr); list->slots[slot] = effect;
    Program* program = new Program; program->inserts = list;
    return program;
}
