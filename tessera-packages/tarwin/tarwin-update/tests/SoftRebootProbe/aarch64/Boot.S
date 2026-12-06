/*
 * Soft-reboot probe, aarch64: entry and machine primitives of the old and
 * the new kernel.  The old kernel (PROBE_OLD) is entered by QEMU at EL2 with
 * the MMU off; the new kernel is entered by the reserved trampoline and
 * records the state it was entered in before it changes anything.  The
 * PL011 and semihosting are the harness's reporting path.
 */
.arch armv8.5-a
/* MTE encodings are conditional at execution time. */
.arch_extension memtag

.section .text.boot,"ax"
.globl _start
_start:
    adr x9, probe_evidence_words
    mrs x10, CurrentEL
    str x10, [x9]
    mrs x10, sctlr_el2
    str x10, [x9, #8]
    mrs x10, daif
    str x10, [x9, #16]
    str x0, [x9, #24]
    mov x10, sp
    str x10, [x9, #160]
    /* GCS is optional.  Record whether the machine implements it and, when
     * it does, the control state the entered kernel inherited: the reserved
     * trampoline must have left both controls clear before its first call. */
    mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #44, #4
    str x10, [x9, #32]
    cbz x10, 1f
    mrs x11, s3_4_c2_c5_0         /* GCSCR_EL2 */
    str x11, [x9, #40]
    mrs x11, s3_0_c2_c5_2         /* GCSCRE0_EL1 */
    str x11, [x9, #48]
1:  mrs x10, pan                  /* privileged-access state at entry */
    str x10, [x9, #56]
    /* PAC key material at entry, in the storage order of section 6.7. */
    mrs x10, apiakeylo_el1
    str x10, [x9, #64]
    mrs x10, apiakeyhi_el1
    str x10, [x9, #72]
    mrs x10, apibkeylo_el1
    str x10, [x9, #80]
    mrs x10, apibkeyhi_el1
    str x10, [x9, #88]
    mrs x10, apdakeylo_el1
    str x10, [x9, #96]
    mrs x10, apdakeyhi_el1
    str x10, [x9, #104]
    mrs x10, apdbkeylo_el1
    str x10, [x9, #112]
    mrs x10, apdbkeyhi_el1
    str x10, [x9, #120]
    mrs x10, apgakeylo_el1
    str x10, [x9, #128]
    mrs x10, apgakeyhi_el1
    str x10, [x9, #136]
    /* MTE is optional. Record its feature field and, where the encoding
     * exists, the checking override the entered kernel inherited. */
    mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #8, #4
    str x10, [x9, #144]
    cbz x10, 2f
    mrs x10, tco
    str x10, [x9, #152]
2:  msr daifset, #0xf
#ifdef PROBE_OLD
    /* Give the old kernel the section 6.7 state it owns so the probe proves
     * the reserved trampoline clears it before entry. */
    msr pan, #1
    mov x10, #0x51
    msr apiakeylo_el1, x10
    msr apiakeyhi_el1, x10
    msr apibkeylo_el1, x10
    msr apibkeyhi_el1, x10
    msr apdakeylo_el1, x10
    msr apdakeyhi_el1, x10
    msr apdbkeylo_el1, x10
    msr apdbkeyhi_el1, x10
    msr apgakeylo_el1, x10
    msr apgakeyhi_el1, x10
    /* Add the optional composition controls the machine offers. BT0 is
     * user forward-edge policy, the MTE modes/accesses and TCO are memory
     * tagging policy, and EPAN extends privileged-access exclusion; all are
     * the old kernel's residue across a soft reboot. */
    mrs x10, id_aa64pfr1_el1
    and x11, x10, #0xf              /* BT */
    cbz x11, 2f
    mrs x12, sctlr_el2
    orr x12, x12, #(1 << 35)        /* BT0 */
    msr sctlr_el2, x12
2:  ubfx x11, x10, #8, #4           /* MTE */
    cmp x11, #2
    b.lo 3f
    msr tco, #1                     /* suppress checking */
    mrs x12, sctlr_el2
    bic x12, x12, #(3 << 38)
    bic x12, x12, #(3 << 40)
    orr x12, x12, #(1 << 38)        /* TCF0 synchronous */
    orr x12, x12, #(1 << 40)        /* TCF synchronous */
    orr x12, x12, #(1 << 42)        /* ATA0 */
    orr x12, x12, #(1 << 43)        /* ATA */
    msr sctlr_el2, x12
3:  mrs x11, id_aa64mmfr0_el1
    ubfx x11, x11, #20, #4          /* PAN */
    cmp x11, #3                     /* FEAT_PAN3: EPAN */
    b.ne 4f
    mrs x12, sctlr_el2
    orr x12, x12, #(1 << 57)        /* EPAN */
    msr sctlr_el2, x12
4:
#endif
    adrp x9, probe_stack_top
    add x9, x9, :lo12:probe_stack_top
    mov sp, x9
    mov x29, xzr
    bl probe_main
0:  b 0b

.section .text,"ax"
.macro function name
.balign 16
.globl \name
.type \name,%function
\name:
    bti c
.endm

function probe_putc
    mov x1, #0x09000000
    strb w0, [x1]
    ret

/* Never returns: semihosting SYS_EXIT_EXTENDED with the status. */
function probe_exit
    adrp x1, probe_exit_block
    add x1, x1, :lo12:probe_exit_block
    str x0, [x1, #8]
    mov x0, #0x20
    hlt #0xf000
0:  b 0b

function probe_ticks
    mrs x0, cntpct_el0
    ret

function probe_ticks_hz
    mrs x0, cntfrq_el0
    ret

function probe_evidence
    adrp x1, probe_evidence_words
    add x1, x1, :lo12:probe_evidence_words
    ldr x0, [x1, x0, lsl #3]
    ret

.macro address_of name, symbol
function \name
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
#ifdef PROBE_OLD
address_of probe_image_start, probe_image_start_symbol
#else
/* kernel.ld asserts _start is 0x4000 above the image's base. */
function probe_image_start
    adrp x0, _start
    add x0, x0, :lo12:_start
    sub x0, x0, #0x4000
    ret
/* The one relocated word: the address the image was relocated to run at. */
function probe_slot
    adrp x0, probe_slot_word
    ldr x0, [x0, :lo12:probe_slot_word]
    ret
#endif
address_of probe_image_end, probe_image_end_symbol

function probe_smc
    smc #0
    ret

/* Masks every interrupt and returns the state it found. */
function probe_mask
    mrs x0, daif
    msr daifset, #0xf
    ret

function probe_unmask
    msr daif, x0
    ret

#ifdef PROBE_OLD
address_of probe_table, probe_table_page
address_of probe_secondary_entry, probe_secondary
address_of probe_train, probe_train_table

/* void probe_mmu_on(table): 39-bit stage-one translation at EL2 with the
 * data and instruction caches on. */
function probe_mmu_on
    mov x1, #0x04ff               /* attribute 0 normal write-back, 1 device */
    msr mair_el2, x1
    ldr x1, =0x80823519           /* T0SZ 25, 4 KiB granule, write-back, inner shareable, 40-bit PA */
    msr tcr_el2, x1
    msr ttbr0_el2, x0
    isb
    tlbi alle2
    dsb sy
    isb
    mrs x1, sctlr_el2
    mov x2, #0x1005               /* M, C, I */
    orr x1, x1, x2
    bic x1, x1, #(1 << 19)        /* WXN off */
    msr sctlr_el2, x1
    isb
    ret
.ltorg

/* A second processor, started through PSCI with x0 = the state page: it
 * reports that it runs, then waits for the park request and turns itself
 * off. */
.balign 16
probe_secondary:
    mov x9, x0
    mov x1, #1
    str x1, [x9, #80]
1:  ldr x1, [x9, #72]
    cbnz x1, 2f
    yield
    b 1b
2:  ldr x0, =0x84000002           /* CPU_OFF */
    smc #0
0:  b 0b
.ltorg

.section .rodata,"a"
.balign 4096
#include "train.inc"
#endif

.section .data,"aw"
.balign 8
probe_evidence_words: .zero 192
probe_exit_block:
    .quad 0x20026                 /* ADP_Stopped_ApplicationExit */
    .quad 0
.balign 4096
probe_table_page: .zero 4096
.balign 16
probe_stack_bottom: .zero 262144
probe_stack_top:
#ifndef PROBE_OLD
.section .data.rel.ro,"aw"
.balign 8
probe_slot_word: .quad _start
#endif
