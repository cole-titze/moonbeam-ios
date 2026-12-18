// Runs the app's current FFmpeg calls on every vector and prints one line each:
// name cbs=<err> cp tc mc range csp bitdepth av1c=<err> <hex>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavcodec/cbs.h>
#include <libavcodec/cbs_av1.h>
#include <libavformat/avio.h>
#include <libavutil/mem.h>

int ff_isom_write_av1c(AVIOContext *pb, const uint8_t *buf, int size, int write_seq_header);

static int cmp(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

int main(int argc, char **argv) {
    const char *dir = argv[1];
    DIR *d = opendir(dir);
    char *names[4096]; int n = 0;
    struct dirent *e;
    while ((e = readdir(d))) if (strstr(e->d_name, ".bin")) names[n++] = strdup(e->d_name);
    qsort(names, n, sizeof(char *), cmp);
    for (int i = 0; i < n; i++) {
        char path[2048]; snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        FILE *f = fopen(path, "rb"); fseek(f, 0, SEEK_END); long len = ftell(f); fseek(f, 0, SEEK_SET);
        uint8_t *buf = av_mallocz(len + AV_INPUT_BUFFER_PADDING_SIZE);
        fread(buf, 1, len, f); fclose(f);
        *strstr(names[i], ".bin") = 0;
        printf("%s", names[i]);

        CodedBitstreamContext *cbs = NULL;
        ff_cbs_init(&cbs, AV_CODEC_ID_AV1, NULL);
        AVPacket pkt = {0}; pkt.data = buf; pkt.size = (int)len;
        CodedBitstreamFragment frag = {0};
        int err = ff_cbs_read_packet(cbs, &frag, &pkt);
        CodedBitstreamAV1Context *ctx = cbs->priv_data;
        if (err >= 0 && ctx->sequence_header) {
            AV1RawColorConfig *c = &ctx->sequence_header->color_config;
            printf(" cbs=0 %d %d %d %d %d %d", c->color_primaries, c->transfer_characteristics,
                   c->matrix_coefficients, c->color_range, c->chroma_sample_position, ctx->bit_depth);
        } else {
            printf(" cbs=%d", err < 0 ? err : -1);
        }
        ff_cbs_fragment_free(&frag);
        ff_cbs_close(&cbs);

        AVIOContext *io = NULL;
        avio_open_dyn_buf(&io);
        err = len > 0 ? ff_isom_write_av1c(io, buf, (int)len, 1) : -1;  // app never passes 0 bytes
        uint8_t *out = NULL;
        int outLen = avio_close_dyn_buf(io, &out);
        printf(" av1c=%d ", err < 0 ? err : 0);
        if (err >= 0) for (int j = 0; j < outLen; j++) printf("%02x", out[j]);
        printf("\n");
        av_free(out);
        av_free(buf);
    }
    return 0;
}
