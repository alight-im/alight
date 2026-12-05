/*
 * Bare-metal harness for the aarch64 SBSA generic-watchdog probe. QEMU's
 * virt machine starts the image at EL2 with translation off; Probe.swift is
 * the kernel under test and semihosting is only the harness output/exit
 * mechanism.
 */

.equ STACK_BYTES, 32768

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_boot_stack_end
    add x0, x0, :lo12:probe_boot_stack_end
    mov sp, x0
    mov x29, xzr
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* HCR_EL2 = E2H | TGE | RW: the fixed VHE host regime. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    bl probe_main
    cbnz x0, probe_fail
    adr x1, pass_message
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
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

probe_unexpected:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 16
    .balign 128
    b probe_unexpected
    .endr

.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-GENERIC-WATCHDOG\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .data
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16
probe_boot_stack: .skip STACK_BYTES
probe_boot_stack_end:
