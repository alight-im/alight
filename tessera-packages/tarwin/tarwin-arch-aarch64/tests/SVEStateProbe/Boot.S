/*
 * Bare-metal execution probe for the lazy non-streaming SVE state primitives.
 * It runs at EL2 in QEMU's virt machine. Semihosting is only the harness's
 * output and exit mechanism, not kernel functionality.
 */
.arch armv8.5-a
.arch_extension sve2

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

    bl tarwin_aarch64_sve_vector_length
    mov x19, x0
    cmp x19, #16
    b.lo fail_length
    cmp x19, #256
    b.hi fail_length
    tst x19, #15
    b.ne fail_length

    /* size = 64 + 32*vl + 17*(vl/8). */
    lsl x20, x19, #5
    lsr x21, x19, #3
    lsl x22, x21, #4
    add x22, x22, x21
    add x20, x20, x22
    add x20, x20, #64

    /* Distinct ordinary z-register contents and varied predicate shapes. */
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
    setffr

    adr x0, sve_state_a
    mov x1, #8800
    bl tarwin_aarch64_sve_save
    cmp x0, #1
    b.ne fail_save

    /* The length header is publication evidence for the complete image. */
    adr x9, sve_state_a
    ldr x10, [x9]
    cmp x10, x19
    b.ne fail_header

    /* Destroy the live register lane before restoring it. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #0
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    pfalse p\n\().b
.endr
    pfalse p0.b
    wrffr p0.b

    adr x0, sve_state_a
    mov x1, x20
    bl tarwin_aarch64_sve_restore
    cmp x0, #1
    b.ne fail_restore

    /* Save the restored lane and compare every byte of both dynamic images. */
    adr x0, sve_state_b
    mov x1, #8800
    bl tarwin_aarch64_sve_save
    cmp x0, #1
    b.ne fail_resave

    mov x23, xzr
    adr x24, sve_state_a
    adr x25, sve_state_b
0:  cmp x23, x20
    b.hs images_match
    ldrb w10, [x24, x23]
    ldrb w11, [x25, x23]
    cmp w10, w11
    b.ne fail_compare
    add x23, x23, #1
    b 0b

images_match:
    /* A short extent, misaligned storage and nonzero reserved header bytes
     * are invalid input, never partial restore permission.
     */
    adr x0, sve_state_a
    sub x1, x20, #1
    bl tarwin_aarch64_sve_restore
    cbnz x0, fail_validation

    adr x0, sve_state_a + 1
    mov x1, #8800
    bl tarwin_aarch64_sve_save
    cbnz x0, fail_validation

    adr x0, sve_state_a
    mov x1, #1
    bl tarwin_aarch64_sve_save
    cbnz x0, fail_validation

    adr x9, sve_state_a
    mov x10, #1
    str x10, [x9, #8]
    mov x0, x9
    mov x1, x20
    bl tarwin_aarch64_sve_restore
    cbnz x0, fail_validation

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_ok_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_wrong_el:
    adr x1, wrong_el_message
    b fail_with_message
fail_length:
    adr x1, length_message
    b fail_with_message
fail_save:
    adr x1, save_message
    b fail_with_message
fail_header:
    adr x1, header_message
    b fail_with_message
fail_restore:
    adr x1, restore_message
    b fail_with_message
fail_resave:
    adr x1, resave_message
    b fail_with_message
fail_compare:
    adr x1, compare_message
    b fail_with_message
fail_validation:
    adr x1, validation_message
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
pass_message: .asciz "AARCH64-SVE-STATE-ROUNDTRIP\n"
failure_message: .asciz "AARCH64-SVE-STATE-FAILED\n"
wrong_el_message: .asciz "AARCH64-SVE-STATE-NOT-EL2\n"
length_message: .asciz "AARCH64-SVE-STATE-BAD-LENGTH\n"
save_message: .asciz "AARCH64-SVE-STATE-SAVE-FAILED\n"
header_message: .asciz "AARCH64-SVE-STATE-HEADER-MISMATCH\n"
restore_message: .asciz "AARCH64-SVE-STATE-RESTORE-FAILED\n"
resave_message: .asciz "AARCH64-SVE-STATE-RESAVE-FAILED\n"
compare_message: .asciz "AARCH64-SVE-STATE-IMAGE-MISMATCH\n"
validation_message: .asciz "AARCH64-SVE-STATE-INVALID-INPUT-ACCEPTED\n"
.balign 8
exit_ok_block: .quad 0x20026, 0
exit_failure_block: .quad 0x20026, 1

.section .bss,"aw",%nobits
.balign 16
sve_state_a: .space 8800
sve_state_b: .space 8800
.balign 16
.space 32768
boot_stack_top:
