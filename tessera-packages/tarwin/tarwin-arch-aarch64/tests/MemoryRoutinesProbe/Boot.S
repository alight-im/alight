/*
 * Bare-metal harness for Tarwin's aarch64 memory routines (Memory.S).
 *
 * The checks themselves are Probe.swift, compiled as Embedded Swift the way
 * kernel code is, so the routines are also exercised by whatever copies and
 * fills the compiler emits for that code.  This file gives it a stack, turns
 * on alignment checking (SCTLR_EL2.A) so that an unaligned word access in a
 * routine traps instead of passing silently, and proves afterwards that the
 * machine really does trap one.  Semihosting is the harness exit path, not
 * kernel functionality.
 */
.arch armv8.5-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_stack_top
    add x0, x0, :lo12:probe_stack_top
    mov sp, x0
    adr x0, probe_vectors
    msr vbar_el2, x0
    mrs x0, sctlr_el2
    orr x0, x0, #2              /* A: alignment check */
    bic x0, x0, #8              /* SA off: Swift may hold SP at 16 anyway */
    msr sctlr_el2, x0
    isb

    adrp x0, probe_left
    add x0, x0, :lo12:probe_left
    adrp x1, probe_right
    add x1, x1, :lo12:probe_right
    adrp x2, probe_large
    add x2, x2, :lo12:probe_large
    bl probe_main
    cbnz x0, fail

    /* The alignment check is live only if this load traps. */
    adrp x1, probe_left
    add x1, x1, :lo12:probe_left
    add x1, x1, #1
    adr x2, trap_expected       /* a trap is now the expected outcome */
    mov x3, #1
    str x3, [x2]
    ldr x0, [x1]
    adr x1, unchecked_message
    b report

fail:
    adr x1, failure_messages
    add x1, x1, x0, lsl #5      /* 32 bytes per message */
    b report

pass:
    adr x1, pass_message
report:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* uint64_t probe_instructions(void): instructions executed so far.  run.sh
 * starts QEMU with -icount shift=0, which advances the generic counter by
 * one nanosecond per instruction. */
.globl probe_instructions
probe_instructions:
    bti c
    mrs x0, cntpct_el0
    mrs x1, cntfrq_el0
    mov x2, #0xca00
    movk x2, #0x3b9a, lsl #16   /* 1,000,000,000 */
    umulh x3, x0, x2
    mul x0, x0, x2
    /* 128-bit product / frequency: the product stays far below 2^64 for
     * the few seconds this probe runs, so the low word is the whole of it. */
    cbnz x3, fail_counter
    udiv x0, x0, x1
    ret
fail_counter:
    mov x0, #7
    b fail

/* void probe_write(const char *text): a NUL-terminated line to the host. */
.globl probe_write
probe_write:
    bti c
    mov x1, x0
    mov x0, #4
    hlt #0xf000
    ret

trapped:
    adr x2, trap_expected
    ldr x2, [x2]
    cbnz x2, pass
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 16
    .balign 128
    b trapped
    .endr

.section .rodata
.balign 32
failure_messages:
    .balign 32
    .asciz "unused\n"
    .balign 32
    .asciz "FAIL memcpy\n"
    .balign 32
    .asciz "FAIL memmove\n"
    .balign 32
    .asciz "FAIL memset\n"
    .balign 32
    .asciz "FAIL memcmp\n"
    .balign 32
    .asciz "FAIL bcmp\n"
    .balign 32
    .asciz "FAIL compiler-emitted copy\n"
    .balign 32
    .asciz "FAIL benchmark\n"
pass_message: .asciz "AARCH64-MEMORY-ROUTINES\n"
trap_message: .asciz "FAIL unexpected exception (unaligned access?)\n"
unchecked_message: .asciz "FAIL machine does not trap unaligned access\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .data
.balign 8
trap_expected: .quad 0

.section .bss,"aw",%nobits
.balign 16
probe_stack_bottom: .skip 32768
probe_stack_top:
.balign 64
.globl probe_left
probe_left: .skip 4096
.globl probe_right
probe_right: .skip 4096
/* Two 1 MiB halves for the cost measurements. */
.globl probe_large
probe_large: .skip 2097152
