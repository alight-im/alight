/* Machine-mode firmware for the rv64 CPPC performance-port probe: a
 * stand-in for the SBI implementation of a platform whose harts have the
 * collaborative processor performance control extension. It delegates
 * traps, grants the supervisor what the boot harness enables, enters the
 * kernel image in S-mode and answers:
 *
 *   legacy console putchar   the harness's reporting path
 *   base probe_extension     FWFT and CPPC are present
 *   FWFT set / get           LANDING_PAD and SHADOW_STACK, LOCK honoured
 *   CPPC probe / write       the performance registers below
 *   system reset             ends the run through the test device
 *   0x0A000000               the harness asks what firmware did
 *
 * The stand-in has desired-performance register 5, maximum-performance
 * register 7 and the read-only reference performance counter 11, each at
 * the thirty-two bits the CPPC register table states. Writes of 11 are
 * denied, so the probe can prove both write ordering and refusal
 * propagation. Register probes and write attempts are counted; every
 * write attempt is appended to a rolling journal as twelve bits: the low
 * four bits of the register number over the low eight bits of the value.
 */
.equ CPPC, 0x43505043
.equ FWFT, 0x46574654
.equ SRST, 0x53525354
.equ FACTS, 0x0a000000
.equ TEST_DEVICE, 0x100000
.equ UART, 0x10000000
.equ KERNEL, 0x80200000

.section .text.firmware,"ax",@progbits
.balign 4
.globl _start
_start:
    la t0, firmware_trap
    csrw mtvec, t0
    la sp, firmware_stack_top
    csrw mscratch, sp
    /* Everything but the supervisor's environment calls goes to S-mode. */
    li t0, -1
    li t1, 0xa00
    xor t0, t0, t1
    csrw medeleg, t0
    li t0, 0x222
    csrw mideleg, t0
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1f
    csrw pmpcfg0, t0
    li t0, 1
    slli t0, t0, 63               /* menvcfg.STCE: stimecmp is the supervisor's */
    csrw menvcfg, t0
    li t0, 7
    csrw mcounteren, t0
    /* F and V usable, previous mode S, interrupts off. */
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x6e00
    csrs mstatus, t0
    li t0, KERNEL
    csrw mepc, t0
    li a0, 0
    li a1, 0
    mret

.balign 4
firmware_trap:
    csrrw sp, mscratch, sp
    addi sp, sp, -32
    sd t0, 0(sp)
    sd t1, 8(sp)
    sd t2, 16(sp)
    csrr t0, mcause
    li t1, 9
    bne t0, t1, firmware_fail
    li t1, 1
    beq a7, t1, 5f
    li t1, 0x10
    beq a7, t1, 10f
    li t1, FWFT
    beq a7, t1, 20f
    li t1, CPPC
    beq a7, t1, 50f
    li t1, FACTS
    beq a7, t1, 70f
    li t1, SRST
    beq a7, t1, firmware_power_off
1:  li a0, -2                     /* not supported */
    j 90f

5:  li t1, UART
    sb a0, 0(t1)
    li a0, 0
    j 90f

/* probe_extension(extension): FWFT and CPPC are present. */
10: li t1, 3
    bne a6, t1, 1b
    li t1, CPPC
    beq a0, t1, 11f
    li t1, FWFT
    beq a0, t1, 11f
    li a1, 0
    li a0, 0
    j 90f
11: li a1, 1
    li a0, 0
    j 90f

/* FWFT, enough for the kernel entry's locked landing pads and shadow
 * stacks. This is the same firmware contract the architecture package's
 * harness uses; the CPPC machine below is what this probe adds. */
20: li t2, 4                      /* menvcfg.LPE */
    li t1, 1
    beq a0, t1, 21f
    li t2, 8                      /* menvcfg.SSE */
    li t1, 2
    bne a0, t1, 1b
21: li t1, 1
    beq a6, t1, 25f
    bnez a6, 1b
    /* set(feature, value, flags) */
    li t1, 1
    bgtu a1, t1, 29f
    bgtu a2, t1, 29f
    la t0, firmware_locked
    ld t1, 0(t0)
    and t1, t1, t2
    bnez t1, 28f
    csrc menvcfg, t2
    beqz a1, 22f
    csrs menvcfg, t2
22: beqz a2, 23f
    ld t1, 0(t0)
    or t1, t1, t2
    sd t1, 0(t0)
23: li a0, 0
    j 90f
25: csrr t0, menvcfg
    and t0, t0, t2
    snez a1, t0
    li a0, 0
    j 90f
28: li a0, -13                    /* denied: locked */
    j 90f
29: li a0, -3                     /* invalid parameter */
    j 90f

/* CPPC probe(register) and write(register, value). Probe answers for
 * valid but unimplemented registers succeed with width zero, as the
 * extension requires; writes to them are not-supported errors. */
50: la t0, cppc_state
    beqz a6, 51f
    li t1, 3
    beq a6, t1, 55f
    j 1b

51: ld t1, 0(t0)                  /* probe count */
    addi t1, t1, 1
    sd t1, 0(t0)
    sd a0, 16(t0)                 /* last probed register */
    li t1, 5
    beq a0, t1, 52f
    li t1, 7
    beq a0, t1, 53f
    li t1, 11
    beq a0, t1, 54f
    li t1, 0x15
    bltu a0, t1, cppc_absent_probe
    li t1, 0x80000000
    beq a0, t1, cppc_absent_probe
    li a0, -3                     /* invalid parameter: a reserved register */
    li a1, 0
    j 90f
52: li a1, 32
    li a0, 0
    j 90f
53: li a1, 32
    li a0, 0
    j 90f
54: li a1, 32
    li a0, 0
    j 90f
cppc_absent_probe:
    li a0, 0                      /* implemented bit clear: width zero */
    li a1, 0
    j 90f

55: ld t1, 8(t0)                  /* write-attempt count */
    addi t1, t1, 1
    sd t1, 8(t0)
    sd a0, 24(t0)                 /* last register */
    sd a1, 32(t0)                 /* last value */
    ld t1, 40(t0)                 /* rolling twelve-bit write journal */
    slli t1, t1, 12
    andi t2, a0, 15
    slli t2, t2, 8
    or t1, t1, t2
    andi t2, a1, 0xff
    or t1, t1, t2
    sd t1, 40(t0)

    li t1, 5
    beq a0, t1, 56f
    li t1, 7
    beq a0, t1, 57f
    li t1, 11
    beq a0, t1, 59f
    li t1, 0x15
    bltu a0, t1, cppc_unsupported_write
    li t1, 0x80000000
    beq a0, t1, cppc_unsupported_write
    li a0, -3                     /* invalid parameter: a reserved register */
    li a1, 0
    j 90f
56: li t1, -1                     /* 32 one bits, zero-extended */
    srli t1, t1, 32
    bgtu a1, t1, 29b
    sd a1, 48(t0)
    li a0, 0
    li a1, 0
    j 90f
57: li t1, -1
    srli t1, t1, 32
    bgtu a1, t1, 29b
    sd a1, 56(t0)
    li a0, 0
    li a1, 0
    j 90f
59: li a0, -13                    /* denied: the reference counter is read-only */
    li a1, 0
    j 90f
cppc_unsupported_write:
    li a0, -2                     /* not supported: valid but unimplemented */
    li a1, 0
    j 90f

/* What firmware did. With a6 = 0, a0 is the probe count and a1 the write
 * count. With a6 = 1, a1 is the rolling write journal. The harness's
 * probe_firmware_facts(0, 1 and 2) reads exactly those words. */
70: la t0, cppc_state
    beqz a6, 71f
    li t1, 1
    beq a6, t1, 72f
    j 1b
71: ld a0, 0(t0)
    ld a1, 8(t0)
    j 90f
72: ld a1, 40(t0)
    li a0, 0
    j 90f

90: csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
    ld t0, 0(sp)
    ld t1, 8(sp)
    ld t2, 16(sp)
    addi sp, sp, 32
    csrrw sp, mscratch, sp
    mret

firmware_power_off:
    li t0, TEST_DEVICE
    li t1, 0x5555
    sw t1, 0(t0)
0:  j 0b

/* Anything else reaching machine mode is a failure of the run. */
firmware_fail:
    li t1, UART
    li t0, 'M'
    sb t0, 0(t1)
    li t0, '!'
    sb t0, 0(t1)
    li t0, '\n'
    sb t0, 0(t1)
    li t0, TEST_DEVICE
    li t1, 0x13333
    sw t1, 0(t0)
0:  j 0b

.section .bss
.balign 16
firmware_locked: .zero 8
.balign 16
cppc_state: .zero 64
    .zero 4096
.balign 16
firmware_stack_top:

#if defined(__ELF__)
.section .note.GNU-stack,"",%progbits
#endif
