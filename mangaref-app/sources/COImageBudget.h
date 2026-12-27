// Bounds common to Files and Photos. Plain C so the exact checks can be tested off-device.
#pragma once
#include <stdint.h>
#define CO_IMPORT_MAX_BYTES (24ULL * 1024ULL * 1024ULL)
#define CO_IMPORT_MAX_FRAMES 240ULL
static inline int COImageFileFits(uint64_t bytes) { return bytes > 0 && bytes <= CO_IMPORT_MAX_BYTES; }
static inline int COImageShapeFits(uint64_t w, uint64_t h, uint64_t frames, int gif) {
    if (!w || !h || w > 8192 || h > 8192 || !frames || frames > CO_IMPORT_MAX_FRAMES) return 0;
    if (w * h > 24000000ULL) return 0;
    return !gif || (w <= 4096 && h <= 4096 && w * h * frames <= 256000000ULL);
}
