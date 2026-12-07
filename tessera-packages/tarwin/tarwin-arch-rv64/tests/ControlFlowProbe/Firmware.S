/* Machine-mode firmware for the control-flow probe: what the platform
 * contract asks of firmware and nothing else. It delegates exceptions,
 * opens memory to supervisor mode, enters the kernel image in S-mode with
 * landing pads and shadow stacks OFF, and answers three SBI extensions:
 *
 *   base probe_extension          FWFT is present
 *   FWFT set / get                LANDING_PAD is menvcfg.LPE, SHADOW_STACK is
 *                                 menvcfg.SSE, with the LOCK flag honoured
 *   system reset                  ends the run through the test device
 *
 * So the hart has supervisor control-flow integrity only if the code under
 * test asks for it.
 */
.equ FWFT, 0x46574654
.equ SRST, 0x53525354
.equ TEST_DEVICE, 0x100000
.equ UART, 0x10000000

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
    /* menvcfg.STCE (bit 63 on rv64) admits stimecmp to supervisor mode where
     * the hart implements mandatory Sstc; WARL leaves it clear otherwise. */
    li t0, 1
    slli t0, t0, 63
    csrw menvcfg, t0
    li t0, 7                      /* the probe reads instret */
    csrw mcounteren, t0
    /* Firmware owns the machine enables and grants the supervisor every
       implemented state-enable control; the kernel entry then chooses the
       user boundary itself. */
    li t0, -1
    csrw 0x30c, t0                /* mstateen0 */
    csrw 0x30d, t0                /* mstateen1 */
    csrw 0x30e, t0                /* mstateen2 */
    csrw 0x30f, t0                /* mstateen3 */
    /* Adversarial-but-legal handoff state: user pointer masking is on with
       the widest architectural tag where Ssnpm exists. The kernel entry is
       responsible for proving it off before any user execution; a hart
       without Ssnpm simply leaves these WARL bits zero. Publish the accepted
       bits as firmware evidence: a probe that requires the adversarial state
       can tell it apart from a hart whose WARL field was already zero. */
    li t0, 0x300000000
    csrs senvcfg, t0
    csrr t1, senvcfg
    and t1, t1, t0
    la t2, firmware_pmm_state
    sd t1, 0(t2)
    /* F and V usable, previous mode S, interrupts off. */
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x6e00
    csrs mstatus, t0
    la t0, supervisor_start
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
    li t1, 0x10
    beq a7, t1, 10f
    li t1, FWFT
    beq a7, t1, 20f
    li t1, SRST
    beq a7, t1, firmware_power_off
1:  li a0, -2                     /* not supported */
    j 90f

10: li t1, 3
    bne a6, t1, 1b
    li t1, FWFT
    xor t0, a0, t1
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

.section .data,"aw",@progbits
.balign 8
.globl firmware_pmm_state
firmware_pmm_state: .quad 0

.section .bss
.balign 16
firmware_locked: .zero 8
    .zero 4096
firmware_stack_top:
