/*
 * Machine-mode firmware for the rv64 wired-interrupt probe: what the
 * platform contract asks of firmware and nothing else. QEMU's virt machine
 * with aia=aplic-imsic has a real machine-level IMSIC, a supervisor
 * interrupt file per hart and a two-domain APLIC; no emulation of interrupt
 * hardware is needed here. This firmware:
 *
 *   - delegates every exception except the supervisor's environment call,
 *     and the three supervisor interrupts, to S-mode;
 *   - opens all memory to the supervisor, enables the counters and every
 *     implemented state-enable so the supervisor interrupt-file CSRs are
 *     architectural rather than trapped;
 *   - performs exactly the APLIC machine-domain work the AIA specification
 *     reserves to machine firmware: domain enable, delegation of the
 *     probe's three sources to the supervisor child domain and the
 *     supervisor MSI-address configuration naming the machine's supervisor
 *     interrupt-file region;
 *   - enters the kernel image in S-mode at its physical entry;
 *   - answers console output and system-reset environment calls and ends
 *     the machine through the virt test device.
 *
 * The kernel runs with supervisor control-flow integrity off: firmware
 * leaves menvcfg clear, as the control-flow probe's does.
 */
.equ FWFT, 0x46574654
.equ SRST, 0x53525354
.equ TEST_DEVICE, 0x100000
.equ UART, 0x10000000
.equ APLIC_M, 0xc000000
.equ SUPERVISOR_ENTRY, 0x80200000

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
    csrw menvcfg, zero
    li t0, -1
    csrw mcounteren, t0
    /* The implemented state-enables are all on: the supervisor file's
       indirect window and stopei are architectural in S-mode. */
    csrw 0x30c, t0                /* mstateen0 */
    csrw 0x30d, t0                /* mstateen1 */
    csrw 0x30e, t0                /* mstateen2 */
    csrw 0x30f, t0                /* mstateen3 */

    /* The machine domain of the interrupt controller: delivery on, the
       probe's sources delegated to the one supervisor child domain, and
       the supervisor MSI-address configuration naming the supervisor
       interrupt-file region at 0x28000000 (PPN 0x28000). One hart and no
       groups means every index width is zero. */
    li t2, APLIC_M
    li t0, 0x100                  /* domaincfg: interrupt enable */
    sw t0, 0(t2)
    li t0, 1 << 10                /* delegated, child domain index 0 */
    sw t0, 4(t2)                  /* sourcecfg[1] */
    sw t0, 8(t2)                  /* sourcecfg[2] */
    li t1, 0x4 + (11 - 1) * 4
    add t1, t1, t2
    sw t0, 0(t1)                  /* sourcecfg[11] */
    li t1, 0x1bc8
    add t1, t1, t2
    li t0, 0x28000
    sw t0, 0(t1)                  /* smsiaddrcfg: supervisor file base PPN */
    addi t1, t1, 4
    sw zero, 0(t1)                /* smsiaddrcfgh: no lock, zero widths */

    /* F and V usable, previous mode S, interrupts off. */
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x6e00
    csrs mstatus, t0
    li t0, SUPERVISOR_ENTRY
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
    csrr t0, mcause
    li t1, 9
    bne t0, t1, firmware_power_off
    li t1, 1
    beq a7, t1, 10f               /* legacy console putchar */
    li t1, SRST
    beq a7, t1, firmware_power_off
    li a0, -2                     /* not supported */
    j 90f

10: li t1, UART
    sb a0, 0(t1)
    li a0, 0

90: csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
    ld t0, 0(sp)
    ld t1, 8(sp)
    addi sp, sp, 32
    csrrw sp, mscratch, sp
    mret

firmware_power_off:
    li t0, TEST_DEVICE
    li t1, 0x5555
    sw t1, 0(t0)
0:  wfi
    j 0b

.section .bss,"aw",@nobits
.balign 16
    .zero 8192
firmware_stack_top:
