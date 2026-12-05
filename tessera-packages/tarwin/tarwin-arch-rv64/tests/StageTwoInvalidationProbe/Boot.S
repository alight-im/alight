/* Bare-metal execution probe for rv64 guest-physical invalidation.
 *
 * QEMU/OpenSBI enters in HS-mode. The probe installs a real Sv48x4 stage-two
 * shape in VMID 3: the guest's 2...3 GiB block is identity-mapped for its
 * code, while one 2 MiB guest-physical data block at 4 GiB is backed by a
 * nonidentity host frame. The guest reads the block once, exits, and reads it
 * again after the host replaces the backing frame and executes the real
 * tarwin_rv64_hfence_gvma. The first invalidation names VMID 3; the second
 * uses rs2=x0, the all-VMID broadcast. Passing both reads proves the exact
 * shifted address operand and both x0 register-selection forms that ordinary
 * zero-valued registers cannot express.
 */

.option push
.option arch, +h

.equ STATE_X10, 80
.equ STATE_PC, 256
.equ STATE_HSTATUS, 264
.equ STATE_SSTATUS, 272
.equ STATE_SCAUSE, 280
.equ CSR_HSTATUS, 0x600
.equ CSR_HEDELEG, 0x602
.equ CSR_HIDELEG, 0x603
.equ CSR_HGATP, 0x680
.equ CSR_VSATP, 0x280
.equ HSTATUS_SPV, 1 << 7
.equ HSTATUS_SPVP, 1 << 8
.equ SSTATUS_SPP, 1 << 8

.equ DATA_GPA, 0x100000000
.equ FRAME_A, 0x84000000
.equ FRAME_B, 0x84200000
.equ FRAME_C, 0x84400000
.equ OLD_MAGIC, 0x524f4c44
.equ MIDDLE_MAGIC, 0x4d494444
.equ NEW_MAGIC, 0x4e455756
.equ VMID, 3
/* V, R, W, X, U, A and D. G-stage accesses are checked as U-mode accesses;
   both frames are exactly large-page aligned, so no low PPN bit is set. */
.equ LEAF_FLAGS, 0xdf
.equ DATA_GPA_OPERAND, DATA_GPA >> 2
.equ FRAME_A_LEAF, (FRAME_A >> 2) | LEAF_FLAGS
.equ FRAME_B_LEAF, (FRAME_B >> 2) | LEAF_FLAGS
.equ FRAME_C_LEAF, (FRAME_C >> 2) | LEAF_FLAGS

.macro FAIL_UNLESS_EQ a, b, code
    beq \a, \b, 9f
    li a0, \code
    j fail
9:
.endm

.macro RETARGET_DATA frame_leaf, vmid
    la t0, gstage_level1
    li t1, \frame_leaf
    sd t1, 0(t0)
    fence rw, rw
    li a0, DATA_GPA_OPERAND
    li a1, \vmid
    call tarwin_rv64_hfence_gvma
.endm

.macro RESUME_GUEST
    la a0, state
    ld t0, STATE_PC(a0)
    addi t0, t0, 4
    sd t0, STATE_PC(a0)
    call tarwin_rv64_guest_run
    la a0, state
    ld t0, STATE_SCAUSE(a0)
    li t1, 10                          /* environment call from VS-mode */
    FAIL_UNLESS_EQ t0, t1, 30
.endm

.section .text.boot,"ax",@progbits
.globl _start
_start:
    la sp, stack_top
    la tp, per_cpu
    la t0, host_trap
    csrw stvec, t0
    csrw sscratch, zero
    csrw sie, zero
    csrci sstatus, 2

    /* Frame contents are host-physical memory. The guest never sees these
       addresses except through its stage-two data mapping. */
    li t0, FRAME_A
    li t1, OLD_MAGIC
    sd t1, 0(t0)
    li t0, FRAME_B
    li t1, MIDDLE_MAGIC
    sd t1, 0(t0)
    li t0, FRAME_C
    li t1, NEW_MAGIC
    sd t1, 0(t0)

    /* Sv48x4: an eleven-bit root index, then three nine-bit levels. The
       guest's 2...3 GiB code block is level2[2], an identity 1 GiB leaf.
       The data block at 4 GiB is under level2[4], level1[0]. */
    la t0, gstage_level2
    srli t1, t0, 2
    ori t1, t1, 1
    la t2, gstage_root
    sd t1, 0(t2)
    li t1, (0x80000000 >> 2) | LEAF_FLAGS
    sd t1, 16(t0)
    la t2, gstage_level1
    srli t2, t2, 2
    ori t2, t2, 1
    sd t2, 32(t0)
    la t0, gstage_level1
    li t1, FRAME_A_LEAF
    sd t1, 0(t0)

    /* hgatp: mode Sv48x4 (9), VMID 3, root PPN. Bare guest stage one and no
       delegation: every guest exception or host interrupt ends the run. */
    la t0, gstage_root
    srli t0, t0, 12
    li t1, 9
    slli t1, t1, 60
    or t0, t0, t1
    li t1, VMID
    slli t1, t1, 44
    or t0, t0, t1
    csrw CSR_HGATP, t0
    csrw CSR_VSATP, zero
    csrw CSR_HEDELEG, zero
    csrw CSR_HIDELEG, zero

    la a0, state
    la t0, guest
    sd t0, STATE_PC(a0)
    li t0, HSTATUS_SPV | HSTATUS_SPVP
    sd t0, STATE_HSTATUS(a0)
    li t0, SSTATUS_SPP
    sd t0, STATE_SSTATUS(a0)

    /* Read the initial backing and leave the translation cached in the
       guest. */
    call tarwin_rv64_guest_run
    la a0, state
    ld t0, STATE_SCAUSE(a0)
    li t1, 10
    FAIL_UNLESS_EQ t0, t1, 10
    ld t0, STATE_X10(a0)
    li t1, OLD_MAGIC
    FAIL_UNLESS_EQ t0, t1, 11

    /* Retarget through a specific nonzero VMID. */
    RETARGET_DATA FRAME_B_LEAF, VMID
    RESUME_GUEST
    ld t0, STATE_X10(a0)
    li t1, MIDDLE_MAGIC
    FAIL_UNLESS_EQ t0, t1, 12

    /* Now use the all-VMID broadcast. If rs2=a1 with a1 merely holding zero
       were executed, VMID 3 would keep its stale translation and this read
       would still see the middle frame. */
    RETARGET_DATA FRAME_C_LEAF, 0
    RESUME_GUEST
    ld t0, STATE_X10(a0)
    li t1, NEW_MAGIC
    FAIL_UNLESS_EQ t0, t1, 13

    la a0, pass_message
    call write_uart
    j shutdown

/* The VS-mode guest: report every load in a0 and exit after it. */
.balign 4
guest:
    li t0, DATA_GPA
    ld a0, 0(t0)
    ecall
    ld a0, 0(t0)
    ecall
    ld a0, 0(t0)
    ecall
0:  j 0b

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
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j host_trap

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-STAGE-TWO-INVALIDATION-EXACT\n"
failure_message: .asciz "RV64-STAGE-TWO-INVALIDATION-FAILED check "
trap_message: .asciz "RV64-STAGE-TWO-INVALIDATION-FAILED unexpected trap\n"
newline: .asciz "\n"

.section .bss,"aw",@nobits
.balign 16
state: .zero 39 * 8
per_cpu: .zero 96
decimal: .zero 24
decimal_end: .zero 8
.balign 16384
gstage_root: .zero 16384
.balign 4096
gstage_level2: .zero 4096
gstage_level1: .zero 4096
.balign 16
stack: .zero 16384
stack_top:

.option pop
