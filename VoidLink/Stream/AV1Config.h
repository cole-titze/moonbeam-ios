// Reads what VideoToolbox needs from an AV1 keyframe: the sequence header's
// color and format fields, and the av1C box (AV1 Codec Configuration Record).
// Replaces the FFmpeg calls (ff_cbs_read_packet, ff_isom_write_av1c) Moonbeam
// used before; the input comes from the host, so every read is bounds-checked.
// Spec: AV1 Bitstream & Decoding Process (sections 5.3, 5.5, 6.4.2) and the
// AV1 Codec ISO Media File Format Binding (section 2.3).
#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t profile;                  // seq_profile
    uint8_t level;                    // seq_level_idx[0]
    uint8_t tier;                     // seq_tier[0]
    uint8_t bitDepth;                 // 8, 10 or 12
    uint8_t monochrome;
    uint8_t chromaSubsamplingX;
    uint8_t chromaSubsamplingY;
    uint8_t chromaSamplePosition;     // 0 unknown, 1 vertical, 2 colocated
    uint8_t colorPrimaries;           // 2 (unspecified) when not signaled
    uint8_t transferCharacteristics;
    uint8_t matrixCoefficients;
    uint8_t colorRange;               // 1 = full range
    uint32_t maxFrameWidth;
    uint32_t maxFrameHeight;
} AV1SequenceInfo;

// Parses the OBUs in `data`. On success returns 0, fills `info`, and, if
// `av1c` isn't NULL, writes the av1C record (4-byte header, the sequence
// header OBU, then any metadata OBUs) and its length to `av1c`/`av1cLength`.
// `av1c` must have room for `length + 4` bytes. Returns -1 on bad input: an
// invalid OBU, no sequence header, more than one, or one that's cut short.
int AV1ParseSequence(const uint8_t *data, size_t length, AV1SequenceInfo *info,
                     uint8_t *av1c, size_t *av1cLength);

#ifdef __cplusplus
}
#endif
