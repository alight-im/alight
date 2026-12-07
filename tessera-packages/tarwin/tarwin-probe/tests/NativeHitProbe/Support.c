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

/* The public identity corresponding to the temporary keyring seed used by
 * tarwin-probe-build for the two compiled fixture probes. The key bytes are
 * public authentication evidence, not key custody. */
const unsigned char *harness_ed25519_public_key(size_t *bytes) {
  *bytes = sizeof probe_ed25519_public_key;
  return probe_ed25519_public_key;
}

const unsigned char *harness_mldsa65_public_key(size_t *bytes) {
  *bytes = sizeof probe_mldsa65_public_key;
  return probe_mldsa65_public_key;
}

/* The canonical ELF image immediately followed by its detached hybrid
 * signature for compiled fixture `index`: exactly the Probe.attach wire. */
const unsigned char *harness_probe_wire(size_t index, size_t *bytes) {
  switch (index) {
  case 0: *bytes = sizeof counter_wire; return counter_wire;
  case 1: *bytes = sizeof filter_wire; return filter_wire;
  default: *bytes = 0; return 0;
  }
}

extern const unsigned char blob_returns[], blob_returns_end[];
extern const unsigned char blob_traps[], blob_traps_end[];
extern const unsigned char blob_stores[], blob_stores_end[];
extern const unsigned char blob_calls[], blob_calls_end[];
extern const unsigned char blob_calls_then_traps[], blob_calls_then_traps_end[];
extern const unsigned char harness_foreign_trap[], harness_foreign_trap_end[];

// The text of hand-written architecture fixture `index` and, through `bytes`,
// its length. Indexes zero and one are intentionally absent here: signed
// compiler fixtures are exposed only as complete Probe.attach wires.
const unsigned char *harness_image(size_t index, size_t *bytes) {
  switch (index) {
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
