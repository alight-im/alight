/* Machine-mode firmware for the rv64 terminal-power-port probe: a stand-in
 * for the SBI implementation of a platform with the system-reset extension.
 * It delegates traps, grants the supervisor what the boot harness enables,
 * enters the kernel image in S-mode and answers:
 *
 *   legacy console putchar   the harness's reporting path
 *   base probe_extension     FWFT and SRST are present
 *   FWFT set / get           LANDING_PAD and SHADOW_STACK, LOCK honoured
 *   SRST system_reset        refusal, malformed return or validated acceptance
 *   0x0A000000               the harness reads facts and chooses the mode
 *
 * Terminal requests are counted with their exact type and reason. In the
 * accepting mode the stand-in validates those operands and prints the
 * transition it accepted through the console before ending the virtual
 * machine through the test device. That report is the terminal machine
 * boundary: an accepted system reset never returns to the supervisor.
 */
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
    li t1, SRST
    beq a7, t1, 50f
    li t1, FACTS
    beq a7, t1, 70f
1:  li a0, -2                     /* not supported */
    li a1, 0
    j 90f

5:  li t1, UART
    sb a0, 0(t1)
    li a0, 0
    li a1, 0
    j 90f

/* probe_extension(extension): FWFT and SRST are present. */
10: li t1, 3
    bne a6, t1, 1b
    li t1, SRST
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
 * harness uses. */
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
    li a1, 0
    j 90f
25: csrr t0, menvcfg
    and t0, t0, t2
    snez a1, t0
    li a0, 0
    j 90f
28: li a0, -13                    /* denied: locked */
    li a1, 0
    j 90f
29: li a0, -3                     /* invalid parameter */
    li a1, 0
    j 90f

/* sbi_system_reset(type, reason). Mode zero refuses with not-supported,
 * mode one returns the malformed success word and mode two accepts after
 * exact operand validation. The call count and operands are facts either way. */
50: li t1, 0
    bne a6, t1, 1b
    la t0, srst_state
    ld t1, 8(t0)                  /* terminal-call count */
    addi t1, t1, 1
    sd t1, 8(t0)
    sd a0, 24(t0)                 /* last reset type */
    sd a1, 32(t0)                 /* last reset reason */
    li t1, 2
    bgtu a0, t1, 59f
    li t1, 1
    bgtu a1, t1, 59f

    ld t1, 0(t0)                  /* mode */
    li t2, 2
    beq t1, t2, 60f
    li t2, 1
    beq t1, t2, 58f
    li a0, -2                     /* not supported */
    li a1, 0
    j 90f
58: li a0, 0                      /* malformed: success must never return */
    li a1, 0
    j 90f
59: ld t1, 16(t0)                 /* bad terminal operands */
    addi t1, t1, 1
    sd t1, 16(t0)
    li a0, -3                     /* invalid parameter */
    li a1, 0
    j 90f

60: beqz a0, firmware_accept_shutdown
    li t1, 1
    beq a0, t1, firmware_accept_reset
    j firmware_wrong_type         /* warm reboot is not the generic restart */

/* What firmware did and mode control. Read facts use a6 = 0 and the index
 * in a0; a1 answers. Mode selection uses a6 = 1 and the mode in a0. */
70: la t0, srst_state
    beqz a6, facts_read
    li t1, 1
    beq a6, t1, facts_set_mode
    j 1b

facts_read:
    li t1, 0
    beq a0, t1, facts_calls
    li t1, 1
    beq a0, t1, facts_bad_operands
    li t1, 2
    beq a0, t1, facts_last_type
    li t1, 3
    beq a0, t1, facts_last_reason
    j 29b
facts_calls:
    ld a1, 8(t0)
    li a0, 0
    j 90f
facts_bad_operands:
    ld a1, 16(t0)
    li a0, 0
    j 90f
facts_last_type:
    ld a1, 24(t0)
    li a0, 0
    j 90f
facts_last_reason:
    ld a1, 32(t0)
    li a0, 0
    j 90f

facts_set_mode:
    li t1, 2
    bgtu a0, t1, 29b
    sd a0, 0(t0)
    li a0, 0
    li a1, 0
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

/* Acceptance is terminal. The message is exact evidence of which validated
 * architectural transition firmware accepted; the test device then ends the
 * virtual machine as success. These paths deliberately do not restore the
 * trap frame because they never return. */
firmware_accept_shutdown:
    la t2, shutdown_message
    j firmware_terminal_success
firmware_accept_reset:
    la t2, reset_message
    j firmware_terminal_success
firmware_terminal_success:
    li t1, UART
1:  lbu t0, 0(t2)
    beqz t0, 2f
    sb t0, 0(t1)
    addi t2, t2, 1
    j 1b
2:  li t0, TEST_DEVICE
    li t1, 0x5555
    sw t1, 0(t0)
0:  j 0b

firmware_wrong_type:
    la t2, wrong_type_message
    li t1, UART
1:  lbu t0, 0(t2)
    beqz t0, 2f
    sb t0, 0(t1)
    addi t2, t2, 1
    j 1b
2:  li t0, TEST_DEVICE
    li t1, 0x13333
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

.section .rodata,"a",@progbits
shutdown_message: .asciz "RV64-POWER-OFF-ACCEPTED\n"
reset_message: .asciz "RV64-POWER-RESET-ACCEPTED\n"
wrong_type_message: .asciz "RV64-POWER-WRONG-TYPE\n"

.section .data
.balign 16
firmware_locked: .quad 0
/* mode, calls, bad operands, last type, last reason */
srst_state: .quad 0, 0, 0, 0, 0

.section .bss
.balign 16
    .zero 4096
.balign 16
firmware_stack_top:

#if defined(__ELF__)
.section .note.GNU-stack,"",%progbits
#endif
