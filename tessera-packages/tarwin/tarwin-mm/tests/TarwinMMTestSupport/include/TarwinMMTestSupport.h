#ifndef TARWIN_MM_TEST_SUPPORT_H
#define TARWIN_MM_TEST_SUPPORT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Store one byte at `address` in a child process and report whether that
/// store faulted: 1 for SIGSEGV or SIGBUS, 0 when the store completed and
/// -1 when the probe itself failed. The child keeps the fault out of the
/// test runner while sharing the parent's address space exactly as `fork`
/// specifies.
int tarwinMMStoreFaults(uintptr_t address);

#ifdef __cplusplus
}
#endif

#endif
