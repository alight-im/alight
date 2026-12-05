#include "../../lib/blake3/c/blake3_impl.h"

#if BLAKE3_USE_NEON == 1
#include "../../lib/blake3/c/blake3_neon.c"
#endif
