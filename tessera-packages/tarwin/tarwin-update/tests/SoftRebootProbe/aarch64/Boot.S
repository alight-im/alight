/*
 * Soft-reboot probe, aarch64: entry and machine primitives of the old and
 * the new kernel.  The old kernel (PROBE_OLD) is entered by QEMU at EL2 with
 * the MMU off; the new kernel is entered by the reserved trampoline and
 * records the state it was entered in before it changes anything.  The
 * PL011 and semihosting are the harness's reporting path.
 */
.arch armv8.5-a
/* MTE, SVE and SME encodings are conditional at execution time. */
.arch_extension memtag
.arch_extension sve2
.arch_extension sme2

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
    /* The stack-selection bit and the two lower stack banks are entry state
     * independent of the current SP_EL2 sample above.  Record the original
     * selection and directly readable dormant non-host kernel bank first,
     * briefly select SP_EL0 only to observe its inherited cursor, then
     * restore Tarwin's dedicated-host-bank selection before the rest of
     * this image uses ordinary kernel stack discipline.  The three evidence
     * words make every half positive or zero without depending on which
     * selection the trampoline incorrectly left: a wrong zero selection is
     * preserved in word 315 before normalization. */
    mrs x10, spsel
    str x10, [x9, #2520]
    mrs x10, sp_el1
    str x10, [x9, #2536]
    msr spsel, #0
    mov x10, sp
    str x10, [x9, #2528]
    msr spsel, #1
    /* The ordinary vector lane cannot be sampled with vector instructions
     * unless the entered baseline's FPEN field is open.  Publish all-one
     * failure evidence first: if the field is wrong, skip the lane rather
     * than trapping before either that positive residue or the scalar
     * host-control failure can be reported.  OR reduction is exact: one
     * surviving nonzero bit in any of q0...q31 leaves a nonzero bit in the
     * accumulated low/high words. */
    mov x10, #-1
    str x10, [x9, #1920]
    str x10, [x9, #1928]
    str x10, [x9, #1936]
    str x10, [x9, #1944]
    mrs x10, cptr_el2
    ubfx x10, x10, #20, #2          /* FPEN */
    cmp x10, #3
    b.ne .Lprobe_vector_entry_done
    mrs x10, fpcr
    str x10, [x9, #1936]
    mrs x10, fpsr
    str x10, [x9, #1944]
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    orr v0.16b, v0.16b, v\n\().16b
.endr
    str q0, [x9, #1920]
.Lprobe_vector_entry_done:
    mrs x10, CurrentEL
    str x10, [x9]
    mrs x10, sctlr_el2
    str x10, [x9, #8]
    mrs x10, daif
    str x10, [x9, #16]
    str x0, [x9, #24]
    /* GCS is optional.  Record whether the machine implements it and, when
     * it does, the control and pointer state the entered kernel inherited:
     * the reserved trampoline must have left the live host, dormant non-host
     * and user controls closed and all three memory cursors empty before its
     * first call. */
    mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #44, #4
    str x10, [x9, #32]
    cbz x10, 1f
    mrs x11, s3_4_c2_c5_0         /* GCSCR_EL2 */
    str x11, [x9, #40]
    mrs x11, s3_0_c2_c5_2         /* GCSCRE0_EL1 */
    str x11, [x9, #48]
    mrs x11, s3_5_c2_c5_0         /* GCSCR_EL12: dormant non-host control */
    str x11, [x9, #2472]
    mrs x11, s3_4_c2_c5_1         /* GCSPR_EL2 */
    str x11, [x9, #1536]
    mrs x11, s3_5_c2_c5_1         /* GCSPR_EL12: dormant non-host state */
    str x11, [x9, #1544]
    mrs x11, s3_3_c2_c5_1         /* GCSPR_EL0 */
    str x11, [x9, #1552]
1:  /* The thread-identity file is unconditional architectural state.  At
     * entry TPIDR_EL1 is the host kernel's per-CPU base in the fixed VHE
     * regime, TPIDR_EL2 is the separate hypervisor-identity word and the
     * two EL0 words are the stopped thread's writable and read-only
     * identity.  Record all four before this image can install a per-CPU
     * base of its own. */
    mrs x11, tpidr_el2
    str x11, [x9, #1560]
    mrs x11, tpidr_el1
    str x11, [x9, #1568]
    mrs x11, tpidr_el0
    str x11, [x9, #1576]
    mrs x11, tpidrro_el0
    str x11, [x9, #1584]
    /* TPIDR2_EL0 exists only with SME.  Absence leaves the evidence page's
     * zero padding, exactly like the other optional machine surfaces. */
    mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #24, #4          /* SME */
    cbz x10, 5f
    mrs x11, tpidr2_el0
    str x11, [x9, #1592]
5:  mrs x10, pan                  /* privileged-access state at entry */
    str x10, [x9, #56]
    /* UAO exists only where ID_AA64MMFR2_EL1.UAO enumerates FEAT_UAO;
     * otherwise architectural zero padding is the exact evidence. */
    mrs x10, id_aa64mmfr2_el1
    ubfx x10, x10, #4, #4
    cbz x10, .Lprobe_entry_uao_absent
    mrs x10, uao                  /* unprivileged-access override at entry */
    b .Lprobe_entry_uao_record
.Lprobe_entry_uao_absent:
    mov x10, xzr
.Lprobe_entry_uao_record:
    str x10, [x9, #2544]
    /* DIT exists only where ID_AA64PFR0_EL1.DIT enumerates FEAT_DIT;
     * otherwise architectural zero padding is the exact evidence. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #48, #4
    cbz x10, .Lprobe_entry_dit_absent
    mrs x10, dit                  /* data-independent-timing state at entry */
    b .Lprobe_entry_dit_record
.Lprobe_entry_dit_absent:
    mov x10, xzr
.Lprobe_entry_dit_record:
    str x10, [x9, #2552]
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
    /* Scalable-vector control at the same first instruction.  Unimplemented
     * optional registers stay zero padding.  SVCR is read before this image
     * can publish a mode of its own; ZCR/SMCR are host vector-length and
     * streaming-control residue, while the normalized SME2 evidence says
     * whether EZT0 is part of Tarwin's exact profile on this machine. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #32, #4          /* SVE */
    cbz x10, 20f
    mrs x11, s3_4_c1_c2_0           /* ZCR_EL2 */
    str x11, [x9, #1056]
    mrs x11, s3_5_c1_c2_0           /* ZCR_EL12: dormant non-host length */
    str x11, [x9, #2480]
20: mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #24, #4          /* SME */
    cmp x10, #2
    cset x11, hs                    /* FEAT_SME2 and later */
    str x11, [x9, #1072]
    cbz x10, 21f
    mrs x11, svcr
    str x11, [x9, #1048]
    mrs x11, s3_4_c1_c2_6           /* SMCR_EL2 */
    str x11, [x9, #1064]
    mrs x11, s3_5_c1_c2_6           /* SMCR_EL12: dormant non-host streaming control */
    str x11, [x9, #2488]
21:
#ifndef PROBE_OLD
    /* Scalable-vector lane state at the same entry boundary.  The entered
     * baseline correctly closes ZEN/SMEN, so this image first records those
     * controls above and then opens them only to inspect the physical lane.
     * Length controls are likewise widened after their entry samples: the
     * write/read effective maximum is the only architectural way to reach
     * bytes an implementation keeps above the 128-bit handoff length.  Every
     * reduction is exact OR evidence over the whole implemented lane; absent
     * mechanisms leave the evidence page's zero padding. */
    mrs x10, cptr_el2
    orr x10, x10, #(3 << 16)        /* ZEN */
    orr x10, x10, #(3 << 20)        /* FPEN */
    orr x10, x10, #(3 << 24)        /* SMEN */
    msr cptr_el2, x10
    isb
    adr x14, probe_vector_scratch
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #32, #4          /* SVE */
    cbz x10, .Lprobe_sve_lane_sampled
    mrs x11, id_aa64pfr1_el1
    ubfx x11, x11, #24, #4          /* SME */
    cbz x11, .Lprobe_nonstreaming_ready
    smstop sm
.Lprobe_nonstreaming_ready:
    mrs x12, s3_4_c1_c2_0           /* ZCR_EL2 */
    orr x12, x12, #0xf              /* effective implemented maximum */
    msr s3_4_c1_c2_0, x12           /* ZCR_EL2 */
    isb
    rdvl x13, #1                    /* z bytes at the effective length */
    mov x17, xzr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    str z\n, [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    orr x17, x17, x0
.endr
    str x17, [x9, #1952]
    lsr x13, x13, #3                /* predicate/FFR bytes at the same length */
    mov x17, xzr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    str p\n, [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    orr x17, x17, x0
.endr
    str x17, [x9, #1960]
    rdffr p0.b
    str p0, [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    str x0, [x9, #1968]
    mrs x12, s3_4_c1_c2_0           /* ZCR_EL2 */
    bic x12, x12, #0xf              /* restore the sampled minimum length */
    msr s3_4_c1_c2_0, x12           /* ZCR_EL2 */
    isb
.Lprobe_sve_lane_sampled:
    mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #24, #4          /* SME */
    cbz x15, .Lprobe_scalable_samples_done
    smstart sm
    mrs x12, s3_4_c1_c2_6           /* SMCR_EL2 */
    orr x12, x12, #0xf              /* effective implemented streaming maximum */
    msr s3_4_c1_c2_6, x12           /* SMCR_EL2 */
    isb
    rdsvl x13, #1                   /* streaming z bytes */
    mov x17, xzr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    str z\n, [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    orr x17, x17, x0
.endr
    str x17, [x9, #1976]
    lsr x13, x13, #3                /* streaming predicate bytes */
    mov x17, xzr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    str p\n, [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    orr x17, x17, x0
.endr
    str x17, [x9, #1984]
    rdsvl x13, #1                   /* maximum ZA row bytes and row count together */
    smstart za
    mov w12, wzr
    mov x17, xzr
.Lprobe_za_row_sample:
    str za[w12, 0], [x14]
    mov x10, x13
    mov x11, x14
    bl probe_reduce_bytes
    orr x17, x17, x0
    add w12, w12, #1
    cmp x12, x13
    b.ne .Lprobe_za_row_sample
    str x17, [x9, #1992]
    cmp x15, #2                     /* ZT0 exists with FEAT_SME2 */
    b.lo .Lprobe_zt0_sampled
    str zt0, [x14]
    mov x10, #64
    mov x11, x14
    bl probe_reduce_bytes
    str x0, [x9, #2000]
.Lprobe_zt0_sampled:
    mrs x12, s3_4_c1_c2_6           /* SMCR_EL2 */
    bic x12, x12, #0xf              /* restore the sampled minimum length */
    msr s3_4_c1_c2_6, x12           /* SMCR_EL2 */
    isb
    mov x12, xzr
    msr svcr, x12                   /* return to the sampled inactive modes */
.Lprobe_scalable_samples_done:
    mov x10, #(3 << 20)             /* restore the sampled ordinary-only baseline */
    msr cptr_el2, x10
    isb
#endif
    /* Live host and dormant non-host context identifiers at the same first
     * instruction.  Both are architectural in the admitted VHE profile. */
    mrs x10, contextidr_el2
    str x10, [x9, #1784]
    mrs x10, s3_5_c13_c0_1          /* CONTEXTIDR_EL12 */
    str x10, [x9, #1792]
    /* Software context numbers are explicit speculation-context identity,
     * separate from CONTEXTIDR.  Record the live host, dormant non-host and
     * stopped-user words where FEAT_CSV2_2 or later exists; absence leaves
     * architectural zero padding because the encodings do not exist. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #56, #4          /* CSV2 */
    cmp x10, #2                     /* FEAT_CSV2_2 and later */
    b.lo .Lprobe_scxtnum_entry_done
    mrs x11, s3_4_c13_c0_7          /* SCXTNUM_EL2 */
    str x11, [x9, #1856]
    mrs x11, s3_5_c13_c0_7          /* SCXTNUM_EL12 */
    str x11, [x9, #1864]
    mrs x11, s3_3_c13_c0_7          /* SCXTNUM_EL0 */
    str x11, [x9, #1872]
.Lprobe_scxtnum_entry_done:
    /* Sticky asynchronous tag-fault evidence at the same first instruction.
     * Absent or EL0-instructions-only memory tagging leaves architectural
     * zero padding because these encodings exist only with full MTE. */
    mrs x10, id_aa64pfr1_el1
    ubfx x10, x10, #8, #4           /* MTE */
    cmp x10, #2                     /* full MTE: FEAT_MTE2 and later */
    b.lo .Lprobe_tfsr_entry_done
    mrs x11, s3_4_c5_c6_0           /* TFSR_EL2 */
    str x11, [x9, #1840]
    mrs x11, s3_5_c5_c6_0           /* TFSR_EL12 */
    str x11, [x9, #1848]
    mrs x11, s3_0_c5_c6_1           /* TFSRE0_EL1 */
    str x11, [x9, #1880]
    /* RGSR/GCR are one per-processor generation-control file, not a
     * pair of host and non-host halves.  Record the generator seed and
     * policy inherited at the same first instruction. */
    mrs x11, rgsr_el1
    str x11, [x9, #1888]
    mrs x11, gcr_el1
    str x11, [x9, #1896]
.Lprobe_tfsr_entry_done:
    /* Activity-monitor user access at the same first instruction.  Only
     * ID_AA64PFR0.AMU encodings one and two admit AMUSERENR_EL0; absent or
     * reserved encodings leave architectural zero padding. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #44, #4          /* AMU */
    cmp x10, #1
    b.lo .Lprobe_amu_entry_done
    cmp x10, #2
    b.hi .Lprobe_amu_entry_done
    mrs x11, amuserenr_el0
    str x11, [x9, #1904]
.Lprobe_amu_entry_done:
    /* Hypervisor translation and auxiliary trap control at the same first
     * instruction.  HCR_EL2 is sampled above; these are the dormant machine
     * composition the master VM enable does not erase. */
    mrs x10, vtcr_el2
    str x10, [x9, #1080]
    mrs x10, vttbr_el2
    str x10, [x9, #1088]
    mrs x10, hstr_el2
    str x10, [x9, #1096]
    mrs x10, hacr_el2
    str x10, [x9, #1104]
    mrs x10, cntvoff_el2
    str x10, [x9, #1160]
    /* HPFAR_EL2 is unconditional aarch64 EL2 machine evidence; there is no
     * feature field for the encoding. */
    mrs x10, hpfar_el2
    str x10, [x9, #1752]
    /* HDBSS buffer ownership at the same first instruction.  Absence of
     * FEAT_HDBSS leaves architectural zero padding because the encodings do
     * not exist on smaller HAFDBS implementations. */
    mrs x10, id_aa64mmfr2_el1
    and x10, x10, #0xf            /* HAFDBS */
    cmp x10, #4
    b.ne .Lprobe_hdbss_entry_done
    mrs x11, s3_4_c2_c3_2         /* HDBSSBR_EL2 */
    str x11, [x9, #1824]
    mrs x11, s3_4_c2_c3_3         /* HDBSSPROD_EL2 */
    str x11, [x9, #1832]
.Lprobe_hdbss_entry_done:
    /* Virtual and physical processor identity at the same first
     * instruction.  VPIDR/VMPIDR must equal the physical MIDR/MPIDR pair,
     * not zero: that pair is their architectural reset handoff. */
    mrs x10, vpidr_el2
    str x10, [x9, #1696]
    mrs x10, vmpidr_el2
    str x10, [x9, #1704]
    mrs x10, midr_el1
    str x10, [x9, #1712]
    mrs x10, mpidr_el1
    str x10, [x9, #1720]
    /* RAS virtual error state at the same first instruction.  RAS absence
     * leaves zero padding because the encodings do not exist. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #28, #4          /* RAS */
    cbz x10, 13f
    mrs x11, s3_4_c12_c1_1          /* VDISR_EL2 */
    str x11, [x9, #1728]
    mrs x11, s3_4_c5_c2_3           /* VSESR_EL2 */
    str x11, [x9, #1736]
    /* DISR_EL1 is the physical deferred-error syndrome file, distinct from
     * the virtual error-injection pair above.  It is sampled only inside
     * the same RAS presence gate because the encoding does not exist where
     * the feature is absent. */
    mrs x11, disr_el1
    str x11, [x9, #2232]
13: /* VNCR_EL2 at the same first instruction.  FEAT_NV1 without NV2 has no
     * redirection-window base register, so its sample is zero padding too. */
    mrs x10, id_aa64mmfr2_el1
    ubfx x10, x10, #24, #4          /* NV */
    cmp x10, #2                     /* FEAT_NV2 */
    b.lo 14f
    mrs x11, s3_4_c2_c2_0           /* VNCR_EL2 */
    str x11, [x9, #1744]
14: /* HCRX_EL2 at the same first instruction.  Without FEAT_HCX the
     * register encoding does not exist and the evidence page keeps zero. */
    mrs x10, id_aa64mmfr1_el1
    ubfx x10, x10, #40, #4          /* HCX */
    cbz x10, 11f
    mrs x11, s3_4_c1_c2_2           /* HCRX_EL2 */
    str x11, [x9, #1688]
11: /* Fine-grained hypervisor trap policy at the same first instruction.
     * Absence of FGT, AMU or FGT2 leaves the evidence page's architectural
     * zero padding.  The numeric register encodings match the trampoline:
     * the assembler profile used for this image predates the feature
     * spellings even when the machine implements them. */
    mrs x10, id_aa64mmfr0_el1
    ubfx x10, x10, #56, #4          /* FGT */
    cbz x10, 12f
    mrs x11, s3_4_c1_c1_4           /* HFGRTR_EL2 */
    str x11, [x9, #1600]
    mrs x11, s3_4_c1_c1_5           /* HFGWTR_EL2 */
    str x11, [x9, #1608]
    mrs x11, s3_4_c1_c1_6           /* HFGITR_EL2 */
    str x11, [x9, #1616]
    mrs x11, s3_4_c3_c1_4           /* HDFGRTR_EL2 */
    str x11, [x9, #1624]
    mrs x11, s3_4_c3_c1_5           /* HDFGWTR_EL2 */
    str x11, [x9, #1632]
    mrs x11, id_aa64pfr0_el1
    ubfx x11, x11, #44, #4          /* AMU */
    cbz x11, 10f
    mrs x11, s3_4_c3_c1_6           /* HAFGRTR_EL2 */
    str x11, [x9, #1640]
10: cmp x10, #2                     /* FEAT_FGT2 */
    b.lo 12f
    mrs x11, s3_4_c3_c1_2           /* HFGRTR2_EL2 */
    str x11, [x9, #1648]
    mrs x11, s3_4_c3_c1_3           /* HFGWTR2_EL2 */
    str x11, [x9, #1656]
    mrs x11, s3_4_c3_c1_7           /* HFGITR2_EL2 */
    str x11, [x9, #1664]
    mrs x11, s3_4_c3_c1_0           /* HDFGRTR2_EL2 */
    str x11, [x9, #1672]
    mrs x11, s3_4_c3_c1_1           /* HDFGWTR2_EL2 */
    str x11, [x9, #1680]
12: /* GIC virtual CPU-interface composition at the same first instruction.
     * The copied trampoline has already restored ICC_SRE_EL2's interface
     * enable, so these reads do not manufacture policy.  Width fields are
     * stored as decoded machine evidence: one through sixteen list registers
     * and five through seven preemption bits.  Every implemented list
     * register and every implemented group-zero/group-one active-priority
     * word is OR-reduced rather than collapsed by a fixed-width sample.  HCR
     * is stored raw because its EOIcount is machine-maintained completion
     * state; the architecture predicate masks exactly that machine lane. */
    mrs x10, ich_vtr_el2
    and x11, x10, #0x1f
    add x11, x11, #1
    str x11, [x9, #1432]            /* list-register count */
    ubfx x12, x10, #26, #3
    add x12, x12, #1
    str x12, [x9, #1440]            /* preemption-bit count */
    mrs x10, ich_hcr_el2
    str x10, [x9, #1448]
    mrs x10, ich_vmcr_el2
    str x10, [x9, #1456]
    mov x14, xzr
    mrs x10, ich_lr0_el2
    orr x14, x14, x10
    cmp x11, #2
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr1_el2
    orr x14, x14, x10
    cmp x11, #3
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr2_el2
    orr x14, x14, x10
    cmp x11, #4
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr3_el2
    orr x14, x14, x10
    cmp x11, #5
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr4_el2
    orr x14, x14, x10
    cmp x11, #6
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr5_el2
    orr x14, x14, x10
    cmp x11, #7
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr6_el2
    orr x14, x14, x10
    cmp x11, #8
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr7_el2
    orr x14, x14, x10
    cmp x11, #9
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr8_el2
    orr x14, x14, x10
    cmp x11, #10
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr9_el2
    orr x14, x14, x10
    cmp x11, #11
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr10_el2
    orr x14, x14, x10
    cmp x11, #12
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr11_el2
    orr x14, x14, x10
    cmp x11, #13
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr12_el2
    orr x14, x14, x10
    cmp x11, #14
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr13_el2
    orr x14, x14, x10
    cmp x11, #15
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr14_el2
    orr x14, x14, x10
    cmp x11, #16
    b.lt .Lentry_virtual_lists_done
    mrs x10, ich_lr15_el2
    orr x14, x14, x10
.Lentry_virtual_lists_done:
    str x14, [x9, #1464]
    mov x13, #1                     /* five preemption bits */
    cmp x12, #6
    b.ne .Lentry_virtual_width_done
    mov x13, #2
.Lentry_virtual_width_done:
    cmp x12, #7
    b.ne .Lentry_virtual_active_start
    mov x13, #4
.Lentry_virtual_active_start:
    mov x15, xzr
    mrs x10, ich_ap0r0_el2
    orr x15, x15, x10
    mrs x10, ich_ap1r0_el2
    orr x15, x15, x10
    cmp x13, #2
    b.lt .Lentry_virtual_active_done
    mrs x10, ich_ap0r1_el2
    orr x15, x15, x10
    mrs x10, ich_ap1r1_el2
    orr x15, x15, x10
    cmp x13, #4
    b.lt .Lentry_virtual_active_done
    mrs x10, ich_ap0r2_el2
    orr x15, x15, x10
    mrs x10, ich_ap1r2_el2
    orr x15, x15, x10
    mrs x10, ich_ap0r3_el2
    orr x15, x15, x10
    mrs x10, ich_ap1r3_el2
    orr x15, x15, x10
.Lentry_virtual_active_done:
    str x15, [x9, #1472]
    /* GIC physical CPU-interface control at the same first instruction.
     * The copied trampoline has already erased the file, so these reads do
     * not manufacture policy.  ICC_CTLR_EL1 is stored raw because its
     * PRIbits/IDbits/SEIS/A3V lanes are machine capability evidence; the
     * architecture predicate masks exactly those lanes.  Every implemented
     * ICC_AP0Rn/ICC_AP1Rn
     * active-priority word of both groups is OR-reduced using the width
     * decoded from the same register: four or five priority bits implement
     * only bank zero, six adds bank one and seven or eight implement all
     * four. */
    mrs x10, icc_igrpen0_el1
    str x10, [x9, #1480]
    mrs x10, icc_igrpen1_el1
    str x10, [x9, #1488]
    mrs x10, icc_pmr_el1
    str x10, [x9, #1496]
    mrs x10, icc_bpr0_el1
    str x10, [x9, #1504]
    mrs x10, icc_bpr1_el1
    str x10, [x9, #1512]
    mrs x10, icc_ctlr_el1
    str x10, [x9, #1520]
    ubfx x12, x10, #8, #3
    add x12, x12, #1               /* implemented priority bits */
    mov x15, xzr
    mrs x10, icc_ap0r0_el1
    orr x15, x15, x10
    mrs x10, icc_ap1r0_el1
    orr x15, x15, x10
    cmp x12, #6
    b.lt .Lentry_physical_active_done
    mrs x10, icc_ap0r1_el1
    orr x15, x15, x10
    mrs x10, icc_ap1r1_el1
    orr x15, x15, x10
    cmp x12, #7
    b.lt .Lentry_physical_active_done
    mrs x10, icc_ap0r2_el1
    orr x15, x15, x10
    mrs x10, icc_ap1r2_el1
    orr x15, x15, x10
    mrs x10, icc_ap0r3_el1
    orr x15, x15, x10
    mrs x10, icc_ap1r3_el1
    orr x15, x15, x10
.Lentry_physical_active_done:
    str x15, [x9, #1528]
    /* Host stage-one translation composition at the same first instruction.
     * The old kernel necessarily ran with nonzero MAIR/TCR/TTBR0 state, so a
     * zero entry sample is positive evidence that the trampoline removed the
     * dormant tuple rather than observing reset state.  TTBR1_EL2 is read by
     * its architectural VHE encoding for the same toolchain reason as the
     * trampoline's write. */
    mrs x10, ttbr0_el2
    str x10, [x9, #1168]
    mrs x10, s3_4_c2_c0_1           /* TTBR1_EL2 */
    str x10, [x9, #1176]
    mrs x10, tcr_el2
    str x10, [x9, #1184]
    mrs x10, mair_el2
    str x10, [x9, #1192]
    /* AMAIR_EL2 is the mandatory auxiliary memory-attribute half of the
     * same host tuple. */
    mrs x10, amair_el2
    str x10, [x9, #1760]
    /* The dormant non-host system-control and stage-one tuple at the same
     * first instruction.  Its samples use EL12 aliases because VHE redirects
     * the plain EL1 encodings to the live host bank. */
    mrs x10, s3_5_c1_c0_0           /* SCTLR_EL12 */
    str x10, [x9, #2088]
    mrs x10, s3_5_c2_c0_0           /* TTBR0_EL12 */
    str x10, [x9, #2016]
    mrs x10, s3_5_c2_c0_1           /* TTBR1_EL12 */
    str x10, [x9, #2024]
    mrs x10, s3_5_c2_c0_2           /* TCR_EL12 */
    str x10, [x9, #2032]
    mrs x10, s3_5_c10_c2_0          /* MAIR_EL12 */
    str x10, [x9, #2040]
    mrs x10, s3_5_c10_c3_0          /* AMAIR_EL12 */
    str x10, [x9, #2048]
    /* Optional extended translation composition at the same first
     * instruction.  Each register is read only when its own MMFR3 feature is
     * enumerated; absent mechanisms leave the zero padding already in the
     * evidence page. */
    mrs x10, id_aa64mmfr3_el1
    and x11, x10, #0xf              /* TCR2 */
    cmp x11, #1
    b.ne 23f
    mrs x11, s3_4_c2_c0_3           /* TCR2_EL2 */
    str x11, [x9, #1200]
    mrs x11, s3_5_c2_c0_3           /* TCR2_EL12 */
    str x11, [x9, #2056]
23: ubfx x11, x10, #8, #4           /* S1PIE */
    cmp x11, #1
    b.ne 24f
    mrs x11, s3_4_c10_c2_3          /* PIR_EL2 */
    str x11, [x9, #1208]
    mrs x11, s3_4_c10_c2_2          /* PIRE0_EL2 */
    str x11, [x9, #1216]
    mrs x11, s3_5_c10_c2_3          /* PIR_EL12 */
    str x11, [x9, #2064]
    mrs x11, s3_5_c10_c2_2          /* PIRE0_EL12 */
    str x11, [x9, #2072]
24: ubfx x11, x10, #12, #4          /* S2PIE */
    cmp x11, #1
    b.ne .Lprobe_s2pir_entry_done
    mrs x11, s3_4_c10_c2_5          /* S2PIR_EL2 */
    str x11, [x9, #1816]
.Lprobe_s2pir_entry_done:
    ubfx x11, x10, #20, #4          /* S2POE */
    cmp x11, #1
    b.ne .Lprobe_s2por_entry_done
    mrs x11, s3_0_c10_c2_5          /* S2POR_EL1 */
    str x11, [x9, #2128]
.Lprobe_s2por_entry_done:
    ubfx x11, x10, #16, #4          /* S1POE */
    cmp x11, #1
    b.ne 25f
    mrs x11, s3_4_c10_c2_4          /* POR_EL2 */
    str x11, [x9, #1224]
    mrs x11, s3_3_c10_c2_4          /* POR_EL0 */
    str x11, [x9, #1232]
    mrs x11, s3_5_c10_c2_4          /* POR_EL12 */
    str x11, [x9, #2080]
25: /* Extended memory-attribute composition at the same first instruction,
     * gated on the same MMFR3 word's AIE field independently of the
     * permission-overlay gate above. */
    ubfx x11, x10, #24, #4          /* AIE */
    cmp x11, #1
    b.ne .Lprobe_aie_entry_done
    mrs x11, s3_4_c10_c1_1          /* MAIR2_EL2 */
    str x11, [x9, #2096]
    mrs x11, s3_4_c10_c3_1          /* AMAIR2_EL2 */
    str x11, [x9, #2104]
    mrs x11, s3_5_c10_c2_1          /* MAIR2_EL12 */
    str x11, [x9, #2112]
    mrs x11, s3_5_c10_c3_1          /* AMAIR2_EL12 */
    str x11, [x9, #2120]
.Lprobe_aie_entry_done:
    /* Extended system-control state at the same first instruction, gated on
     * the same MMFR3 word's SCTLRX field independently of the attribute
     * gate above.  The samples are the live host word and the dormant
     * non-host half reached through its EL12 alias; absence of FEAT_SCTLR2
     * leaves architectural zero padding because the encodings do not exist. */
    ubfx x11, x10, #4, #4           /* SCTLRX */
    cmp x11, #1
    b.ne .Lprobe_sctlr2_entry_done
    mrs x11, s3_4_c1_c0_3           /* SCTLR2_EL2 */
    str x11, [x9, #2504]
    mrs x11, s3_5_c1_c0_3           /* SCTLR2_EL12: dormant non-host control */
    str x11, [x9, #2512]
.Lprobe_sctlr2_entry_done:
    /* Statistical-profiling composition at the same first instruction.  The
     * samples are conditional on PMSVer because the register encodings do not
     * exist at all without FEAT_SPE. */
    mrs x10, id_aa64dfr0_el1
    ubfx x11, x10, #32, #4
    cbz x11, 26f
    mrs x11, s3_4_c9_c9_0           /* PMSCR_EL2 */
    str x11, [x9, #1240]
    mrs x11, s3_5_c9_c9_0           /* PMSCR_EL12: dormant non-host control */
    str x11, [x9, #2496]
    mrs x11, s3_0_c9_c9_2           /* PMSICR_EL1 */
    str x11, [x9, #1248]
    mrs x11, s3_0_c9_c9_3           /* PMSIRR_EL1 */
    str x11, [x9, #1256]
    mrs x11, s3_0_c9_c9_4           /* PMSFCR_EL1 */
    str x11, [x9, #1264]
    mrs x11, s3_0_c9_c9_5           /* PMSEVFR_EL1 */
    str x11, [x9, #1272]
    mrs x11, s3_0_c9_c9_6           /* PMSLATFR_EL1 */
    str x11, [x9, #1280]
    mrs x10, s3_0_c9_c9_7           /* PMSIDR_EL1 */
    tbz x10, #26, 27f               /* EFT */
    mrs x11, s3_0_c9_c9_1           /* PMSNEVFR_EL1 */
    str x11, [x9, #1288]
27: tbz x10, #7, 28f                /* FDS */
    mrs x11, s3_0_c9_c10_4          /* PMSDSFR_EL1 */
    str x11, [x9, #1296]
28: mrs x11, s3_0_c9_c10_0          /* PMBLIMITR_EL1 */
    str x11, [x9, #1304]
    mrs x11, s3_0_c9_c10_1          /* PMBPTR_EL1 */
    str x11, [x9, #1312]
    mrs x11, s3_0_c9_c10_3          /* PMBSR_EL1 */
    str x11, [x9, #1320]
26: /* Branch-record control at the same first instruction.  BRBE absence
     * leaves zero padding; the normalized evidence word is one whenever any
     * architectural BRBE train is enumerated. */
    mrs x10, id_aa64dfr0_el1
    ubfx x11, x10, #52, #4          /* BRBE */
    cbz x11, 29f
    mov x11, #1
    str x11, [x9, #1360]
    mrs x11, s2_4_c9_c0_0           /* BRBCR_EL2 */
    str x11, [x9, #1328]
    mrs x11, s2_5_c9_c0_0           /* BRBCR_EL12 */
    str x11, [x9, #1336]
    mrs x11, s2_1_c9_c0_1           /* BRBFCR_EL1 */
    str x11, [x9, #1344]
    mrs x11, s2_1_c9_c0_2           /* BRBTS_EL1 */
    str x11, [x9, #1352]
29: /* Live host and dormant non-host trace-filter controls at the same first
     * instruction.  Absence of FEAT_TRF leaves architectural zero padding
     * because the encodings do not exist. */
    mrs x10, id_aa64dfr0_el1
    ubfx x10, x10, #40, #4          /* TraceFilt */
    cbz x10, .Lprobe_trfcr_entry_done
    mrs x11, s3_4_c1_c2_1           /* TRFCR_EL2 */
    str x11, [x9, #1800]
    mrs x11, s3_5_c1_c2_1           /* TRFCR_EL12 */
    str x11, [x9, #1808]
.Lprobe_trfcr_entry_done:
    /* Trace-buffer ownership at the same first instruction.  TRBMPAM is
     * feature-dependent even inside TRBE and remains zero padding where
     * TRBIDR.MPAM is zero. */
    mrs x10, id_aa64dfr0_el1
    ubfx x11, x10, #44, #4          /* TraceBuffer */
    cbz x11, 91f
    mov x11, #1
    str x11, [x9, #1424]
    mrs x11, s3_0_c9_c11_0          /* TRBLIMITR_EL1 */
    str x11, [x9, #1368]
    mrs x11, s3_0_c9_c11_1          /* TRBPTR_EL1 */
    str x11, [x9, #1376]
    mrs x11, s3_0_c9_c11_2          /* TRBBASER_EL1 */
    str x11, [x9, #1384]
    mrs x11, s3_0_c9_c11_3          /* TRBSR_EL1 */
    str x11, [x9, #1392]
    mrs x11, s3_0_c9_c11_4          /* TRBMAR_EL1 */
    str x11, [x9, #1400]
    mrs x11, s3_0_c9_c11_6          /* TRBTRG_EL1 */
    str x11, [x9, #1408]
    mrs x11, s3_0_c9_c11_7          /* TRBIDR_EL1 */
    ubfx x11, x11, #12, #4          /* MPAM */
    cbz x11, 91f
    mrs x11, s3_0_c9_c11_5          /* TRBMPAM_EL1 */
    str x11, [x9, #1416]
91: /* Active PMUv3 state at the same first instruction.  The normalized
     * evidence word is one exactly for the architected versions whose base
     * register contract the probe writes; absent or implementation-defined
     * mechanisms leave zero padding. */
    mrs x10, id_aa64dfr0_el1
    ubfx x10, x10, #8, #4           /* PMUVer */
    mov x11, #0x3f2                 /* versions 1 and 4 through 9 */
    lsr x11, x11, x10
    and x11, x11, #1
    str x11, [x9, #1152]
    cbz x11, 22f
    mrs x10, pmcr_el0
    str x10, [x9, #1112]
    mrs x10, pmcntenset_el0
    str x10, [x9, #1120]
    mrs x10, pmintenset_el1
    str x10, [x9, #1128]
    mrs x10, pmovsclr_el0
    str x10, [x9, #1136]
    mrs x10, pmuserenr_el0
    str x10, [x9, #1144]
22: /* Hardware-debug state at the same first instruction.  Count fields are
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
    /* The exception vectors the entered kernel inherited.  They are
     * recorded before this image installs any trap composition of its own;
     * the second sample is the dormant non-host register through its EL12
     * alias because VHE redirects the plain EL1 encoding. */
    mrs x10, vbar_el2
    str x10, [x9, #1016]
    mrs x10, s3_5_c12_c0_0       /* VBAR_EL12 */
    str x10, [x9, #2008]
    /* Banked exception state at the same first instruction.  The branch
     * handoff has no live frame, so every saved status, link, syndrome and
     * fault-address word is residue rather than state the replacement kernel
     * owns.  The dormant half is read through the EL12 aliases because VHE
     * redirects the plain EL1 encodings to the live host bank. */
    mrs x10, spsr_el2
    str x10, [x9, #2136]
    mrs x10, elr_el2
    str x10, [x9, #2144]
    mrs x10, esr_el2
    str x10, [x9, #2152]
    mrs x10, far_el2
    str x10, [x9, #2160]
    mrs x10, s3_5_c4_c0_0        /* SPSR_EL12 */
    str x10, [x9, #2168]
    mrs x10, s3_5_c4_c0_1        /* ELR_EL12 */
    str x10, [x9, #2176]
    mrs x10, s3_5_c5_c2_0        /* ESR_EL12 */
    str x10, [x9, #2184]
    mrs x10, s3_5_c6_c0_0        /* FAR_EL12 */
    str x10, [x9, #2192]
    /* Auxiliary fault status at the same first instruction.  Its contents
     * are implementation-defined syndrome, but the live and dormant words
     * are still exception-bank evidence rather than initial state. */
    mrs x10, afsr0_el2
    str x10, [x9, #2200]
    mrs x10, afsr1_el2
    str x10, [x9, #2208]
    mrs x10, s3_5_c5_c1_0        /* AFSR0_EL12 */
    str x10, [x9, #2216]
    mrs x10, s3_5_c5_c1_1        /* AFSR1_EL12 */
    str x10, [x9, #2224]
    /* Counter access/event-stream control inherited at the same first
     * instruction, before this kernel publishes a time or counter grant.
     * CNTHCTL_EL2 is the live control in the EL2&0 host regime; the
     * architectural non-host CNTKCTL_EL1 register, reached at EL2 through
     * its EL12 alias, is the dormant half of the same residue. */
    mrs x10, cnthctl_el2
    str x10, [x9, #1024]
    mrs x10, s3_5_c14_c1_0      /* CNTKCTL_EL12 */
    str x10, [x9, #1032]
    /* Memory partitioning and monitoring at the same first instruction.
     * Index 297 is EL3 evidence for MPAMEN ownership, 298 the MPAM 2
     * extension field, 299-304 the bandwidth-control file and 305-308 the
     * MPAM 2 control/virtual-identifier file.  Legacy MPAMVPM evidence
     * remains 286-296. */
    mrs x10, id_aa64pfr0_el1
    ubfx x12, x10, #12, #4          /* EL3 */
    cmp x12, #0
    cset x12, ne
    str x12, [x9, #2376]
    ubfx x10, x10, #40, #4          /* legacy MPAM major */
    mrs x11, id_aa64pfr1_el1
    ubfx x12, x11, #16, #4          /* legacy MPAM minor */
    orr x10, x10, x12
    mrs x14, id_aa64pfr2_el1
    ubfx x14, x14, #28, #4          /* FEAT_MPAMv2 */
    str x14, [x9, #2384]
    orr x10, x10, x14
    cbz x10, .Lprobe_mpam_entry_done
    mov x12, #1
    str x12, [x9, #2240]
    mrs x13, s3_0_c10_c4_4          /* MPAMIDR_EL1 */
    str x13, [x9, #2248]
    mrs x12, s3_0_c10_c5_1          /* MPAM0_EL1 */
    str x12, [x9, #2256]
    mrs x12, s3_4_c10_c5_0          /* MPAM2_EL2 */
    str x12, [x9, #2264]
    mrs x12, s3_5_c10_c5_0          /* MPAM1_EL12 */
    str x12, [x9, #2272]
    ubfx x12, x11, #24, #4          /* SME */
    cbz x12, .Lprobe_mpam_sm_entry_done
    mrs x12, s3_0_c10_c5_3          /* MPAMSM_EL1 */
    str x12, [x9, #2280]
.Lprobe_mpam_sm_entry_done:
    cbz x14, .Lprobe_mpam_ctl_entry_done
    mrs x12, s3_4_c10_c5_2          /* MPAMCTL_EL2 */
    str x12, [x9, #2440]
    mrs x12, s3_5_c10_c5_2          /* MPAMCTL_EL12 */
    str x12, [x9, #2448]
.Lprobe_mpam_ctl_entry_done:
    ubfx x12, x13, #17, #1          /* MPAMIDR.HAS_HCR */
    cbz x12, .Lprobe_mpam_bandwidth_entry
    mrs x12, s3_4_c10_c4_0          /* MPAMHCR_EL2 */
    str x12, [x9, #2288]
    cbz x14, .Lprobe_mpam_legacy_hcr_entry
    mrs x12, s3_4_c10_c7_0          /* MPAMVIDCR_EL2 */
    str x12, [x9, #2456]
    mrs x12, s3_4_c10_c7_1          /* MPAMVIDSR_EL2 */
    str x12, [x9, #2464]
    b .Lprobe_mpam_bandwidth_entry
.Lprobe_mpam_legacy_hcr_entry:
    mrs x12, s3_4_c10_c4_1          /* MPAMVPMV_EL2 */
    str x12, [x9, #2296]
    ubfx x12, x13, #18, #3          /* MPAMIDR.VPMR_MAX */
    add x12, x12, #1
    str x12, [x9, #2304]
    cmp x12, #1
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_0
    str x10, [x9, #2312]
    cmp x12, #2
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_1
    str x10, [x9, #2320]
    cmp x12, #3
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_2
    str x10, [x9, #2328]
    cmp x12, #4
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_3
    str x10, [x9, #2336]
    cmp x12, #5
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_4
    str x10, [x9, #2344]
    cmp x12, #6
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_5
    str x10, [x9, #2352]
    cmp x12, #7
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_6
    str x10, [x9, #2360]
    cmp x12, #8
    b.lt .Lprobe_mpam_bandwidth_entry
    mrs x10, s3_4_c10_c6_7
    str x10, [x9, #2368]
.Lprobe_mpam_bandwidth_entry:
    ubfx x12, x13, #56, #1          /* MPAMIDR.HAS_BW_CTRL */
    cbz x12, .Lprobe_mpam_entry_done
    mrs x12, s3_0_c10_c4_5          /* MPAMBWIDR_EL1 */
    str x12, [x9, #2392]
    mrs x12, s3_0_c10_c5_5          /* MPAMBW0_EL1 */
    str x12, [x9, #2400]
    mrs x12, s3_4_c10_c5_4          /* MPAMBW2_EL2 */
    str x12, [x9, #2408]
    mrs x12, s3_5_c10_c5_4          /* MPAMBW1_EL12 */
    str x12, [x9, #2416]
    ubfx x12, x11, #24, #4          /* SME */
    cbz x12, .Lprobe_mpam_bwsm_entry_done
    mrs x12, s3_0_c10_c5_7          /* MPAMBWSM_EL1 */
    str x12, [x9, #2424]
.Lprobe_mpam_bwsm_entry_done:
    ubfx x12, x13, #17, #1          /* HAS_HCR gates MPAMBWCAP */
    cbz x12, .Lprobe_mpam_entry_done
    mrs x12, s3_4_c10_c5_6          /* MPAMBWCAP_EL2 */
    str x12, [x9, #2432]
.Lprobe_mpam_entry_done:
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
    /* Poison the MPAM selection, control, virtualization and bandwidth
     * surfaces.  Control-bit shapes differ between MPAM 0/1 and MPAM 2;
     * writes to bits reserved in the other train are ignored, while the
     * train-specific positive bits still prove the trampoline's erasure. */
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #40, #4
    mrs x13, id_aa64pfr1_el1
    ubfx x12, x13, #16, #4
    orr x10, x10, x12
    mrs x16, id_aa64pfr2_el1
    ubfx x16, x16, #28, #4          /* FEAT_MPAMv2 */
    orr x10, x10, x16
    cbz x10, .Lprobe_old_mpam_done
    mrs x11, s3_0_c10_c4_4          /* MPAMIDR_EL1 */
    and x15, x11, #0xffff           /* PARTID_MAX */
    cmp x15, #1
    cset x15, hs
    mov x14, xzr
    cbz x15, .Lprobe_old_mpam_partid_done
    orr x14, x14, #1
.Lprobe_old_mpam_partid_done:
    ubfx x12, x11, #32, #16         /* PMG maximum in either IDR layout */
    cbz x12, .Lprobe_old_mpam_pmg_done
    orr x14, x14, #(1 << 32)
.Lprobe_old_mpam_pmg_done:
    msr s3_0_c10_c5_1, x14          /* MPAM0_EL1 */
    mov x12, x14
    orr x12, x12, #(1 << 63)
    orr x12, x12, #(3 << 48)
    msr s3_4_c10_c5_0, x12          /* MPAM2_EL2 */
    msr s3_5_c10_c5_0, x12          /* MPAM1_EL12 */
    ubfx x12, x13, #24, #4          /* SME */
    cbz x12, .Lprobe_old_mpam_sm_done
    mov x10, x14
    orr x10, x10, #(1 << 16)        /* legacy PARTID_D; ignored by MPAM 2 */
    orr x10, x10, #(1 << 40)        /* legacy PMG_D; ignored by MPAM 2 */
    msr s3_0_c10_c5_3, x10          /* MPAMSM_EL1 */
.Lprobe_old_mpam_sm_done:
    cbz x16, .Lprobe_old_mpam_legacy_control
    mov x12, #(1 << 63)
    orr x12, x12, #(1 << 58)        /* nTIDR */
    orr x12, x12, #(15 << 48)       /* active-low MPAM trap grants */
    msr s3_4_c10_c5_2, x12          /* MPAMCTL_EL2 */
    msr s3_5_c10_c5_2, x12          /* MPAMCTL_EL12 */
    ubfx x12, x11, #17, #1          /* HAS_HCR */
    cbz x12, .Lprobe_old_mpam_bandwidth
    mov x12, #(1 << 12)
    msr s3_4_c10_c7_0, x12          /* MPAMVIDCR_EL2 */
    mov x12, #0x82
    msr s3_4_c10_c7_1, x12          /* MPAMVIDSR_EL2 */
    mov x12, #0x30                  /* SMVMMEN | SMVPMEN */
    orr x12, x12, #0xc              /* VMMEN | VPMEN */
    msr s3_4_c10_c4_0, x12          /* MPAMHCR_EL2 */
    b .Lprobe_old_mpam_bandwidth
.Lprobe_old_mpam_legacy_control:
    ubfx x12, x11, #17, #1          /* MPAMIDR.HAS_HCR */
    cbz x12, .Lprobe_old_mpam_bandwidth
    mov x14, #(1 << 31)             /* TRAP_MPAMIDR_EL1 */
    orr x14, x14, #3                /* EL1_VPMEN | EL0_VPMEN */
    msr s3_4_c10_c4_0, x14          /* MPAMHCR_EL2 */
    mov x14, #1
    msr s3_4_c10_c4_1, x14          /* MPAMVPMV_EL2 */
    ubfx x12, x11, #18, #3
    add x12, x12, #1
    cmp x12, #1
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_0, x15
    cmp x12, #2
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_1, x15
    cmp x12, #3
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_2, x15
    cmp x12, #4
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_3, x15
    cmp x12, #5
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_4, x15
    cmp x12, #6
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_5, x15
    cmp x12, #7
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_6, x15
    cmp x12, #8
    b.lt .Lprobe_old_mpam_bandwidth
    msr s3_4_c10_c6_7, x15
.Lprobe_old_mpam_bandwidth:
    ubfx x12, x11, #56, #1          /* HAS_BW_CTRL */
    cbz x12, .Lprobe_old_mpam_done
    mov x12, #1
    movk x12, #0xe000, lsl #48      /* scaling/enable/hard-limit plus MAX one */
    msr s3_0_c10_c5_5, x12          /* MPAMBW0_EL1 */
    orr x10, x12, #(15 << 49)       /* active-low bandwidth trap grants */
    msr s3_4_c10_c5_4, x10          /* MPAMBW2_EL2 */
    msr s3_5_c10_c5_4, x12          /* MPAMBW1_EL12 */
    ubfx x10, x13, #24, #4          /* SME */
    cbz x10, .Lprobe_old_mpam_bwsm_done
    msr s3_0_c10_c5_7, x12          /* MPAMBWSM_EL1 */
.Lprobe_old_mpam_bwsm_done:
    ubfx x10, x11, #17, #1          /* HAS_HCR gates MPAMBWCAP */
    cbz x10, .Lprobe_old_mpam_done
    msr s3_4_c10_c5_6, x12          /* MPAMBWCAP_EL2 */
.Lprobe_old_mpam_done:
    /* Give the old kernel the section 6.7 state it owns so the probe proves
     * the reserved trampoline clears it before entry. */
    msr pan, #1
    mrs x10, id_aa64mmfr2_el1
    ubfx x10, x10, #4, #4         /* UAO */
    cbz x10, .Lprobe_old_uao_absent
    msr uao, #1
.Lprobe_old_uao_absent:
    mrs x10, id_aa64pfr0_el1
    ubfx x10, x10, #48, #4        /* DIT */
    cbz x10, .Lprobe_old_dit_absent
    msr dit, #1
.Lprobe_old_dit_absent:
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

/* x0 = OR reduction of the x10 bytes at x11.  This is probe evidence
 * reduction only: it has no kernel allocation, stack or data dependency. */
.balign 16
probe_reduce_bytes:
    bti c
    mov x0, xzr
    mov x1, xzr
1:  cmp x1, x10
    b.hs 2f
    ldrb w2, [x11, x1]
    orr x0, x0, x2
    add x1, x1, #1
    b 1b
2:  ret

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
    /* Positive guarded-control-stack control and pointer residue.  The
     * dormant control bank is inactive while this host scalar wrapper runs,
     * so arming its exception-lock bit cannot make the probe itself use
     * control-stack execution.  The probe never opens GCS execution here, so no
     * cursor can be consumed in the few scalar instructions before the
     * trampoline; their aligned nonzero values prove the copied page erased
     * dormant memory identity rather than observing reset state.  A machine
     * without FEAT_GCS leaves architectural zero padding because the register
     * encodings do not exist. */
    mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #44, #4          /* GCS */
    cbz x15, 2f
    mov x14, #(1 << 6)              /* dormant exception-lock control residue */
    msr s3_5_c2_c5_0, x14           /* GCSCR_EL12 */
    mov x15, #0x5150                /* nonzero and eight-byte aligned */
    msr s3_4_c2_c5_1, x15           /* GCSPR_EL2 */
    msr s3_5_c2_c5_1, x15           /* GCSPR_EL12: dormant non-host state */
    msr s3_3_c2_c5_1, x15           /* GCSPR_EL0 */
    isb
2:  /* Positive thread-identity residue.  These words are never dereferenced
     * by the scalar wrapper, so their exact nonzero values prove the copied
     * page erased memory-naming state rather than inheriting a reset value.
     * Thread-identity registers are not part of VHE redirection: TPIDR_EL1
     * is the live host kernel word and TPIDR_EL2 the hypervisor word. */
    mov x15, #0x5350
    msr tpidr_el2, x15
    msr tpidr_el1, x15
    msr tpidr_el0, x15
    msr tpidrro_el0, x15
    mrs x14, id_aa64pfr1_el1
    ubfx x14, x14, #24, #4          /* SME */
    cbz x14, 5f
    msr tpidr2_el0, x15
5:  mov x15, #0x5351
    msr contextidr_el2, x15
    msr s3_5_c13_c0_1, x15          /* CONTEXTIDR_EL12 */
    /* Positive software-context-number residue where FEAT_CSV2_2 or later
     * exists.  The scalar wrapper does not rely on prediction isolation in
     * the few instructions before the trampoline; the exact nonzero entry
     * samples prove the copied page erased all three halves of the file. */
    mrs x15, id_aa64pfr0_el1
    ubfx x15, x15, #56, #4          /* CSV2 */
    cmp x15, #2                     /* FEAT_CSV2_2 and later */
    b.lo .Lprobe_scxtnum_poison_done
    mov x14, #0x5352
    msr s3_4_c13_c0_7, x14          /* SCXTNUM_EL2 */
    msr s3_5_c13_c0_7, x14          /* SCXTNUM_EL12 */
    msr s3_3_c13_c0_7, x14          /* SCXTNUM_EL0 */
.Lprobe_scxtnum_poison_done:
    /* Positive sticky asynchronous tag-fault evidence where full memory
     * tagging exists: both sticky bits in the live host, dormant non-host
     * and stopped-user files. */
    mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #8, #4           /* MTE */
    cmp x15, #2                     /* full MTE: FEAT_MTE2 and later */
    b.lo .Lprobe_tfsr_poison_done
    mov x14, #3
    msr s3_4_c5_c6_0, x14           /* TFSR_EL2 */
    msr s3_5_c5_c6_0, x14           /* TFSR_EL12 */
    msr s3_0_c5_c6_1, x14           /* TFSRE0_EL1 */
    /* Positive generator residue in the per-processor seed/policy file:
     * a nonzero seed plus nonzero exclusion and random-selection policy of
     * the replaced kernel. */
    mov x14, #0x5151
    msr rgsr_el1, x14
    mov x14, #0xff
    movk x14, #1, lsl #16
    msr gcr_el1, x14
.Lprobe_tfsr_poison_done:
    /* Positive activity-monitor user grant where the architectural counter
     * implementation exists.  Counter operation itself remains untouched:
     * the residue under test is only the replaced kernel's user access
     * policy. */
    mrs x15, id_aa64pfr0_el1
    ubfx x15, x15, #44, #4          /* AMU */
    cmp x15, #1
    b.lo .Lprobe_amu_poison_done
    cmp x15, #2
    b.hi .Lprobe_amu_poison_done
    mov x14, #1
    msr amuserenr_el0, x14
.Lprobe_amu_poison_done:
    isb
    /* Positive hypervisor-control residue: a nonzero stage-two input/control
     * word, root/VMID and baseline trap controls.  HCR_EL2.VM is clear in
     * the few instructions before the trampoline, so these words cannot run
     * a guest here; their nonzero entry samples prove dormant machine
     * composition was removed rather than never present. */
    mov x14, #0x5151
    msr vtcr_el2, x14
    movk x14, #1, lsl #48
    msr vttbr_el2, x14
    mov x14, #0xfff
    msr hstr_el2, x14
    mov x14, #0x51
    msr hacr_el2, x14
    mov x14, #0x1234
    msr cntvoff_el2, x14
    mov x14, #0x1000
    msr hpfar_el2, x14
    /* Positive HDBSS residue where the feature exists: an aligned nonzero
     * ring base with minimum size and a nonzero producer index.  The exact
     * VTCR baseline in the entered machine closes the hardware tracker, so
     * the proof concerns erased memory ownership rather than live writes. */
    mrs x15, id_aa64mmfr2_el1
    and x15, x15, #0xf            /* HAFDBS */
    cmp x15, #4
    b.ne .Lprobe_hdbss_poison_done
    mov x14, #0x1000
    msr s3_4_c2_c3_2, x14         /* HDBSSBR_EL2 */
    mov x14, #1
    msr s3_4_c2_c3_3, x14         /* HDBSSPROD_EL2 */
.Lprobe_hdbss_poison_done:
    /* Positive virtual-identity residue: exact complements of the physical
     * identity pair cannot equal the architectural reset handoff on any
     * implementation. */
    mrs x14, midr_el1
    mvn x14, x14
    msr vpidr_el2, x14
    mrs x14, mpidr_el1
    mvn x14, x14
    msr vmpidr_el2, x14
    /* Positive dormant virtual-error residue where the architectural RAS
     * registers exist. */
    mrs x15, id_aa64pfr0_el1
    ubfx x15, x15, #28, #4          /* RAS */
    cbz x15, 16f
    mov x14, #0x5454
    msr s3_4_c12_c1_1, x14          /* VDISR_EL2 */
    msr s3_4_c5_c2_3, x14           /* VSESR_EL2 */
    /* DISR_EL1 is the physical deferred-error syndrome file.  Writing a
     * nonzero syndrome here does not create an error or lower-machine
     * execution; it proves whether the trampoline erased the host evidence
     * before entry. */
    msr disr_el1, x14
16: /* Positive nested-redirection memory-cursor residue where FEAT_NV2
     * exists.  The aligned value is nonzero after the architecture masks
     * VNCR's reserved low address bits. */
    mrs x15, id_aa64mmfr2_el1
    ubfx x15, x15, #24, #4          /* NV */
    cmp x15, #2                     /* FEAT_NV2 */
    b.lo 17f
    mov x14, #0x1000
    msr s3_4_c2_c2_0, x14           /* VNCR_EL2 */
17: /* Positive extended-hypervisor residue where FEAT_HCX exists.  The
     * remaining scalar wrapper does not execute at a lower exception level,
     * so the dormant enables cannot grant anything before the trampoline
     * erases the word. */
    mrs x15, id_aa64mmfr1_el1
    ubfx x15, x15, #40, #4          /* HCX */
    cbz x15, 14f
    mov x14, #0x5252
    msr s3_4_c1_c2_2, x14           /* HCRX_EL2 */
14: /* Positive fine-grained trap-control residue where the feature exists.
     * The scalar wrapper never executes at a lower exception level after
     * this point, so even fail-closed trap selections cannot affect the
     * remaining instructions; the copied trampoline must erase every
     * implemented word before entry. */
    mrs x15, id_aa64mmfr0_el1
    ubfx x15, x15, #56, #4          /* FGT */
    cbz x15, 15f
    mov x14, #0x5656
    msr s3_4_c1_c1_4, x14           /* HFGRTR_EL2 */
    msr s3_4_c1_c1_5, x14           /* HFGWTR_EL2 */
    msr s3_4_c1_c1_6, x14           /* HFGITR_EL2 */
    msr s3_4_c3_c1_4, x14           /* HDFGRTR_EL2 */
    msr s3_4_c3_c1_5, x14           /* HDFGWTR_EL2 */
    mrs x13, id_aa64pfr0_el1
    ubfx x13, x13, #44, #4          /* AMU */
    cbz x13, 13f
    msr s3_4_c3_c1_6, x14           /* HAFGRTR_EL2 */
13: cmp x15, #2                     /* FEAT_FGT2 */
    b.lo 15f
    msr s3_4_c3_c1_0, x14           /* HDFGRTR2_EL2 */
    msr s3_4_c3_c1_1, x14           /* HDFGWTR2_EL2 */
    msr s3_4_c3_c1_2, x14           /* HFGRTR2_EL2 */
    msr s3_4_c3_c1_3, x14           /* HFGWTR2_EL2 */
    msr s3_4_c3_c1_7, x14           /* HFGITR2_EL2 */
15: isb
    /* Positive virtual-interrupt residue.  HCR receives every writeable
     * maintenance/trap/enable control, VMCR enables both virtual groups and
     * carries a nonzero priority mask, every implemented list register holds
     * the same canonical pending software interrupt and every implemented
     * active-priority word is nonzero.  The HCR master enable is real here,
     * but no lower-exception-level vCPU runs in the remaining scalar wrapper
     * instructions, so no virtual machine consumes the file before the copied
     * trampoline dismantles it.  Widths come from ICH_VTR_EL2 exactly as in the
     * trampoline; an impossible width is left unpoisoned because such a
     * machine cannot execute the admitted virtual-GIC composition whose
     * boundary this probe proves. */
    mrs x15, icc_sre_el2
    orr x15, x15, #1
    msr icc_sre_el2, x15
    isb
    mov x14, #0x7cff
    msr ich_hcr_el2, x14
    mov x14, #3
    movk x14, #0xff00, lsl #16
    msr ich_vmcr_el2, x14
    isb
    mrs x15, ich_vtr_el2
    lsr x14, x15, #32
    cbnz x14, .Lprobe_virtual_poison_done
    tst x15, #0x7ffe0
    b.ne .Lprobe_virtual_poison_done
    and x12, x15, #0x1f
    cmp x12, #15
    b.hi .Lprobe_virtual_poison_done
    add x12, x12, #1
    ubfx x13, x15, #26, #3
    add x13, x13, #1
    cmp x13, #5
    b.lo .Lprobe_virtual_poison_done
    cmp x13, #7
    b.hi .Lprobe_virtual_poison_done
    ubfx x14, x15, #29, #3
    add x14, x14, #1
    cmp x14, #5
    b.lo .Lprobe_virtual_poison_done
    cmp x13, x14
    b.hi .Lprobe_virtual_poison_done
    ubfx x14, x15, #23, #3
    cmp x14, #2
    b.hi .Lprobe_virtual_poison_done
    mov x14, #0x20                  /* virtual PPI 32 */
    movk x14, #0x4080, lsl #48      /* priority 0x80, pending state */
    msr ich_lr0_el2, x14
    cmp x12, #2
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr1_el2, x14
    cmp x12, #3
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr2_el2, x14
    cmp x12, #4
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr3_el2, x14
    cmp x12, #5
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr4_el2, x14
    cmp x12, #6
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr5_el2, x14
    cmp x12, #7
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr6_el2, x14
    cmp x12, #8
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr7_el2, x14
    cmp x12, #9
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr8_el2, x14
    cmp x12, #10
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr9_el2, x14
    cmp x12, #11
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr10_el2, x14
    cmp x12, #12
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr11_el2, x14
    cmp x12, #13
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr12_el2, x14
    cmp x12, #14
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr13_el2, x14
    cmp x12, #15
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr14_el2, x14
    cmp x12, #16
    b.lt .Lprobe_virtual_lists_done
    msr ich_lr15_el2, x14
.Lprobe_virtual_lists_done:
    mov x14, #-1
    msr ich_ap0r0_el2, x14
    msr ich_ap1r0_el2, x14
    cmp x13, #6
    b.ne .Lprobe_virtual_width_done
    mov x15, #2
.Lprobe_virtual_width_done:
    cmp x13, #7
    b.ne .Lprobe_virtual_width_ready
    mov x15, #4
.Lprobe_virtual_width_ready:
    cmp x13, #5
    b.ne .Lprobe_virtual_active_counted
    mov x15, #1
.Lprobe_virtual_active_counted:
    cmp x15, #2
    b.lt .Lprobe_virtual_active_done
    msr ich_ap0r1_el2, x14
    msr ich_ap1r1_el2, x14
    cmp x15, #4
    b.lt .Lprobe_virtual_active_done
    msr ich_ap0r2_el2, x14
    msr ich_ap1r2_el2, x14
    msr ich_ap0r3_el2, x14
    msr ich_ap1r3_el2, x14
.Lprobe_virtual_active_done:
    isb
.Lprobe_virtual_poison_done:
    /* Positive physical CPU-interface residue: both group delivery enables
     * open, the most permissive priority mask, nonzero binary points, the
     * writeable CBPR/EOImode control composition and every implemented
     * active-priority word of both groups nonzero.  Interrupts stay masked
     * at the processor through the remaining wrapper instructions, so the
     * opened delivery cannot fire into the running old kernel; the nonzero
     * entry samples prove the copied trampoline erased the file rather than
     * observing a handoff that was never composed.  The width comes from
     * ICC_CTLR_EL1's PRIbits exactly as in the trampoline; an impossible
     * width is left unpoisoned because such a machine cannot execute the
     * admitted composition whose boundary this probe proves. */
    mov x14, #1
    msr icc_igrpen0_el1, x14
    msr icc_igrpen1_el1, x14
    mov x14, #0xff
    msr icc_pmr_el1, x14
    mov x14, #7
    msr icc_bpr0_el1, x14
    msr icc_bpr1_el1, x14
    mov x14, #3
    msr icc_ctlr_el1, x14
    isb
    mrs x15, icc_ctlr_el1
    ubfx x12, x15, #8, #3
    add x12, x12, #1               /* implemented priority bits */
    cmp x12, #4
    b.lo .Lprobe_physical_poison_done
    cmp x12, #8
    b.hi .Lprobe_physical_poison_done
    mov x14, #-1
    msr icc_ap0r0_el1, x14
    msr icc_ap1r0_el1, x14
    cmp x12, #6
    b.lt .Lprobe_physical_active_done
    msr icc_ap0r1_el1, x14
    msr icc_ap1r1_el1, x14
    cmp x12, #7
    b.lt .Lprobe_physical_active_done
    msr icc_ap0r2_el1, x14
    msr icc_ap1r2_el1, x14
    msr icc_ap0r3_el1, x14
    msr icc_ap1r3_el1, x14
.Lprobe_physical_active_done:
    isb
.Lprobe_physical_poison_done:
    /* Positive active-PMU residue where the architected mechanism exists:
     * master counting enabled, user access open, every counter and overflow
     * interrupt enabled and sticky overflow state pending.  Event values and
     * filters are deliberately absent because they are inert once these
     * enables are closed. */
    mrs x15, id_aa64dfr0_el1
    ubfx x15, x15, #8, #4           /* PMUVer */
    mov x14, #0x3f2                 /* versions 1 and 4 through 9 */
    lsr x14, x14, x15
    tbz x14, #0, 2f
    mov x14, #1
    msr pmcr_el0, x14
    mov x14, #0xf
    msr pmuserenr_el0, x14
    mov x14, #-1
    msr pmcntenset_el0, x14
    msr pmintenset_el1, x14
    msr pmovsset_el0, x14
    isb
2:  /* Positive scalable-vector residue.  Open the access controls only on
     * this quiesced lane long enough to install it: streaming mode and ZA are
     * both active, both vector lengths are nonzero, FA64 is open, and an SME2
     * machine is also missing the EZT0 control Tarwin's documented profile
     * requires.  The ordinary-vector poison below uses no memory and is
     * installed while the lane is deliberately open; the instructions after
     * it are scalar control transfers except for the mode-control writes.
     * The copied trampoline must
     * leave streaming mode, restore the minimum lengths and republish the
     * exact FA64/EZT0 polarity before entry. */
    mrs x15, cptr_el2
    orr x15, x15, #(3 << 16)        /* ZEN */
    orr x15, x15, #(3 << 20)        /* FPEN */
    orr x15, x15, #(3 << 24)        /* SMEN */
    msr cptr_el2, x15
    isb
    /* Positive ordinary-vector residue while access is open on this
     * quiesced lane: every q register carries all-one data, FPCR carries a
     * nonzero rounding mode and FPSR nonzero sticky exception evidence.
     * The lane is not used for control flow or memory here, so the poison
     * cannot change where the wrapper goes; the copied trampoline must erase
     * it before entry.  Leave any inherited streaming mode before using the
     * ordinary lane, then poison the streaming controls below as before. */
    mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #24, #4          /* SME */
    cbz x15, .Lprobe_ordinary_vector_mode_ready
    msr svcr, xzr
.Lprobe_ordinary_vector_mode_ready:
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    movi v\n\().16b, #0xff
.endr
    mov x14, #(1 << 22)             /* nonzero rounding-control residue */
    msr fpcr, x14
    mov x14, #0x1f                  /* sticky cumulative exception evidence */
    msr fpsr, x14
    isb
    /* Positive scalable-vector lane residue.  The length is first widened
     * to the implementation's effective maximum so upper lane bytes are
     * architectural rather than merely dormant behind a short LEN.  Every
     * implemented z byte carries a nonzero value in every doubleword lane,
     * every predicate is true and the non-streaming FFR is full.  Length
     * control is then returned to zero so the established nonzero-LEN
     * poisoning below keeps its exact positive control signal. */
    mrs x15, id_aa64pfr0_el1
    ubfx x15, x15, #32, #4          /* SVE */
    cbz x15, .Lprobe_sve_lane_poisoned
    mrs x14, s3_4_c1_c2_0           /* ZCR_EL2 */
    orr x14, x14, #0xf              /* effective implemented maximum */
    msr s3_4_c1_c2_0, x14           /* ZCR_EL2 */
    isb
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #1
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    ptrue p\n\().b
.endr
    setffr
    mrs x14, s3_4_c1_c2_0           /* ZCR_EL2 */
    bic x14, x14, #0xf
    msr s3_4_c1_c2_0, x14           /* ZCR_EL2 */
    isb
.Lprobe_sve_lane_poisoned:
    mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #24, #4          /* SME */
    cbz x15, .Lprobe_sme_lane_poisoned
    mov x13, x15                    /* feature evidence across the scratch fill */
    smstart sm
    mrs x14, s3_4_c1_c2_6           /* SMCR_EL2 */
    orr x14, x14, #0xf              /* effective implemented streaming maximum */
    msr s3_4_c1_c2_6, x14           /* SMCR_EL2 */
    isb
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov z\n\().d, #1
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    ptrue p\n\().b
.endr
    adr x14, probe_vector_scratch
    mov x15, #0x5a
    mov x16, xzr
.Lprobe_vector_scratch_fill:
    strb w15, [x14, x16]
    add x16, x16, #1
    cmp x16, #256
    b.ne .Lprobe_vector_scratch_fill
    smstart za
    rdsvl x16, #1                   /* row bytes and implemented row count */
    mov w12, wzr
.Lprobe_za_row_poison:
    ldr za[w12, 0], [x14]
    add w12, w12, #1
    cmp x12, x16
    b.ne .Lprobe_za_row_poison
    cmp x13, #2                     /* ZT0 exists with FEAT_SME2 */
    b.lo .Lprobe_zt0_poisoned
    mrs x15, s3_4_c1_c2_6           /* SMCR_EL2 */
    orr x15, x15, #(1 << 30)        /* expose ZT0 before poisoning it */
    msr s3_4_c1_c2_6, x15           /* SMCR_EL2 */
    isb
    ldr zt0, [x14]
.Lprobe_zt0_poisoned:
    mrs x14, s3_4_c1_c2_6           /* SMCR_EL2 */
    bic x14, x14, #0xf
    msr s3_4_c1_c2_6, x14           /* SMCR_EL2 */
    isb
.Lprobe_sme_lane_poisoned:
    mrs x15, id_aa64pfr0_el1
    ubfx x15, x15, #32, #4          /* SVE */
    cbz x15, 2f
    mrs x14, s3_4_c1_c2_0           /* ZCR_EL2 */
    orr x14, x14, #3                /* nonzero LEN residue */
    msr s3_4_c1_c2_0, x14           /* ZCR_EL2 */
    msr s3_5_c1_c2_0, x14           /* ZCR_EL12: dormant non-host residue */
2:  mrs x15, id_aa64pfr1_el1
    ubfx x15, x15, #24, #4          /* SME */
    cbz x15, 4f
    mov x14, #3                     /* SM and ZA active */
    msr svcr, x14
    mrs x14, s3_4_c1_c2_6           /* SMCR_EL2 */
    orr x14, x14, #3                /* nonzero LEN residue */
    orr x14, x14, #(1 << 31)        /* FA64 residue */
    cmp x15, #2
    b.lo 3f
    bic x14, x14, #(1 << 30)        /* EZT0 wrongly missing on SME2 */
3:  msr s3_4_c1_c2_6, x14           /* SMCR_EL2 */
    msr s3_5_c1_c2_6, x14           /* SMCR_EL12: dormant non-host residue */
4:  isb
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
    /* Positive optional translation-policy residue.  These tables are inert:
     * stage-one permission indirection and overlays are never enabled in
     * live host TCR2, and the stage-two machine remains closed in HCR_EL2, so poisoning
     * the tables cannot redirect the few instructions before the jump.
     * Live host TCR2 itself is deliberately left zero here: any nonzero
     * enable bit would rewrite live translation behavior, and breaking that
     * translation before calling the trampoline would erase the probe's
     * positive proof that the trampoline is what turns the MMU off.  Thus
     * host TCR2 is proven neutral at entry while its positive signal comes
     * from the inert permission tables owned by these features.  The dormant
     * non-host bank has no such live-mapping constraint and receives exact
     * feature-enumerated positive controls below. */
    mrs x14, id_aa64mmfr3_el1
    mov x13, xzr                  /* valid dormant TCR2 positive controls */
    ubfx x15, x14, #8, #4           /* S1PIE */
    cmp x15, #1
    b.ne 33f
    mov x15, #0x7777
    msr s3_4_c10_c2_3, x15          /* PIR_EL2 */
    msr s3_4_c10_c2_2, x15          /* PIRE0_EL2 */
    msr s3_5_c10_c2_3, x15          /* PIR_EL12 */
    msr s3_5_c10_c2_2, x15          /* PIRE0_EL12 */
    orr x13, x13, #2                /* TCR2.PIE */
33: ubfx x15, x14, #12, #4          /* S2PIE */
    cmp x15, #1
    b.ne .Lprobe_s2pir_poison_done
    mov x15, #0x7777
    msr s3_4_c10_c2_5, x15          /* S2PIR_EL2 */
.Lprobe_s2pir_poison_done:
    /* S2POR_EL1 is equally inert here: stage two is closed in HCR_EL2 for
     * the whole interval, so nonzero overlay indices can never be consulted
     * before the jump while still proving erasure at entry. */
    ubfx x15, x14, #20, #4          /* S2POE */
    cmp x15, #1
    b.ne .Lprobe_s2por_poison_done
    mov x15, #0x7777
    msr s3_0_c10_c2_5, x15          /* S2POR_EL1 */
.Lprobe_s2por_poison_done:
    ubfx x15, x14, #16, #4          /* S1POE */
    cmp x15, #1
    b.ne 34f
    mov x15, #0x7777
    msr s3_4_c10_c2_4, x15          /* POR_EL2 */
    msr s3_3_c10_c2_4, x15          /* POR_EL0 */
    msr s3_5_c10_c2_4, x15          /* POR_EL12 */
    orr x13, x13, #8                /* TCR2.POE */
34: and x15, x14, #0xf              /* TCR2 */
    cmp x15, #1
    b.ne .Lprobe_dormant_tcr2_poison_done
    cbz x13, .Lprobe_dormant_tcr2_poison_done
    /* Unlike the live host word, the dormant non-host word can carry a
     * positive enable bit without rewriting the probe's active mappings:
     * no lower machine executes in this interval.  Only feature-enumerated
     * PIE/POE controls are set; other TCR2 positions remain zero. */
    msr s3_5_c2_c0_3, x13           /* TCR2_EL12 */
.Lprobe_dormant_tcr2_poison_done:
    /* Positive extended memory-attribute residue.  MAIR2/AMAIR2 are inert
     * here for the same reason as the permission tables: no TCR2 control
     * that could consult them is enabled in the live host, and no lower
     * machine executes in this interval.  The nonzero attribute bytes prove
     * erasure where FEAT_AIE exists; elsewhere the entry samples contribute
     * architectural zero padding. */
    ubfx x15, x14, #24, #4          /* AIE */
    cmp x15, #1
    b.ne .Lprobe_aie_poison_done
    mov x15, #0x7777
    msr s3_4_c10_c1_1, x15          /* MAIR2_EL2 */
    msr s3_4_c10_c3_1, x15          /* AMAIR2_EL2 */
    msr s3_5_c10_c2_1, x15          /* MAIR2_EL12 */
    msr s3_5_c10_c3_1, x15          /* AMAIR2_EL12 */
.Lprobe_aie_poison_done:
    /* Positive dormant extended-system-control residue.  Every defined
     * SCTLR2 field is a live execution enable or trap policy, so the live
     * host word is deliberately left zero here for the same reason as live
     * host TCR2: nonzero error-exception, masking or pointer-authentication
     * policy would rewrite the behavior of the few instructions before the
     * jump.  The dormant non-host bank has no such constraint because no
     * lower machine executes in this interval; arming every architecturally
     * defined control there proves erasure at entry, while feature absence
     * leaves architectural zero padding. */
    ubfx x15, x14, #4, #4           /* SCTLRX */
    cmp x15, #1
    b.ne .Lprobe_sctlr2_poison_done
    mov x15, #0x1ffc                /* every architecturally defined control */
    msr s3_5_c1_c0_3, x15           /* SCTLR2_EL12 */
.Lprobe_sctlr2_poison_done:
    isb
    /* Positive statistical-profiling residue.  The interval and count are
     * armed before the host enable bits, so no sample can be due in the few
     * instructions before the trampoline; the buffer enable bit is left
     * clear, so the profiling engine cannot write memory.  This still gives
     * the trampoline nonzero host-enable, interval/filter and buffer
     * composition to erase while keeping the proof architectural rather
     * than depending on a model-specific sampling interval. */
    mrs x14, id_aa64dfr0_el1
    ubfx x15, x14, #32, #4          /* PMSVer */
    cbz x15, 35f
    mov x15, #0xff00
    movk x15, #0xffff, lsl #16
    msr s3_0_c9_c9_3, x15           /* PMSIRR_EL1 */
    msr s3_0_c9_c9_2, x15           /* PMSICR_EL1 */
    mov x15, #7                     /* base load/store/branch filter bits */
    msr s3_0_c9_c9_4, x15           /* PMSFCR_EL1 */
    msr s3_0_c9_c9_5, x15           /* PMSEVFR_EL1 */
    msr s3_0_c9_c9_6, x15           /* PMSLATFR_EL1 */
    mrs x14, s3_0_c9_c9_7           /* PMSIDR_EL1 */
    tbz x14, #26, 36f               /* EFT */
    msr s3_0_c9_c9_1, x15           /* PMSNEVFR_EL1 */
36: tbz x14, #7, 37f                /* FDS */
    msr s3_0_c9_c10_4, x15          /* PMSDSFR_EL1 */
37: mov x15, #0x1000                /* nonzero limit composition, E clear */
    msr s3_0_c9_c10_0, x15          /* PMBLIMITR_EL1 */
    mov x15, #0x2000
    msr s3_0_c9_c10_1, x15          /* PMBPTR_EL1 */
    mov x15, #3                     /* E0HSPE and E2SPE */
    msr s3_4_c9_c9_0, x15           /* PMSCR_EL2 */
    msr s3_5_c9_c9_0, x15           /* PMSCR_EL12: dormant non-host residue */
    isb
35: /* Positive branch-record residue.  Host recording is architecturally
     * enabled for the few branches into the trampoline, so BRB IALL has real
     * records to invalidate on a machine with FEAT_BRBE; BRBFCR is nonzero
     * but deliberately unpaused.  TS uses the valid virtual-time encoding
     * while the control is live. */
    mrs x14, id_aa64dfr0_el1
    ubfx x15, x14, #52, #4          /* BRBE */
    cbz x15, 38f
    mov x15, #0x3b                  /* E0/ExBRE, CC, MPRED, virtual TS */
    msr s2_4_c9_c0_0, x15           /* BRBCR_EL2 */
    msr s2_5_c9_c0_0, x15           /* BRBCR_EL12 */
    mov x15, #0x7f0000             /* EnI plus all branch filters, PAUSED clear */
    msr s2_1_c9_c0_1, x15           /* BRBFCR_EL1 */
    mov x15, #0x5151
    msr s2_1_c9_c0_2, x15           /* BRBTS_EL1 */
    isb
38: /* Positive trace-filter residue where FEAT_TRF exists: both host trace
     * enables and timestamp/context selection in the live word, plus the
     * same nonzero dormant non-host composition. */
    mrs x15, id_aa64dfr0_el1
    ubfx x15, x15, #40, #4          /* TraceFilt */
    cbz x15, .Lprobe_trfcr_poison_done
    mov x14, #0x6b
    msr s3_4_c1_c2_1, x14           /* TRFCR_EL2 */
    msr s3_5_c1_c2_1, x14           /* TRFCR_EL12 */
.Lprobe_trfcr_poison_done:
    /* Positive trace-buffer residue.  E remains clear, so this cannot make the
     * trace engine write memory, but the pointer ring, attributes and trigger
     * are architecturally nonzero when the entered kernel samples them. TRBSR
     * sticky events are write-zero-clear hardware state and are not
     * synthetically armed here. */
    mrs x14, id_aa64dfr0_el1
    ubfx x15, x14, #44, #4          /* TraceBuffer */
    cbz x15, 92f
    mov x15, #0x501e                /* aligned LIMIT, fill/ignore modes, E=0 */
    msr s3_0_c9_c11_0, x15          /* TRBLIMITR_EL1 */
    mov x15, #0x6000
    msr s3_0_c9_c11_1, x15          /* TRBPTR_EL1 */
    msr s3_0_c9_c11_2, x15          /* TRBBASER_EL1 */
    mov x15, #0x6ff                 /* non-secure, outer-shareable memory */
    msr s3_0_c9_c11_4, x15          /* TRBMAR_EL1 */
    mov x15, #1
    msr s3_0_c9_c11_6, x15          /* TRBTRG_EL1 */
    mrs x15, s3_0_c9_c11_7          /* TRBIDR_EL1 */
    ubfx x15, x15, #12, #4          /* MPAM */
    cbz x15, 92f
    mov x15, #0x111
    msr s3_0_c9_c11_5, x15          /* TRBMPAM_EL1 */
92: /* Positive exception-vector residue.  The table page is aligned enough
     * for both vector registers and is never used as a vector because no
     * exception is expected in the jump; the entered kernel's zero samples
     * prove the trampoline removed control over that failure edge in both
     * host halves rather than finding reset state. */
    adrp x15, probe_table_page
    add x15, x15, :lo12:probe_table_page
    msr vbar_el2, x15
    msr s3_5_c12_c0_0, x15       /* VBAR_EL12 */
    /* Positive banked exception-state residue.  No exception is taken or
     * returned from in the poisoning interval, so these writes cannot alter
     * this execution lane; they prove whether the trampoline erased evidence
     * that would otherwise cross the branch handoff.  SPSR uses its architecturally
     * writeable condition bits, while the link, syndrome and fault-address words
     * carry a nonzero low bit pattern.  The dormant half uses the EL12 aliases
     * because VHE redirects the plain EL1 encodings. */
    mov x14, #0xf0000000          /* SPSR condition bits */
    msr spsr_el2, x14
    msr s3_5_c4_c0_0, x14        /* SPSR_EL12 */
    mov x14, #0x5151
    msr elr_el2, x14
    msr esr_el2, x14
    msr far_el2, x14
    msr s3_5_c4_c0_1, x14        /* ELR_EL12 */
    msr s3_5_c5_c2_0, x14        /* ESR_EL12 */
    msr s3_5_c6_c0_0, x14        /* FAR_EL12 */
    /* Positive auxiliary-fault syndrome in the same live and dormant banks.
     * The fields are implementation-defined, but nonzero write/read residue
     * is exactly what the entered kernel must not inherit. */
    msr afsr0_el2, x14
    msr afsr1_el2, x14
    msr s3_5_c5_c1_0, x14        /* AFSR0_EL12 */
    msr s3_5_c5_c1_1, x14        /* AFSR1_EL12 */
    /* Positive auxiliary memory-attribute residue where the implementation
     * makes any AMAIR_EL2 bits writeable.  QEMU's implementation-defined
     * auxiliary-attribute choice is architectural constant zero, so this
     * sample cannot be positive there; on a writeable implementation the
     * entered kernel's zero sample proves the trampoline removed the
     * mandatory host tuple rather than relying on reset state. */
    mov x14, #1
    msr amair_el2, x14
    /* Positive dormant non-host translation residue.  None of these writes
     * can reinterpret the executing host because this kernel is in the EL2&0
     * regime with host translation already established; they are exact VM
     * machine-state ownership of the old composition.  The table-page root
     * makes both TTBR words positive, while the architectural walk-
     * cacheability and memory-attribute bits are writable controls whose
     * nonzero values prove erasure.  AMAIR_EL12 remains implementation-
     * writeable in the same way as its host half. */
    /* Arm SCTLR_EL12.M and C through read-modify-write so the positive
     * sample preserves whatever RES1 and feature residue the implementation
     * carries in the other positions. */
    mrs x14, s3_5_c1_c0_0        /* SCTLR_EL12 */
    orr x14, x14, #1             /* M */
    orr x14, x14, #4             /* C */
    msr s3_5_c1_c0_0, x14
    mov x14, #0x100
    msr s3_5_c2_c0_0, x15        /* TTBR0_EL12 */
    msr s3_5_c2_c0_1, x15        /* TTBR1_EL12 */
    msr s3_5_c2_c0_2, x14        /* TCR_EL12 */
    msr s3_5_c10_c2_0, x14       /* MAIR_EL12 */
    msr s3_5_c10_c3_0, x14       /* AMAIR_EL12 */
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
    /* Poison every architectural stack bank and carry the wrong selection
     * into the trampoline.  SP_EL1 is the dormant non-host kernel cursor,
     * SP_EL0 the stopped user thread's cursor and SP_EL2 the live host
     * cursor; the ordinary integer-register sweep cannot cover any of them
     * as one unbanked register.  The copied trampoline uses no stack, so
     * the few instructions before the jump do not depend on a serviceable
     * pointer, and correct neutralization must restore selection one with
     * all three banks empty rather than merely leaving the residue inert. */
    msr sp_el1, x15
    msr spsel, #0
    mov sp, x15
    msr spsel, #1
    mov sp, x15
    msr spsel, #0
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
probe_evidence_words: .zero 4096
probe_exit_block:
    .quad 0x20026                 /* ADP_Stopped_ApplicationExit */
    .quad 0
.balign 4096
probe_table_page: .zero 4096
.balign 256
probe_vector_scratch: .zero 4096
.balign 16
probe_stack_bottom: .zero 262144
probe_stack_top:
#ifndef PROBE_OLD
.section .data.rel.ro,"aw"
.balign 8
probe_slot_word: .quad _start
#endif
