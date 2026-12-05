/*
 * Bare-metal execution probe for Tarwin's real aarch64 user-copy primitives.
 *
 * The first part runs with translation off and validates exact byte order,
 * alignment shapes, zero-length behavior and overflow refusal.  The probe then
 * enables real stage-one translation in the EL2 VHE host regime, maps one
 * user-writable page with an unmapped page behind it and proves on the real
 * vector entry machinery that:
 *
 *   - privileged access to that user page faults while PAN is set, so the
 *     successful copies below are evidence of unprivileged LDTR/STTR access
 *     rather than of accidentally running with user memory privileged;
 *   - LDTR/STTR copies complete through user permissions in both directions;
 *   - every exported access label of load8, store8, copyin and copyout —
 *     including the byte-granular relative-alignment form — faults exactly
 *     once at the expected user address and is redirected to its published
 *     fixup, returning failure rather than panicking or re-entering the
 *     faulting access.
 *
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the dispatcher's terminal paths; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

/* PAN is part of Tarwin's mandatory Armv8.5 baseline. */
.arch armv8.5-a

/* QEMU's 128 MiB virt RAM is blocks 32...35 of the 32 MiB block-index space
 * used by a 16 KiB-granule level-two table.  Blocks 32, 33 and 35 are
 * privileged kernel memory here.  Block 34 has a level-three table: its first
 * 16 KiB page is user read-write and every following page is absent. */
.equ USER_DATA_BLOCK, 34
.equ USER_BASE, 0x44000000
.equ USER_UNMAPPED, 0x44004000
.equ USER_VALID_BYTES, 0x4000

.equ EC_DABORT_CURRENT, 0x25
.equ FSC_TRANSLATION_L3, 7
.equ FSC_PERMISSION_L3, 15

/* Byte offsets in the fourteen-word access/fixup stream published by
 * tarwin_aarch64_populate_user_copy_faults. */
.equ FAULT_LOAD8_ACCESS, 0
.equ FAULT_LOAD8_FIXUP, 8
.equ FAULT_STORE8_ACCESS, 16
.equ FAULT_STORE8_FIXUP, 24
.equ FAULT_COPYIN_HEAD_ACCESS, 32
.equ FAULT_COPYIN_CHUNK_ACCESS, 40
.equ FAULT_COPYIN_TAIL_ACCESS, 48
.equ FAULT_COPYIN_BYTE_ACCESS, 56
.equ FAULT_COPYIN_FIXUP, 64
.equ FAULT_COPYOUT_HEAD_ACCESS, 72
.equ FAULT_COPYOUT_CHUNK_ACCESS, 80
.equ FAULT_COPYOUT_TAIL_ACCESS, 88
.equ FAULT_COPYOUT_BYTE_ACCESS, 96
.equ FAULT_COPYOUT_FIXUP, 104

.macro CHECK_COPY_SUCCESS
    cmp x0, #1
    b.ne fail_copy
.endm

.macro CHECK_COPY_FAILURE
    cbnz x0, fail_copy
.endm

.macro TEST_COPYIN dstoff, srcoff, count
    bl reset_dest
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl tarwin_aarch64_copyin
    CHECK_COPY_SUCCESS
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl verify_copy
    cmp x0, #1
    b.ne fail_copy
.endm

.macro TEST_COPYOUT dstoff, srcoff, count
    bl reset_dest
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl tarwin_aarch64_copyout
    CHECK_COPY_SUCCESS
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl verify_copy
    cmp x0, #1
    b.ne fail_copy
.endm

/* x0 and x1 are byte offsets in the published fault table, x2 the exact
 * faulting user address, x3 nonzero for a write access and x4 the expected
 * data-fault status encoding. */
.macro PREPARE_FAULT accessoff, fixupoff, faultva, writeaccess, faultstatus
    mov x0, #\accessoff
    mov x1, #\fixupoff
    ldr x2, =\faultva
    mov x3, #\writeaccess
    mov x4, #\faultstatus
    bl prepare_fault
.endm

.macro TEST_COPYIN_FAULT accessoff, sourceva, faultva, count, kerneloffset
    PREPARE_FAULT \accessoff, FAULT_COPYIN_FIXUP, \faultva, 0, FSC_TRANSLATION_L3
    bl reset_dest
    adr x0, copy_dest
    .if \kerneloffset
    add x0, x0, #\kerneloffset
    .endif
    ldr x1, =\sourceva
    mov x2, #\count
    bl tarwin_aarch64_copyin
    CHECK_COPY_FAILURE
.endm

.macro TEST_COPYIN_LARGE_FAULT accessoff, count
    PREPARE_FAULT \accessoff, FAULT_COPYIN_FIXUP, USER_UNMAPPED, 0, FSC_TRANSLATION_L3
    adr x0, large_copy_dest
    ldr x1, =USER_BASE
    mov x2, #\count
    bl tarwin_aarch64_copyin
    CHECK_COPY_FAILURE
.endm

.macro TEST_COPYOUT_FAULT accessoff, destva, faultva, count, kerneloffset
    PREPARE_FAULT \accessoff, FAULT_COPYOUT_FIXUP, \faultva, 1, FSC_TRANSLATION_L3
    ldr x0, =\destva
    adr x1, source_pattern
    .if \kerneloffset
    add x1, x1, #\kerneloffset
    .endif
    mov x2, #\count
    bl tarwin_aarch64_copyout
    CHECK_COPY_FAILURE
.endm

.macro TEST_COPYOUT_LARGE_FAULT accessoff, count
    PREPARE_FAULT \accessoff, FAULT_COPYOUT_FIXUP, USER_UNMAPPED, 1, FSC_TRANSLATION_L3
    ldr x0, =USER_BASE
    adr x1, large_copy_source
    mov x2, #\count
    bl tarwin_aarch64_copyout
    CHECK_COPY_FAILURE
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* With translation off, copyin/copyout still have exact arithmetic and
     * shape behavior.  These byte shapes are the same contract the later
     * translated user-memory execution must preserve. */
    TEST_COPYIN 0, 0, 1
    TEST_COPYIN 0, 0, 7
    TEST_COPYIN 0, 0, 8
    TEST_COPYIN 0, 0, 15
    TEST_COPYIN 0, 0, 64
    TEST_COPYIN 1, 1, 9
    TEST_COPYIN 3, 3, 31
    TEST_COPYIN 0, 1, 17
    TEST_COPYIN 2, 5, 33

    TEST_COPYOUT 0, 0, 1
    TEST_COPYOUT 0, 0, 7
    TEST_COPYOUT 0, 0, 8
    TEST_COPYOUT 0, 0, 15
    TEST_COPYOUT 0, 0, 64
    TEST_COPYOUT 1, 1, 9
    TEST_COPYOUT 0, 1, 17
    TEST_COPYOUT 2, 5, 33

    /* A zero-length copy performs no access and succeeds even with null
     * arguments; arithmetic overflow around either side fails closed. */
    mov x0, xzr
    mov x1, xzr
    mov x2, xzr
    bl tarwin_aarch64_copyin
    CHECK_COPY_SUCCESS
    mov x0, xzr
    mov x1, xzr
    mov x2, xzr
    bl tarwin_aarch64_copyout
    CHECK_COPY_SUCCESS

    mov x0, #-8
    adr x1, source_pattern
    mov x2, #16
    bl tarwin_aarch64_copyin
    CHECK_COPY_FAILURE
    adr x0, copy_dest
    mov x1, #-8
    mov x2, #16
    bl tarwin_aarch64_copyout
    CHECK_COPY_FAILURE

    /* Host VHE regime: E2H (34) selects the EL2&0 translation regime,
     * RW (31) requires AArch64 below EL2 and TGE (27) routes lower-EL
     * exceptions to EL2.  Admit the ordinary vector unit so the real entry
     * can save q0...q31 in its frame. */
    ldr x9, =0x0000000488000000
    msr hcr_el2, x9
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    isb

    /* Seed the valid user page while translation is off.  After PAN and the
     * user-only translation are active, a privileged kernel load of these
     * bytes must fault; LDTR/STTR remains the correct access form. */
    adr x10, source_pattern
    ldr x11, =USER_BASE
    mov x12, #96
1:  ldrb w13, [x10], #1
    strb w13, [x11], #1
    subs x12, x12, #1
    b.ne 1b
    dsb sy

    /* Build the four-level 16 KiB-granule table shape used by the Tarwin
     * kernel for a 48-bit input.  Blocks 32, 33 and 35 are identity-mapped
     * privileged read-write blocks.  Block 34 descriptors are pages: page
     * zero user read-write, page one and later absent. */
    adr x23, translation_tables
    add x1, x23, #16384
    orr x2, x1, #3
    str x2, [x23]                   /* level zero -> level one */
    add x24, x23, #32768
    orr x2, x24, #3
    str x2, [x1]                    /* level one -> level two */
    add x25, x23, #49152
    orr x2, x25, #3
    str x2, [x24, #(USER_DATA_BLOCK * 8)]  /* block 34 -> level three */

    mov x1, #32
    mov x3, #(0x400 | 0x300 | 1)    /* AF, inner-shareable, block */
2:  cmp x1, #USER_DATA_BLOCK
    b.eq 3f
    orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
3:  add x1, x1, #1
    cmp x1, #36
    b.lo 2b

    mov x3, #(0x400 | 0x300 | 3 | 0x40)  /* AF, inner-shareable, user RW page */
    mov x2, #(USER_DATA_BLOCK << 25)
    orr x2, x2, x3
    str x2, [x25]                   /* USER_BASE valid; USER_UNMAPPED absent */

    /* MAIR index zero is normal write-back cacheable memory.  T0SZ/T1SZ 16
     * select a 48-bit input and TG0/TG1 the mandatory 16 KiB granule; the
     * physical-address size is the machine's ID_AA64MMFR0 report, capped at
     * the non-LPA2 48-bit encoding. */
    mov x9, #0xff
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
    dsb sy
    isb

    /* Publish the per-CPU TPIDR_EL1 control block consumed by the vector
     * entry: exception-stack top, zero nesting, no user GCS gate, no MTE gate
     * and no speculation mitigation beyond the mandatory SB. */
    adr x9, percpu_control
    adr x10, exception_stack_top
    str x10, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    str xzr, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    str xzr, [x9, #TARWIN_PERCPU_USER_GCS]
    str xzr, [x9, #TARWIN_PERCPU_MTE]
    str xzr, [x9, #TARWIN_PERCPU_SPECULATION]
    msr tpidr_el1, x9

    adr x0, tarwin_aarch64_vectors
    bl tarwin_aarch64_install_exception_vectors
    cmp x0, #1
    b.ne fail_boot

    /* Materialize the exact access/fixup boundary once, through the same
     * assembly publisher the production dispatcher consumes. */
    adr x0, fault_table
    bl tarwin_aarch64_populate_user_copy_faults

    /* M, C and I.  The identity map lets the kernel continue at its linked
     * addresses, now through the same hardware walker user memory uses.  PAN
     * makes ordinary privileged user-page accesses fault; LDTR/STTR name the
     * deliberate unprivileged access boundary. */
    mrs x9, sctlr_el1
    orr x9, x9, #1
    orr x9, x9, #(1 << 2)
    orr x9, x9, #(1 << 12)
    msr sctlr_el1, x9
    isb
    msr pan, #1
    isb

    /* A successful word load and store through the user page prove the
     * primitives' exact result contract before fault injection begins. */
    ldr x0, =USER_BASE
    adr x1, word_result
    bl tarwin_aarch64_ldtr8
    CHECK_COPY_SUCCESS
    adr x9, source_pattern
    ldr x10, [x9]
    adr x12, word_result
    ldr x11, [x12]
    cmp x11, x10
    b.ne fail_copy

    ldr x0, =USER_BASE+8
    ldr x1, [x9, #8]
    bl tarwin_aarch64_sttr8
    CHECK_COPY_SUCCESS

    /* Successful bulk copies in both directions use the user translation,
     * not merely the shape-only memory tested before translation. */
    bl reset_dest
    adr x0, copy_dest
    ldr x1, =USER_BASE
    mov x2, #16
    bl tarwin_aarch64_copyin
    CHECK_COPY_SUCCESS
    adr x0, copy_dest
    adr x1, source_pattern
    mov x2, #16
    bl verify_copy
    cmp x0, #1
    b.ne fail_copy

    ldr x0, =USER_BASE
    adr x1, source_pattern+16
    mov x2, #16
    bl tarwin_aarch64_copyout
    CHECK_COPY_SUCCESS
    bl reset_dest
    adr x0, copy_dest
    ldr x1, =USER_BASE
    mov x2, #16
    bl tarwin_aarch64_copyin
    CHECK_COPY_SUCCESS
    adr x0, copy_dest
    adr x1, source_pattern+16
    mov x2, #16
    bl verify_copy
    cmp x0, #1
    b.ne fail_copy

    /* Prove PAN itself before trusting the successes above: an ordinary
     * privileged load of the valid user page must fault as a present-page
     * permission violation.  The dispatcher resumes at pan_probe_resume with
     * x2 still holding the sentinel installed before the access.  If PAN did
     * not fault, the load would overwrite x2 and this comparison fails. */
    adr x9, pan_probe_access
    adr x10, expected_access
    str x9, [x10]
    adr x9, pan_probe_resume
    adr x10, expected_fixup
    str x9, [x10]
    ldr x9, =USER_BASE
    adr x10, expected_far
    str x9, [x10]
    adr x10, expected_write
    str xzr, [x10]
    mov x9, #FSC_PERMISSION_L3
    adr x10, expected_status
    str x9, [x10]
    ldr x0, =USER_BASE
    mov x2, #0x1122
    mov x3, #0x1122
pan_probe_access:
    ldr x2, [x0]
pan_probe_resume:
    cmp x2, x3
    b.ne fail_copy

    /* Every exported faulting access is exact evidence.  Head cases use an
     * unaligned unmapped user address with the same relative alignment on
     * both sides.  Byte cases deliberately differ in relative alignment.
     * Chunk and tail cases cross from the valid first page into the absent
     * second page after the corresponding loop shape has been selected. */
    PREPARE_FAULT FAULT_LOAD8_ACCESS, FAULT_LOAD8_FIXUP, USER_UNMAPPED, 0, FSC_TRANSLATION_L3
    ldr x0, =USER_UNMAPPED
    adr x1, word_result
    bl tarwin_aarch64_ldtr8
    CHECK_COPY_FAILURE

    PREPARE_FAULT FAULT_STORE8_ACCESS, FAULT_STORE8_FIXUP, USER_UNMAPPED, 1, FSC_TRANSLATION_L3
    ldr x0, =USER_UNMAPPED
    ldr x1, =0x1122334455667788
    bl tarwin_aarch64_sttr8
    CHECK_COPY_FAILURE

    TEST_COPYIN_FAULT FAULT_COPYIN_HEAD_ACCESS, USER_UNMAPPED+1, USER_UNMAPPED+1, 9, 1
    TEST_COPYIN_LARGE_FAULT FAULT_COPYIN_CHUNK_ACCESS, USER_VALID_BYTES+8
    TEST_COPYIN_LARGE_FAULT FAULT_COPYIN_TAIL_ACCESS, USER_VALID_BYTES+1
    TEST_COPYIN_FAULT FAULT_COPYIN_BYTE_ACCESS, USER_UNMAPPED+1, USER_UNMAPPED+1, 9, 0

    TEST_COPYOUT_FAULT FAULT_COPYOUT_HEAD_ACCESS, USER_UNMAPPED+1, USER_UNMAPPED+1, 9, 1
    TEST_COPYOUT_LARGE_FAULT FAULT_COPYOUT_CHUNK_ACCESS, USER_VALID_BYTES+8
    TEST_COPYOUT_LARGE_FAULT FAULT_COPYOUT_TAIL_ACCESS, USER_VALID_BYTES+1
    TEST_COPYOUT_FAULT FAULT_COPYOUT_BYTE_ACCESS, USER_UNMAPPED+1, USER_UNMAPPED+1, 9, 0

    adr x9, faults_corrected
    ldr x9, [x9]
    cmp x9, #11                     /* PAN, load8, store8 and eight copy shapes */
    b.ne fail_copy

pass:
    adr x1, pass_message
    b finish
fail_boot:
    adr x1, boot_message
    b finish
fail_copy:
    adr x1, failure_message
    b finish
fail_dispatch:
    adr x1, dispatch_message
finish:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Record the exact evidence the next data abort must carry.  x0 and x1 are
 * byte offsets into the published table, x2 the user fault address, x3 the
 * write bit and x4 the expected data-fault status encoding. */
.balign 16
prepare_fault:
    adr x5, fault_table
    ldr x6, [x5, x0]
    adr x7, expected_access
    str x6, [x7]
    ldr x6, [x5, x1]
    adr x7, expected_fixup
    str x6, [x7]
    adr x7, expected_far
    str x2, [x7]
    adr x7, expected_write
    str x3, [x7]
    adr x7, expected_status
    str x4, [x7]
    ret

/* Fill all 96 destination bytes with a guard value. */
.balign 16
reset_dest:
    adr x9, copy_dest
    mov w10, #0xaa
    mov x11, #96
1:  strb w10, [x9], #1
    subs x11, x11, #1
    b.ne 1b
    ret

/* x0 destination, x1 source, x2 count. Returns x0=1 when exactly those bytes
 * match and the byte after a short copy still has the destination guard. */
.balign 16
verify_copy:
    mov x9, #0
1:  cmp x9, x2
    b.hs 2f
    ldrb w10, [x0, x9]
    ldrb w11, [x1, x9]
    cmp w10, w11
    b.ne 9f
    add x9, x9, #1
    b 1b
2:  cmp x2, #96
    b.hs 3f
    ldrb w10, [x0, x2]
    cmp w10, #0xaa
    b.ne 9f
3:  mov x0, #1
    ret
9:  mov x0, xzr
    ret

/* Composition-supplied dispatcher, running at EL2 on the per-CPU exception
 * stack.  Only the prepared exact kernel-mode user-memory fault may be
 * recovered; anything else is evidence of an integration failure, so the
 * probe stops rather than re-entering the faulting access forever. */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #4                      /* current EL using SPx, synchronous */
    b.ne fail_dispatch
    mrs x9, tpidr_el1
    ldr x10, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    cmp x10, #1
    b.ne fail_dispatch

    ldr x9, [x0, #TARWIN_FRAME_ESR]
    ubfx x10, x9, #26, #6
    cmp x10, #EC_DABORT_CURRENT
    b.ne fail_dispatch
    and x10, x9, #0x3f
    adr x12, expected_status
    ldr x11, [x12]
    cmp x10, x11
    b.ne fail_dispatch
    ubfx x10, x9, #6, #1
    adr x12, expected_write
    ldr x11, [x12]
    cmp x10, x11
    b.ne fail_dispatch

    ldr x10, [x0, #TARWIN_FRAME_ELR]
    adr x12, expected_access
    ldr x11, [x12]
    cmp x10, x11
    b.ne fail_dispatch
    ldr x10, [x0, #TARWIN_FRAME_FAR]
    adr x12, expected_far
    ldr x11, [x12]
    cmp x10, x11
    b.ne fail_dispatch

    adr x12, expected_fixup
    ldr x10, [x12]
    str x10, [x0, #TARWIN_FRAME_ELR]
    adr x12, faults_corrected
    ldr x10, [x12]
    add x10, x10, #1
    str x10, [x12]
    ret

/* Entry.S also references these composition symbols.  This probe never enters
 * them; reaching one is a harness failure. */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_dispatch
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_dispatch
.balign 16
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_dispatch

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-USER-COPY-FAULTS\n"
failure_message: .asciz "AARCH64-USER-COPY-FAILED\n"
boot_message: .asciz "AARCH64-USER-COPY-BOOT-FAILED\n"
dispatch_message: .asciz "AARCH64-USER-COPY-DISPATCH-FAILED\n"
.balign 16
source_pattern:
    .quad 0x0706050403020100, 0x0f0e0d0c0b0a0908
    .quad 0x1716151413121110, 0x1f1e1d1c1b1a1918
    .quad 0x2726252423222120, 0x2f2e2d2c2b2a2928
    .quad 0x3736353433323130, 0x3f3e3d3c3b3a3938
    .quad 0x4746454443424140, 0x4f4e4d4c4b4a4948
    .quad 0x5756555453525150, 0x5f5e5d5c5b5a5958
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 8
word_result: .space 8
faults_corrected: .space 8
expected_access: .space 8
expected_fixup: .space 8
expected_far: .space 8
expected_write: .space 8
expected_status: .space 8
fault_table: .space 112
.balign 16
copy_dest: .space 96
.balign 16
large_copy_source: .space 20480
.balign 16
large_copy_dest: .space 20480
.balign 16384
translation_tables: .space 65536
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
.balign 16
.space 4096
boot_stack_top:
.balign 16
exception_stack_base:
.space 8192
exception_stack_top:
