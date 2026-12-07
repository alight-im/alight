/* Bare-metal execution probe for the rv64 guest entry and exit.
 *
 * QEMU/OpenSBI enters in HS-mode on a hart with the hypervisor extension.
 * The probe runs the real tarwin_rv64_guest_run from Entry.S twice against
 * one guest, with no second-stage translation (hgatp = 0), so the guest's
 * code is the probe's own:
 *
 *   1. a synchronous exit: the guest inverts all 31 integer registers and
 *      makes an environment call;
 *   2. an asynchronous exit: resumed after the call, the guest increments
 *      all 31 registers and spins until the host's timer interrupt ends
 *      the run.
 *
 * After each run the probe checks the guest registers, pc and cause the
 * routine reported, that every callee-saved host register, gp, tp, sp,
 * stvec, sstatus and sscratch came back, and that no guest value is left
 * in a caller-saved register.  The second run takes the section 25.8
 * predictor overwrite at entry and exit.  The first round trip is counted in retired
 * instructions and held to a bound.  UART and the SBI calls are the
 * harness's reporting and timer path, not kernel functionality.
 */

.equ STATE_PC, 256
.equ STATE_HSTATUS, 264
.equ STATE_SSTATUS, 272
.equ STATE_SCAUSE, 280
.equ STATE_STVAL, 288
.equ CSR_HSTATUS, 0x600
.equ CSR_HEDELEG, 0x602
.equ CSR_HIDELEG, 0x603
.equ CSR_HGATP, 0x680
.equ CSR_VSATP, 0x280
.equ HSTATUS_SPV, 1 << 7
.equ HSTATUS_SPVP, 1 << 8
.equ HSTATUS_VSXL64, 2 << 32
.equ SSTATUS_SPP, 1 << 8
.equ ROUND_TRIP_BOUND, 256

.macro FAIL_UNLESS_EQ a, b, code
    beq \a, \b, 9f
    li a0, \code
    j fail
9:
.endm

.macro SET_SENTINELS
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    li s\n, 0x5e00 + \n
.endr
    li gp, 0x6970
    la tp, per_cpu
    la t0, saved_sp
    sd sp, 0(t0)
    csrr t1, stvec
    sd t1, 8(t0)
    csrr t1, sstatus
    sd t1, 16(t0)
.endm

.macro CHECK_HOST code
    /* Nothing of the guest's may be left in a caller-saved register. */
.irp r,t0,t1,t2,a0,a1,a2,a3,a4,a5,a6,a7,t3,t4,t5,t6
    beqz \r, 8f
    li a0, \code
    j fail
8:
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    li t0, 0x5e00 + \n
    FAIL_UNLESS_EQ s\n, t0, \code + 1
.endr
    li t0, 0x6970
    FAIL_UNLESS_EQ gp, t0, \code + 2
    la t0, per_cpu
    FAIL_UNLESS_EQ tp, t0, \code + 2
    la t0, saved_sp
    ld t1, 0(t0)
    FAIL_UNLESS_EQ sp, t1, \code + 3
    ld t1, 8(t0)
    csrr t2, stvec
    FAIL_UNLESS_EQ t1, t2, \code + 4
    ld t1, 16(t0)
    csrr t2, sstatus
    FAIL_UNLESS_EQ t1, t2, \code + 5
    csrr t2, sscratch
    FAIL_UNLESS_EQ t2, zero, \code + 6
.endm

.section .text.boot,"ax",@progbits
.globl _start
_start:
    la sp, stack_top
    la t0, host_trap
    csrw stvec, t0
    csrw sscratch, zero
    csrw sie, zero

    /* No second stage, no guest first stage, nothing delegated to VS. */
    csrw CSR_HGATP, zero
    csrw CSR_VSATP, zero
    csrw CSR_HEDELEG, zero
    csrw CSR_HIDELEG, zero

    /* Hypervisor-control publication is architectural evidence of its own:
       the production writer must publish every control before hgatp, execute
       the full fences and read back exactly the validated image on hardware
       whose WARL implementation admits it. Most of the image is zero; word
       zero is the minimum little-endian RV64 hstatus that admits guest entry
       and hgatp remains the architectural Bare zero form. A trap in this
       controlled sequence means the emulated hart lacks required state-enable
       or hypervisor-control implementation evidence, which is missing machine
       evidence rather than a successful control-flow probe. */
    la t0, control_trap
    csrw stvec, t0
    la a0, control_image
    li t0, HSTATUS_SPV | HSTATUS_VSXL64
    sd t0, 0(a0)
    call tarwin_rv64_write_hypervisor_control
    la a0, control_capture
    call tarwin_rv64_read_hypervisor_control
    la a0, control_image
    la a1, control_capture
    li t1, 0
1:  slli t2, t1, 3
    add t3, a0, t2
    ld t4, 0(t3)
    add t3, a1, t2
    ld t5, 0(t3)
    FAIL_UNLESS_EQ t4, t5, 50
    addi t1, t1, 1
    li t0, 14
    bne t1, t0, 1b
    la t0, host_trap
    csrw stvec, t0

    la a0, state
    li t1, 1
1:  slli t2, t1, 3
    add t2, t2, a0
    li t0, 0x1000
    add t0, t0, t1
    sd t0, 0(t2)
    addi t1, t1, 1
    li t0, 32
    bne t1, t0, 1b
    la t0, guest
    sd t0, STATE_PC(a0)
    li t0, HSTATUS_SPV | HSTATUS_SPVP
    sd t0, STATE_HSTATUS(a0)
    li t0, SSTATUS_SPP
    sd t0, STATE_SSTATUS(a0)

    /* 1. Synchronous exit. */
    SET_SENTINELS
    rdinstret s0
    la a0, state
    call tarwin_rv64_guest_run
    rdinstret t0
    sub t0, t0, s0
    la t1, round_trip
    sd t0, 0(t1)
    li s0, 0x5e00
    li t0, 0
    li t1, 0
    CHECK_HOST 10

    la a0, state
    li t1, 1
1:  slli t2, t1, 3
    add t2, t2, a0
    ld t3, 0(t2)
    li t0, 0x1000
    add t0, t0, t1
    not t0, t0
    FAIL_UNLESS_EQ t3, t0, 20
    addi t1, t1, 1
    li t0, 32
    bne t1, t0, 1b
    ld t0, STATE_SCAUSE(a0)
    li t1, 10                           /* environment call from VS-mode */
    FAIL_UNLESS_EQ t0, t1, 21
    ld t0, STATE_PC(a0)
    la t1, guest_call
    FAIL_UNLESS_EQ t0, t1, 22
    ld t0, STATE_HSTATUS(a0)
    andi t0, t0, HSTATUS_SPV
    li t1, HSTATUS_SPV
    FAIL_UNLESS_EQ t0, t1, 23
    ld t0, STATE_SSTATUS(a0)
    andi t0, t0, SSTATUS_SPP
    li t1, SSTATUS_SPP
    FAIL_UNLESS_EQ t0, t1, 24

    la t0, round_trip
    ld s1, 0(t0)
    la a0, cost_message
    call write_uart
    mv a0, s1
    call write_decimal
    la a0, newline
    call write_uart
    li t0, ROUND_TRIP_BOUND
    bleu s1, t0, 1f
    li a0, 25
    j fail
1:
    /* 2. Asynchronous exit: step over the call, arm the timer, and let
       the interrupt end the guest's spin. The first run had a control
       block whose speculation word says nothing is needed; this one runs
       both overwrites of section 25.8, 256 branch-history iterations and
       64 return-stack entries, and must come back exactly the same. */
    la t0, per_cpu
    li t1, 256 | 64 << 16
    sd t1, 88(t0)
    la a0, state
    ld t0, STATE_PC(a0)
    addi t0, t0, 4
    sd t0, STATE_PC(a0)
    rdtime a0
    li t0, 1000
    add a0, a0, t0
    li a7, 0x54494d45
    li a6, 0
    ecall
    bnez a0, timer_failed
    li t0, 1 << 5
    csrw sie, t0

    SET_SENTINELS
    la a0, state
    call tarwin_rv64_guest_run
    CHECK_HOST 30
    csrw sie, zero

    la a0, state
    li t1, 1
1:  slli t2, t1, 3
    add t2, t2, a0
    ld t3, 0(t2)
    li t0, 0x1000
    add t0, t0, t1
    not t0, t0
    addi t0, t0, 1
    FAIL_UNLESS_EQ t3, t0, 40
    addi t1, t1, 1
    li t0, 32
    bne t1, t0, 1b
    ld t0, STATE_SCAUSE(a0)
    li t1, (1 << 63) | 5                /* supervisor timer interrupt */
    FAIL_UNLESS_EQ t0, t1, 41
    ld t0, STATE_PC(a0)
    la t1, guest_spin
    FAIL_UNLESS_EQ t0, t1, 42
    ld t0, STATE_HSTATUS(a0)
    andi t0, t0, HSTATUS_SPV
    li t1, HSTATUS_SPV
    FAIL_UNLESS_EQ t0, t1, 43

    la a0, pass_message
    call write_uart
    j shutdown

timer_failed:
    li a0, 26
    j fail

/* The guest, in VS-mode. */
.balign 4
guest:
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    not x\n, x\n
.endr
guest_call:
    ecall
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    addi x\n, x\n, 1
.endr
guest_spin:
    j guest_spin

/* a0 = check number. */
fail:
    la sp, stack_top
    mv s1, a0
    la a0, failure_message
    call write_uart
    mv a0, s1
    call write_decimal
    la a0, newline
    call write_uart
    j shutdown

.balign 4
control_trap:
    la sp, stack_top
    la a0, control_trap_message
    call write_uart
    j shutdown

.balign 4
host_trap:
    la sp, stack_top
    la a0, trap_message
    call write_uart
    j shutdown

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* a0 = value to print in decimal. */
write_decimal:
    la t1, decimal_end
    li t2, 10
1:  remu t3, a0, t2
    divu a0, a0, t2
    addi t3, t3, '0'
    addi t1, t1, -1
    sb t3, 0(t1)
    bnez a0, 1b
    mv a0, t1
    j write_uart

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Composition symbols referenced by Entry.S but unreachable in this probe. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    j host_trap
/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j host_trap

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-GUEST-ENTRY-EXACT\n"
failure_message: .asciz "RV64-GUEST-ENTRY-FAILED check "
trap_message: .asciz "RV64-GUEST-ENTRY-FAILED unexpected trap\n"
control_trap_message: .asciz "RV64-HYPERVISOR-CONTROL-NOT-RUN required control or state-enable CSR unavailable\n"
cost_message: .asciz "guest round trip instructions: "
newline: .asciz "\n"

.section .bss,"aw",@nobits
.balign 16
control_image: .zero 14 * 8
control_capture: .zero 14 * 8
state: .zero 39 * 8
saved_sp: .zero 24
round_trip: .zero 8
/* The hart's control block; only the speculation word at offset 88 is read. */
.balign 16
per_cpu: .zero 96
decimal: .zero 24
decimal_end: .zero 8
.balign 16
stack: .zero 16384
stack_top:
