/*
 * Bare-metal harness for message-signalled interrupts on Tarwin's aarch64
 * interrupt controller (Tarwin section 18.1: GICv3 with ITS, LPIs for MSI),
 * on QEMU's virt machine at EL2 in the host regime (HCR_EL2.E2H and TGE),
 * translation off.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the reset code and the memory the interrupt controller's tables live in.
 * Semihosting is the harness exit path, not kernel functionality.
 */
.arch armv8.5-a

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
    /* HCR_EL2 = E2H | TGE | RW. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* CPTR_EL2 in its E2H form: FPEN = 0b11.  Exception entry saves the
     * vector registers. */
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
address_of probe_boot_stack_top, probe_boot_stack_end
address_of probe_tables_address, probe_tables

/* uint64_t probe_stack_pointer(void) */
.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    mov x0, sp
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-LPI\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 65536
/* Six zeroed 64 KiB blocks: the LPI property table, the LPI pending table,
 * the ITS command queue, an interrupt translation table and two ITS tables. */
probe_tables: .skip 6 * 65536
probe_boot_stack: .skip STACK_BYTES
probe_boot_stack_end:
probe_exception_stack: .skip STACK_BYTES
probe_exception_stack_end:
.balign 64
probe_percpu: .skip 128
