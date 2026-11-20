#include <stdio.h>
#include <string.h>
#include <compression.h>

int main(void) {
    unsigned char in[512], out[2048];
    memset(in, 0, 512);
    in[3*8+1] = 0x41;
    size_t r = compression_encode_buffer(out, sizeof out, in, 512, NULL, COMPRESSION_LZMESH);
    printf("sparse len=%zu: ", r);
    for (size_t i = 0; i < r && i < 90; i++) printf("%02x", out[i]);
    printf("\n");
    memset(in, 0, 512);
    r = compression_encode_buffer(out, sizeof out, in, 512, NULL, COMPRESSION_LZMESH);
    printf("zeros len=%zu: ", r);
    for (size_t i = 0; i < r && i < 90; i++) printf("%02x", out[i]);
    printf("\n");
    memset(in, 0, 512);
    for (int i = 0; i < 512; i++) in[i] = i & 0xff;
    r = compression_encode_buffer(out, sizeof out, in, 512, NULL, COMPRESSION_LZMESH);
    printf("ramp len=%zu: ", r);
    for (size_t i = 0; i < r && i < 90; i++) printf("%02x", out[i]);
    printf("\n");
    return 0;
}
