/*
 * Bare-metal entry for the live recovery probe on QEMU's `virt` machine
 * (rv64): one hart, entered in machine mode as the machine's firmware.
 * Everything recovery decides is in Probe.swift and the packages it links;
 * this file is the entry, the register accessors, the C memory routines a
 * kernel supplies, and the machine's test device, through which the probe
 * resets the machine or leaves the emulator with a status.
 */
.section .text.boot,"ax"
.balign 4
.globl _start
_start:
    csrw mie, zero
    la sp, probe_stack_top
    la t0, probe_trap
    csrw mtvec, t0
    la t0, probe_bss_start
    la t1, probe_bss_end
1:  bgeu t0, t1, 2f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
2:  li s0, 0
    li ra, 0
    call recovery_probe_main
    j probe_exit

.text
/* Any trap is a failure of the probe. */
.balign 4
probe_trap:
    li a0, 3
    j probe_exit

/* void probe_exit(uint32_t status): leave the emulator with this status. */
.globl probe_exit
probe_exit:
    li t0, 0x100000
    andi a0, a0, 0xff
    beqz a0, 1f
    slli a0, a0, 16
    li t1, 0x3333
    or a0, a0, t1
    sw a0, 0(t0)
    j 2f
1:  li t1, 0x5555
    sw t1, 0(t0)
2:  wfi
    j 2b

/* void probe_reset(void): reset the machine. */
.globl probe_reset
probe_reset:
    li t0, 0x100000
    li t1, 0x7777
    sw t1, 0(t0)
1:  wfi
    j 1b

/* uint8_t probe_read8(uintptr_t address); void probe_write8(uintptr_t address, uint8_t value) */
.globl probe_read8
probe_read8:
    lbu a0, 0(a0)
    ret
.globl probe_write8
probe_write8:
    sb a1, 0(a0)
    ret

.globl memset
memset:
    mv t0, a0
1:  beqz a2, 2f
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret

.globl memcpy
memcpy:
    mv t0, a0
1:  beqz a2, 2f
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret

.globl memmove
memmove:
    bleu a0, a1, memcpy
    add t0, a0, a2
    add a1, a1, a2
1:  beqz a2, 2f
    addi a1, a1, -1
    addi t0, t0, -1
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a2, a2, -1
    j 1b
2:  ret

.globl memcmp
memcmp:
1:  beqz a2, 2f
    lbu t0, 0(a0)
    lbu t1, 0(a1)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    beq t0, t1, 1b
    sub a0, t0, t1
    ret
2:  li a0, 0
    ret

.bss
.balign 16
    .skip 0x40000
probe_stack_top:
