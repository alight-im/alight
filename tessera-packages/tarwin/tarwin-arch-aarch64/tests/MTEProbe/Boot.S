/*
 * Bare-metal execution probe for the MTE primitives and for asynchronous
 * allocation-tag fault synchronization in tarwin_aarch64_context_switch.
 * It runs at EL2 in QEMU's virt machine and uses semihosting only as the
 * test harness's output and exit mechanism.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    mrs x9, CurrentEL
    cmp x9, #0x8
    b.ne fail_wrong_el
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* ID_AA64PFR1_EL1.MTE, bits [11:8].  This probe is meaningful only on
     * a CPU whose implementation has FEAT_MTE2 or a later full-MTE encoding.
     */
    mrs x9, id_aa64pfr1_el1
    ubfx x9, x9, #8, #4
    cmp x9, #2
    b.lo absent

    /* Make allocation-tag instructions and system registers accessible at
     * this EL2 host: SCTLR_EL2.ATA and HCR_EL2.ATA.  The probe does not turn
     * on tag checking; it exercises the architectural primitives directly.
     */
    mrs x9, sctlr_el2
    orr x9, x9, #(1 << 43)
    msr sctlr_el2, x9
    mrs x9, hcr_el2
    orr x9, x9, #(1 << 56)
    msr hcr_el2, x9
    isb

    /* Per-CPU MTE control bit 1 says a user asynchronous/asymmetric mode
     * can run, so the context switch must synchronize, snapshot and consume
     * TFSRE0_EL1/TFSR_EL2 in the outgoing machine context.
     */
    adr x9, percpu_control
    mov x10, #2
    str x10, [x9, #TARWIN_PERCPU_MTE]
    msr tpidr_el1, x9

    /* The machine contexts are initialized before the fault-status words so
     * context zeroing cannot create evidence this probe did not write.
     */
    adr x0, context_b
    adr x1, thread_stack_top
    adr x2, probe_thread_main
    mov x3, #0x123
    adr x4, thread_shadow_initial
    bl tarwin_aarch64_context_init
    cmp x0, #1
    b.ne fail_init

    mov x0, #1
    bl tarwin_aarch64_mte_write_tfsre0_el1
    mov x0, #2
    bl tarwin_aarch64_mte_write_tfsr_el2
    bl tarwin_aarch64_mte_read_tfsre0_el1
    cmp x0, #1
    b.ne fail_status_write
    bl tarwin_aarch64_mte_read_tfsr_el2
    cmp x0, #2
    b.ne fail_status_write

    adr x0, context_a
    adr x1, context_b
    bl tarwin_aarch64_context_switch

    /* The thread wrote the inverse evidence before switching back. */
    adr x9, context_b
    ldr x10, [x9, #TARWIN_CONTEXT_MTE_FAULTS]
    mov x11, #0x102
    cmp x10, x11
    b.ne fail_thread_snapshot
    bl tarwin_aarch64_mte_read_tfsre0_el1
    cbnz x0, fail_consume
    bl tarwin_aarch64_mte_read_tfsr_el2
    cbnz x0, fail_consume

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_ok_block
    mov x0, #0x20
    hlt #0xf000
    b .

absent:
    adr x1, absent_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_ok_block
    mov x0, #0x20
    hlt #0xf000
    b .
fail_wrong_el:
    adr x1, wrong_el_message
    b fail_with_message
fail_init:
    adr x1, init_message
    b fail_with_message
fail_status_write:
    adr x1, status_write_message
    b fail_with_message
fail_snapshot:
    adr x1, snapshot_message
    b fail_with_message
fail_consume:
    adr x1, consume_message
    b fail_with_message
fail_thread_snapshot:
    adr x1, thread_snapshot_message
    b fail_with_message
failure:
    adr x1, failure_message
fail_with_message:
finish_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_failure_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Composition-owned symbols referenced by Entry.S.  This probe exercises
 * only thread switching; reaching any of these is a test failure.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b failure

.balign 16
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b failure

.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b failure

.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b failure

/* First entry: the outgoing boot context must carry TFSRE0 bit 0 in the
 * low snapshot bits and TFSR bit 1 at bit 9, while both live registers are
 * consumed.  The thread then plants the inverse evidence and switches back.
 */
.balign 16
probe_thread_main:
    cmp x0, #0x123
    b.ne failure
    adr x9, context_a
    ldr x10, [x9, #TARWIN_CONTEXT_MTE_FAULTS]
    mov x11, #0x201
    cmp x10, x11
    b.ne fail_snapshot
    bl tarwin_aarch64_mte_read_tfsre0_el1
    cbnz x0, fail_consume
    bl tarwin_aarch64_mte_read_tfsr_el2
    cbnz x0, fail_consume

    mov x0, #2
    bl tarwin_aarch64_mte_write_tfsre0_el1
    mov x0, #1
    bl tarwin_aarch64_mte_write_tfsr_el2
    adr x0, context_b
    adr x1, context_a
    bl tarwin_aarch64_context_switch
    b failure

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-MTE-CONTEXT-SWITCH\n"
absent_message: .asciz "AARCH64-MTE-ABSENT\n"
failure_message: .asciz "AARCH64-MTE-FAILED\n"
wrong_el_message: .asciz "AARCH64-MTE-NOT-EL2\n"
init_message: .asciz "AARCH64-MTE-INIT-FAILED\n"
status_write_message: .asciz "AARCH64-MTE-STATUS-WRITE-FAILED\n"
snapshot_message: .asciz "AARCH64-MTE-SNAPSHOT-MISMATCH\n"
consume_message: .asciz "AARCH64-MTE-CONSUME-MISMATCH\n"
thread_snapshot_message: .asciz "AARCH64-MTE-THREAD-SNAPSHOT-MISMATCH\n"
.balign 8
exit_ok_block: .quad 0x20026, 0
exit_failure_block: .quad 0x20026, 1

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
context_a: .space TARWIN_CONTEXT_SIZE
context_b: .space TARWIN_CONTEXT_SIZE
thread_shadow_initial: .space 16
.balign 16
.space 32768
thread_stack_top:
.space 32768
boot_stack_top:
