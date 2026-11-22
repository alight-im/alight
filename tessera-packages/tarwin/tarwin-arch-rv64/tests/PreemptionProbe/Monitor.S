/*
 * Machine-mode firmware for Tarwin's rv64 preemption probe.
 *
 * The probe needs a hart that enters user code and takes a supervisor timer
 * interrupt, so Entry.S's whole trap path runs: that path reads and writes
 * ssp (Zicfiss), the context switch saves the vector registers, and the
 * timer is stimecmp (Sstc). The available emulator implements none of the
 * three, so each such instruction raises an illegal-instruction exception.
 * This firmware keeps that exception in machine mode and performs the
 * instruction against a register file of its own (Monitor.swift); an
 * instruction it does not recognise ends the run. stimecmp is carried by the
 * machine timer: when it fires the firmware raises the supervisor timer
 * interrupt, which stays pending until the supervisor writes stimecmp again.
 * Everything else is delegated to the supervisor, which runs natively.
 *
 * The firmware also answers the two SBI calls the probe reports through:
 * console output and system reset.
 */
.option norelax

.equ FRAME_BYTES, 256
.equ MSTATUS_MPRV_MXR, (1 << 17) | (1 << 19)
.equ MIP_STIP, 1 << 5
.equ MIE_MTIE, 1 << 7
.equ UART, 0x10000000
.equ TEST_DEVICE, 0x100000
.equ MTIMECMP, 0x2004000
.equ MTIME, 0x200bff8
.equ SUPERVISOR_ENTRY, 0x80200000

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    la sp, monitor_stack_top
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
    csrw mie, zero
    /* mstatus.MPP = supervisor; floating point on. */
    li t0, 3 << 11
    csrc mstatus, t0
    li t0, (1 << 11) | (1 << 13)
    csrs mstatus, t0
    li t0, SUPERVISOR_ENTRY
    csrw mepc, t0
    li a0, 0
    li a1, 0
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
    csrr t0, mcause
    bltz t0, 3f
    li t1, 2
    beq t0, t1, 1f
    li t1, 9
    beq t0, t1, 2f
    j monitor_fail

1:  mv a0, sp
    csrr a1, mepc
    la a2, monitor_state
    call monitor_emulate
    beqz a0, monitor_fail
    j 4f

2:  ld t0, 8*17(sp)               /* a7 */
    li t1, 1
    bne t0, t1, 0f
    ld t0, 8*10(sp)
    li t1, UART
    sb t0, 0(t1)
    sd zero, 8*10(sp)
    j 4f
0:  li t1, 0x53525354
    bne t0, t1, monitor_fail
    j monitor_power_off

3:  slli t0, t0, 1
    srli t0, t0, 1
    li t1, 7
    bne t0, t1, monitor_fail
    li t0, MIE_MTIE
    csrc mie, t0
    li t0, MIP_STIP
    csrs mip, t0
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

/* void monitor_set_timer(value): stimecmp. The supervisor timer interrupt
   is pending exactly while time >= stimecmp. */
.globl monitor_set_timer
monitor_set_timer:
    li t0, MTIMECMP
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

.section .rodata,"a",@progbits
monitor_message: .asciz "MONITOR "

.section .bss,"aw",@nobits
.balign 16
monitor_state:
    .zero 8 * 8 + 32 * 16
.balign 16
    .zero 16384
monitor_stack_top:
