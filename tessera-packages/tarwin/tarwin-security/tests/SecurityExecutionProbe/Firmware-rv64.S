/*
 * M-mode firmware for the security execution probe on rv64, used when the
 * machine models landing pads (Zicfilp) and shadow stacks (Zicfiss).
 *
 * Whether S-mode has those controls is decided by M-mode's menvcfg, and a
 * supervisor asks for them through the SBI firmware-features extension.
 * The firmware QEMU carries may predate that extension, so the harness
 * brings this one: it delegates every exception to S-mode, enters the probe
 * in S-mode, and answers the four SBI calls the probe makes (console
 * character, system reset, and setting the landing-pad and shadow-stack
 * features).  It is the harness's, not the kernel's and not tarboot's.
 */

.set MENVCFG, 0x30a
.set MENVCFG_LPE, 4
.set MENVCFG_SSE, 8
.set UART, 0x10000000
.set TEST_DEVICE, 0x100000
.set SBI_NOT_SUPPORTED, -2

.section .text.firmware,"ax",@progbits
.balign 4
.globl _firmware
_firmware:
    la t0, firmware_trap
    csrw mtvec, t0
    li t0, -1                   /* S-mode may use all of memory */
    csrw pmpaddr0, t0
    li t0, 0x1f
    csrw pmpcfg0, t0
    /* Every exception S-mode code can raise goes to S-mode, the software
     * check (18) among them; its environment call (9) comes here. */
    li t0, 0x4b1ff
    csrw medeleg, t0
    csrw mideleg, zero
    li t0, -1
    csrw mcounteren, t0
    li t0, 0x1800               /* return to S-mode, interrupts off */
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    li t0, 0x88
    csrc mstatus, t0
    la t0, probe_entry
    csrw mepc, t0
    mret

/* a0 and a1 carry an SBI call's results, so they are free here; t0 is kept
 * in mscratch. */
.balign 4
firmware_trap:
    csrrw t0, mscratch, t0
    csrr t0, mcause
    addi t0, t0, -9
    bnez t0, fatal
    li t0, 1
    beq a7, t0, console
    li t0, 0x53525354
    beq a7, t0, reset
    li t0, 0x46574654
    bne a7, t0, unsupported
    bnez a6, unsupported
    li t0, 1
    beq a0, t0, 1f
    li t0, 2
    bne a0, t0, unsupported
    li t0, MENVCFG_SSE
    j 2f
1:  li t0, MENVCFG_LPE
2:  beqz a1, 3f
    csrs MENVCFG, t0
    csrr a0, MENVCFG            /* a CPU without the control keeps zero */
    and a0, a0, t0
    beqz a0, unsupported
    li a0, 0
    j done
3:  csrc MENVCFG, t0
    li a0, 0
    j done
console:
    li t0, UART
    sb a0, 0(t0)
    li a0, 0
    j done
unsupported:
    li a0, SBI_NOT_SUPPORTED
done:
    csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
    csrrw t0, mscratch, t0
    mret
reset:
    li t0, TEST_DEVICE
    li a0, 0x5555
    sw a0, 0(t0)
0:  wfi
    j 0b
/* Anything else in M-mode is a harness failure: stop the machine failed. */
fatal:
    li t0, TEST_DEVICE
    li a0, 0x13333
    sw a0, 0(t0)
0:  wfi
    j 0b
