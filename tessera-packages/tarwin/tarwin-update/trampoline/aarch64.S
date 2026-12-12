/*
 * Tarwin section 29.3 step 3: the reserved trampoline, aarch64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, clean_start, clean_end)
 *
 * Entered at EL2 with interrupts masked, every other CPU off through PSCI,
 * and the page holding this code mapped at its physical address.  It leaves
 * the CPU in the kernel entry state of section 6.6: EL2, MMU off, the range
 * [clean_start, clean_end) clean to the point of coherency, interrupts
 * masked, x0 = physical address of the boot information block.  Security,
 * debug, timer, exception-vector, stack-selection and dormant user stack
 * control of the kernel being replaced is neutralized before the branch.  The caller
 * cleans whatever else the new kernel reads before it turns its own caches
 * on (tarwin_soft_reboot_clean) and passes the loaded images here.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and branches to the copy.
 */
.arch armv8.5-a
/* MTE and prediction-restriction encodings are conditional at execution time. */
.arch_extension memtag
.arch_extension predres2
/* SVE/SME encodings are conditional at execution time.  The instruction
 * stream executes them only after the machine's own feature fields say the
 * architectural state exists. */
.arch_extension sve2
.arch_extension sme2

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
    /* Hardware debugging is execution-control residue of the same kind as
     * control-flow state.  A surviving breakpoint can stop the entered kernel
     * before it has installed its section 28.5 session, while the address
     * registers carry where the replaced kernel chose execution or memory
     * access to stop.  Debug is implementation-counted rather than fixed at
     * four slots, so the resource counts come from ID_AA64DFR0_EL1.  A CPU
     * admitted to Tarwin implements the Armv8 debug architecture; a lower
     * DebugVer means the count fields are not usable evidence and there are
     * no architectural slots here to clear.  Once the locks and hypervisor
     * controls are neutral, MDSCR is written so global matching and stepping
     * are closed before any indexed control or address
     * word is changed.  Status bits such as the debug-channel full flags are
     * not enables and cannot be forced into an exact-zero contract. */
    mrs x4, id_aa64dfr0_el1
    and x5, x4, #0xf
    cmp x5, #6                  /* DebugVer: Armv8.0 debug */
    b.lo 98f
    /* Hypervisor debug trapping/routing and the two debug locks are also
     * execution-control residue.  Clear them before touching the indexed
     * banks: an OS lock makes those writes ineffective, while inherited
     * MDCR controls decide whose debug architecture the first instructions
     * observe.  The entered kernel republishes whichever trap or performance
     * controls its own composition admits. */
    msr mdcr_el2, xzr
    msr osdlr_el1, xzr
    msr oslar_el1, xzr
    isb
    msr mdscr_el1, xzr
    isb
    ubfx x5, x4, #12, #4
    cbz x5, 98f                 /* the architecture implements at least two */
    add x5, x5, #1              /* implemented breakpoints */
    ubfx x6, x4, #20, #4
    cbz x6, 98f                 /* the architecture implements at least two */
    add x6, x6, #1              /* implemented watchpoints */
    cmp x5, #1
    b.lt 10f
    msr s2_0_c0_c0_5, xzr     /* DBGBCR0_EL1 */
    cmp x5, #2
    b.lt 10f
    msr s2_0_c0_c1_5, xzr     /* DBGBCR1_EL1 */
    cmp x5, #3
    b.lt 10f
    msr s2_0_c0_c2_5, xzr     /* DBGBCR2_EL1 */
    cmp x5, #4
    b.lt 10f
    msr s2_0_c0_c3_5, xzr     /* DBGBCR3_EL1 */
    cmp x5, #5
    b.lt 10f
    msr s2_0_c0_c4_5, xzr     /* DBGBCR4_EL1 */
    cmp x5, #6
    b.lt 10f
    msr s2_0_c0_c5_5, xzr     /* DBGBCR5_EL1 */
    cmp x5, #7
    b.lt 10f
    msr s2_0_c0_c6_5, xzr     /* DBGBCR6_EL1 */
    cmp x5, #8
    b.lt 10f
    msr s2_0_c0_c7_5, xzr     /* DBGBCR7_EL1 */
    cmp x5, #9
    b.lt 10f
    msr s2_0_c0_c8_5, xzr     /* DBGBCR8_EL1 */
    cmp x5, #10
    b.lt 10f
    msr s2_0_c0_c9_5, xzr     /* DBGBCR9_EL1 */
    cmp x5, #11
    b.lt 10f
    msr s2_0_c0_c10_5, xzr     /* DBGBCR10_EL1 */
    cmp x5, #12
    b.lt 10f
    msr s2_0_c0_c11_5, xzr     /* DBGBCR11_EL1 */
    cmp x5, #13
    b.lt 10f
    msr s2_0_c0_c12_5, xzr     /* DBGBCR12_EL1 */
    cmp x5, #14
    b.lt 10f
    msr s2_0_c0_c13_5, xzr     /* DBGBCR13_EL1 */
    cmp x5, #15
    b.lt 10f
    msr s2_0_c0_c14_5, xzr     /* DBGBCR14_EL1 */
    cmp x5, #16
    b.lt 10f
    msr s2_0_c0_c15_5, xzr     /* DBGBCR15_EL1 */
10:
    cmp x6, #1
    b.lt 20f
    msr s2_0_c0_c0_7, xzr     /* DBGWCR0_EL1 */
    cmp x6, #2
    b.lt 20f
    msr s2_0_c0_c1_7, xzr     /* DBGWCR1_EL1 */
    cmp x6, #3
    b.lt 20f
    msr s2_0_c0_c2_7, xzr     /* DBGWCR2_EL1 */
    cmp x6, #4
    b.lt 20f
    msr s2_0_c0_c3_7, xzr     /* DBGWCR3_EL1 */
    cmp x6, #5
    b.lt 20f
    msr s2_0_c0_c4_7, xzr     /* DBGWCR4_EL1 */
    cmp x6, #6
    b.lt 20f
    msr s2_0_c0_c5_7, xzr     /* DBGWCR5_EL1 */
    cmp x6, #7
    b.lt 20f
    msr s2_0_c0_c6_7, xzr     /* DBGWCR6_EL1 */
    cmp x6, #8
    b.lt 20f
    msr s2_0_c0_c7_7, xzr     /* DBGWCR7_EL1 */
    cmp x6, #9
    b.lt 20f
    msr s2_0_c0_c8_7, xzr     /* DBGWCR8_EL1 */
    cmp x6, #10
    b.lt 20f
    msr s2_0_c0_c9_7, xzr     /* DBGWCR9_EL1 */
    cmp x6, #11
    b.lt 20f
    msr s2_0_c0_c10_7, xzr     /* DBGWCR10_EL1 */
    cmp x6, #12
    b.lt 20f
    msr s2_0_c0_c11_7, xzr     /* DBGWCR11_EL1 */
    cmp x6, #13
    b.lt 20f
    msr s2_0_c0_c12_7, xzr     /* DBGWCR12_EL1 */
    cmp x6, #14
    b.lt 20f
    msr s2_0_c0_c13_7, xzr     /* DBGWCR13_EL1 */
    cmp x6, #15
    b.lt 20f
    msr s2_0_c0_c14_7, xzr     /* DBGWCR14_EL1 */
    cmp x6, #16
    b.lt 20f
    msr s2_0_c0_c15_7, xzr     /* DBGWCR15_EL1 */
20:
    cmp x5, #1
    b.lt 30f
    msr s2_0_c0_c0_4, xzr     /* DBGBVR0_EL1 */
    cmp x5, #2
    b.lt 30f
    msr s2_0_c0_c1_4, xzr     /* DBGBVR1_EL1 */
    cmp x5, #3
    b.lt 30f
    msr s2_0_c0_c2_4, xzr     /* DBGBVR2_EL1 */
    cmp x5, #4
    b.lt 30f
    msr s2_0_c0_c3_4, xzr     /* DBGBVR3_EL1 */
    cmp x5, #5
    b.lt 30f
    msr s2_0_c0_c4_4, xzr     /* DBGBVR4_EL1 */
    cmp x5, #6
    b.lt 30f
    msr s2_0_c0_c5_4, xzr     /* DBGBVR5_EL1 */
    cmp x5, #7
    b.lt 30f
    msr s2_0_c0_c6_4, xzr     /* DBGBVR6_EL1 */
    cmp x5, #8
    b.lt 30f
    msr s2_0_c0_c7_4, xzr     /* DBGBVR7_EL1 */
    cmp x5, #9
    b.lt 30f
    msr s2_0_c0_c8_4, xzr     /* DBGBVR8_EL1 */
    cmp x5, #10
    b.lt 30f
    msr s2_0_c0_c9_4, xzr     /* DBGBVR9_EL1 */
    cmp x5, #11
    b.lt 30f
    msr s2_0_c0_c10_4, xzr     /* DBGBVR10_EL1 */
    cmp x5, #12
    b.lt 30f
    msr s2_0_c0_c11_4, xzr     /* DBGBVR11_EL1 */
    cmp x5, #13
    b.lt 30f
    msr s2_0_c0_c12_4, xzr     /* DBGBVR12_EL1 */
    cmp x5, #14
    b.lt 30f
    msr s2_0_c0_c13_4, xzr     /* DBGBVR13_EL1 */
    cmp x5, #15
    b.lt 30f
    msr s2_0_c0_c14_4, xzr     /* DBGBVR14_EL1 */
    cmp x5, #16
    b.lt 30f
    msr s2_0_c0_c15_4, xzr     /* DBGBVR15_EL1 */
30:
    cmp x6, #1
    b.lt 40f
    msr s2_0_c0_c0_6, xzr     /* DBGWVR0_EL1 */
    cmp x6, #2
    b.lt 40f
    msr s2_0_c0_c1_6, xzr     /* DBGWVR1_EL1 */
    cmp x6, #3
    b.lt 40f
    msr s2_0_c0_c2_6, xzr     /* DBGWVR2_EL1 */
    cmp x6, #4
    b.lt 40f
    msr s2_0_c0_c3_6, xzr     /* DBGWVR3_EL1 */
    cmp x6, #5
    b.lt 40f
    msr s2_0_c0_c4_6, xzr     /* DBGWVR4_EL1 */
    cmp x6, #6
    b.lt 40f
    msr s2_0_c0_c5_6, xzr     /* DBGWVR5_EL1 */
    cmp x6, #7
    b.lt 40f
    msr s2_0_c0_c6_6, xzr     /* DBGWVR6_EL1 */
    cmp x6, #8
    b.lt 40f
    msr s2_0_c0_c7_6, xzr     /* DBGWVR7_EL1 */
    cmp x6, #9
    b.lt 40f
    msr s2_0_c0_c8_6, xzr     /* DBGWVR8_EL1 */
    cmp x6, #10
    b.lt 40f
    msr s2_0_c0_c9_6, xzr     /* DBGWVR9_EL1 */
    cmp x6, #11
    b.lt 40f
    msr s2_0_c0_c10_6, xzr     /* DBGWVR10_EL1 */
    cmp x6, #12
    b.lt 40f
    msr s2_0_c0_c11_6, xzr     /* DBGWVR11_EL1 */
    cmp x6, #13
    b.lt 40f
    msr s2_0_c0_c12_6, xzr     /* DBGWVR12_EL1 */
    cmp x6, #14
    b.lt 40f
    msr s2_0_c0_c13_6, xzr     /* DBGWVR13_EL1 */
    cmp x6, #15
    b.lt 40f
    msr s2_0_c0_c14_6, xzr     /* DBGWVR14_EL1 */
    cmp x6, #16
    b.lt 40f
    msr s2_0_c0_c15_6, xzr     /* DBGWVR15_EL1 */
40:
    isb
    b 99f
    /* A CPU without the Armv8 debug architecture, or one reporting fewer
     * than the architecture's two implemented breakpoint or watchpoint
     * slots, cannot be made neutral by this trampoline.  Entering anyway
     * would let invisible indexed execution-control residue cross the jump,
     * so the copied page stops rather than manufacturing a half-valid
     * handoff.  Interrupts are already masked; the loop is terminal. */
98: wfi
    b 98b
99:

    /* The architectural countdown timers are execution control of the same
     * class as the debug banks above: a timer the replaced kernel left armed
     * fires into the entered kernel's first unmasked interrupt window, before
     * its own timer composition has run.  All four control registers are
     * architectural on the admitted profile: the EL0 physical and virtual
     * timers exist on every Armv8-A processor, and the hypervisor banks exist
     * because the fixed EL2 host regime is itself the ARMv8.1 virtualized-
     * host feature.  Writing zero closes ENABLE and IMASK together; ISTATUS
     * is a read-only report of whether the condition is already met rather
     * than a control, so it is outside what this write chooses.  The compare
     * and value registers are inert while ENABLE is clear and need no write:
     * they cannot interrupt anything, and the entered kernel programs its own
     * deadline before arming a timer exactly as after a tarboot boot. */
    msr cntp_ctl_el0, xzr
    msr cntv_ctl_el0, xzr
    msr cnthp_ctl_el2, xzr
    msr cnthv_ctl_el2, xzr
    /* Counter access is inverted in meaning from the timer enables above but
     * is the same ownership boundary.  In the fixed EL2&0 host regime
     * CNTHCTL_EL2, not CNTKCTL_EL1, controls EL0 architectural timer state:
     * its counter and timer-frame grants, event-stream control and optional
     * hypervisor counter controls are live user-visible policy of the
     * replaced kernel.  The architectural non-host CNTKCTL_EL1 register is
     * the same policy for a lower-exception composition and must not survive
     * as dormant state either.  At EL2 it is addressed through its EL12
     * alias, encoded here because the assembler does not know that optional
     * VHE name.  Zero fails closed until the entered kernel publishes its
     * own time/counter grant. */
    msr cnthctl_el2, xzr
    msr s3_5_c14_c1_0, xzr     /* CNTKCTL_EL12: the dormant non-host register */
    isb

    /* Memory partitioning and monitoring is resource-assignment control,
     * not inert accounting state: a surviving partition or monitor-group
     * selection can decide cache and bandwidth allocation for the entered
     * kernel under ownership written by the machine being replaced.  MPAM
     * presence is the union of the legacy major/minor train in ID_AA64PFR0
     * and ID_AA64PFR1 with the MPAM 2 extension bit in ID_AA64PFR2.  Where
     * either train exists, erase MPAM2_EL2 (the live host selection in
     * Tarwin's VHE regime), MPAM1_EL12 (the dormant non-host half) and
     * MPAM0_EL1 (the stopped lower-exception thread's selection).  MPAMSM_EL1
     * is the streaming-SME half of the same selection.  MPAMEN is a
     * machine-wide enable rather than an independent kernel selection: on
     * MPAM 0/1 it lives in MPAM2 and MPAM1 and may be read-only MPAM3 state
     * where EL3 exists, while MPAM 2 moves the same control into the
     * MPAMCTL halves.  Writing zero is still correct in both cases; where
     * the bit is read-only the write is architecturally ignored.
     *
     * MPAM 2 separates control from identifier selection, so erase the live
     * MPAMCTL_EL2 and dormant MPAMCTL_EL12 control words as well.  HAS_HCR
     * gates hypervisor virtualization control in either train.  In the
     * legacy train that file includes MPAMVPMV_EL2 and the implementation-
     * sized MPAMVPMn_EL2 bank; VPMR_MAX is the highest implemented register
     * index, so its value plus one is the resource count.  In MPAM 2 the
     * mappings are memory structures named by MPAMVIDCR_EL2 and fault state
     * is MPAMVIDSR_EL2; zeroing the hypervisor enables, the structure
     * pointer and the status word removes the old machine's mapping
     * composition.  MPAMIDR_EL1.HAS_BW_CTRL independently gates the PE-side
     * maximum-bandwidth file: erase the live, dormant, stopped-thread and
     * streaming controls, and the EL2 cap where virtualization exists.
     * Zero is architectural partition zero, monitor group zero and disabled
     * bandwidth control, not a quota inherited from the replaced kernel. */
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #40, #4           /* legacy MPAM major */
    mrs x5, id_aa64pfr1_el1
    ubfx x6, x5, #16, #4           /* legacy MPAM minor */
    orr x4, x4, x6
    mrs x7, id_aa64pfr2_el1
    ubfx x7, x7, #28, #4           /* FEAT_MPAMv2 */
    orr x4, x4, x7
    cbz x4, .Ltarwin_mpam_done
    ubfx x8, x5, #24, #4           /* SME */
    msr s3_4_c10_c5_0, xzr         /* MPAM2_EL2: live host selection */
    msr s3_5_c10_c5_0, xzr         /* MPAM1_EL12: dormant non-host half */
    msr s3_0_c10_c5_1, xzr         /* MPAM0_EL1: stopped lower-exception half */
    cbz x8, .Ltarwin_mpam_sm_done
    msr s3_0_c10_c5_3, xzr         /* MPAMSM_EL1 */
.Ltarwin_mpam_sm_done:
    cbz x7, .Ltarwin_mpam_control_done
    msr s3_4_c10_c5_2, xzr         /* MPAMCTL_EL2: live MPAM 2 control */
    msr s3_5_c10_c5_2, xzr         /* MPAMCTL_EL12: dormant MPAM 2 control */
.Ltarwin_mpam_control_done:
    mrs x5, s3_0_c10_c4_4          /* MPAMIDR_EL1 */
    ubfx x6, x5, #17, #1           /* HAS_HCR */
    cbz x6, .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c4_0, xzr         /* MPAMHCR_EL2 */
    cbnz x7, .Ltarwin_mpam_vid
    msr s3_4_c10_c4_1, xzr         /* MPAMVPMV_EL2 */
    isb
    ubfx x6, x5, #18, #3           /* legacy VPMR_MAX */
    add x6, x6, #1                 /* implemented virtual-map registers */
    cmp x6, #1
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_0, xzr         /* MPAMVPM0_EL2 */
    cmp x6, #2
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_1, xzr         /* MPAMVPM1_EL2 */
    cmp x6, #3
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_2, xzr         /* MPAMVPM2_EL2 */
    cmp x6, #4
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_3, xzr         /* MPAMVPM3_EL2 */
    cmp x6, #5
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_4, xzr         /* MPAMVPM4_EL2 */
    cmp x6, #6
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_5, xzr         /* MPAMVPM5_EL2 */
    cmp x6, #7
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_6, xzr         /* MPAMVPM6_EL2 */
    cmp x6, #8
    b.lt .Ltarwin_mpam_hcr_done
    msr s3_4_c10_c6_7, xzr         /* MPAMVPM7_EL2 */
    b .Ltarwin_mpam_hcr_done
.Ltarwin_mpam_vid:
    msr s3_4_c10_c7_0, xzr         /* MPAMVIDCR_EL2 */
    msr s3_4_c10_c7_1, xzr         /* MPAMVIDSR_EL2 */
.Ltarwin_mpam_hcr_done:
    ubfx x6, x5, #56, #1           /* HAS_BW_CTRL */
    cbz x6, .Ltarwin_mpam_done
    msr s3_4_c10_c5_4, xzr         /* MPAMBW2_EL2: live host limit/control */
    msr s3_5_c10_c5_4, xzr         /* MPAMBW1_EL12: dormant non-host half */
    msr s3_0_c10_c5_5, xzr         /* MPAMBW0_EL1: stopped lower-exception half */
    cbz x8, .Ltarwin_mpam_bwsm_done
    msr s3_0_c10_c5_7, xzr         /* MPAMBWSM_EL1 */
.Ltarwin_mpam_bwsm_done:
    ubfx x6, x5, #17, #1           /* HAS_HCR */
    cbz x6, .Ltarwin_mpam_done
    msr s3_4_c10_c5_6, xzr         /* MPAMBWCAP_EL2 */
    isb
.Ltarwin_mpam_done:

    /* Control-flow state belongs to the kernel being replaced.  BTI and
     * pointer authentication are SCTLR_EL2 controls and are cleared with the
     * old translation/caching state; a kernel entered by tarboot starts with
     * them off and installs its own keys before any other kernel code.  GCS
     * is optional: where ID_AA64PFR1_EL1.GCS (bits [47:44]) exists, turn off
     * the live EL2, dormant non-host EL12 and EL0 controls before the first
     * call of the new entry shim, which must not push onto the old kernel's
     * guarded control stack.  The dormant control uses its EL12 alias because
     * VHE redirects the plain EL1 encoding to the live host bank.  The
     * pointer registers are then erased as well.  Closing the controls makes
     * them inert but does not erase the memory cursors: a later enable would
     * otherwise resume pushing, popping or comparing entries at addresses
     * chosen by the kernel being replaced.  GCSPR_EL1 is the dormant
     * non-host kernel half of the same machine composition, reached through
     * its EL12 alias because VHE redirects the plain EL1 encoding in the
     * host; GCSPR_EL0 is the stopped user thread's half rather than initial
     * state of the entered system, and EL3 is outside this handoff because
     * monitor state is not writable by the EL2 kernel being replaced.  Once
     * no new push or exception-entry effect can be created, the dedicated GCS
     * barrier completes the old mechanism's memory effects before any cursor
     * is overwritten.  Zero is the fail-closed handoff rather than a fabricated
     * valid stack; the entered kernel publishes its own kernel and exception
     * control-stack storage before enabling the mechanism. */
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #44, #4
    cbz x4, 3f
    msr s3_4_c2_c5_0, xzr         /* GCSCR_EL2 */
    msr s3_5_c2_c5_0, xzr         /* GCSCR_EL12: dormant non-host control */
    msr s3_0_c2_c5_2, xzr         /* GCSCRE0_EL1 */
    isb
    .inst 0xd503227f              /* gcsb dsync: complete old control-stack effects */
    msr s3_4_c2_c5_1, xzr         /* GCSPR_EL2 */
    msr s3_5_c2_c5_1, xzr         /* GCSPR_EL12: the dormant non-host register */
    msr s3_3_c2_c5_1, xzr         /* GCSPR_EL0 */
    isb
3:  /* Thread-identity registers are memory-naming residue of the same
     * ownership class as the FS/GS bases of the x64 boundary.  TPIDR_EL1 is
     * the host kernel's per-CPU base in Tarwin's fixed virtualized-host
     * regime: thread-identity registers are not part of VHE's EL1
     * redirection, so the plain encoding is the live host word rather than
     * an alias of TPIDR_EL2.  TPIDR_EL2 is the machine's separate
     * hypervisor-identity word, while TPIDR_EL0 and TPIDRRO_EL0 are the
     * stopped user thread's writable and read-only identity words.
     * TPIDR2_EL0 is the SME lazy-ZA identity word where the machine
     * implements SME, and architectural zero padding where it does not.
     * None is ordinary integer state cleared by the final register sweep,
     * and each can otherwise continue to name per-CPU, thread-local or
     * lazy-vector memory whose ownership ended with the machine being
     * replaced.  The first four registers are architectural on every admitted
     * aarch64 machine, so erase them unconditionally before the final
     * serialization edge.  Zero is inert
     * handoff state: the entered kernel publishes its own per-CPU base and
     * every new thread's identity. */
    msr tpidr_el2, xzr
    msr tpidr_el1, xzr
    msr tpidr_el0, xzr
    msr tpidrro_el0, xzr
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #24, #4          /* SME */
    cbz x4, 5f
    msr tpidr2_el0, xzr
5:  /* CONTEXTIDR_EL2 is the live host context identifier in Tarwin's VHE
     * regime; CONTEXTIDR_EL12 names the dormant non-host half.  Neither is
     * an ASID in the erased TTBR pair: the register independently names the
     * process/context composition visible to trace and debug
     * context matching.  The admitted VHE profile makes both encodings
     * architectural. */
    msr contextidr_el2, xzr
    msr s3_5_c13_c0_1, xzr          /* CONTEXTIDR_EL12 */
    /* SCXTNUM is explicit speculation-context identity rather than process
     * identity in CONTEXTIDR or an ASID in the erased TTBR pair.  Where
     * ID_AA64PFR0_EL1.CSV2 enumerates FEAT_CSV2_2 or later, erase the live
     * host word, the dormant non-host word through its EL12 alias and the
     * stopped user thread's word.  The plain EL1 encoding redirects to the
     * live host EL2 register in Tarwin's EL2&0 regime, so those three words
     * are the complete writable EL0-through-EL2 file.  Machines with only
     * FEAT_CSV2 leave architectural zero padding because the encodings do
     * not exist. */
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #56, #4            /* CSV2 */
    cmp x4, #2                      /* FEAT_CSV2_2 and later */
    b.lo .Ltarwin_scxtnum_absent
    msr s3_4_c13_c0_7, xzr          /* SCXTNUM_EL2 */
    msr s3_5_c13_c0_7, xzr          /* SCXTNUM_EL12 */
    msr s3_3_c13_c0_7, xzr          /* SCXTNUM_EL0 */
.Ltarwin_scxtnum_absent:
    isb
    /* PAN is the same class of inherited security control: section 6.7 has
     * the entered kernel enable it in its own order, before any other kernel
     * code, rather than execute its entry shim under the replaced kernel's
     * access policy.  UAO is the other half of that unprivileged-access
     * contract: with it set the LDTR/STTR forms the kernel's user-copy
     * composition relies on execute with privileged rather than unprivileged
     * permission, so PAN alone does not restore the architectural meaning
     * the entered kernel proves. UAO is independently optional: clear it
     * only where ID_AA64MMFR2_EL1.UAO enumerates FEAT_UAO, leaving exact
     * zero padding on machines where the encoding does not exist. Zero is
     * the exact boot boundary: the entered kernel publishes user access only
     * through the unprivileged forms and memory permissions its own
     * composition owns. */
    msr pan, #0
    mrs x4, id_aa64mmfr2_el1
    ubfx x4, x4, #4, #4             /* UAO */
    cbz x4, .Ltarwin_uao_absent
    msr uao, #0
.Ltarwin_uao_absent:
    /* DIT is likewise current execution policy, not harmless PSTATE
     * residue: the stopped thread may have chosen data-independent timing
     * for instructions the entered kernel has not yet classified.  Clear it
     * only where ID_AA64PFR0_EL1.DIT (bits [51:48]) makes the encoding
     * exist; otherwise the exact evidence is architectural zero padding. */
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #48, #4            /* DIT */
    cbz x4, .Ltarwin_dit_absent
    msr dit, #0
.Ltarwin_dit_absent:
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
    /* Speculative-store-bypass state is fail closed rather than merely absent:
     * kernel entry must not execute its first memory accesses under a user or
     * dormant kernel choice to bypass stores.  Set current PSTATE.SSBS and
     * make it the default of a later exception to EL2, while closing EL0's
     * prediction-restriction instruction grant.  FEAT_SSBS is mandatory for
     * Tarwin; EnRCTX is RES0 where FEAT_SPECRES is absent, so clearing it is
     * inert there. */
    msr ssbs, #1
    /* Branch records are explicit architectural execution history, separate
     * from predictor state overwritten below.  Where ID_AA64DFR0_EL1.BRBE
     * (bits [55:52]) enumerates FEAT_BRBE, pause the buffer before changing
     * either recording control so no branch executed while the boundary is
     * being rewritten can be attributed under mixed policy.  Clear the host
     * and dormant non-host BRBCR words: in the EL2&0 regime direct BRBCR_EL1
     * access is host-redirected, so the encodings are deliberately BRBCR_EL2
     * and BRBCR_EL12.  Erase timestamp composition, synchronize those
     * controls, execute the architectural BRB IALL invalidation and
     * synchronize again.  PAUSED remains set in BRBFCR as fail-closed state;
     * the entered kernel publishes its complete filter/bank composition
     * before unpausing any recording it owns. */
    mrs x4, id_aa64dfr0_el1
    ubfx x4, x4, #52, #4           /* BRBE */
    cbz x4, 87f
    mov x5, #(1 << 7)              /* PAUSED */
    msr s2_1_c9_c0_1, x5           /* BRBFCR_EL1 */
    msr s2_4_c9_c0_0, xzr          /* BRBCR_EL2 */
    msr s2_5_c9_c0_0, xzr          /* BRBCR_EL12 */
    msr s2_1_c9_c0_2, xzr          /* BRBTS_EL1 */
    isb
    .inst 0xd509729f               /* BRB IALL */
    isb
87: /* Trace filtering is execution-history control independent of the TRBE
     * memory sink: with nonzero residue the entered kernel's first host
     * instructions can be attributed or timestamped under the replaced
     * kernel's trace composition.  Where ID_AA64DFR0_EL1.TraceFilt enumerates
     * the architecture, TRFCR_EL2 is the live host control and TRFCR_EL12
     * the dormant non-host half.  Zero closes both host trace enables in the
     * live word and the lower trace enables in the dormant word. */
    mrs x4, id_aa64dfr0_el1
    ubfx x4, x4, #40, #4           /* TraceFilt */
    cbz x4, 86f
    msr s3_4_c1_c2_1, xzr          /* TRFCR_EL2 */
    msr s3_5_c1_c2_1, xzr          /* TRFCR_EL12 */
    isb
86: /* Trace-buffer ownership is the same memory-safety boundary as SPE but
     * stronger: TRBE is a hardware engine which writes execution trace into a
     * kernel memory ring.  Where ID_AA64DFR0_EL1.TraceBuffer (bits [47:44])
     * enumerates it, close the buffer while translation is still live,
     * synchronize the close, execute TSB CSYNC and DSB NSH so accepted trace
     * reaches the outgoing kernel's memory before that memory changes owner,
     * then erase pointer/base/status and dormant memory-attribute/trigger
     * composition.  TRBMPAM_EL1 exists only when TRBIDR_EL1.MPAM is nonzero.
     * With the buffer closed these are fail-closed dormant composition words,
     * not a live trace configuration. */
    mrs x4, id_aa64dfr0_el1
    ubfx x4, x4, #44, #4           /* TraceBuffer */
    cbz x4, 88f
    msr s3_0_c9_c11_0, xzr         /* TRBLIMITR_EL1 */
    isb
    .inst 0xd503225f               /* TSB CSYNC */
    dsb nsh
    msr s3_0_c9_c11_1, xzr         /* TRBPTR_EL1 */
    msr s3_0_c9_c11_2, xzr         /* TRBBASER_EL1 */
    msr s3_0_c9_c11_3, xzr         /* TRBSR_EL1 */
    msr s3_0_c9_c11_4, xzr         /* TRBMAR_EL1 */
    msr s3_0_c9_c11_6, xzr         /* TRBTRG_EL1 */
    mrs x5, s3_0_c9_c11_7          /* TRBIDR_EL1 */
    ubfx x5, x5, #12, #4           /* MPAM */
    cbz x5, 89f
    msr s3_0_c9_c11_5, xzr         /* TRBMPAM_EL1 */
89: isb
88: /* Statistical profiling is asynchronous memory-writing execution state,
     * not merely another performance monitor.  Where ID_AA64DFR0_EL1.PMSVer
     * (bits [35:32]) says FEAT_SPE exists, disable host EL2 and host-user
     * sample generation while stage-one translation is still live and erase
     * the dormant non-host control bank through its EL12 alias.  An ISB
     * keeps later trampoline instructions from being sampled, PSB/DSB drains
     * every accepted record into the old kernel's buffer, and a second ISB
     * after closing that buffer ends hardware ownership of its writes.  Only
     * after that drain may its pointer and limit be erased: doing so earlier
     * could turn records already in flight into faults or loss rather than
     * completing the ownership boundary.  PMBSR's architectural sticky
     * service state is write-zero-to-clear.  The count,
     * interval and filter words are then erased because they are the
     * replaced kernel's profiling composition, not tarboot handoff state.
     * Conditional access is essential: an SPE register encoding does not
     * exist at all when PMSVer is zero. */
    mrs x4, id_aa64dfr0_el1
    ubfx x4, x4, #32, #4           /* PMSVer */
    cbz x4, 84f
    msr s3_4_c9_c9_0, xzr          /* PMSCR_EL2: E2SPE/E0HSPE closed */
    msr s3_5_c9_c9_0, xzr          /* PMSCR_EL12: dormant non-host control */
    isb                            /* no later instruction is sampled */
    hint #17                       /* PSB CSYNC */
    dsb nsh
    msr s3_0_c9_c10_0, xzr         /* PMBLIMITR_EL1 */
    isb                            /* buffer hardware no longer owns writes */
    msr s3_0_c9_c10_1, xzr         /* PMBPTR_EL1 */
    msr s3_0_c9_c10_3, xzr         /* PMBSR_EL1: clear sticky service state */
    msr s3_0_c9_c9_2, xzr          /* PMSICR_EL1 */
    msr s3_0_c9_c9_3, xzr          /* PMSIRR_EL1 */
    msr s3_0_c9_c9_4, xzr          /* PMSFCR_EL1 */
    msr s3_0_c9_c9_5, xzr          /* PMSEVFR_EL1 */
    msr s3_0_c9_c9_6, xzr          /* PMSLATFR_EL1 */
    mrs x5, s3_0_c9_c9_7           /* PMSIDR_EL1 */
    tbz x5, #26, 85f               /* EFT: extended event filter absent */
    msr s3_0_c9_c9_1, xzr          /* PMSNEVFR_EL1 */
85: tbz x5, #7, 86f                /* FDS: data-source filter absent */
    msr s3_0_c9_c10_4, xzr         /* PMSDSFR_EL1 */
86: isb
84: mrs x4, sctlr_el2
    bic x4, x4, #1                /* M: stage-one translation off */
    bic x4, x4, #4                /* C: no data caching until the kernel says so */
    bic x4, x4, #(1 << 26)        /* EnDB */
    bic x4, x4, #(1 << 27)        /* EnDA */
    bic x4, x4, #(1 << 30)        /* EnIB */
    bic x4, x4, #(1 << 31)        /* EnIA */
    bic x4, x4, #(1 << 10)        /* EnRCTX: user prediction control closed */
    bic x4, x4, #(1 << 35)        /* BT0 */
    bic x4, x4, #(1 << 36)        /* BT */
    bic x4, x4, #(3 << 38)        /* TCF0: user tag checking off */
    bic x4, x4, #(3 << 40)        /* TCF: kernel tag checking off */
    bic x4, x4, #(1 << 42)        /* ATA0 */
    bic x4, x4, #(1 << 43)        /* ATA */
    orr x4, x4, #(1 << 44)        /* DSSBS: exceptions enter with SSBS closed */
    bic x4, x4, #(1 << 57)        /* EPAN */
    msr sctlr_el2, x4
    isb
    /* TFSR is sticky asynchronous tag-fault evidence, not a control whose
     * effect is erased by clearing TCF.  Now that the host checking modes are
     * closed, synchronize any indirect fault write in the replaced kernel's
     * machine before clearing the live host register, dormant non-host half
     * and stopped user thread's TFSRE0 file.  TFSRE0_EL1 has no EL2 or EL12
     * counterpart and is not a VHE-redirected encoding.  The encodings exist
     * only where ID_AA64PFR1_EL1.MTE enumerates the full memory-tagging
     * architecture (FEAT_MTE2 or later): the EL0-instructions-only value 1
     * leaves these registers architecturally undefined. */
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #8, #4           /* MTE */
    cmp x4, #2                    /* full MTE: FEAT_MTE2 and later */
    b.lo .Lmte_tfsr_done
    dsb ish
    msr s3_4_c5_c6_0, xzr         /* TFSR_EL2 */
    msr s3_5_c5_c6_0, xzr         /* TFSR_EL12 */
    msr s3_0_c5_c6_1, xzr         /* TFSRE0_EL1 */
    /* RGSR_EL1 and GCR_EL1 are the memory-tag generator's seed and policy.
     * They have no EL2 or EL12 counterparts: the architectural file is one
     * per-processor composition shared by the host and dormant non-host
     * regimes.  Zero is no published generation composition, not a useful generator
     * state, so the entered kernel programs its seed and exclusion/random
     * policy before the first allocation-tag generation it owns. */
    msr rgsr_el1, xzr
    msr gcr_el1, xzr
.Lmte_tfsr_done:
    /* Hypervisor and vector trap controls are likewise the replaced kernel's
     * composition state.  Tarwin's architectural mode is not neutral zero:
     * it is the fixed EL2&0 host regime, HCR_EL2.E2H/RW/TGE with every
     * optional trap, routing and guest control clear.  Once E2H is written,
     * CPTR_EL2 has its CPACR-form host layout.  Translation is already off,
     * so rewriting the regime cannot reinterpret live host mappings.
     *
     * The first vector-control write is deliberately permissive on this one
     * executing lane: an inherited ZEN or SMEN trap encoding must not make
     * the streaming-mode and vector-length controls impossible to neutralize.
     * No user or lower-exception execution remains, and the exact ordinary
     * floating-point baseline is written again immediately after the residue
     * is removed. */
    mov x4, #(1 << 27)            /* TGE */
    orr x4, x4, #(1 << 31)        /* RW */
    orr x4, x4, #(1 << 34)        /* E2H */
    msr hcr_el2, x4
    isb
    /* Host stage-one translation composition is dormant-machine residue of
     * the same kind as the stage-two composition below.  Translation is off
     * and the exact EL2&0 regime has just been re-established, so these five
     * writes are behind the architecture's break-before-make boundary and
     * both TTBR registers exist.  Zero is not a useful translation
     * configuration; it is the fail-closed absence of the replaced kernel's
     * roots, ASIDs, input geometry, walk cacheability and memory-attribute
     * meanings.  The entered kernel constructs its complete tuple from
     * machine-wide evidence before enabling translation again.  TTBR1_EL2 is
     * encoded numerically because the baseline assembler does not know that
     * VHE alias in every toolchain revision. */
    msr ttbr0_el2, xzr
    msr s3_4_c2_c0_1, xzr         /* TTBR1_EL2 */
    msr tcr_el2, xzr
    msr mair_el2, xzr
    /* AMAIR_EL2 is the mandatory auxiliary half of the same host memory-
     * attribute composition.  Its reset value is exactly zero; it is not an
     * optional extension register even though its attributes are
     * implementation-defined. */
    msr amair_el2, xzr
    /* The non-host stage-one tuple is the dormant half of the same replaced-
     * kernel composition.  It is not initial machine state merely because no
     * lower machine runs at this boundary: table roots, ASIDs, input geometry,
     * walk policy and memory-attribute meanings become live again with a
     * later lower-machine publication.  E2H is already set, so the plain EL1
     * encodings would redirect to the host registers just written; the EL12
     * aliases name the dormant architectural bank exactly.  Close dormant
     * translation and data caching in SCTLR before rewriting the tuple: even
     * though no lower machine executes here, M and C are the architectural
     * shutdown edge for that regime and read-modify-write preserves the
     * register's RES1 and unowned feature fields exactly.  Zero in the tuple
     * itself is fail closed here for the same reason as in the host tuple,
     * not a useful translation configuration. */
    mrs x4, s3_5_c1_c0_0          /* SCTLR_EL12 */
    bic x4, x4, #1                /* M: dormant stage-one translation off */
    bic x4, x4, #4                /* C: dormant data caching off */
    msr s3_5_c1_c0_0, x4          /* SCTLR_EL12 */
    isb
    msr s3_5_c2_c0_0, xzr         /* TTBR0_EL12 */
    msr s3_5_c2_c0_1, xzr         /* TTBR1_EL12 */
    msr s3_5_c2_c0_2, xzr         /* TCR_EL12 */
    msr s3_5_c10_c2_0, xzr        /* MAIR_EL12 */
    msr s3_5_c10_c3_0, xzr        /* AMAIR_EL12 */
    /* Optional translation extensions are residue for the same reason.  The
     * fields are ID_AA64MMFR3_EL1.TCR2, S1PIE, S2PIE and S1POE, each with
     * encoding one for implementation.  Access only the register whose own
     * feature is enumerated: an unconditional write to a nonexistent optional register
     * would turn the trampoline itself into the exception it is trying to
     * make fail closed.  Zero TCR2 closes every extension control in both the
     * live host and dormant non-host banks.  Zero PIR/PIRE0, S2PIR and POR
     * policy is deliberately fail closed rather than the unrestricted
     * index-zero value: the entered kernel publishes its own complete
     * permission composition before enabling either mechanism.  The EL12
     * aliases are mandatory for the dormant stage-one bank while E2H is set.
     * POR_EL0 is included because the thread whose user-writable overlay it
     * carried did not survive the kernel replacement. */
    mrs x4, id_aa64mmfr3_el1
    and x5, x4, #0xf              /* TCR2 */
    cmp x5, #1
    b.ne 81f
    msr s3_4_c2_c0_3, xzr         /* TCR2_EL2 */
    msr s3_5_c2_c0_3, xzr         /* TCR2_EL12: dormant non-host extension control */
81: ubfx x5, x4, #8, #4           /* S1PIE */
    cmp x5, #1
    b.ne 82f
    msr s3_4_c10_c2_3, xzr        /* PIR_EL2 */
    msr s3_4_c10_c2_2, xzr        /* PIRE0_EL2 */
    msr s3_5_c10_c2_3, xzr        /* PIR_EL12 */
    msr s3_5_c10_c2_2, xzr        /* PIRE0_EL12 */
82: ubfx x5, x4, #12, #4          /* S2PIE */
    cmp x5, #1
    b.ne .Ls2pir_done
    msr s3_4_c10_c2_5, xzr        /* S2PIR_EL2 */
.Ls2pir_done:
    /* S2POR_EL1 is the stage-two permission-overlay half of the stopped
     * non-host machine where ID_AA64MMFR3_EL1.S2POE (bits [23:20], encoding
     * one) enumerates FEAT_S2POE.  It has no EL2 counterpart, so VHE does
     * not redirect the plain encoding: the host regime never consults it
     * because EL2&0 translation has no stage two, while every later virtual
     * machine's stage-two walks would inherit whatever overlay indices the
     * replaced kernel left behind.  Zero is the same fail-closed policy as
     * the stage-one overlay registers rather than a useful composition. */
    ubfx x5, x4, #20, #4          /* S2POE */
    cmp x5, #1
    b.ne .Ls2por_done
    msr s3_0_c10_c2_5, xzr        /* S2POR_EL1 */
.Ls2por_done:
    ubfx x5, x4, #16, #4          /* S1POE */
    cmp x5, #1
    b.ne 83f
    msr s3_4_c10_c2_4, xzr        /* POR_EL2 */
    msr s3_3_c10_c2_4, xzr        /* POR_EL0 */
    msr s3_5_c10_c2_4, xzr        /* POR_EL12: dormant non-host kernel overlay */
83: /* SCTLR2 is the extended execution-control file where
     * ID_AA64MMFR3_EL1.SCTLRX (bits [7:4], encoding one) enumerates
     * FEAT_SCTLR2.  Every defined field is an enable or trap-policy control:
     * the error-exception enables and their masking control decide how error
     * evidence is raised and delivered, the pointer-authentication mask
     * enables decide whether authored state can be masked at comparison, and
     * the remaining extension enables decide whether later architectural
     * mechanisms are live for the executing machine at all.  None of that is
     * initial machine state merely because no lower machine is running: a
     * surviving nonzero word is the replaced kernel's execution policy, and
     * the dormant half becomes live again with a later lower-machine
     * publication.  Zero closes every control in both the live host and
     * dormant non-host banks; the entered kernel publishes its own
     * execution-control composition before any of these mechanisms can
     * deliver, compare or trap on its behalf.  As with the neighboring
     * optional registers, access only the register whose own feature is
     * enumerated: the encodings do not exist without FEAT_SCTLR2.  The EL12
     * alias is mandatory for the dormant bank while E2H is set because the
     * plain EL1 encoding redirects to the live host bank. */
    ubfx x5, x4, #4, #4           /* SCTLRX */
    cmp x5, #1
    b.ne .Lsctlr2_done
    msr s3_4_c1_c0_3, xzr         /* SCTLR2_EL2 */
    msr s3_5_c1_c0_3, xzr         /* SCTLR2_EL12: dormant non-host extended control */
.Lsctlr2_done:
    /* MAIR2/AMAIR2 extend the memory-attribute composition where
     * ID_AA64MMFR3_EL1.AIE (bits [27:24], encoding one) enumerates FEAT_AIE.
     * Their meanings only become live through the TCR2 extension controls
     * already erased above, but the words themselves are the replaced
     * kernel's attribute policy rather than initial machine state: zero is
     * the fail-closed all-device composition, not an unrestricted handoff.
     * MAIR2_EL2's encoding uses CRm=1 where its EL1/EL12 halves use CRm=2;
     * the asymmetry is architectural and verified against the implemented
     * decoder rather than assumed from the primary MAIR pair.  AMAIR2 is
     * implementation-writeable in the same way as AMAIR while remaining
     * mandatory exactly-zero handoff state. */
    ubfx x5, x4, #24, #4          /* AIE */
    cmp x5, #1
    b.ne 84f
    msr s3_4_c10_c1_1, xzr        /* MAIR2_EL2 */
    msr s3_4_c10_c3_1, xzr        /* AMAIR2_EL2 */
    msr s3_5_c10_c2_1, xzr        /* MAIR2_EL12: dormant non-host extension attributes */
    msr s3_5_c10_c3_1, xzr        /* AMAIR2_EL12 */
84: isb
    /* The exact HCR value closes stage-two translation but does not erase
     * the dormant machine that would become live when the entered kernel
     * first publishes a virtual machine.  Invalidate the outgoing VM
     * context's guest translations before replacing its root/VMID, and
     * invalidate the zero VMID now installed.  Then write VTCR_EL2's architectural RES1
     * baseline and clear the root, system-register and auxiliary trap controls.  HSTR_EL2 and HACR_EL2
     * are architectural in the admitted EL2/VHE profile.  These EL2 writes own
     * hypervisor-machine control rather than restoring any lower machine. */
    tlbi vmalls12e1is              /* outgoing VM context */
    msr vttbr_el2, xzr
    tlbi vmalls12e1is              /* the zero VMID now installed */
    mov x4, #(1 << 31)            /* VTCR_EL2's architectural RES1 baseline */
    msr vtcr_el2, x4
    msr hstr_el2, xzr
    msr hacr_el2, xzr
    msr cntvoff_el2, xzr
    /* HPFAR_EL2 is machine-level exception evidence: when valid it names the
     * intermediate physical address of a stage-two fault in the stopped
     * virtual machine.  It is not per-guest state because the guest machine
     * never observes or owns it; a nonzero residue can only disclose the old
     * machine's memory layout to whoever first enables virtualization. */
    msr hpfar_el2, xzr
    /* VPIDR_EL2 and VMPIDR_EL2 are the virtual processor-identity half of
     * the dormant machine.  Their architectural reset values are the host's
     * physical MIDR_EL1 and MPIDR_EL1, not zero; restoring that pair erases
     * whichever identity the replaced hypervisor last presented while keeping
     * the handoff tarboot-equivalent. */
    mrs x4, midr_el1
    msr vpidr_el2, x4
    mrs x4, mpidr_el1
    msr vmpidr_el2, x4
    /* RAS virtual error state is the same dormant-machine ownership class.
     * A surviving VDISR/VSESR pair is exception evidence the last virtual
     * machine consumed, not state of the entered kernel.  The encodings
     * exist only when ID_AA64PFR0_EL1.RAS enumerates an architectural RAS
     * train; zero is the exact no-pending/virtual-error boundary. */
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #28, #4          /* RAS */
    cbz x4, 94f
    msr s3_4_c12_c1_1, xzr        /* VDISR_EL2 */
    msr s3_4_c5_c2_3, xzr         /* VSESR_EL2 */
    /* DISR_EL1 is the physical deferred-error syndrome file, not the
     * virtual error-injection pair above: a nonzero residue is an error
     * consumed or recorded by the replaced machine rather than initial
     * state of the entered kernel.  It shares this RAS feature gate because
     * the encoding does not exist without the architectural RAS train. */
    msr disr_el1, xzr
94: /* VNCR_EL2 is a memory cursor even while HCR_EL2.NV2 is closed: a later
     * nested-virtualization publication would translate redirected register
     * accesses through whatever base survived.  FEAT_NV2 is exactly the
     * presence evidence of the register; zero is the no-redirection-window
     * boundary. */
    mrs x4, id_aa64mmfr2_el1
    ubfx x4, x4, #24, #4          /* NV */
    cmp x4, #2                    /* FEAT_NV2 */
    b.lo 95f
    msr s3_4_c2_c2_0, xzr         /* VNCR_EL2 */
95: /* HCRX_EL2 is the extended half of the same hypervisor-control file:
     * translation-extension, nested-virtualization, cache-operation,
     * interrupt, memory-system and optional instruction enables survive the
     * master HCR write unless they are erased explicitly.  Its encodings
     * exist only when ID_AA64MMFR1_EL1.HCX enumerates FEAT_HCX.  Zero is the
     * fail-closed boundary; the entered kernel enables exactly the machine
     * surfaces its own composition admits. */
    mrs x4, id_aa64mmfr1_el1
    ubfx x4, x4, #40, #4          /* HCX */
    cbz x4, 93f
    msr s3_4_c1_c2_2, xzr         /* HCRX_EL2 */
93: isb
    /* Fine-grained hypervisor traps are dormant machine policy of the same
     * class as HSTR/HACR.  They decide whether the entered kernel's first
     * user or virtual-machine composition can execute or access architected
     * instructions and system registers, so the replaced kernel must not
     * leave a permissive or idiosyncratic trap file behind.  Zero is the
     * fail-closed boundary of the file: positive-polarity trap enables are
     * inactive, negative-polarity permissions are not granted and no
     * replaced-kernel selection survives.  ID_AA64MMFR0_EL1.FGT enumerates
     * the first fine-grained-trap
     * architecture and value two the second-generation register file.  The
     * activity-monitor trap register exists only when FEAT_AMUv1 also
     * exists; every encoding is numeric here because the assembler's base
     * profile predates the feature spellings. */
    mrs x4, id_aa64mmfr0_el1
    ubfx x4, x4, #56, #4          /* FGT */
    cbz x4, 92f
    msr s3_4_c1_c1_4, xzr         /* HFGRTR_EL2 */
    msr s3_4_c1_c1_5, xzr         /* HFGWTR_EL2 */
    msr s3_4_c1_c1_6, xzr         /* HFGITR_EL2 */
    msr s3_4_c3_c1_4, xzr         /* HDFGRTR_EL2 */
    msr s3_4_c3_c1_5, xzr         /* HDFGWTR_EL2 */
    mrs x5, id_aa64pfr0_el1
    ubfx x5, x5, #44, #4          /* AMU */
    cbz x5, 90f
    msr s3_4_c3_c1_6, xzr         /* HAFGRTR_EL2 */
90: cmp x4, #2                    /* FEAT_FGT2 */
    b.lo 92f
    msr s3_4_c3_c1_0, xzr         /* HDFGRTR2_EL2 */
    msr s3_4_c3_c1_1, xzr         /* HDFGWTR2_EL2 */
    msr s3_4_c3_c1_2, xzr         /* HFGRTR2_EL2 */
    msr s3_4_c3_c1_3, xzr         /* HFGWTR2_EL2 */
    msr s3_4_c3_c1_7, xzr         /* HFGITR2_EL2 */
92: isb
    /* The GIC's virtual CPU-interface file is hypervisor machine state of
     * the same ownership class as the stage-two tuple above: ICH_HCR_EL2's
     * maintenance/trap controls can interrupt this physical CPU, VMCR is the
     * stopped virtual machine's group, priority and acknowledgement policy,
     * list registers are unclaimed virtual interrupt messages and active-
     * priority words are preemption state.  Those registers live in the
     * physical interface rather than in per-guest EL1 memory, so hypervisor
     * quiesce cannot make them cease to exist by ending the vCPU.  Restore
     * the EL2 system-register interface enable first: it is access machinery
     * Tarwin's admitted GIC composition requires, not interrupt policy, and
     * without it the residue itself cannot be erased.  Close HCR and VMCR
     * before touching entries so no maintenance or virtual-interrupt
     * composition can accept new state while the banks are dismantled.
     * EOIcount is machine-maintained completion state and is deliberately
     * not evidence of the writeable control file.  ICH_VTR_EL2 then supplies
     * the exact implemented list width and preemption width.  A count outside
     * the architectural Tarwin interface cannot be sampled completely, so the
     * copied page uses the same terminal fail-closed loop as impossible debug
     * resource evidence rather than entering with invisible residue. */
    mrs x4, icc_sre_el2
    orr x4, x4, #1
    msr icc_sre_el2, x4
    isb
    msr ich_hcr_el2, xzr
    msr ich_vmcr_el2, xzr
    isb
    mrs x4, ich_vtr_el2
    lsr x8, x4, #32                /* architectural 32-bit register lane */
    cbnz x8, 98b
    tst x4, #0x7ffe0               /* bits 18...5 are RES0 */
    b.ne 98b
    and x5, x4, #0x1f              /* list-register count minus one */
    cmp x5, #15
    b.hi 98b
    add x5, x5, #1                 /* implemented list registers, 1...16 */
    ubfx x6, x4, #26, #3
    add x6, x6, #1                 /* implemented preemption bits */
    cmp x6, #5
    b.lo 98b
    cmp x6, #7
    b.hi 98b
    ubfx x8, x4, #29, #3
    add x8, x8, #1                 /* implemented priority bits */
    cmp x8, #5
    b.lo 98b
    cmp x6, x8
    b.hi 98b                       /* preemption cannot exceed priority */
    ubfx x8, x4, #23, #3
    cmp x8, #2                     /* virtual INTID width encoding 0...2 */
    b.hi 98b
    mov x7, #1                     /* five bits: one active-priority word */
    cmp x6, #6
    b.ne .Linterrupt_virtual_width_done
    mov x7, #2
.Linterrupt_virtual_width_done:
    cmp x6, #7
    b.ne .Linterrupt_virtual_active_start
    mov x7, #4                     /* seven bits: four words */
.Linterrupt_virtual_active_start:
    msr ich_lr0_el2, xzr
    cmp x5, #2
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr1_el2, xzr
    cmp x5, #3
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr2_el2, xzr
    cmp x5, #4
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr3_el2, xzr
    cmp x5, #5
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr4_el2, xzr
    cmp x5, #6
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr5_el2, xzr
    cmp x5, #7
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr6_el2, xzr
    cmp x5, #8
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr7_el2, xzr
    cmp x5, #9
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr8_el2, xzr
    cmp x5, #10
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr9_el2, xzr
    cmp x5, #11
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr10_el2, xzr
    cmp x5, #12
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr11_el2, xzr
    cmp x5, #13
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr12_el2, xzr
    cmp x5, #14
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr13_el2, xzr
    cmp x5, #15
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr14_el2, xzr
    cmp x5, #16
    b.lt .Linterrupt_virtual_lists_done
    msr ich_lr15_el2, xzr
.Linterrupt_virtual_lists_done:
    msr ich_ap0r0_el2, xzr
    msr ich_ap1r0_el2, xzr
    cmp x7, #2
    b.lt .Linterrupt_virtual_active_done
    msr ich_ap0r1_el2, xzr
    msr ich_ap1r1_el2, xzr
    cmp x7, #4
    b.lt .Linterrupt_virtual_active_done
    msr ich_ap0r2_el2, xzr
    msr ich_ap1r2_el2, xzr
    msr ich_ap0r3_el2, xzr
    msr ich_ap1r3_el2, xzr
.Linterrupt_virtual_active_done:
    dsb sy
    isb
    /* The GIC's physical CPU-interface control file is interrupt execution
     * and policy state of the same ownership class as the virtual file
     * above.  A group enable or priority mask of the replaced kernel decides
     * which pending interrupt becomes deliverable when the entered kernel
     * first unmasks, the binary points and the control register's writeable
     * composition are the old kernel's preemption and end-of-interrupt
     * policy, and an inherited active-priority word suppresses preemption in
     * a machine the handoff has already released.  These are per-CPU system
     * registers rather than the memory-mapped distributor/redistributor
     * device state of the step-3 quiesce, so they cannot cease to exist by
     * ending a device session.  Close both group enables first so no new
     * physical interrupt can be signalled while the file is erased; the
     * mask, binary points and writeable control composition follow, with
     * zero fail closed because no delivery, no passed priority and no group
     * split is the state the entered kernel replaces with its own proven
     * composition.  ICC_CTLR_EL1.PRIbits then supplies the implemented
     * priority width for the exact implemented active-priority banks of both
     * groups: four or five bits implement only bank zero, six adds bank one
     * and seven or eight implement all four.  A width outside the
     * architectural four-to-eight-bit lane cannot be erased completely, so
     * the copied page fails closed rather than entering with invisible
     * residue.  In-service running-priority state is machine-maintained
     * completion evidence of interrupts that already fired, exactly like
     * ICH_HCR_EL2's EOIcount, and is deliberately outside the writeable
     * file. */
    msr icc_igrpen0_el1, xzr
    msr icc_igrpen1_el1, xzr
    msr icc_pmr_el1, xzr
    msr icc_bpr0_el1, xzr
    msr icc_bpr1_el1, xzr
    msr icc_ctlr_el1, xzr
    isb
    mrs x4, icc_ctlr_el1
    ubfx x5, x4, #8, #3
    add x5, x5, #1                 /* implemented priority bits, 4...8 */
    cmp x5, #4
    b.lo 98b
    cmp x5, #8
    b.hi 98b
    msr icc_ap0r0_el1, xzr
    msr icc_ap1r0_el1, xzr
    cmp x5, #6
    b.lt .Linterrupt_physical_active_done
    msr icc_ap0r1_el1, xzr
    msr icc_ap1r1_el1, xzr
    cmp x5, #7
    b.lt .Linterrupt_physical_active_done
    msr icc_ap0r2_el1, xzr
    msr icc_ap1r2_el1, xzr
    msr icc_ap0r3_el1, xzr
    msr icc_ap1r3_el1, xzr
.Linterrupt_physical_active_done:
    dsb sy
    isb
    /* Active performance-monitor state is execution-control residue of the
     * same kind as the countdown timers: an enabled counter whose overflow
     * interrupt remains armed, or a sticky overflow left pending, can fire
     * into the entered kernel before its watchdog composition exists.  Only
     * architected PMUv3 evidence enters this contract; a machine without the
     * PMU contributes zero padding and an implementation-defined PMU is not
     * an admitted Tarwin machine.  The writes use the clear registers because
     * PMCNTENSET/PMINTENSET ignore zero bits.  PMCR zero closes the master
     * enable and baseline control policy together; counter values and event
     * filters are inert once every enable is closed. */
    mrs x4, id_aa64dfr0_el1
    ubfx x4, x4, #8, #4             /* PMUVer */
    mov x5, #0x3f2                  /* versions 1 and 4 through 9 */
    lsr x5, x5, x4
    tbz x5, #0, 80f
    msr pmcr_el0, xzr
    msr pmuserenr_el0, xzr
    mov x5, #-1
    msr pmcntenclr_el0, x5
    msr pmintenclr_el1, x5
    msr pmovsclr_el0, x5
    isb
80: /* FEAT_AMUv1/v1p1's user-access control is the activity-monitor half of
     * the same user performance-evidence boundary as PMUSERENR_EL0.  Counter
     * operation itself is platform-owned frequency evidence: the trampoline
     * must not stop or reprogram it, but the stopped user thread's grant to
     * read that evidence is replaced-kernel policy.  Zero closes every group
     * grant until the entered kernel deliberately publishes one.  Only the
     * two architectural AMU encodings admit the register; reserved values
     * are not evidence the encoding exists. */
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #44, #4          /* AMU */
    cmp x4, #1
    b.lo .Lamu_user_access_done
    cmp x4, #2
    b.hi .Lamu_user_access_done
    msr amuserenr_el0, xzr
    isb
.Lamu_user_access_done:
    mov x4, #(3 << 20)            /* FPEN */
    orr x4, x4, #(3 << 16)        /* ZEN */
    orr x4, x4, #(3 << 24)        /* SMEN */
    msr cptr_el2, x4
    msr cpacr_el1, x4
    isb
    /* Scalable-vector state is execution-control residue even though the
     * traps are about to be closed.  Streaming mode changes the semantics of
     * the vector lane itself, active ZA storage is the replaced kernel's
     * matrix composition, and the length fields decide what a later first
     * use means before the entered kernel has republished vector ownership.
     * The lane bytes are live thread residue of the same class as q0...q31:
     * shortening LEN only makes upper implemented bytes unreachable until a
     * later composition widens the length again.  Erase every implemented
     * z/p/FFR byte at the implementation's effective maximum length before
     * restoring the 128-bit minimum, erase ZA and SME2's fixed ZT0 lookup
     * table, and erase the streaming-mode z/p lane at its own effective
     * maximum.  The dormant non-host length and streaming-control banks are
     * restored through their EL12 aliases as well: no lower machine survives
     * the handoff, but that composition becomes live again with a later
     * lower-machine publication.  ZCR_EL2 and SMCR_EL2 are encoded
     * numerically: the optional instruction namespaces are enabled only so
     * conditional SVE/SME data instructions assemble, while these
     * system-register spellings stay on the baseline target's explicit
     * encoding path. */
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #24, #4          /* SME */
    cbz x4, .Ltarwin_sme_matrix_erased
    smstart za                    /* make dormant matrix storage reachable */
    zero {za}
    cmp x4, #2                    /* FEAT_SME2 and later */
    b.lo .Ltarwin_zt0_erased
    mrs x5, s3_4_c1_c2_6          /* SMCR_EL2 */
    orr x5, x5, #(1 << 30)        /* expose ZT0 before erasing it */
    msr s3_4_c1_c2_6, x5          /* SMCR_EL2 */
    isb
    zero {zt0}
.Ltarwin_zt0_erased:
    smstop za
.Ltarwin_sme_matrix_erased:
    mrs x4, id_aa64pfr0_el1
    ubfx x4, x4, #32, #4          /* SVE */
    cbz x4, .Ltarwin_sve_lane_erased
    mrs x5, id_aa64pfr1_el1
    ubfx x5, x5, #24, #4          /* SME */
    cbz x5, .Ltarwin_nonstreaming_mode
    smstop sm                     /* expose the non-streaming lane */
.Ltarwin_nonstreaming_mode:
    mrs x5, s3_4_c1_c2_0          /* ZCR_EL2 */
    orr x5, x5, #0xf              /* effective implemented maximum length */
    msr s3_4_c1_c2_0, x5          /* ZCR_EL2 */
    isb
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #0
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    pfalse p\n\().b
.endr
    wrffr p0.b                    /* p0 is false: erase FFR exactly */
    mrs x5, s3_4_c1_c2_0          /* ZCR_EL2 */
    bic x5, x5, #0xf              /* LEN: 128 bits */
    msr s3_4_c1_c2_0, x5          /* ZCR_EL2 */
    mrs x6, s3_5_c1_c2_0          /* ZCR_EL12: dormant non-host length */
    bic x6, x6, #0xf              /* LEN: the same 128-bit minimum */
    msr s3_5_c1_c2_0, x6          /* ZCR_EL12 */
.Ltarwin_sve_lane_erased:
    mrs x4, id_aa64pfr1_el1
    ubfx x4, x4, #24, #4          /* SME */
    cbz x4, .Ltarwin_scalable_lane_done
    smstart sm                    /* expose the streaming lane */
    mrs x5, s3_4_c1_c2_6          /* SMCR_EL2 */
    orr x5, x5, #0xf              /* effective implemented maximum streaming length */
    msr s3_4_c1_c2_6, x5          /* SMCR_EL2 */
    isb
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #0
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    pfalse p\n\().b
.endr
    mrs x5, s3_4_c1_c2_6          /* SMCR_EL2 */
    bic x5, x5, #0xf              /* LEN: 128 bits */
    bic x5, x5, #(1 << 31)        /* FA64 closed */
    bic x5, x5, #(1 << 30)        /* EZT0 only for the admitted SME2 profile */
    cmp x4, #2                    /* FEAT_SME2 and later */
    b.lo .Ltarwin_smcr_ready
    orr x5, x5, #(1 << 30)        /* ZT0 is part of Tarwin's SME2 state */
.Ltarwin_smcr_ready:
    msr s3_4_c1_c2_6, x5          /* SMCR_EL2 */
    mrs x6, s3_5_c1_c2_6          /* SMCR_EL12: dormant non-host streaming control */
    bic x6, x6, #0xf              /* LEN: 128 bits */
    bic x6, x6, #(1 << 31)        /* FA64 closed */
    bic x6, x6, #(1 << 30)        /* EZT0 only for the admitted SME2 profile */
    cmp x4, #2                    /* FEAT_SME2 and later */
    b.lo .Ltarwin_smcr_el12_ready
    orr x6, x6, #(1 << 30)        /* ZT0 remains part of Tarwin's SME2 state */
.Ltarwin_smcr_el12_ready:
    msr s3_5_c1_c2_6, x6          /* SMCR_EL12 */
    mov x5, xzr
    msr svcr, x5                  /* streaming mode and ZA both inactive */
.Ltarwin_scalable_lane_done:
    isb
    /* The ordinary floating-point/vector lane is live thread-state residue
     * of the same ownership class as the integer registers erased below.
     * q0...q31 can still carry the stopped user thread's data across the
     * jump even though vector access control itself is restored exactly;
     * FPCR is its rounding/exception policy and FPSR its sticky exception
     * evidence.  Access is open on this quiesced lane for the scalable-vector
     * control writes above.  Zero both control words and all thirty-two
     * architectural 128-bit registers before republishing the ordinary
     * baseline; zero is the reset meaning of the controls and no thread of
     * the replaced machine survives to own the lane. */
    msr fpcr, xzr
    msr fpsr, xzr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    movi v\n\().16b, #0
.endr
    mov x4, #(3 << 20)            /* FPEN: ordinary FP/vector only */
    msr cptr_el2, x4
    msr cpacr_el1, x4
    isb
    /* The banked exception words are evidence residue of the machine being
     * replaced even though the replacement kernel is entered by a branch:
     * no exception is live across this boundary, so a surviving saved status,
     * link, syndrome or fault address can only disclose where the old machine
     * stopped or faulted and be consumed again by the first exception
     * composition that uses the bank.  The EL12 aliases are mandatory for the
     * dormant non-host half while E2H is set because the plain EL1 encodings
     * redirect to host state.  Zero is not a fabricated meaningful frame; it
     * is the exact no-inherited-exception boundary. */
    msr spsr_el2, xzr
    msr elr_el2, xzr
    msr esr_el2, xzr
    msr far_el2, xzr
    msr s3_5_c4_c0_0, xzr         /* SPSR_EL12 */
    msr s3_5_c4_c0_1, xzr         /* ELR_EL12 */
    msr s3_5_c5_c2_0, xzr         /* ESR_EL12 */
    msr s3_5_c6_c0_0, xzr         /* FAR_EL12 */
    /* AFSR0/AFSR1 are implementation-defined auxiliary syndrome rather
     * than control, but they are evidence associated with the same exception
     * bank: implementations can record additional fault meaning there and a
     * surviving word can be misattributed to the entered kernel.  As with
     * the banked frame words, the EL12 aliases name the dormant non-host
     * half exactly while VHE redirects plain EL1 access. */
    msr afsr0_el2, xzr
    msr afsr1_el2, xzr
    msr s3_5_c5_c1_0, xzr         /* AFSR0_EL12 */
    msr s3_5_c5_c1_1, xzr         /* AFSR1_EL12 */
    isb
    /* The exception vectors are execution-control ownership of the same
     * kind as the debug and timer state above.  Interrupts are masked, but
     * a synchronous exception still transfers control through VBAR_EL2; a
     * vector of the kernel being replaced would enter memory this handoff
     * has already made reusable.  VBAR_EL12 is the dormant non-host half of
     * the same control composition in Tarwin's VHE regime: it is not made
     * initial state merely because no lower machine currently runs, and the
     * plain EL1 encoding redirects to live host state while E2H is set.
     * Zero is not a serviceable vector for the entered kernel.  It is the
     * fail-closed boundary until that kernel publishes its own exception
     * composition: an unexpected exception in the interval cannot
     * meaningfully resume and must never enter the old kernel's handler. */
    msr vbar_el2, xzr
    msr s3_5_c12_c0_0, xzr        /* VBAR_EL12: dormant non-host vector */
    isb
    /* Predictions trained by the replaced system's user and kernel execution
     * are execution-control residue even though they are not architectural
     * registers.  Where FEAT_SPECRES exists, restrict control-flow, data-value
     * and cache-prefetch prediction for every ASID and VMID of the lower
     * execution contexts and for this EL2 context.  The security-state field
     * is zero in these words; in non-secure state the architecture supplies
     * NS itself.  FEAT_SPECRES2 adds the other-prediction restriction.  The
     * speculation barrier and branch-history clear are independent optional
     * architectural mechanisms and are used only when their feature fields
     * enumerate them.  One system synchronization plus context
     * synchronization after the last restriction is the completion sequence
     * the architecture requires before the entered kernel can speculate. */
    mrs x4, id_aa64isar1_el1
    ubfx x5, x4, #40, #4          /* SPECRES */
    cbz x5, 60f
    mov x6, #(1 << 16)            /* GASID: every ASID, EL0 */
    orr x6, x6, #(1 << 48)        /* GVMID: every VMID */
    cfp rctx, x6
    dvp rctx, x6
    cpp rctx, x6
    mov x6, #(1 << 24)            /* EL1 */
    orr x6, x6, #(1 << 48)        /* GVMID: every VMID */
    cfp rctx, x6
    dvp rctx, x6
    cpp rctx, x6
    mov x6, #(2 << 24)            /* EL2 */
    cfp rctx, x6
    dvp rctx, x6
    cpp rctx, x6
    cmp x5, #2                    /* FEAT_SPECRES2: COSP_RCTX */
    b.lo 60f
    mov x6, #(1 << 16)
    orr x6, x6, #(1 << 48)
    cosp rctx, x6
    mov x6, #(1 << 24)
    orr x6, x6, #(1 << 48)
    cosp rctx, x6
    mov x6, #(2 << 24)
    cosp rctx, x6
60: ubfx x5, x4, #36, #4          /* SB */
    cbz x5, 61f
    sb
61: mrs x4, id_aa64isar2_el1
    ubfx x5, x4, #28, #4          /* CLRBHB */
    cbz x5, 62f
    clrbhb
62: dsb sy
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
    /* The stack pointer is banked by PSTATE.SPSel rather than covered as one
     * integer register.  With selection one the final `sp` write reaches only
     * the live host SP_EL2 cursor; the dormant non-host kernel SP_EL1 and
     * stopped user thread's SP_EL0 remain untouched and can continue to name
     * memory whose ownership ended with the machine being replaced.  With
     * selection zero even the meaning of the entered kernel's first stack
     * access is inherited.  Erase the directly addressable dormant non-host
     * bank, restore the exact host bank, erase it, select the lower bank
     * only long enough to erase that stopped-thread cursor, then restore
     * and erase the host bank again so the branch handoff has SPSel = 1 and
     * every architectural cursor empty.  The copied trampoline never uses a
     * stack, so neither transient selection nor an empty cursor can affect
     * its own execution. */
    msr sp_el1, x4
    msr spsel, #1
    mov sp, x4
    msr spsel, #0
    mov sp, x4
    msr spsel, #1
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
