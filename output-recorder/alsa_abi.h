/*
 * alsa_abi.h - minimal mirror of the kernel uapi PCM ABI (include/uapi/sound/asound.h)
 * for live-output-recorder. Verified against torvalds/linux master 2026-12-11.
 *
 * The PCM uapi is a frozen ABI. We mirror the pieces meter.c needs instead of
 * depending on linux-libc-dev, so the .so builds with a bare aarch64 glibc
 * cross toolchain (same philosophy as the vendored sidekick panel.c).
 *
 * Layout notes (LP64: aarch64 and x86_64 identical):
 *  - struct snd_interval: min, max + 4 single-bit flags -> 12 bytes.
 *  - struct snd_mask: SNDRV_MASK_MAX 256 bits -> 8 x __u32 = 32 bytes.
 *  - struct snd_pcm_hw_params (kernel >= 6.1): 608 bytes; the trailing sync[16]
 *    field was added in v6.1. On older kernels (MPC Gen2 firmware era, 5.x)
 *    the struct is 592 bytes -> a different ioctl number. The fields we read
 *    (masks/intervals) are at identical offsets in both, so meter.c accepts
 *    both numbers and parses with this layout.
 *  - struct snd_xferi: result (long) first, then buf, then frames -> 24 bytes.
 */
#ifndef OXIE16_ALSA_ABI_H
#define OXIE16_ALSA_ABI_H

typedef unsigned int  __u32;
typedef unsigned long __u64_;
typedef long          snd_pcm_sframes_t;
typedef unsigned long snd_pcm_uframes_t;

/* ---- _IOC encoding: asm-generic (aarch64) == x86_64 ---- */
#define OX_IOC_NRBITS   8
#define OX_IOC_TYPEBITS 8
#define OX_IOC_SIZEBITS 14
#define OX_IOC_DIRBITS  2
#define OX_IOC_NRSHIFT    0
#define OX_IOC_TYPESHIFT (OX_IOC_NRSHIFT + OX_IOC_NRBITS)      /* 8  */
#define OX_IOC_SIZESHIFT (OX_IOC_TYPESHIFT + OX_IOC_TYPEBITS) /* 16 */
#define OX_IOC_DIRSHIFT  (OX_IOC_SIZESHIFT + OX_IOC_SIZEBITS) /* 30 */
#define OX_IOC_NONE  0u
#define OX_IOC_WRITE 1u
#define OX_IOC_READ  2u
#define OX_IOC(d, t, nr, size) \
    (((d) << OX_IOC_DIRSHIFT) | ((size) << OX_IOC_SIZESHIFT) | \
     ((t) << OX_IOC_TYPESHIFT) | ((nr) << OX_IOC_NRSHIFT))

struct ox_snd_interval {
    unsigned int min, max;
    unsigned int openmin:1, openmax:1, integer:1, empty:1;
};

#define OX_SND_MASK_MAX 256
struct ox_snd_mask {
    __u32 bits[(OX_SND_MASK_MAX + 31) / 32];    /* 8 words */
};

/* hw_param indices (kernel uapi values) */
#define OX_HW_PARAM_ACCESS        0
#define OX_HW_PARAM_FORMAT        1
#define OX_HW_PARAM_SUBFORMAT     2
#define OX_HW_PARAM_FIRST_MASK    OX_HW_PARAM_ACCESS
#define OX_HW_PARAM_LAST_MASK     OX_HW_PARAM_SUBFORMAT
#define OX_HW_PARAM_SAMPLE_BITS   8
#define OX_HW_PARAM_FRAME_BITS     9
#define OX_HW_PARAM_CHANNELS     10
#define OX_HW_PARAM_RATE          11
#define OX_HW_PARAM_FIRST_INTERVAL OX_HW_PARAM_SAMPLE_BITS
#define OX_HW_PARAM_LAST_INTERVAL  19      /* TICK_TIME */

struct ox_snd_pcm_hw_params {
    unsigned int flags;
    struct ox_snd_mask masks[OX_HW_PARAM_LAST_MASK - OX_HW_PARAM_FIRST_MASK + 1];  /* [3]  */
    struct ox_snd_mask mres[5];            /* reserved masks   */
    struct ox_snd_interval intervals[OX_HW_PARAM_LAST_INTERVAL - OX_HW_PARAM_FIRST_INTERVAL + 1]; /* [12] */
    struct ox_snd_interval ires[9];         /* reserved intervals */
    unsigned int rmask, cmask, info, msbits, rate_num, rate_den;
    snd_pcm_uframes_t fifo_size;
    unsigned char sync[16];                 /* v6.1+ only; ignored on older kernels */
    unsigned char reserved[48];
};

struct ox_snd_xferi {
    snd_pcm_sframes_t result;   /* R: written frames (kernel fills this) */
    void *buf;                  /* W: interleaved samples */
    snd_pcm_uframes_t frames;   /* W: frame count */
};

/* ioctl numbers ('A' = SNDRV_IOCTL_MAGIC) */
#define OX_PCM_IOCTL_HW_PARAMS     0xC2604111u  /* _IOWR('A', 0x11, 608), kernel >= 6.1 */
#define OX_PCM_IOCTL_HW_PARAMS_OLD 0xC2504111u  /* _IOWR('A', 0x11, 592), kernel <  6.1 */
#define OX_PCM_IOCTL_WRITEI_FRAMES 0x40184150u /* _IOW('A', 0x50, 24)                   */

/* formats (kernel uapi values) */
#define OX_FMT_S16_LE    2    /* low three bytes: S24_LE is 24 valid bits in a 4-byte slot */
#define OX_FMT_S24_LE    6
#define OX_FMT_S32_LE   10
#define OX_FMT_FLOAT_LE 14
#define OX_FMT_S24_3LE 32    /* packed, in three bytes */

/* compile-time ABI sanity (fails the build if any layout drifted) */
#include <stddef.h>
_Static_assert(sizeof(struct ox_snd_interval) == 12, "snd_interval ABI");
_Static_assert(sizeof(struct ox_snd_mask) == 32, "snd_mask ABI");
_Static_assert(sizeof(struct ox_snd_pcm_hw_params) == 608, "snd_pcm_hw_params ABI (6.1+)");
_Static_assert(offsetof(struct ox_snd_pcm_hw_params, intervals) == 260, "intervals offset ABI");
_Static_assert(offsetof(struct ox_snd_pcm_hw_params, fifo_size) == 536, "fifo_size offset ABI");
_Static_assert(sizeof(struct ox_snd_xferi) == 24, "snd_xferi ABI");
_Static_assert(OX_IOC(OX_IOC_WRITE, 'A', 0x50, sizeof(struct ox_snd_xferi)) == OX_PCM_IOCTL_WRITEI_FRAMES, "WRITEI cmd");

#endif /* OXIE16_ALSA_ABI_H */
