// unsigned long long libtessera_tarwin_counter(void)
//
// One ordered read of the counter of Tarwin.md section 17.1. The time page's
// sequence check brackets it, so the read must not run before the loads of
// the page that come first in program order: `isb` and `lfence` hold it
// back; a RISC-V `rdtime` is a CSR read, which is not reordered.
#if defined(__APPLE__)
#define SYMBOL(name) _##name
#else
#define SYMBOL(name) name
#endif

    .text
    .globl SYMBOL(libtessera_tarwin_counter)
#if defined(__ELF__)
    .type libtessera_tarwin_counter, %function
#endif
#if defined(__aarch64__)
    .p2align 2
SYMBOL(libtessera_tarwin_counter):
    hint #34 // bti c: a landing pad where branch targets are enforced
    isb
    mrs x0, cntvct_el0
    ret
#elif defined(__x86_64__)
    .p2align 4
SYMBOL(libtessera_tarwin_counter):
    endbr64
    lfence
    rdtsc
    shlq $32, %rdx
    orq %rdx, %rax
    ret
#elif defined(__riscv) && __riscv_xlen == 64
    .p2align 1
SYMBOL(libtessera_tarwin_counter):
    rdtime a0
    ret
#else
#error "no architectural counter for this instruction set"
#endif
#if defined(__ELF__)
    .size libtessera_tarwin_counter, . - libtessera_tarwin_counter
#endif

// unsigned long long libtessera_tarwin_thread_pointer(void)
//
// The calling thread's opaque identity token: the thread-pointer register
// of Tarwin.md section 11.3 and TVISA.md section 19. On x64 the FS base is
// not itself architecturally readable on every machine, but the control
// block's invariant first word is its own address, so `%fs:0` is the same
// token without needing the FSGSBASE extension.
    .text
    .globl SYMBOL(libtessera_tarwin_thread_pointer)
#if defined(__ELF__)
    .type libtessera_tarwin_thread_pointer, %function
#endif
#if defined(__aarch64__)
    .p2align 2
SYMBOL(libtessera_tarwin_thread_pointer):
    hint #34 // bti c: a landing pad where branch targets are enforced
    mrs x0, tpidr_el0
    ret
#elif defined(__x86_64__)
    .p2align 4
SYMBOL(libtessera_tarwin_thread_pointer):
    endbr64
    movq %fs:0, %rax
    ret
#elif defined(__riscv) && __riscv_xlen == 64
    .p2align 1
SYMBOL(libtessera_tarwin_thread_pointer):
    mv a0, tp
    ret
#endif
#if defined(__ELF__)
    .size libtessera_tarwin_thread_pointer, . - libtessera_tarwin_thread_pointer
    .section .note.GNU-stack, "", %progbits
#endif
