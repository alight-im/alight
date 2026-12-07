/*
 * Soft-reboot probe, rv64: entry and machine primitives of the old and the
 * new kernel.  The old kernel (PROBE_OLD) is entered by the machine's SBI
 * firmware in S-mode with satp = 0; the new kernel is entered by the
 * reserved trampoline and records the state it was entered in before it
 * changes anything.  The SBI console and reset calls are the harness's
 * reporting path.
 */
.option norelax
#include "../../../trampoline/rv64-predictor.inc"

.section .text.boot,"ax",@progbits
.globl _start
_start:
    /* t2 is the trampoline's one permitted branch-register residue, so use
     * it as the evidence base and record every non-argument register before
     * any is otherwise disturbed. */
    lla t2, probe_evidence_words
    /* t1 is the scratch the instruction counter needs, so its inherited
     * residue is recorded before the sample overwrites the register.  The
     * extra pre-sample store is part of the fixed transfer count Arch.swift
     * subtracts. */
    sd t1, 80(t2)
    rdinstret t1
    sd t1, 384(t2)
    sd ra, 40(t2)
    sd sp, 48(t2)
    sd gp, 56(t2)
    sd tp, 64(t2)
    sd t0, 72(t2)
    sd a2, 88(t2)
    sd a3, 96(t2)
    sd a4, 104(t2)
    sd a5, 112(t2)
    sd a6, 120(t2)
    sd a7, 128(t2)
    sd s0, 136(t2)
    sd s1, 144(t2)
    sd s2, 152(t2)
    sd s3, 160(t2)
    sd s4, 168(t2)
    sd s5, 176(t2)
    sd s6, 184(t2)
    sd s7, 192(t2)
    sd s8, 200(t2)
    sd s9, 208(t2)
    sd s10, 216(t2)
    sd s11, 224(t2)
    sd t3, 232(t2)
    sd t4, 240(t2)
    sd t5, 248(t2)
    sd t6, 256(t2)
    mv t0, t2
    sd a0, 0(t0)
    sd a1, 8(t0)
    csrr t1, satp
    sd t1, 16(t0)
    csrr t1, sstatus
    sd t1, 24(t0)
    /* The environment configuration the entered kernel inherited; bits
     * 33...32 (PMM), 3 (SSE) and 2 (LPE) must be clear after the reserved
     * trampoline, as must sstatus.SUM in the sample above.  The same sample
     * must carry FS and VS Dirty, tarboot's eager vector boot contract. */
    csrr t1, senvcfg
    sd t1, 32(t0)
    /* The hypervisor controls the entered kernel inherited.  These are
     * recorded before stvec or any other kernel state is installed so they
     * are trampoline evidence rather than probe composition. */
    csrr t1, hstatus
    sd t1, 264(t0)
    csrr t1, hgatp
    sd t1, 272(t0)
    csrr t1, hedeleg
    sd t1, 280(t0)
    csrr t1, hideleg
    sd t1, 288(t0)
    csrr t1, hvip
    sd t1, 296(t0)
    csrr t1, hie
    sd t1, 304(t0)
    csrr t1, hcounteren
    sd t1, 312(t0)
    csrr t1, henvcfg
    sd t1, 320(t0)
    csrr t1, hgeie
    sd t1, 328(t0)
    csrr t1, htimedelta
    sd t1, 336(t0)
    /* The trap vector and supervisor interrupt-enable file at the same
     * first instruction.  They are recorded before this image installs its
     * own trap composition below. */
    csrr t1, stvec
    sd t1, 344(t0)
    csrr t1, sie
    sd t1, 352(t0)
    csrr t1, scounteren
    sd t1, 360(t0)
    csrw sie, zero
    lla t1, probe_trap
    csrw stvec, t1
    lla sp, probe_stack_top
    mv fp, zero
    call probe_main
0:  j 0b

.section .text,"ax",@progbits
.macro function name
.balign 4
.globl \name
.type \name,@function
\name:
.endm

/* A trap is never expected. */
function probe_trap
    li a0, 1
    j probe_exit

function probe_putc
    li a7, 1                      /* legacy console putchar */
    ecall
    ret

/* Never returns: SBI system reset, shutdown, reason = status. */
function probe_exit
    snez a1, a0
    li a0, 0
    li a6, 0
    li a7, 0x53525354
    ecall
0:  j 0b

function probe_ticks
    rdtime a0
    ret

function probe_evidence
    lla t0, probe_evidence_words
    slli a0, a0, 3
    add t0, t0, a0
    ld a0, 0(t0)
    ret

.macro address_of name, symbol
function \name
    lla a0, \symbol
    ret
.endm
#ifdef PROBE_OLD
address_of probe_image_start, probe_image_start_symbol
#else
/* kernel.ld asserts _start is 0x4000 above the image's base. */
function probe_image_start
    lla a0, _start
    li t0, 0x4000
    sub a0, a0, t0
    ret
/* The one relocated word: the address the image was relocated to run at. */
function probe_slot
    lla a0, probe_slot_word
    ld a0, 0(a0)
    ret
#endif
address_of probe_image_end, probe_image_end_symbol

/* int64 probe_sbi(extension, function, a, b, c): the value, or -1 on error. */
function probe_sbi
    mv a7, a0
    mv a6, a1
    mv a0, a2
    mv a1, a3
    mv a2, a4
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, -1
    ret

/* Masks every interrupt and returns the state it found: sstatus.SIE in
   bit 1 and sie above it. */
function probe_mask
    csrrci a0, sstatus, 2
    andi a0, a0, 2
    csrrw a1, sie, zero
    slli a1, a1, 2
    or a0, a0, a1
    ret

function probe_unmask
    srli a1, a0, 2
    csrw sie, a1
    andi a0, a0, 2
    csrs sstatus, a0
    ret

#ifdef PROBE_OLD
address_of probe_table, probe_table_page
address_of probe_secondary_entry, probe_secondary
address_of probe_train, probe_train_table

/* void probe_enter_trampoline(entry, block, hart, trampoline, state): enter
 * the copied trampoline with clearable register residue in place. a0 through
 * a2 carry its inputs, a3 carries the nonzero copied entry address, a4
 * carries the machine state page and every other clearable register is
 * poisoned. The wrapper first opens supervisor
 * user-memory access, requests the PMM mode that masks sixteen bits and
 * poisons the hypervisor controls with architecturally writable nonzero
 * state, so the entered kernel's clear or exact-baseline evidence is
 * positive where each WARL field is implemented rather than observation of
 * reset state. Apart from the machine-state evidence words written through
 * a4, it uses no memory and never returns, so poisoning sp cannot
 * corrupt the kernel that made the jump. */
function probe_enter_trampoline
    /* Leave the exact copied instruction count in the machine state page,
     * which neither kernel owns and which therefore survives at the same
     * physical address across the jump. a4 still carries that page; it is
     * left nonzero below as the register's positive residue. */
    lla t0, tarwin_soft_reboot_trampoline
    lla t1, tarwin_soft_reboot_trampoline_end
    sub t0, t1, t0
    srli t0, t0, 2
    sd t0, 56(a4)
    li t0, TARWIN_RV64_SOFT_REBOOT_BRANCH_HISTORY
    sd t0, 112(a4)
    li t0, TARWIN_RV64_SOFT_REBOOT_RETURN_STACK
    sd t0, 120(a4)
    li t1, 0x40000
    csrs sstatus, t1                /* SUM */
    li t1, 0x6600
    csrc sstatus, t1                /* FS/VS off: positive lazy-state residue */
    li t1, 0x300000000
    csrs senvcfg, t1                /* PMM = 11 where implemented */
    li t1, 0x2007010e0             /* VSXL=2 with trap/access/SPV residue */
    csrw hstatus, t1
    li t1, 0x9000100000000000      /* Sv48x4 with VMID 1 */
    csrw hgatp, t1
    li t1, 1
    csrw hedeleg, t1
    li t1, 4
    csrw hideleg, t1
    csrw hvip, t1
    csrw hie, t1
    li t1, 1
    csrw hcounteren, t1
    csrw henvcfg, t1
    li t1, 2
    csrw hgeie, t1
    li t1, 0x1000
    csrw htimedelta, t1
    /* Positive trap-control residue.  Interrupts remain globally disabled
     * and no pending source is armed, so these bits cannot fire in the jump;
     * they prove the copied trampoline removed the old kernel's vector and
     * interrupt-enable policy rather than observing reset state. */
    lla t1, probe_trap
    csrw stvec, t1
    li t1, 0x222                  /* SSIE, STIE and SEIE */
    csrw sie, t1
    /* Positive supervisor counter-access residue: time, cycle and instret
     * are enabled for lower privilege levels until the copied trampoline
     * closes the grant. */
    li t1, 7
    csrw scounteren, t1
    li t1, 0x5a5a
    mv ra, t1
    mv sp, t1
    mv gp, t1
    mv tp, t1
    mv t0, t1
    mv t2, t1
    mv t3, t1
    mv t4, t1
    mv t5, t1
    mv t6, t1
    mv a5, t1
    mv a6, t1
    mv a7, t1
    mv s0, t1
    mv s1, t1
    mv s2, t1
    mv s3, t1
    mv s4, t1
    mv s5, t1
    mv s6, t1
    mv s7, t1
    mv s8, t1
    mv s9, t1
    mv s10, t1
    mv s11, t1
    /* Sample the retired counter immediately before the jump. The state
     * page write is evidence machinery outside both kernels and neither the
     * handoff nor the trampoline page; it lets the entered kernel
     * distinguish the overwrite loops executing from predictor control
     * merely being asserted in source. t0 remains nonzero clearable residue
     * and the copied trampoline zeroes it like the registers above. */
    rdinstret t0
    sd t0, 64(a4)
    jr a3

/* void probe_mmu_on(table): Sv39. */
function probe_mmu_on
    srli a0, a0, 12
    li t0, 8
    slli t0, t0, 60
    or a0, a0, t0
    csrw satp, a0
    sfence.vma
    ret

/* A second hart, started through SBI HSM with a1 = the state page: it
 * reports that it runs, then waits for the park request and stops itself. */
.balign 4
probe_secondary:
    li t0, 1
    sd t0, 80(a1)
1:  ld t0, 72(a1)
    beqz t0, 1b
    li a7, 0x48534d
    li a6, 1                      /* hart_stop */
    ecall
0:  j 0b

.section .rodata,"a",@progbits
.balign 4096
#include "train.inc"
#endif

.section .data,"aw",@progbits
.balign 8
probe_evidence_words: .zero 392
.balign 4096
probe_table_page: .zero 4096
.balign 16
probe_stack_bottom: .zero 262144
probe_stack_top:
#ifndef PROBE_OLD
.section .data.rel.ro,"aw",@progbits
.balign 8
probe_slot_word: .quad _start
#endif
