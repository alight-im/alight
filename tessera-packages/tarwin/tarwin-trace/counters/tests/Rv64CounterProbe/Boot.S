/*
 * Bare-metal harness for Tarwin's performance counters (Tarwin section
 * 28.3) on one hart of QEMU's virt machine, in supervisor mode as the
 * machine's firmware enters a kernel, translation off, interrupts masked.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the entry, the memory it runs on, a loop of a known number of
 * instructions, the memory routines the compiler calls and the reporting
 * and exit path through the firmware's debug console and system reset
 * extensions.  A trap before or inside the probe is reported as one, so a
 * hart or firmware without what the probe asks for is told apart from a
 * counter failure.
 */

.equ STACK_BYTES, 32768
.equ TABLE_BYTES, 16384

/* The SBI debug console extension, write byte. */
.equ DBCN, 0x4442434e
/* The SBI system reset extension. */
.equ SRST, 0x53525354

.section .text.boot,"ax"
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, probe_trap
    csrw stvec, t0
    la sp, probe_stack_end
    mv s0, zero
    call probe_main
    /* a0 is the failing step or zero; 'a' is step zero, the high four bits
     * before the low ones. */
    beqz a0, probe_pass
    la t0, fail_digits
    andi t1, a0, 0xf
    addi t1, t1, 'a'
    sb t1, 6(t0)
    srli t1, a0, 4
    andi t1, t1, 0xf
    addi t1, t1, 'a'
    sb t1, 5(t0)
    la a0, fail_digits
    j probe_report
probe_pass:
    la a0, pass_message
probe_report:
    mv t2, a0
1:  lbu a0, 0(t2)
    beqz a0, probe_exit
    li a6, 1
    li a7, DBCN
    ecall
    addi t2, t2, 1
    j 1b
probe_exit:
    /* System reset, shutdown, no reason: the machine stops here. */
    li a0, 0
    li a1, 0
    li a6, 0
    li a7, SRST
    ecall
2:  wfi
    j 2b

/* A trap reports itself as one with its cause's low bits, so a missing
 * counter, register or extension is told apart from a wrong count. */
.balign 4
probe_trap:
    la t0, trap_digits
    csrr t1, scause
    andi t2, t1, 0xf
    addi t2, t2, 'a'
    sb t2, 6(t0)
    srli t2, t1, 4
    andi t2, t2, 0xf
    addi t2, t2, 'a'
    sb t2, 5(t0)
    la a0, trap_digits
    j probe_report

/* void probe_spin(uint64_t rounds): exactly two instructions a round;
 * rounds is not zero. */
.balign 4
.globl probe_spin
probe_spin:
1:  addi a0, a0, -1
    bnez a0, 1b
    ret

/* uint64_t probe_table_address(void), uint64_t probe_table_bytes(void) */
.balign 4
.globl probe_table_address
probe_table_address:
    la a0, probe_table
    ret
.balign 4
.globl probe_table_bytes
probe_table_bytes:
    li a0, TABLE_BYTES
    ret

/* The compiler's memory routines, a byte at a time: the probe moves a few
 * hundred bytes in all. */
.balign 4
.globl memset
memset:
    beqz a2, 2f
    mv t0, a0
1:  sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, 1b
2:  ret
.balign 4
.globl memcpy
.globl memmove
memcpy:
memmove:
    beqz a2, 4f
    bltu a1, a0, 2f
    mv t0, a0
1:  lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, 1b
    ret
2:  add t0, a0, a2
    add a1, a1, a2
3:  addi t0, t0, -1
    addi a1, a1, -1
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a2, a2, -1
    bnez a2, 3b
4:  ret

.section .rodata
.balign 8
pass_message: .asciz "RV64-COUNTERS\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP aa\n"

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .skip STACK_BYTES
probe_stack_end:
.balign 64
probe_table: .skip TABLE_BYTES
