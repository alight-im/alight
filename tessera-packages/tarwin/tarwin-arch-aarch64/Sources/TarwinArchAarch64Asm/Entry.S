/*
 * Tarwin aarch64 privileged entry and machine-context primitives.
 *
 * This file and Memory.S (the memory routines compiled code calls) are the
 * only aarch64 assembly implementation in the kernel.  It
 * is empty for host tools; the freestanding aarch64 kernel build defines
 * __aarch64__ and uses the ELF object format this file is written in.
 */
#if defined(__aarch64__) && defined(__ELF__)

#include "include/TarwinArchAarch64Layout.h"

/* The mandatory aarch64.base profile of TVISA §30.2 is Armv8.5-A with BTI and
 * pointer authentication, plus PAN and the EL2 system-register CPU-interface
 * controls used below.  Spell the assembly baseline explicitly: a host
 * assembler's default armv8.0 target must never silently decide which
 * privileged instructions are available to the kernel.
 */
.arch armv8.5-a
.arch_extension ras
.arch_extension rng
.arch_extension sb
/* FEAT_MTE instructions and system registers are optional at execution time:
 * the composition calls their entry points only after machine-wide MTE proof.
 * Assembling them does not make the baseline require the feature. */
.arch_extension memtag
/* FEAT_SPE is optional at execution time and some toolchains do not name its
 * registers. Its entry points therefore use architectural system-register
 * encodings and the PSB hint encoding directly, exactly as the other optional
 * privileged register shims do; they are called only after PMSVer proof. */

/* TBIB entropy seed offset within the Appendix A.1 block. */
.equ TARWIN_TBIB_ENTROPY, 96

/* Kernel control-flow-integrity bits in SCTLR_EL2: EnDB (26), EnDA (27),
 * EnIB (30), EnIA (31) enable every pointer-authentication key class for EL2
 * execution and BT (36) enables branch-target identification.  BT0 is left
 * clear here: EL0 forward-edge policy is a process-composition decision made
 * with machine-wide evidence, not an entry-shim default.
 */
.equ TARWIN_SCTLR_CFI_BITS, (1 << 36) | (1 << 31) | (1 << 30) | (1 << 27) | (1 << 26)

/* Derive one 64-bit key word from the TBIB entropy seed and append it to the
 * key storage at x17.  Input words s[\a] and s[\b] of the seed are combined
 * with a per-word nonzero separation constant, then mixed with the splitmix64
 * finalizer, whose full-input diffusion and documented constants make every
 * output bit depend on 128 seed bits without inventing a new construction.
 * The separation constants are hexadecimal digits of pi: arbitrary, distinct,
 * nonzero nothing-up-my-sleeve values.  Clobbers x8, x9.
 */
.macro TARWIN_DERIVE_KEY_WORD a, b, konst
    ldr x8, [x19, #(TARWIN_TBIB_ENTROPY + 8*\a)]
    ldr x9, [x19, #(TARWIN_TBIB_ENTROPY + 8*\b)]
    eor x8, x8, x9
    ldr x9, =\konst
    eor x8, x8, x9
    lsr x9, x8, #30
    eor x8, x8, x9
    ldr x9, =0xBF58476D1CE4E5B9
    mul x8, x8, x9
    lsr x9, x8, #27
    eor x8, x8, x9
    ldr x9, =0x94D049BB133111EB
    mul x8, x8, x9
    lsr x9, x8, #31
    eor x8, x8, x9
    str x8, [x17], #8
.endm

/* Install the machine-wide kernel PAC bank from the entry object's key
 * storage.  Exception entries use this before composition code runs so a
 * user process's keys never authorize kernel execution.  Clobbers x10...x13
 * and leaves them clear rather than carrying key material into a caller.
 */
.macro TARWIN_INSTALL_KERNEL_PAC_KEYS
    adrp x11, tarwin_aarch64_pac_key_storage
    add x11, x11, :lo12:tarwin_aarch64_pac_key_storage
    ldp x12, x13, [x11, #0]
    msr apiakeylo_el1, x12
    msr apiakeyhi_el1, x13
    ldp x12, x13, [x11, #16]
    msr apibkeylo_el1, x12
    msr apibkeyhi_el1, x13
    ldp x12, x13, [x11, #32]
    msr apdakeylo_el1, x12
    msr apdakeyhi_el1, x13
    ldp x12, x13, [x11, #48]
    msr apdbkeylo_el1, x12
    msr apdbkeyhi_el1, x13
    ldp x12, x13, [x11, #64]
    msr apgakeylo_el1, x12
    msr apgakeyhi_el1, x13
    isb
    mov x10, xzr
    mov x11, xzr
    mov x12, xzr
    mov x13, xzr
.endm

/* Install the process PAC bank referenced by a frame.  The frame carries
 * only the pinned kernel address of the security composition's immutable
 * ten-word bank, never a copy of the keys.  Reject a missing, misaligned or
 * entirely zero bank: all are missing-key evidence, not user-enterable
 * state.  A validated lower-EL transition republishes the reference as this
 * CPU's active user bank so the next exception frame inherits it.  Clobbers
 * x10...x14 and leaves them clear. */
.macro TARWIN_INSTALL_USER_PAC_KEYS frame, percpu, failure
    mov x14, \percpu
    mov x10, xzr
    ldr x11, [\frame, #TARWIN_FRAME_USER_PAC_KEYS]
    cbz x11, \failure
    tst x11, #7
    b.ne \failure
    ldp x12, x13, [x11, #0]
    orr x10, x10, x12
    orr x10, x10, x13
    msr apiakeylo_el1, x12
    msr apiakeyhi_el1, x13
    ldp x12, x13, [x11, #16]
    orr x10, x10, x12
    orr x10, x10, x13
    msr apibkeylo_el1, x12
    msr apibkeyhi_el1, x13
    ldp x12, x13, [x11, #32]
    orr x10, x10, x12
    orr x10, x10, x13
    msr apdakeylo_el1, x12
    msr apdakeyhi_el1, x13
    ldp x12, x13, [x11, #48]
    orr x10, x10, x12
    orr x10, x10, x13
    msr apdbkeylo_el1, x12
    msr apdbkeyhi_el1, x13
    ldp x12, x13, [x11, #64]
    orr x10, x10, x12
    orr x10, x10, x13
    msr apgakeylo_el1, x12
    msr apgakeyhi_el1, x13
    cbz x10, \failure
    str x11, [x14, #TARWIN_PERCPU_USER_PAC_BANK]
    isb
    mov x10, xzr
    mov x11, xzr
    mov x12, xzr
    mov x13, xzr
    mov x14, xzr
.endm

/* Per-CPU exception control at TPIDR_EL1.  The composition publishes a
 * 16-byte-aligned exception/interrupt stack top at offset 0 before installing
 * the vector table.  Offset 8 is the nesting count, owned exclusively by the
 * entry/exit paths below and updated with exclusive access instructions because
 * a dispatcher may unmask interrupts while still running on the per-CPU stack.
 * Offset 16 is the optional-state publication word: bit 0 says user GCS
 * execution has been enabled after machine-wide FEAT_GCS evidence and gates
 * every optional GCSPR_EL0 access; bit 1 says this CPU's kernel runs on a
 * guarded control stack and
 * gates every GCSPR_EL2 access of the entry and exit paths, and only then is
 * offset 56, the pointer of this CPU's exception shadow stack, read. Bit 2
 * says FEAT_S1POE exists machine-wide and user POR_EL0 state is live; it
 * gates every access to that architected register. Bit 3 says process PAC
 * key separation is live: entry restores the machine-wide kernel bank before
 * composition code, and lower-EL return installs the frame's referenced
 * process bank.
 * Offset 24 is the exact MTE gate described by ArmPerCPUExceptionLayout.
 */

/* Reset-resistant initial boot stack storage.  tarboot and the gated memory
 * composition are responsible for the guard mappings demanded by Tarwin
 * §8.3; the assembly establishes only the architectural entry discipline and
 * never uses caller memory before this stack is installed.
 */
.section .bss.tarwin_boot_stack, "aw", %nobits
.balign 4096
.globl tarwin_aarch64_boot_stack_bottom
.hidden tarwin_aarch64_boot_stack_bottom
tarwin_aarch64_boot_stack_bottom:
    .zero 32768
.globl tarwin_aarch64_boot_stack_top
tarwin_aarch64_boot_stack_top:

/* Boot CPU kernel pointer-authentication keys in storage order APIA, APIB,
 * APDA, APDB, APGA, low word then high word for each.  The boot entry shim
 * derives them from the TBIB entropy seed before any other kernel code runs;
 * composition later copies them into every secondary CPU's entry handoff so
 * all CPUs share one per-boot key set, which thread migration requires.
 * Cache-line alignment keeps the keys out of lines shared with unrelated
 * writable boot state.
 */
.section .bss.tarwin_pac_keys, "aw", %nobits
.balign 64
.globl tarwin_aarch64_pac_key_storage
tarwin_aarch64_pac_key_storage:
    .zero 80

.section .text.tarwin_entry, "ax", %progbits
.balign 16
.globl tarwin_aarch64_kernel_entry
.type tarwin_aarch64_kernel_entry, %function
tarwin_aarch64_kernel_entry:
    bti c
    /* Section 6.6 is a state contract, not a hint.  Validate every part the
     * entry shim can prove before treating x0 as the TBIB or calling kernel
     * composition code: architected exceptions already masked, EL2, MMU off,
     * little-endian system-control state, and a nonzero 4 KiB-aligned block.
     * Cache cleaning, the memory map's contents and secondary-CPU exclusion
     * are boot-set composition proofs because this shim cannot observe them.
     */
    mrs x10, daif
    and x10, x10, #0x3c0          /* DAIF are bits [9:6]. */
    cmp x10, #0x3c0
    b.ne tarwin_aarch64_bad_entry
    mrs x9, CurrentEL
    cmp x9, #0x8                  /* EL2 is encoded in bits [3:2]. */
    b.ne tarwin_aarch64_bad_entry
    mrs x10, sctlr_el2
    tst x10, #1                   /* SCTLR_EL2.M must be clear. */
    b.ne tarwin_aarch64_bad_entry
    tst x10, #0x2000000           /* SCTLR_EL2.EE must be little-endian. */
    b.ne tarwin_aarch64_bad_entry
    cbz x0, tarwin_aarch64_bad_entry
    tst x0, #0xfff                /* Appendix A.1 aligns TBIB to 4,096. */
    b.ne tarwin_aarch64_bad_entry
    msr daifset, #0xf
    // FEAT_PAN and FEAT_SSBS are mandatory for Tarwin. Set both before any
    // kernel data access; bootstrap still proves the feature registers.
    msr pan, #1
    msr ssbs, #1
    mov x19, x0                   /* x0 is the physical TBIB address. */

    /* Tarwin §6.7: control-flow integrity is live before any other kernel
     * code.  The TBIB entropy seed is the only platform entropy reachable
     * this early; an all-zero seed is a broken boot chain, not key material.
     */
    ldp x8, x9, [x19, #(TARWIN_TBIB_ENTROPY + 0)]
    ldp x10, x11, [x19, #(TARWIN_TBIB_ENTROPY + 16)]
    ldp x12, x13, [x19, #(TARWIN_TBIB_ENTROPY + 32)]
    ldp x14, x15, [x19, #(TARWIN_TBIB_ENTROPY + 48)]
    orr x8, x8, x9
    orr x10, x10, x11
    orr x12, x12, x13
    orr x14, x14, x15
    orr x8, x8, x10
    orr x12, x12, x14
    orr x8, x8, x12
    cbz x8, tarwin_aarch64_bad_entry

    adrp x17, tarwin_aarch64_pac_key_storage
    add x17, x17, :lo12:tarwin_aarch64_pac_key_storage
    TARWIN_DERIVE_KEY_WORD 0, 3, 0x243F6A8885A308D3
    TARWIN_DERIVE_KEY_WORD 1, 4, 0x13198A2E03707344
    TARWIN_DERIVE_KEY_WORD 2, 5, 0xA4093822299F31D0
    TARWIN_DERIVE_KEY_WORD 3, 6, 0x082EFA98EC4E6C89
    TARWIN_DERIVE_KEY_WORD 4, 7, 0x452821E638D01377
    TARWIN_DERIVE_KEY_WORD 5, 0, 0xBE5466CF34E90C6C
    TARWIN_DERIVE_KEY_WORD 6, 1, 0xC0AC29B7C97C50DD
    TARWIN_DERIVE_KEY_WORD 7, 2, 0x3F84D5B5B5470917
    TARWIN_DERIVE_KEY_WORD 0, 3, 0x9216D5D98979FB1B
    TARWIN_DERIVE_KEY_WORD 1, 4, 0xD1310BA698DFB5AC
    mov x16, x17
    sub x16, x16, #80
    bl tarwin_aarch64_install_cfi

    adrp x9, tarwin_aarch64_boot_stack_top
    add x9, x9, :lo12:tarwin_aarch64_boot_stack_top
    and x9, x9, #~0xf
    mov sp, x9
    mov fp, xzr
    mov x0, x19
    bl tarwin_kernel_bootstrap    /* Owned by the kernel composition. */
    /* The bootstrap contract is noreturn.  A return is a fatal composition
     * error; keep the CPU offline rather than executing stale input state.
     */
    msr daifset, #0xf
0:  wfi
    b 0b

tarwin_aarch64_bad_entry:
    msr daifset, #0xf
0:  wfi
    b 0b

/* Install kernel pointer-authentication keys and enable control-flow
 * integrity for EL2 execution.  x16 is the physical address of an 80-byte
 * key block in storage order APIA, APIB, APDA, APDB, APGA (low word first).
 * This runs before the first kernel stack exists on every CPU: it uses only
 * scratch registers and never returns to a caller that has not been validated.
 * FEAT_BTI and pointer authentication are mandatory in the aarch64.base
 * profile, so a CPU missing either encoding is not a supported Tarwin CPU
 * and never leaves this shim.  Clobbers x8 through x15.
 */
.balign 16
.globl tarwin_aarch64_install_cfi
.type tarwin_aarch64_install_cfi, %function
tarwin_aarch64_install_cfi:
    mrs x10, id_aa64pfr1_el1
    and x10, x10, #0xf              /* ID_AA64PFR1_EL1.BT */
    cbz x10, tarwin_aarch64_bad_entry
    mrs x10, id_aa64isar1_el1
    tst x10, #0xff0                 /* APA [7:4] or API [11:8] nonzero */
    b.ne 1f
    mrs x10, id_aa64isar2_el1
    and x10, x10, #0xf000           /* APA3 [15:12] */
    cbz x10, tarwin_aarch64_bad_entry
1:
    /* Key material whose words are all zero is a composition or derivation
     * failure, never a valid machine-wide key set.
     */
    ldp x8, x9, [x16, #0]
    ldp x10, x11, [x16, #16]
    ldp x12, x13, [x16, #32]
    ldp x14, x15, [x16, #48]
    orr x8, x8, x9
    orr x10, x10, x11
    orr x12, x12, x13
    orr x14, x14, x15
    orr x8, x8, x10
    orr x12, x12, x14
    orr x8, x8, x12
    ldp x10, x11, [x16, #64]
    orr x10, x10, x11
    orr x8, x8, x10
    cbz x8, tarwin_aarch64_bad_entry

    ldp x8, x9, [x16, #0]
    msr apiakeylo_el1, x8
    msr apiakeyhi_el1, x9
    ldp x8, x9, [x16, #16]
    msr apibkeylo_el1, x8
    msr apibkeyhi_el1, x9
    ldp x8, x9, [x16, #32]
    msr apdakeylo_el1, x8
    msr apdakeyhi_el1, x9
    ldp x8, x9, [x16, #48]
    msr apdbkeylo_el1, x8
    msr apdbkeyhi_el1, x9
    ldp x8, x9, [x16, #64]
    msr apgakeylo_el1, x8
    msr apgakeyhi_el1, x9

    ldr x10, =TARWIN_SCTLR_CFI_BITS
    mrs x11, sctlr_el2
    orr x11, x11, x10
    msr sctlr_el2, x11
    isb
    ret

/* PSCI CPU_ON entry for a secondary CPU.  x0 is the physical address of the
 * 32-byte-aligned ArmSecondaryEntryLayout handoff:
 *   +0  nonzero 16-byte-aligned physical kernel stack top
 *   +8  opaque composition context
 *   +16 nonzero 8-byte-aligned physical kernel PAC key block (80 bytes)
 *   +24 zero
 * The block is read while the MMU is off, so all addresses in it are physical
 * unless composition has separately proved an identity mapping.  Bootstrap
 * receives x0=context, x1=raw MPIDR_EL1 and x2=handoff physical address.
 */
.balign 16
.globl tarwin_aarch64_secondary_entry
.type tarwin_aarch64_secondary_entry, %function
tarwin_aarch64_secondary_entry:
    bti c
    msr daifset, #0xf
    mrs x9, CurrentEL
    cmp x9, #0x8
    b.ne tarwin_aarch64_bad_entry
    mrs x10, sctlr_el2
    tst x10, #1
    b.ne tarwin_aarch64_bad_entry
    tst x10, #0x2000000
    b.ne tarwin_aarch64_bad_entry
    msr pan, #1
    msr ssbs, #1

    cbz x0, tarwin_aarch64_bad_entry
    tst x0, #31
    b.ne tarwin_aarch64_bad_entry
    mov x19, x0
    ldp x20, x21, [x19]
    ldp x22, x10, [x19, #16]
    cbnz x10, tarwin_aarch64_bad_entry  /* +24 stays reserved zero. */
    cbz x20, tarwin_aarch64_bad_entry
    tst x20, #15
    b.ne tarwin_aarch64_bad_entry
    cbz x22, tarwin_aarch64_bad_entry
    tst x22, #7
    b.ne tarwin_aarch64_bad_entry

    /* The machine-wide key set reaches this CPU before any kernel code runs
     * on it, exactly as §6.7 requires; the boot CPU's copy was derived from
     * the TBIB seed and every CPU installs the same words because threads
     * migrate.
     */
    mov x16, x22
    bl tarwin_aarch64_install_cfi

    mov sp, x20
    mov fp, xzr
    mrs x1, mpidr_el1
    mov x2, x19
    mov x0, x21
    bl tarwin_kernel_secondary_bootstrap
    b tarwin_aarch64_bad_entry

/* The composition supplies tarwin_kernel_thread_exit.  Initial machine
 * contexts carry their entry in x19 and argument in x20; the first switch to
 * them returns here because x30 is initialized to this symbol.
 */
.balign 16
.globl tarwin_aarch64_thread_entry
tarwin_aarch64_thread_entry:
    bti c
    mov x0, x20
    blr x19
    bl tarwin_kernel_thread_exit
    /* Thread entry functions are noreturn and the exit call is noreturn. */
    brk #0x5457

/* Initialize one 656-byte machine context.  Arguments:
 *   x0 = 16-byte-aligned context storage
 *   x1 = 16-byte-aligned kernel stack top
 *   x2 = thread entry, x3 = thread argument
 *   x4 = nonzero 8-byte-aligned initial GCSPR_EL2 value.  On a machine
 *     without FEAT_GCS the word is inert but still records the thread's
 *     reserved shadow-stack top, so the layout never depends on probing.
 * Result: x0 = 1 on exact validation, 0 otherwise.
 */
.balign 16
.globl tarwin_aarch64_context_init
tarwin_aarch64_context_init:
    bti c
    cbz x0, 9f
    cbz x1, 9f
    cbz x2, 9f
    cbz x4, 9f
    tst x2, #3
    b.ne 9f
    tst x4, #7
    b.ne 9f
    mov x9, #0xf
    tst x0, x9
    b.ne 9f
    tst x1, x9
    b.ne 9f
    mov x10, x0
    mov x11, #(TARWIN_CONTEXT_SIZE / 16)
1:  stp xzr, xzr, [x10], #16
    subs x11, x11, #1
    b.ne 1b
    str x2, [x0, #0]              /* x19: entry */
    str x3, [x0, #8]              /* x20: argument */
    str x1, [x0, #TARWIN_CONTEXT_SP]
    str x4, [x0, #TARWIN_CONTEXT_GCSPR]
    /* A first context is entered through the context switch's ret.  Seed the
     * initial GCS frame while its backing is still ordinary writable memory;
     * publication as guarded control-stack memory is a composition step that
     * follows this initialization.  Hardware pop consumption reads the entry
     * at GCSPR and then advances by eight, matching GCSPOP semantics.
     */
    adrp x10, tarwin_aarch64_thread_entry
    add x10, x10, :lo12:tarwin_aarch64_thread_entry
    str x10, [x4]
    str x10, [x0, #88]            /* x30: first-return target */
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

/* Save every general integer callee-owned register, the kernel stack pointer,
 * FPCR/FPSR and all thirty-two vector registers into x0, then restore the
 * complete incoming context at x1.  Interrupt exclusion, stack ownership and
 * the scheduler's queue discipline are composition invariants.
 */
.balign 16
.globl tarwin_aarch64_context_switch
tarwin_aarch64_context_switch:
    bti c
    mov x12, xzr
    b tarwin_aarch64_context_switch_common

/* Process-boundary forms add the §25.8 predictor-barrier transition.  The
 * caller selects them only when the outgoing and incoming processes do not
 * share a job; executing one final SB/ISB pair after the incoming context is
 * installed closes the prediction window before any post-switch kernel or
 * user instruction can execute.  x12 is the primitive-internal mode word:
 * bit 0 selects GCS state and bit 1 selects the process-boundary barrier.
 */
.balign 16
.globl tarwin_aarch64_context_switch_process
tarwin_aarch64_context_switch_process:
    bti c
    mov x12, #2
    b tarwin_aarch64_context_switch_common

/* The GCS form is selected only after FEAT_GCS is machine-wide.  It uses the
 * architected GCSPR_EL2 encoding numerically so assembling the baseline does
 * not require the optional feature; executing it without that feature is a
 * composition bug and architecturally undefined.
 */
.balign 16
.globl tarwin_aarch64_context_switch_gcs
tarwin_aarch64_context_switch_gcs:
    bti c
    mov x12, #1
    b tarwin_aarch64_context_switch_common

.balign 16
.globl tarwin_aarch64_context_switch_process_gcs
tarwin_aarch64_context_switch_process_gcs:
    bti c
    mov x12, #3

.balign 16
tarwin_aarch64_context_switch_common:
    mov x9, sp
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    stp x29, x30, [x0, #80]
    str x9, [x0, #TARWIN_CONTEXT_SP]
    mrs x10, fpcr
    mrs x11, fpsr
    str x10, [x0, #TARWIN_CONTEXT_FPCR]
    str x11, [x0, #TARWIN_CONTEXT_FPSR]
    tbz x12, #0, 1f
    mrs x13, s3_4_c2_c5_1          /* GCSPR_EL2 */
    str x13, [x0, #TARWIN_CONTEXT_GCSPR]
1:
    /* Synchronize and consume pending asynchronous allocation-tag faults at
     * the outgoing thread boundary when per-CPU control bit one says a user
     * asynchronous/asymmetric mode can run.  TPIDR_EL1 is Tarwin's per-CPU
     * base; the register encodings exist only under the machine-wide MTE proof
     * represented by that control word.  Low bits are TFSRE0_EL1 and bits
     * 8...15 TFSR_EL2, the exact ArmMTETagFaultSnapshot encoding.
     */
    mov x14, xzr
    mrs x15, tpidr_el1
    cbz x15, 2f
    ldr x15, [x15, #TARWIN_PERCPU_MTE]
    tbz x15, #1, 2f
    dsb sy
    isb
    mrs x14, tfsre0_el1
    mrs x16, tfsr_el2
    orr x14, x14, x16, lsl #8
    msr tfsre0_el1, xzr
    msr tfsr_el2, xzr
2:  str x14, [x0, #TARWIN_CONTEXT_MTE_FAULTS]
    stp q0, q1, [x0, #(TARWIN_CONTEXT_Q0 + 0)]
    stp q2, q3, [x0, #(TARWIN_CONTEXT_Q0 + 32)]
    stp q4, q5, [x0, #(TARWIN_CONTEXT_Q0 + 64)]
    stp q6, q7, [x0, #(TARWIN_CONTEXT_Q0 + 96)]
    stp q8, q9, [x0, #(TARWIN_CONTEXT_Q0 + 128)]
    stp q10, q11, [x0, #(TARWIN_CONTEXT_Q0 + 160)]
    stp q12, q13, [x0, #(TARWIN_CONTEXT_Q0 + 192)]
    stp q14, q15, [x0, #(TARWIN_CONTEXT_Q0 + 224)]
    stp q16, q17, [x0, #(TARWIN_CONTEXT_Q0 + 256)]
    stp q18, q19, [x0, #(TARWIN_CONTEXT_Q0 + 288)]
    stp q20, q21, [x0, #(TARWIN_CONTEXT_Q0 + 320)]
    stp q22, q23, [x0, #(TARWIN_CONTEXT_Q0 + 352)]
    stp q24, q25, [x0, #(TARWIN_CONTEXT_Q0 + 384)]
    stp q26, q27, [x0, #(TARWIN_CONTEXT_Q0 + 416)]
    stp q28, q29, [x0, #(TARWIN_CONTEXT_Q0 + 448)]
    stp q30, q31, [x0, #(TARWIN_CONTEXT_Q0 + 480)]

    ldr x9, [x1, #TARWIN_CONTEXT_SP]
    mov sp, x9
    ldr x10, [x1, #TARWIN_CONTEXT_FPCR]
    ldr x11, [x1, #TARWIN_CONTEXT_FPSR]
    msr fpcr, x10
    msr fpsr, x11
    tbz x12, #0, 1f
    ldr x13, [x1, #TARWIN_CONTEXT_GCSPR]
    msr s3_4_c2_c5_1, x13          /* GCSPR_EL2 */
    isb
    /* Order the outgoing thread's GCS memory effects before release-ordered
     * scheduler publication and the incoming thread's effects after the
     * corresponding acquire.  This is required when a thread migrates PEs;
     * the raw GCSPR write alone does not order guarded-control-stack memory.
     */
    .inst 0xd503227f               /* gcsb dsync */
1:  ldp q0, q1, [x1, #(TARWIN_CONTEXT_Q0 + 0)]
    ldp q2, q3, [x1, #(TARWIN_CONTEXT_Q0 + 32)]
    ldp q4, q5, [x1, #(TARWIN_CONTEXT_Q0 + 64)]
    ldp q6, q7, [x1, #(TARWIN_CONTEXT_Q0 + 96)]
    ldp q8, q9, [x1, #(TARWIN_CONTEXT_Q0 + 128)]
    ldp q10, q11, [x1, #(TARWIN_CONTEXT_Q0 + 160)]
    ldp q12, q13, [x1, #(TARWIN_CONTEXT_Q0 + 192)]
    ldp q14, q15, [x1, #(TARWIN_CONTEXT_Q0 + 224)]
    ldp q16, q17, [x1, #(TARWIN_CONTEXT_Q0 + 256)]
    ldp q18, q19, [x1, #(TARWIN_CONTEXT_Q0 + 288)]
    ldp q20, q21, [x1, #(TARWIN_CONTEXT_Q0 + 320)]
    ldp q22, q23, [x1, #(TARWIN_CONTEXT_Q0 + 352)]
    ldp q24, q25, [x1, #(TARWIN_CONTEXT_Q0 + 384)]
    ldp q26, q27, [x1, #(TARWIN_CONTEXT_Q0 + 416)]
    ldp q28, q29, [x1, #(TARWIN_CONTEXT_Q0 + 448)]
    ldp q30, q31, [x1, #(TARWIN_CONTEXT_Q0 + 480)]
    ldp x19, x20, [x1, #0]
    ldp x21, x22, [x1, #16]
    ldp x23, x24, [x1, #32]
    ldp x25, x26, [x1, #48]
    ldp x27, x28, [x1, #64]
    ldp x29, x30, [x1, #80]
    /* After this mode test a process-boundary switch executes no further
     * context-restoration instruction before the barrier.  SB stops speculative
     * execution of later instructions until the restoration is architecturally
     * complete; ISB then discards any already-fetched instruction stream so the
     * return path and every subsequent kernel/user transition execute in the
     * incoming process context.  This pair is deliberate composition policy for
     * §25.8, not an unconditional cost paid for same-job switches.
     */
    tbz x12, #1, 2f
    sb
    isb
2:  ret

/* Standalone ordinary floating-point/vector save and restore for the
 * @KernelFloatingPoint bracket of Tarwin §12.10.  x0 is 16-byte-aligned
 * caller-owned storage of 528 bytes: q0...q31 in order at offsets 0...496,
 * FPCR at 512 and FPSR at 520.  These primitives deliberately contain no
 * nesting, user-owner or interrupt policy; the scheduler owns the bracket.
 * They are exact register copies, never a reinterpretation of thread state.
 */
.balign 16
.globl tarwin_aarch64_fp_save
tarwin_aarch64_fp_save:
    bti c
    stp q0, q1, [x0, #0]
    stp q2, q3, [x0, #32]
    stp q4, q5, [x0, #64]
    stp q6, q7, [x0, #96]
    stp q8, q9, [x0, #128]
    stp q10, q11, [x0, #160]
    stp q12, q13, [x0, #192]
    stp q14, q15, [x0, #224]
    stp q16, q17, [x0, #256]
    stp q18, q19, [x0, #288]
    stp q20, q21, [x0, #320]
    stp q22, q23, [x0, #352]
    stp q24, q25, [x0, #384]
    stp q26, q27, [x0, #416]
    stp q28, q29, [x0, #448]
    stp q30, q31, [x0, #480]
    mrs x9, fpcr
    mrs x10, fpsr
    str x9, [x0, #512]
    str x10, [x0, #520]
    ret

.balign 16
.globl tarwin_aarch64_fp_restore
tarwin_aarch64_fp_restore:
    bti c
    ldr x9, [x0, #512]
    ldr x10, [x0, #520]
    msr fpcr, x9
    msr fpsr, x10
    ldp q0, q1, [x0, #0]
    ldp q2, q3, [x0, #32]
    ldp q4, q5, [x0, #64]
    ldp q6, q7, [x0, #96]
    ldp q8, q9, [x0, #128]
    ldp q10, q11, [x0, #160]
    ldp q12, q13, [x0, #192]
    ldp q14, q15, [x0, #224]
    ldp q16, q17, [x0, #256]
    ldp q18, q19, [x0, #288]
    ldp q20, q21, [x0, #320]
    ldp q22, q23, [x0, #352]
    ldp q24, q25, [x0, #384]
    ldp q26, q27, [x0, #416]
    ldp q28, q29, [x0, #448]
    ldp q30, q31, [x0, #480]
    ret

/* The control state kernel floating-point code runs under (Tarwin §12.10
 * rule 2).  A bracket saved the interrupted FPCR and FPSR with
 * tarwin_aarch64_fp_save; what it saved belongs to user code or to the
 * kernel function it interrupted, which may have chosen a rounding mode,
 * flush-to-zero or trapped exceptions.  Kernel code starts from the reset
 * meaning of both registers instead: round to nearest, no trapped exception,
 * no cumulative flag.
 */
.balign 16
.globl tarwin_aarch64_fp_kernel_defaults
tarwin_aarch64_fp_kernel_defaults:
    bti c
    msr fpcr, xzr
    msr fpsr, xzr
    ret

/* Lazy SVE register-state copies for Tarwin §12.10.  These primitives are
 * valid only after machine-wide SVE feature proof, while the current lane is
 * non-streaming, and while the scheduler owns interrupt exclusion and the
 * thread whose state is live.  They deliberately do not inspect SVCR or infer
 * SME policy: streaming-mode z/p state belongs to the SME composition, not to
 * this non-streaming SVE image.
 *
 * Storage layout is dynamic because the implemented vector length is machine
 * evidence.  Byte zero is the vector length in bytes, bytes 8...63 are zero,
 * z0...z31 begin at byte 64, p0...p15 follow, and FFR follows the predicates:
 *
 *   size = 64 + 32*vl + 17*(vl/8), where vl is rdvl bytes.
 *
 * x0 is 16-byte-aligned storage and x1 its pinned allocation extent.
 * Save publishes the length header only after every register byte has been
 * written.  Restore accepts only the current rdvl length and an extent large
 * enough for the complete image.  Result x0 is one on success and zero on
 * invalid shape; invalid input performs no register or memory mutation other
 * than the validation reads already made.
 */
.arch_extension sve2

.balign 16
.globl tarwin_aarch64_sve_vector_length
tarwin_aarch64_sve_vector_length:
    bti c
    rdvl x0, #1
    ret

.balign 16
.globl tarwin_aarch64_sve_save
tarwin_aarch64_sve_save:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    rdvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    lsl x10, x9, #5          /* 32 z registers. */
    lsr x11, x9, #3              /* Predicate/FFR bytes per register. */
    lsl x12, x11, #4         /* 16 predicates. */
    add x13, x12, x11            /* 16 predicates plus FFR. */
    add x14, x10, x13
    add x14, x14, #64
    cmp x1, x14
    b.lo 9f

    add x15, x0, #64
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    str z\n, [x15, #\n, MUL VL]
.endr
    add x15, x15, x10            /* Predicate image base. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    str p\n, [x15, #\n, MUL VL]
.endr
    add x16, x15, x12            /* FFR image byte. */
    rdffr p0.b
    str p0, [x16]
    ldr p0, [x15]                /* p0 was only the RDFFR scratch register. */

    stp xzr, xzr, [x0, #8]
    stp xzr, xzr, [x0, #24]
    stp xzr, xzr, [x0, #40]
    str xzr, [x0, #56]
    str x9, [x0, #0]             /* Publish the valid image last. */
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.balign 16
.globl tarwin_aarch64_sve_restore
tarwin_aarch64_sve_restore:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    rdvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    ldr x14, [x0, #0]
    cmp x14, x9
    b.ne 9f
    ldp x14, x15, [x0, #8]
    orr x14, x14, x15
    ldp x15, x16, [x0, #24]
    orr x14, x14, x15
    orr x14, x14, x16
    ldp x15, x16, [x0, #40]
    orr x14, x14, x15
    orr x14, x14, x16
    ldr x15, [x0, #56]
    orr x14, x14, x15
    cbnz x14, 9f
    lsl x10, x9, #5
    lsr x11, x9, #3
    lsl x12, x11, #4
    add x13, x12, x11
    add x14, x10, x13
    add x14, x14, #64
    cmp x1, x14
    b.lo 9f

    add x15, x0, #64
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ldr z\n, [x15, #\n, MUL VL]
.endr
    add x15, x15, x10            /* Predicate image base. */
    add x16, x15, x12            /* FFR image byte. */
    ldr p0, [x16]
    wrffr p0.b
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    ldr p\n, [x15, #\n, MUL VL]
.endr
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.arch_extension nosve

/* Lazy SME and streaming-mode state copies for Tarwin §12.10.  These
 * primitives are valid only after machine-wide SME2 feature proof, while the
 * scheduler owns interrupt exclusion and the live user lane.  They do not
 * infer the switching order: composition reads SVCR, saves ZA/ZT when ZA is
 * active and saves streaming z/p state when SM is active.  For an incoming
 * thread it publishes SVCR first, restores ZA/ZT when ZA is active, and then
 * restores streaming z/p state last because an SM transition can change the
 * architectural vector lane.
 *
 * Tarwin exposes SME2 with SMCR.EZT0 enabled and SMCR.FA64 disabled.  In
 * streaming mode FFR therefore does not exist architecturally, so streaming
 * z/p images have no FFR tail.  ZA/ZT images carry the streaming vector
 * length in bytes in byte zero and zero reserved bytes through byte 63:
 *
 *   streaming z/p size = 64 + 32*svl + 16*(svl/8)
 *   ZA/ZT size         = 128 + svl*svl
 *
 * where svl is rdsvl bytes.  Result x0 is one on success and zero on invalid
 * shape or mode; invalid input performs no register or memory mutation other
 * than validation reads already made.
 */
.arch_extension sme2

.balign 16
.globl tarwin_aarch64_sme_svcr_read
tarwin_aarch64_sme_svcr_read:
    bti c
    mrs x0, SVCR
    ret

.balign 16
.globl tarwin_aarch64_sme_svcr_write
tarwin_aarch64_sme_svcr_write:
    bti c
    lsr x9, x0, #2
    cbnz x9, 9f                 /* Only architectural SM/ZA bits are state. */
    msr SVCR, x0
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.balign 16
.globl tarwin_aarch64_streaming_sve_vector_length
tarwin_aarch64_streaming_sve_vector_length:
    bti c
    rdsvl x0, #1
    ret

.balign 16
.globl tarwin_aarch64_streaming_sve_save
tarwin_aarch64_streaming_sve_save:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    mrs x17, SVCR
    tst x17, #1                 /* PSTATE.SM must be active. */
    b.eq 9f
    mrs x17, SMCR_EL2
    tst x17, #0x80000000        /* Streaming FA64 is outside this image. */
    b.ne 9f
    rdsvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    lsl x10, x9, #5             /* 32 z registers. */
    lsr x11, x9, #3             /* Predicate bytes per register. */
    lsl x12, x11, #4            /* 16 predicates, no streaming FFR. */
    add x14, x10, x12
    add x14, x14, #64
    cmp x1, x14
    b.lo 9f

    add x15, x0, #64
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    str z\n, [x15, #\n, MUL VL]
.endr
    add x15, x15, x10           /* Predicate image base. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    str p\n, [x15, #\n, MUL VL]
.endr

    stp xzr, xzr, [x0, #8]
    stp xzr, xzr, [x0, #24]
    stp xzr, xzr, [x0, #40]
    str xzr, [x0, #56]
    str x9, [x0, #0]            /* Publish the valid image last. */
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.balign 16
.globl tarwin_aarch64_streaming_sve_restore
tarwin_aarch64_streaming_sve_restore:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    mrs x17, SVCR
    tst x17, #1                 /* Incoming streaming mode is already live. */
    b.eq 9f
    mrs x17, SMCR_EL2
    tst x17, #0x80000000
    b.ne 9f
    rdsvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    ldr x14, [x0, #0]
    cmp x14, x9
    b.ne 9f
    ldp x14, x15, [x0, #8]
    orr x14, x14, x15
    ldp x15, x16, [x0, #24]
    orr x14, x14, x15
    orr x14, x14, x16
    ldp x15, x16, [x0, #40]
    orr x14, x14, x15
    orr x14, x14, x16
    ldr x15, [x0, #56]
    orr x14, x14, x15
    cbnz x14, 9f
    lsl x10, x9, #5
    lsr x11, x9, #3
    lsl x12, x11, #4
    add x14, x10, x12
    add x14, x14, #64
    cmp x1, x14
    b.lo 9f

    add x15, x0, #64
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ldr z\n, [x15, #\n, MUL VL]
.endr
    add x15, x15, x10           /* Predicate image base. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    ldr p\n, [x15, #\n, MUL VL]
.endr
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.balign 16
.globl tarwin_aarch64_sme_za_save
tarwin_aarch64_sme_za_save:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    mrs x17, SVCR
    tst x17, #2                 /* PSTATE.ZA must be active. */
    b.eq 9f
    mrs x17, SMCR_EL2
    tst x17, #0x40000000        /* EZT0 must expose the SME2 ZT0 state. */
    b.eq 9f
    rdsvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    mul x10, x9, x9             /* ZA is svl rows of svl bytes. */
    add x14, x10, #128          /* Header plus ZA plus 64-byte ZT0. */
    cmp x1, x14
    b.lo 9f

    mov w12, wzr
    add x15, x0, #64
0:  str za[w12, 0], [x15]
    add x15, x15, x9
    add w12, w12, #1
    cmp x12, x9
    b.ne 0b
    str zt0, [x15]

    stp xzr, xzr, [x0, #8]
    stp xzr, xzr, [x0, #24]
    stp xzr, xzr, [x0, #40]
    str xzr, [x0, #56]
    str x9, [x0, #0]            /* Publish the valid image last. */
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.balign 16
.globl tarwin_aarch64_sme_za_restore
tarwin_aarch64_sme_za_restore:
    bti c
    cbz x0, 9f
    tst x0, #15
    b.ne 9f
    mrs x17, SVCR
    tst x17, #2                 /* Incoming ZA mode is already live. */
    b.eq 9f
    mrs x17, SMCR_EL2
    tst x17, #0x40000000
    b.eq 9f
    rdsvl x9, #1
    cmp x9, #16
    b.lo 9f
    cmp x9, #256
    b.hi 9f
    tst x9, #15
    b.ne 9f
    ldr x14, [x0, #0]
    cmp x14, x9
    b.ne 9f
    ldp x14, x15, [x0, #8]
    orr x14, x14, x15
    ldp x15, x16, [x0, #24]
    orr x14, x14, x15
    orr x14, x14, x16
    ldp x15, x16, [x0, #40]
    orr x14, x14, x15
    orr x14, x14, x16
    ldr x15, [x0, #56]
    orr x14, x14, x15
    cbnz x14, 9f
    mul x10, x9, x9
    add x14, x10, #128
    cmp x1, x14
    b.lo 9f

    mov w12, wzr
    add x15, x0, #64
0:  ldr za[w12, 0], [x15]
    add x15, x15, x9
    add w12, w12, #1
    cmp x12, x9
    b.ne 0b
    ldr zt0, [x15]
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

.arch_extension nosme

/* Unprivileged user-copy primitives.  The labels at each access and fixup are
 * exported so the synchronous-abort dispatcher can recognize exactly one
 * expected faulting instruction and redirect ELR to the corresponding fixup.
 * No other fault in these routines is recoverable.
 */
.balign 16
.globl tarwin_aarch64_ldtr8
tarwin_aarch64_ldtr8:
    bti c
.globl tarwin_aarch64_ldtr8_access
tarwin_aarch64_ldtr8_access:
    ldtr x0, [x0]
    str x0, [x1]
    mov w0, #1
    ret
.globl tarwin_aarch64_ldtr8_fixup
tarwin_aarch64_ldtr8_fixup:
    mov w0, #0
    ret

.balign 16
.globl tarwin_aarch64_sttr8
tarwin_aarch64_sttr8:
    bti c
.globl tarwin_aarch64_sttr8_access
tarwin_aarch64_sttr8_access:
    sttr x1, [x0]
    mov w0, #1
    ret
.globl tarwin_aarch64_sttr8_fixup
tarwin_aarch64_sttr8_fixup:
    mov w0, #0
    ret

/* Fault-recoverable byte copies through user permissions.  x0 is the kernel
 * destination and x1 the user source for copyin; x0 is the user destination
 * and x1 the kernel source for copyout.  x2 is the byte count.  The caller has
 * already proven that the user span is inside the current process's valid user
 * range and that the kernel span is private writable/readable kernel memory;
 * these routines enforce only fail-closed zero/overflow shape and perform the
 * user side exclusively with LDTR/STTR.  A user fault redirects ELR to the
 * function's fixup, which returns zero to the copy caller.  Kernel-side faults
 * are deliberately not recoverable.
 *
 * When source and destination have the same low three address bits, the copy
 * first aligns both to eight bytes and then uses one unprivileged doubleword
 * access per eight bytes.  Otherwise it remains a byte copy: using an
 * unaligned unprivileged doubleword would depend on alignment-checking policy
 * that Tarwin does not grant user memory access to relax.
 */
.balign 16
.globl tarwin_aarch64_copyin
tarwin_aarch64_copyin:
    bti c
    cbz x2, 8f
    cbz x0, 9f
    cbz x1, 9f
    adds x3, x0, x2
    b.cs 9f
    adds x3, x1, x2
    b.cs 9f
    eor x3, x0, x1
    tst x3, #7
    b.ne 4f

1:  tst x1, #7
    b.eq 2f
.globl tarwin_aarch64_copyin_head_access
tarwin_aarch64_copyin_head_access:
    ldtrb w9, [x1]
    strb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 1b
    b 8f

2:  cmp x2, #8
    b.lo 3f
.globl tarwin_aarch64_copyin_chunk_access
tarwin_aarch64_copyin_chunk_access:
    ldtr x9, [x1]
    str x9, [x0]
    add x0, x0, #8
    add x1, x1, #8
    subs x2, x2, #8
    cmp x2, #8
    b.hs 2b

3:  cbz x2, 8f
.globl tarwin_aarch64_copyin_tail_access
tarwin_aarch64_copyin_tail_access:
    ldtrb w9, [x1]
    strb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 3b
    b 8f

4:  /* The relative alignment differs; no number of common leading bytes can
     * align both sides, so every user access stays byte granular.
     */
.globl tarwin_aarch64_copyin_byte_access
tarwin_aarch64_copyin_byte_access:
    ldtrb w9, [x1]
    strb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 4b

8:  mov w0, #1
    ret
9:
.globl tarwin_aarch64_copyin_fixup
tarwin_aarch64_copyin_fixup:
    mov w0, #0
    ret

.balign 16
.globl tarwin_aarch64_copyout
tarwin_aarch64_copyout:
    bti c
    cbz x2, 8f
    cbz x0, 9f
    cbz x1, 9f
    adds x3, x0, x2
    b.cs 9f
    adds x3, x1, x2
    b.cs 9f
    eor x3, x0, x1
    tst x3, #7
    b.ne 4f

1:  tst x0, #7
    b.eq 2f
    ldrb w9, [x1]
.globl tarwin_aarch64_copyout_head_access
tarwin_aarch64_copyout_head_access:
    sttrb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 1b
    b 8f

2:  cmp x2, #8
    b.lo 3f
    ldr x9, [x1]
.globl tarwin_aarch64_copyout_chunk_access
tarwin_aarch64_copyout_chunk_access:
    sttr x9, [x0]
    add x0, x0, #8
    add x1, x1, #8
    subs x2, x2, #8
    cmp x2, #8
    b.hs 2b

3:  cbz x2, 8f
    ldrb w9, [x1]
.globl tarwin_aarch64_copyout_tail_access
tarwin_aarch64_copyout_tail_access:
    sttrb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 3b
    b 8f

4:  /* See copyin: byte granularity is the exact conservative form when the
     * two sides can never become doubleword-aligned together.
     */
    ldrb w9, [x1]
.globl tarwin_aarch64_copyout_byte_access
tarwin_aarch64_copyout_byte_access:
    sttrb w9, [x0]
    add x0, x0, #1
    add x1, x1, #1
    subs x2, x2, #1
    cbnz x2, 4b

8:  mov w0, #1
    ret
9:
.globl tarwin_aarch64_copyout_fixup
tarwin_aarch64_copyout_fixup:
    mov w0, #0
    ret

/* Publish the exact link addresses expected by the exception dispatcher.
 * x0 is caller-owned storage for fourteen UInt64 words in the order defined
 * by ArmExpectedUserCopyFaults.  PC-relative address materialization keeps the
 * table correct for the kernel's linked base without a runtime relocation or
 * any dependence on Swift value layout.
 */
.balign 16
.globl tarwin_aarch64_populate_user_copy_faults
tarwin_aarch64_populate_user_copy_faults:
    bti c
    adrp x1, tarwin_aarch64_ldtr8_access
    add x1, x1, :lo12:tarwin_aarch64_ldtr8_access
    str x1, [x0, #0]
    adrp x1, tarwin_aarch64_ldtr8_fixup
    add x1, x1, :lo12:tarwin_aarch64_ldtr8_fixup
    str x1, [x0, #8]
    adrp x1, tarwin_aarch64_sttr8_access
    add x1, x1, :lo12:tarwin_aarch64_sttr8_access
    str x1, [x0, #16]
    adrp x1, tarwin_aarch64_sttr8_fixup
    add x1, x1, :lo12:tarwin_aarch64_sttr8_fixup
    str x1, [x0, #24]
    adrp x1, tarwin_aarch64_copyin_head_access
    add x1, x1, :lo12:tarwin_aarch64_copyin_head_access
    str x1, [x0, #32]
    adrp x1, tarwin_aarch64_copyin_chunk_access
    add x1, x1, :lo12:tarwin_aarch64_copyin_chunk_access
    str x1, [x0, #40]
    adrp x1, tarwin_aarch64_copyin_tail_access
    add x1, x1, :lo12:tarwin_aarch64_copyin_tail_access
    str x1, [x0, #48]
    adrp x1, tarwin_aarch64_copyin_byte_access
    add x1, x1, :lo12:tarwin_aarch64_copyin_byte_access
    str x1, [x0, #56]
    adrp x1, tarwin_aarch64_copyin_fixup
    add x1, x1, :lo12:tarwin_aarch64_copyin_fixup
    str x1, [x0, #64]
    adrp x1, tarwin_aarch64_copyout_head_access
    add x1, x1, :lo12:tarwin_aarch64_copyout_head_access
    str x1, [x0, #72]
    adrp x1, tarwin_aarch64_copyout_chunk_access
    add x1, x1, :lo12:tarwin_aarch64_copyout_chunk_access
    str x1, [x0, #80]
    adrp x1, tarwin_aarch64_copyout_tail_access
    add x1, x1, :lo12:tarwin_aarch64_copyout_tail_access
    str x1, [x0, #88]
    adrp x1, tarwin_aarch64_copyout_byte_access
    add x1, x1, :lo12:tarwin_aarch64_copyout_byte_access
    str x1, [x0, #96]
    adrp x1, tarwin_aarch64_copyout_fixup
    add x1, x1, :lo12:tarwin_aarch64_copyout_fixup
    str x1, [x0, #104]
    ret

/* Install the vector table. x0 must be the 2,048-byte-aligned physical or
 * translation-visible address of tarwin_aarch64_vectors in the active kernel
 * map, as appropriate for the caller's translation stage.
 */
.balign 16
.globl tarwin_aarch64_install_exception_vectors
tarwin_aarch64_install_exception_vectors:
    bti c
    tst x0, #0x7ff
    b.ne 9f
    msr vbar_el2, x0
    isb
    mov w0, #1
    ret
9:  mov w0, #0
    ret

.macro TARWIN_VECTOR_STUB number
tarwin_vector_stub_\number:
    /* Tarwin's mandatory CPU baseline includes FEAT_SB.  Stop user-to-kernel
     * speculative execution before the entry shim touches kernel memory.
     * The per-CPU branch-history mitigation runs in tarwin_vector_common
     * once the per-CPU block is addressable.
     */
    sb
    /* Close the nesting window before touching entry state. Dispatchers may
     * deliberately unmask interrupts after their frame exists, but entry must
     * not be interruptible between publishing the nesting count and moving to
     * the per-CPU exception stack. ERET restores the interrupted mask from
     * SPSR for the frame being resumed.
     */
    msr daifset, #0xf
    /* PSTATE.SSBS is part of the interrupted user context restored by ERET;
     * hardware does not impose it on kernel entry. Establish the mandatory
     * non-speculative-store-bypass kernel state before the first entry store.
     */
    msr ssbs, #1
    sub sp, sp, #TARWIN_VECTOR_TEMP
    stp x9, x10, [sp, #0]
    stp x11, x12, [sp, #16]
    stp x13, x14, [sp, #32]
    stp x15, x16, [sp, #48]
    str x17, [sp, #64]
    str x18, [sp, #72]
    mov x18, #\number
    b tarwin_vector_common
.endm

/* Vector order is architectural: current EL with SP0, current EL with SPx,
 * lower EL AArch64, lower EL AArch32; within each group sync, IRQ, FIQ,
 * SError.  The numeric kind handed to Swift is therefore the table slot.
 */
.balign 2048
.globl tarwin_aarch64_vectors
tarwin_aarch64_vectors:
    b tarwin_vector_stub_0
.balign 128
    b tarwin_vector_stub_1
.balign 128
    b tarwin_vector_stub_2
.balign 128
    b tarwin_vector_stub_3
.balign 128
    b tarwin_vector_stub_4
.balign 128
    b tarwin_vector_stub_5
.balign 128
    b tarwin_vector_stub_6
.balign 128
    b tarwin_vector_stub_7
.balign 128
    b tarwin_vector_stub_8
.balign 128
    b tarwin_vector_stub_9
.balign 128
    b tarwin_vector_stub_10
.balign 128
    b tarwin_vector_stub_11
.balign 128
    b tarwin_vector_stub_12
.balign 128
    b tarwin_vector_stub_13
.balign 128
    b tarwin_vector_stub_14
.balign 128
    b tarwin_vector_stub_15
.balign 128

TARWIN_VECTOR_STUB 0
TARWIN_VECTOR_STUB 1
TARWIN_VECTOR_STUB 2
TARWIN_VECTOR_STUB 3
TARWIN_VECTOR_STUB 4
TARWIN_VECTOR_STUB 5
TARWIN_VECTOR_STUB 6
TARWIN_VECTOR_STUB 7
TARWIN_VECTOR_STUB 8
TARWIN_VECTOR_STUB 9
TARWIN_VECTOR_STUB 10
TARWIN_VECTOR_STUB 11
TARWIN_VECTOR_STUB 12
TARWIN_VECTOR_STUB 13
TARWIN_VECTOR_STUB 14
TARWIN_VECTOR_STUB 15

/* Common exception entry.  The stub has preserved every register this entry
 * needs as a control temporary (x9...x18) in a 96-byte slot on the incoming
 * kernel stack and placed the vector-table slot in x18.  On the first nested
 * exception this CPU takes, entry moves to the per-CPU exception stack whose
 * top is published through TPIDR_EL1; nested exceptions continue on the same
 * stack.  Build the §8/§11 frame and save all scalar, floating-point and
 * vector state for the composition dispatcher.  Scalar state is restored
 * exactly if dispatch returns.  The live vector lane is not reloaded here:
 * kernel code runs with general-purpose registers only, and the deliberate
 * kernel floating-point bracket preserves the interrupted lane, so the lane
 * is already correct.  Reloading q registers would also destroy the upper
 * lanes of a live scalable vector on every exception return.  Fatal kernel
 * exceptions do not return.
 */
.balign 16
tarwin_vector_common:
    mov x10, x18                  /* vector-table slot */
    ldr x18, [sp, #72]            /* interrupted x18 */
    add x11, sp, #TARWIN_VECTOR_TEMP  /* interrupted kernel sp */
    mov sp, x11                   /* pop the temporary slot */
    sub x12, x11, #TARWIN_VECTOR_TEMP  /* temporary slot base */

    mrs x9, tpidr_el1
    cbz x9, tarwin_vector_no_percpu
    add x14, x9, #TARWIN_PERCPU_EXCEPTION_NESTING
1:  ldxr x13, [x14]
    mov x15, x13                  /* old nesting depth */
    add x13, x13, #1
    stxr w16, x13, [x14]
    cbnz w16, 1b
    cbnz x15, 2f
    ldr x13, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    cbz x13, tarwin_vector_no_percpu
    tst x13, #0xf
    b.ne tarwin_vector_no_percpu
    mov sp, x13
2:
    /* Exception entry sets PSTATE.TCO, suppressing allocation-tag checking.
     * When the per-CPU MTE word proves the machine-wide feature and kernel
     * synchronous checking have been activated, immediately re-enable checking
     * for this exception's kernel execution.  The gate is mandatory because the
     * TCO encoding does not exist before FEAT_MTE.  ERET restores the
     * interrupted PSTATE, including its TCO bit, from SPSR_EL2.
     */
    ldr x13, [x9, #TARWIN_PERCPU_MTE]
    tbz x13, #0, 21f
    msr tco, #0
    isb
21:

    sub sp, sp, #TARWIN_FRAME_ALLOC
    str x10, [sp, #TARWIN_FRAME_KIND]

    /* Tarwin §8.3: exceptions run on the per-CPU stack and on the shadow
     * stack beside it.  When this CPU's kernel runs on a guarded control
     * stack, keep the interrupted GCSPR_EL2 in the frame and, on the first
     * exception this CPU takes, continue on the exception shadow stack, which
     * is empty whenever the nesting count is zero.  A nested exception stays
     * on it.  The interrupted thread's shadow stack is therefore never
     * written by an exception, and one that overflowed is not needed to
     * report its own fault.  x15 is still the nesting depth before this
     * entry and x9 the per-CPU base.
     */
    str xzr, [sp, #TARWIN_FRAME_KERNEL_GCSPR]
    ldr x13, [x9, #TARWIN_PERCPU_USER_GCS]
    tbz x13, #TARWIN_PERCPU_GCS_KERNEL, 22f
    mrs x14, s3_4_c2_c5_1          /* GCSPR_EL2 */
    str x14, [sp, #TARWIN_FRAME_KERNEL_GCSPR]
    cbnz x15, 22f
    ldr x13, [x9, #TARWIN_PERCPU_EXCEPTION_GCS]
    cbz x13, tarwin_vector_no_percpu
    tst x13, #7
    b.ne tarwin_vector_no_percpu
    msr s3_4_c2_c5_1, x13          /* GCSPR_EL2 */
    isb
22:
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    ldr x13, [x12, #0]            /* interrupted x9 */
    stp x8, x13, [sp, #64]
    ldr x13, [x12, #8]            /* interrupted x10 */
    ldr x14, [x12, #16]           /* interrupted x11 */
    stp x13, x14, [sp, #80]
    ldr x13, [x12, #24]           /* interrupted x12 */
    ldr x14, [x12, #32]           /* interrupted x13 */
    stp x13, x14, [sp, #96]
    ldr x13, [x12, #40]           /* interrupted x14 */
    ldr x14, [x12, #48]           /* interrupted x15 */
    stp x13, x14, [sp, #112]
    ldr x13, [x12, #56]           /* interrupted x16 */
    ldr x14, [x12, #64]           /* interrupted x17 */
    stp x13, x14, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]

    /* Tarwin §18.4 and §25.8: apply this CPU's user-to-kernel branch-history
     * mitigation before the first indirect branch or return of the entry.
     * The per-CPU word was resolved from the train's CPU-model table by
     * `ArmEntrySpeculationControl`; heterogeneous cores carry different
     * words.  Bits 7:0 select the form (0 none, 1 FEAT_CLRBHB instruction,
     * 2 architected branch loop, 3 SMCCC_ARCH_WORKAROUND_3) and bits 23:8
     * hold the loop's iteration count.  x0...x8 and x13...x17 are already in
     * the frame, so the loop counter and the SMCCC result registers are free.
     * A word no form describes stops the CPU.  Every other path, including
     * same-EL entries and the unmitigated form, joins at one SB: a mispredicted selection branch therefore cannot carry
     * user-trained history past this point speculatively.
     */
    cmp x10, #8
    b.lo 29f                      /* same-EL entry: no user-trained history */
    ldr x13, [x9, #TARWIN_PERCPU_SPECULATION]
    and x14, x13, #0xff
    cmp x14, #TARWIN_SPECULATION_CLEAR_INSTRUCTION
    b.eq 25f
    cmp x14, #TARWIN_SPECULATION_BRANCH_LOOP
    b.eq 26f
    cmp x14, #TARWIN_SPECULATION_FIRMWARE
    b.eq 28f
    cbz x14, 29f
    b tarwin_vector_no_percpu     /* unknown form: stop, never run unmitigated */
25: hint #22                      /* CLRBHB */
    isb
    b 29f
26: ubfx x14, x13, #8, #16
    cbz x14, tarwin_vector_no_percpu  /* a zero-length loop clears nothing */
27: b 271f
271:
    subs x14, x14, #1
    b.ne 27b
    b 29f
28: mov w0, #0x3fff               /* SMCCC_ARCH_WORKAROUND_3 = 0x80003fff */
    movk w0, #0x8000, lsl #16
    smc #0                        /* SMCCC 1.1: x4...x17 are preserved */
29: sb

    cmp x10, #8
    b.hs 3f
    mov x9, x11                   /* same-EL exceptions resume this SP */
    b 4f
3:  mrs x9, sp_el0
4:  str x9, [sp, #TARWIN_FRAME_SP]
    mrs x9, elr_el2
    str x9, [sp, #TARWIN_FRAME_ELR]
    mrs x9, spsr_el2
    str x9, [sp, #TARWIN_FRAME_SPSR]
    mrs x9, esr_el2
    str x9, [sp, #TARWIN_FRAME_ESR]
    /* FAR_EL2 is syndrome evidence, not state restored by eret.  Keep it in
     * the entry-owned metadata word so a dispatcher can report the exact
     * faulting address required by Tarwin §11.4 without inventing a second
     * scan of live system registers after nested exceptions.
     */
    mrs x9, far_el2
    str x9, [sp, #TARWIN_FRAME_FAR]
    mrs x9, tpidr_el0
    str x9, [sp, #TARWIN_FRAME_TPIDR]
    mrs x9, fpcr
    str x9, [sp, #TARWIN_FRAME_FPCR]
    mrs x9, fpsr
    str x9, [sp, #TARWIN_FRAME_FPSR]
    /* GCSPR_EL0 is part of the interrupted user thread's control-flow state.
     * It is not banked by exception entry and would otherwise follow whichever
     * user thread last ran on this CPU.  Keep the field deterministic when the
     * machine-wide feature is absent; the per-CPU publication is the only safe
     * gate because the architected register does not exist before FEAT_GCS.
     */
    str xzr, [sp, #TARWIN_FRAME_USER_GCSPR]
    mrs x9, tpidr_el1
    cbz x9, tarwin_vector_no_percpu
    ldr x10, [x9, #TARWIN_PERCPU_USER_GCS]
    tbz x10, #TARWIN_PERCPU_GCS_USER, 1f
    mrs x11, s3_3_c2_c5_1          /* GCSPR_EL0 */
    str x11, [sp, #TARWIN_FRAME_USER_GCSPR]
1:  stp xzr, xzr, [sp, #TARWIN_FRAME_USER_POR]
    /* POR_EL0 is user-writable architectural state on a machine with
     * FEAT_S1POE even when the translation-overlay control itself is off.
     * It is not banked by exception entry, so it belongs to the interrupted
     * thread's frame exactly like TPIDR_EL0 and GCSPR_EL0.
     */
    tbz x10, #TARWIN_PERCPU_POE_USER, 2f
    mrs x11, s3_3_c10_c2_4         /* POR_EL0 */
    str x11, [sp, #TARWIN_FRAME_USER_POR]
2:  /* User PAC keys are process state, never kernel authority.  Once key
     * separation is published, restore the machine-wide kernel bank before
     * any composition call or PAC-protected kernel return path.  The frame
     * inherits only the active process-bank reference; because EL0 cannot
     * write the key registers, that immutable bank remains the interrupted
     * thread's exact user state and no secret key material enters the frame.
     */
    str xzr, [sp, #TARWIN_FRAME_USER_PAC_KEYS]
    tbz x10, #TARWIN_PERCPU_PAC_USER, .Ltarwin_kernel_pac_entry_done
    ldr x11, [x9, #TARWIN_PERCPU_USER_PAC_BANK]
    str x11, [sp, #TARWIN_FRAME_USER_PAC_KEYS]
    TARWIN_INSTALL_KERNEL_PAC_KEYS
.Ltarwin_kernel_pac_entry_done:
    stp q0, q1, [sp, #(TARWIN_FRAME_Q0 + 0)]
    stp q2, q3, [sp, #(TARWIN_FRAME_Q0 + 32)]
    stp q4, q5, [sp, #(TARWIN_FRAME_Q0 + 64)]
    stp q6, q7, [sp, #(TARWIN_FRAME_Q0 + 96)]
    stp q8, q9, [sp, #(TARWIN_FRAME_Q0 + 128)]
    stp q10, q11, [sp, #(TARWIN_FRAME_Q0 + 160)]
    stp q12, q13, [sp, #(TARWIN_FRAME_Q0 + 192)]
    stp q14, q15, [sp, #(TARWIN_FRAME_Q0 + 224)]
    stp q16, q17, [sp, #(TARWIN_FRAME_Q0 + 256)]
    stp q18, q19, [sp, #(TARWIN_FRAME_Q0 + 288)]
    stp q20, q21, [sp, #(TARWIN_FRAME_Q0 + 320)]
    stp q22, q23, [sp, #(TARWIN_FRAME_Q0 + 352)]
    stp q24, q25, [sp, #(TARWIN_FRAME_Q0 + 384)]
    stp q26, q27, [sp, #(TARWIN_FRAME_Q0 + 416)]
    stp q28, q29, [sp, #(TARWIN_FRAME_Q0 + 448)]
    stp q30, q31, [sp, #(TARWIN_FRAME_Q0 + 480)]

    mov x0, sp
    ldr x1, [sp, #TARWIN_FRAME_KIND]
    bl tarwin_aarch64_exception_dispatch

    /* Dispatch may unmask interrupts while handling them.  The exit path must
     * be atomic with respect to another entry: otherwise a fresh exception
     * after the nesting decrement could reuse the per-CPU stack and overwrite
     * the frame still being restored.  ERET restores the interrupted DAIF
     * from SPSR; masking here affects only the kernel's restore window.
     */
    msr daifset, #0xf

    /* Leave the per-CPU exception-stack generation before touching the
     * frame.  Exclusive instructions make the decrement exact even when the
     * dispatcher unmasked interrupts and a nested entry updated the count.
     */
    mrs x9, tpidr_el1
    cbz x9, tarwin_vector_no_percpu
    add x14, x9, #TARWIN_PERCPU_EXCEPTION_NESTING
1:  ldxr x13, [x14]
    cbz x13, tarwin_vector_no_percpu
    sub x13, x13, #1
    stxr w16, x13, [x14]
    cbnz w16, 1b

    /* Tarwin §12.9: the kernel is fully preemptible, and §8.3 runs exceptions
     * on this per-CPU stack, where nothing may sleep or switch threads: the
     * next first-level entry of this CPU reuses it.  So when the outermost
     * exception of this CPU returns and the composition has requested thread
     * work, the frame moves to the interrupted thread's own kernel stack and
     * the work runs there.  Kernel code that had IRQs masked is not
     * interrupted by thread work: it is in a section that must not be
     * preempted, and the request stays for the exception that returns to
     * code that can be.  x13 is the nesting depth just published.
     */
    cbnz x13, 6f
    ldr x10, [x9, #TARWIN_PERCPU_THREAD_WORK]
    cbz x10, 6f
    ldr x10, [sp, #TARWIN_FRAME_KIND]
    cmp x10, #8
    b.hs 7f
    cmp x10, #4
    b.lo 6f                       /* EL2 on SP_EL0 is no thread's state */
    ldr x11, [sp, #TARWIN_FRAME_SPSR]
    tbnz x11, #7, 6f              /* SPSR.I: interrupted with IRQs masked */
    ldr x11, [sp, #TARWIN_FRAME_SP]   /* below the interrupted kernel frame */
    b 8f
7:  ldr x11, [x9, #TARWIN_PERCPU_THREAD_STACK_TOP]
    cbz x11, tarwin_vector_no_percpu
8:  tst x11, #0xf
    b.ne tarwin_vector_no_percpu
    sub x11, x11, #TARWIN_FRAME_ALLOC
    mov x10, x11
    mov x12, sp
    mov x13, #TARWIN_FRAME_ALLOC
9:  ldp x14, x15, [x12], #16
    stp x14, x15, [x10], #16
    subs x13, x13, #16
    b.ne 9b
    /* The exception stack is free from here: the nesting count is zero and
     * the frame no longer lives on it. */
    mov sp, x11
    /* Thread work runs on the thread's own shadow stack as well: it may
     * switch threads, and the exception shadow stack belongs to the next
     * first-level entry of this CPU.  The pointer is the one this frame
     * interrupted; for a frame from user code that is where the thread's
     * kernel shadow stack stood when it last left the kernel. */
    ldr x12, [x9, #TARWIN_PERCPU_USER_GCS]
    tbz x12, #TARWIN_PERCPU_GCS_KERNEL, 10f
    ldr x12, [sp, #TARWIN_FRAME_KERNEL_GCSPR]
    cbz x12, tarwin_vector_no_percpu
    msr s3_4_c2_c5_1, x12          /* GCSPR_EL2 */
    isb
10: mov x0, sp
    ldr x1, [sp, #TARWIN_FRAME_KIND]
    bl tarwin_aarch64_thread_work
    /* The work may return with interrupts unmasked, and on another CPU. */
    msr daifset, #0xf
6:
    mov x9, sp                    /* frame base; x9 is restored last */
    ldr x10, [x9, #TARWIN_FRAME_KIND]
    cmp x10, #8
    b.lo 3f
    ldr x10, [x9, #TARWIN_FRAME_SP]
    msr sp_el0, x10
3:  ldr x10, [x9, #TARWIN_FRAME_ELR]
    msr elr_el2, x10
    ldr x10, [x9, #TARWIN_FRAME_SPSR]
    msr spsr_el2, x10
    ldr x10, [x9, #TARWIN_FRAME_TPIDR]
    msr tpidr_el0, x10
    ldr x10, [x9, #TARWIN_FRAME_FPCR]
    msr fpcr, x10
    ldr x10, [x9, #TARWIN_FRAME_FPSR]
    msr fpsr, x10
    /* Restore the user continuation pointer only when the machine-wide GCS
     * gate is published.  A lower-EL return with a zero pointer is invalid
     * composition state: every user thread owns nonzero guarded §11.3 control
     * storage, so entering it without that storage would silently strip the
     * backward-edge protection the process was proved to have.  Same-EL frames
     * may legitimately capture the reset value before the first user thread;
     * they restore the value they captured.
     */
    mrs x10, tpidr_el1
    cbz x10, tarwin_vector_no_percpu
    ldr x11, [x10, #TARWIN_PERCPU_USER_GCS]
    /* Return to the kernel shadow stack this frame interrupted.  After
     * thread work the register already holds that value, since the work's
     * calls and returns balance; a nested frame holds a pointer into the
     * exception shadow stack.  No call follows before eret, so nothing is
     * pushed after this write.  A zero pointer under the gate means the
     * guarded control stack was turned on inside an exception, which the
     * enable routine's contract excludes.
     */
    tbz x11, #TARWIN_PERCPU_GCS_KERNEL, 11f
    ldr x12, [x9, #TARWIN_FRAME_KERNEL_GCSPR]
    cbz x12, tarwin_vector_no_percpu
    msr s3_4_c2_c5_1, x12          /* GCSPR_EL2 */
11: tbz x11, #TARWIN_PERCPU_GCS_USER, 1f
    ldr x12, [x9, #TARWIN_FRAME_USER_GCSPR]
    ldr x13, [x9, #TARWIN_FRAME_KIND]
    cmp x13, #8
    b.hs 2f
    b 3f
2:  cbz x12, tarwin_vector_no_percpu
3:  msr s3_3_c2_c5_1, x12          /* GCSPR_EL0 */
1:  tbz x11, #TARWIN_PERCPU_POE_USER, 12f
    ldr x12, [x9, #TARWIN_FRAME_USER_POR]
    msr s3_3_c10_c2_4, x12         /* POR_EL0 */
12: tbz x11, #TARWIN_PERCPU_PAC_USER, .Ltarwin_user_pac_return_done
    ldr x13, [x9, #TARWIN_FRAME_KIND]
    cmp x13, #8
    b.lo .Ltarwin_user_pac_return_done  /* same-EL frames interrupted kernel keys */
    /* A lower-EL return restores the runnable thread's immutable process
     * bank by reference.  No key bytes enter the frame; validating the bank
     * shape here keeps a missing binding fatal rather than silently running
     * the process under kernel or zero keys.
     */
    TARWIN_INSTALL_USER_PAC_KEYS x9, x10, tarwin_vector_no_percpu
.Ltarwin_user_pac_return_done:
    /* Do not reload q0...q31 here.  The frame copy above is evidence for the
     * dispatcher, not a write-back cache: the kernel's general-register
     * profile and the floating-point bracket keep the live lane exact while
     * this exception runs.  An AArch64 write to a q register zeroes the upper
     * lanes of the corresponding scalable z register, so these loads would
     * silently destroy live SVE state on every syscall, interrupt or fault
     * return.  Context switches deliberately restore the ordinary lane with
     * tarwin_aarch64_context_switch before restoring the extended lane.
     */

    ldp x0, x1, [x9, #0]
    ldp x2, x3, [x9, #16]
    ldp x4, x5, [x9, #32]
    ldp x6, x7, [x9, #48]
    ldr x8, [x9, #64]
    ldp x10, x11, [x9, #80]
    ldp x12, x13, [x9, #96]
    ldp x14, x15, [x9, #112]
    ldr x17, [x9, #136]
    ldp x18, x19, [x9, #144]
    ldp x20, x21, [x9, #160]
    ldp x22, x23, [x9, #176]
    ldp x24, x25, [x9, #192]
    ldp x26, x27, [x9, #208]
    ldp x28, x29, [x9, #224]
    ldr x30, [x9, #240]

    /* x16 is the final control temporary.  Same-EL exceptions must resume
     * the interrupted kernel SP explicitly: the exception frame was built on
     * the separate per-CPU stack, so eret does not implicitly repair SP_EL2.
     * Lower-EL returns leave SP_EL2 at the top of the stack this frame was
     * on, the per-CPU exception stack or the thread's kernel stack after
     * thread work; the next entry uses the published per-CPU top regardless.
     */
    ldr x16, [x9, #TARWIN_FRAME_KIND]
    cmp x16, #8
    b.hs 4f
    ldr x16, [x9, #TARWIN_FRAME_SP]
    mov sp, x16
    b 5f
4:  add sp, sp, #TARWIN_FRAME_ALLOC
5:  ldr x16, [x9, #128]
    ldr x9, [x9, #72]
    eret

tarwin_vector_no_percpu:
    msr daifset, #0xf
0:  wfi
    b 0b

/* Enter EL0 with one complete frame.  x0 is the 16-byte-aligned frame and x1
 * the 16-byte-aligned kernel stack top that becomes SP_EL2 while user code
 * runs.  Interrupts must already be masked; the frame's SPSR controls the
 * interrupted state.  This primitive does not return.
 */
.balign 16
.globl tarwin_aarch64_eret_frame
tarwin_aarch64_eret_frame:
    bti c
    /* The primitive's contract requires interrupts masked; enforce that
     * invariant here because every following instruction is a non-restartable
     * transition into the user frame.  The frame's SPSR determines the DAIF
     * state with which EL0 resumes.
     */
    msr daifset, #0xf
    mov x18, x0
    mov sp, x1
    ldr x10, [x18, #TARWIN_FRAME_SP]
    msr sp_el0, x10
    ldr x10, [x18, #TARWIN_FRAME_ELR]
    msr elr_el2, x10
    ldr x10, [x18, #TARWIN_FRAME_SPSR]
    msr spsr_el2, x10
    ldr x10, [x18, #TARWIN_FRAME_TPIDR]
    msr tpidr_el0, x10
    ldr x10, [x18, #TARWIN_FRAME_FPCR]
    msr fpcr, x10
    ldr x10, [x18, #TARWIN_FRAME_FPSR]
    msr fpsr, x10
    /* First user entry follows the same machine-wide GCS gate as exception
     * return.  The frame carries the validated initial continuation pointer;
     * zero is never a valid user control stack and is fatal composition state,
     * not a user-enterable approximation.
     */
    mrs x10, tpidr_el1
    cbz x10, tarwin_aarch64_bad_frame
    ldr x11, [x10, #TARWIN_PERCPU_USER_GCS]
    tbz x11, #TARWIN_PERCPU_GCS_USER, 1f
    ldr x12, [x18, #TARWIN_FRAME_USER_GCSPR]
    cbz x12, tarwin_aarch64_bad_frame
    msr s3_3_c2_c5_1, x12          /* GCSPR_EL0 */
1:  tbz x11, #TARWIN_PERCPU_POE_USER, 2f
    ldr x12, [x18, #TARWIN_FRAME_USER_POR]
    msr s3_3_c10_c2_4, x12         /* POR_EL0 */
2:  tbz x11, #TARWIN_PERCPU_PAC_USER, .Ltarwin_user_pac_first_done
    /* The final user-return transition installs the process bank selected
     * by the security composition.  The frame holds its pinned kernel address
     * only, so missing or zero key material stops before EL0 rather than
     * silently collapsing process separation into the kernel bank. */
    TARWIN_INSTALL_USER_PAC_KEYS x18, x10, tarwin_aarch64_bad_frame
.Ltarwin_user_pac_first_done:
    ldp q0, q1, [x18, #(TARWIN_FRAME_Q0 + 0)]
    ldp q2, q3, [x18, #(TARWIN_FRAME_Q0 + 32)]
    ldp q4, q5, [x18, #(TARWIN_FRAME_Q0 + 64)]
    ldp q6, q7, [x18, #(TARWIN_FRAME_Q0 + 96)]
    ldp q8, q9, [x18, #(TARWIN_FRAME_Q0 + 128)]
    ldp q10, q11, [x18, #(TARWIN_FRAME_Q0 + 160)]
    ldp q12, q13, [x18, #(TARWIN_FRAME_Q0 + 192)]
    ldp q14, q15, [x18, #(TARWIN_FRAME_Q0 + 224)]
    ldp q16, q17, [x18, #(TARWIN_FRAME_Q0 + 256)]
    ldp q18, q19, [x18, #(TARWIN_FRAME_Q0 + 288)]
    ldp q20, q21, [x18, #(TARWIN_FRAME_Q0 + 320)]
    ldp q22, q23, [x18, #(TARWIN_FRAME_Q0 + 352)]
    ldp q24, q25, [x18, #(TARWIN_FRAME_Q0 + 384)]
    ldp q26, q27, [x18, #(TARWIN_FRAME_Q0 + 416)]
    ldp q28, q29, [x18, #(TARWIN_FRAME_Q0 + 448)]
    ldp q30, q31, [x18, #(TARWIN_FRAME_Q0 + 480)]
    ldp x0, x1, [x18, #0]
    ldp x2, x3, [x18, #16]
    ldp x4, x5, [x18, #32]
    ldp x6, x7, [x18, #48]
    ldp x8, x9, [x18, #64]
    ldp x10, x11, [x18, #80]
    ldp x12, x13, [x18, #96]
    ldp x14, x15, [x18, #112]
    ldp x16, x17, [x18, #128]
    ldr x19, [x18, #152]
    ldp x20, x21, [x18, #160]
    ldp x22, x23, [x18, #176]
    ldp x24, x25, [x18, #192]
    ldp x26, x27, [x18, #208]
    ldp x28, x29, [x18, #224]
    ldr x30, [x18, #240]
    ldr x18, [x18, #144]
    eret

/* Invalid first-entry composition is unrecoverable before there is a user
 * thread or a valid kernel continuation to which control could be returned.
 * Keep the CPU offline with every architected exception masked.
 */
tarwin_aarch64_bad_frame:
    msr daifset, #0xf
0:  wfi
    b 0b

/* PSCI SMC conduit.  The caller validates function IDs and owns concurrency. */
.balign 16
.globl tarwin_psci_smc
tarwin_psci_smc:
    bti c
    dsb sy
    smc #0
    isb
    ret

/* void tarwin_aarch64_smccc_call(fid, a, b, c, uint64_t results[4]): one
 * call of the SMC calling convention whose four result registers the caller
 * reads (the TRNG firmware interface returns entropy in x1-x3).  The result
 * pointer is kept in x19 across the call: the convention preserves x4-x17
 * only from version 1.1, and firmware older than that must not be able to
 * redirect the store.  x4-x7 are passed as zero so no stale kernel value
 * reaches firmware as an argument. */
.balign 16
.globl tarwin_aarch64_smccc_call
tarwin_aarch64_smccc_call:
    bti c
    str x19, [sp, #-16]!
    mov x19, x4
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    mov x7, xzr
    dsb sy
    smc #0
    isb
    stp x0, x1, [x19]
    stp x2, x3, [x19, #16]
    ldr x19, [sp], #16
    ret

/* uint64_t tarwin_aarch64_rmi_call(fid, x1..x7, uint64_t results[8]): one
 * SMCCC 1.3-or-later RMI invocation. The scalar register positions already
 * match the SMC exactly; the ninth C argument, the result pointer, is the
 * first stack argument. It is moved to x19 before the call because firmware
 * is only architecturally bound to preserve x4-x17 and must never control
 * where evidence is written. All eight result registers are captured: newer
 * RMI range commands report progress or count evidence in x4-x7. */
.balign 16
.globl tarwin_aarch64_rmi_call
tarwin_aarch64_rmi_call:
    bti c
    str x19, [sp, #-16]!
    ldr x19, [sp, #16]
    dsb sy
    smc #0
    isb
    stp x0, x1, [x19]
    stp x2, x3, [x19, #16]
    stp x4, x5, [x19, #32]
    stp x6, x7, [x19, #48]
    mov x0, #1
    ldr x19, [sp], #16
    ret

/* Fully witnessed translation-root replacement.  In addition to the two root
 * values, the caller supplies the exact machine-wide TCR, TCR2 (or all ones
 * when TCR2 is absent), PIR/PIRE0 and MAIR values constructed by
 * ArmEL2TranslationConfiguration.  The switch is valid only with every DAIF
 * exception class masked, PAN active, SPSEL=1, the MMU already enabled in the
 * VHE host regime, and all live kernel execution state in the high half.
 * x8 is an internal direct/guarded discriminator, not an argument.
 */
.balign 16
tarwin_w1_switch_configured_common:
    mrs x7, CurrentEL
    cmp x7, #8
    b.ne 90f
    mov x7, #((1 << 27) | (1 << 31))
    movk x7, #(1 << 2), lsl #32  /* HCR bit 34 in the upper word. */
    mrs x9, hcr_el2
    and x10, x9, x7
    cmp x10, x7
    b.ne 90f
    mrs x7, sctlr_el2
    tbz x7, #0, 90f              /* SCTLR_EL2.M */
    mrs x7, spsel
    cbz x7, 90f
    mrs x7, daif
    and x7, x7, #0x3c0
    cmp x7, #0x3c0
    b.ne 90f
    mrs x7, pan
    cbz x7, 90f

    /* Both physical roots are nonzero, distinct and 16 KiB aligned.  The
     * user value may carry an ASID in bits [63:48], so extract its low 48
     * bits before testing the physical root itself.  The host TTBR1 witness
     * never carries high tag bits.
     */
    orr x7, x0, x1
    tst x7, #0x3fff
    b.ne 90f
    lsl x7, x0, #16
    lsr x7, x7, #16
    cbz x7, 90f
    cmp x7, x1
    b.eq 90f
    cbz x1, 90f
    lsr x7, x1, #48
    cbnz x7, 90f

    /* Root switching must never inherit a different translation or memory-
     * attribute meaning.  TCR2 is skipped only for the direct layout on a
     * pre-FEAT_TCR2 machine, represented by an all-ones witness.
     */
    mrs x7, tcr_el2
    cmp x7, x2
    b.ne 90f
    mrs x7, mair_el2
    cmp x7, x6
    b.ne 90f
    mov x7, #-1
    cmp x3, x7
    b.eq 91f
    mrs x7, s3_4_c2_c0_3          /* TCR2_EL2 */
    cmp x7, x3
    b.ne 90f
91: cbz x8, 92f
    /* The guarded layout is exactly the indirection layout: TCR2_EL2.PIE
     * must be set or the PIR/PIRE0 witnesses below are meaningless. Other
     * bits of the witness, the machine-wide permission-overlay enable among
     * them, are configuration state already pinned against the live register
     * above, not layout evidence.
     */
    tst x3, #2                    /* TCR2_EL2.PIE */
    b.eq 90f
    mrs x7, s3_4_c10_c2_3         /* PIR_EL2 */
    cmp x7, x4
    b.ne 90f
    mrs x7, s3_4_c10_c2_2         /* PIRE0_EL2 */
    cmp x7, x5
    b.ne 90f
92:
    /* The immutable host root witness is the live upper-half root.  Kernel
     * execution, return state, vectors and per-CPU memory must already be in
     * the high half; otherwise replacing the lower root could resume through
     * an unmapped or wrongly typed kernel address.
     */
    mrs x7, s3_4_c2_c0_1          /* TTBR1_EL2 */
    cmp x7, x1
    b.ne 90f
    mov x7, #0xffff800000000000
    adr x9, .
    cmp x9, x7
    b.lo 90f
    cmp x30, x7
    b.lo 90f
    mov x9, sp
    cmp x9, x7
    b.lo 90f
    mrs x9, vbar_el2
    cmp x9, x7
    b.lo 90f
    mrs x9, tpidr_el1
    cmp x9, x7
    b.lo 90f

    dsb ishst
    msr ttbr0_el2, x0
    isb
    mov w0, #1
    ret
90: mov w0, #0
    ret

.balign 16
.globl tarwin_w1_switch_user_root_configured
tarwin_w1_switch_user_root_configured:
    bti c
    mov x8, #0
    b tarwin_w1_switch_configured_common

.balign 16
.globl tarwin_w1_switch_guarded_root_configured
tarwin_w1_switch_guarded_root_configured:
    bti c
    mov x8, #1
    b tarwin_w1_switch_configured_common

/* Translation-root primitives used by RootSwitch.swift.  VHE places user and
 * kernel stage-one translations in the EL2&0 regime.  User-root replacement
 * never mutates the immutable host root: x1 is a witness that must equal the
 * live TTBR1_EL2 before TTBR0_EL2 changes.  The unconfigured forms are a
 * compatibility boundary for early probes; new composition uses the fully
 * witnessed configured operations above.
 */
.balign 16
tarwin_w1_switch_common:
    mrs x2, s3_4_c2_c0_1
    cmp x2, x1
    b.ne 9f
    dsb ishst
    msr ttbr0_el2, x0
    isb
    mov w0, #1
    ret
9:  mov w0, #0
    ret

.balign 16
.globl tarwin_w1_switch_user_root
tarwin_w1_switch_user_root:
    bti c
    /* The unlabelled compatibility entry supplies no ASID.  It uses ASID
     * zero for every process, so correctness across address spaces requires
     * invalidating the local lower-half translations before publication.
     * ASID-aware callers use the tagged entry below and retain translations.
     */
    tlbi vmalle1is
    dsb ish
    b tarwin_w1_switch_common

.balign 16
.globl tarwin_w1_switch_user_root_tagged
tarwin_w1_switch_user_root_tagged:
    bti c
    b tarwin_w1_switch_common

.balign 16
.globl tarwin_w1_switch_guarded_root
tarwin_w1_switch_guarded_root:
    bti c
    tlbi vmalle1is
    dsb ish
    b tarwin_w1_switch_common

.balign 16
.globl tarwin_w1_switch_guarded_root_tagged
tarwin_w1_switch_guarded_root_tagged:
    bti c
    b tarwin_w1_switch_common

/* Check one writable host translation with AT S1E2W.  x0 is the expected host
 * root witness, x1 the host virtual frame, x2 its physical frame.  Success
 * requires the active TTBR1 witness, a successful writable translation and a
 * matching 16 KiB-aligned output address.
 */
.balign 16
.globl tarwin_w1_check_host_write
tarwin_w1_check_host_write:
    bti c
    mrs x3, s3_4_c2_c0_1
    cmp x3, x0
    b.ne 9f
    at s1e2w, x1
    isb
    mrs x3, par_el1
    tbnz x3, #0, 9f
    movz x4, #0xf000
    movk x4, #0xffff, lsl #16
    movk x4, #0xffff, lsl #32
    and x4, x3, x4
    cmp x4, x2
    b.ne 9f
    mov w0, #1
    ret
9:  mov w0, #0
    ret


/* Save and mask all architected exception classes.  The result is the prior
 * DAIF value; restoring it with tarwin_aarch64_daif_write is the only way to
 * re-enable interrupts, so callers cannot accidentally drop a nested mask.
 */
.balign 16
.globl tarwin_aarch64_daif_mask
tarwin_aarch64_daif_mask:
    bti c
    mrs x0, daif
    msr daifset, #0xf
    ret

.balign 16
.globl tarwin_aarch64_daif_read
tarwin_aarch64_daif_read:
    bti c
    mrs x0, daif
    ret

.balign 16
.globl tarwin_aarch64_daif_write
tarwin_aarch64_daif_write:
    bti c
    msr daif, x0
    isb
    ret

/* TPIDR_EL1 is Tarwin's per-CPU base (Tarwin §8.4).  The user thread pointer
 * remains TPIDR_EL0 and is part of the exception frame. */
.balign 16
.globl tarwin_aarch64_read_percpu_base
tarwin_aarch64_read_percpu_base:
    bti c
    mrs x0, tpidr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_percpu_base
tarwin_aarch64_write_percpu_base:
    bti c
    msr tpidr_el1, x0
    isb
    ret

/* CPU identity and architectural clock facts. */
.balign 16
.globl tarwin_aarch64_read_mpidr
tarwin_aarch64_read_mpidr:
    bti c
    mrs x0, mpidr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_cntfrq
tarwin_aarch64_read_cntfrq:
    bti c
    mrs x0, cntfrq_el0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntvct
tarwin_aarch64_read_cntvct:
    bti c
    isb
    mrs x0, cntvct_el0
    ret

/* Physical-counter and EL2 physical-timer primitives.  The kernel programs
 * CNTHP (not the EL1 physical timer owned by a guest or lower-level runtime)
 * for host deadlines.  Swift validates control policy; writes carry the ISB
 * needed before depending on the newly programmed comparator state.
 */
.balign 16
.globl tarwin_aarch64_read_cntpct
tarwin_aarch64_read_cntpct:
    bti c
    isb
    mrs x0, cntpct_el0
    ret

/* Counter access and offset controls of the fixed EL2&0 host regime.  They
 * are separate from CNTHP deadline control: CNTHCTL owns which counter and
 * timer registers EL0 may use, while CNTVOFF is exact machine evidence. In
 * the fixed E2H+TGE host regime it is not subtracted from direct host or
 * user counter reads.  Writes carry ISB before any
 * subsequent counter read or user return depends on the new state.
 */
.balign 16
.globl tarwin_aarch64_read_cnthctl
tarwin_aarch64_read_cnthctl:
    bti c
    mrs x0, cnthctl_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cnthctl
tarwin_aarch64_write_cnthctl:
    bti c
    msr cnthctl_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntkctl
tarwin_aarch64_read_cntkctl:
    bti c
    mrs x0, cntkctl_el1
    ret

.globl tarwin_aarch64_write_cntkctl
tarwin_aarch64_write_cntkctl:
    bti c
    msr cntkctl_el1, x0
    isb
    ret

.globl tarwin_aarch64_read_cntvoff
tarwin_aarch64_read_cntvoff:
    bti c
    mrs x0, cntvoff_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cntvoff
tarwin_aarch64_write_cntvoff:
    bti c
    msr cntvoff_el2, x0
    isb
    ret

/* Lower-level architectural timer register frames.  The hypervisor owns
 * their context switching: CVAL is the migration-stable compare state, TVAL
 * is a dynamic relative view, and CTL carries only ENABLE/IMASK as input
 * because ISTATUS is derived machine output.  Writes carry the ISB needed
 * before depending on newly programmed timer state or returning toward a
 * lower exception level.
 */
.balign 16
.globl tarwin_aarch64_read_cntv_ctl
tarwin_aarch64_read_cntv_ctl:
    bti c
    mrs x0, cntv_ctl_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntv_ctl
tarwin_aarch64_write_cntv_ctl:
    bti c
    msr cntv_ctl_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntv_cval
tarwin_aarch64_read_cntv_cval:
    bti c
    mrs x0, cntv_cval_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntv_cval
tarwin_aarch64_write_cntv_cval:
    bti c
    msr cntv_cval_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntv_tval
tarwin_aarch64_read_cntv_tval:
    bti c
    mrs x0, cntv_tval_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntv_tval
tarwin_aarch64_write_cntv_tval:
    bti c
    msr cntv_tval_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntp_ctl
tarwin_aarch64_read_cntp_ctl:
    bti c
    mrs x0, cntp_ctl_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntp_ctl
tarwin_aarch64_write_cntp_ctl:
    bti c
    msr cntp_ctl_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntp_cval
tarwin_aarch64_read_cntp_cval:
    bti c
    mrs x0, cntp_cval_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntp_cval
tarwin_aarch64_write_cntp_cval:
    bti c
    msr cntp_cval_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntp_tval
tarwin_aarch64_read_cntp_tval:
    bti c
    mrs x0, cntp_tval_el0
    ret

.balign 16
.globl tarwin_aarch64_write_cntp_tval
tarwin_aarch64_write_cntp_tval:
    bti c
    msr cntp_tval_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cnthp_ctl
tarwin_aarch64_read_cnthp_ctl:
    bti c
    mrs x0, cnthp_ctl_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cnthp_ctl
tarwin_aarch64_write_cnthp_ctl:
    bti c
    msr cnthp_ctl_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cnthp_cval
tarwin_aarch64_read_cnthp_cval:
    bti c
    mrs x0, cnthp_cval_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cnthp_cval
tarwin_aarch64_write_cnthp_cval:
    bti c
    msr cnthp_cval_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_write_cnthp_tval
tarwin_aarch64_write_cnthp_tval:
    bti c
    msr cnthp_tval_el2, x0
    isb
    ret

/* FEAT_RNG architectural entropy registers.  These entry points are valid
 * only after machine-wide feature admission; executing them without that
 * proof is a composition bug because the register encodings do not exist on
 * earlier hardware.  A read can transiently fail: the architecture reports
 * success as NZCV=0 and failure as NZCV=0b0100, while the output register is
 * unspecified on failure.  x0 therefore names one aligned output word and the
 * returned value is the exact success boolean sampled before any subsequent
 * flag-changing instruction.  The output word is written only after a
 * successful read; callers must ignore it when zero is returned.  RNDRRS is
 * the reseeding form used when the kernel needs fresh-conditioned entropy
 * rather than merely another output word.
 */
.balign 16
.globl tarwin_aarch64_rndr_checked
tarwin_aarch64_rndr_checked:
    bti c
    mrs x2, rndr
    cset x1, ne
    cbz x1, 1f
    str x2, [x0]
1:  mov x0, x1
    ret

.balign 16
.globl tarwin_aarch64_rndrrs_checked
tarwin_aarch64_rndrrs_checked:
    bti c
    mrs x2, rndrrs
    cset x1, ne
    cbz x1, 1f
    str x2, [x0]
1:  mov x0, x1
    ret

/* Fill seventeen words in the exact order consumed by ArmProcessorFeatures:
 * the original twelve architectural identity words followed by ID_AA64PFR2,
 * ID_AA64ZFR0, ID_AA64SMFR0, ID_AA64MMFR3 and ID_AA64MMFR4.  x0 is
 * private writable kernel storage.  The ZFR0/SMFR0 encodings are spelled
 * numerically so the assembler does not require the optional SVE/SME target
 * features merely to read the architected feature-reporting registers.
 *
 * Concrete order:
 *   0 CurrentEL, 1 PFR0, 2 PFR1, 3 ISAR0, 4 ISAR1, 5 ISAR2,
 *   6 MMFR0, 7 MMFR1, 8 MMFR2, 9 CNTFRQ, 10 MIDR, 11 MPIDR,
 *   12 PFR2, 13 ZFR0, 14 SMFR0, 15 MMFR3, 16 MMFR4.
 */
.balign 16
.globl tarwin_aarch64_read_id_registers
tarwin_aarch64_read_id_registers:
    bti c
    mrs x2, CurrentEL
    str x2, [x0, #0]
    mrs x2, id_aa64pfr0_el1
    str x2, [x0, #8]
    mrs x2, id_aa64pfr1_el1
    str x2, [x0, #16]
    mrs x2, id_aa64isar0_el1
    str x2, [x0, #24]
    mrs x2, id_aa64isar1_el1
    str x2, [x0, #32]
    mrs x2, id_aa64isar2_el1
    str x2, [x0, #40]
    mrs x2, id_aa64mmfr0_el1
    str x2, [x0, #48]
    mrs x2, id_aa64mmfr1_el1
    str x2, [x0, #56]
    mrs x2, id_aa64mmfr2_el1
    str x2, [x0, #64]
    mrs x2, cntfrq_el0
    str x2, [x0, #72]
    mrs x2, midr_el1
    str x2, [x0, #80]
    mrs x2, mpidr_el1
    str x2, [x0, #88]
    mrs x2, id_aa64pfr2_el1
    str x2, [x0, #96]
    mrs x2, s3_0_c0_c4_4            /* ID_AA64ZFR0_EL1 */
    str x2, [x0, #104]
    mrs x2, s3_0_c0_c4_5            /* ID_AA64SMFR0_EL1 */
    str x2, [x0, #112]
    mrs x2, id_aa64mmfr3_el1
    str x2, [x0, #120]
    mrs x2, id_aa64mmfr4_el1
    str x2, [x0, #128]
    ret

/* Raw EL2 control registers.  Swift constructs complete values from CPU
 * feature evidence; this primitive never merges caller bits with unknown
 * firmware state silently.  A write is followed by the required ISB.
 */
.balign 16
.globl tarwin_aarch64_read_hcr
tarwin_aarch64_read_hcr:
    bti c
    mrs x0, hcr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_hcr
tarwin_aarch64_write_hcr:
    bti c
    msr hcr_el2, x0
    isb
    ret

/* Stage-two translation control and root/VMID selection.  Swift constructs
 * exact complete values and validates the descriptor geometry before any
 * write; the register operations themselves never synthesize or merge bits.
 * Writes carry ISB so a following guest regime transition observes them.
 */
.balign 16
.globl tarwin_aarch64_read_vtcr
tarwin_aarch64_read_vtcr:
    bti c
    mrs x0, vtcr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_vtcr
tarwin_aarch64_write_vtcr:
    bti c
    msr vtcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_vttbr
tarwin_aarch64_read_vttbr:
    bti c
    mrs x0, vttbr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_vttbr
tarwin_aarch64_write_vttbr:
    bti c
    msr vttbr_el2, x0
    isb
    ret

/* FEAT_S2PIE and FEAT_S2POE permission registers.  They are optional at
 * execution time, so use the architectural encodings rather than requiring
 * the assembler to name them.  Swift gates every call on machine-wide feature
 * evidence; writes carry ISB before dependent translation use. */
.balign 16
.globl tarwin_aarch64_read_s2pir
tarwin_aarch64_read_s2pir:
    bti c
    mrs x0, s3_4_c10_c2_5
    ret

.balign 16
.globl tarwin_aarch64_write_s2pir
tarwin_aarch64_write_s2pir:
    bti c
    msr s3_4_c10_c2_5, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_s2por
tarwin_aarch64_read_s2por:
    bti c
    mrs x0, s3_0_c10_c2_5
    ret

.balign 16
.globl tarwin_aarch64_write_s2por
tarwin_aarch64_write_s2por:
    bti c
    msr s3_0_c10_c2_5, x0
    isb
    ret

/* FEAT_HDBSS dirty-state tracking structure registers.  Swift validates the
 * complete base/size and producer encodings before a write; these routines
 * only move exact machine state.  Writes carry ISB so a following use of the
 * stage-two regime observes the structure controls.
 */
.balign 16
.globl tarwin_aarch64_read_hdbssbr
tarwin_aarch64_read_hdbssbr:
    bti c
    mrs x0, hdbssbr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_hdbssbr
tarwin_aarch64_write_hdbssbr:
    bti c
    msr hdbssbr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_hdbssprod
tarwin_aarch64_read_hdbssprod:
    bti c
    mrs x0, hdbssprod_el2
    ret

.balign 16
.globl tarwin_aarch64_write_hdbssprod
tarwin_aarch64_write_hdbssprod:
    bti c
    msr hdbssprod_el2, x0
    isb
    ret

/* FEAT_AMUv1 activity-monitor counter reads.  The counters are read-only
 * machine evidence at every exception level that may access them; there is
 * nothing to write and nothing to synchronize, so no ISB is needed.  Swift
 * gates every read on machine-wide feature evidence and validated group
 * counts, because without FEAT_AMU the accesses are undefined. */
.balign 16
.globl tarwin_aarch64_read_amcgcr
tarwin_aarch64_read_amcgcr:
    bti c
    mrs x0, amcgcr_el0
    ret

.balign 16
.globl tarwin_aarch64_read_amevcntr00
tarwin_aarch64_read_amevcntr00:
    bti c
    mrs x0, amevcntr00_el0
    ret

.balign 16
.globl tarwin_aarch64_read_amevcntr01
tarwin_aarch64_read_amevcntr01:
    bti c
    mrs x0, amevcntr01_el0
    ret

.balign 16
.globl tarwin_aarch64_read_amevcntr02
tarwin_aarch64_read_amevcntr02:
    bti c
    mrs x0, amevcntr02_el0
    ret

.balign 16
.globl tarwin_aarch64_read_amevcntr03
tarwin_aarch64_read_amevcntr03:
    bti c
    mrs x0, amevcntr03_el0
    ret

.balign 16
.globl tarwin_aarch64_read_cptr
tarwin_aarch64_read_cptr:
    bti c
    mrs x0, cptr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cptr
tarwin_aarch64_write_cptr:
    bti c
    msr cptr_el2, x0
    isb
    ret

/* CPACR_EL1 remains the architected lower-exception-level floating-point,
 * SVE and SME access control in the VHE host regime.  CPTR_EL2 controls EL2
 * execution and must not be repurposed as the per-user lazy-unit mask.  The
 * write is followed by ISB so the next ERET observes the exact mask.
 */
.balign 16
.globl tarwin_aarch64_read_cpacr
tarwin_aarch64_read_cpacr:
    bti c
    mrs x0, cpacr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_cpacr
tarwin_aarch64_write_cpacr:
    bti c
    msr cpacr_el1, x0
    isb
    ret

/* ZCR_EL2/SMCR_EL2 are encoded numerically because the baseline assembler
 * target deliberately does not enable the optional SVE/SME instruction
 * namespaces.  In the VHE host regime these are the host vector-length
 * controls; using an EL12 alias would instead describe guest state.  The ISB
 * is conservative composition ordering for a control value consumed by the
 * next exception return.
 */
.balign 16
.globl tarwin_aarch64_read_zcr
tarwin_aarch64_read_zcr:
    bti c
    mrs x0, s3_4_c1_c2_0          /* ZCR_EL2 */
    ret

.balign 16
.globl tarwin_aarch64_write_zcr
tarwin_aarch64_write_zcr:
    bti c
    msr s3_4_c1_c2_0, x0          /* ZCR_EL2 */
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_smcr
tarwin_aarch64_read_smcr:
    bti c
    mrs x0, s3_4_c1_c2_6          /* SMCR_EL2 */
    ret

.balign 16
.globl tarwin_aarch64_write_smcr
tarwin_aarch64_write_smcr:
    bti c
    msr s3_4_c1_c2_6, x0          /* SMCR_EL2 */
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_sctlr
tarwin_aarch64_read_sctlr:
    bti c
    mrs x0, sctlr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_sctlr
tarwin_aarch64_write_sctlr:
    bti c
    msr sctlr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_write_tcr
tarwin_aarch64_write_tcr:
    bti c
    msr tcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_write_mair
tarwin_aarch64_write_mair:
    bti c
    msr mair_el2, x0
    isb
    ret

/* Translation-root installation is initial-bootstrap state, unlike the
 * witness-checked live replacement operations above.  TTBR1_EL2 is encoded
 * numerically because older cross-assemblers do not name the VHE register.
 */
.balign 16
.globl tarwin_aarch64_read_ttbr0
tarwin_aarch64_read_ttbr0:
    bti c
    mrs x0, ttbr0_el2
    ret

.balign 16
.globl tarwin_aarch64_write_ttbr0
tarwin_aarch64_write_ttbr0:
    bti c
    msr ttbr0_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_ttbr1
tarwin_aarch64_read_ttbr1:
    bti c
    mrs x0, s3_4_c2_c0_1
    ret

.balign 16
.globl tarwin_aarch64_write_ttbr1
tarwin_aarch64_write_ttbr1:
    bti c
    msr s3_4_c2_c0_1, x0
    isb
    ret

/* Turn stage-one translation on (Tarwin section 6.6 enters the kernel with
 * the MMU off, at physical addresses) and continue in the upper half.
 *
 *   x0  transition root: lower-half tables that map this routine's own
 *       pages at their physical addresses (ArmTransitionTranslation)
 *   x1  kernel root for TTBR1_EL2
 *   x2  TCR_EL2, x3 MAIR_EL2 (ArmEL2TranslationConfiguration)
 *   x4  SCTLR_EL2 value to write; it must set M
 *   x5  upper-half address to continue at (a function: it starts with BTI c)
 *   x6  upper-half stack pointer for the continuation
 *   x7  argument handed to the continuation in x0
 *
 * HCR_EL2.E2H is already set, so TTBR1_EL2 exists and TCR_EL2 has its
 * two-range layout; TCR2 and the permission-indirection registers, when
 * used, are already programmed.  Every check is made before the first
 * register is written: a refusal returns 0 with the MMU still off and
 * nothing changed.  On success the routine does not return: the caller's
 * physical-address stack and return address are abandoned.
 *
 * The instruction after the SCTLR write is fetched through the transition
 * root, which is why that root maps this routine from its first to its
 * last instruction.
 * The extent is under a page, but the load address can put a page boundary
 * inside it; the accessors below give the caller the extent as loaded, and
 * it maps each page the extent touches.
 */
.balign 256
.globl tarwin_aarch64_enable_translation
tarwin_aarch64_enable_translation:
    bti c
    mrs x9, sctlr_el2
    tbnz x9, #0, 90f              /* already translating */
    tbz x4, #0, 90f               /* would not turn translation on */
    mrs x9, hcr_el2
    tbz x9, #34, 90f              /* E2H: TTBR1_EL2 must exist */
    mrs x9, daif
    cmp x9, #0x3c0
    b.ne 90f
    orr x9, x0, x1
    tst x9, #0x3fff
    b.ne 90f
    lsr x9, x9, #48
    cbnz x9, 90f
    cbz x0, 90f
    cbz x1, 90f
    cmp x0, x1
    b.eq 90f
    /* Lowest kernel-half address: 2^47 below the top in the 48-bit regime
     * (T1SZ 16) and the whole 2^52 under FEAT_LPA2 (T1SZ 12). */
    ubfx x10, x2, #16, #6
    mov x9, #0xffff800000000000
    cmp x10, #12
    mov x10, #0xfff0000000000000
    csel x9, x10, x9, eq
    cmp x5, x9
    b.lo 90f
    cmp x6, x9
    b.lo 90f
    tst x6, #0xf
    b.ne 90f

    msr tcr_el2, x2
    msr mair_el2, x3
    msr ttbr0_el2, x0
    msr s3_4_c2_c0_1, x1          /* TTBR1_EL2 */
    isb
    /* Nothing cached from an earlier owner of this CPU may be used. */
    tlbi vmalle1
    dsb nsh
    isb
    msr sctlr_el2, x4
    isb
    mov sp, x6
    mov x0, x7
    mov x29, xzr
    mov x30, xzr
    mov x16, x5
    br x16
90: mov w0, #0
    ret
.Ltarwin_aarch64_enable_translation_end:

/* The address the enable routine is executing at and the first address
 * after it.  Called with the MMU off these are physical addresses, which
 * is what the transition root needs.
 */
.balign 16
.globl tarwin_aarch64_enable_translation_start_address
tarwin_aarch64_enable_translation_start_address:
    bti c
    adr x0, tarwin_aarch64_enable_translation
    ret

.balign 16
.globl tarwin_aarch64_enable_translation_end_address
tarwin_aarch64_enable_translation_end_address:
    bti c
    adr x0, .Ltarwin_aarch64_enable_translation_end
    ret

/* Replace the transition root once the kernel runs in the upper half and
 * drop every translation it supplied.  x0 is the new TTBR0_EL2 value (a
 * 16 KiB-aligned root, not the kernel root), x1 the kernel root expected in
 * TTBR1_EL2.  The routine refuses, returning 0 and writing nothing, unless
 * translation is on and its own code, return address and stack are all in
 * the upper half: otherwise removing the identity map would remove the
 * ground it stands on.
 */
.balign 16
.globl tarwin_aarch64_retire_transition_root
tarwin_aarch64_retire_transition_root:
    bti c
    mrs x9, sctlr_el2
    tbz x9, #0, 90f
    orr x9, x0, x1
    tst x9, #0x3fff
    b.ne 90f
    lsr x9, x9, #48
    cbnz x9, 90f
    cbz x0, 90f
    cmp x0, x1
    b.eq 90f
    mrs x9, s3_4_c2_c0_1          /* TTBR1_EL2 */
    cmp x9, x1
    b.ne 90f
    /* Lowest kernel-half address, from the live T1SZ: 2^47 below the top
     * in the 48-bit regime and the whole 2^52 under FEAT_LPA2 (T1SZ 12). */
    mrs x10, tcr_el2
    ubfx x10, x10, #16, #6
    mov x9, #0xffff800000000000
    cmp x10, #12
    mov x10, #0xfff0000000000000
    csel x9, x10, x9, eq
    adr x10, .
    cmp x10, x9
    b.lo 90f
    cmp x30, x9
    b.lo 90f
    mov x10, sp
    cmp x10, x9
    b.lo 90f
    mrs x10, vbar_el2
    cmp x10, x9
    b.lo 90f
    msr ttbr0_el2, x0
    isb
    tlbi vmalle1is
    dsb ish
    isb
    mov w0, #1
    ret
90: mov w0, #0
    ret

.balign 16
.globl tarwin_aarch64_read_tcr
tarwin_aarch64_read_tcr:
    bti c
    mrs x0, tcr_el2
    ret

.balign 16
.globl tarwin_aarch64_read_tcr2
tarwin_aarch64_read_tcr2:
    bti c
    mrs x0, s3_4_c2_c0_3
    ret

.balign 16
.globl tarwin_aarch64_write_tcr2
tarwin_aarch64_write_tcr2:
    bti c
    msr s3_4_c2_c0_3, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_pir
tarwin_aarch64_read_pir:
    bti c
    mrs x0, s3_4_c10_c2_3
    ret

.balign 16
.globl tarwin_aarch64_write_pir
tarwin_aarch64_write_pir:
    bti c
    msr s3_4_c10_c2_3, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_pire0
tarwin_aarch64_read_pire0:
    bti c
    mrs x0, s3_4_c10_c2_2
    ret

.balign 16
.globl tarwin_aarch64_write_pire0
tarwin_aarch64_write_pire0:
    bti c
    msr s3_4_c10_c2_2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_por
tarwin_aarch64_read_por:
    bti c
    mrs x0, s3_4_c10_c2_4
    ret

.balign 16
.globl tarwin_aarch64_write_por
tarwin_aarch64_write_por:
    bti c
    msr s3_4_c10_c2_4, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_set_pan
tarwin_aarch64_set_pan:
    bti c
    msr pan, #1
    isb
    ret

/* TLB invalidation for the EL1&0 stage-one regime.  x0 is ArmTlbiOp's raw
 * value and x1 the operand produced by armTlbiOperand.  Unknown operations
 * are a no-op returning zero; valid operations return one after the completion
 * barrier.  The leading barrier orders the page-table write before the TLBI;
 * the trailing DSB waits for the broadcast invalidation itself.
 */
.balign 16
.globl tarwin_aarch64_tlbi
tarwin_aarch64_tlbi:
    bti c
    dsb ishst
    cmp x0, #1
    b.eq .Ltlbi_vae1is
    cmp x0, #2
    b.eq .Ltlbi_vale1is
    cmp x0, #3
    b.eq .Ltlbi_aside1is
    cmp x0, #4
    b.eq .Ltlbi_vmalle1is
    cmp x0, #5
    b.eq .Ltlbi_rvae1is
    cmp x0, #6
    b.eq .Ltlbi_rvale1is
    cmp x0, #7
    b.eq .Ltlbi_vaae1is
    cmp x0, #8
    b.eq .Ltlbi_vaale1is
    cmp x0, #9
    b.eq .Ltlbi_rvaae1is
    cmp x0, #10
    b.eq .Ltlbi_rvaale1is
    mov w0, #0
    ret
.Ltlbi_vae1is:
    tlbi vae1is, x1
    b .Ltlbi_complete
.Ltlbi_vale1is:
    tlbi vale1is, x1
    b .Ltlbi_complete
.Ltlbi_aside1is:
    tlbi aside1is, x1
    b .Ltlbi_complete
.Ltlbi_vmalle1is:
    tlbi vmalle1is
    b .Ltlbi_complete
.Ltlbi_rvae1is:
    tlbi rvae1is, x1
    b .Ltlbi_complete
.Ltlbi_rvale1is:
    tlbi rvale1is, x1
    b .Ltlbi_complete
.Ltlbi_vaae1is:
    tlbi vaae1is, x1
    b .Ltlbi_complete
.Ltlbi_vaale1is:
    tlbi vaale1is, x1
    b .Ltlbi_complete
.Ltlbi_rvaae1is:
    tlbi rvaae1is, x1
    b .Ltlbi_complete
.Ltlbi_rvaale1is:
    tlbi rvaale1is, x1
.Ltlbi_complete:
    dsb ish
    isb
    mov w0, #1
    ret

/* Drop every stage-one translation this CPU has cached for the EL2&0 regime
 * (VHE: `tlbi vmalle1` at EL2 with HCR_EL2.{E2H,TGE} set names that regime),
 * without broadcasting.  Paid once per CPU when a new ASID generation starts
 * (decision AA-050), before the CPU installs an ASID of that generation.
 */
.balign 16
.globl tarwin_aarch64_tlbi_local_all
tarwin_aarch64_tlbi_local_all:
    bti c
    dsb nshst
    tlbi vmalle1
    dsb nsh
    isb
    ret

/* Stage-two TLB invalidation for the VM context currently installed in
 * VTTBR_EL2.  x0 is the raw value of ArmStage2TlbiOp or
 * ArmStage2TlbiRangeOp and x1 the operand produced by the matching Swift
 * encoder.  The barrier contract is the same as the stage-one primitive: the
 * leading DSB orders the page-table write before broadcast invalidation and
 * the trailing DSB waits for that invalidation to complete.
 */
.balign 16
.globl tarwin_aarch64_tlbi_stage2
tarwin_aarch64_tlbi_stage2:
    bti c
    dsb ishst
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    cmp x0, #5
    b.eq 5f
    mov w0, #0
    ret
1:  tlbi ipas2e1is, x1
    b 6f
2:  tlbi vmalls12e1is
    b 6f
3:  tlbi ipas2le1is, x1
    b 6f
4:  tlbi ripas2e1is, x1
    b 6f
5:  tlbi ripas2le1is, x1
6:  dsb ish
    isb
    mov w0, #1
    ret

/* GICv3 CPU-interface primitives.  The composition owns redistributor wake,
 * LPI configuration, ITS translation and interrupt routing.  These operations
 * only serialize access to the local CPU interface system registers.
 */
.balign 16
.globl tarwin_aarch64_icc_read_iar1
tarwin_aarch64_icc_read_iar1:
    bti c
    mrs x0, icc_iar1_el1
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_eoir1
tarwin_aarch64_icc_write_eoir1:
    bti c
    msr icc_eoir1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_dir
tarwin_aarch64_icc_write_dir:
    bti c
    msr icc_dir_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_pmr
tarwin_aarch64_icc_read_pmr:
    bti c
    mrs x0, icc_pmr_el1
    ret

.balign 16
.globl tarwin_aarch64_icc_write_pmr
tarwin_aarch64_icc_write_pmr:
    bti c
    msr icc_pmr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_bpr1
tarwin_aarch64_icc_write_bpr1:
    bti c
    msr icc_bpr1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_igrpen1
tarwin_aarch64_icc_write_igrpen1:
    bti c
    msr icc_igrpen1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_igrpen1
tarwin_aarch64_icc_read_igrpen1:
    bti c
    mrs x0, icc_igrpen1_el1
    ret

.balign 16
.globl tarwin_aarch64_icc_write_sgi1r
tarwin_aarch64_icc_write_sgi1r:
    bti c
    msr icc_sgi1r_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_sre_el2
tarwin_aarch64_icc_read_sre_el2:
    bti c
    mrs x0, icc_sre_el2
    ret

.balign 16
.globl tarwin_aarch64_icc_write_sre_el2
tarwin_aarch64_icc_write_sre_el2:
    bti c
    msr icc_sre_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_ctlr_el1
tarwin_aarch64_icc_read_ctlr_el1:
    bti c
    mrs x0, icc_ctlr_el1
    ret

.balign 16
.globl tarwin_aarch64_icc_write_ctlr_el1
tarwin_aarch64_icc_write_ctlr_el1:
    bti c
    /* There is no ICC_CTLR_EL2 encoding.  With the EL2 system-register
     * interface enabled, the EL1 control register is the architected CPU
     * interface control used by a VHE EL2 kernel.
     */
    msr icc_ctlr_el1, x0
    isb
    ret

/* Initialize this CPU's GICv3 system-register interface for Tarwin's
 * non-secure Group-1 interrupt model.  x0 is the canonical interrupts-on PMR
 * byte for the machine-wide pseudo-NMI policy.  The primitive returns one only
 * after read-back proof that the system-register interface, separate EOI
 * deactivation mode and Group-1 enable are live; failure is terminal
 * unsupported-hardware evidence, never a partially trusted controller.
 *
 * Initialization clears exactly the active-priority registers implied by the
 * implemented priority width.  That matters after firmware use and warm/soft
 * reset: an inherited active-priority bit would suppress later Group-1
 * preemption even when the distributor and redistributors were reprogrammed.
 * Redistributor wake/private-line setup, LPI tables and distributor state are
 * separate MMIO composition steps; this function is the local CPU-interface
 * half of Tarwin §18.1.  Clobbers x9 through x15.
 */
.balign 16
.globl tarwin_aarch64_gic_cpu_init
tarwin_aarch64_gic_cpu_init:
    bti c
    cmp x0, #0xff                /* PMR is an eight-bit priority byte. */
    b.hi 9f
    mov x9, x0

    /* Enable and prove the EL2 system-register CPU interface before touching
     * any ICC control register.  Bit zero is the EL2 interface enable; the
     * lower-EL enable bit is hypervisor policy and is not needed by the host.
     */
    mrs x10, icc_sre_el2
    orr x10, x10, #1
    msr icc_sre_el2, x10
    isb
    mrs x10, icc_sre_el2
    tbz x10, #0, 9f

    /* ICC_CTLR_EL1.PRIbits is the implemented width minus one.  GICv3
     * permits four through eight bits; lower encodings are reserved, and a
     * noncanonical PMR would silently round to another priority on this CPU.
     */
    mrs x10, icc_ctlr_el1
    ubfx x11, x10, #8, #3
    add x11, x11, #1
    cmp x11, #4
    b.lo 9f
    mov x12, #8
    sub x12, x12, x11             /* unimplemented low-bit count 0...4 */
    mov x13, #1
    lsl x13, x13, x12
    sub x13, x13, #1              /* low-bit mask; zero for eight bits */
    tst x9, x13
    b.ne 9f

    /* EOImode=1 separates the priority drop from deactivation.  Write the
     * programmable control state rather than preserving firmware leftovers:
     * CBPR must remain zero so Group 1 uses the BPR1 value programmed below,
     * while read-only capability bits ignore this write.  Prove the mode took.
     */
    mov x10, #2
    msr icc_ctlr_el1, x10
    isb
    mrs x10, icc_ctlr_el1
    and x12, x10, #3
    cmp x12, #2                    /* EOImode set and CBPR clear. */
    b.ne 9f

    /* Four/five priority bits need AP1R0; six adds AP1R1; seven and eight add
     * AP1R2/AP1R3.  Do not access the wider registers on implementations whose
     * priority width does not make them architected.
     */
    msr icc_ap1r0_el1, xzr
    cmp x11, #6
    b.lo 1f
    msr icc_ap1r1_el1, xzr
1:  cmp x11, #7
    b.lo 2f
    msr icc_ap1r2_el1, xzr
    msr icc_ap1r3_el1, xzr
2:
    msr icc_bpr1_el1, xzr         /* no binary-point preemption splitting */
    msr icc_pmr_el1, x9
    mov x10, #1
    msr icc_igrpen1_el1, x10
    isb

    mrs x10, icc_igrpen1_el1
    tbz x10, #0, 9f
    mrs x10, icc_pmr_el1
    cmp x10, x9
    b.ne 9f
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

/* Virtual GICv3 CPU-interface primitives.  These are hypervisor-register
 * accesses only: selecting the vCPU, pinning/saving its state, sequencing the
 * accesses with lower-level entry and proving device backing remain hypervisor
 * composition invariants.  Indexed accessors return zero or write nothing for
 * an out-of-range index; the Swift architecture surface validates architectural
 * width before use, while the fail-closed dispatch keeps a bad call from
 * accessing an unimplemented neighbouring register encoding.
 */
.balign 16
.globl tarwin_aarch64_ich_read_vtr
tarwin_aarch64_ich_read_vtr:
    bti c
    mrs x0, ich_vtr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_read_vmcr
tarwin_aarch64_ich_read_vmcr:
    bti c
    mrs x0, ich_vmcr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_write_vmcr
tarwin_aarch64_ich_write_vmcr:
    bti c
    msr ich_vmcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_ich_read_hcr
tarwin_aarch64_ich_read_hcr:
    bti c
    mrs x0, ich_hcr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_write_hcr
tarwin_aarch64_ich_write_hcr:
    bti c
    msr ich_hcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_ich_read_misr
tarwin_aarch64_ich_read_misr:
    bti c
    mrs x0, ich_misr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_read_eisr
tarwin_aarch64_ich_read_eisr:
    bti c
    mrs x0, ich_eisr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_read_elrsr
tarwin_aarch64_ich_read_elrsr:
    bti c
    mrs x0, ich_elrsr_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_read_lr
tarwin_aarch64_ich_read_lr:
    bti c
    cmp x0, #0
    b.eq 0f
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    cmp x0, #5
    b.eq 5f
    cmp x0, #6
    b.eq 6f
    cmp x0, #7
    b.eq 7f
    cmp x0, #8
    b.eq 8f
    cmp x0, #9
    b.eq 9f
    cmp x0, #10
    b.eq 10f
    cmp x0, #11
    b.eq 11f
    cmp x0, #12
    b.eq 12f
    cmp x0, #13
    b.eq 13f
    cmp x0, #14
    b.eq 14f
    cmp x0, #15
    b.eq 15f
    mov x0, xzr
    ret
0:  mrs x0, ich_lr0_el2
    ret
1:  mrs x0, ich_lr1_el2
    ret
2:  mrs x0, ich_lr2_el2
    ret
3:  mrs x0, ich_lr3_el2
    ret
4:  mrs x0, ich_lr4_el2
    ret
5:  mrs x0, ich_lr5_el2
    ret
6:  mrs x0, ich_lr6_el2
    ret
7:  mrs x0, ich_lr7_el2
    ret
8:  mrs x0, ich_lr8_el2
    ret
9:  mrs x0, ich_lr9_el2
    ret
10: mrs x0, ich_lr10_el2
    ret
11: mrs x0, ich_lr11_el2
    ret
12: mrs x0, ich_lr12_el2
    ret
13: mrs x0, ich_lr13_el2
    ret
14: mrs x0, ich_lr14_el2
    ret
15: mrs x0, ich_lr15_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_write_lr
tarwin_aarch64_ich_write_lr:
    bti c
    cmp x0, #0
    b.eq 0f
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    cmp x0, #5
    b.eq 5f
    cmp x0, #6
    b.eq 6f
    cmp x0, #7
    b.eq 7f
    cmp x0, #8
    b.eq 8f
    cmp x0, #9
    b.eq 9f
    cmp x0, #10
    b.eq 10f
    cmp x0, #11
    b.eq 11f
    cmp x0, #12
    b.eq 12f
    cmp x0, #13
    b.eq 13f
    cmp x0, #14
    b.eq 14f
    cmp x0, #15
    b.eq 15f
    ret
0:  msr ich_lr0_el2, x1
    ret
1:  msr ich_lr1_el2, x1
    ret
2:  msr ich_lr2_el2, x1
    ret
3:  msr ich_lr3_el2, x1
    ret
4:  msr ich_lr4_el2, x1
    ret
5:  msr ich_lr5_el2, x1
    ret
6:  msr ich_lr6_el2, x1
    ret
7:  msr ich_lr7_el2, x1
    ret
8:  msr ich_lr8_el2, x1
    ret
9:  msr ich_lr9_el2, x1
    ret
10: msr ich_lr10_el2, x1
    ret
11: msr ich_lr11_el2, x1
    ret
12: msr ich_lr12_el2, x1
    ret
13: msr ich_lr13_el2, x1
    ret
14: msr ich_lr14_el2, x1
    ret
15: msr ich_lr15_el2, x1
    ret

.balign 16
.globl tarwin_aarch64_ich_read_apr
tarwin_aarch64_ich_read_apr:
    bti c
    cbnz x0, 10f
    cmp x1, #0
    b.eq 0f
    cmp x1, #1
    b.eq 1f
    cmp x1, #2
    b.eq 2f
    cmp x1, #3
    b.eq 3f
    mov x0, xzr
    ret
0:  mrs x0, ich_ap0r0_el2
    ret
1:  mrs x0, ich_ap0r1_el2
    ret
2:  mrs x0, ich_ap0r2_el2
    ret
3:  mrs x0, ich_ap0r3_el2
    ret
10: cmp x1, #0
    b.eq 11f
    cmp x1, #1
    b.eq 12f
    cmp x1, #2
    b.eq 13f
    cmp x1, #3
    b.eq 14f
    mov x0, xzr
    ret
11: mrs x0, ich_ap1r0_el2
    ret
12: mrs x0, ich_ap1r1_el2
    ret
13: mrs x0, ich_ap1r2_el2
    ret
14: mrs x0, ich_ap1r3_el2
    ret

.balign 16
.globl tarwin_aarch64_ich_write_apr
tarwin_aarch64_ich_write_apr:
    bti c
    cbnz x0, 10f
    cmp x1, #0
    b.eq 0f
    cmp x1, #1
    b.eq 1f
    cmp x1, #2
    b.eq 2f
    cmp x1, #3
    b.eq 3f
    ret
0:  msr ich_ap0r0_el2, x2
    ret
1:  msr ich_ap0r1_el2, x2
    ret
2:  msr ich_ap0r2_el2, x2
    ret
3:  msr ich_ap0r3_el2, x2
    ret
10: cmp x1, #0
    b.eq 11f
    cmp x1, #1
    b.eq 12f
    cmp x1, #2
    b.eq 13f
    cmp x1, #3
    b.eq 14f
    ret
11: msr ich_ap1r0_el2, x2
    ret
12: msr ich_ap1r1_el2, x2
    ret
13: msr ich_ap1r2_el2, x2
    ret
14: msr ich_ap1r3_el2, x2
    ret

/* RAS error-record system registers.  FEAT_RAS presence is established from
 * feature evidence before use; these primitives deliberately perform no
 * probing that could turn an implementation-defined out-of-range access into
 * an exception.  ERRSELR selection and every following ERX access are one
 * serialized composition sequence on the local CPU.
 */
.balign 16
.globl tarwin_aarch64_read_erridr
tarwin_aarch64_read_erridr:
    bti c
    mrs x0, erridr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_errselr
tarwin_aarch64_read_errselr:
    bti c
    mrs x0, errselr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_errselr
tarwin_aarch64_write_errselr:
    bti c
    msr errselr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_erxfr
tarwin_aarch64_read_erxfr:
    bti c
    mrs x0, erxfr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_erxstatus
tarwin_aarch64_read_erxstatus:
    bti c
    mrs x0, erxstatus_el1
    ret

.balign 16
.globl tarwin_aarch64_write_erxstatus
tarwin_aarch64_write_erxstatus:
    bti c
    msr erxstatus_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_erxaddr
tarwin_aarch64_read_erxaddr:
    bti c
    mrs x0, erxaddr_el1
    ret

/* Self-hosted debug registers (Tarwin section 28.5; decision AA-066).
 *
 * MDSCR_EL1 holds the software-step and the breakpoint and watchpoint
 * enables.  The OS lock and the OS double lock come out of reset in states
 * that suppress debug exceptions other than BRK; writing zero to both lets
 * the monitor's exceptions be generated.  Composition code calls these
 * through the Swift debug unit, which checks every index against
 * ID_AA64DFR0_EL1 first: a breakpoint or watchpoint register the CPU does
 * not implement is UNDEFINED.
 */
.balign 16
.globl tarwin_aarch64_read_id_aa64dfr0
tarwin_aarch64_read_id_aa64dfr0:
    bti c
    mrs x0, id_aa64dfr0_el1
    ret

.balign 16
.globl tarwin_aarch64_read_mdscr
tarwin_aarch64_read_mdscr:
    bti c
    mrs x0, mdscr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_mdscr
tarwin_aarch64_write_mdscr:
    bti c
    msr mdscr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_debug_unlock
tarwin_aarch64_debug_unlock:
    bti c
    msr osdlr_el1, xzr
    msr oslar_el1, xzr
    isb
    ret

/* uint64_t read(index) and void write(index, value) for one of the four
 * indexed debug register families.  The register number is part of the
 * instruction encoding, so each routine is a chain of compares over the
 * sixteen encodings; an index of sixteen or more reads zero and writes
 * nothing.  No stack, no indirect branch.
 */
.macro TARWIN_DEBUG_READ_CASE reg, index
    cmp x9, #\index
    b.ne 1f
    mrs x0, \reg\index\()_el1
    ret
1:
.endm
.macro TARWIN_DEBUG_WRITE_CASE reg, index
    cmp x0, #\index
    b.ne 1f
    msr \reg\index\()_el1, x1
    b 2f
1:
.endm
.macro TARWIN_DEBUG_INDEXED reg
.balign 16
tarwin_aarch64_read_\reg:
    bti c
    mov x9, x0
    mov x0, xzr
    TARWIN_DEBUG_READ_CASE \reg, 0
    TARWIN_DEBUG_READ_CASE \reg, 1
    TARWIN_DEBUG_READ_CASE \reg, 2
    TARWIN_DEBUG_READ_CASE \reg, 3
    TARWIN_DEBUG_READ_CASE \reg, 4
    TARWIN_DEBUG_READ_CASE \reg, 5
    TARWIN_DEBUG_READ_CASE \reg, 6
    TARWIN_DEBUG_READ_CASE \reg, 7
    TARWIN_DEBUG_READ_CASE \reg, 8
    TARWIN_DEBUG_READ_CASE \reg, 9
    TARWIN_DEBUG_READ_CASE \reg, 10
    TARWIN_DEBUG_READ_CASE \reg, 11
    TARWIN_DEBUG_READ_CASE \reg, 12
    TARWIN_DEBUG_READ_CASE \reg, 13
    TARWIN_DEBUG_READ_CASE \reg, 14
    TARWIN_DEBUG_READ_CASE \reg, 15
    ret

.balign 16
tarwin_aarch64_write_\reg:
    bti c
    TARWIN_DEBUG_WRITE_CASE \reg, 0
    TARWIN_DEBUG_WRITE_CASE \reg, 1
    TARWIN_DEBUG_WRITE_CASE \reg, 2
    TARWIN_DEBUG_WRITE_CASE \reg, 3
    TARWIN_DEBUG_WRITE_CASE \reg, 4
    TARWIN_DEBUG_WRITE_CASE \reg, 5
    TARWIN_DEBUG_WRITE_CASE \reg, 6
    TARWIN_DEBUG_WRITE_CASE \reg, 7
    TARWIN_DEBUG_WRITE_CASE \reg, 8
    TARWIN_DEBUG_WRITE_CASE \reg, 9
    TARWIN_DEBUG_WRITE_CASE \reg, 10
    TARWIN_DEBUG_WRITE_CASE \reg, 11
    TARWIN_DEBUG_WRITE_CASE \reg, 12
    TARWIN_DEBUG_WRITE_CASE \reg, 13
    TARWIN_DEBUG_WRITE_CASE \reg, 14
    TARWIN_DEBUG_WRITE_CASE \reg, 15
2:  isb
    ret
.endm
/* The exported names, written out: the link-contract check reads them here. */
.globl tarwin_aarch64_read_dbgbvr
.globl tarwin_aarch64_write_dbgbvr
.globl tarwin_aarch64_read_dbgbcr
.globl tarwin_aarch64_write_dbgbcr
.globl tarwin_aarch64_read_dbgwvr
.globl tarwin_aarch64_write_dbgwvr
.globl tarwin_aarch64_read_dbgwcr
.globl tarwin_aarch64_write_dbgwcr
TARWIN_DEBUG_INDEXED dbgbvr
TARWIN_DEBUG_INDEXED dbgbcr
TARWIN_DEBUG_INDEXED dbgwvr
TARWIN_DEBUG_INDEXED dbgwcr

/* PMUv3 registers for the hard-lockup counter (Tarwin section 30.2).  The
 * indexed counter and event-type accessors use the direct PMEVCNTRn and
 * PMEVTYPERn encodings: PMSELR/PMXEVCNTR are profiling composition state and
 * must not be disturbed by watchdog attribution.  An index of 31 or more is
 * the cycle counter's architectural bit index, not a general counter, so it
 * reads zero and writes nothing.  Control writes carry ISB where the enabled
 * counting or interrupt state must be architectural before the handler or
 * caller continues.
 */
.balign 16
.globl tarwin_aarch64_pmu_read_pmcr
tarwin_aarch64_pmu_read_pmcr:
    bti c
    mrs x0, pmcr_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmcr
tarwin_aarch64_pmu_write_pmcr:
    bti c
    msr pmcr_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmceid0
tarwin_aarch64_pmu_read_pmceid0:
    bti c
    mrs x0, pmceid0_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmceid1
tarwin_aarch64_pmu_read_pmceid1:
    bti c
    mrs x0, pmceid1_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmuserenr
tarwin_aarch64_pmu_read_pmuserenr:
    bti c
    mrs x0, pmuserenr_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmuserenr
tarwin_aarch64_pmu_write_pmuserenr:
    bti c
    msr pmuserenr_el0, x0
    isb
    ret

/* PMCCNTR_EL0 and PMCCFILTR_EL0 are separate architectural registers, not
 * index thirty-one of PMEVCNTRn/PMEVTYPERn.  They are exported directly so
 * the architected cycle-counter owner cannot accidentally program event
 * counter thirty-one (which the indexed accessors deliberately treat as
 * absent).  Writes carry ISB because counter ownership and filtering must be
 * architectural before counting or overflow service continues.
 */
.balign 16
.globl tarwin_aarch64_pmu_read_pmccntr
tarwin_aarch64_pmu_read_pmccntr:
    bti c
    mrs x0, pmccntr_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmccntr
tarwin_aarch64_pmu_write_pmccntr:
    bti c
    msr pmccntr_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmccfiltr
tarwin_aarch64_pmu_read_pmccfiltr:
    bti c
    mrs x0, pmccfiltr_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmccfiltr
tarwin_aarch64_pmu_write_pmccfiltr:
    bti c
    msr pmccfiltr_el0, x0
    isb
    ret

.macro TARWIN_PMU_READ_CASE reg, index
    cmp x9, #\index
    b.ne 1f
    mrs x0, \reg\index\()_el0
    ret
1:
.endm
.macro TARWIN_PMU_WRITE_CASE reg, index
    cmp x0, #\index
    b.ne 1f
    msr \reg\index\()_el0, x1
    b 2f
1:
.endm
.macro TARWIN_PMU_INDEXED reg
.balign 16
tarwin_aarch64_pmu_read_\reg:
    bti c
    mov x9, x0
    mov x0, xzr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30
    TARWIN_PMU_READ_CASE \reg, \n
    .endr
    ret

.balign 16
tarwin_aarch64_pmu_write_\reg:
    bti c
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30
    TARWIN_PMU_WRITE_CASE \reg, \n
    .endr
2:  isb
    ret
.endm
.globl tarwin_aarch64_pmu_read_pmevcntr
.globl tarwin_aarch64_pmu_write_pmevcntr
.globl tarwin_aarch64_pmu_read_pmevtyper
.globl tarwin_aarch64_pmu_write_pmevtyper
TARWIN_PMU_INDEXED pmevcntr
TARWIN_PMU_INDEXED pmevtyper

.balign 16
.globl tarwin_aarch64_pmu_read_pmcntenset
tarwin_aarch64_pmu_read_pmcntenset:
    bti c
    mrs x0, pmcntenset_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmcntenset
tarwin_aarch64_pmu_write_pmcntenset:
    bti c
    msr pmcntenset_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmcntenclr
tarwin_aarch64_pmu_write_pmcntenclr:
    bti c
    msr pmcntenclr_el0, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmintenset
tarwin_aarch64_pmu_read_pmintenset:
    bti c
    mrs x0, pmintenset_el1
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmintenset
tarwin_aarch64_pmu_write_pmintenset:
    bti c
    msr pmintenset_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmintenclr
tarwin_aarch64_pmu_write_pmintenclr:
    bti c
    msr pmintenclr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_pmu_read_pmovsclr
tarwin_aarch64_pmu_read_pmovsclr:
    bti c
    mrs x0, pmovsclr_el0
    ret

.balign 16
.globl tarwin_aarch64_pmu_write_pmovsclr
tarwin_aarch64_pmu_write_pmovsclr:
    bti c
    msr pmovsclr_el0, x0
    isb
    ret

/* Statistical Profiling Extension registers.  PMSCR_EL2 is deliberate:
 * Tarwin profiles its EL2 kernel and host EL0 users with E2SPE/E0HSPE; the
 * EL1 enables belong to guest profiling composition and are not aliases for
 * the host boundary.  Writes complete with ISB because several of them gate
 * or resume asynchronous record generation. */
.macro TARWIN_SPE_RW name, reg
.balign 16
tarwin_aarch64_spe_read_\name\():
    bti c
    mrs x0, \reg
    ret

.balign 16
tarwin_aarch64_spe_write_\name\():
    bti c
    msr \reg, x0
    isb
    ret
.endm

.balign 16
.globl tarwin_aarch64_spe_read_pmsidr
tarwin_aarch64_spe_read_pmsidr:
    bti c
    mrs x0, s3_0_c9_c9_7
    ret

.balign 16
.globl tarwin_aarch64_spe_read_pmbidr
tarwin_aarch64_spe_read_pmbidr:
    bti c
    mrs x0, s3_0_c9_c10_7
    ret

.globl tarwin_aarch64_spe_read_pmscr_el2
.globl tarwin_aarch64_spe_write_pmscr_el2
TARWIN_SPE_RW pmscr_el2, s3_4_c9_c9_0
.globl tarwin_aarch64_spe_read_pmsicr
.globl tarwin_aarch64_spe_write_pmsicr
TARWIN_SPE_RW pmsicr, s3_0_c9_c9_2
.globl tarwin_aarch64_spe_read_pmsirr
.globl tarwin_aarch64_spe_write_pmsirr
TARWIN_SPE_RW pmsirr, s3_0_c9_c9_3
.globl tarwin_aarch64_spe_read_pmsfcr
.globl tarwin_aarch64_spe_write_pmsfcr
TARWIN_SPE_RW pmsfcr, s3_0_c9_c9_4
.globl tarwin_aarch64_spe_read_pmsevfr
.globl tarwin_aarch64_spe_write_pmsevfr
TARWIN_SPE_RW pmsevfr, s3_0_c9_c9_5
.globl tarwin_aarch64_spe_read_pmsnevfr
.globl tarwin_aarch64_spe_write_pmsnevfr
TARWIN_SPE_RW pmsnevfr, s3_0_c9_c9_1
.globl tarwin_aarch64_spe_read_pmsdsfr
.globl tarwin_aarch64_spe_write_pmsdsfr
TARWIN_SPE_RW pmsdsfr, s3_0_c9_c10_4
.globl tarwin_aarch64_spe_read_pmslatfr
.globl tarwin_aarch64_spe_write_pmslatfr
TARWIN_SPE_RW pmslatfr, s3_0_c9_c9_6
.globl tarwin_aarch64_spe_read_pmbptr
.globl tarwin_aarch64_spe_write_pmbptr
TARWIN_SPE_RW pmbptr, s3_0_c9_c10_1
.globl tarwin_aarch64_spe_read_pmblimitr
.globl tarwin_aarch64_spe_write_pmblimitr
TARWIN_SPE_RW pmblimitr, s3_0_c9_c10_0
.globl tarwin_aarch64_spe_read_pmbsr
.globl tarwin_aarch64_spe_write_pmbsr
TARWIN_SPE_RW pmbsr, s3_0_c9_c10_3

.balign 16
.globl tarwin_aarch64_spe_synchronize
tarwin_aarch64_spe_synchronize:
    bti c
    hint #17
    dsb nsh
    isb
    ret

/* Clean the cache line containing kernel virtual address x0 to the point of
 * coherency and wait for completion.  The leading DSB closes the window in
 * which the property-table store could otherwise pass the cache maintenance
 * operation; the trailing DSB makes a following redistributor or ITS write
 * occur only after the clean is system-visible.  This primitive is for rare
 * control-memory publication, so the system-wide barrier is deliberate.
 */
.balign 16
.globl tarwin_aarch64_cache_clean_poc
tarwin_aarch64_cache_clean_poc:
    bti c
    dsb sy
    dc cvac, x0
    dsb sy
    ret

/* CTR_EL0 discovery for cache geometry.  DminLine is implementation
 * evidence; no cache-line size is guessed in software.
 */
.balign 16
.globl tarwin_aarch64_read_ctr
tarwin_aarch64_read_ctr:
    bti c
    mrs x0, ctr_el0
    ret

/* Data-cache maintenance of [x0, x0 + x1) to the point of coherency.  The
 * caller has validated a nonempty non-overflowing range and, for invalidate,
 * whole-line ownership against CTR_EL0.DminLine.  Each wrapper selects the
 * architectural operation and enters the common geometry sequence: align the
 * first address down to the discovered data-cache line stride, count every
 * line through the last byte, maintain the lines in ascending order and put
 * one system DSB before and after the loop.  The leading barrier closes the
 * window in which a CPU write or device-completion access could otherwise
 * pass maintenance; the trailing barrier makes completion system-visible
 * before the composition's next device access or CPU read.  A zero byte
 * count is only a defensive assembly boundary and performs no operation.
 */
.balign 16
.globl tarwin_aarch64_cache_clean_poc_range
tarwin_aarch64_cache_clean_poc_range:
    bti c
    mov x2, #0
    b tarwin_aarch64_cache_range_common

.balign 16
.globl tarwin_aarch64_cache_flush_poc_range
tarwin_aarch64_cache_flush_poc_range:
    bti c
    mov x2, #1
    b tarwin_aarch64_cache_range_common

.balign 16
.globl tarwin_aarch64_cache_invalidate_poc_range
tarwin_aarch64_cache_invalidate_poc_range:
    bti c
    mov x2, #2
    b tarwin_aarch64_cache_range_common

.balign 16
tarwin_aarch64_cache_range_common:
    cbz x1, 9f
    mrs x3, ctr_el0
    ubfx x3, x3, #16, #4          /* DminLine, log2 words */
    add x3, x3, #2                /* words to bytes */
    mov x4, #1
    lsl x4, x4, x3                /* data-cache maintenance stride */
    sub x9, x4, #1
    bic x5, x0, x9                /* first touched line */
    sub x6, x1, #1
    add x6, x0, x6                /* last byte; caller proved no overflow */
    sub x6, x6, x5
    lsr x6, x6, x3
    add x7, x6, #1                /* touched line count */
    dsb sy
    cmp x2, #0
    b.eq 1f
    cmp x2, #1
    b.eq 2f

    mov x6, x7
3:  dc ivac, x5
    add x5, x5, x4
    subs x6, x6, #1
    b.ne 3b
    b 8f

1:  mov x6, x7
4:  dc cvac, x5
    add x5, x5, x4
    subs x6, x6, #1
    b.ne 4b
    b 8f

2:  mov x6, x7
5:  dc civac, x5
    add x5, x5, x4
    subs x6, x6, #1
    b.ne 5b

8:  dsb sy
9:  ret

/* Synchronize instruction bytes in [x0, x0 + x1) for execution.  The caller
 * has validated a nonzero non-overflowing range; the zero-count branch is
 * only a defensive boundary for an assembly-only caller.  CTR_EL0's IminLine
 * and DminLine fields are log2 counts of 32-bit words.  Use the smaller of
 * the two cache-line strides: cleaning too few lines or invalidating only
 * alternate instruction lines can leave stale execution.  Each operation
 * starts at the aligned line base so an unaligned range that crosses a line
 * boundary maintains every line it touches.  The count comes from the last
 * byte, not from a byte count alone, for the same reason.
 *
 * The sequence is the architectural local publication order: clean data to
 * the point of unification, complete that maintenance in the inner-shareable
 * domain, invalidate instruction lines, complete the invalidation, then make
 * the synchronized instructions visible to this processor's execution.  Other
 * processors' stop/restart discipline remains composition work.
 */
.balign 16
.globl tarwin_aarch64_instruction_cache_sync
tarwin_aarch64_instruction_cache_sync:
    bti c
    cbz x1, 4f
    mrs x2, ctr_el0
    and x3, x2, #0xf             /* IminLine, log2 words */
    ubfx x5, x2, #16, #4         /* DminLine, log2 words */
    cmp x3, x5
    csel x3, x3, x5, lo          /* smaller line means smaller shift */
    add x3, x3, #2               /* words to bytes */
    mov x5, #1
    lsl x5, x5, x3               /* cache-maintenance stride */
    sub x9, x5, #1
    bic x4, x0, x9               /* first touched line */
    sub x6, x1, #1
    add x6, x0, x6               /* last byte; caller proved no overflow */
    sub x6, x6, x4
    lsr x6, x6, x3
    add x7, x6, #1               /* touched line count */
    mov x6, x7
1:  dc cvau, x4
    add x4, x4, x5
    subs x6, x6, #1
    b.ne 1b
    dsb ish
    bic x4, x0, x9
    mov x6, x7
2:  ic ivau, x4
    add x4, x4, x5
    subs x6, x6, #1
    b.ne 2b
    dsb ish
    isb
4:  ret

/* Volatile memory-mapped I/O primitives.  Swift has no volatile memory
 * model: passing through an assembly boundary makes each access exactly one
 * architected load or store, and the page-table memory type plus these DMBs
 * prevent reordering around a device operation.  Wider or narrower accesses
 * are never coalesced because each width has a distinct entry point.
 */
.balign 16
.globl tarwin_aarch64_mmio_load8
tarwin_aarch64_mmio_load8:
    bti c
    dmb sy
    ldrb w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load16
tarwin_aarch64_mmio_load16:
    bti c
    dmb sy
    ldrh w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load32
tarwin_aarch64_mmio_load32:
    bti c
    dmb sy
    ldr w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load64
tarwin_aarch64_mmio_load64:
    bti c
    dmb sy
    ldr x0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store8
tarwin_aarch64_mmio_store8:
    bti c
    dmb sy
    strb w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store16
tarwin_aarch64_mmio_store16:
    bti c
    dmb sy
    strh w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store32
tarwin_aarch64_mmio_store32:
    bti c
    dmb sy
    str w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store64
tarwin_aarch64_mmio_store64:
    bti c
    dmb sy
    str x1, [x0]
    dmb sy
    ret

/* Explicit device ordering/completion barriers for sequences in which the
 * composition deliberately performs several MMIO accesses between barriers.
 */
.balign 16
.globl tarwin_aarch64_mmio_order
tarwin_aarch64_mmio_order:
    bti c
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_sync
tarwin_aarch64_mmio_sync:
    bti c
    dsb sy
    isb
    ret

/* Optional FEAT_GCS control primitives.  They are called only after the SMP
 * composition proves FEAT_GCS machine-wide.  Numeric system-register and GCSB
 * encodings keep the baseline assembler independent of optional extensions.
 * GCSCR policy is deliberately constructed by the security composition; these
 * entry points perform raw serialized access only.
 */
.balign 16
.globl tarwin_aarch64_read_gcscr
tarwin_aarch64_read_gcscr:
    bti c
    mrs x0, s3_4_c2_c5_0           /* GCSCR_EL2 */
    ret

.balign 16
.globl tarwin_aarch64_write_gcscr
tarwin_aarch64_write_gcscr:
    bti c
    msr s3_4_c2_c5_0, x0           /* GCSCR_EL2 */
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_gcscre0
tarwin_aarch64_read_gcscre0:
    bti c
    mrs x0, s3_0_c2_c5_2           /* GCSCRE0_EL1 */
    ret

.balign 16
.globl tarwin_aarch64_write_gcscre0
tarwin_aarch64_write_gcscre0:
    bti c
    msr s3_0_c2_c5_2, x0           /* GCSCRE0_EL1 */
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_gcspr
tarwin_aarch64_read_gcspr:
    bti c
    mrs x0, s3_4_c2_c5_1           /* GCSPR_EL2 */
    ret

.balign 16
.globl tarwin_aarch64_write_gcspr
tarwin_aarch64_write_gcspr:
    bti c
    msr s3_4_c2_c5_1, x0           /* GCSPR_EL2 */
    isb
    ret

.balign 16
.globl tarwin_aarch64_gcsb_dsync
tarwin_aarch64_gcsb_dsync:
    bti c
    .inst 0xd503227f               /* gcsb dsync */
    ret

/* Turn the guarded control stack on for this CPU's kernel and continue on it
 * (Tarwin §8.3).  FEAT_GCS is proven machine-wide before any call.
 *   x0 = initial GCSPR_EL2 of the calling thread's shadow stack
 *   x1 = initial GCSPR_EL2 of this CPU's exception shadow stack
 *   x2 = continuation, x3 = its argument, x4 = its stack top
 * Both pointers are eight-byte aligned and lie in storage the kernel root
 * maps with the guarded control-stack permission.  Returns zero, with nothing
 * changed, when an argument is malformed, no per-CPU block is installed or
 * the CPU is inside an exception.  Otherwise it does not return: once
 * GCSCR_EL2.PCRSEL and RVCHKEN are set a ret pops an entry and compares it
 * with x30, and the frames of this routine's callers were never pushed.  So
 * those frames are abandoned: SP is loaded with the continuation's stack top
 * and the continuation is entered by a jump, with an empty control stack and
 * a zero link register.  Everything it calls pushes and pops in order; it
 * must not return, and a return faults.  No instruction ever writes a
 * control-stack entry except a call: GCSPUSHM and GCSSTR stay disabled.
 *
 * Exceptions are masked from the first register write until the per-CPU gate
 * and exception pointer are published, so the entry path never sees one
 * without the other; the caller's DAIF is restored before the continuation.
 */
.balign 16
.globl tarwin_aarch64_gcs_enter
tarwin_aarch64_gcs_enter:
    bti c
    cbz x0, 9f
    cbz x1, 9f
    cbz x2, 9f
    cbz x4, 9f
    orr x9, x0, x1
    tst x9, #7
    b.ne 9f
    tst x2, #3
    b.ne 9f
    tst x4, #15
    b.ne 9f
    mrs x9, tpidr_el1
    cbz x9, 9f
    mrs x10, daif
    msr daifset, #0xf
    ldr x11, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    cbz x11, 1f
    msr daif, x10
    b 9f
1:  msr s3_4_c2_c5_1, x0           /* GCSPR_EL2 */
    mov x11, #TARWIN_GCSCR_KERNEL
    msr s3_4_c2_c5_0, x11          /* GCSCR_EL2 */
    isb
    str x1, [x9, #TARWIN_PERCPU_EXCEPTION_GCS]
    ldr x11, [x9, #TARWIN_PERCPU_USER_GCS]
    orr x11, x11, #(1 << TARWIN_PERCPU_GCS_KERNEL)
    str x11, [x9, #TARWIN_PERCPU_USER_GCS]
    mov sp, x4
    mov x29, xzr
    mov x30, xzr
    msr daif, x10
    mov x0, x3
    mov x16, x2
    br x16
9:  mov x0, xzr
    ret

/* Optional FEAT_MTE primitives.  Every entry point is called only after the
 * SMP composition proves the feature machine-wide.  Swift performs extent,
 * alignment and tag-value validation; these routines are exact serialized
 * architectural operations and deliberately do not probe for support.
 */
.balign 16
.globl tarwin_aarch64_mte_read_rgsr
tarwin_aarch64_mte_read_rgsr:
    bti c
    mrs x0, rgsr_el1
    ret

.balign 16
.globl tarwin_aarch64_mte_write_rgsr
tarwin_aarch64_mte_write_rgsr:
    bti c
    msr rgsr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_mte_read_gcr
tarwin_aarch64_mte_read_gcr:
    bti c
    mrs x0, gcr_el1
    ret

.balign 16
.globl tarwin_aarch64_mte_write_gcr
tarwin_aarch64_mte_write_gcr:
    bti c
    msr gcr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_mte_read_tfsr_el2
tarwin_aarch64_mte_read_tfsr_el2:
    bti c
    mrs x0, tfsr_el2
    ret

.balign 16
.globl tarwin_aarch64_mte_write_tfsr_el2
tarwin_aarch64_mte_write_tfsr_el2:
    bti c
    msr tfsr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_mte_read_tfsre0_el1
tarwin_aarch64_mte_read_tfsre0_el1:
    bti c
    mrs x0, tfsre0_el1
    ret

.balign 16
.globl tarwin_aarch64_mte_write_tfsre0_el1
tarwin_aarch64_mte_write_tfsre0_el1:
    bti c
    msr tfsre0_el1, x0
    isb
    ret

/* x0 is exactly zero to enable checking or nonzero to set the TCO override. */
.balign 16
.globl tarwin_aarch64_mte_write_tco
tarwin_aarch64_mte_write_tco:
    bti c
    cbnz x0, 1f
    msr tco, #0
    b 2f
1:  msr tco, #1
2:  isb
    ret

/* Insert a random allocation tag into the canonical input address using the
 * RGSR/GCR state programmed by composition. */
.balign 16
.globl tarwin_aarch64_mte_irg
tarwin_aarch64_mte_irg:
    bti c
    irg x0, x0
    ret

/* Load the allocation tag of one validated 16-byte-granule-aligned address. */
.balign 16
.globl tarwin_aarch64_mte_load_granule_tag
tarwin_aarch64_mte_load_granule_tag:
    bti c
    ldg x0, [x0]
    ubfx x0, x0, #56, #4
    ret

/* Store tag x1 bits [3:0] into the granule at address x0.  STG reads the tag
 * from bits [59:56] of its source register; all other source bits are inert.
 */
.balign 16
.globl tarwin_aarch64_mte_store_granule_tag
tarwin_aarch64_mte_store_granule_tag:
    bti c
    lsl x1, x1, #56
    stg x1, [x0]
    ret

/* Zero x1 bytes (a nonzero multiple of 16 validated in Swift) at x0 and tag
 * every granule with x2.  Pair-granule stores keep allocator initialization
 * proportional to memory size rather than to a per-instruction Swift call. */
.balign 16
.globl tarwin_aarch64_mte_zero_and_tag
tarwin_aarch64_mte_zero_and_tag:
    bti c
    lsl x2, x2, #56
1:  cmp x1, #32
    b.lo 2f
    stz2g x2, [x0], #32
    sub x1, x1, #32
    b 1b
2:  cbz x1, 3f
    stzg x2, [x0]
3:  ret

/* Save the 1,024 allocation tags of one 16 KiB page at x0 into exactly 512
 * bytes at x1.  Even granules occupy low nibbles and odd granules high nibbles,
 * the compression/swap layout shared with tarwin-mm. */
.balign 16
.globl tarwin_aarch64_mte_save_page_tags
tarwin_aarch64_mte_save_page_tags:
    bti c
    mov x2, #512
    mov x3, x0
    mov x4, x1
1:  ldg x5, [x3]
    add x3, x3, #16
    ubfx x5, x5, #56, #4
    ldg x6, [x3]
    add x3, x3, #16
    ubfx x6, x6, #56, #4
    orr x5, x5, x6, lsl #4
    strb w5, [x4], #1
    subs x2, x2, #1
    b.ne 1b
    ret

/* Restore the packed 512-byte tag image at x1 into the 16 KiB page at x0.
 * The destination remains unpublished until the caller has validated and
 * released the complete frame. */
.balign 16
.globl tarwin_aarch64_mte_restore_page_tags
tarwin_aarch64_mte_restore_page_tags:
    bti c
    mov x2, #512
    mov x3, x0
    mov x4, x1
1:  ldrb w5, [x4], #1
    and x6, x5, #0xf
    lsl x6, x6, #56
    stg x6, [x3]
    add x3, x3, #16
    lsr x6, x5, #4
    lsl x6, x6, #56
    stg x6, [x3]
    add x3, x3, #16
    subs x2, x2, #1
    b.ne 1b
    ret

/* Scheduler and spin-wait hints. */
.balign 16
.globl tarwin_aarch64_wfi
tarwin_aarch64_wfi:
    bti c
    dsb sy
    wfi
    ret

.balign 16
.globl tarwin_aarch64_sev
tarwin_aarch64_sev:
    bti c
    sev
    ret

.balign 16
.globl tarwin_aarch64_pause
tarwin_aarch64_pause:
    bti c
    yield
    ret


/* Firmware idle states (Tarwin sections 12.7 and 26.1; decision AA-056).
 *
 * uint64_t tarwin_aarch64_cpu_suspend(power_state, block)
 *
 * Calls PSCI CPU_SUSPEND with `power_state`.  `block` is the upper-half
 * address of this CPU's suspend block (ArmSuspendContextLayout), whose
 * caller-owned words name its own physical address, the physical address of
 * tarwin_aarch64_suspend_resume_entry, a transition root that maps
 * tarwin_aarch64_enable_translation at its physical address, the kernel
 * pointer-authentication key block and the optional register banks in use.
 *
 * A power-down state loses every register of the CPU.  Before the call the
 * routine stores in the block what the kernel needs back: the callee-saved
 * registers, the stack pointer, the translation, exception, per-CPU, timer
 * and interrupt-interface registers and the optional banks.  Firmware then
 * either returns from the call (the state kept context, the request was
 * refused, or a wake event came before power was removed) or starts the CPU
 * again at tarwin_aarch64_suspend_resume_entry with the MMU off; that path
 * puts every stored register back and returns to this routine's caller as if
 * the call had returned.
 *
 * Returns TARWIN_SUSPEND_REFUSED with nothing changed when a precondition
 * fails, TARWIN_SUSPEND_RETURNED when firmware returned (its result word is
 * in the block) and TARWIN_SUSPEND_RESTORED after a wake through the resume
 * entry.  Preconditions, all checked before the first store: every DAIF
 * exception masked, translation on in the VHE host regime (E2H and TGE), the
 * routine, its return address, the stack, the vectors and the block in the
 * upper half, SVE and SME access trapped (no live scalable state in the
 * registers), no interrupt active on the CPU interface, and a block that is
 * idle and names aligned, in-range addresses.
 *
 * The return address is signed before it is stored and authenticated after
 * it is loaded, with the stack pointer as modifier, so a rewritten block
 * cannot choose where the wake returns.
 */
.macro TARWIN_SUSPEND_SAVE reg, offset
    mrs x9, \reg
    str x9, [x1, #\offset]
.endm
.macro TARWIN_SUSPEND_LOAD reg, offset
    ldr x9, [x19, #\offset]
    msr \reg, x9
.endm

.balign 16
.globl tarwin_aarch64_cpu_suspend
.type tarwin_aarch64_cpu_suspend, %function
tarwin_aarch64_cpu_suspend:
    bti c
    mrs x9, daif
    cmp x9, #0x3c0
    b.ne 90f
    mrs x9, sctlr_el2
    tbz x9, #0, 90f
    mrs x9, hcr_el2
    tbz x9, #34, 90f              /* E2H */
    tbz x9, #27, 90f              /* TGE: no guest context is loaded */
    mov x10, #0xffff800000000000
    cmp x1, x10
    b.lo 90f
    tst x1, #63
    b.ne 90f
    adr x9, .
    cmp x9, x10
    b.lo 90f
    cmp x30, x10
    b.lo 90f
    mov x9, sp
    cmp x9, x10
    b.lo 90f
    mrs x9, vbar_el2
    cmp x9, x10
    b.lo 90f
    mrs x9, cptr_el2              /* CPACR layout under E2H */
    tst x9, #(3 << 16)            /* ZEN */
    b.ne 90f
    tst x9, #(3 << 24)            /* SMEN */
    b.ne 90f
    ldr x9, [x1, #TARWIN_SUSPEND_STATE]
    cbnz x9, 90f
    ldp x11, x12, [x1, #TARWIN_SUSPEND_ENTRY]      /* entry, block physical */
    cbz x11, 90f
    tst x11, #3
    b.ne 90f
    cbz x12, 90f
    tst x12, #63
    b.ne 90f
    ldp x13, x14, [x1, #TARWIN_SUSPEND_TRANSITION] /* transition root, keys */
    cbz x13, 90f
    tst x13, #0x3fff
    b.ne 90f
    cbz x14, 90f
    tst x14, #7
    b.ne 90f
    orr x9, x11, x12
    orr x9, x9, x13
    orr x9, x9, x14
    lsr x9, x9, #48
    cbnz x9, 90f
    mrs x9, s3_4_c2_c0_1          /* TTBR1_EL2 */
    cmp x9, x13
    b.eq 90f
    ldr x15, [x1, #TARWIN_SUSPEND_FEATURES]
    lsr x9, x15, #6
    cbnz x9, 90f
    mrs x9, icc_sre_el2
    tbz x9, #0, 1f
    mrs x9, icc_rpr_el1           /* 0xff: no interrupt is active */
    cmp x9, #0xff
    b.ne 90f
1:
    paciasp
    str x1, [x1, #TARWIN_SUSPEND_VIRTUAL]
    adr x9, tarwin_aarch64_suspend_resumed
    str x9, [x1, #TARWIN_SUSPEND_CONTINUATION]
    mov x9, sp
    str x9, [x1, #TARWIN_SUSPEND_SP]
    stp x19, x20, [x1, #TARWIN_SUSPEND_X19]
    stp x21, x22, [x1, #TARWIN_SUSPEND_X21]
    stp x23, x24, [x1, #TARWIN_SUSPEND_X23]
    stp x25, x26, [x1, #TARWIN_SUSPEND_X25]
    stp x27, x28, [x1, #TARWIN_SUSPEND_X27]
    stp x29, x30, [x1, #TARWIN_SUSPEND_X29]

    /* PSTATE.PAN, SSBS and DIT (and TCO with tagging) sit at their own bit
     * positions, so one word holds them. */
    mrs x9, pan
    mrs x10, ssbs
    orr x9, x9, x10
    mrs x10, dit
    orr x9, x9, x10
    tbz x15, #TARWIN_SUSPEND_HAS_MTE, 1f
    mrs x10, tco
    orr x9, x9, x10
1:  str x9, [x1, #TARWIN_SUSPEND_PSTATE]

    TARWIN_SUSPEND_SAVE sctlr_el2, TARWIN_SUSPEND_SCTLR
    TARWIN_SUSPEND_SAVE tcr_el2, TARWIN_SUSPEND_TCR
    TARWIN_SUSPEND_SAVE mair_el2, TARWIN_SUSPEND_MAIR
    TARWIN_SUSPEND_SAVE ttbr0_el2, TARWIN_SUSPEND_TTBR0
    TARWIN_SUSPEND_SAVE s3_4_c2_c0_1, TARWIN_SUSPEND_TTBR1
    TARWIN_SUSPEND_SAVE vbar_el2, TARWIN_SUSPEND_VBAR
    TARWIN_SUSPEND_SAVE hcr_el2, TARWIN_SUSPEND_HCR
    TARWIN_SUSPEND_SAVE cptr_el2, TARWIN_SUSPEND_CPTR
    TARWIN_SUSPEND_SAVE mdcr_el2, TARWIN_SUSPEND_MDCR
    TARWIN_SUSPEND_SAVE cnthctl_el2, TARWIN_SUSPEND_CNTHCTL
    TARWIN_SUSPEND_SAVE tpidr_el1, TARWIN_SUSPEND_TPIDR_EL1
    TARWIN_SUSPEND_SAVE tpidr_el2, TARWIN_SUSPEND_TPIDR_EL2
    TARWIN_SUSPEND_SAVE tpidr_el0, TARWIN_SUSPEND_TPIDR_EL0
    TARWIN_SUSPEND_SAVE tpidrro_el0, TARWIN_SUSPEND_TPIDRRO_EL0
    TARWIN_SUSPEND_SAVE sp_el0, TARWIN_SUSPEND_SP_EL0
    TARWIN_SUSPEND_SAVE cnthp_ctl_el2, TARWIN_SUSPEND_CNTHP_CTL
    TARWIN_SUSPEND_SAVE cnthp_cval_el2, TARWIN_SUSPEND_CNTHP_CVAL
    mrs x9, icc_sre_el2
    str x9, [x1, #TARWIN_SUSPEND_ICC_SRE]
    tbz x9, #0, 1f                /* no system-register interface in use */
    TARWIN_SUSPEND_SAVE icc_ctlr_el1, TARWIN_SUSPEND_ICC_CTLR
    TARWIN_SUSPEND_SAVE icc_pmr_el1, TARWIN_SUSPEND_ICC_PMR
    TARWIN_SUSPEND_SAVE icc_bpr1_el1, TARWIN_SUSPEND_ICC_BPR1
    TARWIN_SUSPEND_SAVE icc_igrpen1_el1, TARWIN_SUSPEND_ICC_IGRPEN1
1:  tbz x15, #TARWIN_SUSPEND_HAS_TCR2, 1f
    TARWIN_SUSPEND_SAVE s3_4_c2_c0_3, TARWIN_SUSPEND_TCR2       /* TCR2_EL2 */
1:  tbz x15, #TARWIN_SUSPEND_HAS_PIE, 1f
    TARWIN_SUSPEND_SAVE s3_4_c10_c2_3, TARWIN_SUSPEND_PIR       /* PIR_EL2 */
    TARWIN_SUSPEND_SAVE s3_4_c10_c2_2, TARWIN_SUSPEND_PIRE0     /* PIRE0_EL2 */
1:  tbz x15, #TARWIN_SUSPEND_HAS_POE, 1f
    TARWIN_SUSPEND_SAVE s3_4_c10_c2_4, TARWIN_SUSPEND_POR       /* POR_EL2 */
    TARWIN_SUSPEND_SAVE s3_3_c10_c2_4, TARWIN_SUSPEND_POR_EL0   /* POR_EL0 */
1:  tbz x15, #TARWIN_SUSPEND_HAS_GCS, 1f
    TARWIN_SUSPEND_SAVE s3_4_c2_c5_0, TARWIN_SUSPEND_GCSCR      /* GCSCR_EL2 */
    TARWIN_SUSPEND_SAVE s3_4_c2_c5_1, TARWIN_SUSPEND_GCSPR      /* GCSPR_EL2 */
    TARWIN_SUSPEND_SAVE s3_0_c2_c5_2, TARWIN_SUSPEND_GCSCRE0    /* GCSCRE0_EL1 */
    TARWIN_SUSPEND_SAVE s3_3_c2_c5_1, TARWIN_SUSPEND_GCSPR_EL0  /* GCSPR_EL0 */
1:  tbz x15, #TARWIN_SUSPEND_HAS_MTE, 1f
    TARWIN_SUSPEND_SAVE rgsr_el1, TARWIN_SUSPEND_RGSR
    TARWIN_SUSPEND_SAVE gcr_el1, TARWIN_SUSPEND_GCR
    TARWIN_SUSPEND_SAVE tfsr_el2, TARWIN_SUSPEND_TFSR
    TARWIN_SUSPEND_SAVE tfsre0_el1, TARWIN_SUSPEND_TFSRE0
1:
    /* The vector-length registers are reachable only with their access
     * enabled, which the checks above found off: open it for the reads. */
    tst x15, #((1 << TARWIN_SUSPEND_HAS_SVE) | (1 << TARWIN_SUSPEND_HAS_SME))
    b.eq 3f
    mrs x10, cptr_el2
    mov x11, x10
    tbz x15, #TARWIN_SUSPEND_HAS_SVE, 1f
    orr x11, x11, #(3 << 16)
1:  tbz x15, #TARWIN_SUSPEND_HAS_SME, 1f
    orr x11, x11, #(3 << 24)
1:  msr cptr_el2, x11
    isb
    tbz x15, #TARWIN_SUSPEND_HAS_SVE, 1f
    TARWIN_SUSPEND_SAVE s3_4_c1_c2_0, TARWIN_SUSPEND_ZCR        /* ZCR_EL2 */
1:  tbz x15, #TARWIN_SUSPEND_HAS_SME, 1f
    TARWIN_SUSPEND_SAVE s3_4_c1_c2_6, TARWIN_SUSPEND_SMCR       /* SMCR_EL2 */
1:  msr cptr_el2, x10
    isb
3:
    ldr x9, =TARWIN_SUSPEND_ARMED
    str x9, [x1, #TARWIN_SUSPEND_STATE]

    /* The resume entry reads the block with the MMU and so the data cache
     * off: clean it to the point of coherency. */
    mrs x9, ctr_el0
    ubfx x9, x9, #16, #4          /* DminLine: log2 words per line */
    mov x10, #4
    lsl x10, x10, x9              /* line bytes */
    sub x11, x10, #1
    bic x11, x1, x11
    add x12, x1, #TARWIN_SUSPEND_SIZE
1:  dc cvac, x11
    add x11, x11, x10
    cmp x11, x12
    b.lo 1b
    dsb sy

    mov x19, x1                   /* stored above; firmware preserves it */
    mov w1, w0
    ldp x2, x3, [x19, #TARWIN_SUSPEND_ENTRY]
    ldr x0, =0xc4000001           /* CPU_SUSPEND, SMC64 */
    smc #0
    isb
    str x0, [x19, #TARWIN_SUSPEND_RESULT]
    str xzr, [x19, #TARWIN_SUSPEND_STATE]
    ldr x19, [x19, #TARWIN_SUSPEND_X19]
    mov x0, #TARWIN_SUSPEND_RETURNED
    autiasp
    ret
90: mov x0, #TARWIN_SUSPEND_REFUSED
    ret
    .ltorg

/* Where firmware starts a CPU that a power-down idle state stopped: EL2,
 * MMU off, x0 = the physical address of the suspend block, exactly as the
 * call named them.  A CPU that arrives in any other state, or with a block
 * that tarwin_aarch64_cpu_suspend did not arm, is kept offline: nothing it
 * holds can be trusted to describe a kernel context.
 */
.balign 16
.globl tarwin_aarch64_suspend_resume_entry
.type tarwin_aarch64_suspend_resume_entry, %function
tarwin_aarch64_suspend_resume_entry:
    bti c
    msr daifset, #0xf
    mrs x9, CurrentEL
    cmp x9, #0x8
    b.ne tarwin_aarch64_bad_entry
    mrs x10, sctlr_el2
    tst x10, #1
    b.ne tarwin_aarch64_bad_entry
    tst x10, #0x2000000
    b.ne tarwin_aarch64_bad_entry
    msr pan, #1
    msr ssbs, #1
    cbz x0, tarwin_aarch64_bad_entry
    tst x0, #63
    b.ne tarwin_aarch64_bad_entry
    mov x19, x0
    ldr x9, [x19, #TARWIN_SUSPEND_STATE]
    ldr x10, =TARWIN_SUSPEND_ARMED
    cmp x9, x10
    b.ne tarwin_aarch64_bad_entry
    ldr x9, [x19, #TARWIN_SUSPEND_PHYSICAL]
    cmp x9, x19
    b.ne tarwin_aarch64_bad_entry

    /* E2H first: it decides which registers the names below reach. */
    TARWIN_SUSPEND_LOAD hcr_el2, TARWIN_SUSPEND_HCR
    isb
    /* Section 6.7: the keys are in place before any kernel code runs. */
    ldr x16, [x19, #TARWIN_SUSPEND_KEYS]
    bl tarwin_aarch64_install_cfi
    ldr x15, [x19, #TARWIN_SUSPEND_FEATURES]
    tbz x15, #TARWIN_SUSPEND_HAS_TCR2, 1f
    TARWIN_SUSPEND_LOAD s3_4_c2_c0_3, TARWIN_SUSPEND_TCR2
1:  tbz x15, #TARWIN_SUSPEND_HAS_PIE, 1f
    TARWIN_SUSPEND_LOAD s3_4_c10_c2_3, TARWIN_SUSPEND_PIR
    TARWIN_SUSPEND_LOAD s3_4_c10_c2_2, TARWIN_SUSPEND_PIRE0
1:  tbz x15, #TARWIN_SUSPEND_HAS_POE, 2f
    TARWIN_SUSPEND_LOAD s3_4_c10_c2_4, TARWIN_SUSPEND_POR
    TARWIN_SUSPEND_LOAD s3_3_c10_c2_4, TARWIN_SUSPEND_POR_EL0
2:  isb
    ldr x0, [x19, #TARWIN_SUSPEND_TRANSITION]
    ldr x1, [x19, #TARWIN_SUSPEND_TTBR1]
    ldr x2, [x19, #TARWIN_SUSPEND_TCR]
    ldr x3, [x19, #TARWIN_SUSPEND_MAIR]
    ldr x4, [x19, #TARWIN_SUSPEND_SCTLR]
    ldr x5, [x19, #TARWIN_SUSPEND_CONTINUATION]
    ldr x6, [x19, #TARWIN_SUSPEND_SP]
    ldr x7, [x19, #TARWIN_SUSPEND_VIRTUAL]
    /* The enable routine returns only to refuse; that parks the CPU. */
    adr x30, tarwin_aarch64_bad_entry
    b tarwin_aarch64_enable_translation
    .ltorg

/* The upper-half half of the resume: tarwin_aarch64_enable_translation
 * continues here on the stack the suspended caller had, x0 = the block.
 */
.balign 16
.type tarwin_aarch64_suspend_resumed, %function
tarwin_aarch64_suspend_resumed:
    bti c
    mov x19, x0
    /* Off the transition root, and nothing of it left cached. */
    TARWIN_SUSPEND_LOAD ttbr0_el2, TARWIN_SUSPEND_TTBR0
    isb
    tlbi vmalle1
    dsb nsh
    isb
    TARWIN_SUSPEND_LOAD vbar_el2, TARWIN_SUSPEND_VBAR
    TARWIN_SUSPEND_LOAD mdcr_el2, TARWIN_SUSPEND_MDCR
    TARWIN_SUSPEND_LOAD cnthctl_el2, TARWIN_SUSPEND_CNTHCTL
    TARWIN_SUSPEND_LOAD tpidr_el1, TARWIN_SUSPEND_TPIDR_EL1
    TARWIN_SUSPEND_LOAD tpidr_el2, TARWIN_SUSPEND_TPIDR_EL2
    TARWIN_SUSPEND_LOAD tpidr_el0, TARWIN_SUSPEND_TPIDR_EL0
    TARWIN_SUSPEND_LOAD tpidrro_el0, TARWIN_SUSPEND_TPIDRRO_EL0
    TARWIN_SUSPEND_LOAD sp_el0, TARWIN_SUSPEND_SP_EL0
    isb

    /* The CPU interface comes back the way it was first brought up, active
     * priorities cleared, and then takes the stored control values. */
    ldr x9, [x19, #TARWIN_SUSPEND_ICC_SRE]
    tbz x9, #0, 1f
    ldr x0, [x19, #TARWIN_SUSPEND_ICC_PMR]
    bl tarwin_aarch64_gic_cpu_init
    cbz x0, tarwin_aarch64_bad_entry
    TARWIN_SUSPEND_LOAD icc_ctlr_el1, TARWIN_SUSPEND_ICC_CTLR
    TARWIN_SUSPEND_LOAD icc_bpr1_el1, TARWIN_SUSPEND_ICC_BPR1
    TARWIN_SUSPEND_LOAD icc_igrpen1_el1, TARWIN_SUSPEND_ICC_IGRPEN1
    isb
1:
    ldr x15, [x19, #TARWIN_SUSPEND_FEATURES]
    tbz x15, #TARWIN_SUSPEND_HAS_MTE, 1f
    TARWIN_SUSPEND_LOAD rgsr_el1, TARWIN_SUSPEND_RGSR
    TARWIN_SUSPEND_LOAD gcr_el1, TARWIN_SUSPEND_GCR
    TARWIN_SUSPEND_LOAD tfsr_el2, TARWIN_SUSPEND_TFSR
    TARWIN_SUSPEND_LOAD tfsre0_el1, TARWIN_SUSPEND_TFSRE0
1:
    ldr x10, [x19, #TARWIN_SUSPEND_CPTR]
    mov x11, x10
    tbz x15, #TARWIN_SUSPEND_HAS_SVE, 1f
    orr x11, x11, #(3 << 16)
1:  tbz x15, #TARWIN_SUSPEND_HAS_SME, 1f
    orr x11, x11, #(3 << 24)
1:  msr cptr_el2, x11
    isb
    tbz x15, #TARWIN_SUSPEND_HAS_SVE, 1f
    TARWIN_SUSPEND_LOAD s3_4_c1_c2_0, TARWIN_SUSPEND_ZCR
1:  tbz x15, #TARWIN_SUSPEND_HAS_SME, 1f
    TARWIN_SUSPEND_LOAD s3_4_c1_c2_6, TARWIN_SUSPEND_SMCR
1:  msr cptr_el2, x10
    isb

    /* The comparator before its control, so it cannot fire on a stale one. */
    TARWIN_SUSPEND_LOAD cnthp_cval_el2, TARWIN_SUSPEND_CNTHP_CVAL
    TARWIN_SUSPEND_LOAD cnthp_ctl_el2, TARWIN_SUSPEND_CNTHP_CTL

    ldr x9, [x19, #TARWIN_SUSPEND_PSTATE]
    and x10, x9, #(1 << 22)
    msr pan, x10
    and x10, x9, #(1 << 12)
    msr ssbs, x10
    and x10, x9, #(1 << 24)
    msr dit, x10
    tbz x15, #TARWIN_SUSPEND_HAS_MTE, 1f
    and x10, x9, #(1 << 25)
    msr tco, x10
1:
    /* The guarded control stack last: no call is made between here and the
     * return, which pops the entry the suspended caller's call pushed. */
    tbz x15, #TARWIN_SUSPEND_HAS_GCS, 1f
    TARWIN_SUSPEND_LOAD s3_0_c2_c5_2, TARWIN_SUSPEND_GCSCRE0
    TARWIN_SUSPEND_LOAD s3_3_c2_c5_1, TARWIN_SUSPEND_GCSPR_EL0
    TARWIN_SUSPEND_LOAD s3_4_c2_c5_1, TARWIN_SUSPEND_GCSPR
    TARWIN_SUSPEND_LOAD s3_4_c2_c5_0, TARWIN_SUSPEND_GCSCR
1:  isb
    str xzr, [x19, #TARWIN_SUSPEND_RESULT]
    str xzr, [x19, #TARWIN_SUSPEND_STATE]
    ldp x21, x22, [x19, #TARWIN_SUSPEND_X21]
    ldp x23, x24, [x19, #TARWIN_SUSPEND_X23]
    ldp x25, x26, [x19, #TARWIN_SUSPEND_X25]
    ldp x27, x28, [x19, #TARWIN_SUSPEND_X27]
    ldp x29, x30, [x19, #TARWIN_SUSPEND_X29]
    ldp x19, x20, [x19, #TARWIN_SUSPEND_X19]
    mov x0, #TARWIN_SUSPEND_RESTORED
    autiasp
    ret

/* The address tarwin_aarch64_suspend_resume_entry is executing at: called
 * with the MMU off it is the physical address firmware must be given. */
.balign 16
.globl tarwin_aarch64_suspend_resume_entry_address
tarwin_aarch64_suspend_resume_entry_address:
    bti c
    adr x0, tarwin_aarch64_suspend_resume_entry
    ret


/* Section 25.8 host-to-guest and guest-to-host predictor overwrite, in the
 * forms of the per-CPU entry speculation word.  The word is read from the
 * frame copy the entry took while TPIDR_EL1 was still the host's: once the
 * guest has run, that register is the guest's own and nothing the exit
 * trusts may come through it.  Clobbers x13, x14 and, in the firmware
 * form, x0 to x3.  Every path joins at one SB, so a mispredicted selection
 * branch cannot carry guest-trained history past this point speculatively.
 * The form is fail-closed: a word no form describes stops the CPU rather
 * than entering or returning from the guest unmitigated.
 */
.macro TARWIN_AARCH64_PREDICTOR_OVERWRITE
    ldr x13, [sp, #TARWIN_GUEST_FRAME_SPEC]
    and x14, x13, #0xff
    cmp x14, #TARWIN_SPECULATION_CLEAR_INSTRUCTION
    b.eq 925f
    cmp x14, #TARWIN_SPECULATION_BRANCH_LOOP
    b.eq 926f
    cmp x14, #TARWIN_SPECULATION_FIRMWARE
    b.eq 928f
    cbz x14, 929f
    b 991f                      /* unknown form: stop, never run unmitigated */
925:
    hint #22                    /* CLRBHB */
    isb
    b 929f
926:
    ubfx x14, x13, #8, #16
    cbz x14, 991f               /* a zero-length loop clears nothing */
927:
    b 9271f
9271:
    subs x14, x14, #1
    b.ne 927b
    b 929f
928:
    mov w0, #0x3fff             /* SMCCC_ARCH_WORKAROUND_3 = 0x80003fff */
    movk w0, #0x8000, lsl #16
    smc #0                      /* SMCCC 1.1: x4...x17 are preserved */
929:
    sb
    b 992f
991:
    msr daifset, #0xf
9910:
    wfi
    b 9910b
992:
.endm

/* Hypervisor guest entry and exit (Tarwin section 23).
 *
 * uint64_t tarwin_aarch64_guest_run(uint64_t *state)
 *
 * state is the TARWIN_GUEST_SIZE block of TarwinArchAarch64Layout.h: guest
 * x0 to x30 in words 0 to 30, then SP_EL0, SP_EL1, the entry program
 * counter, the entry SPSR and the HCR_EL2 the guest runs with.  Every word
 * is read on entry and written back on exit, so after the exit the block
 * holds the exact interrupted guest state the hypervisor inspects or
 * resumes.  The syndrome words receive ESR_EL2, FAR_EL2 and HPFAR_EL2 on a
 * synchronous exit and zero on an asynchronous one; the slot word receives
 * the private vector slot that ended the run (8 synchronous, 9 IRQ, 10 FIQ,
 * 11 SError), which is what classifies the exit.
 *
 * The caller has every DAIF exception masked, runs at EL2h in the VHE host
 * regime (HCR_EL2 E2H and TGE set: no guest context is loaded), and has
 * written the stage-two translation, the virtual interrupt controller and
 * the EL1 system registers the guest is admitted with.  TPIDR_EL1 is the
 * per-CPU block whose speculation word names the section 25.8 overwrite,
 * run before the entry's eret and again after the exit before any host
 * state is reloaded.  The block's HCR must keep E2H set and RW set with TGE
 * clear; the SPSR must name AArch64 EL1h, EL1t or EL0 with IL clear.
 * Anything else returns TARWIN_GUEST_REFUSED with nothing changed.
 *
 * While the guest runs, VBAR_EL2 is the private table below whose lower-EL
 * AArch64 slots are the exit path.  Once in the guest every enabled host
 * interrupt the routing controls name and every trapped guest exception
 * arrives there, which is what ends the run: SP_EL2 was never the guest's
 * to touch, so the exit finds this routine's frame exactly where the entry
 * left it.  TPIDR_EL1 is the host per-CPU pointer, which the kernel relies
 * on invariantly, and the EL1 register file is the guest's while it runs:
 * the entry copies the speculation word into the frame before the eret and
 * the routine saves and restores TPIDR_EL1 itself.  The exit puts back the
 * caller's HCR_EL2 and VBAR_EL2, restores every callee-saved register and
 * returns TARWIN_GUEST_EXIT with the remaining caller-saved registers
 * cleared, so no guest value is left in a register the host's caller can
 * observe.  Every other EL1 system register the guest can reach — the
 * translation, control, timer and thread-identity words of the EL1&0
 * regime, SP_EL0 included — is the hypervisor's to switch around the call,
 * as are floating-point, vector, scalable-vector, memory-tagging,
 * pointer-authentication key and guarded-control-stack state.
 *
 * The frame on the host stack: callee-saved pairs at 0 to 95, host HCR at
 * 96, host VBAR at 104, the state pointer at 112, the exit's first scratch
 * at 120 and the vector slot at 128.
 */
.equ TARWIN_GUEST_FRAME_HCR, 96
.equ TARWIN_GUEST_FRAME_VBAR, 104
.equ TARWIN_GUEST_FRAME_STATE, 112
.equ TARWIN_GUEST_FRAME_SCRATCH, 120
.equ TARWIN_GUEST_FRAME_SLOT, 128
.equ TARWIN_GUEST_FRAME_TPIDR, 136
.equ TARWIN_GUEST_FRAME_SPEC, 144
.equ TARWIN_GUEST_FRAME_SIZE, 160

.balign 16
.globl tarwin_aarch64_guest_run
.type tarwin_aarch64_guest_run, %function
tarwin_aarch64_guest_run:
    bti c
    mrs x9, daif
    cmp x9, #0x3c0
    b.ne 90f
    mrs x9, hcr_el2
    tbz x9, #34, 90f              /* E2H: the VHE host regime */
    tbz x9, #27, 90f              /* TGE: no guest context is loaded */
    tst x0, #7
    b.ne 90f
    ldr x10, [x0, #TARWIN_GUEST_HCR]
    tbz x10, #34, 90f             /* the guest cannot drop the host regime */
    tbnz x10, #27, 90f            /* TGE set would re-trap the host's own */
    tbz x10, #31, 90f             /* RW: only AArch64 guests are implemented */
    ldr x11, [x0, #TARWIN_GUEST_SPSR]
    tbnz x11, #4, 90f             /* AArch32 is outside the implemented state */
    tbnz x11, #20, 90f            /* IL */
    and x12, x11, #0xf
    cmp x12, #0x5                 /* EL1h */
    b.eq 1f
    cmp x12, #0x4                 /* EL1t */
    b.eq 1f
    cbnz x12, 90f                 /* only EL0 remains valid */
1:  mrs x9, tpidr_el1
    cbz x9, 90f                   /* the per-CPU block must exist */
    sub sp, sp, #TARWIN_GUEST_FRAME_SIZE
    stp x19, x20, [sp, #0]
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    stp x29, x30, [sp, #80]
    mrs x9, hcr_el2
    str x9, [sp, #TARWIN_GUEST_FRAME_HCR]
    mrs x9, vbar_el2
    str x9, [sp, #TARWIN_GUEST_FRAME_VBAR]
    str x0, [sp, #TARWIN_GUEST_FRAME_STATE]
    mrs x9, tpidr_el1
    str x9, [sp, #TARWIN_GUEST_FRAME_TPIDR]
    ldr x10, [x9, #TARWIN_PERCPU_SPECULATION]
    str x10, [sp, #TARWIN_GUEST_FRAME_SPEC]

    ldr x9, [x0, #TARWIN_GUEST_SP_EL0]
    msr sp_el0, x9
    ldr x9, [x0, #TARWIN_GUEST_SP_EL1]
    msr sp_el1, x9
    ldr x9, [x0, #TARWIN_GUEST_ELR]
    msr elr_el2, x9
    ldr x9, [x0, #TARWIN_GUEST_SPSR]
    msr spsr_el2, x9
    ldr x9, [x0, #TARWIN_GUEST_HCR]
    msr hcr_el2, x9
    adr x9, tarwin_aarch64_guest_vectors
    msr vbar_el2, x9
    isb

    /* Host to guest: the guest must not predict through what the host's own
     * branches left.  The state pointer is in the frame and every register
     * the overwrite uses is loaded with the guest's value below. */
    TARWIN_AARCH64_PREDICTOR_OVERWRITE

    ldr x9, [sp, #TARWIN_GUEST_FRAME_STATE]
    ldp x0, x1, [x9, #0]
    ldp x2, x3, [x9, #16]
    ldp x4, x5, [x9, #32]
    ldp x6, x7, [x9, #48]
    ldr x8, [x9, #64]
    ldp x10, x11, [x9, #80]
    ldp x12, x13, [x9, #96]
    ldp x14, x15, [x9, #112]
    ldp x16, x17, [x9, #128]
    ldr x18, [x9, #144]
    ldp x19, x20, [x9, #152]
    ldp x21, x22, [x9, #168]
    ldp x23, x24, [x9, #184]
    ldp x25, x26, [x9, #200]
    ldp x27, x28, [x9, #216]
    ldp x29, x30, [x9, #232]
    ldr x9, [x9, #72]
    eret

90: mov x0, #TARWIN_GUEST_REFUSED
    ret

/* The private vector table of the run: 2,048-byte aligned, sixteen slots.
 * The same-EL and lower-AArch32 slots are unreachable by construction —
 * DAIF is masked until the eret, the guest is AArch64 and no host code runs
 * while the table is installed — and stop the CPU rather than returning
 * into a host that lost its continuation.  The lower-EL AArch64 slots are
 * the exit. */
.balign 2048
.globl tarwin_aarch64_guest_vectors
tarwin_aarch64_guest_vectors:
.irp slot,0,1,2,3,4,5,6,7
    b tarwin_aarch64_guest_vector_dead
    .balign 128
.endr
    str x9, [sp, #TARWIN_GUEST_FRAME_SCRATCH]
    mov x9, #TARWIN_GUEST_SLOT_SYNC
    str x9, [sp, #TARWIN_GUEST_FRAME_SLOT]
    b tarwin_aarch64_guest_exit
    .balign 128
    str x9, [sp, #TARWIN_GUEST_FRAME_SCRATCH]
    mov x9, #TARWIN_GUEST_SLOT_IRQ
    str x9, [sp, #TARWIN_GUEST_FRAME_SLOT]
    b tarwin_aarch64_guest_exit
    .balign 128
    str x9, [sp, #TARWIN_GUEST_FRAME_SCRATCH]
    mov x9, #TARWIN_GUEST_SLOT_FIQ
    str x9, [sp, #TARWIN_GUEST_FRAME_SLOT]
    b tarwin_aarch64_guest_exit
    .balign 128
    str x9, [sp, #TARWIN_GUEST_FRAME_SCRATCH]
    mov x9, #TARWIN_GUEST_SLOT_SERROR
    str x9, [sp, #TARWIN_GUEST_FRAME_SLOT]
    b tarwin_aarch64_guest_exit
    .balign 128
.irp slot,12,13,14,15
    b tarwin_aarch64_guest_vector_dead
    .balign 128
.endr

.balign 16
tarwin_aarch64_guest_vector_dead:
    msr daifset, #0xf
0:  wfi
    b 0b

.balign 16
.type tarwin_aarch64_guest_exit, %function
tarwin_aarch64_guest_exit:
    /* sp is the frame the entry left in SP_EL2: the guest never had access
     * to it.  x9 is already in the scratch word; take the state pointer and
     * store every guest register before any host use of the block. */
    ldr x9, [sp, #TARWIN_GUEST_FRAME_STATE]
    stp x0, x1, [x9, #0]
    stp x2, x3, [x9, #16]
    stp x4, x5, [x9, #32]
    stp x6, x7, [x9, #48]
    str x8, [x9, #64]
    stp x10, x11, [x9, #80]
    stp x12, x13, [x9, #96]
    stp x14, x15, [x9, #112]
    stp x16, x17, [x9, #128]
    str x18, [x9, #144]
    stp x19, x20, [x9, #152]
    stp x21, x22, [x9, #168]
    stp x23, x24, [x9, #184]
    stp x25, x26, [x9, #200]
    stp x27, x28, [x9, #216]
    stp x29, x30, [x9, #232]
    ldr x10, [sp, #TARWIN_GUEST_FRAME_SCRATCH]
    str x10, [x9, #72]            /* the guest's x9 */
    mrs x10, sp_el0
    str x10, [x9, #TARWIN_GUEST_SP_EL0]
    mrs x10, sp_el1
    str x10, [x9, #TARWIN_GUEST_SP_EL1]
    mrs x10, elr_el2
    str x10, [x9, #TARWIN_GUEST_ELR]
    mrs x10, spsr_el2
    str x10, [x9, #TARWIN_GUEST_SPSR]
    mrs x10, hcr_el2
    str x10, [x9, #TARWIN_GUEST_HCR]
    ldr x10, [sp, #TARWIN_GUEST_FRAME_SLOT]
    str x10, [x9, #TARWIN_GUEST_SLOT]
    cmp x10, #TARWIN_GUEST_SLOT_SYNC
    b.ne 1f
    mrs x11, esr_el2
    str x11, [x9, #TARWIN_GUEST_ESR]
    mrs x11, far_el2
    str x11, [x9, #TARWIN_GUEST_FAR]
    mrs x11, hpfar_el2
    str x11, [x9, #TARWIN_GUEST_HPFAR]
    b 2f
1:  str xzr, [x9, #TARWIN_GUEST_ESR]
    str xzr, [x9, #TARWIN_GUEST_FAR]
    str xzr, [x9, #TARWIN_GUEST_HPFAR]
2:
    /* Guest to host: no host state may be reloaded where guest-trained
     * history still reaches speculation.  The guest registers are already
     * in the block, so the overwrite's clobber carries nothing. */
    TARWIN_AARCH64_PREDICTOR_OVERWRITE

    ldr x9, [sp, #TARWIN_GUEST_FRAME_HCR]
    msr hcr_el2, x9
    ldr x9, [sp, #TARWIN_GUEST_FRAME_VBAR]
    msr vbar_el2, x9
    ldr x9, [sp, #TARWIN_GUEST_FRAME_TPIDR]
    msr tpidr_el1, x9               /* the host per-CPU pointer is its own */
    isb
    ldp x19, x20, [sp, #0]
    ldp x21, x22, [sp, #16]
    ldp x23, x24, [sp, #32]
    ldp x25, x26, [sp, #48]
    ldp x27, x28, [sp, #64]
    ldp x29, x30, [sp, #80]
    add sp, sp, #TARWIN_GUEST_FRAME_SIZE
    mov x0, #TARWIN_GUEST_EXIT
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    mov x7, xzr
    mov x8, xzr
    mov x9, xzr
    mov x10, xzr
    mov x11, xzr
    mov x12, xzr
    mov x13, xzr
    mov x14, xzr
    mov x15, xzr
    mov x16, xzr
    mov x17, xzr
    mov x18, xzr
    ret



/* Guest EL1 system-register capture and publication (Tarwin section 23).
 *
 * void tarwin_aarch64_guest_system_capture(uint64_t *state)
 * void tarwin_aarch64_guest_system_publish(const uint64_t *state)
 *
 * The sparse words are in ArmGuestSystemStateLayout order. These routines
 * transfer every architectural word of that layout except CNTKCTL_EL1 and
 * the physical/virtual timer control and compare registers, which already
 * have exact validated primitives in GuestCounterControl.swift and
 * GuestTimers.swift. CNTVOFF_EL2 is included here because it is per-vCPU
 * translation of counter time rather than one of those timer frames.
 *
 * Capture is forward architectural order. Publication is reverse dependency
 * order for the core registers: stack, PAR and counter-offset state first,
 * identity/exception state next, translation tables before TCR, and SCTLR_EL1
 * last. These are exact register transfers, not policy; machine-shape
 * admission and serialization of the stopped vCPU are the validated Swift
 * boundary. No host register is saved here: the composition owns switching
 * host and guest ownership of these lower-level registers around the call.
 */
.balign 16
.globl tarwin_aarch64_guest_system_capture
tarwin_aarch64_guest_system_capture:
    bti c
    mrs x8, sctlr_el1
    str x8, [x0, #0]
    mrs x8, tcr_el1
    str x8, [x0, #8]
    mrs x8, ttbr0_el1
    str x8, [x0, #16]
    mrs x8, ttbr1_el1
    str x8, [x0, #24]
    mrs x8, mair_el1
    str x8, [x0, #32]
    mrs x8, amair_el1
    str x8, [x0, #40]
    mrs x8, esr_el1
    str x8, [x0, #48]
    mrs x8, far_el1
    str x8, [x0, #56]
    mrs x8, actlr_el1
    str x8, [x0, #64]
    mrs x8, cpacr_el1
    str x8, [x0, #72]
    mrs x8, tpidr_el0
    str x8, [x0, #80]
    mrs x8, tpidrro_el0
    str x8, [x0, #88]
    mrs x8, tpidr_el1
    str x8, [x0, #96]
    mrs x8, contextidr_el1
    str x8, [x0, #104]
    mrs x8, vbar_el1
    str x8, [x0, #112]
    mrs x8, cntvoff_el2
    str x8, [x0, #160]
    mrs x8, par_el1
    str x8, [x0, #168]
    mrs x8, sp_el0
    str x8, [x0, #176]
    ret

.balign 16
.globl tarwin_aarch64_guest_system_publish
tarwin_aarch64_guest_system_publish:
    bti c
    ldr x8, [x0, #176]
    msr sp_el0, x8
    ldr x8, [x0, #168]
    msr par_el1, x8
    ldr x8, [x0, #160]
    msr cntvoff_el2, x8
    ldr x8, [x0, #112]
    msr vbar_el1, x8
    ldr x8, [x0, #104]
    msr contextidr_el1, x8
    ldr x8, [x0, #96]
    msr tpidr_el1, x8
    ldr x8, [x0, #88]
    msr tpidrro_el0, x8
    ldr x8, [x0, #80]
    msr tpidr_el0, x8
    ldr x8, [x0, #72]
    msr cpacr_el1, x8
    ldr x8, [x0, #64]
    msr actlr_el1, x8
    ldr x8, [x0, #56]
    msr far_el1, x8
    ldr x8, [x0, #48]
    msr esr_el1, x8
    ldr x8, [x0, #40]
    msr amair_el1, x8
    ldr x8, [x0, #32]
    msr mair_el1, x8
    ldr x8, [x0, #24]
    msr ttbr1_el1, x8
    ldr x8, [x0, #16]
    msr ttbr0_el1, x8
    ldr x8, [x0, #8]
    msr tcr_el1, x8
    ldr x8, [x0]
    msr sctlr_el1, x8
    isb
    ret

/* Guest security-state capture and publication (Tarwin section 23).
 *
 * void tarwin_aarch64_guest_pac_capture(uint64_t *state)
 * void tarwin_aarch64_guest_pac_publish(const uint64_t *state)
 * void tarwin_aarch64_guest_mte_capture(uint64_t *state)
 * void tarwin_aarch64_guest_mte_publish(const uint64_t *state)
 *
 * PAC storage is the ten-word APIA/APIB/APDA/APDB/APGA bank in low-high
 * order. MTE storage is RGSR_EL1, GCR_EL1, TFSR_EL1 and TFSRE0_EL1. These
 * routines are register transfer only: feature admission, stopped-vCPU
 * ownership and host/guest switching are the validated Swift boundary. Key
 * material must never survive in scratch registers across return, so every
 * routine clears the temporaries it uses. The MTE routines may execute only
 * after machine-wide MTE2 proof; the instructions and registers are otherwise
 * outside the machine's implemented architecture.
 */
.balign 16
.globl tarwin_aarch64_guest_pac_capture
tarwin_aarch64_guest_pac_capture:
    bti c
    mrs x8, apiakeylo_el1
    str x8, [x0, #0]
    mrs x8, apiakeyhi_el1
    str x8, [x0, #8]
    mrs x8, apibkeylo_el1
    str x8, [x0, #16]
    mrs x8, apibkeyhi_el1
    str x8, [x0, #24]
    mrs x8, apdakeylo_el1
    str x8, [x0, #32]
    mrs x8, apdakeyhi_el1
    str x8, [x0, #40]
    mrs x8, apdbkeylo_el1
    str x8, [x0, #48]
    mrs x8, apdbkeyhi_el1
    str x8, [x0, #56]
    mrs x8, apgakeylo_el1
    str x8, [x0, #64]
    mrs x8, apgakeyhi_el1
    str x8, [x0, #72]
    mov x8, xzr
    ret

.balign 16
.globl tarwin_aarch64_guest_pac_publish
tarwin_aarch64_guest_pac_publish:
    bti c
    ldp x8, x9, [x0, #0]
    msr apiakeylo_el1, x8
    msr apiakeyhi_el1, x9
    ldp x8, x9, [x0, #16]
    msr apibkeylo_el1, x8
    msr apibkeyhi_el1, x9
    ldp x8, x9, [x0, #32]
    msr apdakeylo_el1, x8
    msr apdakeyhi_el1, x9
    ldp x8, x9, [x0, #48]
    msr apdbkeylo_el1, x8
    msr apdbkeyhi_el1, x9
    ldp x8, x9, [x0, #64]
    msr apgakeylo_el1, x8
    msr apgakeyhi_el1, x9
    isb
    mov x8, xzr
    mov x9, xzr
    ret

.balign 16
.globl tarwin_aarch64_guest_mte_capture
tarwin_aarch64_guest_mte_capture:
    bti c
    mrs x8, rgsr_el1
    str x8, [x0, #0]
    mrs x8, gcr_el1
    str x8, [x0, #8]
    mrs x8, tfsr_el1
    str x8, [x0, #16]
    mrs x8, tfsre0_el1
    str x8, [x0, #24]
    mov x8, xzr
    ret

.balign 16
.globl tarwin_aarch64_guest_mte_publish
tarwin_aarch64_guest_mte_publish:
    bti c
    ldr x8, [x0, #0]
    msr rgsr_el1, x8
    ldr x8, [x0, #8]
    msr gcr_el1, x8
    ldr x8, [x0, #16]
    msr tfsr_el1, x8
    ldr x8, [x0, #24]
    msr tfsre0_el1, x8
    isb
    mov x8, xzr
    ret

#endif /* __aarch64__ && __ELF__ */
