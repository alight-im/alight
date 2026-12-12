/* Execution probe for the rv64 §18.4/§25.8 user-to-kernel predictor
 * overwrite in the package's real Entry.S. Firmware.S of ControlFlowProbe
 * starts this image in S-mode with Zicfilp and Zicfiss off; the kernel entry
 * turns them on. The probe then enters user mode for six phases of five
 * ecalls each. User a7 is only a phase number; the dispatcher publishes the
 * corresponding RvEntrySpeculationControl word in the per-CPU block.
 *
 * Predictor state cannot be read architecturally. The measurement is the
 * exact retired-instruction count between entries: one iteration of either
 * overwrite loop is three retired instructions, so changing an iteration
 * count from 8 to 32 must change the steady entry cost by exactly 72 while
 * every frame save/restore and dispatcher instruction around it remains
 * unchanged. QEMU runs under -icount; the first transition of the run is
 * discarded because the first dispatcher pass has no prior measurement.
 */

.equ UART, 0x10000000
.equ FRAME_SP, 8
.equ FRAME_TP, 24
.equ FRAME_A7, 128
.equ FRAME_SEPC, 248
.equ FRAME_SSTATUS, 256
.equ FRAME_SCAUSE, 264
.equ FRAME_FROM_USER, 288
.equ FRAME_USER_SSP, 552
.equ PERCPU_EXCEPTION_TOP, 0
.equ PERCPU_EXCEPTION_NESTING, 8
.equ PERCPU_USER_TP, 32
.equ PERCPU_ENTRY_USER_SSP, 56
.equ PERCPU_KERNEL_SSP, 64
.equ PERCPU_THREAD_WORK, 72
.equ PERCPU_THREAD_STACK_TOP, 80
.equ PERCPU_SPECULATION, 88
.equ PHASE_CALLS, 5
.equ PHASES, 6
.equ TOTAL_CALLS, PHASE_CALLS * PHASES

.option arch, +zicfiss, +zicfilp

.macro USER_PHASE phase
.rept PHASE_CALLS
    li a7, \phase
    ecall
.endr
.endm

.macro CHECK_PHASE off1, off2, off3, costoff
    la t0, deltas
    ld t1, \off1(t0)
    ld t2, \off2(t0)
    bne t1, t2, measure_fail
    ld t2, \off3(t0)
    bne t1, t2, measure_fail
    la t0, costs
    sd t1, \costoff(t0)
.endm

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
    /* The architecture's kernel invariant: tp names this hart's control
       block and sscratch is zero while supervisor code runs. */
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

    /* First user entry through the real primitive. The frame is zeroed by
       .bss; only the architectural program counter, stack, user thread
       pointer, user sstatus and user SSP are composition inputs here. */
    la t0, user_frame
    la t1, user_stack_top
    sd t1, FRAME_SP(t0)
    li t1, 0x5249
    sd t1, FRAME_TP(t0)
    la t1, user_code
    sd t1, FRAME_SEPC(t0)
    sd zero, FRAME_SSTATUS(t0)       /* U-mode, interrupts stay masked */
    la t1, user_shadow_stack_top
    sd t1, FRAME_USER_SSP(t0)
    la a1, exception_stack_top
    mv a0, t0
    call tarwin_rv64_sret_frame
    j fail

.balign 4
user_code:
    USER_PHASE 0
    USER_PHASE 1
    USER_PHASE 2
    USER_PHASE 3
    USER_PHASE 4
    USER_PHASE 5
0:  j 0b                            /* the last dispatch does not return */

/* Composition-owned dispatch. It proves the trap is the expected user ecall,
 * measures the retired-instruction delta from the previous entry, publishes
 * the phase's control word and completes the ecall. Every normal pass after
 * rdinstret has the same instruction shape; the phase number changes only the
 * qword the fixed table lookup reads.
 */
.balign 4
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    lpad 0
    ld t0, FRAME_SCAUSE(a0)
    li t1, 8                        /* environment call from U-mode */
    bne t0, t1, fail
    ld t0, FRAME_FROM_USER(a0)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_SSTATUS(a0)
    andi t0, t0, 0x100              /* SPP */
    bnez t0, fail
    ld t0, FRAME_A7(a0)
    li t1, PHASES
    bgeu t0, t1, fail

    rdinstret t0
    la t1, call_count
    ld t2, 0(t1)
    la t3, previous_instret
    ld t4, 0(t3)
    sd t0, 0(t3)
    beqz t2, 1f
    sub t0, t0, t4
    addi t3, t2, -1
    slli t3, t3, 3
    la t4, deltas
    add t3, t4, t3
    sd t0, 0(t3)
1:
    addi t2, t2, 1
    sd t2, 0(t1)

    ld t3, FRAME_A7(a0)
    slli t3, t3, 3
    la t4, control_words
    add t3, t4, t3
    ld t3, 0(t3)
    sd t3, PERCPU_SPECULATION(tp)

    ld t3, FRAME_SEPC(a0)
    addi t3, t3, 4
    sd t3, FRAME_SEPC(a0)
    li t3, TOTAL_CALLS
    beq t2, t3, analyze_measurements
    ret

/* No thread work is requested in this probe. */
.balign 4
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
    lpad 0
    j fail

.balign 4
analyze_measurements:
    /* For phase p, the four intra-phase deltas occupy byte offsets
       p*40 through p*40+24. Drop the first of each phase: in phase zero it
       carries the one-time no-prior-measurement branch, and using the same
       window in every phase keeps the comparison exact. The following three
       must be the same steady cost. */
    CHECK_PHASE 8, 16, 24, 0
    CHECK_PHASE 48, 56, 64, 8
    CHECK_PHASE 88, 96, 104, 16
    CHECK_PHASE 128, 136, 144, 24
    CHECK_PHASE 168, 176, 184, 32
    CHECK_PHASE 208, 216, 224, 40

    la t0, costs
    ld s0, 0(t0)                    /* none */
    ld s1, 8(t0)                    /* branch history, 8 */
    ld s2, 16(t0)                   /* branch history, 32 */
    ld s3, 24(t0)                   /* return stack, 8 */
    ld s4, 32(t0)                   /* return stack, 32 */
    ld s5, 40(t0)                   /* both, 32 each */

    /* Iteration count is the behavioral contract: 24 more iterations of a
       three-instruction loop retire exactly 72 more instructions. Constant
       extraction overhead cancels between two nonzero forms of one kind. */
    sub t0, s2, s1
    li t1, 72
    bne t0, t1, measure_fail
    sub t0, s4, s3
    bne t0, t1, measure_fail

    /* Every overwrite form costs something over the no-op form. Inside the
       combined form each loop costs exactly its own iterations: the fixed
       overwrite prologue (control load, field extraction and the zero-form
       branches) is paid once for both loops, so adding one loop to a form
       whose prologue already runs adds nothing but the loop itself. 32
       iterations of either three-instruction loop retire exactly 96. */
    bgeu s0, s1, measure_fail
    bgeu s0, s3, measure_fail
    sub t0, s5, s4                  /* branch part inside the combined form */
    li t1, 96
    bne t0, t1, measure_fail
    sub t0, s5, s2                  /* return part inside the combined form */
    bne t0, t1, measure_fail

    /* The two overwrite kinds are symmetric at equal iteration counts: one
       activation prologue plus eight three-instruction iterations each, so
       their steady costs over the no-op form are identical. */
    sub t0, s1, s0
    sub t1, s3, s0
    bne t0, t1, measure_fail

    la a0, pass_message
    call write_uart
    la a0, cost_message
    call write_uart
    mv a0, s5
    sub a0, a0, s0
    call write_hex
    j shutdown_pass

.balign 4
measure_fail:
    la sp, probe_stack_top
    la a0, fail_message
    call write_uart
    li a7, 0x53525354               /* SRST */
    li a6, 0
    li a0, 0
    li a1, 1
    ecall
0:  j 0b

.balign 4
fail:
    la sp, probe_stack_top
    la a0, trap_fail_message
    call write_uart
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 1
    ecall
0:  j 0b

.balign 4
shutdown_pass:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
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

/* a0 as sixteen hexadecimal digits and a newline: the printed value is the
 * measured overwrite cost of the deepest combined form, for benchmark logs. */
.balign 4
write_hex:
    lpad 0
    li t1, UART
    li t2, 60
1:  srl t0, a0, t2
    andi t0, t0, 15
    addi t0, t0, '0'
    li t3, '9'
    bleu t0, t3, 2f
    addi t0, t0, 'a' - '0' - 10
2:  sb t0, 0(t1)
    addi t2, t2, -4
    bgez t2, 1b
    li t0, '\n'
    sb t0, 0(t1)
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-SPECULATION-ENTRY-EXACT\n"
cost_message: .asciz "rv64 combined overwrite retired instructions over no-op: 0x"
fail_message: .asciz "RV64-SPECULATION-ENTRY-FAIL measurement\n"
trap_fail_message: .asciz "RV64-SPECULATION-ENTRY-FAIL trap\n"

.balign 8
control_words:
    .quad 0                         /* none */
    .quad 8                         /* branch history iterations */
    .quad 32
    .quad 8 << 16                   /* return-stack depth */
    .quad 32 << 16
    .quad 32 | (32 << 16)           /* both */
boot_block: .quad 0x5442494254424954

.section .data,"aw",@progbits
.balign 8
call_count: .quad 0
previous_instret: .quad 0
costs: .zero 48
deltas: .zero 232                   /* TOTAL_CALLS - 1 qwords */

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
