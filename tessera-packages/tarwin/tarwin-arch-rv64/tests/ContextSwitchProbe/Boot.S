/* Bare-metal execution probe for the rv64 machine-context object.
 *
 * QEMU/OpenSBI enters in S-mode.  The probe runs the real
 * tarwin_rv64_context_init and tarwin_rv64_context_switch from Entry.S: a
 * new context is entered through the thread entry, and two contexts switch
 * back and forth while each checks that every callee-saved integer
 * register, the stack pointer, fcsr, f0-f31, the vector CSRs, all 32 vector
 * registers and the shadow-stack pointer come back exactly.
 *
 * The emulator this runs on implements neither the ratified vector
 * extension nor Zicfiss, so those instructions raise illegal-instruction
 * exceptions.  The harness's handler (Emulator.swift) decodes each one and
 * performs it against a register file held in emu_state, with VLEN 128; an
 * instruction it does not recognise fails the run.  The integer and
 * floating-point paths execute natively.  UART and the SBI reset call are
 * the harness's reporting path, not kernel functionality.
 */

.equ EMU_VSTART, 0
.equ EMU_VCSR, 8
.equ EMU_SSP, 16
.equ EMU_VL, 24
.equ EMU_VTYPE, 32
.equ EMU_VECTOR, 64               /* 32 registers of 16 bytes */

.equ CONTEXT_S0, 0
.equ CONTEXT_RA, 96
.equ CONTEXT_SP, 104
.equ CONTEXT_FCSR, 112
.equ CONTEXT_SHADOW, 120
.equ CONTEXT_F0, 128
.equ CONTEXT_VTYPE, 384
.equ CONTEXT_VL, 392
.equ CONTEXT_VSTART, 400
.equ CONTEXT_VCSR, 408
.equ CONTEXT_VLENB, 416
.equ CONTEXT_VECTOR, 448

/* Give every piece of switched state a value derived from \base. */
.macro SET_STATE base, rounding, shadow
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    li s\n, \base + \n
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li t0, \base + 100 + \n
    fmv.d.x f\n, t0
.endr
    li t0, \rounding << 5
    fscsr t0
    la t0, emu_state
    li t1, \base + 200
    sd t1, EMU_VSTART(t0)
    li t1, \rounding
    sd t1, EMU_VCSR(t0)
    la t1, \shadow
    sd t1, EMU_SSP(t0)
    li t1, \base + 201
    sd t1, EMU_VL(t0)
    li t1, \base + 202
    sd t1, EMU_VTYPE(t0)
    li t1, \base + 300
    li t2, 64
1:  sd t1, EMU_VECTOR(t0)
    addi t0, t0, 8
    addi t1, t1, 1
    addi t2, t2, -1
    bnez t2, 1b
.endm

.macro CHECK_STATE base, rounding, shadow
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    li t0, \base + \n
    bne s\n, t0, fail
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li t0, \base + 100 + \n
    fmv.x.d t1, f\n
    bne t0, t1, fail
.endr
    frcsr t0
    li t1, \rounding << 5
    bne t0, t1, fail
    la t0, emu_state
    /* vsetvl clears vstart and the context then writes the saved value. */
    ld t1, EMU_VSTART(t0)
    li t2, \base + 200
    bne t1, t2, fail
    ld t1, EMU_VCSR(t0)
    li t2, \rounding
    bne t1, t2, fail
    ld t1, EMU_SSP(t0)
    la t2, \shadow
    bne t1, t2, fail
    ld t1, EMU_VL(t0)
    li t2, \base + 201
    bne t1, t2, fail
    ld t1, EMU_VTYPE(t0)
    li t2, \base + 202
    bne t1, t2, fail
    li t1, \base + 300
    li t2, 64
1:  ld t3, EMU_VECTOR(t0)
    bne t3, t1, fail
    addi t0, t0, 8
    addi t1, t1, 1
    addi t2, t2, -1
    bnez t2, 1b
.endm

.macro SWITCH from, to
    la a0, \from
    la a1, \to
    call tarwin_rv64_context_switch
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trap_vector
    csrw stvec, t0
    li t0, 0x6000                 /* sstatus.FS: the switch moves f0-f31 */
    csrs sstatus, t0
    la sp, boot_stack_top
    mv fp, zero

    /* Dirty the block so the probe sees context_init clear all of it. */
    la t0, context_b
    li t1, -1
    li t2, 120
1:  sd t1, 0(t0)
    addi t0, t0, 8
    addi t2, t2, -1
    bnez t2, 1b

    la a0, context_b
    la a1, b_stack_top
    la a2, thread_b
    li a3, 0x5ca1ab1e
    la a4, b_shadow
    call tarwin_rv64_context_init

    /* The running thread's block is initialised the same way: the switch
       refuses a block that does not record this hart's vector length.  Its
       entry is never used, since the block is only saved into first. */
    la a0, context_a
    la a1, boot_stack_top
    la a2, fail
    li a3, 0
    la a4, a_shadow
    call tarwin_rv64_context_init

    SET_STATE 0x1000, 1, a_shadow
    la t0, saved_sp
    sd sp, 0(t0)
    SWITCH context_a, context_b

    /* Back from B's first run. */
    CHECK_STATE 0x1000, 1, a_shadow
    ld t0, saved_sp
    bne sp, t0, fail
    /* B's block holds what B had when it switched away, at the offsets the
       Swift side's layout names. */
    la t0, context_b
    ld t1, CONTEXT_S0 + 8*11(t0)
    li t2, 0x2000 + 11
    bne t1, t2, fail
    ld t1, CONTEXT_SP(t0)
    la t2, b_stack_top
    bne t1, t2, fail
    ld t1, CONTEXT_FCSR(t0)
    li t2, 2 << 5
    bne t1, t2, fail
    /* The switch pushed B's return address before it saved the pointer. */
    ld t1, CONTEXT_SHADOW(t0)
    la t2, b_shadow_moved - 8
    bne t1, t2, fail
    ld t1, 0(t1)
    la t2, b_first_resume
    bne t1, t2, fail
    ld t1, CONTEXT_F0 + 8*31(t0)
    li t2, 0x2000 + 100 + 31
    bne t1, t2, fail
    ld t1, CONTEXT_VTYPE(t0)
    li t2, 0x2000 + 202
    bne t1, t2, fail
    ld t1, CONTEXT_VL(t0)
    li t2, 0x2000 + 201
    bne t1, t2, fail
    ld t1, CONTEXT_VSTART(t0)
    li t2, 0x2000 + 200
    bne t1, t2, fail
    ld t1, CONTEXT_VCSR(t0)
    li t2, 2
    bne t1, t2, fail
    ld t1, CONTEXT_VLENB(t0)
    li t2, 16
    bne t1, t2, fail
    ld t1, CONTEXT_VECTOR + 8*63(t0)
    li t2, 0x2000 + 300 + 63
    bne t1, t2, fail

    SWITCH context_a, context_b

    /* Back from B's second run: B resumed after its own switch call. */
    CHECK_STATE 0x1000, 1, a_shadow
    ld t0, saved_sp
    bne sp, t0, fail
    ld t0, b_resumed
    li t1, 1
    bne t0, t1, fail

    la a0, pass_message
    call write_uart
    j shutdown

/* The new context's entry: reached through the thread entry with the
   argument in a0, on its own stack, with the prepared shadow pointer and
   every other piece of switched state zero. */
thread_b:
    li t0, 0x5ca1ab1e
    bne a0, t0, fail
    la t0, b_stack_top
    bne sp, t0, fail
.irp n,2,3,4,5,6,7,8,9,10,11
    bnez s\n, fail
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t1, f\n
    bnez t1, fail
.endr
    frcsr t0
    bnez t0, fail
    la t0, emu_state
    ld t1, EMU_VSTART(t0)
    bnez t1, fail
    ld t1, EMU_VCSR(t0)
    bnez t1, fail
    ld t1, EMU_VL(t0)
    bnez t1, fail
    ld t1, EMU_VTYPE(t0)
    bnez t1, fail
    /* The first switch popped the word context_init published. */
    ld t1, EMU_SSP(t0)
    la t2, b_shadow + 8
    bne t1, t2, fail
    li t2, 64
1:  ld t1, EMU_VECTOR(t0)
    bnez t1, fail
    addi t0, t0, 8
    addi t2, t2, -1
    bnez t2, 1b

    SET_STATE 0x2000, 2, b_shadow_moved
    SWITCH context_b, context_a
b_first_resume:
    CHECK_STATE 0x2000, 2, b_shadow_moved
    la t0, b_stack_top
    bne sp, t0, fail
    la t0, b_resumed
    li t1, 1
    sd t1, 0(t0)
    SWITCH context_b, context_a
    j fail                        /* A never resumes B again */

fail:
    la a0, failure_message
    call write_uart
    j shutdown

/* Illegal instructions are the vector and shadow-stack instructions this
   emulator lacks.  Every integer register is saved, the instruction is
   performed against emu_state, and the registers (with any the instruction
   wrote) are restored.  Floating-point state is not touched. */
.balign 4
trap_vector:
    csrw sscratch, sp
    la sp, emulator_stack_top
    addi sp, sp, -256
.irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    sd x\n, 8*\n(sp)
.endr
    csrr t0, sscratch
    sd t0, 8*2(sp)
    sd zero, 0(sp)
    csrr t0, scause
    li t1, 2                      /* illegal instruction */
    bne t0, t1, fail_trap
    mv a0, sp
    csrr a1, sepc
    la a2, emu_state
    call probe_emulate
    beqz a0, fail_trap
    csrr t0, sepc
    addi t0, t0, 4
    csrw sepc, t0
.irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ld x\n, 8*\n(sp)
.endr
    ld sp, 8*2(sp)
    sret

fail_trap:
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
    j fail
/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j fail

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-CONTEXT-SWITCH-EXACT\n"
failure_message: .asciz "RV64-CONTEXT-SWITCH-FAILED\n"
trap_message: .asciz "RV64-CONTEXT-SWITCH-FAILED unexpected trap\n"

.section .bss,"aw",@nobits
.balign 64
context_a: .zero 1024
context_b: .zero 1024
.balign 64
emu_state: .zero 64 + 512
.balign 8
saved_sp: .zero 8
b_resumed: .zero 8
/* Each pointer has room below it for the word the switch pushes. */
    .zero 64
a_shadow: .zero 64
b_shadow: .zero 64
b_shadow_moved: .zero 64
.balign 16
    .zero 16384
boot_stack_top:
    .zero 16384
b_stack_top:
    .zero 16384
emulator_stack_top:
