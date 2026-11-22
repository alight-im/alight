/*
 * Bare-metal harness for Tarwin's rv64 memory routines (Memory.S).
 *
 * The checks themselves are Probe.swift, compiled as Embedded Swift the way
 * kernel code is, so the routines are also exercised by whatever copies and
 * fills the compiler emits for that code.  QEMU's firmware enters in
 * S-mode; this file gives the probe a stack and a trap vector that fails
 * the run.  sstatus.FS and sstatus.VS stay off, so a floating-point or
 * vector instruction in a routine or in the probe traps.  The UART and the
 * SBI reset call are the harness's reporting path, not kernel
 * functionality.
 */

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trapped
    csrw stvec, t0
    li t0, 0x6600                 /* sstatus.FS and sstatus.VS */
    csrc sstatus, t0
    la sp, boot_stack_top
    mv fp, zero

    la a0, probe_left
    la a1, probe_right
    la a2, probe_large
    call probe_main
    bnez a0, fail

    la a0, pass_message
    call probe_write
    j shutdown

fail:
    slli a0, a0, 5                /* 32 bytes per message */
    la t0, failure_messages
    add a0, a0, t0
    call probe_write
    j shutdown

.balign 4
trapped:
    la a0, trap_message
    call probe_write
    j shutdown

/* uint64_t probe_instructions(void): instructions retired so far. */
.globl probe_instructions
probe_instructions:
    rdinstret a0
    ret

/* void probe_write(const char *text): a NUL-terminated line to UART0. */
.globl probe_write
probe_write:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354             /* SBI system reset: shutdown */
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

.section .rodata,"a",@progbits
.balign 32
failure_messages:
    .balign 32
    .asciz "unused\n"
    .balign 32
    .asciz "FAIL memcpy\n"
    .balign 32
    .asciz "FAIL memmove\n"
    .balign 32
    .asciz "FAIL memset\n"
    .balign 32
    .asciz "FAIL memcmp\n"
    .balign 32
    .asciz "FAIL bcmp\n"
    .balign 32
    .asciz "FAIL compiler-emitted copy\n"
    .balign 32
    .asciz "FAIL benchmark\n"
pass_message: .asciz "RV64-MEMORY-ROUTINES\n"
trap_message: .asciz "FAIL unexpected trap\n"

.section .bss,"aw",@nobits
.balign 16
    .zero 32768
boot_stack_top:
.balign 64
.globl probe_left
probe_left: .zero 4096
.globl probe_right
probe_right: .zero 4096
/* Two 1 MiB halves for the cost measurements. */
.globl probe_large
probe_large: .zero 2097152
