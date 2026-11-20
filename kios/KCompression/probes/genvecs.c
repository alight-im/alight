#include <stdio.h>
#include <string.h>
#include <compression.h>

static void emit(const char *name, unsigned char *in, size_t len) {
    unsigned char out[2048];
    size_t r = compression_encode_buffer(out, sizeof out, in, len, NULL, COMPRESSION_LZBITMAP);
    printf("%s: ", name);
    for (size_t i = 0; i < r; i++) printf("%02x", out[i]);
    printf("\n");
}

int main(void) {
    unsigned char buf[512];
    // row r pos p single 0x41
    for (int p = 0; p < 8; p++) {
        memset(buf, 0, 512); buf[3*8+p] = 0x41;
        char n[16]; snprintf(n, 16, "pos%d", p); emit(n, buf, 512);
    }
    for (int r = 2; r <= 6; r++) {
        memset(buf, 0, 512); buf[r*8+0] = 0x41;
        char n[16]; snprintf(n, 16, "row%dpos0", r); emit(n, buf, 512);
    }
    // pairs at row 3
    int pairs[][2] = {{0,1},{0,7},{3,4},{6,7}};
    const char *pn[] = {"pair01","pair07","pair34","pair67"};
    for (int i = 0; i < 4; i++) {
        memset(buf, 0, 512);
        buf[3*8+pairs[i][0]] = 0x41; buf[3*8+pairs[i][1]] = 0x42;
        emit(pn[i], buf, 512);
    }
    memset(buf, 0, 512); emit("allzero", buf, 512);
    memset(buf, 0x41, 512); emit("allsame41", buf, 512);
    memset(buf, 0, 512); buf[2*8+3] = 0x41; emit("lit2pos3", buf, 512);
    memset(buf, 0, 512); buf[2*8] = 0x41; buf[3*8] = 0x41; emit("lit2lit3same", buf, 512);
    memset(buf, 0, 512); buf[2*8] = 0x41; buf[3*8] = 0x42; emit("lit2lit3diff", buf, 512);
    memset(buf, 0, 512); buf[2*8] = 0x41; buf[5*8] = 0x41; emit("lit2lit5", buf, 512);
    return 0;
}
