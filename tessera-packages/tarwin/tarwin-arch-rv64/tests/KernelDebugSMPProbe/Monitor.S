/*
 * Machine-mode firmware for Tarwin's rv64 kernel-debug SMP probe: two harts.
 * Shared with the IPI probe, whose comments name the interrupt-file
 * machinery; this probe uses only the HSM, console and reset answers.
 *
 * The kernel's IPIs are messages written to another hart's supervisor
 * interrupt file (IMSIC), claimed through stopei, and a secondary hart is
 * started and stopped through SBI HSM. The available emulator has no IMSIC
 * and its machine has nothing at the interrupt files' addresses, so the
 * indirect-register and stopei instructions raise an illegal-instruction
 * exception and a message write raises an access fault. This firmware keeps
 * both in machine mode and performs them against one interrupt file per
 * hart (Monitor.swift): a message sets a pending bit in the target's file
 * and interrupts the target through the machine software interrupt, where
 * the target raises or lowers its own supervisor external interrupt from
 * its file. An instruction or address it does not recognise ends the run.
 * Everything else is delegated to the supervisor, which runs natively.
 *
 * It also answers the SBI calls the probe uses: HSM start, stop and status,
 * the BASE extension probe, console output and system reset. The machine
 * is the emulator's `spike` one: its harts' supervisor external interrupt
 * is not wired to a PLIC, so the firmware can drive it from the interrupt
 * file, and its console and power-off are the host interface (`tohost`). Hart 1 waits
 * in machine mode, stopped, until hart 0 starts it.
 */
.option norelax

.equ FRAME_BYTES, 256
.equ MSTATUS_MPRV_MXR, (1 << 17) | (1 << 19)
.equ MIP_SEIP, 1 << 9
.equ MIE_MSIE, 1 << 3
.equ MSIP, 0x2000000
.equ SUPERVISOR_ENTRY, 0x80200000
.equ HART_BYTES, 256
.equ HART_STATE, 56
.equ HART_START, 64
.equ HART_OPAQUE, 72
.equ STATE_STOPPED, 1
.equ STATE_START_PENDING, 2

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrr t0, mhartid
    li t1, 2
    bgeu t0, t1, monitor_idle
    la sp, monitor_stacks
    addi t1, t0, 1
    slli t1, t1, 14
    add sp, sp, t1
    csrw mscratch, sp
    la t1, monitor_trap
    csrw mtvec, t1
    /* Every address is open to the supervisor. */
    li t1, -1
    csrw pmpaddr0, t1
    li t1, 0x1f
    csrw pmpcfg0, t1
    /* Delegate every exception except the illegal instruction, the store
       access fault and the supervisor's environment call, and all three
       supervisor interrupts. */
    li t1, 0xffff & ~((1 << 2) | (1 << 7) | (1 << 9) | (1 << 11))
    csrw medeleg, t1
    li t1, 0x222
    csrw mideleg, t1
    li t1, -1
    csrw mcounteren, t1
    li t1, MIE_MSIE
    csrw mie, t1
    bnez t0, monitor_park
    /* mstatus.MPP = supervisor; floating point on. */
    li t1, 3 << 11
    csrc mstatus, t1
    li t1, (1 << 11) | (1 << 13)
    csrs mstatus, t1
    li t1, SUPERVISOR_ENTRY
    csrw mepc, t1
    li a0, 0
    li a1, 0
    mret

monitor_idle:
    wfi
    j monitor_idle

/* void monitor_park(void): this hart is stopped until another starts it
   (HSM). Does not return; the hart re-enters the supervisor at the address
   it is started with, translation off and interrupts off. */
.globl monitor_park
monitor_park:
    csrr s1, mhartid
    la sp, monitor_stacks
    addi t1, s1, 1
    slli t1, t1, 14
    add sp, sp, t1
    csrw mscratch, sp
    la s0, monitor_harts
    slli t1, s1, 8
    add s0, s0, t1
    li t1, 0x222
    csrc mip, t1
    li t1, STATE_STOPPED
    sd t1, HART_STATE(s0)
    fence rw, rw
1:  wfi
    li t1, MSIP
    slli t2, s1, 2
    add t1, t1, t2
    sw zero, 0(t1)
    fence rw, rw
    ld t1, HART_STATE(s0)
    li t2, STATE_START_PENDING
    bne t1, t2, 1b
    sd zero, HART_STATE(s0)
    fence rw, rw
    csrw satp, zero
    csrw sie, zero
    /* mstatus: MPP = supervisor, SIE and SPIE clear, floating point on. */
    li t1, (3 << 11) | (1 << 1) | (1 << 5)
    csrc mstatus, t1
    li t1, (1 << 11) | (1 << 13)
    csrs mstatus, t1
    ld t1, HART_START(s0)
    csrw mepc, t1
    mv a0, s1
    ld a1, HART_OPAQUE(s0)
    mret

.balign 4
monitor_trap:
    csrrw sp, mscratch, sp
    addi sp, sp, -FRAME_BYTES
    sd zero, 0(sp)
.irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    sd x\n, 8*\n(sp)
.endr
    csrr t0, mscratch
    sd t0, 16(sp)
    /* A trap taken in machine mode is this firmware's own fault. */
    csrr t0, mstatus
    srli t0, t0, 11
    andi t0, t0, 3
    li t1, 3
    beq t0, t1, monitor_fail
    mv a0, sp
    csrr a1, mcause
    csrr a2, mepc
    csrr a3, mtval
    csrr a5, mhartid
    la a4, monitor_harts
    call monitor_handle
    bltz a0, monitor_fail
    csrr t0, mepc
    add t0, t0, a0
    csrw mepc, t0
.irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ld x\n, 8*\n(sp)
.endr
    addi sp, sp, FRAME_BYTES
    csrrw sp, mscratch, sp
    mret

/* Print "MONITOR cc pppppppppppppppp vvvvvvvvvvvvvvvv": mcause, mepc and
   mtval in hexadecimal. */
monitor_fail:
    la a0, monitor_message
    call monitor_write
    csrr a0, mcause
    li a1, 2
    call monitor_hex
    li a0, ' '
    call monitor_put
    csrr a0, mepc
    li a1, 16
    call monitor_hex
    li a0, ' '
    call monitor_put
    csrr a0, mtval
    li a1, 16
    call monitor_hex
    li a0, '\n'
    call monitor_put
.globl monitor_power_off
monitor_power_off:
    /* Host interface, device 0: exit with status 0. */
    la t0, tohost
    li t1, 1
    sw t1, 0(t0)
    sw zero, 4(t0)
0:  wfi
    j 0b

/* void monitor_put(character): host interface, device 1, command 1. The two
   halves of the request are written by one hart at a time. */
.globl monitor_put
monitor_put:
    la t0, monitor_console_lock
    li t1, 1
1:  amoswap.w.aqrl t2, t1, (t0)
    bnez t2, 1b
    la t1, tohost
    andi a0, a0, 0xff
    sw a0, 0(t1)
    li t2, 0x01010000
    sw t2, 4(t1)
    sd zero, 8(t1)
    amoswap.w.aqrl t2, zero, (t0)
    ret

monitor_write:
    mv t5, ra
    mv t3, a0
1:  lbu a0, 0(t3)
    beqz a0, 2f
    call monitor_put
    addi t3, t3, 1
    j 1b
2:  jr t5

/* a0 = value, a1 = digits. */
monitor_hex:
    mv t5, ra
    mv t3, a0
    slli t4, a1, 2
1:  addi t4, t4, -4
    srl a0, t3, t4
    andi a0, a0, 15
    li t2, 10
    blt a0, t2, 2f
    addi a0, a0, 'a' - 10 - '0'
2:  addi a0, a0, '0'
    call monitor_put
    bnez t4, 1b
    jr t5

/* uint64_t monitor_load16(address): memory as the trapped code sees it.
   mstatus.MPRV makes the load use the translation and privilege of
   mstatus.MPP, the mode that trapped, and MXR lets an execute-only page be
   read. */
.globl monitor_load16
monitor_load16:
    li t0, MSTATUS_MPRV_MXR
    csrs mstatus, t0
    lhu a0, 0(a0)
    csrc mstatus, t0
    ret

/* Another hart's message sets a pending bit while the owner claims one:
   uint64_t monitor_atomic_or(address, bits), monitor_atomic_and(address,
   bits), monitor_atomic_load(address); void monitor_atomic_store(address,
   value) */
.globl monitor_atomic_or
monitor_atomic_or:
    amoor.d.aqrl a0, a1, (a0)
    ret
.globl monitor_atomic_and
monitor_atomic_and:
    amoand.d.aqrl a0, a1, (a0)
    ret
.globl monitor_atomic_load
monitor_atomic_load:
    fence rw, rw
    ld a0, 0(a0)
    ret
.globl monitor_atomic_store
monitor_atomic_store:
    sd a1, 0(a0)
    fence rw, rw
    ret

/* void monitor_external(raise): this hart's supervisor external interrupt. */
.globl monitor_external
monitor_external:
    li t0, MIP_SEIP
    beqz a0, 1f
    csrs mip, t0
    ret
1:  csrc mip, t0
    ret

/* void monitor_software(hart, raise): a hart's machine software interrupt. */
.globl monitor_software
monitor_software:
    li t0, MSIP
    slli a0, a0, 2
    add t0, t0, a0
    sw a1, 0(t0)
    ret

.section .rodata,"a",@progbits
monitor_message: .asciz "MONITOR "

/* The emulator's host interface: console and power-off. */
.section .data,"aw",@progbits
.balign 16
.globl tohost
.type tohost,@object
tohost: .quad 0
.size tohost, 8
.globl fromhost
.type fromhost,@object
fromhost: .quad 0
.size fromhost, 8
monitor_console_lock: .quad 0

.section .bss,"aw",@nobits
.balign 64
/* Per hart (Monitor.swift): siselect, eidelivery, eithreshold, eip0, eie0,
   ssp, senvcfg, HSM state, start address, start argument. */
monitor_harts:
    .zero 2 * HART_BYTES
.balign 16
monitor_stacks:
    .zero 2 * 16384
