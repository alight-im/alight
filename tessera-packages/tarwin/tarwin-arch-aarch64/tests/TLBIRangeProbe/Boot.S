/*
 * Bare-metal execution probe for the optional FEAT_TLBIRANGE assembly
 * selectors. It proves that QEMU's architected CPU accepts both range
 * instructions through the production dispatcher and that an unknown selector
 * still fails closed. Semihosting is only the harness output/exit mechanism.
 */

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* ID_AA64ISAR0.TLB encoding 2 is FEAT_TLBIRANGE. QEMU -cpu max must
     * expose it; accepting a silent fallback here would make the probe
     * meaningless.
     */
    mrs x9, id_aa64isar0_el1
    ubfx x9, x9, #56, #4
    cmp x9, #2
    b.ne fail_feature

    /* VA=0x10000000, ASID=7, TG=2 (16 KiB), SCALE=0, NUM=2, TTL=0.
     * The exact encoding is produced by the hosted operand model and covers
     * six pages. Executing it with the MMU off is architecturally valid and
     * tests dispatcher, instruction encoding and completion barriers.
     */
    adr x9, range_operand
    ldr x1, [x9]
    mov x0, #5
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_range_all

    adr x9, range_operand
    ldr x1, [x9]
    mov x0, #6
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_range_leaf

    /* Kernel-half translations are global. VAA/RVAA operations match every
     * ASID and therefore carry ASID zero; these four selectors are the exact
     * forms a live kernel-table edit uses.
     */
    adr x9, stage1_all_single_operand
    ldr x1, [x9]
    mov x0, #7
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_all_single

    adr x9, stage1_all_single_operand
    ldr x1, [x9]
    mov x0, #8
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_all_leaf

    adr x9, all_range_operand
    ldr x1, [x9]
    mov x0, #9
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_all_range

    adr x9, all_range_operand
    ldr x1, [x9]
    mov x0, #10
    bl tarwin_aarch64_tlbi
    cmp x0, #1
    b.ne fail_all_range_leaf

    /* Stage-two selectors share the dispatcher's barrier contract.  IPA
     * 0x10000000 in a 16 KiB-granule regime has single operand IPA[55:12];
     * its six-page range operand carries no ASID.
     */
    adr x9, stage2_single_operand
    ldr x1, [x9]
    mov x0, #3
    bl tarwin_aarch64_tlbi_stage2
    cmp x0, #1
    b.ne fail_stage2_leaf

    adr x9, stage2_range_operand
    ldr x1, [x9]
    mov x0, #4
    bl tarwin_aarch64_tlbi_stage2
    cmp x0, #1
    b.ne fail_stage2_range_all

    adr x9, stage2_range_operand
    ldr x1, [x9]
    mov x0, #5
    bl tarwin_aarch64_tlbi_stage2
    cmp x0, #1
    b.ne fail_stage2_range_leaf

    mov x0, #99
    mov x1, xzr
    bl tarwin_aarch64_tlbi
    cbnz x0, fail_unknown
    mov x0, #99
    mov x1, xzr
    bl tarwin_aarch64_tlbi_stage2
    cbnz x0, fail_unknown

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_feature:
    adr x1, feature_message
    b fail
fail_range_all:
    adr x1, range_all_message
    b fail
fail_range_leaf:
    adr x1, range_leaf_message
    b fail
fail_all_single:
    adr x1, all_single_message
    b fail
fail_all_leaf:
    adr x1, all_leaf_message
    b fail
fail_all_range:
    adr x1, all_range_message
    b fail
fail_all_range_leaf:
    adr x1, all_range_leaf_message
    b fail
fail_stage2_leaf:
    adr x1, stage2_leaf_message
    b fail
fail_stage2_range_all:
    adr x1, stage2_range_all_message
    b fail
fail_stage2_range_leaf:
    adr x1, stage2_range_leaf_message
    b fail
fail_unknown:
    adr x1, unknown_message
fail:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Entry.S references the composition boundary even though this probe never
 * enters those paths. Define failing stubs so the link is exact.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail_unknown
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_unknown
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_unknown
.balign 16
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_unknown

.section .rodata,"a",%progbits
.balign 8
range_operand:
    /* (7 << 48) | (2 << 46) | (2 << 39) | (0x10000000 >> 14) */
    .quad 0x0007810000004000
all_range_operand:
    /* The same six-page range with ASID zero: (2 << 46) | (2 << 39) | page */
    .quad 0x0000810000004000
stage1_all_single_operand:
    /* 0x10000000 >> 12, ASID zero */
    .quad 0x0000000000010000
stage2_single_operand:
    /* 0x10000000 >> 12 */
    .quad 0x0000000000010000
stage2_range_operand:
    /* (2 << 46) | (2 << 39) | (0x10000000 >> 14); no ASID in stage two */
    .quad 0x0000810000004000
pass_message: .asciz "AARCH64-TLBI-RANGE-DISPATCH\n"
feature_message: .asciz "AARCH64-TLBI-RANGE-FEATURE-MISSING\n"
range_all_message: .asciz "AARCH64-TLBI-RVAE1IS-FAILED\n"
range_leaf_message: .asciz "AARCH64-TLBI-RVALE1IS-FAILED\n"
all_single_message: .asciz "AARCH64-TLBI-VAAE1IS-FAILED\n"
all_leaf_message: .asciz "AARCH64-TLBI-VAALE1IS-FAILED\n"
all_range_message: .asciz "AARCH64-TLBI-RVAAE1IS-FAILED\n"
all_range_leaf_message: .asciz "AARCH64-TLBI-RVAALE1IS-FAILED\n"
stage2_leaf_message: .asciz "AARCH64-TLBI-IPAS2LE1IS-FAILED\n"
stage2_range_all_message: .asciz "AARCH64-TLBI-RIPAS2E1IS-FAILED\n"
stage2_range_leaf_message: .asciz "AARCH64-TLBI-RIPAS2LE1IS-FAILED\n"
unknown_message: .asciz "AARCH64-TLBI-UNKNOWN-SELECTOR-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
.space 4096
boot_stack_top:
