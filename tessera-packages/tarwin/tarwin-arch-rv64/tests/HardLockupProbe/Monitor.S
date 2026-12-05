/*
 * Machine-mode firmware for Tarwin's rv64 hard-lockup counter probe.
 *
 * The hard-lockup source is a hardware performance counter configured,
 * started and stopped through the SBI PMU extension; its overflow is the
 * local counter-overflow interrupt. This firmware answers the SBI calls
 * the probe uses — the BASE extension probe, console output, system reset
 * and the PMU extension itself — over the hart's real machine counter
 * registers (Monitor.swift): configuring writes the event selector and
 * mode-inhibit bits into mhpmeventX, starting writes mhpmcounterX and
 * lifts the counter's mcountinhibit bit, stopping raises it. The overflow
 * itself is pure hardware: the counter overflows, its scountovf bit sets,
 * mip.LCOFIP asserts and, because the firmware delegates that interrupt,
 * the supervisor takes it without machine-mode involvement. Everything
 * else is delegated to the supervisor, which runs natively.
 *
 * The machine is the emulator's `spike` one: its console and power-off
 * are the host interface (`tohost`).
 *
 * The indexed counter registers cannot be named by a computed operand, so
 * each access is a jump into a table of exactly one csr instruction and
 * one return, eight bytes apart (compression is off in the tables, so the
 * entries do not shrink). Logical counter n is hpmcounter n+3 throughout,
 * matching the logical order of the reference firmware.
 */
.option norelax

.equ FRAME_BYTES, 256
.equ SUPERVISOR_ENTRY, 0x80200000

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrr t0, mhartid
    bnez t0, monitor_idle
    lla sp, monitor_stack_top
    csrw mscratch, sp
    la t1, monitor_trap
    csrw mtvec, t1
    /* Every address is open to the supervisor. */
    li t1, -1
    csrw pmpaddr0, t1
    li t1, 0x1f
    csrw pmpcfg0, t1
    /* Delegate every exception except the supervisor's environment call,
       and the supervisor interrupts including the local counter-overflow
       interrupt (bit 13): the overflow must reach the supervisor without
       machine-mode involvement, as it does under reference firmware. */
    li t1, 0xffff & ~(1 << 9)
    csrw medeleg, t1
    li t1, 0x222 | (1 << 13)
    csrw mideleg, t1
    /* hpmcounter and scountovf access in supervisor mode. */
    li t1, -1
    csrw mcounteren, t1
    /* Every counter stopped until configured and started. */
    li t1, -1
    csrw mcountinhibit, t1
    /* mstatus.MPP = supervisor. */
    li t1, 3 << 11
    csrc mstatus, t1
    li t1, 1 << 11
    csrs mstatus, t1
    li t1, SUPERVISOR_ENTRY
    csrw mepc, t1
    li a0, 0
    li a1, 0
    mret

monitor_idle:
    wfi
    j monitor_idle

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
    lla a4, monitor_pmu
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

/* Print "MONITOR cc pppppppppppppppp": mcause, mepc and mtval. */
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

/* void monitor_put(character): host interface, device 1, command 1. */
.globl monitor_put
monitor_put:
    la t1, tohost
    andi a0, a0, 0xff
    sw a0, 0(t1)
    li t2, 0x01010000
    sw t2, 4(t1)
    sd zero, 8(t1)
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

/* void monitor_write_event(index, value): write mhpmevent(index + 3);
   uint64_t monitor_read_event(index); void monitor_write_counter(index,
   value): write mhpmcounter(index + 3); uint64_t monitor_read_counter(index).
   Each table entry is one 4-byte csr instruction and one uncompressed
   4-byte return, so the jump target is eight bytes a counter. */
.option push
.option norvc
.balign 4
.globl monitor_write_event
monitor_write_event:
    slli a0, a0, 3
    la t0, 1f
    add t0, t0, a0
    jr t0
.balign 4
1:
.irp n,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    csrw mhpmevent\n, a1
    ret
.endr
.balign 4
.globl monitor_read_event
monitor_read_event:
    slli a0, a0, 3
    la t0, 1f
    add t0, t0, a0
    jr t0
.balign 4
1:
.irp n,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    csrr a0, mhpmevent\n
    ret
.endr
.balign 4
.globl monitor_write_counter
monitor_write_counter:
    slli a0, a0, 3
    la t0, 1f
    add t0, t0, a0
    jr t0
.balign 4
1:
.irp n,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    csrw mhpmcounter\n, a1
    ret
.endr
.balign 4
.globl monitor_read_counter
monitor_read_counter:
    slli a0, a0, 3
    la t0, 1f
    add t0, t0, a0
    jr t0
.balign 4
1:
.irp n,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    csrr a0, mhpmcounter\n
    ret
.endr
.option pop

/* uint64_t monitor_read_inhibit(void), monitor_write_inhibit(value):
   mcountinhibit; uint64_t monitor_read_mip(void). */
.globl monitor_read_inhibit
monitor_read_inhibit:
    csrr a0, mcountinhibit
    ret
.globl monitor_write_inhibit
monitor_write_inhibit:
    csrw mcountinhibit, a0
    ret
.globl monitor_read_mip
monitor_read_mip:
    csrr a0, mip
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

.section .bss,"aw",@nobits
.balign 64
/* Per logical counter (Monitor.swift): the configured mhpmevent word, zero
   when the counter is unconfigured. 29 hpmcounters, 8 bytes each. */
.globl monitor_pmu
monitor_pmu:
    .zero 29 * 8
.balign 16
monitor_stack:
    .zero 16384
monitor_stack_top:
