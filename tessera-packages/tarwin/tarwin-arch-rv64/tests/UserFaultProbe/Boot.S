/* Bare-metal execution probe for rv64 user exception entry and return.
 *
 * The measured objects are the real tarwin_rv64_sret_frame and
 * tarwin_rv64_trap_entry paths in Entry.S. The harness enters one complete
 * user frame. That thread raises seven resumable architectural faults in
 * order: illegal instruction, breakpoint, load access, store access,
 * instruction access, a forward-edge control-flow violation and a backward-edge
 * shadow-stack violation. It then raises a final illegal instruction as
 * completion evidence. Composition-owned dispatch validates each architectural
 * frame, access-fault and software-check stval evidence, the exception-stack
 * transition, scalar FP state and live vector control state. It advances or
 * redirects sepc and, for the deliberately forged backward edge, repairs the
 * frame register whose replacement is the fault under test, destroys the live
 * kernel-side integer and scalar FP state, and returns. User code captures and
 * verifies its complete integer, scalar FP and vector state after every
 * resumption, so reaching the eighth fault is exact evidence that all seven
 * fault round trips preserved or repaired user execution exactly.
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

/* RvInitialState's first-entry sstatus: user mode, SPIE set, FS/VS Initial,
   UXL64. User floating-point and vector instructions dirty both fields before
   the first fault frame is sampled. */
.equ USER_INITIAL_SSTATUS, 0x200002220
.equ SOFTWARE_CHECK, 18
.equ FORWARD_EDGE_CFI, 2
.equ BACKWARD_EDGE_CFI, 3
.equ FORGED_RETURN, 0x52000bad
.equ SPELP, 1 << 23
.equ SSTATUS_FS_VS_DIRTY, 0x6600
.equ SSTATUS_SPIE, 0x20

/* 0x1_00000000 is outside the qemu virt DRAM, platform-bus, flash, PLIC
   and PCI footprints used by this probe, so instruction fetch, load and
   store accesses there are synchronous access faults rather than
   implementation-emulated misaligned accesses. It is also t0's uniform
   sentinel, letting the faulting address itself remain part of the exact
   whole-register round trip. */
.equ BAD_ADDR, 0x100000000

.equ USER_STORE_FCSR, 248
.equ USER_STORE_F0, 256
.equ USER_STORE_VCSR, 512
.equ USER_STORE_VSTART, 520
.equ USER_STORE_VL, 528
.equ USER_STORE_VTYPE, 536
.equ USER_STORE_SCRATCH, 544
.equ USER_STORE_VECTOR, 576

.option arch, +zicfiss, +zicfilp, +v

/* Uniform distinctive values in every integer register whose architectural
 * role permits arbitrary user data. sp and tp keep their fixed user values;
 * t0 is BAD_ADDR. Verification stores the complete image before using scratch
 * registers, so no live register's restoration is hidden by the check. */
.macro LOAD_SENTINELS
    li ra, 0x52000001
    li gp, 0x52000003
    li t0, BAD_ADDR
    li t1, 0x52000006
    li t2, 0x52000007
    li s0, 0x52000008
    li s1, 0x52000009
    li a0, 0x5200000a
    li a1, 0x5200000b
    li a2, 0x5200000c
    li a3, 0x5200000d
    li a4, 0x5200000e
    li a5, 0x5200000f
    li a6, 0x52000010
    li a7, 0x52000011
    li s2, 0x52000012
    li s3, 0x52000013
    li s4, 0x52000014
    li s5, 0x52000015
    li s6, 0x52000016
    li s7, 0x52000017
    li s8, 0x52000018
    li s9, 0x52000019
    li s10, 0x5200001a
    li s11, 0x5200001b
    li t3, 0x5200001c
    li t4, 0x5200001d
    li t5, 0x5200001e
    li t6, 0x5200001f
.endm

/* Capture every user integer register before the first scratch use, then the
 * scalar FP and vector state. Verification intentionally clobbers integer
 * registers afterwards; LOAD_SENTINELS recreates them for the next fault. */
.macro CAPTURE_AND_VERIFY_STATE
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

    frcsr t0
    sd t0, USER_STORE_FCSR(sp)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd f\n, USER_STORE_F0 + 8*\n(sp)
.endr
    csrr t0, vcsr
    sd t0, USER_STORE_VCSR(sp)
    csrr t0, vstart
    sd t0, USER_STORE_VSTART(sp)
    csrr t0, vl
    sd t0, USER_STORE_VL(sp)
    csrr t0, vtype
    sd t0, USER_STORE_VTYPE(sp)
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

    la t0, expected_user_registers
    li t1, 0
    li t2, 248
1:
    add t3, t0, t1
    ld t4, 0(t3)
    add t3, sp, t1
    ld t5, 0(t3)
    bne t4, t5, user_bad
    addi t1, t1, 8
    bne t1, t2, 1b

    ld t0, USER_STORE_FCSR(sp)
    li t1, 0x7f
    bne t0, t1, user_bad
    li t1, 0
    li t2, 256
2:
    add t3, sp, t1
    ld t4, USER_STORE_F0(t3)
    srli t5, t1, 3
    li t6, 0x6200
    add t5, t5, t6
    bne t4, t5, user_bad
    addi t1, t1, 8
    bne t1, t2, 2b

    ld t0, USER_STORE_VCSR(sp)
    li t1, 3
    bne t0, t1, user_bad
    ld t0, USER_STORE_VSTART(sp)
    li t1, 1
    bne t0, t1, user_bad
    ld t0, USER_STORE_VL(sp)
    li t1, 1
    bne t0, t1, user_bad
    ld t0, USER_STORE_VTYPE(sp)
    li t1, 0xc8
    bne t0, t1, user_bad

    csrr t0, vlenb
    slli t2, t0, 5                  /* all 32 vector registers, in bytes */
    li t1, 0
    li t4, 0x5300
    li t5, 0
3:
    add t3, sp, t1
    ld t6, USER_STORE_VECTOR(t3)
    add t0, t4, t5
    bne t6, t0, user_bad
    addi t1, t1, 8
    addi t5, t5, 1
    bne t1, t2, 3b

    /* Observing the vector file with vector instructions can change vstart.
       Re-establish the exact control state the next fault is meant to carry;
       the just-completed comparison remains the evidence for this round trip. */
    li t0, 1
    li t1, 0xc8
    vsetvl x0, t0, t1
    csrw vstart, t0
    li t0, 3
    csrw vcsr, t0
.endm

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

/* User mode. Establish exact nontrivial scalar FP and vector state once;
 * every fault round trip must preserve it. The vector image is position-
 * dependent qwords in all 32 registers, with legal nonzero control state. */
.balign 4
user_code:
    /* Fill the vector backing image with 0x5300 + qword index. */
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

    /* Distinct nonzero bit patterns in all 32 scalar FP registers, with a
       legal nonzero rounding mode and every accrued exception flag set. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li t0, 0x6200 + \n
    fmv.d.x f\n, t0
.endr
    li t0, 0x7f                     /* RUP plus all accrued flags */
    fscsr t0

    /* Fault 1: an illegal 32-bit instruction. */
    LOAD_SENTINELS
fault_illegal_insn:
    .4byte 0xffffffff
after_illegal:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 2: an uncompressed breakpoint. */
    LOAD_SENTINELS
fault_breakpoint_insn:
    .4byte 0x00100073               /* ebreak */
after_breakpoint:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 3: a load from the unmapped sentinel physical address. */
    LOAD_SENTINELS
fault_load_insn:
    ld t1, 0(t0)                    /* never completes; t1 keeps its sentinel */
after_load_fault:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 4: a store to the same unmapped address. */
    LOAD_SENTINELS
fault_store_insn:
    sd t1, 0(t0)
after_store_fault:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 5: instruction fetch from the unmapped address. The link register
       is x0, so even the transfer itself leaves every user register uniform. */
    LOAD_SENTINELS
fault_jump_insn:
    jalr zero, 0(t0)
after_instruction_fault:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 6: an indirect transfer to a valid instruction with no landing
       pad. t1 deliberately carries the target so dispatch can prove both the
       interrupted image and the trap's exact target evidence. */
    LOAD_SENTINELS
    la t1, user_no_landing_pad
    jalr zero, 0(t1)
.balign 4
user_no_landing_pad:
    j user_bad                        /* never executes: the missing pad faults */
after_forward_edge:
    /* Prove the target-bearing t1 itself crossed the boundary before making
       the file uniform for the ordinary whole-state check. */
    sd t2, USER_STORE_SCRATCH(sp)
    la t2, user_no_landing_pad
    bne t1, t2, user_bad
    ld t2, USER_STORE_SCRATCH(sp)
    li t1, 0x52000006
    CAPTURE_AND_VERIFY_STATE

    /* Fault 7: a backward-edge violation. The pushed word is the uniform
       user return address; replacing only ra makes sspopchk refuse the check
       before it pops. Dispatch repairs the frame's ra to the architectural
       value and resumes the same instruction, whose successful pop then
       restores the empty user shadow stack exactly. */
    LOAD_SENTINELS
    sspush ra
    li ra, FORGED_RETURN
backward_shadow_check:
    sspopchk ra
after_backward_edge:
    CAPTURE_AND_VERIFY_STATE

    /* Fault 8: completion evidence. Reaching this exact illegal instruction
       with the uniform register image proves all seven repairs resumed the
       user thread at the intended instruction with its state intact. */
    LOAD_SENTINELS
fault_end_insn:
    .4byte 0xffffffff
0:  j user_bad                      /* dispatch never resumes this frame */

user_bad:
    /* Corrupt one uniform register and fault. Dispatch's exact frame or cause
       validation turns any user-observed mismatch into terminal failure. */
    li a7, 0
    .4byte 0xffffffff
0:  j 0b

/* Composition-owned synchronous dispatch. Every register is restored from the
 * frame after return, so scratch use here cannot affect user state. Validate
 * the frame strictly before making the one architectural repair appropriate
 * to the fault: skip a four-byte synchronous instruction, or redirect the
 * instruction-access fault back to the instruction after the jump. */
.balign 4
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    lpad 0
    addi sp, sp, -16
    sd ra, 8(sp)

    /* A first-level user entry saves its frame at the base of the per-CPU
       exception stack with nesting depth one and sscratch closed. */
    addi t0, sp, 16
    bne t0, a0, fail
    addi t0, a0, FRAME_ALLOC
    la t1, exception_stack_top
    bne t0, t1, fail
    csrr t0, sscratch
    bnez t0, fail
    la t0, percpu
    bne tp, t0, fail
    ld t0, PERCPU_EXCEPTION_NESTING(tp)
    li t1, 1
    bne t0, t1, fail

    ld t0, FRAME_FROM_USER(a0)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_SSTATUS(a0)
    andi t1, t0, 0x100              /* SPP: previous privilege user */
    bnez t1, fail
    li t1, SSTATUS_FS_VS_DIRTY
    and t2, t0, t1                  /* user FP/vector work dirtied both */
    bne t2, t1, fail
    andi t1, t0, SSTATUS_SPIE       /* user interrupt enable survived */
    beqz t1, fail
    ld t0, FRAME_USER_SSP(a0)
    la t1, user_shadow_stack_top
    beq t0, t1, 9f
    addi t1, t1, -8                    /* only the failed backward-edge check */
    bne t0, t1, fail
9:

    /* Strict fault sequence. t4 is the one-based ordinal; t0 its expected
       architectural cause and t1 its expected sepc. */
    la t3, fault_count
    ld t4, 0(t3)
    addi t4, t4, 1
    sd t4, 0(t3)
    li t0, 2                        /* illegal instruction */
    la t1, fault_illegal_insn
    li t2, 1
    beq t4, t2, 10f
    li t0, 3                        /* breakpoint */
    la t1, fault_breakpoint_insn
    li t2, 2
    beq t4, t2, 10f
    li t0, 5                        /* load access fault */
    la t1, fault_load_insn
    li t2, 3
    beq t4, t2, 10f
    li t0, 7                        /* store/AMO access fault */
    la t1, fault_store_insn
    li t2, 4
    beq t4, t2, 10f
    li t0, 1                        /* instruction access fault */
    li t1, BAD_ADDR                 /* sepc is the faulting fetch address */
    li t2, 5
    beq t4, t2, 10f
    li t0, SOFTWARE_CHECK
    la t1, user_no_landing_pad
    li t2, 6
    beq t4, t2, 10f
    li t0, SOFTWARE_CHECK
    la t1, backward_shadow_check
    li t2, 7
    beq t4, t2, 10f
    li t0, 2                        /* final illegal instruction */
    la t1, fault_end_insn
    li t2, 8
    beq t4, t2, 10f
    j fail
10:
    /* The backward-edge frame is the one frame that may carry a nonempty
       user shadow stack: its failed architectural check pops nothing. Every
       other frame must be at the empty initial top. */
    ld t0, FRAME_USER_SSP(a0)
    la t1, user_shadow_stack_top
    li t2, 7
    bne t4, t2, 91f
    addi t1, t1, -8
    bne t0, t1, fail
    j 92f
91: bne t0, t1, fail
92:
    ld t3, FRAME_SCAUSE(a0)
    bne t3, t0, fail
    ld t3, FRAME_SEPC(a0)
    li t2, 7
    bne t4, t2, 93f
    /* QEMU can report the start of the translated block holding sspopchk
       rather than the instruction. Require the report inside the user fault
       sequence here; the repair below resumes the exact architectural check. */
    la t0, user_code
    bltu t3, t0, fail
    la t0, after_backward_edge
    bgeu t3, t0, fail
    j 94f
93: bne t3, t1, fail
94:

    /* Access faults must carry the exact faulting address in stval, and the
       two software checks carry their architectural type. Illegal instructions
       and breakpoints architecturally permit either zero or instruction/address
       evidence there, so this probe does not impose one implementation's choice. */
    li t2, 3
    beq t4, t2, 12f
    li t2, 4
    beq t4, t2, 12f
    li t2, 5
    beq t4, t2, 12f
    li t2, 6
    beq t4, t2, 13f
    li t2, 7
    beq t4, t2, 14f
    j 11f
12: ld t0, FRAME_STVAL(a0)
    li t1, BAD_ADDR
    bne t0, t1, fail
    j 11f
13: ld t0, FRAME_STVAL(a0)
    li t1, FORWARD_EDGE_CFI
    bne t0, t1, fail
    j 11f
14: ld t0, FRAME_STVAL(a0)
    li t1, BACKWARD_EDGE_CFI
    bne t0, t1, fail
11:

    /* The complete interrupted integer image is exactly the uniform user
       image, in architectural x1...x31 order, apart from the deliberate
       evidence input of the two control-flow faults: forward-edge t1 is the
       unprotected target and backward-edge ra is the forged return value. */
    la t0, expected_user_registers
    li t1, 0
    li t2, 248
1:
    li t3, 40                       /* t1 */
    bne t1, t3, 15f
    li t3, 6
    beq t4, t3, 16f
15: bnez t1, 17f                    /* ra is at offset zero */
    li t3, 7
    beq t4, t3, 16f
17: add t3, a0, t1
    ld t5, 0(t3)
    add t3, t0, t1
    ld t6, 0(t3)
    bne t5, t6, fail
16: addi t1, t1, 8
    bne t1, t2, 1b
    li t2, 6
    bne t4, t2, 18f
    ld t5, FRAME_T1(a0)
    la t6, user_no_landing_pad
    bne t5, t6, fail
18: li t2, 7
    bne t4, t2, 19f
    ld t5, FRAME_RA(a0)
    li t6, FORGED_RETURN
    bne t5, t6, fail
19:

    /* Scalar FP control and every scalar FP register are frame state. */
    ld t0, FRAME_FCSR(a0)
    li t1, 0x7f
    bne t0, t1, fail
    li t1, 0
    li t2, 256
2:
    add t3, a0, t1
    ld t5, FRAME_F0(t3)
    srli t6, t1, 3
    li t0, 0x6200
    add t6, t6, t0
    bne t5, t6, fail
    addi t1, t1, 8
    bne t1, t2, 2b

    /* Vector registers are live ordinary state rather than frame state, but
       their control registers must cross exception dispatch unchanged. User
       code validates the complete vector file after each resumption. */
    csrr t0, vcsr
    li t1, 3
    bne t0, t1, fail
    csrr t0, vstart
    li t1, 1
    bne t0, t1, fail
    csrr t0, vl
    li t1, 1
    bne t0, t1, fail
    csrr t0, vtype
    li t1, 0xc8
    bne t0, t1, fail

    /* The eighth frame is terminal success. The validation loops above use
       t4 as scratch, so reload the ordinal the frame sequence itself stored. */
    la t3, fault_count
    ld t4, 0(t3)
    li t2, 8
    beq t4, t2, outcome_pass

    /* Repair resumable frames. Instruction access faults redirect to the
       instruction after the jump. The forward-edge violation did not execute
       its target, so its resume is the next user instruction; SPELP is cleared
       with that redirection because no landing pad is expected there. The
       backward-edge violation re-executes sspopchk after its forged frame ra is
       replaced by the pushed architectural value; every other measured
       instruction is four bytes and resumes immediately after it. */
    li t2, 5
    beq t4, t2, 3f
    li t2, 6
    beq t4, t2, 5f
    li t2, 7
    beq t4, t2, 6f
    ld t0, FRAME_SEPC(a0)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(a0)
    j 4f
3:
    la t0, after_instruction_fault
    sd t0, FRAME_SEPC(a0)
    j 4f
5:
    la t0, after_forward_edge
    sd t0, FRAME_SEPC(a0)
    ld t0, FRAME_SSTATUS(a0)
    li t1, SPELP
    not t1, t1
    and t0, t0, t1
    sd t0, FRAME_SSTATUS(a0)
    j 4f
6:
    la t0, backward_shadow_check
    sd t0, FRAME_SEPC(a0)
    li t0, 0x52000001
    sd t0, FRAME_RA(a0)
4:

    CLOBBER_KERNEL_REGISTERS
    /* Scalar FP state belongs to the trap frame: destroy the live kernel-side
       registers and control state too, so each resumption proves the restore
       rather than mere nonuse. Vector state is deliberately live ordinary
       state and must not be touched. */
    li t0, 0x7700
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\n, t0
.endr
    li t0, 0x40                     /* RDN, no accrued flags */
    fscsr t0
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

.balign 4
outcome_pass:
    la a0, pass_message
    call write_uart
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
    la a0, fail_message
    call write_uart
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
pass_message: .asciz "RV64-USER-FAULT-ROUNDTRIP\n"
fail_message: .asciz "RV64-USER-FAULT-FAIL\n"

.balign 8
expected_user_registers:
    .quad 0x52000001                /* ra */
    .quad user_stack_top - 8192     /* sp */
    .quad 0x52000003                /* gp */
    .quad 0x1104                    /* tp */
    .quad BAD_ADDR                  /* t0: uniform sentinel and access hole */
    .quad 0x52000006, 0x52000007    /* t1...t2 */
    .quad 0x52000008, 0x52000009    /* s0...s1 */
    .quad 0x5200000a, 0x5200000b, 0x5200000c, 0x5200000d
    .quad 0x5200000e, 0x5200000f, 0x52000010, 0x52000011
    .quad 0x52000012, 0x52000013, 0x52000014, 0x52000015
    .quad 0x52000016, 0x52000017
    .quad 0x52000018, 0x52000019, 0x5200001a, 0x5200001b
    .quad 0x5200001c, 0x5200001d, 0x5200001e, 0x5200001f
boot_block: .quad 0x5442494254424954

.section .data,"aw",@progbits
.balign 8
fault_count: .quad 0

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
