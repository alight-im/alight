/* Bare-metal execution probe for the rv64 counter grant and Sstc timer.
 *
 * The measured objects are the production tarwin_rv64_trap_entry and
 * tarwin_rv64_sret_frame paths plus the real scounteren, time, stimecmp, sie
 * and sip primitives in Entry.S. The probe enters user mode with only the
 * architectural time counter granted, proves user rdtime is ordered and then
 * proves revocation makes the same instruction trap as an illegal instruction.
 * It then programs an expired supervisor-time compare through the production
 * primitive, receives exactly one delegated supervisor timer interrupt in the
 * real trap frame, retires it by reprogramming rather than by writing the
 * read-only pending bit, and proves an expired compare remains pending in sip
 * but untaken while its sie source is masked.
 *
 * ControlFlowProbe/Firmware.S supplies the machine-mode boundary: counter
 * gates open in mcounteren, menvcfg.STCE on, timer interrupts delegated.
 */

.equ UART, 0x10000000
.equ FRAME_RA, 0
.equ FRAME_SP, 8
.equ FRAME_GP, 16
.equ FRAME_TP, 24
.equ FRAME_T0, 32
.equ FRAME_T1, 40
.equ FRAME_T2, 48
.equ FRAME_S0, 56
.equ FRAME_S1, 64
.equ FRAME_A0, 72
.equ FRAME_A1, 80
.equ FRAME_A2, 88
.equ FRAME_A3, 96
.equ FRAME_A4, 104
.equ FRAME_A5, 112
.equ FRAME_A6, 120
.equ FRAME_A7, 128
.equ FRAME_S2, 136
.equ FRAME_S3, 144
.equ FRAME_S4, 152
.equ FRAME_S5, 160
.equ FRAME_S6, 168
.equ FRAME_S7, 176
.equ FRAME_S8, 184
.equ FRAME_S9, 192
.equ FRAME_S10, 200
.equ FRAME_S11, 208
.equ FRAME_T3, 216
.equ FRAME_T4, 224
.equ FRAME_T5, 232
.equ FRAME_T6, 240
.equ FRAME_SEPC, 248
.equ FRAME_SSTATUS, 256
.equ FRAME_SCAUSE, 264
.equ FRAME_STVAL, 272
.equ FRAME_FCSR, 280
.equ FRAME_FROM_USER, 288
.equ FRAME_F0, 296
.equ FRAME_USER_SSP, 552
.equ FRAME_ALLOC, 576
.equ PERCPU_EXCEPTION_TOP, 0
.equ PERCPU_EXCEPTION_NESTING, 8
.equ PERCPU_USER_TP, 32
.equ PERCPU_ENTRY_USER_SSP, 56
.equ PERCPU_KERNEL_SSP, 64
.equ PERCPU_THREAD_WORK, 72
.equ PERCPU_THREAD_STACK_TOP, 80
.equ PERCPU_SPECULATION, 88

.equ SSTATUS_SPIE, 0x20
.equ SSTATUS_SPP, 0x100
.equ USER_INITIAL_SSTATUS, 0x200002220
.equ SIE_TIMER, 0x20
.equ CAUSE_USER_ECALL, 8
.equ CAUSE_ILLEGAL_INSTRUCTION, 2
.equ CAUSE_SUPERVISOR_TIMER, 0x8000000000000005

.equ CALL_REVOKE_TIME, 1
.equ CALL_ARM_TIMER, 2
.equ CALL_CHECK_TIMER, 3
.equ CALL_MASK_TIMER, 4
.equ CALL_CHECK_MASKED, 5
.equ USER_PASS_CALL, 0x5454
.equ USER_FAIL_CALL, 0x5555
.equ REVOKED_SENTINEL, 0x5152

.option arch, +zicfiss, +zicfilp, +v

.section .text.boot,"ax",@progbits
.balign 4
.globl supervisor_start
supervisor_start:
    la t0, probe_trap
    csrw stvec, t0
    la sp, probe_stack_top
    li a0, 0
    la a1, boot_block
    j tarwin_rv64_kernel_entry

.balign 4
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    lpad 0
    /* Publish this hart's control block in the architectural kernel form. */
    la tp, percpu
    csrw sscratch, zero
    la t0, exception_stack_top
    sd t0, PERCPU_EXCEPTION_TOP(tp)
    sd zero, PERCPU_EXCEPTION_NESTING(tp)
    sd zero, PERCPU_USER_TP(tp)
    sd zero, PERCPU_ENTRY_USER_SSP(tp)
    sd zero, PERCPU_KERNEL_SSP(tp)
    sd zero, PERCPU_THREAD_WORK(tp)
    la t0, kernel_thread_stack_top
    sd t0, PERCPU_THREAD_STACK_TOP(tp)
    sd zero, PERCPU_SPECULATION(tp)
    la t0, tarwin_rv64_trap_entry
    csrw stvec, t0

    /* Disarm the comparator before its source is enabled; reset state is a
       firmware fact, never something a timer composition may assume. The
       readback is the production evidence that stimecmp is exact Sstc state. */
    li a0, -1
    call tarwin_rv64_write_stimecmp
    call tarwin_rv64_read_stimecmp
    li t0, -1
    bne a0, t0, fail
    li t0, SIE_TIMER
    csrs sie, t0

    /* Grant only time to user mode through the production scounteren write
       and prove the exact readback before entering the user frame. */
    li a0, 2
    call tarwin_rv64_write_scounteren
    call tarwin_rv64_read_scounteren
    li t0, 2
    bne a0, t0, fail

    /* Enter user mode through the real primitive. .bss supplies the zeroed
       floating-point and trap-description fields of the frame. */
    la t0, user_frame
    la t1, user_stack_top - 8192
    sd t1, FRAME_SP(t0)
    li t1, 0x1104
    sd t1, FRAME_TP(t0)
    la t1, user_code
    sd t1, FRAME_SEPC(t0)
    li t1, USER_INITIAL_SSTATUS
    sd t1, FRAME_SSTATUS(t0)
    la t1, user_shadow_stack_top
    sd t1, FRAME_USER_SSP(t0)
    la a1, exception_stack_top
    mv a0, t0
    call tarwin_rv64_sret_frame
    j fail

/* User mode. The control-flow surface is deliberately call-free: the proof
 * is counter and timer behavior, not a user shadow-stack program. */
.balign 4
user_code:
    /* The granted counter reads as one unsigned monotonic clock. */
    csrr s0, time
    csrr s1, time
    bltu s1, s0, user_verify_failed

    li a7, CALL_REVOKE_TIME
user_revoke_time_ecall:
    ecall

    /* With scounteren.TIME clear, this access must trap before writing s2.
       The exception dispatcher recognizes the exact program counter and
       resumes after the four-byte CSR instruction. */
    li s2, REVOKED_SENTINEL
user_revoked_time_read:
    csrr s2, time
    li t0, REVOKED_SENTINEL
    bne s2, t0, user_verify_failed

    /* Arm an expired comparator. The interrupt is expected before the next
       user instruction executes; its handler returns to that same sepc. */
    li a7, CALL_ARM_TIMER
user_arm_timer_ecall:
    ecall
user_after_timer_arm:
    nop
    li a7, CALL_CHECK_TIMER
user_check_timer_ecall:
    ecall

    /* An expired compare with sie.STIE clear must be visible as pending but
       must not be taken across a finite user-mode wait. */
    li a7, CALL_MASK_TIMER
user_mask_timer_ecall:
    ecall
    li t0, 128
1:
    addi t0, t0, -1
    bnez t0, 1b
    li a7, CALL_CHECK_MASKED
user_check_masked_ecall:
    ecall

    li a7, USER_PASS_CALL
    ecall

user_verify_failed:
    li a7, USER_FAIL_CALL
    ecall
0:  j 0b

/* Validate the trap facts every measured user trap shares. Uses t0...t3 and
 * leaves a0/s0 as the frame. A failure is terminal because the run no longer
 * measures the production entry contract. */
.balign 4
validate_user_trap:
    ld t0, FRAME_FROM_USER(s0)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_SSTATUS(s0)
    andi t1, t0, SSTATUS_SPP
    bnez t1, fail
    andi t1, t0, SSTATUS_SPIE
    beqz t1, fail
    csrr t0, sscratch
    bnez t0, fail
    la t0, percpu
    bne tp, t0, fail
    ld t0, PERCPU_EXCEPTION_NESTING(tp)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_USER_SSP(s0)
    la t1, user_shadow_stack_top
    bne t0, t1, fail
    ret

.balign 4
complete_syscall:
    ld t0, FRAME_SEPC(s0)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(s0)
    ret

/* Composition-owned dispatch. It answers the probe's ecalls, receives the
 * illegal counter access and the supervisor timer interrupt, and uses the
 * production CSR primitives rather than probe-private shadow implementations. */
.balign 4
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    lpad 0
    addi sp, sp, -32
    sd ra, 24(sp)
    sd s0, 16(sp)
    mv s0, a0
    call validate_user_trap

    ld t0, FRAME_SCAUSE(s0)
    li t1, CAUSE_SUPERVISOR_TIMER
    beq t0, t1, timer_interrupt
    li t1, CAUSE_ILLEGAL_INSTRUCTION
    beq t0, t1, illegal_counter_access
    li t1, CAUSE_USER_ECALL
    bne t0, t1, fail

    ld t0, FRAME_A7(s0)
    li t1, USER_PASS_CALL
    beq t0, t1, outcome_pass
    li t1, USER_FAIL_CALL
    beq t0, t1, outcome_failed
    li t1, CALL_REVOKE_TIME
    beq t0, t1, revoke_time
    li t1, CALL_ARM_TIMER
    beq t0, t1, arm_timer
    li t1, CALL_CHECK_TIMER
    beq t0, t1, check_timer
    li t1, CALL_MASK_TIMER
    beq t0, t1, mask_timer
    li t1, CALL_CHECK_MASKED
    beq t0, t1, check_masked
    j fail

.balign 4
revoke_time:
    ld t0, FRAME_SEPC(s0)
    la t1, user_revoke_time_ecall
    bne t0, t1, fail
    li a0, 0
    call tarwin_rv64_write_scounteren
    call tarwin_rv64_read_scounteren
    bnez a0, fail
    call complete_syscall
    j dispatch_return

.balign 4
illegal_counter_access:
    ld t0, FRAME_SEPC(s0)
    la t1, user_revoked_time_read
    bne t0, t1, fail
    la t2, illegal_count
    ld t3, 0(t2)
    bnez t3, fail
    li t3, 1
    sd t3, 0(t2)
    call complete_syscall
    j dispatch_return

.balign 4
arm_timer:
    ld t0, FRAME_SEPC(s0)
    la t1, user_arm_timer_ecall
    bne t0, t1, fail
    la t2, timer_count
    ld t3, 0(t2)
    bnez t3, fail
    li a0, 0
    call tarwin_rv64_write_stimecmp
    call tarwin_rv64_read_stimecmp
    bnez a0, fail
    call complete_syscall
    j dispatch_return

.balign 4
timer_interrupt:
    /* One expired compare, retired only by moving the deadline forward. Do
       not advance sepc: an interrupt frame names the next user instruction. */
    la t2, timer_count
    ld t3, 0(t2)
    bnez t3, fail
    li t3, 1
    sd t3, 0(t2)
    li a0, -1
    call tarwin_rv64_write_stimecmp
    call tarwin_rv64_read_stimecmp
    li t0, -1
    bne a0, t0, fail
    j dispatch_return

.balign 4
check_timer:
    ld t0, FRAME_SEPC(s0)
    la t1, user_check_timer_ecall
    bne t0, t1, fail
    la t2, timer_count
    ld t3, 0(t2)
    li t4, 1
    bne t3, t4, fail
    la t2, illegal_count
    ld t3, 0(t2)
    bne t3, t4, fail
    call complete_syscall
    j dispatch_return

.balign 4
mask_timer:
    ld t0, FRAME_SEPC(s0)
    la t1, user_mask_timer_ecall
    bne t0, t1, fail
    li t0, SIE_TIMER
    csrc sie, t0
    li a0, 0
    call tarwin_rv64_write_stimecmp
    call tarwin_rv64_read_stimecmp
    bnez a0, fail
    call complete_syscall
    j dispatch_return

.balign 4
check_masked:
    ld t0, FRAME_SEPC(s0)
    la t1, user_check_masked_ecall
    bne t0, t1, fail
    /* The comparison itself is still pending in sip, but no second timer
       interrupt was taken while the source was masked in sie. */
    call tarwin_rv64_read_sip
    andi t0, a0, SIE_TIMER
    beqz t0, fail
    la t2, timer_count
    ld t3, 0(t2)
    li t4, 1
    bne t3, t4, fail
    li a0, -1
    call tarwin_rv64_write_stimecmp
    call tarwin_rv64_read_stimecmp
    li t0, -1
    bne a0, t0, fail
    li t0, SIE_TIMER
    csrs sie, t0
    call complete_syscall
    j dispatch_return

.balign 4
dispatch_return:
    ld s0, 16(sp)
    ld ra, 24(sp)
    addi sp, sp, 32
    ret

.balign 4
outcome_pass:
    la a0, pass_message
    call write_uart
    li a1, 0
    j shutdown

.balign 4
outcome_failed:
    la a0, failure_message
    call write_uart
    li a1, 1
    j shutdown

/* No thread work is requested in this probe. */
.balign 4
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
    lpad 0
    j fail

.balign 4
fail:
    la sp, probe_stack_top
    la a0, trap_fail_message
    call write_uart
    li a1, 1
    j shutdown

.balign 4
shutdown:
    li a7, 0x53525354               /* SBI SRST */
    li a6, 0
    li a0, 0
    ecall
0:  j 0b

/* Firmware traps mean the run no longer tests the supervisor path. */
.balign 4
probe_trap:
    j fail

.balign 4
write_uart:
    lpad 0
    li t1, UART
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-TIMER-COUNTER-EXACT\n"
failure_message: .asciz "RV64-TIMER-COUNTER-FAIL user behavior\n"
trap_fail_message: .asciz "RV64-TIMER-COUNTER-FAIL trap or CSR state\n"

.balign 8
boot_block: .quad 0x5442494254424954

.section .data,"aw",@progbits
.balign 8
timer_count: .quad 0
illegal_count: .quad 0

.section .bss
.balign 16
percpu: .zero 128
user_frame: .zero 576
.balign 16
    .zero 16384
probe_stack_top:
    .zero 16384
exception_stack_top:
    .zero 16384
kernel_thread_stack_top:
    .zero 16384
user_stack_top:
    .zero 4096
user_shadow_stack_top:
