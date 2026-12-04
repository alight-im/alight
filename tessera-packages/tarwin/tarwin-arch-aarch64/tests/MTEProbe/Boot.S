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

    /* Run EL2 as the host (E2H/TGE/RW) with allocation-tag access available
     * (HCR.ATA).  In this regime the EL1 register names below are the EL2&0
     * translation registers, as in Tarwin's other bare-metal entries.
     */
    ldr x9, =0x0100000488000000
    msr hcr_el2, x9
    isb

    /* Allocation tags exist only for memory whose translation attributes are
     * Normal Tagged.  Identity-map QEMU's RAM with the mandatory 16 KiB
     * granule, MAIR attribute 4 = 0xf0, then run the primitive probe through
     * those architected attributes.  Blocks 32 to 255 are 1 to 8 GiB; the
     * kernel image is in block 32.  The probe does not use devices, so the
     * lower blocks are left unmapped.
     */
    adr x23, mte_tables
    add x1, x23, #16384
    orr x2, x1, #3
    str x2, [x23]
    add x24, x23, #32768
    orr x2, x24, #3
    str x2, [x1]
    mov x1, #32
    mov x3, #(0x400 | 0x300 | 0x10 | 1)
1:  orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #256
    b.lo 1b

    ldr x9, =0x000000f0044400ff
    msr mair_el1, x9
    mrs x9, id_aa64mmfr0_el1
    and x22, x9, #0xf
    mov x10, #5
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x9, #0xb510
    movk x9, #0x7510, lsl #16
    orr x9, x9, x22, lsl #32
    msr tcr_el1, x9
    msr ttbr0_el1, x23
    isb
    tlbi vmalle1
    tlbi alle2
    dsb nsh
    isb
    /* M, C, SA, I, the architecturally required one bits, and ATA.  WXN is
     * deliberately clear: this probe identity-maps itself in writable RAM
     * and has no separate upper-half protection transition.
     */
    mov x9, #0x180d
    movk x9, #0x30d0, lsl #16
    movk x9, #0x0800, lsl #32
    msr sctlr_el1, x9
    isb

    bl exercise_tag_primitives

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
fail_tag_load:
    adr x1, tag_load_message
    b fail_with_message
fail_tag_zero:
    adr x1, tag_zero_message
    b fail_with_message
fail_tag_zero_tag:
    adr x1, tag_zero_tag_message
    b fail_with_message
fail_tag_restore:
    adr x1, tag_restore_message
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

/* Exercise the allocation-tag primitives on one 16 KiB page.  The sequence
 * proves LDG/STG, the bulk zero-and-tag form, and the packed page-tag save
 * and restore against architectural tag memory rather than against host
 * tests' packed-byte arithmetic alone.  Failure branches do not return.
 */
.balign 16
exercise_tag_primitives:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    /* One direct granule store and load. */
    adr x0, tag_page
    mov x1, #5
    bl tarwin_aarch64_mte_store_granule_tag
    adr x0, tag_page
    bl tarwin_aarch64_mte_load_granule_tag
    cmp x0, #5
    b.ne fail_tag_load

    /* Give the first bytes nonzero contents so the bulk operation proves
     * both halves of its name rather than passing because .bss began zero.
     */
    adr x20, tag_page
    mov x9, #-1
    str x9, [x20]
    str x9, [x20, #8]
    str x9, [x20, #16]
    str x9, [x20, #24]
    adr x0, tag_page
    mov x1, #64
    mov x2, #7
    bl tarwin_aarch64_mte_zero_and_tag
    ldr x9, [x20]
    cbnz x9, fail_tag_zero
    ldr x9, [x20, #8]
    cbnz x9, fail_tag_zero
    ldr x9, [x20, #16]
    cbnz x9, fail_tag_zero
    ldr x9, [x20, #24]
    cbnz x9, fail_tag_zero
    mov x0, x20
    bl tarwin_aarch64_mte_load_granule_tag
    cmp x0, #7
    b.ne fail_tag_zero_tag

    /* Save a page whose granules carry their index modulo sixteen. */
    mov x19, xzr
    adr x20, tag_page
1:  mov x0, x20
    and x1, x19, #0xf
    bl tarwin_aarch64_mte_store_granule_tag
    add x20, x20, #16
    add x19, x19, #1
    cmp x19, #1024
    b.ne 1b

    adr x0, tag_page
    adr x1, packed_page_tags
    bl tarwin_aarch64_mte_save_page_tags

    /* Destroy the live tags with the bulk operation, then restore the packed
     * image and compare every granule with the pattern that was saved.
     */
    adr x0, tag_page
    mov x1, #16384
    mov x2, #0
    bl tarwin_aarch64_mte_zero_and_tag
    adr x0, tag_page
    adr x1, packed_page_tags
    bl tarwin_aarch64_mte_restore_page_tags

    mov x19, xzr
    adr x20, tag_page
2:  mov x0, x20
    bl tarwin_aarch64_mte_load_granule_tag
    and x9, x19, #0xf
    cmp x0, x9
    b.ne fail_tag_restore
    add x20, x20, #16
    add x19, x19, #1
    cmp x19, #1024
    b.ne 2b

    ldp x29, x30, [sp], #16
    ret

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
pass_message: .asciz "AARCH64-MTE-PRIMITIVES-CONTEXT-SWITCH\n"
absent_message: .asciz "AARCH64-MTE-ABSENT\n"
failure_message: .asciz "AARCH64-MTE-FAILED\n"
wrong_el_message: .asciz "AARCH64-MTE-NOT-EL2\n"
init_message: .asciz "AARCH64-MTE-INIT-FAILED\n"
status_write_message: .asciz "AARCH64-MTE-STATUS-WRITE-FAILED\n"
tag_load_message: .asciz "AARCH64-MTE-TAG-LOAD-FAILED\n"
tag_zero_message: .asciz "AARCH64-MTE-ZERO-FAILED\n"
tag_zero_tag_message: .asciz "AARCH64-MTE-ZERO-TAG-FAILED\n"
tag_restore_message: .asciz "AARCH64-MTE-RESTORE-FAILED\n"
snapshot_message: .asciz "AARCH64-MTE-SNAPSHOT-MISMATCH\n"
consume_message: .asciz "AARCH64-MTE-CONSUME-MISMATCH\n"
thread_snapshot_message: .asciz "AARCH64-MTE-THREAD-SNAPSHOT-MISMATCH\n"
.balign 8
exit_ok_block: .quad 0x20026, 0
exit_failure_block: .quad 0x20026, 1

.section .bss,"aw",%nobits
.balign 16384
mte_tables: .space (3 * 16384)
tag_page: .space 16384
.balign 16
packed_page_tags: .space 512
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
context_a: .space TARWIN_CONTEXT_SIZE
context_b: .space TARWIN_CONTEXT_SIZE
thread_shadow_initial: .space 16
.balign 16
.space 32768
thread_stack_top:
.space 32768
boot_stack_top:
