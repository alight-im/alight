/*
 * Bare-metal execution probe for Tarwin's real aarch64 bulk user-copy loops.
 * QEMU runs with the MMU off, so this validates exact byte order, alignment
 * shapes, zero-length behavior and overflow refusal. Fault redirection through
 * page tables is checked by the exception-dispatcher model and integration
 * composition, not claimed by this probe.
 */

.macro TEST_COPYIN dstoff, srcoff, count
    bl reset_dest
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl tarwin_aarch64_copyin
    cmp x0, #1
    b.ne fail_copy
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
    cmp x0, #1
    b.ne fail_copy
    adr x0, copy_dest+\dstoff
    adr x1, source_pattern+\srcoff
    mov x2, #\count
    bl verify_copy
    cmp x0, #1
    b.ne fail_copy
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

    /* copyin: same relative alignment, head/vector-width chunk/tail shapes. */
    TEST_COPYIN 0, 0, 1
    TEST_COPYIN 0, 0, 7
    TEST_COPYIN 0, 0, 8
    TEST_COPYIN 0, 0, 15
    TEST_COPYIN 0, 0, 64
    TEST_COPYIN 1, 1, 9
    TEST_COPYIN 3, 3, 31

    /* copyin: incompatible relative alignment must take the byte path but
     * still copy exactly the requested bytes.
     */
    TEST_COPYIN 0, 1, 17
    TEST_COPYIN 2, 5, 33

    /* copyout exercises the same shapes in the store-to-user direction. */
    TEST_COPYOUT 0, 0, 1
    TEST_COPYOUT 0, 0, 7
    TEST_COPYOUT 0, 0, 8
    TEST_COPYOUT 0, 0, 15
    TEST_COPYOUT 0, 0, 64
    TEST_COPYOUT 1, 1, 9
    TEST_COPYOUT 0, 1, 17
    TEST_COPYOUT 2, 5, 33

    /* A zero-length copy performs no access and succeeds even with null
     * arguments; arithmetic overflow around either side fails closed.
     */
    mov x0, xzr
    mov x1, xzr
    mov x2, xzr
    bl tarwin_aarch64_copyin
    cmp x0, #1
    b.ne fail_copy
    mov x0, xzr
    mov x1, xzr
    mov x2, xzr
    bl tarwin_aarch64_copyout
    cmp x0, #1
    b.ne fail_copy

    mov x0, #-8
    adr x1, source_pattern
    mov x2, #16
    bl tarwin_aarch64_copyin
    cbnz x0, fail_copy
    adr x0, copy_dest
    mov x1, #-8
    mov x2, #16
    bl tarwin_aarch64_copyout
    cbnz x0, fail_copy

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_copy:
    adr x1, failure_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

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
 * match and the byte after a short copy still has the destination guard.
 */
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

/* Composition symbols referenced by Entry.S but unreachable in this probe. */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_copy
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_copy
.balign 16
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_copy
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail_copy

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-USER-COPY-SHAPES\n"
failure_message: .asciz "AARCH64-USER-COPY-FAILED\n"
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
.balign 16
copy_dest: .space 96
.balign 16
.space 4096
boot_stack_top:
