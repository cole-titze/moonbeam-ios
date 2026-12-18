#include "AV1Config.h"

#include <string.h>

enum {
    OBU_SEQUENCE_HEADER = 1,
    OBU_METADATA = 5,
};

typedef struct {
    const uint8_t *data;
    size_t lengthBits;
    size_t pos;
    int overrun;
} BitReader;

static uint32_t readBits(BitReader *br, int n) {
    uint32_t v = 0;
    for (int i = 0; i < n; i++) {
        if (br->pos >= br->lengthBits) {
            br->overrun = 1;
            return 0;
        }
        v = (v << 1) | ((br->data[br->pos >> 3] >> (7 - (br->pos & 7))) & 1);
        br->pos++;
    }
    return v;
}

static void skipBits(BitReader *br, size_t n) {
    if (n > br->lengthBits - br->pos) {
        br->overrun = 1;
        br->pos = br->lengthBits;
        return;
    }
    br->pos += n;
}

// uvlc() (spec 4.10.3), only skipped here.
static void skipUvlc(BitReader *br) {
    int leadingZeros = 0;
    while (!br->overrun && !readBits(br, 1)) {
        if (++leadingZeros >= 32) {
            br->overrun = 1;  // a value of 2^32 - 1 or more isn't valid
            return;
        }
    }
    skipBits(br, leadingZeros);
}

// leb128() (spec 4.10.5): at most 8 bytes, value must fit in 32 bits.
static int readLeb128(const uint8_t *p, size_t avail, uint64_t *value, size_t *used) {
    uint64_t v = 0;
    for (size_t i = 0; i < 8; i++) {
        if (i >= avail) return -1;
        v |= (uint64_t)(p[i] & 0x7f) << (i * 7);
        if (!(p[i] & 0x80)) {
            if (v > UINT32_MAX) return -1;
            *value = v;
            *used = i + 1;
            return 0;
        }
    }
    return -1;
}

// color_config() (spec 5.5.2)
static void parseColorConfig(BitReader *br, AV1SequenceInfo *info) {
    int highBitDepth = readBits(br, 1);
    int twelveBit = 0;
    if (info->profile == 2 && highBitDepth) twelveBit = readBits(br, 1);
    info->bitDepth = twelveBit ? 12 : highBitDepth ? 10 : 8;

    info->monochrome = info->profile == 1 ? 0 : readBits(br, 1);

    if (readBits(br, 1)) {  // color_description_present_flag
        info->colorPrimaries = readBits(br, 8);
        info->transferCharacteristics = readBits(br, 8);
        info->matrixCoefficients = readBits(br, 8);
    } else {
        info->colorPrimaries = 2;  // CP_UNSPECIFIED
        info->transferCharacteristics = 2;
        info->matrixCoefficients = 2;
    }

    info->chromaSamplePosition = 0;  // CSP_UNKNOWN
    if (info->monochrome) {
        info->colorRange = readBits(br, 1);
        info->chromaSubsamplingX = 1;
        info->chromaSubsamplingY = 1;
        return;  // separate_uv_delta_q is not coded
    }
    if (info->colorPrimaries == 1 && info->transferCharacteristics == 13 && info->matrixCoefficients == 0) {
        // sRGB: 4:4:4, full range
        info->colorRange = 1;
        info->chromaSubsamplingX = 0;
        info->chromaSubsamplingY = 0;
    } else {
        info->colorRange = readBits(br, 1);
        if (info->profile == 0) {
            info->chromaSubsamplingX = 1;
            info->chromaSubsamplingY = 1;
        } else if (info->profile == 1) {
            info->chromaSubsamplingX = 0;
            info->chromaSubsamplingY = 0;
        } else if (info->bitDepth == 12) {
            info->chromaSubsamplingX = readBits(br, 1);
            info->chromaSubsamplingY = info->chromaSubsamplingX ? readBits(br, 1) : 0;
        } else {
            info->chromaSubsamplingX = 1;
            info->chromaSubsamplingY = 0;
        }
        if (info->chromaSubsamplingX && info->chromaSubsamplingY) {
            info->chromaSamplePosition = readBits(br, 2);
        }
    }
    readBits(br, 1);  // separate_uv_delta_q
}

// sequence_header_obu() (spec 5.5.1), up to and including color_config().
static int parseSequenceHeader(const uint8_t *payload, size_t size, AV1SequenceInfo *info) {
    BitReader br = { payload, size * 8, 0, 0 };
    memset(info, 0, sizeof(*info));

    info->profile = readBits(&br, 3);
    if (info->profile > 2) return -1;
    readBits(&br, 1);  // still_picture
    int reducedStillPictureHeader = readBits(&br, 1);

    if (reducedStillPictureHeader) {
        info->level = readBits(&br, 5);
    } else {
        int decoderModelInfoPresent = 0;
        int bufferDelayLength = 0;
        if (readBits(&br, 1)) {  // timing_info_present_flag
            skipBits(&br, 64);  // num_units_in_display_tick, time_scale
            if (readBits(&br, 1)) skipUvlc(&br);  // equal_picture_interval, num_ticks_per_picture_minus_1
            decoderModelInfoPresent = readBits(&br, 1);
            if (decoderModelInfoPresent) {
                bufferDelayLength = readBits(&br, 5) + 1;
                skipBits(&br, 32 + 5 + 5);  // num_units_in_decoding_tick, buffer_removal_time_length_minus_1,
                                            // frame_presentation_time_length_minus_1
            }
        }
        int initialDisplayDelayPresent = readBits(&br, 1);
        int operatingPoints = readBits(&br, 5) + 1;
        for (int i = 0; i < operatingPoints && !br.overrun; i++) {
            skipBits(&br, 12);  // operating_point_idc
            int level = readBits(&br, 5);
            int tier = level > 7 ? readBits(&br, 1) : 0;
            if (decoderModelInfoPresent && readBits(&br, 1)) {  // decoder_model_present_for_this_op
                skipBits(&br, 2 * bufferDelayLength + 1);  // decoder/encoder_buffer_delay, low_delay_mode_flag
            }
            if (initialDisplayDelayPresent && readBits(&br, 1)) {
                skipBits(&br, 4);  // initial_display_delay_minus_1
            }
            if (i == 0) {
                info->level = level;
                info->tier = tier;
            }
        }
    }

    int widthBits = readBits(&br, 4) + 1;
    int heightBits = readBits(&br, 4) + 1;
    info->maxFrameWidth = readBits(&br, widthBits) + 1;
    info->maxFrameHeight = readBits(&br, heightBits) + 1;

    if (!reducedStillPictureHeader && readBits(&br, 1)) {  // frame_id_numbers_present_flag
        skipBits(&br, 7);  // delta_frame_id_length_minus_2, additional_frame_id_length_minus_1
    }
    skipBits(&br, 3);  // use_128x128_superblock, enable_filter_intra, enable_intra_edge_filter
    if (!reducedStillPictureHeader) {
        skipBits(&br, 4);  // enable_interintra_compound, enable_masked_compound, enable_warped_motion, enable_dual_filter
        int enableOrderHint = readBits(&br, 1);
        if (enableOrderHint) skipBits(&br, 2);  // enable_jnt_comp, enable_ref_frame_mvs
        int forceScreenContentTools = readBits(&br, 1) ? 2 : readBits(&br, 1);  // seq_choose_screen_content_tools
        if (forceScreenContentTools > 0 && !readBits(&br, 1)) {  // seq_choose_integer_mv
            skipBits(&br, 1);  // seq_force_integer_mv
        }
        if (enableOrderHint) skipBits(&br, 3);  // order_hint_bits_minus_1
    }
    skipBits(&br, 3);  // enable_superres, enable_cdef, enable_restoration
    parseColorConfig(&br, info);
    readBits(&br, 1);  // film_grain_params_present
    if (br.overrun) return -1;

    // What's left must be trailing_bits() (spec 5.3.4): a 1, then zeros.
    size_t end = size;
    while (end > 0 && payload[end - 1] == 0) end--;
    if (end == 0) return -1;
    size_t payloadBits = end * 8 - (size_t)__builtin_ctz(payload[end - 1]) - 1;
    return br.pos == payloadBits ? 0 : -1;
}

int AV1ParseSequence(const uint8_t *data, size_t length, AV1SequenceInfo *info,
                     uint8_t *av1c, size_t *av1cLength) {
    const uint8_t *sequenceObu = NULL;
    size_t sequenceObuLength = 0;
    size_t metadataLength = 0;
    size_t pos = 0;

    if (length == 0) return -1;

    // Walk the OBUs (spec 5.3): find the one sequence header; size the metadata.
    while (pos < length) {
        const uint8_t *obu = data + pos;
        size_t avail = length - pos;
        uint8_t header = obu[0];
        if (header & 0x80) return -1;  // obu_forbidden_bit
        int type = (header >> 3) & 0xf;
        int extension = (header >> 2) & 1;
        int hasSize = (header >> 1) & 1;
        size_t headerLength = 1 + extension;
        if (headerLength > avail) return -1;

        uint64_t payloadSize;
        if (hasSize) {
            size_t used;
            if (readLeb128(obu + headerLength, avail - headerLength, &payloadSize, &used) < 0) return -1;
            headerLength += used;
        } else {
            payloadSize = avail - headerLength;  // runs to the end of the data
        }
        if (payloadSize > avail - headerLength) return -1;
        size_t obuLength = headerLength + (size_t)payloadSize;

        if (type == OBU_SEQUENCE_HEADER) {
            if (sequenceObu != NULL || payloadSize == 0) return -1;
            if (parseSequenceHeader(obu + headerLength, (size_t)payloadSize, info) < 0) return -1;
            sequenceObu = obu;
            sequenceObuLength = obuLength;
        } else if (type == OBU_METADATA) {
            if (payloadSize == 0) return -1;
            metadataLength += obuLength;
        }
        pos += obuLength;
    }
    if (sequenceObu == NULL) return -1;

    if (av1c != NULL) {
        // AV1CodecConfigurationRecord (ISO binding 2.3.3)
        av1c[0] = 0x81;  // marker, version 1
        av1c[1] = (uint8_t)((info->profile << 5) | info->level);
        av1c[2] = (uint8_t)((info->tier << 7) | ((info->bitDepth > 8) << 6) | ((info->bitDepth == 12) << 5) |
                            (info->monochrome << 4) | (info->chromaSubsamplingX << 3) |
                            (info->chromaSubsamplingY << 2) | info->chromaSamplePosition);
        av1c[3] = 0;  // no initial_presentation_delay
        size_t out = 4;
        memcpy(av1c + out, sequenceObu, sequenceObuLength);
        out += sequenceObuLength;

        // Copy the metadata OBUs (HDR info), in order.
        for (pos = 0; metadataLength > 0 && pos < length;) {
            const uint8_t *obu = data + pos;
            size_t headerLength = 1 + ((obu[0] >> 2) & 1);
            uint64_t payloadSize;
            if ((obu[0] >> 1) & 1) {
                size_t used;
                readLeb128(obu + headerLength, length - pos - headerLength, &payloadSize, &used);
                headerLength += used;
            } else {
                payloadSize = length - pos - headerLength;
            }
            size_t obuLength = headerLength + (size_t)payloadSize;
            if (((obu[0] >> 3) & 0xf) == OBU_METADATA) {
                memcpy(av1c + out, obu, obuLength);
                out += obuLength;
            }
            pos += obuLength;
        }
        *av1cLength = out;
    }
    return 0;
}
