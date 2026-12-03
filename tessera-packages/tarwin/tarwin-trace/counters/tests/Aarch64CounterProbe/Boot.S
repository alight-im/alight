/*
 * Bare-metal harness for Tarwin's performance counters (Tarwin section
 * 28.3) on one CPU of QEMU's virt machine, at EL2 in the host regime
 * (HCR_EL2.E2H and TGE), translation off, interrupts masked.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the reset code, the memory it runs on, a loop of a known number of
 * instructions, and the memory routines the compiler calls.  Semihosting is
 * the harness exit path, not kernel functionality.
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
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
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

/* void probe_spin(uint64_t rounds): exactly two instructions a round;
 * rounds is not zero. */
.balign 16
.globl probe_spin
probe_spin:
    bti c
1:  subs x0, x0, #1
    b.ne 1b
    ret

/* uint64_t probe_table_address(void), uint64_t probe_table_bytes(void) */
.balign 16
.globl probe_table_address
probe_table_address:
    bti c
    adrp x0, probe_table
    add x0, x0, :lo12:probe_table
    ret
.balign 16
.globl probe_table_bytes
probe_table_bytes:
    bti c
    mov x0, #TABLE_BYTES
    ret

/* The compiler's memory routines, a byte at a time: the probe moves a few
 * hundred bytes in all. */
.balign 16
.globl memset
memset:
    bti c
    mov x3, x0
    cbz x2, 2f
1:  strb w1, [x3], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret
.balign 16
.globl memcpy
.globl memmove
memcpy:
memmove:
    bti c
    cbz x2, 4f
    cmp x0, x1
    b.hi 2f
    mov x3, x0
1:  ldrb w4, [x1], #1
    strb w4, [x3], #1
    subs x2, x2, #1
    b.ne 1b
    ret
2:  add x3, x0, x2
    add x1, x1, x2
3:  ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    subs x2, x2, #1
    b.ne 3b
4:  ret

.equ TABLE_BYTES, 16384

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-COUNTERS\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stack: .skip STACK_BYTES
probe_stack_end:
.balign 64
probe_table: .skip TABLE_BYTES
