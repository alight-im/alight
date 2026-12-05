/* Bare-metal execution probe for the rv64 SBI system-reset boundary.
 *
 * QEMU/OpenSBI enters in S-mode. The probe first proves the production
 * SRST presence primitive sees the extension, then reports its pass marker
 * and asks for shutdown through the production tarwin_sbi_system_reset
 * ECALL sequence itself. A successful terminal transition never returns;
 * QEMU exiting after the marker is the positive evidence. Any return is a
 * refusal and is printed as a failure before the harness ends the machine
 * through its own reporting path.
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

    call tarwin_sbi_srst_present
    li t0, 1
    bne a0, t0, fail_absent

    la a0, pass_message
    call write_uart

    li a0, 0                      /* shutdown */
    li a1, 0                      /* no failure reason */
    call tarwin_sbi_system_reset

    /* SRST is terminal when accepted. Reaching this point is firmware's
       refusal, which the primitive must have returned unchanged in a0. */
    la a0, returned_message
    call write_uart
    j shutdown

fail_absent:
    la a0, absent_message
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

/* The reporting path deliberately uses the architectural SBI call itself,
   never the production primitive under test. */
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
pass_message: .asciz "RV64-SYSTEM-RESET\n"
absent_message: .asciz "RV64-SYSTEM-RESET-FAIL absent\n"
returned_message: .asciz "RV64-SYSTEM-RESET-FAIL returned\n"
trap_message: .asciz "RV64-SYSTEM-RESET-FAIL trap\n"

.section .bss,"aw",@nobits
.balign 16
    .zero 4096
boot_stack_top:
