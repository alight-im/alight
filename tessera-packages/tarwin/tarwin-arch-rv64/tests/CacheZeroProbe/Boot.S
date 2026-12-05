/* Bare-metal execution probe for the rv64 Zicboz cache-block zero primitive.
 *
 * QEMU/OpenSBI enters in S-mode. The probe fills five adjacent 64-byte
 * blocks with a nonzero pattern, asks the production span primitive to zero
 * exactly the middle three, then proves:
 *   - the middle 192 bytes are all zero,
 *   - the leading and trailing cache blocks retain every byte,
 *   - no unexpected trap occurred.
 * The observable memory effect is real evidence even though QEMU's cache
 * hierarchy itself is coherent: a no-op, wrong operand stride or incomplete
 * loop fails the exact byte checks.
 */
.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trapped
    csrw stvec, t0
    la sp, boot_stack_top
    mv fp, zero

    /* Fill all five blocks with one repeating nonzero qword pattern. */
    la t0, probe_span
    li t1, 40
    li t2, 0x5a5a5a5a5a5a5a5a
fill_loop:
    sd t2, 0(t0)
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, fill_loop

    /* Zero the middle three complete blocks through the production primitive. */
    la a0, probe_span
    addi a0, a0, 64
    li a1, 3
    call tarwin_rv64_cbo_zero_blocks

    /* The first guard block must be untouched. At loop exit t0 is exactly
       probe_span + 64, the first address that should be zero. */
    la t0, probe_span
    li t1, 8
    li t2, 0x5a5a5a5a5a5a5a5a
check_before_loop:
    ld t3, 0(t0)
    bne t3, t2, fail_before
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, check_before_loop

    /* All 24 qwords of the three requested blocks must be zero. */
    li t1, 24
check_zero_loop:
    ld t3, 0(t0)
    bnez t3, fail_zero
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, check_zero_loop

    /* The trailing guard block must still hold the original pattern. */
    li t1, 8
check_after_loop:
    ld t3, 0(t0)
    bne t3, t2, fail_after
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, check_after_loop

    la a0, pass_message
    call write_uart
    j shutdown

fail_before:
    la a0, before_message
    call write_uart
    j shutdown
fail_zero:
    la a0, zero_message
    call write_uart
    j shutdown
fail_after:
    la a0, after_message
    call write_uart
    j shutdown

.balign 4
trapped:
    la a0, trap_message
    call write_uart
    j shutdown

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* The reporting path deliberately uses the architectural SBI call itself. */
shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Composition symbols referenced by unused parts of Entry.S. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
0:  unimp
    j 0b

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-CACHE-ZERO\n"
before_message: .asciz "RV64-CACHE-ZERO-FAIL leading block changed\n"
zero_message: .asciz "RV64-CACHE-ZERO-FAIL requested bytes nonzero\n"
after_message: .asciz "RV64-CACHE-ZERO-FAIL trailing block changed\n"
trap_message: .asciz "RV64-CACHE-ZERO-FAIL trap\n"

.section .bss,"aw",@nobits
.balign 16
    .zero 4096
boot_stack_top:
.balign 64
probe_span:
    .zero 320
