/*
 * Bare-metal execution probe for Tarwin's aarch64 processor identity and
 * register admission boundary (Tarwin section 5.1), run on QEMU's virt
 * machine.
 *
 * The probe runs at EL2 in the VHE host regime, translation off.  It proves
 * on the real architecture primitive that:
 *
 *   - tarwin_aarch64_read_id_registers stores every one of its seventeen
 *     architectural identity words at the exact index ArmProcessorFeatures
 *     consumes, independently witnessed here in reverse storage order;
 *   - QEMU's max processor carries the complete mandatory W0 register set:
 *     the baseline instruction facts, current and implemented EL2, VHE,
 *     PAN2, the 16 KiB translation granule, the GICv3 system-register
 *     interface and a valid generic-timer frequency.
 *
 * Semihosting is only the harness output/exit mechanism; the identity
 * primitive under test is Entry.S.
 */

.equ STACK_BYTES, 32768

/* Reject one exact four-bit field of the identity snapshot. */
.macro REQUIRE_NIBBLE_EXACT index, shift, value
    ldr x9, [x0, #(\index * 8)]
    ubfx x9, x9, #\shift, #4
    cmp x9, #\value
    b.ne fail_admission
.endm

/* Reject one four-bit field outside an inclusive architectural range. */
.macro REQUIRE_NIBBLE_RANGE index, shift, low, high
    ldr x9, [x0, #(\index * 8)]
    ubfx x9, x9, #\shift, #4
    cmp x9, #\low
    b.lo fail_admission
    cmp x9, #\high
    b.hi fail_admission
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x19, probe_boot_stack_end
    add x19, x19, :lo12:probe_boot_stack_end
    mov sp, x19
    mov x29, xzr

    /* HCR_EL2 = E2H | RW | TGE, the host regime Tarwin admission leads to. */
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb

    /* The primitive writes the order consumed by the Swift decoder. */
    adr x0, id_words
    bl tarwin_aarch64_read_id_registers

    /* The witness reads the same architectural registers independently in
     * reverse storage order.  Any index or register-selection mistake in the
     * primitive is a mismatch here. */
    bl probe_fill_id_witness
    mov x1, x0
    adr x2, id_words
    mov x3, #17
1:  ldr x4, [x2], #8
    ldr x5, [x1], #8
    cmp x4, x5
    b.ne fail_identity
    subs x3, x3, #1
    b.ne 1b

    adr x0, id_words

    /* Mandatory baseline instruction facts, decoded at the same fields as
     * ArmProcessorFeatures. */
    REQUIRE_NIBBLE_EXACT 1, 16, 1       /* FP16 scalar */
    REQUIRE_NIBBLE_EXACT 1, 20, 1       /* FP16 vector */
    REQUIRE_NIBBLE_EXACT 3, 16, 1       /* CRC32 */
    REQUIRE_NIBBLE_RANGE 3, 20, 2, 3    /* LSE */
    REQUIRE_NIBBLE_EXACT 8, 32, 1       /* LSE2 */
    REQUIRE_NIBBLE_EXACT 3, 28, 1       /* RDM */
    REQUIRE_NIBBLE_EXACT 3, 44, 1       /* DP */
    REQUIRE_NIBBLE_RANGE 4, 20, 2, 3    /* RCpc2 */
    REQUIRE_NIBBLE_EXACT 4, 12, 1       /* JSCVT */
    REQUIRE_NIBBLE_EXACT 4, 16, 1       /* FCMA */
    REQUIRE_NIBBLE_EXACT 4, 32, 1       /* FRINTTS */
    REQUIRE_NIBBLE_EXACT 3, 52, 2       /* FLAGM2 */
    REQUIRE_NIBBLE_EXACT 4, 36, 1       /* SB */
    REQUIRE_NIBBLE_RANGE 2, 4, 1, 2     /* baseline PFR1 field */
    REQUIRE_NIBBLE_EXACT 2, 0, 1        /* baseline PFR1 field */

    /* Pointer authentication is mandatory when any of the three independent
     * architectural fields carries a recognized implementation encoding. */
    ldr x9, [x0, #(4 * 8)]
    ubfx x10, x9, #4, #4
    cmp x10, #1
    b.lo 10f
    cmp x10, #6
    b.ls 12f
10: ubfx x10, x9, #8, #4
    cmp x10, #1
    b.lo 11f
    cmp x10, #6
    b.ls 12f
11: ldr x9, [x0, #(5 * 8)]
    ubfx x10, x9, #12, #4
    cmp x10, #1
    b.lo fail_admission
    cmp x10, #6
    b.hi fail_admission
12:

    /* W0 execution facts: running at EL2, EL2 implemented, VHE, PAN2,
     * 16 KiB granule, GICv3 system registers and the generic timer. */
    ldr x9, [x0]
    cmp x9, #8
    b.ne fail_admission
    REQUIRE_NIBBLE_RANGE 1, 8, 1, 2     /* EL2 implemented */
    REQUIRE_NIBBLE_EXACT 7, 8, 1        /* VHE */
    REQUIRE_NIBBLE_RANGE 7, 20, 2, 3    /* PAN2 */
    REQUIRE_NIBBLE_RANGE 6, 20, 1, 2    /* 16 KiB granule */
    ldr x9, [x0, #(1 * 8)]
    ubfx x10, x9, #24, #4
    cmp x10, #1
    b.eq 13f
    cmp x10, #3
    b.ne fail_admission
13: ldr x9, [x0, #(9 * 8)]
    cbz x9, fail_admission
    lsr x10, x9, #32
    cbnz x10, fail_admission

    /* supportsTarwin also refuses a reserved ASID width or physical-address
     * encoding rather than silently narrowing translations. */
    ldr x9, [x0, #(6 * 8)]
    ubfx x10, x9, #4, #4
    cbz x10, 14f
    cmp x10, #2
    b.ne fail_admission
14: ubfx x10, x9, #0, #4
    cmp x10, #7
    b.hi fail_admission

    adr x1, pass_message
    b report

fail_identity:
    adr x1, identity_message
    b report
fail_admission:
    adr x1, admission_message
report:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* uint64_t probe_fill_id_witness(void): independently read every identity
 * register into witness storage, in reverse storage order, and return the
 * storage address.  The ZFR0/SMFR0 encodings are numeric so the assembler
 * does not require those optional target features. */
.balign 16
.globl probe_fill_id_witness
probe_fill_id_witness:
    adrp x0, id_witness
    add x0, x0, :lo12:id_witness
    mrs x2, id_aa64mmfr4_el1
    str x2, [x0, #128]
    mrs x2, id_aa64mmfr3_el1
    str x2, [x0, #120]
    mrs x2, s3_0_c0_c4_5            /* ID_AA64SMFR0_EL1 */
    str x2, [x0, #112]
    mrs x2, s3_0_c0_c4_4            /* ID_AA64ZFR0_EL1 */
    str x2, [x0, #104]
    mrs x2, id_aa64pfr2_el1
    str x2, [x0, #96]
    mrs x2, mpidr_el1
    str x2, [x0, #88]
    mrs x2, midr_el1
    str x2, [x0, #80]
    mrs x2, cntfrq_el0
    str x2, [x0, #72]
    mrs x2, id_aa64mmfr2_el1
    str x2, [x0, #64]
    mrs x2, id_aa64mmfr1_el1
    str x2, [x0, #56]
    mrs x2, id_aa64mmfr0_el1
    str x2, [x0, #48]
    mrs x2, id_aa64isar2_el1
    str x2, [x0, #40]
    mrs x2, id_aa64isar1_el1
    str x2, [x0, #32]
    mrs x2, id_aa64isar0_el1
    str x2, [x0, #24]
    mrs x2, id_aa64pfr1_el1
    str x2, [x0, #16]
    mrs x2, id_aa64pfr0_el1
    str x2, [x0, #8]
    mrs x2, CurrentEL
    str x2, [x0]
    ret

/* Entry.S references these composition symbols.  This probe never enters
 * them; reaching one is a harness failure. */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_admission
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_admission
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail_admission
.balign 16
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_admission

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-PROCESSOR-ADMISSION\n"
identity_message: .asciz "AARCH64-PROCESSOR-IDENTITY-FAILED\n"
admission_message: .asciz "AARCH64-PROCESSOR-ADMISSION-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 8
id_words: .skip 136
id_witness: .skip 136
.balign 16
probe_boot_stack: .skip STACK_BYTES
probe_boot_stack_end:
