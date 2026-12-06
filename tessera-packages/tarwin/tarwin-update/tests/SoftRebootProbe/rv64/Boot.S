/*
 * Soft-reboot probe, rv64: entry and machine primitives of the old and the
 * new kernel.  The old kernel (PROBE_OLD) is entered by the machine's SBI
 * firmware in S-mode with satp = 0; the new kernel is entered by the
 * reserved trampoline and records the state it was entered in before it
 * changes anything.  The SBI console and reset calls are the harness's
 * reporting path.
 */
.option norelax

.section .text.boot,"ax",@progbits
.globl _start
_start:
    lla t0, probe_evidence_words
    sd a0, 0(t0)
    sd a1, 8(t0)
    csrr t1, satp
    sd t1, 16(t0)
    csrr t1, sstatus
    sd t1, 24(t0)
    /* The control-flow enables the entered kernel inherited; bits 3 (SSE)
     * and 2 (LPE) must be clear after the reserved trampoline. */
    csrr t1, senvcfg
    sd t1, 32(t0)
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
probe_evidence_words: .zero 64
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
