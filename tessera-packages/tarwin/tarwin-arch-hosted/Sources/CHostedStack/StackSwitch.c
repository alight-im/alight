#include "CHostedStack.h"

// The one thing the hosted machine cannot say in Swift: run this on that
// stack. An exception entry on hardware loads the stack pointer from the
// per-CPU block (Tarwin section 8.3); hosted, the thread executing for the
// CPU moves its own stack pointer, calls the handler and moves it back.
// Nothing else of the thread changes: it is the same host thread, with the
// same thread-local state, so everything the handler asks the machine is
// answered as for the interrupted code.
//
// Each routine keeps the caller's stack pointer in a callee-saved register
// across the call and a frame record on the caller's stack, which the
// callee's own record then points at.

#if defined(__APPLE__)
#define HOSTED_FUNCTION(name) ".globl _" #name "\n.p2align 4\n_" #name ":\n"
#define HOSTED_END(name) ""
#else
#define HOSTED_FUNCTION(name)                                                  \
  ".globl " #name "\n.p2align 4\n.type " #name ", %function\n" #name ":\n"
#define HOSTED_END(name) ".size " #name ", .-" #name "\n"
#endif

#if defined(__aarch64__)

__asm__(".text\n"
        HOSTED_FUNCTION(hosted_switch_stack_and_call)
        "  stp x29, x30, [sp, #-32]!\n"
        "  str x19, [sp, #16]\n"
        "  mov x29, sp\n"
        "  mov x19, sp\n"
        "  and x0, x0, #0xfffffffffffffff0\n"
        "  mov sp, x0\n"
        "  mov x0, x2\n"
        "  blr x1\n"
        "  mov sp, x19\n"
        "  ldr x19, [sp, #16]\n"
        "  ldp x29, x30, [sp], #32\n"
        "  ret\n"
        HOSTED_END(hosted_switch_stack_and_call));
#define HOSTED_STACK_SWITCH 1

#elif defined(__x86_64__)

__asm__(".text\n"
        HOSTED_FUNCTION(hosted_switch_stack_and_call)
        "  pushq %rbp\n"
        "  movq %rsp, %rbp\n"
        "  pushq %rbx\n"
        "  movq %rsp, %rbx\n"
        "  andq $-16, %rdi\n"
        "  movq %rdi, %rsp\n"
        "  movq %rdx, %rdi\n"
        "  callq *%rsi\n"
        "  movq %rbx, %rsp\n"
        "  popq %rbx\n"
        "  popq %rbp\n"
        "  retq\n"
        HOSTED_END(hosted_switch_stack_and_call));
#define HOSTED_STACK_SWITCH 1

#else
#define HOSTED_STACK_SWITCH 0
#endif

#if HOSTED_STACK_SWITCH

void hosted_switch_stack_and_call(void *top, void (*function)(void *), void *argument);

int hosted_stack_switch_supported(void) { return 1; }

int hosted_call_on_stack(void *top, void (*function)(void *), void *argument) {
  hosted_switch_stack_and_call(top, function, argument);
  return 0;
}

#else

int hosted_stack_switch_supported(void) { return 0; }

int hosted_call_on_stack(void *top, void (*function)(void *), void *argument) {
  (void)top;
  (void)function;
  (void)argument;
  return -1;
}

#endif

#if defined(__linux__) && defined(__ELF__)
__asm__(".section .note.GNU-stack,\"\",%progbits\n");
#endif
