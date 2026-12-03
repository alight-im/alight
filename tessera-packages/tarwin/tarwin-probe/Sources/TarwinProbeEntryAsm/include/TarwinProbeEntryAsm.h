// The probe entry trampoline of each architecture (PR-045). `Enter.S` beside
// this header defines both symbols.
#ifndef TARWIN_PROBE_ENTRY_ASM_H
#define TARWIN_PROBE_ENTRY_ASM_H

#include <stdint.h>

// Call the image entry at `entry` with `context` and give the word it
// returns. `state` is sixteen 64-bit words the trampoline fills before the
// call; its last word is nonzero on entry when the kernel runs with a shadow
// stack.
uint64_t tarwin_probe_enter(uint64_t entry, const void *context, void *state);

// Where a trap inside a probe image resumes, with `state` in the first
// argument register: it returns from the `tarwin_probe_enter` call that
// filled `state` with the failed word. Never called.
void tarwin_probe_trapped(void *state);

#endif
