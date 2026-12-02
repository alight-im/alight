// Exercises the cosl/cosmix model and codec entry points end to end.
// usage: cosloracle <family: cosl|cosmix> <level> <train-file> <codec-path> <input-file> [encoded-out]
// Trains a model on train-file, saves the codec, maps it, encodes and decodes
// input-file, and prints sizes plus the leading bytes of codec and stream.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*create_fn)(int);
typedef long (*update_fn)(void *, const void *, size_t);
typedef long (*save_fn)(void *, const char *, uint32_t);
typedef void *(*map_fn)(const char *);
typedef uint32_t (*id_fn)(void *);
typedef size_t (*coder_fn)(void *, void *, size_t, const void *, size_t);
typedef size_t (*size_fn)(void *, const void *, size_t);

static void *sym(void *lib, const char *family, const char *name) {
    char full[128];
    snprintf(full, sizeof full, "%s_%s", family, name);
    void *p = dlsym(lib, full);
    if (!p) { fprintf(stderr, "missing %s\n", full); exit(1); }
    return p;
}

static unsigned char *slurp(const char *path, size_t *count) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(1); }
    fseek(f, 0, SEEK_END);
    *count = (size_t)ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *bytes = malloc(*count + 1);
    fread(bytes, 1, *count, f);
    fclose(f);
    return bytes;
}

static void hex(const char *label, const unsigned char *bytes, size_t count, size_t limit) {
    printf("%s (%zu):", label, count);
    for (size_t i = 0; i < count && i < limit; i++) printf(" %02x", bytes[i]);
    printf("\n");
}

int main(int argc, char **argv) {
    if (argc < 6) return 2;
    const char *family = argv[1];
    void *lib = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW);
    void *model = ((create_fn)sym(lib, family, "model_create"))(atoi(argv[2]));
    size_t trainCount, inputCount;
    unsigned char *train = slurp(argv[3], &trainCount);
    unsigned char *input = slurp(argv[5], &inputCount);
    long updated = ((update_fn)sym(lib, family, "model_update"))(model, train, trainCount);
    long saved = ((save_fn)sym(lib, family, "model_save_codec"))(model, argv[4], 0x1234abcd);
    printf("model=%p update=%ld save=%ld\n", model, updated, saved);
    size_t codecCount;
    unsigned char *codecBytes = slurp(argv[4], &codecCount);
    hex("codec", codecBytes, codecCount, 64);
    void *codec = ((map_fn)sym(lib, family, "codec_map"))(argv[4]);
    printf("codec=%p id=%08x\n", codec, codec ? ((id_fn)sym(lib, family, "codec_get_id"))(codec) : 0);
    if (!codec) return 1;
    size_t capacity = inputCount * 2 + 1024;
    unsigned char *encoded = malloc(capacity), *decoded = malloc(capacity);
    size_t encodedCount = ((coder_fn)sym(lib, family, "codec_encode"))(codec, encoded, capacity, input, inputCount);
    hex("encoded", encoded, encodedCount, 48);
    if (argc > 6) {
        FILE *out = fopen(argv[6], "wb");
        fwrite(encoded, 1, encodedCount, out);
        fclose(out);
    }
    size_t sized = ((size_fn)sym(lib, family, "codec_get_decoded_size"))(codec, encoded, encodedCount);
    size_t decodedCount = ((coder_fn)sym(lib, family, "codec_decode"))(codec, decoded, capacity, encoded, encodedCount);
    printf("input=%zu decoded_size=%zu decoded=%zu match=%d\n", inputCount, sized, decodedCount,
           decodedCount == inputCount && memcmp(decoded, input, inputCount) == 0);
    return 0;
}
