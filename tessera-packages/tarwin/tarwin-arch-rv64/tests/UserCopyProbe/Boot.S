/* Bare-metal execution probe for Tarwin's real rv64 bulk user-copy loops.
 *
 * QEMU/OpenSBI enters in S-mode. This positive-shape probe validates exact
 * byte order, alignment shapes, zero-length behavior, overflow refusal and
 * the sstatus.SUM-clear completion invariant. Fault redirection through user
 * page-table entries belongs to exception-dispatcher integration, not here.
 */

.macro CHECK_SUCCESS_AND_SUM_CLEAR
    mv s2, a0
    csrr t0, sstatus
    li t1, 0x40000                /* sstatus.SUM */
    and t0, t0, t1
    bnez t0, fail_copy
    li t1, 1
    bne s2, t1, fail_copy
.endm

.macro TEST_COPYIN dstoff, srcoff, count
    call reset_dest
    la a0, copy_dest
    addi a0, a0, \dstoff
    la a1, source_pattern
    addi a1, a1, \srcoff
    li a2, \count
    call tarwin_rv64_copyin
    CHECK_SUCCESS_AND_SUM_CLEAR
    la a0, copy_dest
    addi a0, a0, \dstoff
    la a1, source_pattern
    addi a1, a1, \srcoff
    li a2, \count
    call verify_copy
    li t0, 1
    bne a0, t0, fail_copy
.endm

.macro TEST_COPYOUT dstoff, srcoff, count
    call reset_dest
    la a0, copy_dest
    addi a0, a0, \dstoff
    la a1, source_pattern
    addi a1, a1, \srcoff
    li a2, \count
    call tarwin_rv64_copyout
    CHECK_SUCCESS_AND_SUM_CLEAR
    la a0, copy_dest
    addi a0, a0, \dstoff
    la a1, source_pattern
    addi a1, a1, \srcoff
    li a2, \count
    call verify_copy
    li t0, 1
    bne a0, t0, fail_copy
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la sp, boot_stack_top
    mv fp, zero

    /* copyin: same relative alignment, head/doubleword chunk/tail shapes. */
    TEST_COPYIN 0, 0, 1
    TEST_COPYIN 0, 0, 7
    TEST_COPYIN 0, 0, 8
    TEST_COPYIN 0, 0, 15
    TEST_COPYIN 0, 0, 64
    TEST_COPYIN 1, 1, 9
    TEST_COPYIN 3, 3, 31

    /* Incompatible relative alignment takes the byte-granular conservative
       path but must copy exactly the requested bytes. */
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
       arguments; nonzero null and overflowing spans fail closed. */
    li a0, 0
    li a1, 0
    li a2, 0
    call tarwin_rv64_copyin
    li t0, 1
    bne a0, t0, fail_copy
    li a0, 0
    li a1, 0
    li a2, 0
    call tarwin_rv64_copyout
    li t0, 1
    bne a0, t0, fail_copy

    li a0, 0
    la a1, source_pattern
    li a2, 1
    call tarwin_rv64_copyin
    bnez a0, fail_copy
    la a0, copy_dest
    li a1, 0
    li a2, 1
    call tarwin_rv64_copyin
    bnez a0, fail_copy

    li a0, -8
    la a1, source_pattern
    li a2, 16
    call tarwin_rv64_copyin
    bnez a0, fail_copy
    li a0, -8
    la a1, source_pattern
    li a2, 16
    call tarwin_rv64_copyout
    bnez a0, fail_copy

    /* load8/store8 complete through the same SUM bracket and exact result
       contract as the bulk loops. */
    la a0, source_pattern
    la a1, word_result
    call tarwin_rv64_user_load8
    CHECK_SUCCESS_AND_SUM_CLEAR
    ld t0, source_pattern
    ld t1, word_result
    bne t0, t1, fail_copy
    la a0, word_result
    ld a1, source_pattern+8
    call tarwin_rv64_user_store8
    CHECK_SUCCESS_AND_SUM_CLEAR
    ld t0, source_pattern+8
    ld t1, word_result
    bne t0, t1, fail_copy

    la a0, pass_message
    call write_uart
    j shutdown

fail_copy:
    la a0, failure_message
    call write_uart
    j shutdown

/* Fill all 96 destination bytes with a guard value. */
.balign 4
reset_dest:
    la t0, copy_dest
    li t1, 0xaa
    li t2, 96
1:  sb t1, 0(t0)
    addi t0, t0, 1
    addi t2, t2, -1
    bnez t2, 1b
    ret

/* a0 destination, a1 source, a2 count. Returns a0=1 when exactly those bytes
 * match and the byte after a short copy still has the destination guard.
 */
.balign 4
verify_copy:
    li t0, 0
1:  bgeu t0, a2, 2f
    add t1, a0, t0
    lbu t2, 0(t1)
    add t1, a1, t0
    lbu t3, 0(t1)
    bne t2, t3, 9f
    addi t0, t0, 1
    j 1b
2:  li t1, 96
    bgeu a2, t1, 3f
    add t1, a0, a2
    lbu t2, 0(t1)
    li t3, 0xaa
    bne t2, t3, 9f
3:  li a0, 1
    ret
9:  li a0, 0
    ret

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Composition symbols referenced by Entry.S but unreachable in this probe. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    j fail_copy
/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j fail_copy

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-USER-COPY-SHAPES\n"
failure_message: .asciz "RV64-USER-COPY-FAILED\n"

.balign 8
source_pattern:
    .quad 0x0706050403020100, 0x0f0e0d0c0b0a0908
    .quad 0x1716151413121110, 0x1f1e1d1c1b1a1918
    .quad 0x2726252423222120, 0x2f2e2d2c2b2a2928
    .quad 0x3736353433323130, 0x3f3e3d3c3b3a3938
    .quad 0x4746454443424140, 0x4f4e4d4c4b4a4948
    .quad 0x5756555453525150, 0x5f5e5d5c5b5a5958

.section .bss,"aw",@nobits
.balign 8
word_result: .zero 8
.balign 16
copy_dest: .zero 96
.balign 16
    .zero 16384
boot_stack_top:
