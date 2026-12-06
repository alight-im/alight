/*
 * Tarwin section 29.3 step 3: the reserved trampoline, aarch64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, clean_start, clean_end)
 *
 * Entered at EL2 with interrupts masked, every other CPU off through PSCI,
 * and the page holding this code mapped at its physical address.  It leaves
 * the CPU in the kernel entry state of section 6.6: EL2, MMU off, the range
 * [clean_start, clean_end) clean to the point of coherency, interrupts
 * masked, x0 = physical address of the boot information block.  The caller
 * cleans whatever else the new kernel reads before it turns its own caches
 * on (tarwin_soft_reboot_clean) and passes the loaded images here.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and branches to the copy.
 */
.arch armv8.5-a
/* MTE encodings are conditional at execution time. */
.arch_extension memtag

.section .text.tarwin_soft_reboot,"ax"
.balign 16
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,%function
tarwin_soft_reboot_trampoline:
    bti c
    msr daifset, #0xf
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4          /* log2 of the data line size in words */
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x2, x2, x6
1:  cmp x2, x3
    b.hs 2f
    dc cvac, x2
    add x2, x2, x5
    b 1b
2:  dsb sy
    /* Control-flow state belongs to the kernel being replaced.  BTI and
     * pointer authentication are SCTLR_EL2 controls and are cleared with the
     * old translation/caching state; a kernel entered by tarboot starts with
     * them off and installs its own keys before any other kernel code.  GCS
     * is optional: where ID_AA64PFR1_EL1.GCS (bits [47:44]) exists, turn off
     * the EL2 and EL0 controls before the first call of the new entry shim,
     * which must not push onto the old kernel's guarded control stack. */
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #44, #4
    cbz x4, 3f
    msr s3_4_c2_c5_0, xzr         /* GCSCR_EL2 */
    msr s3_0_c2_c5_2, xzr         /* GCSCRE0_EL1 */
    isb
3:  /* PAN is the same class of inherited security control: section 6.7 has
     * the entered kernel enable it in its own order, before any other kernel
     * code, rather than execute its entry shim under the replaced kernel's
     * access policy. */
    msr pan, #0
    /* Memory tagging's check modes and allocation-tag access controls are
     * optional composition policy of the same kind. TCO is current PSTATE
     * rather than a system-control field; clear it only where
     * ID_AA64PFR1_EL1.MTE (bits [11:8]) makes the encoding exist. Checking
     * is otherwise suppressed or enabled by residue the entered kernel did
     * not choose. */
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #8, #4
    cbz x4, 4f
    msr tco, #0
4:  /* PAC keys are material of the replaced kernel. They are inert once the
     * enables below are clear, but leaving them would still make the entered
     * kernel's first authenticated operations depend on whether it had or had
     * not completed its own key installation. Clear all five banks. */
    msr apiakeylo_el1, xzr
    msr apiakeyhi_el1, xzr
    msr apibkeylo_el1, xzr
    msr apibkeyhi_el1, xzr
    msr apdakeylo_el1, xzr
    msr apdakeyhi_el1, xzr
    msr apdbkeylo_el1, xzr
    msr apdbkeyhi_el1, xzr
    msr apgakeylo_el1, xzr
    msr apgakeyhi_el1, xzr
    mrs x4, sctlr_el2
    bic x4, x4, #1                /* M: stage-one translation off */
    bic x4, x4, #4                /* C: no data caching until the kernel says so */
    bic x4, x4, #(1 << 26)        /* EnDB */
    bic x4, x4, #(1 << 27)        /* EnDA */
    bic x4, x4, #(1 << 30)        /* EnIB */
    bic x4, x4, #(1 << 31)        /* EnIA */
    bic x4, x4, #(1 << 35)        /* BT0 */
    bic x4, x4, #(1 << 36)        /* BT */
    bic x4, x4, #(3 << 38)        /* TCF0: user tag checking off */
    bic x4, x4, #(3 << 40)        /* TCF: kernel tag checking off */
    bic x4, x4, #(1 << 42)        /* ATA0 */
    bic x4, x4, #(1 << 43)        /* ATA */
    bic x4, x4, #(1 << 57)        /* EPAN */
    msr sctlr_el2, x4
    isb
    /* Hypervisor and vector trap controls are likewise the replaced kernel's
     * composition state.  Tarwin's architectural mode is not neutral zero:
     * it is the fixed EL2&0 host regime, HCR_EL2.E2H/RW/TGE with every
     * optional trap, routing and guest control clear.  Once E2H is written,
     * CPTR_EL2 has its CPACR-form host layout.  FPEN 0b11 is the baseline
     * needed by kernel exception-frame machinery; SVE, SME and every other
     * trap control start closed until the entered kernel republishes them
     * from machine-wide evidence.  CPACR_EL1 receives the same baseline for
     * lower exception levels.  Translation is already off, so rewriting the
     * regime cannot reinterpret live host mappings. */
    mov x4, #(1 << 27)            /* TGE */
    orr x4, x4, #(1 << 31)        /* RW */
    orr x4, x4, #(1 << 34)        /* E2H */
    msr hcr_el2, x4
    isb
    mov x4, #(3 << 20)            /* FPEN: ordinary FP/vector only */
    msr cptr_el2, x4
    msr cpacr_el1, x4
    isb
    ic iallu
    tlbi alle2
    dsb sy
    isb
    mov x16, x0
    mov x0, x1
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
    mov x17, xzr
    mov x18, xzr
    mov x19, xzr
    mov x20, xzr
    mov x21, xzr
    mov x22, xzr
    mov x23, xzr
    mov x24, xzr
    mov x25, xzr
    mov x26, xzr
    mov x27, xzr
    mov x28, xzr
    mov x29, xzr
    mov x30, xzr
    mov sp, x4
    br x16
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_clean(start, end): clean [start, end) to the point
 * of coherency.  Ordinary kernel text; not part of the copied trampoline. */
.balign 16
.globl tarwin_soft_reboot_clean
.type tarwin_soft_reboot_clean,%function
tarwin_soft_reboot_clean:
    bti c
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x0, x0, x6
1:  cmp x0, x1
    b.hs 2f
    dc cvac, x0
    add x0, x0, x5
    b 1b
2:  dsb sy
    ret
.size tarwin_soft_reboot_clean, . - tarwin_soft_reboot_clean

/* void tarwin_soft_reboot_install(linear, physical): copy the trampoline
 * through `linear` to the reserved page that executes at `physical`.
 * This architecture needs no copy-dependent relocation, so `physical` is
 * not used by the copy routine itself. The copy is then made executable-coherent. */
.balign 16
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,%function
tarwin_soft_reboot_install:
    bti c
    adr x1, tarwin_soft_reboot_trampoline
    adr x2, tarwin_soft_reboot_trampoline_end
    mov x3, x0
1:  ldr w4, [x1], #4
    str w4, [x3], #4
    cmp x1, x2
    b.lo 1b
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x0, x0, x6
2:  dc cvau, x0
    add x0, x0, x5
    cmp x0, x3
    b.lo 2b
    dsb sy
    ic iallu
    dsb sy
    isb
    ret
.size tarwin_soft_reboot_install, . - tarwin_soft_reboot_install
