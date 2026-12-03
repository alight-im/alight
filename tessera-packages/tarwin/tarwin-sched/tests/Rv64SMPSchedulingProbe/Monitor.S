/*
 * Machine-mode firmware for the rv64 multiprocessor scheduling probe.
 *
 * It does for four harts what the architecture package's preemption-probe
 * firmware does for one: the instructions of Zicfiss, the vector extension
 * and Sstc that the kernel's trap path, context switch and timer execute and
 * the available emulator does not implement are performed in machine mode
 * against a register file of the hart's own (the architecture package's
 * Monitor.swift), and each hart's stimecmp is carried by its machine timer.
 *
 * It is also the supervisor binary interface the probe runs on
 * (Calls.swift): hart state management, with which the kernel's own client
 * starts the other harts; the interprocessor interrupt, delivered as the
 * supervisor software interrupt; a call that gives the emulator's turn to
 * the next hart; console output and system reset.
 */
.option norelax

.equ FRAME_BYTES, 256
.equ HARTS, 4
.equ MSTATUS_MPRV_MXR, (1 << 17) | (1 << 19)
.equ MIP_SSIP, 1 << 1
.equ MIP_STIP, 1 << 5
.equ MIE_MSIE, 1 << 3
.equ MIE_MTIE, 1 << 7
.equ UART, 0x10000000
.equ TEST_DEVICE, 0x100000
.equ MSIP, 0x2000000
.equ MTIMECMP, 0x2004000
.equ MTIME, 0x200bff8
.equ SUPERVISOR_ENTRY, 0x80200000

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw mie, zero
    csrr s0, mhartid
    li t0, HARTS
    bgeu s0, t0, monitor_unused_hart
    /* The hart's own 16 KiB stack. */
    la sp, monitor_stacks
    addi t0, s0, 1
    slli t0, t0, 14
    add sp, sp, t0
    csrw mscratch, sp
    la t0, monitor_trap
    csrw mtvec, t0
    /* Every address is open to the supervisor and to user code. */
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1f
    csrw pmpcfg0, t0
    /* Delegate every exception except the illegal instruction and the
       supervisor's environment call, and all three supervisor interrupts. */
    li t0, 0xffff & ~((1 << 2) | (1 << 9) | (1 << 11))
    csrw medeleg, t0
    li t0, 0x222
    csrw mideleg, t0
    li t0, -1
    csrw mcounteren, t0
    /* The machine software interrupt carries hart starts and interprocessor
       interrupts. */
    li t0, MIE_MSIE
    csrw mie, t0
    /* mstatus.MPP = supervisor; floating point on. */
    li t0, 3 << 11
    csrc mstatus, t0
    li t0, (1 << 11) | (1 << 13)
    csrs mstatus, t0
    bnez s0, monitor_stopped
    li t0, SUPERVISOR_ENTRY
    csrw mepc, t0
    li a0, 0
    li a1, 0
    mret

/* A hart the supervisor has not started: wait for the start call, which
   writes where the hart begins and raises its machine software interrupt.
   Machine interrupts are off here, so the interrupt only ends the wait. */
monitor_stopped:
    la s1, monitor_hart_words
    slli t0, s0, 5
    add s1, s1, t0
    li s2, MSIP
    slli t0, s0, 2
    add s2, s2, t0
1:  wfi
    sw zero, 0(s2)
    ld t0, 0(s1)
    beqz t0, 1b
    csrw mepc, t0
    mv a0, s0
    ld a1, 8(s1)
    mret

monitor_unused_hart:
    wfi
    j monitor_unused_hart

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
    csrr t0, mcause
    bltz t0, 3f
    li t1, 2
    beq t0, t1, 1f
    li t1, 9
    beq t0, t1, 2f
    j monitor_fail

    /* An instruction the emulator lacks, against this hart's register file. */
1:  mv a0, sp
    csrr a1, mepc
    la a2, monitor_state
    csrr t0, mhartid
    slli t0, t0, 10
    add a2, a2, t0
    call monitor_emulate
    beqz a0, monitor_fail
    j 4f

    /* A supervisor call: zero is one this firmware does not have, two is
       system reset. */
2:  mv a0, sp
    call monitor_call
    beqz a0, monitor_fail
    li t1, 2
    beq a0, t1, monitor_power_off
    j 4f

3:  slli t0, t0, 1
    srli t0, t0, 1
    li t1, 3
    beq t0, t1, 6f
    li t1, 7
    bne t0, t1, monitor_fail
    li t0, MIE_MTIE
    csrc mie, t0
    li t0, MIP_STIP
    csrs mip, t0
    j 5f
6:  call monitor_deliver
    j 5f

4:  csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
5:
.irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ld x\n, 8*\n(sp)
.endr
    addi sp, sp, FRAME_BYTES
    csrrw sp, mscratch, sp
    mret

/* Print "MONITOR cc pppppppppppppppp": mcause and mepc in hexadecimal. */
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
    li a0, '\n'
    call monitor_put
monitor_power_off:
    li t0, TEST_DEVICE
    li t1, 0x5555
    sw t1, 0(t0)
0:  wfi
    j 0b

/* void monitor_put(character) */
.globl monitor_put
monitor_put:
    li t1, UART
    sb a0, 0(t1)
    ret

monitor_write:
    li t1, UART
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* a0 = value, a1 = digits. */
monitor_hex:
    li t1, UART
    slli a1, a1, 2
1:  addi a1, a1, -4
    srl t0, a0, a1
    andi t0, t0, 15
    li t2, 10
    blt t0, t2, 2f
    addi t0, t0, 'a' - 10 - '0'
2:  addi t0, t0, '0'
    sb t0, 0(t1)
    bnez a1, 1b
    ret

/* Memory as the trapped code sees it: mstatus.MPRV makes loads and stores
   use the translation and privilege of mstatus.MPP, the mode that trapped,
   and MXR lets an execute-only page be read.

   uint64_t monitor_load16(address), monitor_load64(address);
   void monitor_store64(address, value) */
.globl monitor_load16
monitor_load16:
    li t0, MSTATUS_MPRV_MXR
    csrs mstatus, t0
    lhu a0, 0(a0)
    csrc mstatus, t0
    ret
.globl monitor_load64
monitor_load64:
    li t0, MSTATUS_MPRV_MXR
    csrs mstatus, t0
    ld a0, 0(a0)
    csrc mstatus, t0
    ret
.globl monitor_store64
monitor_store64:
    li t0, MSTATUS_MPRV_MXR
    csrs mstatus, t0
    sd a1, 0(a0)
    csrc mstatus, t0
    ret

/* void monitor_set_timer(value): this hart's stimecmp. The supervisor timer
   interrupt is pending exactly while time >= stimecmp. */
.globl monitor_set_timer
monitor_set_timer:
    li t0, MTIMECMP
    csrr t1, mhartid
    slli t1, t1, 3
    add t0, t0, t1
    sd a0, 0(t0)
    li t0, MIP_STIP
    csrc mip, t0
    li t0, MIE_MTIE
    csrs mie, t0
    ret

/* uint64_t monitor_time(void) */
.globl monitor_time
monitor_time:
    li t0, MTIME
    ld a0, 0(t0)
    ret

/* uint64_t monitor_hart(void) */
.globl monitor_hart
monitor_hart:
    csrr a0, mhartid
    ret

/* void monitor_set_software_interrupt(hart, value): a hart's machine
   software interrupt. */
.globl monitor_set_software_interrupt
monitor_set_software_interrupt:
    li t0, MSIP
    slli a0, a0, 2
    add t0, t0, a0
    sw a1, 0(t0)
    ret

/* void monitor_raise_supervisor_software(void) */
.globl monitor_raise_supervisor_software
monitor_raise_supervisor_software:
    li t0, MIP_SSIP
    csrs mip, t0
    ret

/* void monitor_wait(void): machine interrupts are off, so a pending one
   only ends the wait. */
.globl monitor_wait
monitor_wait:
    wfi
    ret

/* uint64_t monitor_exchange(address, value): the word's previous value. */
.globl monitor_exchange
monitor_exchange:
    amoswap.d a0, a1, (a0)
    ret

/* uint64_t monitor_read(address) */
.globl monitor_read
monitor_read:
    ld a0, 0(a0)
    ret

/* uint64_t monitor_hart_words_address(void): four words a hart: where it
   starts, the word passed to it, whether it was started, and whether an
   interprocessor interrupt is on its way. */
.globl monitor_hart_words_address
monitor_hart_words_address:
    la a0, monitor_hart_words
    ret

.section .rodata,"a",@progbits
monitor_message: .asciz "MONITOR "

.section .bss,"aw",@nobits
.balign 16
monitor_hart_words:
    .zero HARTS * 32
/* A register file a hart, 1024 bytes apart: eight words and 32 registers of
   16 bytes. */
monitor_state:
    .zero HARTS * 1024
.balign 16
monitor_stacks:
    .zero HARTS * 16384
