// Line-oriented oracle for COMPRESSION_LZMESH (or the algorithm given with
// -DORACLE_ALGORITHM=..., e.g. COMPRESSION_LZRAVEN).
// Each stdin line is "e <hex>" (encode) or "d <size> <hex>" (decode into a
// buffer of <size> bytes). Each answer is one stdout line: the result length
// followed by the produced bytes in hex.
#include <compression.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef ORACLE_ALGORITHM
#define ORACLE_ALGORITHM COMPRESSION_LZMESH
#endif

static size_t unhex(const char *s, unsigned char *out, size_t cap) {
    size_t n = 0;
    while (s[0] && s[1] && n < cap) {
        if (s[0] == '\n' || s[0] == ' ') break;
        unsigned v;
        sscanf(s, "%2x", &v);
        out[n++] = (unsigned char)v;
        s += 2;
    }
    return n;
}

int main(void) {
    static char line[1 << 22];
    static unsigned char in[1 << 21], out[1 << 21];
    setvbuf(stdout, NULL, _IOLBF, 0);
    while (fgets(line, sizeof line, stdin)) {
        size_t r = 0;
        if (line[0] == 'e') {
            size_t n = unhex(line + 2, in, sizeof in);
            r = compression_encode_buffer(out, sizeof out, in, n, NULL, ORACLE_ALGORITHM);
        } else if (line[0] == 'd') {
            char *rest;
            size_t cap = strtoul(line + 2, &rest, 10);
            if (cap > sizeof out) cap = sizeof out;
            size_t n = unhex(rest + 1, in, sizeof in);
            memset(out, 0xcc, cap);
            r = compression_decode_buffer(out, cap, in, n, NULL, ORACLE_ALGORITHM);
        } else {
            continue;
        }
        printf("%zu ", r);
        for (size_t i = 0; i < r; i++) printf("%02x", out[i]);
        printf("\n");
    }
    return 0;
}
