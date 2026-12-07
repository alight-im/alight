/* Machine-mode firmware for the firmware-idle probe: a stand-in for the SBI
 * implementation of a platform whose non-retentive idle state really loses
 * the hart. It delegates traps, grants the supervisor timer comparator,
 * enters the kernel image in S-mode and answers:
 *
 *   legacy console putchar   the harness's reporting path
 *   base probe_extension     HSM and FWFT are present
 *   FWFT set / get           LANDING_PAD and SHADOW_STACK, LOCK honoured
 *   HSM hart_suspend         see below
 *   system reset             ends the run through the test device
 *   0x0A000000               the harness asks what firmware did
 *
 * hart_suspend accepts the default retentive type, the default
 * non-retentive type and platform retentive type 0x10000000. A reserved
 * type is an invalid parameter, any other platform type is not supported
 * and a resume address outside RAM is an invalid address.
 *
 * A retentive suspend waits in machine mode for an enabled interrupt to
 * become pending and returns 0. A non-retentive suspend returns 0 at once
 * when a wake event is already pending, as a platform does when the event
 * beats the power controller. Otherwise it waits for the event and then
 * does what losing power does to everything the supervisor relies on:
 * every integer register but a0 and a1 holds junk, the supervisor CSRs
 * (trap vector, scratch, interrupt enables, environment configuration,
 * counter enables, timer comparator, shadow-stack pointer, the sstatus
 * fields), the hypervisor CSRs and the supervisor interrupt file are
 * rewritten, landing pads and shadow stacks are taken away again with their
 * lock, and the hart continues at the resume address in S-mode with
 * satp = 0, interrupts off, a0 the hart ID and a1 the opaque word.
 */
.equ HSM, 0x48534d
.equ FWFT, 0x46574654
.equ SRST, 0x53525354
.equ FACTS, 0x0a000000
.equ TEST_DEVICE, 0x100000
.equ UART, 0x10000000
.equ KERNEL, 0x80200000
.equ JUNK, 0x6a756e6b6a756e6b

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
    li t0, -1
    csrw 0x30c, t0                /* mstateen0...3: implemented controls open */
    csrw 0x30d, t0
    csrw 0x30e, t0
    csrw 0x30f, t0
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
    li t1, HSM
    beq a7, t1, 30f
    li t1, FACTS
    beq a7, t1, 40f
    li t1, SRST
    beq a7, t1, firmware_power_off
1:  li a0, -2                     /* not supported */
    j 90f

5:  li t1, UART
    sb a0, 0(t1)
    li a0, 0
    j 90f

10: li t1, 3
    bne a6, t1, 1b
    li t1, FWFT
    xor t0, a0, t1
    li t1, HSM
    xor t1, a0, t1
    and t0, t0, t1
    seqz a1, t0
    li a0, 0
    j 90f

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

/* hart_suspend(suspend_type, resume_addr, opaque) */
30: li t1, 3
    bne a6, t1, 1b
    la t0, firmware_suspends
    ld t1, 0(t0)
    addi t1, t1, 1
    sd t1, 0(t0)
    sd a0, 16(t0)
    srli t1, a0, 32
    bnez t1, 29b
    slli t1, a0, 33
    srli t1, t1, 33
    beqz t1, 31f
    li t2, 0x10000000
    bltu t1, t2, 29b              /* reserved */
    bne a0, t2, 1b                /* the one platform state there is */
31: srli t1, a0, 31
    bnez t1, 33f
    /* Retentive. */
32: csrr t0, mip
    csrr t1, mie
    and t0, t0, t1
    bnez t0, 39f
    wfi
    j 32b
    /* Non-retentive. */
33: li t1, KERNEL
    bltu a1, t1, 38f
    csrr t0, mip
    csrr t1, mie
    and t0, t0, t1
    bnez t0, 39f                  /* the wake event came first */
34: wfi
    csrr t0, mip
    csrr t1, mie
    and t0, t0, t1
    beqz t0, 34b
    la t0, firmware_suspends
    ld t1, 8(t0)
    addi t1, t1, 1
    sd t1, 8(t0)
    /* Power is back. Nothing of the supervisor's survives. */
    csrw mepc, a1
    mv a1, a2
    la sp, firmware_stack_top
    csrw mscratch, sp
    li t0, 0x1800 | 0x80 | 0x2 | 0x6600 | 0x40000
    csrc mstatus, t0              /* MPP, MPIE, SIE, FS, VS, SUM */
    li t0, 0x800
    csrs mstatus, t0              /* previous mode S */
    li t0, JUNK
    csrw satp, zero
    csrw stvec, zero
    csrw sscratch, t0
    csrw mie, zero
    csrw senvcfg, zero
    csrw scounteren, zero
    li t1, -1
    csrw 0x14d, t1                /* stimecmp */
    csrw 0x011, t0                /* ssp */
    li t1, 0xc
    csrc menvcfg, t1              /* landing pads and shadow stacks */
    la t1, firmware_locked
    sd zero, 0(t1)
    csrw 0x600, zero              /* hstatus */
    csrw 0x602, zero              /* hedeleg */
    csrw 0x603, zero              /* hideleg */
    csrw 0x604, zero              /* hie */
    csrw 0x606, zero              /* hcounteren */
    csrw 0x607, zero              /* hgeie */
    csrw 0x60a, zero              /* henvcfg */
    csrw 0x10c, t0                /* sstateen0...3 hold power-loss junk */
    csrw 0x10d, t0
    csrw 0x10e, t0
    csrw 0x10f, t0
    csrw 0x60c, zero              /* hstateen0...3 are gone too */
    csrw 0x60d, zero
    csrw 0x60e, zero
    csrw 0x60f, zero
    /* The supervisor interrupt file. */
    li t1, 0x70
    csrw 0x150, t1
    csrw 0x151, zero
    li t1, 0x72
    csrw 0x150, t1
    csrw 0x151, zero
.irp select, 0xc0, 0xc2, 0xc4, 0xc6
    li t1, \select
    csrw 0x150, t1
    csrw 0x151, zero
.endr
    csrw 0x150, t0
.irp register, 1, 2, 3, 4, 6, 7, 8, 9, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    mv x\register, t0
.endr
    li a0, 0                      /* the hart ID */
    mret

38: li a0, -5                     /* invalid address */
    j 90f
39: li a0, 0
    j 90f

/* What firmware did: a0 the hart_suspend calls it received, a1 how many of
   them lost the hart; with a6 = 1, a1 is the last suspend type. */
40: la t0, firmware_suspends
    ld a0, 0(t0)
    ld a1, 8(t0)
    beqz a6, 90f
    ld a1, 16(t0)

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
firmware_suspends: .zero 24
    .zero 4096
.balign 16
firmware_stack_top:
