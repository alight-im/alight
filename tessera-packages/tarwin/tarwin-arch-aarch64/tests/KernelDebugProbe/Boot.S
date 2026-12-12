/*
 * Bare-metal harness for self-hosted kernel debug on aarch64 (Tarwin
 * section 28.5; decision AA-066), run on QEMU's virt machine at EL2 in the
 * host regime (HCR_EL2.E2H and TGE), translation off.
 *
 * Probe.swift is the kernel here.  This file holds the reset code, the
 * memory, and the kernel code being debugged: routines whose every
 * instruction is known, so the probe can say which instruction a step, a
 * breakpoint or a watchpoint stopped at.  Semihosting is the harness exit
 * path, not kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_stack_end
    add x0, x0, :lo12:probe_stack_end
    mov sp, x0
    mov x29, xzr
    /* HCR_EL2 = E2H | TGE | RW. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* CPTR_EL2 in its E2H form: FPEN = 0b11. */
    mov x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
    adrp x1, fail_digits
    add x1, x1, :lo12:fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_vectors_address, tarwin_aarch64_vectors
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_stack_top, probe_stack_end
address_of probe_sums_address, probe_sums
address_of probe_break_then_sums_address, probe_break_then_sums
address_of probe_watched_address, probe_watched

/* Set the OS lock and OS double lock as a power-down state may leave them.
 * reset must clear the double lock first: while it is set the OS lock write
 * does not take. */
.balign 16
.globl probe_debug_locks_set
probe_debug_locks_set:
    mov x0, #1
    msr oslar_el1, x0
    msr osdlr_el1, x0
    isb
    ret

/* Unmask and mask debug exceptions on the calling code (PSTATE.D). */
.balign 16
.globl probe_debug_unmask
probe_debug_unmask:
    msr daifclr, #8
    ret
.balign 16
.globl probe_debug_mask
probe_debug_mask:
    msr daifset, #8
    ret

/* uint64_t probe_break_then_sums(uint64_t): a BRK the kernel placed in its
 * own code, then probe_sums. */
.balign 16
.globl probe_break_then_sums
probe_break_then_sums:
    brk #0x5a5
    /* Falls into probe_sums. */

/* uint64_t probe_sums(uint64_t x): x + 1 + 2 + 4 + 8, one instruction a
 * term, so x0 after each instruction says how far execution got. */
.globl probe_sums
probe_sums:
    add x0, x0, #1
    add x0, x0, #2
    add x0, x0, #4
    add x0, x0, #8
    ret

/* uint64_t probe_load64(address); void probe_store64(address, value);
 * void probe_store8(address, value): one access each. */
.balign 16
.globl probe_load64
probe_load64:
    ldr x0, [x0]
    ret
.balign 16
.globl probe_store64
probe_store64:
    str x1, [x0]
    ret
.balign 16
.globl probe_store8
probe_store8:
    strb w1, [x0]
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-KERNEL-DEBUG\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stack: .skip STACK_BYTES
probe_stack_end:
probe_exception_stack: .skip STACK_BYTES
probe_exception_stack_end:
.balign 256
probe_watched: .skip 512
probe_percpu: .skip 128
