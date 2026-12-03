/*
 * Bare-metal harness for Tarwin's panic, lockup and watchdog code on QEMU's
 * RISC-V virt machine: four harts entered in machine mode, the core-local
 * interruptor (machine timer and machine software interrupts) and a PCI
 * 6300ESB watchdog.  Everything the subsystem decides is in Probe.swift and
 * the packages it links, which run in supervisor mode as a kernel does.
 *
 * This file is the machine's firmware and the supervisor's entry.  The
 * firmware half is what a kernel's supervisor execution environment does
 * and is not kernel functionality: it turns the machine timer into the
 * supervisor timer interrupt, a posted stop request into the supervisor
 * software interrupt, and a posted forced stop into a trap the supervisor
 * takes whatever its interrupt enable says, which is this machine's
 * pseudo-NMI.  The supervisor half is the interrupt frame, the register
 * accessors and the test device's exit, the harness's way out.
 */

.equ CLINT, 0x2000000
.equ UART, 0x10000000
.equ TEST_DEVICE, 0x100000
/* The cause the supervisor sees for a forced stop: an interrupt numbered in
 * the range left to the platform. */
.equ FORCED_STOP_CAUSE, (1 << 63) | 32

/* A hart's firmware area, 64 bytes: three saved temporaries, the addresses
 * of its software-interrupt and timer-compare registers, and the requests
 * posted to it (bit 0 a stop request, bit 1 a forced stop). */
.equ AREA_MSIP, 24
.equ AREA_MTIMECMP, 32
.equ AREA_REQUESTS, 40

.section .text.boot,"ax"
.balign 4
.globl _start
_start:
    csrw mie, zero
    csrw mip, zero
    csrr s2, mhartid
    li t0, 4
    bgeu s2, t0, m_park
    la t0, m_trap
    csrw mtvec, t0
    bnez s2, 2f
    /* The first hart clears the image's zero-initialized data, which holds
     * the other harts' stacks and firmware areas; they touch neither before
     * they are released. */
    la t0, probe_bss_start
    la t1, probe_bss_end
1:  bgeu t0, t1, 3f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
    /* The others wait for its software interrupt. They wait rather than
     * spin: under instruction counting a spinning hart's instructions are
     * the machine's time. Machine mode's interrupts stay off, so the
     * interrupt only ends the wait; it is cleared below. */
2:  li t1, 0x8
    csrw mie, t1
4:  la t0, probe_go
    lw t1, 0(t0)
    bnez t1, 3f
    wfi
    j 4b
3:  la t0, probe_hart_area
    slli t1, s2, 6
    add t0, t0, t1
    csrw mscratch, t0
    li t1, CLINT
    slli t2, s2, 2
    add t2, t1, t2
    sd t2, AREA_MSIP(t0)
    sw zero, 0(t2)
    li t1, CLINT + 0x4000
    slli t2, s2, 3
    add t2, t1, t2
    sd t2, AREA_MTIMECMP(t0)
    li t1, -1
    sd t1, 0(t2)
    sd zero, AREA_REQUESTS(t0)
    /* The supervisor may reach all of memory. */
    li t1, -1
    csrw pmpaddr0, t1
    li t1, 0x1f
    csrw pmpcfg0, t1
    /* Supervisor software and timer interrupts are the supervisor's; every
     * exception comes here. */
    li t1, 0x22
    csrw mideleg, t1
    csrw medeleg, zero
    csrw satp, zero
    la t1, s_trap
    csrw stvec, t1
    /* Enter supervisor mode with its interrupts off and the floating-point
     * unit usable. */
    li t1, 0x1800 | 0x6000 | 0xaa
    csrc mstatus, t1
    li t1, 0x800 | 0x2000
    csrs mstatus, t1
    li t1, 0x8
    csrw mie, t1
    la t1, s_entry
    csrw mepc, t1
    la sp, probe_stacks
    addi t1, s2, 1
    slli t1, t1, 16
    add sp, sp, t1
    mv a0, s2
    li s0, 0
    li ra, 0
    mret

/* Machine mode.  Only supervisor code is ever interrupted: machine mode
 * runs with its interrupts off. */
.balign 4
m_trap:
    csrrw t0, mscratch, t0
    sd t1, 0(t0)
    sd t2, 8(t0)
    sd t3, 16(t0)
    csrr t1, mcause
    bgez t1, m_exception
    slli t1, t1, 1
    srli t1, t1, 1
    li t2, 7
    beq t1, t2, m_timer
    li t2, 3
    beq t1, t2, m_software
    j m_unexpected
m_timer:
    /* The deadline passed: the supervisor's timer interrupt is pending
     * until it sets the next one. */
    li t1, 0x80
    csrc mie, t1
    li t1, 0x20
    csrs mip, t1
    j m_return
m_software:
    ld t1, AREA_MSIP(t0)
    sw zero, 0(t1)
    addi t2, t0, AREA_REQUESTS
    amoswap.d t1, zero, (t2)
    andi t2, t1, 1
    beqz t2, 1f
    /* A stop request: the supervisor's software interrupt, which it takes
     * when its interrupts are enabled. */
    li t2, 2
    csrs mip, t2
1:  andi t2, t1, 2
    beqz t2, m_return
    /* A forced stop: the supervisor traps now, as for an interrupt but
     * whatever its interrupt enable says.  The interrupted program counter
     * and interrupt enable go where a trap puts them.  A hart interrupted
     * before its trap handler saved those cannot resume; a forced stop is
     * sent only to a hart that will not. */
    csrr t1, mepc
    csrw sepc, t1
    li t1, FORCED_STOP_CAUSE
    csrw scause, t1
    csrr t1, mstatus
    andi t2, t1, 2
    slli t2, t2, 4
    li t3, 0x122
    not t3, t3
    and t1, t1, t3
    or t1, t1, t2
    ori t1, t1, 0x100
    csrw mstatus, t1
    csrr t1, stvec
    csrw mepc, t1
    j m_return
m_exception:
    li t2, 9
    bne t1, t2, m_unexpected
    /* The supervisor's one call: set the timer to the deadline in a0. */
    ld t1, AREA_MTIMECMP(t0)
    sd a0, 0(t1)
    li t1, 0x20
    csrc mip, t1
    li t1, 0x80
    csrs mie, t1
    csrr t1, mepc
    addi t1, t1, 4
    csrw mepc, t1
m_return:
    ld t1, 0(t0)
    ld t2, 8(t0)
    ld t3, 16(t0)
    csrrw t0, mscratch, t0
    mret

/* A trap nothing here expects: print its cause and where, and leave. */
m_unexpected:
    li t0, UART
    li t1, 'X'
    sb t1, 0(t0)
    csrr a0, mcause
    jal ra, m_hex
    csrr a0, mepc
    jal ra, m_hex
    csrr a0, mtval
    jal ra, m_hex
    li t1, '\n'
    sb t1, 0(t0)
    li t0, TEST_DEVICE
    li t1, (2 << 16) | 0x3333
    sw t1, 0(t0)
m_park:
    wfi
    j m_park
m_hex:
    li t1, ' '
    sb t1, 0(t0)
    li t2, 60
1:  srl t1, a0, t2
    andi t1, t1, 15
    addi t1, t1, '0'
    li t3, '9'
    bleu t1, t3, 2f
    addi t1, t1, 'a' - '9' - 1
2:  sb t1, 0(t0)
    addi t2, t2, -4
    bgez t2, 1b
    ret

/* Supervisor mode from here on. */
s_entry:
    bnez a0, 1f
    call probe_primary
    j probe_park
1:  call probe_secondary

/* void probe_park(void): this hart is done for good.  With no supervisor
 * interrupt enabled it waits rather than spins; only a forced stop wakes
 * it. */
.globl probe_park
probe_park:
    csrci sstatus, 2
    csrw sie, zero
1:  wfi
    j 1b

/* The interrupt frame, 34 words on the interrupted stack: the interrupted
 * program counter, x1-x31 (x2 the interrupted stack pointer), sstatus and
 * scause. */
.balign 4
s_trap:
    addi sp, sp, -272
    .irp n, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    sd x\n, 8 * \n(sp)
    .endr
    addi t0, sp, 272
    sd t0, 16(sp)
    csrr t0, sepc
    sd t0, 0(sp)
    csrr t1, sstatus
    sd t1, 256(sp)
    csrr a1, scause
    sd a1, 264(sp)
    mv a0, sp
    call probe_interrupt
    ld t0, 0(sp)
    csrw sepc, t0
    ld t1, 256(sp)
    csrw sstatus, t1
    .irp n, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    ld x\n, 8 * \n(sp)
    .endr
    addi sp, sp, 272
    sret

/* void probe_stall(void): a hart that stops taking interrupts the way
 * kernel code masks them, by clearing the supervisor interrupt enable.  It
 * marks s1 so the panic record can be tied to this hart, and never
 * returns. */
.balign 16
.globl probe_stall
probe_stall:
    addi sp, sp, -16
    sd ra, 8(sp)
    sd s0, 0(sp)
    addi s0, sp, 16
    li s1, 0x544152574e490002
    csrci sstatus, 2
1:  j 1b
.globl probe_stall_end
probe_stall_end:

/* void probe_hang(void): a hart that neither schedules nor takes any
 * interrupt.  Never returns.  It waits rather than spins: under
 * instruction counting a spinning hart is handed the whole of the time to
 * the machine's next timer deadline, so the clock would leap for the harts
 * still running. */
.balign 16
.globl probe_hang
probe_hang:
    csrci sstatus, 2
    csrw sie, zero
1:  wfi
    j 1b

.macro accessor name
.balign 16
.globl \name
\name:
.endm

accessor probe_release_secondaries
    la t0, probe_go
    li t1, 1
    sw t1, 0(t0)
    li t0, CLINT
    sw t1, 4(t0)
    sw t1, 8(t0)
    sw t1, 12(t0)
    ret
accessor probe_stall_start_address
    la a0, probe_stall
    ret
accessor probe_stall_end_address
    la a0, probe_stall_end
    ret
accessor probe_stacks_address
    la a0, probe_stacks
    ret
accessor probe_stack_pointer
    mv a0, sp
    ret
/* void probe_snapshot(uint64_t frame[34]): the calling context in the
 * interrupt frame's layout: the return address as the program counter,
 * x1-x31 as they are on entry (a0 is the frame) and sstatus. */
accessor probe_snapshot
    sd ra, 0(a0)
    .irp n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    sd x\n, 8 * \n(a0)
    .endr
    csrr t0, sstatus
    sd t0, 256(a0)
    sd zero, 264(a0)
    ld t0, 40(a0)
    ret
accessor probe_read8
    lbu a0, 0(a0)
    ret
accessor probe_read16
    lhu a0, 0(a0)
    ret
accessor probe_read32
    lw a0, 0(a0)
    ret
accessor probe_write8
    sb a1, 0(a0)
    ret
accessor probe_write16
    sh a1, 0(a0)
    ret
accessor probe_write32
    sw a1, 0(a0)
    ret
/* The machine's time register, which the supervisor timer compares. */
accessor probe_counter
    li t0, CLINT + 0xbff8
    ld a0, 0(t0)
    ret
accessor probe_timer_arm                /* (deadline) */
    ecall
    ret
/* void probe_post(hart, requests): post requests to a hart's firmware and
 * raise its machine software interrupt. */
accessor probe_post
    la t0, probe_hart_area
    slli t1, a0, 6
    add t0, t0, t1
    addi t1, t0, AREA_REQUESTS
    amoor.d zero, a1, (t1)
    ld t1, AREA_MSIP(t0)
    li t2, 1
    sw t2, 0(t1)
    ret
accessor probe_clear_software
    csrci sip, 2
    ret
accessor probe_enable_sources
    li t0, 0x22
    csrw sie, t0
    ret
accessor probe_mask_all
    csrci sstatus, 2
    ret
accessor probe_unmask
    csrsi sstatus, 2
    ret
accessor probe_relax
    nop
    ret
accessor probe_wait
    wfi
    ret
accessor probe_putc
    li t0, UART
    sb a0, 0(t0)
    ret
accessor probe_exit                     /* (status) */
    li t0, TEST_DEVICE
    li t1, 0x5555
    beqz a0, 1f
    slli t1, a0, 16
    li t2, 0x3333
    or t1, t1, t2
1:  sw t1, 0(t0)
    j probe_park

// The compiler calls these for every aggregate it moves, so they go a
// doubleword at a time wherever both ends are aligned.
accessor memset
    mv t0, a0
    andi t1, a0, 7
    bnez t1, 3f
    andi t2, a1, 0xff
    slli t1, t2, 8
    or t2, t2, t1
    slli t1, t2, 16
    or t2, t2, t1
    slli t1, t2, 32
    or t2, t2, t1
    li t1, 8
1:  bltu a2, t1, 3f
    sd t2, 0(t0)
    addi t0, t0, 8
    addi a2, a2, -8
    j 1b
3:  beqz a2, 2f
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j 3b
2:  ret
accessor memcpy
    mv t0, a0
    or t1, a0, a1
    andi t1, t1, 7
    bnez t1, 3f
    li t2, 8
1:  bltu a2, t2, 3f
    ld t1, 0(a1)
    sd t1, 0(t0)
    addi a1, a1, 8
    addi t0, t0, 8
    addi a2, a2, -8
    j 1b
3:  beqz a2, 2f
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j 3b
2:  ret
accessor memmove
    bleu a0, a1, memcpy
    add t0, a0, a2
    add a1, a1, a2
    or t1, t0, a1
    andi t1, t1, 7
    bnez t1, 3f
    li t2, 8
1:  bltu a2, t2, 3f
    addi a1, a1, -8
    addi t0, t0, -8
    ld t1, 0(a1)
    sd t1, 0(t0)
    addi a2, a2, -8
    j 1b
3:  beqz a2, 2f
    addi a1, a1, -1
    addi t0, t0, -1
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a2, a2, -1
    j 3b
2:  ret
accessor memcmp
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

.section .data
.balign 8
probe_go: .long 0

.section .bss,"aw",%nobits
.balign 64
probe_hart_area: .skip 4 * 64
.balign 16
.globl probe_stacks
probe_stacks: .skip 4 * 65536
