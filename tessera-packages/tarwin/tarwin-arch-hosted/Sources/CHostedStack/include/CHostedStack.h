#ifndef TARWIN_C_HOSTED_STACK_H
#define TARWIN_C_HOSTED_STACK_H

/// 1 when `hosted_call_on_stack` exists for the instruction set this was
/// built for, 0 when it only reports failure.
int hosted_stack_switch_supported(void);

/// Calls `function(argument)` with the stack pointer at `top` (rounded down
/// to 16 bytes), on the calling thread, and comes back to the caller's
/// stack when it returns. The frame record of the call links to the
/// caller's, so a backtrace crosses from the one stack to the other.
/// `function` must return; it may call this again for another stack.
/// Returns 0, or -1 without calling anything where it is not supported.
int hosted_call_on_stack(void *top, void (*function)(void *), void *argument);

#endif
