/*
 * Bare-metal execution probe for the lazy SME2 streaming-vector, ZA and ZT0
 * state primitives. It runs at EL2 in QEMU's virt machine. Semihosting is
 * only the harness's output and exit mechanism, not kernel functionality.
 */
.arch armv8.5-a
.arch_extension sme2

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

    /* HCR_EL2 = E2H | TGE | RW: Tarwin's EL2 host regime. CPTR_EL2's
     * ZEN/SMEN fields have the host-regime meaning only after this. */
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb

    /* ID_AA64PFR1_EL1.SME value 2 is FEAT_SME2, the profile whose ZT0
     * state the primitives save. An older or absent SME is a machine fact:
     * report NOT RUN rather than executing an undefined instruction. */
    mrs x9, id_aa64pfr1_el1
    ubfx x9, x9, #24, #4
    cmp x9, #2
    b.ne absent

    /* CPTR_EL2 FPEN, ZEN and SMEN pairs open EL2 access to the ordinary
     * vector unit, scalable-vector state and SME state. FPEN is not optional:
     * the architecture gives an ordinary floating-point access trap priority
     * over SME use, including RDSVL. The probe runs before the kernel's normal
     * control composition. */
    mrs x9, cptr_el2
    orr x9, x9, #(3 << 16)
    orr x9, x9, #(3 << 20)
    orr x9, x9, #(3 << 24)
    msr cptr_el2, x9
    isb

    /* Tarwin's SME2 profile at the minimum streaming length: LEN=0
     * (128 bits), EZT0 enabled and FA64 disabled. */
    mov x9, #(1 << 30)
    msr s3_4_c1_c2_6, x9          /* SMCR_EL2 */
    isb

    /* The SVCR primitive accepts exactly architectural SM/ZA state. */
    mov x0, #3
    bl tarwin_aarch64_sme_svcr_write
    cmp x0, #1
    b.ne fail_svcr
    bl tarwin_aarch64_sme_svcr_read
    cmp x0, #3
    b.ne fail_svcr

    bl tarwin_aarch64_streaming_sve_vector_length
    mov x19, x0
    cmp x19, #16
    b.ne fail_length

    /* Streaming z/p size at 128 bits: 64 + 32*16 + 16*(16/8) = 608. */
    mov x20, #608

    /* Distinct ordinary streaming z-register contents and varied predicates. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #\n
.endr
    ptrue p0.b
    pfalse p1.b
    ptrue p2.h
    ptrue p3.s
    ptrue p4.d
    pfalse p5.b
    ptrue p6.b
    ptrue p7.h
    ptrue p8.s
    pfalse p8.b
    ptrue p9.d
    ptrue p10.h
    pfalse p10.b
    ptrue p11.b
    ptrue p12.d
    pfalse p13.b
    ptrue p14.s
    ptrue p15.b

    adr x0, streaming_state_a
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_save
    cmp x0, #1
    b.ne fail_streaming_save

    adr x9, streaming_state_a
    ldr x10, [x9]
    cmp x10, x19
    b.ne fail_streaming_header

    /* Destroy the live streaming vector lane before restoring it. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #0
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    pfalse p\n\().b
.endr

    adr x0, streaming_state_a
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_restore
    cmp x0, #1
    b.ne fail_streaming_restore

    adr x0, streaming_state_b
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_save
    cmp x0, #1
    b.ne fail_streaming_resave

    mov x23, xzr
    adr x24, streaming_state_a
    adr x25, streaming_state_b
0:  cmp x23, x20
    b.hs streaming_images_match
    ldrb w10, [x24, x23]
    ldrb w11, [x25, x23]
    cmp w10, w11
    b.ne fail_streaming_compare
    add x23, x23, #1
    b 0b

streaming_images_match:
    /* A short extent, misaligned storage and nonzero reserved header bytes
     * are invalid input, never partial copy permission. */
    adr x0, streaming_state_a
    sub x1, x20, #1
    bl tarwin_aarch64_streaming_sve_restore
    cbnz x0, fail_streaming_validation

    adr x0, streaming_state_a + 1
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_save
    cbnz x0, fail_streaming_validation

    adr x9, streaming_state_a
    mov x10, #1
    str x10, [x9, #8]
    mov x0, x9
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_restore
    cbnz x0, fail_streaming_validation
    str xzr, [x9, #8]

    /* ZA/ZT0 size at 128 bits: 128 + 16*16 = 384. */
    mov x21, #384

    /* Fill 64 bytes of ZT0 source followed by 256 bytes of ZA rows with a
     * nonzero byte pattern. The data source is ordinary memory; only the
     * architectural copies under test move it into and out of matrix state. */
    mov x23, xzr
    adr x24, za_source
0:  cmp x23, #320
    b.hs za_source_ready
    mov x10, #37
    mul x11, x23, x10
    add x11, x11, #17
    strb w11, [x24, x23]
    add x23, x23, #1
    b 0b

za_source_ready:
    zero {za}
    zero {zt0}
    adr x14, za_source
    ldr zt0, [x14]
    add x15, x14, #64
    mov w12, wzr
0:  ldr za[w12, 0], [x15]
    add x15, x15, x19
    add w12, w12, #1
    cmp x12, x19
    b.ne 0b

    adr x0, za_state_a
    mov x1, x21
    bl tarwin_aarch64_sme_za_save
    cmp x0, #1
    b.ne fail_za_save

    adr x9, za_state_a
    ldr x10, [x9]
    cmp x10, x19
    b.ne fail_za_header

    zero {za}
    zero {zt0}

    adr x0, za_state_a
    mov x1, x21
    bl tarwin_aarch64_sme_za_restore
    cmp x0, #1
    b.ne fail_za_restore

    adr x0, za_state_b
    mov x1, x21
    bl tarwin_aarch64_sme_za_save
    cmp x0, #1
    b.ne fail_za_resave

    mov x23, xzr
    adr x24, za_state_a
    adr x25, za_state_b
0:  cmp x23, x21
    b.hs za_images_match
    ldrb w10, [x24, x23]
    ldrb w11, [x25, x23]
    cmp w10, w11
    b.ne fail_za_compare
    add x23, x23, #1
    b 0b

za_images_match:
    adr x0, za_state_a
    sub x1, x21, #1
    bl tarwin_aarch64_sme_za_restore
    cbnz x0, fail_za_validation

    adr x0, za_state_a + 1
    mov x1, x21
    bl tarwin_aarch64_sme_za_save
    cbnz x0, fail_za_validation

    adr x9, za_state_a
    mov x10, #1
    str x10, [x9, #8]
    mov x0, x9
    mov x1, x21
    bl tarwin_aarch64_sme_za_restore
    cbnz x0, fail_za_validation

    /* Mode is part of validity: a ZA image cannot be saved with ZA off, a
     * streaming image cannot be saved with SM off, and SVCR writes reject
     * bits outside SM/ZA. State after these checks is deliberately dead. */
    mov x0, #1
    bl tarwin_aarch64_sme_svcr_write
    cmp x0, #1
    b.ne fail_mode
    adr x0, za_state_a
    mov x1, x21
    bl tarwin_aarch64_sme_za_save
    cbnz x0, fail_mode

    mov x0, xzr
    bl tarwin_aarch64_sme_svcr_write
    cmp x0, #1
    b.ne fail_mode
    adr x0, streaming_state_a
    mov x1, x20
    bl tarwin_aarch64_streaming_sve_save
    cbnz x0, fail_mode
    adr x0, za_state_a
    mov x1, x21
    bl tarwin_aarch64_sme_za_save
    cbnz x0, fail_mode

    mov x0, #4
    bl tarwin_aarch64_sme_svcr_write
    cbnz x0, fail_mode
    bl tarwin_aarch64_sme_svcr_read
    cbnz x0, fail_mode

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
fail_svcr:
    adr x1, svcr_message
    b fail_with_message
fail_length:
    adr x1, length_message
    b fail_with_message
fail_streaming_save:
    adr x1, streaming_save_message
    b fail_with_message
fail_streaming_header:
    adr x1, streaming_header_message
    b fail_with_message
fail_streaming_restore:
    adr x1, streaming_restore_message
    b fail_with_message
fail_streaming_resave:
    adr x1, streaming_resave_message
    b fail_with_message
fail_streaming_compare:
    adr x1, streaming_compare_message
    b fail_with_message
fail_streaming_validation:
    adr x1, streaming_validation_message
    b fail_with_message
fail_za_save:
    adr x1, za_save_message
    b fail_with_message
fail_za_header:
    adr x1, za_header_message
    b fail_with_message
fail_za_restore:
    adr x1, za_restore_message
    b fail_with_message
fail_za_resave:
    adr x1, za_resave_message
    b fail_with_message
fail_za_compare:
    adr x1, za_compare_message
    b fail_with_message
fail_za_validation:
    adr x1, za_validation_message
    b fail_with_message
fail_mode:
    adr x1, mode_message
    b fail_with_message
failure:
    adr x1, failure_message
fail_with_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_failure_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Composition-owned symbols referenced by Entry.S. Reaching one is failure. */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b failure
.balign 16
/* No probe step requests thread work: reaching it is a failure. */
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

.section .rodata
pass_message: .asciz "AARCH64-SME-STATE-ROUNDTRIP\n"
absent_message: .asciz "AARCH64-SME-ABSENT\n"
failure_message: .asciz "AARCH64-SME-STATE-FAILED\n"
wrong_el_message: .asciz "AARCH64-SME-NOT-EL2\n"
svcr_message: .asciz "AARCH64-SME-SVCR-FAILED\n"
length_message: .asciz "AARCH64-SME-BAD-LENGTH\n"
streaming_save_message: .asciz "AARCH64-SME-STREAMING-SAVE-FAILED\n"
streaming_header_message: .asciz "AARCH64-SME-STREAMING-HEADER-MISMATCH\n"
streaming_restore_message: .asciz "AARCH64-SME-STREAMING-RESTORE-FAILED\n"
streaming_resave_message: .asciz "AARCH64-SME-STREAMING-RESAVE-FAILED\n"
streaming_compare_message: .asciz "AARCH64-SME-STREAMING-IMAGE-MISMATCH\n"
streaming_validation_message: .asciz "AARCH64-SME-STREAMING-INVALID-INPUT-ACCEPTED\n"
za_save_message: .asciz "AARCH64-SME-ZA-SAVE-FAILED\n"
za_header_message: .asciz "AARCH64-SME-ZA-HEADER-MISMATCH\n"
za_restore_message: .asciz "AARCH64-SME-ZA-RESTORE-FAILED\n"
za_resave_message: .asciz "AARCH64-SME-ZA-RESAVE-FAILED\n"
za_compare_message: .asciz "AARCH64-SME-ZA-IMAGE-MISMATCH\n"
za_validation_message: .asciz "AARCH64-SME-ZA-INVALID-INPUT-ACCEPTED\n"
mode_message: .asciz "AARCH64-SME-MODE-VALIDATION-FAILED\n"
.balign 8
exit_ok_block: .quad 0x20026, 0
exit_failure_block: .quad 0x20026, 1

.section .bss,"aw",%nobits
.balign 16
streaming_state_a: .space 608
streaming_state_b: .space 608
.balign 16
za_state_a: .space 384
za_state_b: .space 384
.balign 16
za_source: .space 320
.balign 16
.space 32768
boot_stack_top:
