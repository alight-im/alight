/* Bare-metal harness for Tarwin's rv64 processor-admission probe.
 *
 * QEMU's virt machine enters `_start` on the boot hart in S-mode through
 * OpenSBI with a0 = hart id and a1 = the physical address of the machine's
 * device tree, translation off. The tree address is admission evidence, so
 * it is passed to Probe.swift untouched. The 16550 UART is the harness
 * output path and the SBI system-reset call its exit path; neither is
 * kernel functionality.
 *
 * `probe_main` returns zero on success or a failure number, printed here as
 * sixteen lowercase hex digits after "FAIL " so the harness log names the
 * exact evidence that refused admission.
 */

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    lla t0, probe_early_trap
    csrw stvec, t0
    lla sp, boot_stack_top
    mv fp, zero
    /* a0 and a1 are the boot hart's id and the device tree, exactly as the
       firmware handed them over. */
    call probe_main
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j shutdown

/* A trap before any vector the probe installs: the cause and pc are harness
   evidence, printed as two hex numbers after "TRAP ". */
.balign 4
probe_early_trap:
    csrw sie, zero
    csrr s0, scause
    csrr s1, sepc
    lla a0, trap_message
    call probe_write
    mv a0, s0
    call probe_hex64
    li a0, 32
    call probe_putc
    mv a0, s1
    call probe_hex64
    li a0, 10
    call probe_putc
    j shutdown_failure

/* void probe_fail(code): print "FAIL " and the number, then leave. */
.balign 4
.globl probe_fail
.type probe_fail,@function
probe_fail:
probe_fail_code:
    mv s0, a0
    lla a0, fail_message
    call probe_write
    mv a0, s0
    call probe_hex64
    li a0, 10
    call probe_putc
    j shutdown_failure

/* void probe_write(a0): write one NUL-terminated harness message to UART0. */
.balign 4
.globl probe_write
.type probe_write,@function
probe_write:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* void probe_putc(a0): write one byte to UART0. */
.balign 4
.globl probe_putc
.type probe_putc,@function
probe_putc:
    li t1, 0x10000000
    sb a0, 0(t1)
    ret

/* void probe_hex64(a0): print the value as exactly sixteen lowercase hex
   digits. Probe output keeps the machine evidence observable in the harness
   log instead of reducing every value to one boolean. */
.balign 4
.globl probe_hex64
.type probe_hex64,@function
probe_hex64:
    mv t2, a0
    li t3, 16
1:  srli t4, t2, 60
    li t5, 48
    add t5, t5, t4
    li t6, 58
    blt t5, t6, 2f
    addi t5, t5, 39
2:  li t0, 0x10000000
    sb t5, 0(t0)
    slli t2, t2, 4
    addi t3, t3, -1
    bnez t3, 1b
    ret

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
       requires the exact pass string, so the shutdown type stays the same. */
    j shutdown

/* The composition-owned symbols Entry.S references. No thread work is ever
   requested in this probe and no frame is ever dispatched; reaching either
   is a harness failure. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
0:  wfi
    j 0b

/* Addresses Probe.swift builds its discovery snapshots in. */
.balign 4
.globl probe_snapshot_address
.type probe_snapshot_address,@function
probe_snapshot_address:
    lla a0, probe_snapshot
    ret
.globl probe_scratch_address
.type probe_scratch_address,@function
probe_scratch_address:
    lla a0, probe_scratch
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-PROCESSOR-ADMISSION\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 8
probe_snapshot: .space 64
probe_scratch: .space 64
.balign 16
.space 32768
boot_stack_top:
