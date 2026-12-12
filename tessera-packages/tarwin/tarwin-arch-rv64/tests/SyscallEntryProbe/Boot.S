/* Bare-metal execution probe for the rv64 system-call boundary contract.
 *
 * The measured objects are the real tarwin_rv64_sret_frame and
 * tarwin_rv64_trap_entry paths in Entry.S, exercised as a system-call
 * boundary rather than a one-shot entry. Where UserModeEntryProbe proves
 * first-entry state exactness, this probe proves the repeated calling
 * convention of Tarwin's syscall interface:
 *
 *   - a7 is the call selector and a0...a6 the seven register input words,
 *     captured bit-exact in the supervisor trap frame on every one of four
 *     consecutive calls;
 *   - the composition's four architectural result words written into the
 *     frame reach user a0...a3 exactly (status, detail and both values for
 *     an argument fold, a bitwise complement and the error result of an
 *     unknown selector), while every integer register not used for results,
 *     the floating-point file and control state and the complete vector
 *     state survive each boundary crossing unchanged;
 *   - the kernel-side dispatcher may destroy every integer and scalar FP
 *     register it owns between capture and return, on every call;
 *   - sepc completion, the user shadow-stack pointer, tp/sscratch discipline
 *     and exception-stack nesting are exact on the fourth syscall just as on
 *     the first, so repeated boundary crossings neither drift nor nest.
 *
 * Firmware.S supplies only the platform's machine-mode boundary.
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

/* Probe-owned calling convention: a7 selects, a0...a6 carry the seven input
 * words of Tarwin section 10.2's rv64 register capacity, and a0...a3 carry
 * status, detail and both value words back. FOLD sums the seven input words
 * and the fixed bias into value zero and complements that sum into value one;
 * COMPLEMENT inverts input a0 and a1 into the two values; any other selector
 * is the unknown-call error path. Success status is zero.
 */
.equ PROBE_CALL_FOLD, 1
.equ PROBE_CALL_COMPLEMENT, 2
.equ PROBE_CALL_UNKNOWN, 0x7777
.equ PROBE_FOLD_BIAS, 0x5151
.equ PROBE_FOLD_DETAIL, 0x514f4c44
.equ PROBE_COMPLEMENT_DETAIL, 0x434f4d50
.equ USER_PASS_CALL, 0x5454
.equ USER_FAIL_CALL, 0x5555

/* RvInitialState's first-entry sstatus: user mode, SPIE set, FS/VS Initial,
   UXL64. The FP and vector setup below dirties both state fields before the
   first syscall trap frame is sampled. */
.equ USER_INITIAL_SSTATUS, 0x200002220
.equ SSTATUS_FS_VS_DIRTY, 0x6600
.equ SSTATUS_SPIE, 0x20

/* User-stack storage offsets, above the live pointer exactly as the
   user-mode-entry probe lays them out. */
.equ USER_STORE_FCSR, 248
.equ USER_STORE_F0, 256
.equ USER_STORE_VCSR, 512
.equ USER_STORE_VSTART, 520
.equ USER_STORE_VL, 528
.equ USER_STORE_VTYPE, 536
.equ USER_STORE_VECTOR, 576

/* Evidence values: high bits set, distinct per slot and per call. */
.equ EBASE, 0x5150000000000000

.option arch, +zicfiss, +zicfilp, +v

.macro CLOBBER_KERNEL_REGISTERS
    li ra, 0x6666
    li gp, 0x6666
    li t0, 0x6666
    li t1, 0x6666
    li t2, 0x6666
    li s0, 0x6666
    li s1, 0x6666
    li a0, 0x6666
    li a1, 0x6666
    li a2, 0x6666
    li a3, 0x6666
    li a4, 0x6666
    li a5, 0x6666
    li a6, 0x6666
    li a7, 0x6666
    li s2, 0x6666
    li s3, 0x6666
    li s4, 0x6666
    li s5, 0x6666
    li s6, 0x6666
    li s7, 0x6666
    li s8, 0x6666
    li s9, 0x6666
    li s10, 0x6666
    li s11, 0x6666
    li t3, 0x6666
    li t4, 0x6666
    li t5, 0x6666
    li t6, 0x6666
.endm

/* Load one 31-qword evidence entry into x1...x31 except sp, which is the
   constant user stack base. t6 is the scratch base and takes its evidence
   value last. */
.macro LOAD_EVIDENCE entry
    la t6, \entry
    ld ra, 0(t6)
    ld gp, 16(t6)
    ld tp, 24(t6)
    ld t0, 32(t6)
    ld t1, 40(t6)
    ld t2, 48(t6)
    ld s0, 56(t6)
    ld s1, 64(t6)
    ld a0, 72(t6)
    ld a1, 80(t6)
    ld a2, 88(t6)
    ld a3, 96(t6)
    ld a4, 104(t6)
    ld a5, 112(t6)
    ld a6, 120(t6)
    ld a7, 128(t6)
    ld s2, 136(t6)
    ld s3, 144(t6)
    ld s4, 152(t6)
    ld s5, 160(t6)
    ld s6, 168(t6)
    ld s7, 176(t6)
    ld s8, 184(t6)
    ld s9, 192(t6)
    ld s10, 200(t6)
    ld s11, 208(t6)
    ld t3, 216(t6)
    ld t4, 224(t6)
    ld t5, 232(t6)
    ld t6, 240(t6)
.endm

/* Capture the complete post-ecall integer image above the user stack
   pointer. sp itself is the storage base; the stores do not modify it. */
.macro CAPTURE_IMAGE
    sd ra, 0(sp)
    sd sp, 8(sp)
    sd gp, 16(sp)
    sd tp, 24(sp)
    sd t0, 32(sp)
    sd t1, 40(sp)
    sd t2, 48(sp)
    sd s0, 56(sp)
    sd s1, 64(sp)
    sd a0, 72(sp)
    sd a1, 80(sp)
    sd a2, 88(sp)
    sd a3, 96(sp)
    sd a4, 104(sp)
    sd a5, 112(sp)
    sd a6, 120(sp)
    sd a7, 128(sp)
    sd s2, 136(sp)
    sd s3, 144(sp)
    sd s4, 152(sp)
    sd s5, 160(sp)
    sd s6, 168(sp)
    sd s7, 176(sp)
    sd s8, 184(sp)
    sd s9, 192(sp)
    sd s10, 200(sp)
    sd s11, 208(sp)
    sd t3, 216(sp)
    sd t4, 224(sp)
    sd t5, 232(sp)
    sd t6, 240(sp)
.endm

/* Verify the captured image against its evidence entry in every slot but
   a0...a3, which must carry the composition's four result words. The scratch
   clobber is harmless: the next call reloads the complete file from its own
   entry. */
.macro VERIFY_IMAGE entry
    la t0, \entry
    li t1, 0
    li t2, 248
1:
    li t3, 72
    beq t1, t3, 2f
    li t3, 80
    beq t1, t3, 2f
    li t3, 88
    beq t1, t3, 2f
    li t3, 96
    beq t1, t3, 2f
    add t3, t0, t1
    ld t4, 0(t3)
    add t3, sp, t1
    ld t5, 0(t3)
    bne t4, t5, user_verify_failed
2:
    addi t1, t1, 8
    bne t1, t2, 1b
    la t3, expected_results
    ld t4, 72(sp)
    ld t5, 0(t3)
    bne t4, t5, user_verify_failed
    ld t4, 80(sp)
    ld t5, 8(t3)
    bne t4, t5, user_verify_failed
    ld t4, 88(sp)
    ld t5, 16(t3)
    bne t4, t5, user_verify_failed
    ld t4, 96(sp)
    ld t5, 24(t3)
    bne t4, t5, user_verify_failed
.endm

/* The successful fold the composition performs, computed user-side from
   the same evidence words so no varying expectation is ever copied by hand. */
.macro EXPECT_FOLD entry
    la t6, \entry
    ld t0, 72(t6)
    ld t1, 80(t6)
    add t0, t0, t1
    ld t1, 88(t6)
    add t0, t0, t1
    ld t1, 96(t6)
    add t0, t0, t1
    ld t1, 104(t6)
    add t0, t0, t1
    ld t1, 112(t6)
    add t0, t0, t1
    ld t1, 120(t6)
    add t0, t0, t1
    li t1, PROBE_FOLD_BIAS
    add t0, t0, t1
    la t6, expected_results
    sd zero, 0(t6)
    li t1, PROBE_FOLD_DETAIL
    sd t1, 8(t6)
    sd t0, 16(t6)
    not t0, t0
    sd t0, 24(t6)
.endm

.macro EXPECT_COMPLEMENT entry
    la t6, \entry
    ld t0, 72(t6)
    not t0, t0
    ld t1, 80(t6)
    not t1, t1
    la t6, expected_results
    sd zero, 0(t6)
    li t2, PROBE_COMPLEMENT_DETAIL
    sd t2, 8(t6)
    sd t0, 16(t6)
    sd t1, 24(t6)
.endm

.macro EXPECT_ERROR
    la t6, error_result_values
    ld t0, 0(t6)
    ld t1, 8(t6)
    ld t2, 16(t6)
    ld t3, 24(t6)
    la t6, expected_results
    sd t0, 0(t6)
    sd t1, 8(t6)
    sd t2, 16(t6)
    sd t3, 24(t6)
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
    /* Publish this hart's control block in the architectural kernel form:
       tp names it while sscratch is zero. */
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

    /* First user entry through the real primitive. .bss has zeroed every
       floating-point, vector-control, scratch and cause field in the frame. */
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

/* User mode. Publish exact nonzero floating-point and vector state once,
 * then cross the system-call boundary four times with a complete integer
 * evidence file per call. fp/vector exactness is sampled after the last
 * call: one broken restore anywhere in the sequence falsifies it. */
.balign 4
user_code:
    /* Distinct nonzero bit patterns in all 32 scalar FP registers, with a
       legal nonzero rounding mode and every accrued exception flag set. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li t0, 0x6200 + \n
    fmv.d.x f\n, t0
.endr
    li t0, 0x7f                     /* RUP plus all accrued flags */
    fscsr t0

    /* Fill the vector file with position-dependent qwords and give the
       vector CSRs exact nonzero legal state, loads before the vstart write
       so the write itself is the surviving architectural fact. */
    csrr t3, vlenb
    slli t2, t3, 5                  /* all 32 registers, in bytes */
    li t1, 0
    li t4, 0x5300
    li t5, 0
1:
    add t3, sp, t1
    add t6, t4, t5
    sd t6, USER_STORE_VECTOR(t3)
    addi t1, t1, 8
    addi t5, t5, 1
    bne t1, t2, 1b
    csrr t3, vlenb
    slli t4, t3, 3                  /* bytes in one eight-register group */
    addi t5, sp, USER_STORE_VECTOR
    vl8re8.v v0, (t5)
    add t5, t5, t4
    vl8re8.v v8, (t5)
    add t5, t5, t4
    vl8re8.v v16, (t5)
    add t5, t5, t4
    vl8re8.v v24, (t5)
    li t0, 1
    li t1, 0xc8                     /* e16/m1, tail and mask agnostic */
    vsetvl x0, t0, t1               /* vl=1, vtype=0xc8 */
    csrw vstart, t0
    li t0, 3                        /* vxrm=1, vxsat=1 */
    csrw vcsr, t0

    /* Call one: the argument fold. */
    EXPECT_FOLD evidence_call0
    LOAD_EVIDENCE evidence_call0
    ecall
    CAPTURE_IMAGE
    VERIFY_IMAGE evidence_call0

    /* Call two: the bitwise complement of a0. */
    EXPECT_COMPLEMENT evidence_call1
    LOAD_EVIDENCE evidence_call1
    ecall
    CAPTURE_IMAGE
    VERIFY_IMAGE evidence_call1

    /* Call three: an unknown selector takes the composition's error path. */
    EXPECT_ERROR
    LOAD_EVIDENCE evidence_call2
    ecall
    CAPTURE_IMAGE
    VERIFY_IMAGE evidence_call2

    /* Call four: the fold again with fresh arguments, proving repetition. */
    EXPECT_FOLD evidence_call3
    LOAD_EVIDENCE evidence_call3
    ecall
    CAPTURE_IMAGE
    VERIFY_IMAGE evidence_call3

    /* Scalar FP state survived every crossing exactly. */
    frcsr t0
    li t1, 0x7f
    bne t0, t1, user_verify_failed
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd f\n, USER_STORE_F0 + 8*\n(sp)
.endr
    li t1, 0
    li t2, 256
2:
    add t3, sp, t1
    ld t4, USER_STORE_F0(t3)
    srli t5, t1, 3
    li t6, 0x6200
    add t5, t5, t6
    bne t4, t5, user_verify_failed
    addi t1, t1, 8
    bne t1, t2, 2b

    /* Vector control state first: the reads do not disturb vstart, while
       the whole-file stores below are vector instructions that would. */
    csrr t0, vcsr
    li t1, 3
    bne t0, t1, user_verify_failed
    csrr t0, vstart
    li t1, 1
    bne t0, t1, user_verify_failed
    csrr t0, vl
    li t1, 1
    bne t0, t1, user_verify_failed
    csrr t0, vtype
    li t1, 0xc8
    bne t0, t1, user_verify_failed

    csrr t0, vlenb
    slli t1, t0, 3
    addi t2, sp, USER_STORE_VECTOR
    vs8r.v v0, (t2)
    add t2, t2, t1
    vs8r.v v8, (t2)
    add t2, t2, t1
    vs8r.v v16, (t2)
    add t2, t2, t1
    vs8r.v v24, (t2)

    csrr t0, vlenb
    slli t2, t0, 5
    li t1, 0
    li t4, 0x5300
    li t5, 0
3:
    add t3, sp, t1
    ld t6, USER_STORE_VECTOR(t3)
    add t0, t4, t5
    bne t6, t0, user_verify_failed
    addi t1, t1, 8
    addi t5, t5, 1
    bne t1, t2, 3b

    li a7, USER_PASS_CALL
    ecall

user_verify_failed:
    li a7, USER_FAIL_CALL
    ecall
0:  j 0b

/* Composition-owned dispatch. Every measured call validates the complete
 * trap facts and the full integer capture against the same evidence entry
 * the user loaded, then answers through frame a0, advances sepc once as a
 * syscall completion must, and destroys every kernel register the restore
 * path is responsible for reloading. */
.balign 4
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    lpad 0
    addi sp, sp, -16
    sd ra, 8(sp)

    ld t0, FRAME_SCAUSE(a0)
    li t1, 8                        /* environment call from U-mode */
    bne t0, t1, fail
    ld t0, FRAME_STVAL(a0)
    bnez t0, fail
    ld t0, FRAME_FROM_USER(a0)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_SSTATUS(a0)
    andi t1, t0, 0x100              /* SPP: previous privilege user */
    bnez t1, fail
    li t1, SSTATUS_FS_VS_DIRTY
    and t2, t0, t1                  /* the user instructions dirtied FS/VS */
    bne t2, t1, fail
    andi t1, t0, SSTATUS_SPIE       /* initial SPIE survived into the trap */
    beqz t1, fail
    csrr t0, sscratch
    bnez t0, fail
    la t0, percpu
    bne tp, t0, fail
    addi t0, sp, 16                 /* dispatch borrowed one call frame */
    bne t0, a0, fail
    addi t0, a0, FRAME_ALLOC
    la t1, exception_stack_top
    bne t0, t1, fail
    ld t0, PERCPU_EXCEPTION_NESTING(tp)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_USER_SSP(a0)
    la t1, user_shadow_stack_top
    bne t0, t1, fail

    ld t0, FRAME_A7(a0)
    li t1, USER_PASS_CALL
    beq t0, t1, outcome_pass
    li t1, USER_FAIL_CALL
    beq t0, t1, outcome_failed

    /* A measured call: the frame's first 31 qwords are exactly the evidence
       entry for this call index, in register order, before any answer is
       written. Four entries exist; a fifth measured call never should. */
    la t3, call_count
    ld t4, 0(t3)
    li t5, 4
    bgeu t4, t5, fail
    addi t5, t4, 1
    sd t5, 0(t3)
    li t5, 248
    mul t4, t4, t5
    la t3, evidence_table
    add t3, t3, t4
    li t1, 0
    li t2, 248
1:
    add t4, a0, t1
    ld t5, 0(t4)
    add t4, t3, t1
    ld t6, 0(t4)
    bne t5, t6, fail
    addi t1, t1, 8
    bne t1, t2, 1b

    /* Answer through frame a0...a3 by selector. */
    ld t0, FRAME_A7(a0)
    li t1, PROBE_CALL_FOLD
    beq t0, t1, answer_fold
    li t1, PROBE_CALL_COMPLEMENT
    beq t0, t1, answer_complement

    /* Unknown selectors take the composition's four-word error answer. */
    la t1, error_result_values
    ld t0, 0(t1)
    sd t0, FRAME_A0(a0)
    ld t0, 8(t1)
    sd t0, FRAME_A1(a0)
    ld t0, 16(t1)
    sd t0, FRAME_A2(a0)
    ld t0, 24(t1)
    sd t0, FRAME_A3(a0)
    j complete_call

.balign 4
answer_fold:
    ld t0, FRAME_A0(a0)
    ld t1, FRAME_A1(a0)
    add t0, t0, t1
    ld t1, FRAME_A2(a0)
    add t0, t0, t1
    ld t1, FRAME_A3(a0)
    add t0, t0, t1
    ld t1, FRAME_A4(a0)
    add t0, t0, t1
    ld t1, FRAME_A5(a0)
    add t0, t0, t1
    ld t1, FRAME_A6(a0)
    add t0, t0, t1
    li t1, PROBE_FOLD_BIAS
    add t0, t0, t1
    sd zero, FRAME_A0(a0)
    li t1, PROBE_FOLD_DETAIL
    sd t1, FRAME_A1(a0)
    sd t0, FRAME_A2(a0)
    not t0, t0
    sd t0, FRAME_A3(a0)
    j complete_call

.balign 4
answer_complement:
    ld t0, FRAME_A0(a0)
    not t0, t0
    ld t1, FRAME_A1(a0)
    not t1, t1
    sd zero, FRAME_A0(a0)
    li t2, PROBE_COMPLEMENT_DETAIL
    sd t2, FRAME_A1(a0)
    sd t0, FRAME_A2(a0)
    sd t1, FRAME_A3(a0)

.balign 4
complete_call:
    ld t0, FRAME_SEPC(a0)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(a0)
    CLOBBER_KERNEL_REGISTERS
    /* Scalar FP state belongs to the trap frame: destroy the live kernel-side
       registers and control state too, so every user round trip proves the
       restore rather than mere nonuse. Vector state is live ordinary state
       on rv64 and is covered by exact preservation across all four calls. */
    li t0, 0x7700
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\n, t0
.endr
    li t0, 0x40                     /* RDN, no accrued flags */
    fscsr t0
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* The outcome ecall carries only the verification verdict; the run ends
   here rather than returning into code after the report. */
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
pass_message: .asciz "RV64-SYSCALL-ENTRY-EXACT\n"
failure_message: .asciz "RV64-SYSCALL-ENTRY-FAIL user state or result\n"
trap_fail_message: .asciz "RV64-SYSCALL-ENTRY-FAIL trap frame\n"

/* The composition's fixed four-word error answer for a selector it does
   not know: status, detail and both value words. */
.balign 8
error_result_values:
    .quad 0x0badc0de0badc0de
    .quad 0x0badde7a11
    .quad 0x0badc0de0001
    .quad 0x0badc0de0002

/* Four evidence entries in register order ra, sp, gp, tp, t0...t2, s0, s1,
   a0...a7, s2...s11, t3...t6. sp is the constant user base; a7 carries each
   call's selector; every other slot is distinct nonzero evidence. Both the
   kernel capture validation and the user restore validation read these same
   words, so the input and the expectation can never drift apart. */
.balign 8
evidence_table:
evidence_call0:
    .quad EBASE + 0x001             /* ra */
    .quad user_stack_top - 8192     /* sp */
    .quad EBASE + 0x003             /* gp */
    .quad EBASE + 0x004             /* tp */
    .quad EBASE + 0x005, EBASE + 0x006, EBASE + 0x007
    .quad EBASE + 0x008, EBASE + 0x009
    .quad EBASE + 0x00a, EBASE + 0x00b, EBASE + 0x00c, EBASE + 0x00d
    .quad EBASE + 0x00e, EBASE + 0x00f, EBASE + 0x010
    .quad PROBE_CALL_FOLD           /* a7 */
    .quad EBASE + 0x012, EBASE + 0x013, EBASE + 0x014, EBASE + 0x015
    .quad EBASE + 0x016, EBASE + 0x017, EBASE + 0x018, EBASE + 0x019
    .quad EBASE + 0x01a, EBASE + 0x01b
    .quad EBASE + 0x01c, EBASE + 0x01d, EBASE + 0x01e, EBASE + 0x01f
evidence_call1:
    .quad EBASE + 0x101
    .quad user_stack_top - 8192
    .quad EBASE + 0x103
    .quad EBASE + 0x104
    .quad EBASE + 0x105, EBASE + 0x106, EBASE + 0x107
    .quad EBASE + 0x108, EBASE + 0x109
    .quad EBASE + 0x10a, EBASE + 0x10b, EBASE + 0x10c, EBASE + 0x10d
    .quad EBASE + 0x10e, EBASE + 0x10f, EBASE + 0x110
    .quad PROBE_CALL_COMPLEMENT
    .quad EBASE + 0x112, EBASE + 0x113, EBASE + 0x114, EBASE + 0x115
    .quad EBASE + 0x116, EBASE + 0x117, EBASE + 0x118, EBASE + 0x119
    .quad EBASE + 0x11a, EBASE + 0x11b
    .quad EBASE + 0x11c, EBASE + 0x11d, EBASE + 0x11e, EBASE + 0x11f
evidence_call2:
    .quad EBASE + 0x201
    .quad user_stack_top - 8192
    .quad EBASE + 0x203
    .quad EBASE + 0x204
    .quad EBASE + 0x205, EBASE + 0x206, EBASE + 0x207
    .quad EBASE + 0x208, EBASE + 0x209
    .quad EBASE + 0x20a, EBASE + 0x20b, EBASE + 0x20c, EBASE + 0x20d
    .quad EBASE + 0x20e, EBASE + 0x20f, EBASE + 0x210
    .quad PROBE_CALL_UNKNOWN
    .quad EBASE + 0x212, EBASE + 0x213, EBASE + 0x214, EBASE + 0x215
    .quad EBASE + 0x216, EBASE + 0x217, EBASE + 0x218, EBASE + 0x219
    .quad EBASE + 0x21a, EBASE + 0x21b
    .quad EBASE + 0x21c, EBASE + 0x21d, EBASE + 0x21e, EBASE + 0x21f
evidence_call3:
    .quad EBASE + 0x301
    .quad user_stack_top - 8192
    .quad EBASE + 0x303
    .quad EBASE + 0x304
    .quad EBASE + 0x305, EBASE + 0x306, EBASE + 0x307
    .quad EBASE + 0x308, EBASE + 0x309
    .quad EBASE + 0x30a, EBASE + 0x30b, EBASE + 0x30c, EBASE + 0x30d
    .quad EBASE + 0x30e, EBASE + 0x30f, EBASE + 0x310
    .quad PROBE_CALL_FOLD
    .quad EBASE + 0x312, EBASE + 0x313, EBASE + 0x314, EBASE + 0x315
    .quad EBASE + 0x316, EBASE + 0x317, EBASE + 0x318, EBASE + 0x319
    .quad EBASE + 0x31a, EBASE + 0x31b
    .quad EBASE + 0x31c, EBASE + 0x31d, EBASE + 0x31e, EBASE + 0x31f

boot_block: .quad 0x5442494254424954

.section .data,"aw",@progbits
.balign 8
call_count: .quad 0
expected_results: .quad 0, 0, 0, 0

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
