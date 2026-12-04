/* Bare-metal execution probe for tarwin_sbi_model_identity. QEMU's virt
 * machine enters in S-mode through OpenSBI. The 16550 UART is used only as
 * the harness output path; it is not kernel functionality.
 */

/* Print one 64-bit value as exactly sixteen lowercase hex digits, then a
 * newline. Probe-only output makes the machine evidence observable in the
 * harness log instead of reducing every value to one boolean.
 */
.macro print_hex64 reg
    li t0, 0x10000000
    mv t2, \reg
    li t3, 16
1:  srli t4, t2, 60
    li t5, 48
    add t5, t5, t4
    li t6, 58
    blt t5, t6, 2f
    addi t5, t5, 39
2:  sb t5, 0(t0)
    slli t2, t2, 4
    addi t3, t3, -1
    bnez t3, 1b
    li t5, 10
    sb t5, 0(t0)
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la sp, boot_stack_top
    mv fp, zero

    la s0, identity_output
    mv a0, s0
    call tarwin_sbi_model_identity
    li t0, 1
    bne a0, t0, fail_transport

    /* Independently repeat the three BASE calls and compare every machine
       value. Static assembly conformance owns exact selector/store order;
       this execution check proves that the real object completes the SBI
       round trip and publishes exactly what firmware returns. */
    li a7, 16
    li a6, 4
    ecall
    bnez a0, fail_transport
    ld t0, 0(s0)
    bne a1, t0, fail_mismatch

    li a7, 16
    li a6, 5
    ecall
    bnez a0, fail_transport
    ld t0, 8(s0)
    bne a1, t0, fail_mismatch

    li a7, 16
    li a6, 6
    ecall
    bnez a0, fail_transport
    ld t0, 16(s0)
    bne a1, t0, fail_mismatch

    ld t1, 0(s0)
    print_hex64 t1
    ld t1, 8(s0)
    print_hex64 t1
    ld t1, 16(s0)
    print_hex64 t1

    /* The same execution probe covers the SBI specification-version
       transport: the primitive publishes the value half as its result, and
       an independent BASE call must return that same value. */
    call tarwin_sbi_spec_version
    mv s1, a0
    li a7, 16
    li a6, 0
    ecall
    bnez a0, fail_transport
    bne a1, s1, fail_mismatch
    print_hex64 s1

    la a0, pass_message
    call write_uart
    j shutdown

fail_transport:
    la a0, transport_message
    call write_uart
    j shutdown_failure
fail_mismatch:
    la a0, mismatch_message
    call write_uart
    j shutdown_failure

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

shutdown_failure:
    /* QEMU has no architected nonzero exit through SBI shutdown. The harness
       requires the exact pass string, so the shutdown type remains the same. */
    j shutdown

/* The composition-owned symbols referenced by Entry.S. This probe exercises
   only the SBI primitive; reaching any of these is a harness failure. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
0:  wfi
    j 0b
/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
0:  wfi
    j 0b

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-MACHINE-IDENTITY-SBI-BASE\n"
transport_message: .asciz "RV64-MACHINE-IDENTITY-TRANSPORT-FAILED\n"
mismatch_message: .asciz "RV64-MACHINE-IDENTITY-MISMATCH\n"

.section .bss,"aw",@nobits
.balign 8
identity_output: .space 24
.balign 16
.space 16384
boot_stack_top:
