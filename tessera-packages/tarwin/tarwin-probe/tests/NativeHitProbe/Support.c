// What the native hit probe's Swift code needs from C on every ISA: the
// memory routines the compiler calls, a zeroed arena, and the probe texts
// (the two compiled by `tarwin-probe-build` into `images.h`, the
// hand-written ones from the boot assembly).
typedef __SIZE_TYPE__ size_t;

void *memcpy(void *to, const void *from, size_t count) {
  unsigned char *d = to;
  const unsigned char *s = from;
  while (count--) *d++ = *s++;
  return to;
}

void *memmove(void *to, const void *from, size_t count) {
  unsigned char *d = to;
  const unsigned char *s = from;
  if (d <= s) {
    while (count--) *d++ = *s++;
  } else {
    while (count--) d[count] = s[count];
  }
  return to;
}

void *memset(void *to, int value, size_t count) {
  unsigned char *d = to;
  while (count--) *d++ = (unsigned char)value;
  return to;
}

static unsigned char arena[4 << 20] __attribute__((aligned(4096)));

void *harness_arena(void) { return arena; }
size_t harness_arena_bytes(void) { return sizeof arena; }

#include "images.h"

extern const unsigned char blob_returns[], blob_returns_end[];
extern const unsigned char blob_traps[], blob_traps_end[];
extern const unsigned char blob_stores[], blob_stores_end[];
extern const unsigned char blob_calls[], blob_calls_end[];
extern const unsigned char blob_calls_then_traps[], blob_calls_then_traps_end[];
extern const unsigned char harness_foreign_trap[], harness_foreign_trap_end[];

// The text of image `index` and, through `bytes`, its length.
const unsigned char *harness_image(size_t index, size_t *bytes) {
  switch (index) {
  case 0: *bytes = sizeof counter_image; return counter_image;
  case 1: *bytes = sizeof filter_image; return filter_image;
  case 2: *bytes = blob_returns_end - blob_returns; return blob_returns;
  case 3: *bytes = blob_traps_end - blob_traps; return blob_traps;
  case 4: *bytes = blob_stores_end - blob_stores; return blob_stores;
  case 5: *bytes = blob_calls_end - blob_calls; return blob_calls;
  case 6:
    *bytes = blob_calls_then_traps_end - blob_calls_then_traps;
    return blob_calls_then_traps;
  case 7:
    *bytes = harness_foreign_trap_end - harness_foreign_trap;
    return harness_foreign_trap;
  default: *bytes = 0; return 0;
  }
}
