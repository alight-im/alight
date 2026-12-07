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
    /* x16 is the trampoline's one permitted branch-register residue, so use
     * it as the evidence base and record every non-argument register before
     * any is otherwise disturbed. */
    adr x16, probe_evidence_words
    str x1, [x16, #168]
    str x2, [x16, #176]
    str x3, [x16, #184]
    str x4, [x16, #192]
    str x5, [x16, #200]
    str x6, [x16, #208]
    str x7, [x16, #216]
    str x8, [x16, #224]
    str x9, [x16, #232]
    str x10, [x16, #240]
    str x11, [x16, #248]
    str x12, [x16, #256]
    str x13, [x16, #264]
    str x14, [x16, #272]
    str x15, [x16, #280]
    str x17, [x16, #288]
    str x18, [x16, #296]
    str x19, [x16, #304]
    str x20, [x16, #312]
    str x21, [x16, #320]
    str x22, [x16, #328]
    str x23, [x16, #336]
    str x24, [x16, #344]
    str x25, [x16, #352]
    str x26, [x16, #360]
    str x27, [x16, #368]
    str x28, [x16, #376]
    str x29, [x16, #384]
    str x30, [x16, #392]
    mov x10, sp
    str x10, [x16, #160]
    mov x9, x16
    mrs x10, CurrentEL
    str x10, [x9]
    mrs x10, sctlr_el2
    str x10, [x9, #8]
    mrs x10, daif
    str x10, [x9, #16]
    str x0, [x9, #24]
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
    mrs x10, ssbs                 /* speculative-store-bypass state at entry */
    str x10, [x9, #1040]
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
2:  /* The exact host and vector trap regime the trampoline left. */
    mrs x10, hcr_el2
    str x10, [x9, #400]
    mrs x10, cptr_el2
    str x10, [x9, #408]
    mrs x10, cpacr_el1
    str x10, [x9, #416]
    /* Hardware-debug state at the same first instruction.  Count fields are
     * meaningful only when the Armv8 debug architecture exists; otherwise
     * they stay zero and the handoff is rejected rather than treated as a
     * two-slot machine.  Unimplemented slots remain zero padding. */
    str xzr, [x9, #944]
    str xzr, [x9, #952]
    mrs x10, id_aa64dfr0_el1
    and x11, x10, #0xf
    cmp x11, #6
    b.lo 90f
    mrs x11, mdscr_el1
    str x11, [x9, #424]
    mrs x11, mdcr_el2
    str x11, [x9, #960]
    mrs x11, osdlr_el1
    str x11, [x9, #968]
    mrs x11, oslsr_el1
    str x11, [x9, #976]
    ubfx x11, x10, #12, #4
    add x11, x11, #1
    str x11, [x9, #944]
    ubfx x12, x10, #20, #4
    add x12, x12, #1
    str x12, [x9, #952]
    cmp x11, #1
    b.lt 80f
    mrs x10, s2_0_c0_c0_5         /* DBGBCR0_EL1 */
    str x10, [x9, #432]
    cmp x11, #2
    b.lt 80f
    mrs x10, s2_0_c0_c1_5         /* DBGBCR1_EL1 */
    str x10, [x9, #440]
    cmp x11, #3
    b.lt 80f
    mrs x10, s2_0_c0_c2_5         /* DBGBCR2_EL1 */
    str x10, [x9, #448]
    cmp x11, #4
    b.lt 80f
    mrs x10, s2_0_c0_c3_5         /* DBGBCR3_EL1 */
    str x10, [x9, #456]
    cmp x11, #5
    b.lt 80f
    mrs x10, s2_0_c0_c4_5         /* DBGBCR4_EL1 */
    str x10, [x9, #464]
    cmp x11, #6
    b.lt 80f
    mrs x10, s2_0_c0_c5_5         /* DBGBCR5_EL1 */
    str x10, [x9, #472]
    cmp x11, #7
    b.lt 80f
    mrs x10, s2_0_c0_c6_5         /* DBGBCR6_EL1 */
    str x10, [x9, #480]
    cmp x11, #8
    b.lt 80f
    mrs x10, s2_0_c0_c7_5         /* DBGBCR7_EL1 */
    str x10, [x9, #488]
    cmp x11, #9
    b.lt 80f
    mrs x10, s2_0_c0_c8_5         /* DBGBCR8_EL1 */
    str x10, [x9, #496]
    cmp x11, #10
    b.lt 80f
    mrs x10, s2_0_c0_c9_5         /* DBGBCR9_EL1 */
    str x10, [x9, #504]
    cmp x11, #11
    b.lt 80f
    mrs x10, s2_0_c0_c10_5         /* DBGBCR10_EL1 */
    str x10, [x9, #512]
    cmp x11, #12
    b.lt 80f
    mrs x10, s2_0_c0_c11_5         /* DBGBCR11_EL1 */
    str x10, [x9, #520]
    cmp x11, #13
    b.lt 80f
    mrs x10, s2_0_c0_c12_5         /* DBGBCR12_EL1 */
    str x10, [x9, #528]
    cmp x11, #14
    b.lt 80f
    mrs x10, s2_0_c0_c13_5         /* DBGBCR13_EL1 */
    str x10, [x9, #536]
    cmp x11, #15
    b.lt 80f
    mrs x10, s2_0_c0_c14_5         /* DBGBCR14_EL1 */
    str x10, [x9, #544]
    cmp x11, #16
    b.lt 80f
    mrs x10, s2_0_c0_c15_5         /* DBGBCR15_EL1 */
    str x10, [x9, #552]
80:
    cmp x12, #1
    b.lt 81f
    mrs x10, s2_0_c0_c0_7         /* DBGWCR0_EL1 */
    str x10, [x9, #688]
    cmp x12, #2
    b.lt 81f
    mrs x10, s2_0_c0_c1_7         /* DBGWCR1_EL1 */
    str x10, [x9, #696]
    cmp x12, #3
    b.lt 81f
    mrs x10, s2_0_c0_c2_7         /* DBGWCR2_EL1 */
    str x10, [x9, #704]
    cmp x12, #4
    b.lt 81f
    mrs x10, s2_0_c0_c3_7         /* DBGWCR3_EL1 */
    str x10, [x9, #712]
    cmp x12, #5
    b.lt 81f
    mrs x10, s2_0_c0_c4_7         /* DBGWCR4_EL1 */
    str x10, [x9, #720]
    cmp x12, #6
    b.lt 81f
    mrs x10, s2_0_c0_c5_7         /* DBGWCR5_EL1 */
    str x10, [x9, #728]
    cmp x12, #7
    b.lt 81f
    mrs x10, s2_0_c0_c6_7         /* DBGWCR6_EL1 */
    str x10, [x9, #736]
    cmp x12, #8
    b.lt 81f
    mrs x10, s2_0_c0_c7_7         /* DBGWCR7_EL1 */
    str x10, [x9, #744]
    cmp x12, #9
    b.lt 81f
    mrs x10, s2_0_c0_c8_7         /* DBGWCR8_EL1 */
    str x10, [x9, #752]
    cmp x12, #10
    b.lt 81f
    mrs x10, s2_0_c0_c9_7         /* DBGWCR9_EL1 */
    str x10, [x9, #760]
    cmp x12, #11
    b.lt 81f
    mrs x10, s2_0_c0_c10_7         /* DBGWCR10_EL1 */
    str x10, [x9, #768]
    cmp x12, #12
    b.lt 81f
    mrs x10, s2_0_c0_c11_7         /* DBGWCR11_EL1 */
    str x10, [x9, #776]
    cmp x12, #13
    b.lt 81f
    mrs x10, s2_0_c0_c12_7         /* DBGWCR12_EL1 */
    str x10, [x9, #784]
    cmp x12, #14
    b.lt 81f
    mrs x10, s2_0_c0_c13_7         /* DBGWCR13_EL1 */
    str x10, [x9, #792]
    cmp x12, #15
    b.lt 81f
    mrs x10, s2_0_c0_c14_7         /* DBGWCR14_EL1 */
    str x10, [x9, #800]
    cmp x12, #16
    b.lt 81f
    mrs x10, s2_0_c0_c15_7         /* DBGWCR15_EL1 */
    str x10, [x9, #808]
81:
    cmp x11, #1
    b.lt 82f
    mrs x10, s2_0_c0_c0_4         /* DBGBVR0_EL1 */
    str x10, [x9, #560]
    cmp x11, #2
    b.lt 82f
    mrs x10, s2_0_c0_c1_4         /* DBGBVR1_EL1 */
    str x10, [x9, #568]
    cmp x11, #3
    b.lt 82f
    mrs x10, s2_0_c0_c2_4         /* DBGBVR2_EL1 */
    str x10, [x9, #576]
    cmp x11, #4
    b.lt 82f
    mrs x10, s2_0_c0_c3_4         /* DBGBVR3_EL1 */
    str x10, [x9, #584]
    cmp x11, #5
    b.lt 82f
    mrs x10, s2_0_c0_c4_4         /* DBGBVR4_EL1 */
    str x10, [x9, #592]
    cmp x11, #6
    b.lt 82f
    mrs x10, s2_0_c0_c5_4         /* DBGBVR5_EL1 */
    str x10, [x9, #600]
    cmp x11, #7
    b.lt 82f
    mrs x10, s2_0_c0_c6_4         /* DBGBVR6_EL1 */
    str x10, [x9, #608]
    cmp x11, #8
    b.lt 82f
    mrs x10, s2_0_c0_c7_4         /* DBGBVR7_EL1 */
    str x10, [x9, #616]
    cmp x11, #9
    b.lt 82f
    mrs x10, s2_0_c0_c8_4         /* DBGBVR8_EL1 */
    str x10, [x9, #624]
    cmp x11, #10
    b.lt 82f
    mrs x10, s2_0_c0_c9_4         /* DBGBVR9_EL1 */
    str x10, [x9, #632]
    cmp x11, #11
    b.lt 82f
    mrs x10, s2_0_c0_c10_4         /* DBGBVR10_EL1 */
    str x10, [x9, #640]
    cmp x11, #12
    b.lt 82f
    mrs x10, s2_0_c0_c11_4         /* DBGBVR11_EL1 */
    str x10, [x9, #648]
    cmp x11, #13
    b.lt 82f
    mrs x10, s2_0_c0_c12_4         /* DBGBVR12_EL1 */
    str x10, [x9, #656]
    cmp x11, #14
    b.lt 82f
    mrs x10, s2_0_c0_c13_4         /* DBGBVR13_EL1 */
    str x10, [x9, #664]
    cmp x11, #15
    b.lt 82f
    mrs x10, s2_0_c0_c14_4         /* DBGBVR14_EL1 */
    str x10, [x9, #672]
    cmp x11, #16
    b.lt 82f
    mrs x10, s2_0_c0_c15_4         /* DBGBVR15_EL1 */
    str x10, [x9, #680]
82:
    cmp x12, #1
    b.lt 83f
    mrs x10, s2_0_c0_c0_6         /* DBGWVR0_EL1 */
    str x10, [x9, #816]
    cmp x12, #2
    b.lt 83f
    mrs x10, s2_0_c0_c1_6         /* DBGWVR1_EL1 */
    str x10, [x9, #824]
    cmp x12, #3
    b.lt 83f
    mrs x10, s2_0_c0_c2_6         /* DBGWVR2_EL1 */
    str x10, [x9, #832]
    cmp x12, #4
    b.lt 83f
    mrs x10, s2_0_c0_c3_6         /* DBGWVR3_EL1 */
    str x10, [x9, #840]
    cmp x12, #5
    b.lt 83f
    mrs x10, s2_0_c0_c4_6         /* DBGWVR4_EL1 */
    str x10, [x9, #848]
    cmp x12, #6
    b.lt 83f
    mrs x10, s2_0_c0_c5_6         /* DBGWVR5_EL1 */
    str x10, [x9, #856]
    cmp x12, #7
    b.lt 83f
    mrs x10, s2_0_c0_c6_6         /* DBGWVR6_EL1 */
    str x10, [x9, #864]
    cmp x12, #8
    b.lt 83f
    mrs x10, s2_0_c0_c7_6         /* DBGWVR7_EL1 */
    str x10, [x9, #872]
    cmp x12, #9
    b.lt 83f
    mrs x10, s2_0_c0_c8_6         /* DBGWVR8_EL1 */
    str x10, [x9, #880]
    cmp x12, #10
    b.lt 83f
    mrs x10, s2_0_c0_c9_6         /* DBGWVR9_EL1 */
    str x10, [x9, #888]
    cmp x12, #11
    b.lt 83f
    mrs x10, s2_0_c0_c10_6         /* DBGWVR10_EL1 */
    str x10, [x9, #896]
    cmp x12, #12
    b.lt 83f
    mrs x10, s2_0_c0_c11_6         /* DBGWVR11_EL1 */
    str x10, [x9, #904]
    cmp x12, #13
    b.lt 83f
    mrs x10, s2_0_c0_c12_6         /* DBGWVR12_EL1 */
    str x10, [x9, #912]
    cmp x12, #14
    b.lt 83f
    mrs x10, s2_0_c0_c13_6         /* DBGWVR13_EL1 */
    str x10, [x9, #920]
    cmp x12, #15
    b.lt 83f
    mrs x10, s2_0_c0_c14_6         /* DBGWVR14_EL1 */
    str x10, [x9, #928]
    cmp x12, #16
    b.lt 83f
    mrs x10, s2_0_c0_c15_6         /* DBGWVR15_EL1 */
    str x10, [x9, #936]
83:
    /* Countdown-timer control state at the same first instruction: the two
     * hypervisor banks of the EL2 host regime and the two architectural EL0
     * banks.  All four exist on the admitted profile; ISTATUS may read
     * nonzero on a met condition, which the proof excludes. */
    mrs x10, cnthp_ctl_el2
    str x10, [x9, #984]
    mrs x10, cnthv_ctl_el2
    str x10, [x9, #992]
    mrs x10, cntp_ctl_el0
    str x10, [x9, #1000]
    mrs x10, cntv_ctl_el0
    str x10, [x9, #1008]
    /* The exception vector the entered kernel inherited.  It is recorded
     * before this image installs any trap composition of its own. */
    mrs x10, vbar_el2
    str x10, [x9, #1016]
    /* Counter access/event-stream control inherited at the same first
     * instruction, before this kernel publishes a time or counter grant.
     * CNTHCTL_EL2 is the live control in the EL2&0 host regime; the
     * architectural non-host CNTKCTL_EL1 register, reached at EL2 through
     * its EL12 alias, is the dormant half of the same residue. */
    mrs x10, cnthctl_el2
    str x10, [x9, #1024]
    mrs x10, s3_5_c14_c1_0      /* CNTKCTL_EL12 */
    str x10, [x9, #1032]
90:
    msr daifset, #0xf
#ifdef PROBE_OLD
    /* Compose the same host regime a Tarwin kernel owns before translation is
     * enabled.  Later positive poisoning changes optional bits only; it never
     * switches the translation regime beneath live mappings. */
    mov x10, #(1 << 27)           /* TGE */
    orr x10, x10, #(1 << 31)      /* RW */
    orr x10, x10, #(1 << 34)      /* E2H */
    msr hcr_el2, x10
    isb
    mov x10, #(3 << 20)           /* FPEN: ordinary FP/vector only */
    msr cptr_el2, x10
    msr cpacr_el1, x10
    isb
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
    /* Hardware-debug state is the same ownership boundary on aarch64.
     * Put nonzero addresses in every implemented slot, enable every slot,
     * then enable kernel monitor debugging and stepping.  The entered
     * kernel's zero samples prove the copied trampoline dismantled the whole
     * implementation-counted bank rather than inheriting a reset machine. */
    mrs x10, id_aa64dfr0_el1
    and x11, x10, #0xf
    cmp x11, #6
    b.lo 95f
    ubfx x11, x10, #12, #4
    add x11, x11, #1
    ubfx x12, x10, #20, #4
    add x12, x12, #1
    mov x15, #0x51
    cmp x11, #1
    b.lt 91f
    msr s2_0_c0_c0_4, x15         /* DBGBVR0_EL1 */
    cmp x11, #2
    b.lt 91f
    msr s2_0_c0_c1_4, x15         /* DBGBVR1_EL1 */
    cmp x11, #3
    b.lt 91f
    msr s2_0_c0_c2_4, x15         /* DBGBVR2_EL1 */
    cmp x11, #4
    b.lt 91f
    msr s2_0_c0_c3_4, x15         /* DBGBVR3_EL1 */
    cmp x11, #5
    b.lt 91f
    msr s2_0_c0_c4_4, x15         /* DBGBVR4_EL1 */
    cmp x11, #6
    b.lt 91f
    msr s2_0_c0_c5_4, x15         /* DBGBVR5_EL1 */
    cmp x11, #7
    b.lt 91f
    msr s2_0_c0_c6_4, x15         /* DBGBVR6_EL1 */
    cmp x11, #8
    b.lt 91f
    msr s2_0_c0_c7_4, x15         /* DBGBVR7_EL1 */
    cmp x11, #9
    b.lt 91f
    msr s2_0_c0_c8_4, x15         /* DBGBVR8_EL1 */
    cmp x11, #10
    b.lt 91f
    msr s2_0_c0_c9_4, x15         /* DBGBVR9_EL1 */
    cmp x11, #11
    b.lt 91f
    msr s2_0_c0_c10_4, x15         /* DBGBVR10_EL1 */
    cmp x11, #12
    b.lt 91f
    msr s2_0_c0_c11_4, x15         /* DBGBVR11_EL1 */
    cmp x11, #13
    b.lt 91f
    msr s2_0_c0_c12_4, x15         /* DBGBVR12_EL1 */
    cmp x11, #14
    b.lt 91f
    msr s2_0_c0_c13_4, x15         /* DBGBVR13_EL1 */
    cmp x11, #15
    b.lt 91f
    msr s2_0_c0_c14_4, x15         /* DBGBVR14_EL1 */
    cmp x11, #16
    b.lt 91f
    msr s2_0_c0_c15_4, x15         /* DBGBVR15_EL1 */
91:
    cmp x12, #1
    b.lt 92f
    msr s2_0_c0_c0_6, x15         /* DBGWVR0_EL1 */
    cmp x12, #2
    b.lt 92f
    msr s2_0_c0_c1_6, x15         /* DBGWVR1_EL1 */
    cmp x12, #3
    b.lt 92f
    msr s2_0_c0_c2_6, x15         /* DBGWVR2_EL1 */
    cmp x12, #4
    b.lt 92f
    msr s2_0_c0_c3_6, x15         /* DBGWVR3_EL1 */
    cmp x12, #5
    b.lt 92f
    msr s2_0_c0_c4_6, x15         /* DBGWVR4_EL1 */
    cmp x12, #6
    b.lt 92f
    msr s2_0_c0_c5_6, x15         /* DBGWVR5_EL1 */
    cmp x12, #7
    b.lt 92f
    msr s2_0_c0_c6_6, x15         /* DBGWVR6_EL1 */
    cmp x12, #8
    b.lt 92f
    msr s2_0_c0_c7_6, x15         /* DBGWVR7_EL1 */
    cmp x12, #9
    b.lt 92f
    msr s2_0_c0_c8_6, x15         /* DBGWVR8_EL1 */
    cmp x12, #10
    b.lt 92f
    msr s2_0_c0_c9_6, x15         /* DBGWVR9_EL1 */
    cmp x12, #11
    b.lt 92f
    msr s2_0_c0_c10_6, x15         /* DBGWVR10_EL1 */
    cmp x12, #12
    b.lt 92f
    msr s2_0_c0_c11_6, x15         /* DBGWVR11_EL1 */
    cmp x12, #13
    b.lt 92f
    msr s2_0_c0_c12_6, x15         /* DBGWVR12_EL1 */
    cmp x12, #14
    b.lt 92f
    msr s2_0_c0_c13_6, x15         /* DBGWVR13_EL1 */
    cmp x12, #15
    b.lt 92f
    msr s2_0_c0_c14_6, x15         /* DBGWVR14_EL1 */
    cmp x12, #16
    b.lt 92f
    msr s2_0_c0_c15_6, x15         /* DBGWVR15_EL1 */
92:
    mov x14, #0xe1e1
    cmp x11, #1
    b.lt 93f
    msr s2_0_c0_c0_5, x14         /* DBGBCR0_EL1: enabled EL2 address match */
    cmp x11, #2
    b.lt 93f
    msr s2_0_c0_c1_5, x14         /* DBGBCR1_EL1: enabled EL2 address match */
    cmp x11, #3
    b.lt 93f
    msr s2_0_c0_c2_5, x14         /* DBGBCR2_EL1: enabled EL2 address match */
    cmp x11, #4
    b.lt 93f
    msr s2_0_c0_c3_5, x14         /* DBGBCR3_EL1: enabled EL2 address match */
    cmp x11, #5
    b.lt 93f
    msr s2_0_c0_c4_5, x14         /* DBGBCR4_EL1: enabled EL2 address match */
    cmp x11, #6
    b.lt 93f
    msr s2_0_c0_c5_5, x14         /* DBGBCR5_EL1: enabled EL2 address match */
    cmp x11, #7
    b.lt 93f
    msr s2_0_c0_c6_5, x14         /* DBGBCR6_EL1: enabled EL2 address match */
    cmp x11, #8
    b.lt 93f
    msr s2_0_c0_c7_5, x14         /* DBGBCR7_EL1: enabled EL2 address match */
    cmp x11, #9
    b.lt 93f
    msr s2_0_c0_c8_5, x14         /* DBGBCR8_EL1: enabled EL2 address match */
    cmp x11, #10
    b.lt 93f
    msr s2_0_c0_c9_5, x14         /* DBGBCR9_EL1: enabled EL2 address match */
    cmp x11, #11
    b.lt 93f
    msr s2_0_c0_c10_5, x14         /* DBGBCR10_EL1: enabled EL2 address match */
    cmp x11, #12
    b.lt 93f
    msr s2_0_c0_c11_5, x14         /* DBGBCR11_EL1: enabled EL2 address match */
    cmp x11, #13
    b.lt 93f
    msr s2_0_c0_c12_5, x14         /* DBGBCR12_EL1: enabled EL2 address match */
    cmp x11, #14
    b.lt 93f
    msr s2_0_c0_c13_5, x14         /* DBGBCR13_EL1: enabled EL2 address match */
    cmp x11, #15
    b.lt 93f
    msr s2_0_c0_c14_5, x14         /* DBGBCR14_EL1: enabled EL2 address match */
    cmp x11, #16
    b.lt 93f
    msr s2_0_c0_c15_5, x14         /* DBGBCR15_EL1: enabled EL2 address match */
93:
    mov x14, #0xfff9
    cmp x12, #1
    b.lt 94f
    msr s2_0_c0_c0_7, x14         /* DBGWCR0_EL1: enabled EL2 load/store match */
    cmp x12, #2
    b.lt 94f
    msr s2_0_c0_c1_7, x14         /* DBGWCR1_EL1: enabled EL2 load/store match */
    cmp x12, #3
    b.lt 94f
    msr s2_0_c0_c2_7, x14         /* DBGWCR2_EL1: enabled EL2 load/store match */
    cmp x12, #4
    b.lt 94f
    msr s2_0_c0_c3_7, x14         /* DBGWCR3_EL1: enabled EL2 load/store match */
    cmp x12, #5
    b.lt 94f
    msr s2_0_c0_c4_7, x14         /* DBGWCR4_EL1: enabled EL2 load/store match */
    cmp x12, #6
    b.lt 94f
    msr s2_0_c0_c5_7, x14         /* DBGWCR5_EL1: enabled EL2 load/store match */
    cmp x12, #7
    b.lt 94f
    msr s2_0_c0_c6_7, x14         /* DBGWCR6_EL1: enabled EL2 load/store match */
    cmp x12, #8
    b.lt 94f
    msr s2_0_c0_c7_7, x14         /* DBGWCR7_EL1: enabled EL2 load/store match */
    cmp x12, #9
    b.lt 94f
    msr s2_0_c0_c8_7, x14         /* DBGWCR8_EL1: enabled EL2 load/store match */
    cmp x12, #10
    b.lt 94f
    msr s2_0_c0_c9_7, x14         /* DBGWCR9_EL1: enabled EL2 load/store match */
    cmp x12, #11
    b.lt 94f
    msr s2_0_c0_c10_7, x14         /* DBGWCR10_EL1: enabled EL2 load/store match */
    cmp x12, #12
    b.lt 94f
    msr s2_0_c0_c11_7, x14         /* DBGWCR11_EL1: enabled EL2 load/store match */
    cmp x12, #13
    b.lt 94f
    msr s2_0_c0_c12_7, x14         /* DBGWCR12_EL1: enabled EL2 load/store match */
    cmp x12, #14
    b.lt 94f
    msr s2_0_c0_c13_7, x14         /* DBGWCR13_EL1: enabled EL2 load/store match */
    cmp x12, #15
    b.lt 94f
    msr s2_0_c0_c14_7, x14         /* DBGWCR14_EL1: enabled EL2 load/store match */
    cmp x12, #16
    b.lt 94f
    msr s2_0_c0_c15_7, x14         /* DBGWCR15_EL1: enabled EL2 load/store match */
94:
    mov x14, #0xb001            /* SS, TDCC, KDE and MDE */
    msr mdscr_el1, x14
    mov x14, #0x300             /* MDCR_EL2.TDE and TDA */
    msr mdcr_el2, x14
    mov x14, #1
    msr osdlr_el1, x14          /* OS double lock */
    msr oslar_el1, x14          /* OS lock */
    /* Countdown timers are execution-control residue of the same class.
     * Arm each with its interrupt masked: no live interrupt can fire into
     * the old kernel as it runs, yet ENABLE and IMASK are both positive
     * residue the copied trampoline must clear before entry. */
    mov x14, #3                 /* ENABLE and IMASK */
    msr cntp_ctl_el0, x14
    msr cntv_ctl_el0, x14
    msr cnthp_ctl_el2, x14
    msr cnthv_ctl_el2, x14
    /* Lower-level counter access and the event stream are user-visible
     * counter policy.  In this host regime CNTHCTL_EL2 is the live EL0
     * control, while the architectural non-host CNTKCTL_EL1 register is
     * dormant composition state reached through CNTKCTL_EL12.  Poison both
     * through the low ten access/event bits; the entered kernel's
     * exact-zero samples prove the copied trampoline closed the grant
     * rather than only its inactive shadow. */
    mov x14, #0x3ff
    msr cnthctl_el2, x14
    msr s3_5_c14_c1_0, x14     /* CNTKCTL_EL12 */
    isb
95:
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

/* void probe_enter_trampoline(entry, block, clean_start, clean_end,
 * trampoline): enter the copied trampoline with clearable register residue in place.
 * x0 through x3 carry its nonzero inputs, x4 carries the copied entry
 * address and every clearable non-input register is poisoned. The wrapper uses no memory and never returns, so poisoning sp
 * cannot corrupt the kernel that made the jump. */
function probe_enter_trampoline
    /* Positive speculative-control residue: user access to prediction
     * restrictions is open where the machine has them, while live SSBS is
     * wrongly clear.  The entered kernel must find the trampoline's
     * fail-closed polarity, not the state this wrapper leaves.  No user memory
     * is read in the few instructions before the copied trampoline closes it. */
    mrs x15, id_aa64isar1_el1
    ubfx x15, x15, #40, #4          /* SPECRES */
    cbz x15, 1f
    mrs x15, sctlr_el2
    orr x15, x15, #(1 << 10)        /* EnRCTX */
    msr sctlr_el2, x15
    isb
1:  msr ssbs, #0
    /* Poison the host and vector trap regime with valid non-baseline state.
     * The hypervisor-control optional bits below route or virtualize only
     * lower-exception-level activity, none of which runs in the few
     * instructions before the trampoline rewrites the exact baseline.  FPEN
     * zero is the architecturally valid all-traps encoding but is not the
     * kernel's baseline, so entered evidence is positive proof of
     * restoration. */
    mrs x15, hcr_el2              /* keep the live E2H/RW/TGE regime */
    orr x15, x15, #1              /* VM */
    orr x15, x15, #(1 << 3)       /* FMO */
    orr x15, x15, #(1 << 4)       /* IMO */
    orr x15, x15, #(1 << 5)       /* AMO */
    msr hcr_el2, x15
    isb
    mov x15, xzr                  /* FPEN zero: trap all vector access */
    msr cptr_el2, x15
    msr cpacr_el1, x15
    isb
    /* Positive exception-vector residue.  The table page is aligned enough
     * for VBAR_EL2 and is never used as a vector because no exception is
     * expected in the jump; the entered kernel's zero sample proves the
     * trampoline removed control over that failure edge rather than finding
     * reset state. */
    adrp x15, probe_table_page
    add x15, x15, :lo12:probe_table_page
    msr vbar_el2, x15
    isb
    mov x15, #0x5151
    mov x5, x15
    mov x6, x15
    mov x7, x15
    mov x8, x15
    mov x9, x15
    mov x10, x15
    mov x11, x15
    mov x12, x15
    mov x13, x15
    mov x14, x15
    mov x16, x15
    mov x17, x15
    mov x18, x15
    mov x19, x15
    mov x20, x15
    mov x21, x15
    mov x22, x15
    mov x23, x15
    mov x24, x15
    mov x25, x15
    mov x26, x15
    mov x27, x15
    mov x28, x15
    mov x29, x15
    mov x30, x15
    mov sp, x15
    br x4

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
probe_evidence_words: .zero 2048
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
