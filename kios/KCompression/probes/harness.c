#include <stdio.h>
#include <string.h>
#include <compression.h>

/* row3pos0 vector: 512-byte input, zero everywhere except 0x41 at byte 24
   (row 3, position 0). Captured compressed stream: */
static const char *HEX = "5a424d09" ;
/* full stream from probes/lzb_stride_out.txt row3pos0 */

int hexbyte(const char *p) {
    int v = 0;
    for (int i = 0; i < 2; i++) {
        char c = p[i];
        v <<= 4;
        if (c >= '0' && c <= '9') v |= c - '0';
        else if (c >= 'a' && c <= 'f') v |= c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') v |= c - 'A' + 10;
    }
    return v;
}

int main(int argc, char **argv) {
    /* The hex stream file is the first argument. */
    if (argc < 2) { fprintf(stderr, "usage: harness <stream.hex>\n"); return 2; }
    FILE *f = fopen(argv[1], "r");
    if (!f) { fprintf(stderr, "no stream file\n"); return 1; }
    char hexbuf[4096];
    if (!fgets(hexbuf, sizeof hexbuf, f)) { fprintf(stderr, "read fail\n"); return 1; }
    fclose(f);
    size_t n = strlen(hexbuf) / 2;
    unsigned char src[2048], dst[4096];
    for (size_t i = 0; i < n; i++) src[i] = hexbyte(hexbuf + 2*i);
    size_t r = compression_decode_buffer(dst, sizeof dst, src, n, NULL, COMPRESSION_LZBITMAP);
    printf("decoded %zu bytes, dst[24]=%02x\n", r, dst[24]);
    return 0;
}
