/* Bare-metal execution probe for first rv64 user entry and syscall return.
 *
 * The measured objects are the real tarwin_rv64_sret_frame and
 * tarwin_rv64_trap_entry paths in Entry.S. The harness enters one complete
 * user frame, makes an ecall with a distinct value in every integer and
 * floating-point register, exact FP control state, the vector CSRs and every
 * vector register. It validates the supervisor frame and per-CPU transition
 * exactly, clobbers the kernel-side integer and scalar FP state before
 * returning, and then verifies in user mode that the complete ordinary
 * execution state and the program counter resume exactly. Firmware.S supplies only the platform's
 * machine-mode boundary.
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
.equ USER_PASS_CALL, 0x5454
.equ USER_FAIL_CALL, 0x5555
.equ USER_ENABLE_PMM_CALL, 0x5656
.equ POINTER_MASK_FAULT_MAGIC, 0x504d5f4641554c54

/* RvInitialState's first-entry sstatus: user mode, SPIE set, FS/VS Initial,
   UXL64. Executing the FP and vector instructions below must dirty both
   state fields before the syscall trap frame is sampled. */
.equ USER_INITIAL_SSTATUS, 0x200002220
.equ SSTATUS_FS_VS_DIRTY, 0x6600
.equ SSTATUS_SPIE, 0x20
.equ USER_STORE_FCSR, 248
.equ USER_STORE_F0, 256
.equ USER_STORE_VCSR, 512
.equ USER_STORE_VSTART, 520
.equ USER_STORE_VL, 528
.equ USER_STORE_VTYPE, 536
.equ USER_STORE_VECTOR, 576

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
    /* Firmware deliberately handed this hart over with senvcfg.PMM enabled,
       which its machine-mode readback evidence must confirm. Otherwise a hart
       whose WARL field was always zero would make the architectural tagged-
       access proof vacuous. The architecture entry must have forced and
       proven the disabled state before running this composition: firmware
       state is not an application policy. Later in the probe composition
       explicitly publishes PMLEN=7 and user mode proves the active ignore
       transformation, so neither half of the Supm contract is vacuous. */
    li t1, 0x300000000
    la t2, firmware_pmm_state
    ld t3, 0(t2)
    bne t3, t1, fail
    csrr t0, senvcfg
    and t0, t0, t1
    bnez t0, fail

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

/* User mode. First prove the initial zero FP/vector state without changing
 * it: the frame carries zero FP state and the entry primitive initializes the
 * vector file and vector CSRs itself. Then fill every piece of ordinary
 * execution state with distinct nonzero evidence, syscall, and capture that
 * state before using any register as scratch. sp itself is the storage base;
 * the stores do not modify it. */
.balign 4
user_code:
    frcsr t0
    bnez t0, user_verify_failed
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t0, f\n
    bnez t0, user_verify_failed
.endr
    csrr t0, vstart
    bnez t0, user_verify_failed
    csrr t0, vcsr
    bnez t0, user_verify_failed
    csrr t0, vl
    bnez t0, user_verify_failed
    csrr t0, vtype
    bnez t0, user_verify_failed

    /* Store the four architectural eight-register groups and prove every
       vector byte zero. vlenb is bytes in one register, so 32 registers are
       32 * vlenb bytes. Whole-register stores do not depend on vl/vtype. */
    csrr t3, vlenb
    slli t4, t3, 3                  /* bytes in one eight-register group */
    addi t5, sp, USER_STORE_VECTOR
    vs8r.v v0, (t5)
    add t5, t5, t4
    vs8r.v v8, (t5)
    add t5, t5, t4
    vs8r.v v16, (t5)
    add t5, t5, t4
    vs8r.v v24, (t5)
    slli t2, t3, 5                  /* all 32 registers, in bytes */
    li t1, 0
1:
    add t3, sp, t1
    ld t4, USER_STORE_VECTOR(t3)
    bnez t4, user_verify_failed
    addi t1, t1, 8
    bne t1, t2, 1b

    /* Fill the same vector-file image with position-dependent qwords, load
       it into v0...v31 and give the vector CSRs exact nonzero legal state. */
    li t1, 0
    li t4, 0x5300
    li t5, 0
2:
    add t3, sp, t1
    add t6, t4, t5
    sd t6, USER_STORE_VECTOR(t3)
    addi t1, t1, 8
    addi t5, t5, 1
    bne t1, t2, 2b
    csrr t3, vlenb
    slli t4, t3, 3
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

    li ra, 0x1101
    li gp, 0x1103
    li t0, 0x1105
    li t1, 0x1106
    li t2, 0x1107
    li s0, 0x1108
    li s1, 0x1109
    li a0, 0x110a
    li a1, 0x110b
    li a2, 0x110c
    li a3, 0x110d
    li a4, 0x110e
    li a5, 0x110f
    li a6, 0x1110
    li a7, 0x1111
    li s2, 0x1112
    li s3, 0x1113
    li s4, 0x1114
    li s5, 0x1115
    li s6, 0x1116
    li s7, 0x1117
    li s8, 0x1118
    li s9, 0x1119
    li s10, 0x111a
    li s11, 0x111b
    li t3, 0x111c
    li t4, 0x111d
    li t5, 0x111e
    li t6, 0x111f
user_first_ecall:
    ecall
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
    bne t4, t5, user_verify_failed
    addi t1, t1, 8
    bne t1, t2, 1b

    ld t0, USER_STORE_FCSR(sp)
    li t1, 0x7f
    bne t0, t1, user_verify_failed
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

    ld t0, USER_STORE_VCSR(sp)
    li t1, 3
    bne t0, t1, user_verify_failed
    ld t0, USER_STORE_VSTART(sp)
    li t1, 1
    bne t0, t1, user_verify_failed
    ld t0, USER_STORE_VL(sp)
    li t1, 1
    bne t0, t1, user_verify_failed
    ld t0, USER_STORE_VTYPE(sp)
    li t1, 0xc8
    bne t0, t1, user_verify_failed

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

    /* Architectural behavior, not merely the control bit: with pointer
       masking disabled the high-bit-tagged form of this valid user address
       is invalid and the load faults. Firmware enabled the widest masking
       before entry; had the kernel left it active, the ignore transformation
       would zero the tag and this load would succeed instead. The trap
       composition below recognizes exactly this instruction, completes it
       once and records the architectural fault evidence. */
    li t0, 0x1999
    sd t0, USER_STORE_FCSR(sp)
    li t1, 1
    slli t1, t1, 57                 /* inside the seven-bit ignore field */
    add t2, sp, t1
.balign 4
user_tagged_load:
    ld t3, USER_STORE_FCSR(t2)
    la t0, pointer_mask_faulted
    ld t1, 0(t0)
    li t2, POINTER_MASK_FAULT_MAGIC
    bne t1, t2, user_verify_failed

    /* Ask composition to publish the RVA23 mandatory PMLEN=7 user mode
       through the architecture's exact senvcfg read/modify/write/readback
       primitive. After the return edge, the same tagged address must resolve
       to the same object and produce the stored value, proving active user
       pointer masking rather than only proving the secure disabled reset. */
    li a7, USER_ENABLE_PMM_CALL
    ecall
    li t1, 1
    slli t1, t1, 57
    add t2, sp, t1
    ld t3, USER_STORE_FCSR(t2)
    li t0, 0x1999
    bne t3, t0, user_verify_failed

    li a7, USER_PASS_CALL
    ecall

user_verify_failed:
    li a7, USER_FAIL_CALL
    ecall
0:  j 0b

/* Composition-owned dispatch. The first call is the measured syscall. Check
 * the whole frame, trap facts, exception-stack switch and kernel tp/sscratch
 * invariant, advance sepc once as a syscall completion must, and then destroy
 * every kernel register the restore path is responsible for reloading. */
.balign 4
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    lpad 0
    addi sp, sp, -16
    sd ra, 8(sp)

    ld t0, FRAME_SCAUSE(a0)
    li t1, 5                        /* load access fault: tagged physical address */
    beq t0, t1, pointer_mask_fault
    li t1, 13                       /* load page fault where translation is active */
    beq t0, t1, pointer_mask_fault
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

    la t3, call_count
    ld t4, 0(t3)
    addi t5, t4, 1
    sd t5, 0(t3)
    bnez t4, nonfirst_call

    ld t0, FRAME_SEPC(a0)
    la t1, user_first_ecall
    bne t0, t1, fail

    /* On the first call, the frame's first 31 qwords are exactly the user
       x1...x31 image in register order. */
    la t0, expected_user_registers
    li t1, 0
    li t2, 248
1:
    add t3, a0, t1
    ld t4, 0(t3)
    add t3, t0, t1
    ld t5, 0(t3)
    bne t4, t5, fail
    addi t1, t1, 8
    bne t1, t2, 1b

    ld t0, FRAME_SEPC(a0)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(a0)
    CLOBBER_KERNEL_REGISTERS
    /* Scalar FP state belongs to the trap frame: destroy the live kernel-side
       registers and control state too, so the user round trip proves the
       restore rather than mere nonuse. Vector state is deliberately live
       ordinary state in this primitive and is covered by exact preservation. */
    li t0, 0x7700
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\n, t0
.endr
    li t0, 0x40                     /* RDN, no accrued flags */
    fscsr t0
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* The tagged load is architectural evidence only when it traps exactly
 * once, in user mode, at its labeled instruction after the measured syscall.
 * Advancing four bytes completes the fixed-length uncompressed load; had
 * pointer masking remained enabled the instruction would not have trapped at
 * all, so user mode would find no marker and report failure. */
.balign 4
pointer_mask_fault:
    ld t0, FRAME_FROM_USER(a0)
    li t1, 1
    bne t0, t1, fail
    ld t0, FRAME_SSTATUS(a0)
    andi t1, t0, 0x100
    bnez t1, fail
    ld t0, FRAME_SEPC(a0)
    la t1, user_tagged_load
    bne t0, t1, fail
    la t2, call_count
    ld t3, 0(t2)
    li t4, 1
    bne t3, t4, fail
    la t2, pointer_mask_faulted
    ld t3, 0(t2)
    bnez t3, fail
    li t3, POINTER_MASK_FAULT_MAGIC
    sd t3, 0(t2)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(a0)
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* The second user ecall publishes PMLEN=7 through the exact architecture
 * primitive and returns to user mode. The third carries only the verification
 * verdict; the run ends there rather than returning into code after the
 * outcome report. */
.balign 4
nonfirst_call:
    li t1, 1
    beq t4, t1, enable_pointer_mask
    j outcome_call

.balign 4
enable_pointer_mask:
    ld t0, FRAME_A7(a0)
    li t1, USER_ENABLE_PMM_CALL
    bne t0, t1, fail
    mv s0, a0                       /* CSR results use a0; keep the frame base */
    call tarwin_rv64_read_senvcfg
    li t1, 0x300000000
    not t2, t1
    and a0, a0, t2
    li t2, 0x200000000              /* PMM=10: PMLEN=7 */
    or a0, a0, t2
    call tarwin_rv64_write_senvcfg
    call tarwin_rv64_read_senvcfg
    li t1, 0x300000000
    and t0, a0, t1
    li t1, 0x200000000
    bne t0, t1, fail
    ld t0, FRAME_SEPC(s0)
    addi t0, t0, 4
    sd t0, FRAME_SEPC(s0)
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

.balign 4
outcome_call:
    ld t0, FRAME_A7(a0)
    li t1, USER_PASS_CALL
    beq t0, t1, outcome_pass
    li t1, USER_FAIL_CALL
    beq t0, t1, outcome_failed
    j fail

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
pass_message: .asciz "RV64-USER-MODE-ENTRY-SYSCALL-EXACT\n"
failure_message: .asciz "RV64-USER-MODE-ENTRY-FAIL user-register round trip\n"
trap_fail_message: .asciz "RV64-USER-MODE-ENTRY-FAIL trap frame\n"

.balign 8
expected_user_registers:
    .quad 0x1101                    /* ra */
    .quad user_stack_top - 8192     /* sp */
    .quad 0x1103                    /* gp */
    .quad 0x1104                    /* tp */
    .quad 0x1105, 0x1106, 0x1107    /* t0...t2 */
    .quad 0x1108, 0x1109            /* s0...s1 */
    .quad 0x110a, 0x110b, 0x110c, 0x110d, 0x110e, 0x110f, 0x1110, 0x1111
    .quad 0x1112, 0x1113, 0x1114, 0x1115, 0x1116, 0x1117
    .quad 0x1118, 0x1119, 0x111a, 0x111b
    .quad 0x111c, 0x111d, 0x111e, 0x111f
boot_block: .quad 0x5442494254424954

.section .data,"aw",@progbits
.balign 8
call_count: .quad 0
pointer_mask_faulted: .quad 0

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
