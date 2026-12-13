// The per-ISA part of the probe: turning translation on in the old kernel,
// running and parking the second processor, and reading the state the new
// kernel was entered in. The primitives are in `<isa>/Boot.S`.

import KCore
import TarwinBoot
import TarwinUpdate

func busyWait(nanoseconds wait: UInt64) {
  let start = nanoseconds()
  while nanoseconds() &- start < wait {}
}

#if arch(arm64)
  @_extern(c, "probe_smc") func probe_smc(_ f: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
  @_extern(c, "probe_mmu_on") func probe_mmu_on(_ table: UInt64)
  @_extern(c, "probe_ticks_hz") func probe_ticks_hz() -> UInt64
  @_extern(c, "probe_table") func probe_table() -> UInt64
  @_extern(c, "probe_secondary_entry") func probe_secondary_entry() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)
  @_extern(c, "tarwin_soft_reboot_clean") func tarwin_soft_reboot_clean(_ start: UInt64, _ end: UInt64)

  /// The firmware table the old kernel was booted with: QEMU puts the
  /// device tree at the start of RAM for a bare image.
  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) { (0, ramBase) }

  /// EL2 stage-one translation with the data cache on: 1 GiB blocks mapping
  /// devices and RAM at their own addresses.
  func enterOldKernelState() {
    setState(.clockHz, probe_ticks_hz())
    let table = memory(probe_table(), 4096)
    for i in 0..<4096 { table[i] = 0 }
    // Devices: block, attribute 1, AP[1] (RES1 at EL2), accessed, never executable.
    table.storeBytes(of: UInt64(0x0040_0000_0000_0445), toByteOffset: 0, as: UInt64.self)
    // RAM: block, attribute 0, inner shareable, accessed.
    table.storeBytes(of: UInt64(0x4000_0000 | 0x741), toByteOffset: 8, as: UInt64.self)
    probe_mmu_on(probe_table())
  }

  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {
    tarwin_soft_reboot_clean(address, address + count)
  }

  func startSecondary() -> Bool {
    setState(.secondary, 1)
    // Also for a processor started again after it was parked.
    setState(.parkRequest, 0)
    setState(.secondaryAlive, 0)
    cleanForOtherProcessors(stateAddress, 4096)
    guard probe_smc(0xc400_0003, 1, probe_secondary_entry(), stateAddress) == 0 else { return false }
    let start = nanoseconds()
    while state(.secondaryAlive) == 0 {
      if nanoseconds() &- start > 2_000_000_000 { return false }
    }
    return probe_smc(0xc400_0004, 1, 0, 0) == 0
  }

  func parkSecondary() -> Bool {
    setState(.parkRequest, 1)
    cleanForOtherProcessors(stateAddress, 4096)
    let start = nanoseconds()
    while probe_smc(0xc400_0004, 1, 0, 0) != 1 {
      if nanoseconds() &- start > 1_000_000_000 { return false }
    }
    return true
  }

  /// Whether every processor but this one is off through PSCI.
  func secondaryHeld() -> Bool { probe_smc(0xc400_0004, state(.secondary), 0, 0) == 1 }
  func secondaryRunning() -> Bool { probe_smc(0xc400_0004, state(.secondary), 0, 0) == 0 }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func translationPages() -> UInt64 { 0 }
  func gigabytePages() -> Bool { false }

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // In addition to the architectural entry state, the security state and
    // integer-register hygiene the old kernel owned must be neutral. x16 is
    // excluded as the trampoline's indispensable branch register; every other
    // non-argument register is sampled.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    residue[0] = probe_evidence(20)  // sp
    for index in 0..<29 { residue[index + 1] = probe_evidence(UInt64(21 + index)) }
    var breakpointControls = InlineArray<16, UInt64>(repeating: 0)
    var breakpointValues = InlineArray<16, UInt64>(repeating: 0)
    var watchpointControls = InlineArray<16, UInt64>(repeating: 0)
    var watchpointValues = InlineArray<16, UInt64>(repeating: 0)
    var virtualPartitionMaps = InlineArray<8, UInt64>(repeating: 0)
    for index in 0..<16 {
      breakpointControls[index] = probe_evidence(UInt64(54 + index))
      breakpointValues[index] = probe_evidence(UInt64(70 + index))
      watchpointControls[index] = probe_evidence(UInt64(86 + index))
      watchpointValues[index] = probe_evidence(UInt64(102 + index))
    }
    for index in 0..<8 {
      virtualPartitionMaps[index] = probe_evidence(UInt64(289 + index))
    }
    return aarch64KernelEntryStateValid(
      evidence: AArch64KernelEntryEvidence(
        currentEL: probe_evidence(0), sctlrEL2: probe_evidence(1), daif: probe_evidence(2),
        x0: probe_evidence(3), tbibPhysical: block),
      loadedImageExtents: images, cacheCleanToPointOfCoherency: readsBack)
      && SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: probe_evidence(1), pan: probe_evidence(7), tco: probe_evidence(19),
        gcscrEL2: probe_evidence(5), gcscre0EL1: probe_evidence(6))
      // UAO is the other half of the architectural unprivileged-access
      // contract: the probe arms it with PAN before jumping, and zero at
      // entry proves LDTR/STTR forms again carry their unprivileged meaning.
      && SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(
        uao: probe_evidence(318))
      // DIT is stopped-thread execution timing policy of the same kind:
      // the probe arms it where FEAT_DIT exists and exact zero at entry
      // proves no such thread selection survived replacement.
      && SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(
        dit: probe_evidence(319))
      // GCSCR_EL12 is the dormant non-host kernel-half control. The old
      // kernel arms its exception-lock bit where FEAT_GCS exists; zero at entry
      // proves the copied trampoline erased control policy that the live host
      // and stopped-user control words do not cover.
      && SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(
        gcscrEL12: probe_evidence(309))
      // GCSPR_EL2, GCSPR_EL1 and GCSPR_EL0 are dormant memory cursors rather
      // than ordinary integer state. The old kernel poisons all three where
      // FEAT_GCS exists; zero at entry proves the copied trampoline erased the
      // cursor file after closing the controls rather than inheriting reset
      // state.
      && SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(
        gcsprEL2: probe_evidence(192), gcsprEL1: probe_evidence(193),
        gcsprEL0: probe_evidence(194))
      // TPIDR_EL1 is the live host kernel identity word under VHE,
      // TPIDR_EL2 the separate hypervisor word and the EL0 words stopped
      // user identity. The old kernel poisons all four; zero at entry proves
      // no per-CPU or thread-local memory identity crossed the handoff.
      && SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: probe_evidence(195), tpidrEL1: probe_evidence(196),
        tpidrEL0: probe_evidence(197), tpidrroEL0: probe_evidence(198),
        tpidr2EL0: probe_evidence(199))
      // CONTEXTIDR_EL2 is the live host process/context identity under VHE;
      // the EL12 word is the dormant non-host half of the same residue.
      && SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(
        contextidrEL2: probe_evidence(223), contextidrEL12: probe_evidence(224))
      // SCXTNUM_EL2, SCXTNUM_EL12 and SCXTNUM_EL0 are explicit
      // speculation-context identity rather than process identifiers. The
      // old kernel poisons all three where FEAT_CSV2_2 exists; absence
      // supplies architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: probe_evidence(232), scxtnumEL12: probe_evidence(233),
        scxtnumEL0: probe_evidence(234))
      // TFSR_EL2 is live host sticky asynchronous tag-fault evidence,
      // TFSR_EL12 the dormant non-host half and TFSRE0_EL1 the stopped-user
      // file. The probe poisons all three where full memory tagging exists;
      // absence or the EL0-instructions-only subset supplies architectural
      // zero padding.
      && SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: probe_evidence(230), tfsrEL12: probe_evidence(231),
        tfsre0EL1: probe_evidence(235))
      // RGSR_EL1 and GCR_EL1 are the per-processor memory-tag generation
      // seed and policy file. The probe poisons both where full memory
      // tagging exists; absence or the EL0-instructions-only subset supplies
      // architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
        rgsrEL1: probe_evidence(236), gcrEL1: probe_evidence(237))
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
      // PSTATE.SPSel must select the dedicated EL2 host bank, while the
      // dormant non-host kernel bank and the lower-exception bank sampled
      // through the temporary selection change must both be empty. The probe
      // poisons all three banks and enters the trampoline with selection
      // zero, so these three words prove restoration rather than accidental
      // reset state.
      && SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(
        spSel: probe_evidence(315), spEL1: probe_evidence(317), spEL0: probe_evidence(316))
      // Speculative-store-bypass control is fail-closed residue of the
      // opposite polarity from the ordinary enables: current SSBS and the
      // exception-entry default must both be set at the first instruction.
      && SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: probe_evidence(1), ssbs: probe_evidence(130))
      && SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
        hcrEL2: probe_evidence(50), cptrEL2: probe_evidence(51), cpacrEL1: probe_evidence(52))
      // The old kernel's own MAIR/TCR/TTBR0 tuple is necessarily nonzero
      // while it runs. The probe writes AMAIR residue in its final scalar
      // instructions, positive only on implementations whose auxiliary
      // attribute bits are writeable rather than architectural constant zero.
      // TTBR0, TTBR1, TCR, MAIR and AMAIR must all be
      // zero at entry: translation being off does not erase the dormant
      // composition a later first translation enable would otherwise inherit.
      && SoftRebootTrampolineEntryControl.aarch64HostTranslationControlNeutral(
        ttbr0EL2: probe_evidence(146), ttbr1EL2: probe_evidence(147),
        tcrEL2: probe_evidence(148), mairEL2: probe_evidence(149),
        amairEL2: probe_evidence(220))
      // SCTLR_EL12.M and C are armed positive through read-modify-write
      // before the jump, so the entered kernel's clear bits prove the
      // trampoline closed dormant translation and caching rather than
      // sampling implementation reset state.
      && SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(
        sctlrEL12: probe_evidence(261))
      // The non-host translation tuple is the dormant half of the same
      // composition. The old kernel can write it without disturbing the live
      // host mappings, so the TTBR, TCR and MAIR words are positive evidence
      // of erasure rather than reset state; AMAIR is positive where the
      // implementation makes its auxiliary attribute bits writeable.
      && SoftRebootTrampolineEntryControl.aarch64DormantTranslationControlNeutral(
        ttbr0EL12: probe_evidence(252), ttbr1EL12: probe_evidence(253),
        tcrEL12: probe_evidence(254), mairEL12: probe_evidence(255),
        amairEL12: probe_evidence(256))
      // Permission indirection and overlay tables are dormant policy even
      // while TCR2's enable bits are closed. The probe poisons only those
      // inert tables; a machine lacking a feature supplies zero padding
      // because the optional register cannot architecturally exist there.
      && SoftRebootTrampolineEntryControl.aarch64ExtendedTranslationControlNeutral(
        tcr2EL2: probe_evidence(150), pirEL2: probe_evidence(151),
        pire0EL2: probe_evidence(152), s2pirEL2: probe_evidence(227),
        porEL2: probe_evidence(153), porEL0: probe_evidence(154))
      // The dormant non-host half includes positive TCR2 controls where
      // PIE/POE enumerate them, because no lower machine executes in the
      // probe's poisoning interval. Feature absence leaves the same zero
      // padding as the host optional registers.
      && SoftRebootTrampolineEntryControl.aarch64DormantExtendedTranslationControlNeutral(
        tcr2EL12: probe_evidence(257), pirEL12: probe_evidence(258),
        pire0EL12: probe_evidence(259), porEL12: probe_evidence(260))
      // MAIR2/AMAIR2 extend the attribute-index space of the mandatory tuple
      // where FEAT_AIE exists. The probe poisons all four banks with nonzero
      // attribute bytes; absent the feature the samples are zero padding.
      && SoftRebootTrampolineEntryControl.aarch64ExtendedMemoryAttributeNeutral(
        mair2EL2: probe_evidence(262), amair2EL2: probe_evidence(263),
        mair2EL12: probe_evidence(264), amair2EL12: probe_evidence(265))
      // SCTLR2 is live execution enablement and trap policy in both banks.
      // The probe arms every architecturally defined control in the dormant
      // non-host word only, because the live host word's nonzero policy
      // would rewrite the behavior of the few instructions before the jump;
      // feature absence leaves architectural zero padding in both samples.
      && SoftRebootTrampolineEntryControl.aarch64ExtendedSystemControlNeutral(
        sctlr2EL2: probe_evidence(313), sctlr2EL12: probe_evidence(314))
      // S2POR_EL1 is the stopped non-host machine's stage-two overlay
      // policy. It is inert while HCR closes stage two, so the probe poisons
      // it positively where FEAT_S2POE exists and expects exact zero here.
      && SoftRebootTrampolineEntryControl.aarch64Stage2OverlayNeutral(
        s2porEL1: probe_evidence(266))
      // SPE is asynchronous memory-writing profiling machinery. The probe
      // arms nonzero live/dormant enable, interval/filter and buffer
      // composition with the buffer itself disabled; absence leaves
      // architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64StatisticalProfilingNeutral(
        pmscrEL2: probe_evidence(155), pmscrEL12: probe_evidence(312),
        pmsicrEL1: probe_evidence(156), pmsirrEL1: probe_evidence(157),
        pmsfcrEL1: probe_evidence(158),
        pmsevfrEL1: probe_evidence(159), pmslatfrEL1: probe_evidence(160),
        pmsnevfrEL1: probe_evidence(161), pmsdsfrEL1: probe_evidence(162),
        pmblimitrEL1: probe_evidence(163), pmbptrEL1: probe_evidence(164),
        pmbsrEL1: probe_evidence(165))
      // BRBE records explicit control-flow history rather than merely
      // perturbing prediction. The probe arms live host recording where the
      // machine enumerates it; absence leaves control and evidence zero.
      && SoftRebootTrampolineEntryControl.aarch64BranchRecordControlNeutral(
        brbcrEL2: probe_evidence(166), brbcrEL12: probe_evidence(167),
        brbfcrEL1: probe_evidence(168), brbtsEL1: probe_evidence(169),
        brbeEvidence: probe_evidence(170))
      // TRFCR_EL2 is the live host trace-filter control and TRFCR_EL12 the
      // dormant non-host half. Absent FEAT_TRF leaves architectural zero
      // padding; where present the old kernel poisons both before jumping.
      && SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(
        trfcrEL2: probe_evidence(225), trfcrEL12: probe_evidence(226))
      // TRBE is a hardware memory-writing engine. The positive ring is kept
      // disabled before the jump, but all ownership words are nonzero; the
      // drain/erase ordering is therefore exercised without depending on an
      // ETM implementation generating trace in the small probe.
      && SoftRebootTrampolineEntryControl.aarch64TraceBufferNeutral(
        trblimitrEL1: probe_evidence(171), trbptrEL1: probe_evidence(172),
        trbbaserEL1: probe_evidence(173), trbsrEL1: probe_evidence(174),
        trbmarEL1: probe_evidence(175), trbtrgEL1: probe_evidence(176),
        trbmpamEL1: probe_evidence(177), trbeEvidence: probe_evidence(178))
      // SVCR and the live/dormant ZCR and SMCR banks are scalable-vector
      // execution-control residue. Zero padding represents mechanisms the
      // machine does not implement; the normalized SME2 evidence decides
      // whether EZT0 is required in the exact streaming profile rather than
      // being absent.
      && SoftRebootTrampolineEntryControl.aarch64ScalableVectorControlNeutral(
        svcr: probe_evidence(131), zcrEL2: probe_evidence(132),
        zcrEL12: probe_evidence(310), smcrEL2: probe_evidence(133),
        smcrEL12: probe_evidence(311), sme2Evidence: probe_evidence(134))
      // q0...q31, FPCR and FPSR are live lane state rather than access
      // control. The old kernel poisons all thirty-two vector registers and
      // both control/status words while access is open; entry records their
      // exact OR reduction and the two control words before changing them.
      && SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: probe_evidence(240), vectorOrHigh: probe_evidence(241),
        fpcr: probe_evidence(242), fpsr: probe_evidence(243))
      // z0...z31, p0...p15, FFR, the streaming z/p lane, ZA and ZT0 are
      // scalable data lanes rather than access or length control. The probe
      // poisons them at each implementation's effective maximum length,
      // opens access only after recording the entered control baseline and
      // validates exact byte-wise OR reductions of the complete lanes.
      && SoftRebootTrampolineEntryControl.aarch64ScalableVectorStateNeutral(
        zOr: probe_evidence(244), predicateOr: probe_evidence(245),
        ffrOr: probe_evidence(246), streamingZOr: probe_evidence(247),
        streamingPredicateOr: probe_evidence(248), zaOr: probe_evidence(249),
        zt0Or: probe_evidence(250))
      // Stage-two translation control and the baseline hypervisor trap
      // registers are dormant machine composition, not erased merely because
      // HCR_EL2.VM is clear in the exact host baseline.
      && SoftRebootTrampolineEntryControl.aarch64HypervisorControlNeutral(
        vtcrEL2: probe_evidence(135), vttbrEL2: probe_evidence(136),
        hstrEL2: probe_evidence(137), hacrEL2: probe_evidence(138),
        cntvoffEL2: probe_evidence(145))
      // HPFAR_EL2 is unconditional machine-level evidence of the stopped
      // virtual machine's memory layout.
      && SoftRebootTrampolineEntryControl.aarch64HypervisorFaultAddressNeutral(
        hpfarEL2: probe_evidence(219))
      // HDBSSBR/HDBSSPROD are the dirty-page record ring and producer cursor
      // owned by hardware dirty-state tracking. Absent FEAT_HDBSS leaves
      // architectural zero padding; where present the old kernel poisons both.
      && SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(
        hdbssbrEL2: probe_evidence(228), hdbssprodEL2: probe_evidence(229))
      // VPIDR/VMPIDR are virtual processor identity, but their neutral
      // boundary is the physical identity pair rather than zero. The old
      // kernel writes exact complements before jumping.
      && SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: probe_evidence(212), vmpidrEL2: probe_evidence(213),
        midrEL1: probe_evidence(214), mpidrEL1: probe_evidence(215))
      // RAS virtual error syndrome is dormant exception evidence of the
      // stopped machine; absent RAS leaves architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(
        vdisrEL2: probe_evidence(216), vsesrEL2: probe_evidence(217))
      // VNCR_EL2 is a dormant memory cursor for nested register redirection;
      // absent FEAT_NV2 leaves architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64NestedVirtualizationControlNeutral(
        vncrEL2: probe_evidence(218))
      // HCRX_EL2 is the extended hypervisor-control half of the same dormant
      // machine file; absent FEAT_HCX leaves architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(
        hcrxEL2: probe_evidence(211))
      // Fine-grained trap controls are machine-wide hypervisor policy even
      // though no lower-exception-level machine survives the handoff. The
      // old kernel poisons every implemented word; absent FGT, AMU or FGT2
      // surfaces remain architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64FineGrainedTrapControlNeutral(
        hfgrtrEL2: probe_evidence(200), hfgwtrEL2: probe_evidence(201),
        hfgitrEL2: probe_evidence(202), hdfgrtrEL2: probe_evidence(203),
        hdfgwtrEL2: probe_evidence(204), hafgrtrEL2: probe_evidence(205),
        hfgrtr2EL2: probe_evidence(206), hfgwtr2EL2: probe_evidence(207),
        hfgitr2EL2: probe_evidence(208), hdfgrtr2EL2: probe_evidence(209),
        hdfgwtr2EL2: probe_evidence(210))
      // The virtual CPU-interface file is physical hypervisor state even
      // though its contents describe a stopped virtual machine. Its control,
      // list and active-priority words therefore cross the handoff exactly
      // like the machine-wide interrupt-file state of the other ISAs.
      && SoftRebootTrampolineEntryControl.aarch64InterruptVirtualizationNeutral(
        ichHCREL2: probe_evidence(181), ichVMCREL2: probe_evidence(182),
        listRegisterOr: probe_evidence(183), activePriorityOr: probe_evidence(184),
        listRegisterCount: probe_evidence(179), preemptionBitCount: probe_evidence(180))
      // The physical CPU-interface file is per-CPU system-register state,
      // not the memory-mapped distributor device state of the step-3
      // quiesce: group enables, the priority mask, binary points and the
      // writeable control composition are the replaced kernel's interrupt
      // policy, and the implementation-width OR-reduced active-priority
      // words are preemption state of a machine the handoff released.
      && SoftRebootTrampolineEntryControl.aarch64InterruptControlNeutral(
        iccIGRPEN0EL1: probe_evidence(185), iccIGRPEN1EL1: probe_evidence(186),
        iccPMREL1: probe_evidence(187), iccBPR0EL1: probe_evidence(188),
        iccBPR1EL1: probe_evidence(189), iccCTLREL1: probe_evidence(190),
        activePriorityOr: probe_evidence(191))
      // A PMU counter or sticky overflow need not be running user code to be
      // execution-control residue: it can interrupt the first kernel that
      // unmasks or republishes the performance-monitor interrupt.
      && SoftRebootTrampolineEntryControl.aarch64PerformanceMonitorNeutral(
        pmcrEL0: probe_evidence(139), counterEnable: probe_evidence(140),
        interruptEnable: probe_evidence(141), overflowStatus: probe_evidence(142),
        userEnable: probe_evidence(143), pmuEvidence: probe_evidence(144))
      // AMUSERENR is the activity-monitor half of the user performance-
      // evidence boundary. The probe poisons its user grant where the
      // architectural counter implementation exists; counter operation
      // itself is platform-owned and remains outside the sample.
      && SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(
        amuserenrEL0: probe_evidence(238))
      // MPAM0/MPAM1/MPAM2 are resource-allocation composition rather than
      // inert performance counters: surviving partition and monitor-group
      // selection can decide cache and bandwidth ownership across the
      // handoff. The probe poisons the live, dormant, stopped-thread and
      // implemented virtual-mapping words where MPAM exists; absent or
      // non-HCR surfaces supply architectural zero padding.
      && SoftRebootTrampolineEntryControl.aarch64MemoryPartitioningNeutral(
        mpamEvidence: probe_evidence(280), el3Evidence: probe_evidence(297),
        mpamv2Evidence: probe_evidence(298), mpamidrEL1: probe_evidence(281),
        mpam0EL1: probe_evidence(282), mpam2EL2: probe_evidence(283),
        mpam1EL12: probe_evidence(284), mpamsmEL1: probe_evidence(285),
        mpamhcrEL2: probe_evidence(286), mpamvpmvEL2: probe_evidence(287),
        vpmCount: Int(probe_evidence(288)),
        mpamctl2EL2: probe_evidence(305), mpamctl1EL12: probe_evidence(306),
        mpamvidcrEL2: probe_evidence(307), mpamvidsrEL2: probe_evidence(308),
        virtualPartitionMaps: virtualPartitionMaps)
      && SoftRebootTrampolineEntryControl.aarch64MemoryBandwidthNeutral(
        bandwidthEvidence: probe_evidence(299) == 0 ? 0 : 1,
        mpamidrEL1: probe_evidence(281), mpambwidrEL1: probe_evidence(299),
        mpambw0EL1: probe_evidence(300), mpambw2EL2: probe_evidence(301),
        mpambw1EL12: probe_evidence(302), mpambwsmEL1: probe_evidence(303),
        mpambwcapEL2: probe_evidence(304))
      && SoftRebootTrampolineEntryControl.aarch64PACKeyBankNeutral(
        apiaLow: probe_evidence(8), apiaHigh: probe_evidence(9),
        apibLow: probe_evidence(10), apibHigh: probe_evidence(11),
        apdaLow: probe_evidence(12), apdaHigh: probe_evidence(13),
        apdbLow: probe_evidence(14), apdbHigh: probe_evidence(15),
        apgaLow: probe_evidence(16), apgaHigh: probe_evidence(17))
      // MDSCR's execution-control bits, MDCR_EL2, the debug locks and every
      // implemented indexed breakpoint/watchpoint control and address word
      // are the replaced kernel's hardware-debug residue. Entries above the
      // implementation's resource counts are unobservable padding in the
      // fixed-width sample.
      && SoftRebootTrampolineEntryControl.aarch64DebugControlNeutral(
        mdscrEL1: probe_evidence(53), mdcrEL2: probe_evidence(120),
        osdlrEL1: probe_evidence(121), oslsrEL1: probe_evidence(122),
        breakpointCount: Int(probe_evidence(118)), watchpointCount: Int(probe_evidence(119)),
        breakpointControls: breakpointControls, breakpointValues: breakpointValues,
        watchpointControls: watchpointControls, watchpointValues: watchpointValues)
      // The hypervisor and architectural countdown timers are countdown
      // execution control: ENABLE and IMASK must be clear in all four
      // control registers, while a met condition's read-only ISTATUS is
      // outside the contract.
      && SoftRebootTrampolineEntryControl.aarch64TimerControlNeutral(
        cnthp: probe_evidence(123), cnthv: probe_evidence(124),
        cntp: probe_evidence(125), cntv: probe_evidence(126))
      // VBAR_EL2 chooses where even a synchronous exception continues when
      // interrupts are masked; VBAR_EL12 is the dormant non-host half of the
      // same exception-control composition. Both must be the trampoline's
      // fail-closed zero, not vectors of the kernel whose memory this
      // handoff released.
      && SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
        vbarEL2: probe_evidence(127), vbarEL12: probe_evidence(251))
      // The branch handoff carries no live exception frame. The four live
      // host bank words and their four dormant non-host EL12 halves are
      // poisoned positive immediately before the jump and must be exact
      // zero here rather than inherited evidence of the replaced machine.
      && SoftRebootTrampolineEntryControl.aarch64ExceptionStateNeutral(
        spsrEL2: probe_evidence(267), elrEL2: probe_evidence(268),
        esrEL2: probe_evidence(269), farEL2: probe_evidence(270),
        spsrEL12: probe_evidence(271), elrEL12: probe_evidence(272),
        esrEL12: probe_evidence(273), farEL12: probe_evidence(274))
      // Auxiliary fault status is implementation-defined syndrome but not
      // machine-neutral residue: both live words and both dormant EL12
      // halves are poisoned before the jump and must be exact zero here.
      && SoftRebootTrampolineEntryControl.aarch64AuxiliaryFaultStatusNeutral(
        afsr0EL2: probe_evidence(275), afsr1EL2: probe_evidence(276),
        afsr0EL12: probe_evidence(277), afsr1EL12: probe_evidence(278))
      // DISR_EL1 is the host machine's physical deferred-error syndrome,
      // distinct from the virtual error-injection pair. RAS absence leaves
      // architectural zero padding; presence poisons the word before jumping.
      && SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(
        disrEL1: probe_evidence(279))
      // CNTHCTL_EL2 is the live EL0 counter/timer grant in the fixed EL2&0
      // host regime. CNTKCTL_EL1 is the dormant non-host half of the same
      // replaced-kernel policy. Both must be fail-closed zero.
      && SoftRebootTrampolineEntryControl.aarch64CounterAccessNeutral(
        cnthctlEL2: probe_evidence(128), cntkctlEL1: probe_evidence(129))
  }
  func entryBlock() -> UInt64 { probe_evidence(3) }

#elseif arch(x86_64)
  @_extern(c, "probe_in32") func probe_in32(_ port: UInt64) -> UInt64
  @_extern(c, "probe_read32") func probe_read32(_ address: UInt64) -> UInt64
  @_extern(c, "probe_write32") func probe_write32(_ address: UInt64, _ value: UInt64)
  @_extern(c, "probe_gigabyte_pages") func probe_gigabyte_pages() -> UInt64
  @_extern(c, "probe_ap_stub") func probe_ap_stub() -> UInt64
  @_extern(c, "probe_ap_stub_end") func probe_ap_stub_end() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)

  /// PVH hands over a start-info structure whose sixth quadword is the RSDP.
  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) {
    let info = probe_evidence(0)
    let rsdp = memory(info, 48).loadUnaligned(fromByteOffset: 40, as: UInt64.self)
    return (rsdp == 0 ? 0xe_0000 : rsdp, 0)
  }

  /// Long mode with paging is already what the boot code established. The
  /// time-stamp counter is calibrated against the ACPI timer (3,579,545 Hz,
  /// 24 bits wide at port 0x608 on this machine).
  func enterOldKernelState() {
    let first = probe_in32(0x608) & 0xff_ffff
    let start = probe_ticks()
    while (probe_in32(0x608) &- first) & 0xff_ffff < 35_795 {}
    setState(.clockHz, (probe_ticks() &- start) * 100)
  }

  var counterAddress: UInt64 { 0x9000 }
  func counter() -> UInt64 { probe_read32(counterAddress) }
  /// Whether the stub counts within `window`. A host under load may not
  /// schedule the emulated processor for a while, so a running processor
  /// is given a generous window and a held one is watched for as long.
  func counterAdvances(within window: UInt64 = 500_000_000) -> Bool {
    let before = counter()
    let start = nanoseconds()
    while nanoseconds() &- start < window {
      if counter() != before { return true }
    }
    return false
  }

  /// INIT, then two start-up messages naming the page the stub was copied
  /// to. INIT is an assert of a level-triggered interrupt (`0xc500` in the
  /// interrupt command register); writing it as edge-triggered leaves whether
  /// the application processor resets at all to the emulator. The stub counts
  /// in real mode for as long as it runs.
  func startSecondary() -> Bool {
    setState(.secondary, 1)
    let stub = memory(probe_ap_stub(), Int(probe_ap_stub_end() - probe_ap_stub()))
    let low = memory(0x8000, stub.count)
    for i in 0..<stub.count { low[i] = stub[i] }
    probe_write32(counterAddress, 0)
    let apic: UInt64 = 0xfee0_0000
    probe_write32(apic + 0x310, 1 << 24)
    probe_write32(apic + 0x300, 0xc500)
    busyWait(nanoseconds: 10_000_000)
    for _ in 0..<2 {
      probe_write32(apic + 0x310, 1 << 24)
      probe_write32(apic + 0x300, 0x4608)
      busyWait(nanoseconds: 1_000_000)
    }
    return counterAdvances()
  }

  /// INIT returns an application processor to wait-for-SIPI. The reset is
  /// acted on when the emulated processor runs, which a loaded host may not
  /// schedule at once; a processor that does not count for the quiet window
  /// within a second is held.
  func parkSecondary() -> Bool {
    let apic: UInt64 = 0xfee0_0000
    probe_write32(apic + 0x310, 1 << 24)
    probe_write32(apic + 0x300, 0xc500)
    let start = nanoseconds()
    while nanoseconds() &- start < 1_000_000_000 {
      if !counterAdvances(within: 50_000_000) { return true }
    }
    return false
  }

  func secondaryHeld() -> Bool { !counterAdvances(within: 50_000_000) }
  func secondaryRunning() -> Bool { counterAdvances() }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func gigabytePages() -> Bool { probe_gigabyte_pages() != 0 }
  func translationPages() -> UInt64 {
    x64IdentityRootPages(limit: 1 << 32, gigabytePages: gigabytePages()) ?? 0
  }
  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {}

  /// Physical memory as the processor's translation of it is identity.
  struct PhysicalMemory: ByteSource {
    func byteCount() -> UInt64 { 1 << 32 }
    func byteAt(_ offset: UInt64) -> UInt8 {
      offset == 0 ? 0 : memory(offset, 1)[0]
    }
  }

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // rax is the trampoline's branch-register residue and rdi is the block
    // argument; every other non-argument integer register must be zero.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<14 { residue[index] = probe_evidence(UInt64(7 + index)) }
    var controlMSRs = InlineArray<16, UInt64>(repeating: 0)
    for index in controlMSRs.indices { controlMSRs[index] = probe_evidence(UInt64(27 + index)) }
    return x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: probe_evidence(1), cr3: probe_evidence(2), cr4: probe_evidence(3),
        efer: probe_evidence(4), rflags: probe_evidence(5), rdi: probe_evidence(0),
        tbibPhysical: block, codeSegmentIs64Bit: probe_evidence(6) & (1 << 21) != 0),
      loadedImageExtents: images, physicalMemory: PhysicalMemory())
      // CET, FRED event delivery, pointer masking, segment-control access,
      // the protection-key, supervisor access and write-enforcement controls,
      // LA57, PCIDE and PGE are the security, mode and translation-caching
      // state the trampoline clears; CR0's cache-control bits are the memory
      // controls of the same boundary, CR3 must carry only the root address
      // and the RFLAGS control bits are the pre-jump helper's exact word.
      && SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: probe_evidence(1), cr3: probe_evidence(2), cr4: probe_evidence(3),
        efer: probe_evidence(4), rflags: probe_evidence(5))
      // VM_HSAVE_PA is dormant AMD host-state ownership: closing SVME alone
      // would leave the save-area pointer whose nonzero value the entered
      // kernel's cold-start activation must refuse as pre-existing ownership.
      && SoftRebootTrampolineEntryControl.x64VirtualizationHostStateNeutral(
        vmHsavePA: probe_evidence(102))
      && SoftRebootTrampolineEntryControl.x64ControlFlowMSRNeutral(controlMSRs)
      // DR7 and DR0 through DR3 are the replaced kernel's hardware-breakpoint
      // enables and address residue; DR6 is transient architectural status
      // rather than an enable and is deliberately outside the predicate.
      && SoftRebootTrampolineEntryControl.x64DebugControlNeutral(
        dr0: probe_evidence(22), dr1: probe_evidence(23), dr2: probe_evidence(24),
        dr3: probe_evidence(25), dr7: probe_evidence(26))
      // CR2 is architectural evidence of the most recent page fault. The
      // probe writes one positive canonical address immediately before the
      // jump; zero at entry proves that memory-naming residue did not cross.
      && SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(
        cr2: probe_evidence(156))
      // CR8 is the processor's interrupt-priority acceptance mask, a control
      // register rather than local-APIC device state. The probe arms the
      // maximum priority immediately before jumping; zero at entry proves
      // the replaced kernel's priority filtering did not cross into the
      // entered kernel's interrupt composition.
      && SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(
        cr8: probe_evidence(157))
      // The TSC-deadline word is the replaced kernel's countdown execution
      // control; a machine without the mode contributes zero padding.
      && SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: probe_evidence(43))
      // TSC_ADJUST is the same logical processor's machine-visible time-base
      // residue; a machine without the mechanism contributes zero padding.
      && SoftRebootTrampolineEntryControl.x64TscAdjustNeutral(adjust: probe_evidence(64))
      // TSC_AUX is the replaced kernel's RDTSCP/RDPID-visible
      // processor-identity composition rather than reset-independent machine
      // information.
      && SoftRebootTrampolineEntryControl.x64TscAuxNeutral(aux: probe_evidence(65))
      // IDTR controls synchronous exceptions and NMI even while ordinary
      // interrupts are masked. Its null base and limit are fail-closed proof
      // that control cannot continue through a table of the released kernel.
      && SoftRebootTrampolineEntryControl.x64InterruptVectorNeutral(
        idtBase: probe_evidence(44), idtLimit: probe_evidence(45))
      // GDTR, the FS/GS bases and the syscall/sysenter MSRs are likewise
      // entry-control ownership even though user execution has already
      // stopped; they must be the trampoline's inert zero composition.
      && SoftRebootTrampolineEntryControl.x64DescriptorTableNeutral(
        gdtBase: probe_evidence(46), gdtLimit: probe_evidence(47))
      && SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(
        fsBase: probe_evidence(48), gsBase: probe_evidence(49), kernelGSBase: probe_evidence(50))
      && SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(
        star: probe_evidence(51), lstar: probe_evidence(52), sfmask: probe_evidence(54))
      // CSTAR is AMD's compatibility-SYSCALL target and SYSENTER is Intel's
      // independent long-mode user-entry file. SCE covers neither mechanism;
      // words outside the executing vendor's live surface are zero padding in
      // the same first-instruction ownership proof.
      && SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
        cstar: probe_evidence(53), sysenterCS: probe_evidence(61),
        sysenterESP: probe_evidence(62), sysenterEIP: probe_evidence(63))
      // Branch-prediction control is fail-closed residue of the opposite
      // polarity: the stationary barriers enumerated by the machine are on,
      // with no other SPEC_CTRL policy or missing Automatic IBRS state.
      && SoftRebootTrampolineEntryControl.x64SpeculationControlNeutral(
        specCtrl: probe_evidence(55), capabilities: probe_evidence(56),
        efer: probe_evidence(4))
      // XCR0 is exact boot state, not zero residue: only x87 is enabled at
      // architectural reset, while SSE/AVX and every optional component are
      // published by the entered kernel's own vector composition. IA32_XSS
      // independently controls supervisor components and must be zero.
      && SoftRebootTrampolineEntryControl.x64ExtendedStateControlNeutral(xcr0: probe_evidence(57))
      && SoftRebootTrampolineEntryControl.x64SupervisorExtendedStateControlNeutral(
        xss: probe_evidence(58))
      && SoftRebootTrampolineEntryControl.x64ExtendedStateFaultControlNeutral(
        xfd: probe_evidence(59))
      // XFD_ERR is the sticky answer left by a first-use fault the stopped
      // thread already consumed. It is sampled independently because the
      // control reset does not retract evidence of that fault.
      && SoftRebootTrampolineEntryControl.x64ExtendedStateFaultEvidenceNeutral(
        xfdError: probe_evidence(103))
      // x87/SSE reset controls are exact nonzero values, while every byte of
      // the physical x87/MMX storage file and the xmm/ymm/zmm/opmask lane
      // files is OR-reduced to zero. The old
      // kernel poisons the ordinary lanes unconditionally and the wider or
      // optional lanes wherever the machine enumerates them, then narrows
      // XCR0 so only physical erasure by the trampoline can produce zero.
      && SoftRebootTrampolineEntryControl.x64VectorStateNeutral(
        x87Control: probe_evidence(90), x87Status: probe_evidence(91),
        x87Tag: probe_evidence(92), mxcsr: probe_evidence(93),
        x87ExceptionOr: probe_evidence(101), x87DataOr: probe_evidence(100),
        xmmOr: probe_evidence(94), ymmOr: probe_evidence(95),
        zmmOr: probe_evidence(96), opmaskOr: probe_evidence(97))
      // PKRU is per-thread user-page policy outside the fixed ordinary
      // vector image; the AMX tile configuration decides the meaning of any
      // later tile data even though the data file itself is released.
      && SoftRebootTrampolineEntryControl.x64UserProtectionKeyStateNeutral(
        pkru: probe_evidence(98))
      && SoftRebootTrampolineEntryControl.x64AMXTileControlNeutral(
        tileConfigurationOr: probe_evidence(99))
      // IA32_PKRS is dormant supervisor-page access policy: inactive while
      // PKS is clear, but live again if the entered kernel republishes PKS.
      && SoftRebootTrampolineEntryControl.x64ProtectionKeyControlNeutral(pkrs: probe_evidence(60))
      // IA32_PAT is the memory-type composition behind every page-table
      // memory-type index. CPUID evidence decides whether zero is absent-
      // feature padding; with PAT present the sample is exactly reset state.
      && SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(
        pat: probe_evidence(67), patEvidence: probe_evidence(66))
      // Fixed/global enables, sticky overflow state, OR-reduced implemented
      // event selectors and dormant PEBS/IBS composition are active execution
      // control or memory-writing machinery of the replaced kernel. The mask
      // is CPUID-derived machine evidence; words for a vendor or mechanism
      // the machine does not implement remain zero padding.
      && SoftRebootTrampolineEntryControl.x64PerformanceMonitorNeutral(
        fixedControl: probe_evidence(68), globalControl: probe_evidence(69),
        overflowStatus: probe_evidence(70), overflowCounterMask: probe_evidence(71),
        eventSelectOr: probe_evidence(72), pebsEnable: probe_evidence(73),
        pebsDataConfiguration: probe_evidence(74), debugStoreArea: probe_evidence(75),
        ibsOpControl: probe_evidence(76))
      // HFI is asynchronous feedback hardware can write into memory
      // independently of interrupt masking. The valid pointer and enable are
      // therefore ownership evidence rather than power-policy residue that
      // may cross the jump.
      && SoftRebootTrampolineEntryControl.x64HardwareFeedbackControlNeutral(
        pointer: probe_evidence(104), configuration: probe_evidence(105))
      // Thread Director's logical-processor enable is live scheduler
      // classification ownership. Zero also clears the accumulated execution
      // history; read-only class feedback is not independent control.
      && SoftRebootTrampolineEntryControl.x64ThreadDirectorControlNeutral(
        control: probe_evidence(134))
      // The user-interrupt MSR file is per-thread pending state, receiving
      // composition, posted-notification memory ownership and sender routing;
      // UIF is the independent delivery mask outside that MSR file. Clearing
      // CR4.UINTR stops delivery without erasing either side. Absent
      // implementations contribute zero padding.
      && SoftRebootTrampolineEntryControl.x64UserInterruptControlNeutral(
        request: probe_evidence(106), handler: probe_evidence(107),
        stackAdjust: probe_evidence(108), misc: probe_evidence(109),
        postedInterrupt: probe_evidence(110), targetTable: probe_evidence(111),
        flag: probe_evidence(112))
      // APX extends the integer lane file beyond R15. The old kernel poisons
      // every extended register while the complete component mask is open,
      // then narrows XCR0; zero can therefore come only from physical erasure,
      // never merely from closing component 19.
      && SoftRebootTrampolineEntryControl.x64APXRegisterStateNeutral(
        extendedRegisterOr: probe_evidence(113))
      // UMWAIT policy and user-monitor microcode controls are power, latency
      // and mitigation decisions of the replaced kernel. Support words make
      // absence exact rather than letting zero padding masquerade as policy.
      && SoftRebootTrampolineEntryControl.x64UserWaitControlNeutral(
        umwaitControl: probe_evidence(114),
        ignoreUserMonitor: probe_evidence(116), ignoreUserMonitorSupport: probe_evidence(115),
        monitorMitigation: probe_evidence(118), monitorMitigationSupport: probe_evidence(117))
      // SRBDS, vulnerable-TSX development, fill-buffer-clear and GDS control
      // bits are the replaced kernel's side-channel policy in the same mixed
      // microcode register.
      // They must be clear while the lock bit and unrelated options remain
      // outside the exact-zero ownership proof.
      && SoftRebootTrampolineEntryControl.x64MicrocodeMitigationControlNeutral(
        control: probe_evidence(153), support: probe_evidence(152))
      // IA32_PQR_ASSOC is the live monitoring/allocation association of the
      // logical processor itself. The probe derives a valid nonzero RMID or
      // class from the implementation's CPUID width where one exists; zero at
      // entry proves the old kernel's resource-control ownership did not cross.
      && SoftRebootTrampolineEntryControl.x64ResourceControlAssociationNeutral(
        association: probe_evidence(154))
      // The monitoring selector is the query cursor paired with that
      // association. A valid positive event/RMID selection is armed where the
      // implementation width permits one; exact zero is the reset selection.
      && SoftRebootTrampolineEntryControl.x64ResourceMonitorSelectionNeutral(
        selection: probe_evidence(155))
      // PASID is live shared-addressing identity and IA32_BNDCFGS names a
      // privileged supervisor bounds directory; neither is erased by narrowing
      // XSAVE component control.
      && SoftRebootTrampolineEntryControl.x64PASIDStateNeutral(pasid: probe_evidence(119))
      && SoftRebootTrampolineEntryControl.x64MPXSupervisorControlNeutral(
        boundsConfiguration: probe_evidence(120))
      // The user MPX component pair is independent live XSAVE state: four
      // bound registers plus BNDCFGU/BNDSTATUS. The old kernel loads nonzero
      // bounds and an enabled user configuration before narrowing XCR0, so
      // zero component reductions here are evidence of architectural
      // initialization rather than component-mask closure.
      && SoftRebootTrampolineEntryControl.x64MPXUserStateNeutral(
        boundRegistersOr: probe_evidence(121), boundsControlStatusOr: probe_evidence(122))
      // Hardware duty cycling can force-idle processors and block per-thread
      // participation. Zero package ownership plus the architectural per-thread
      // default of one is the control-free handoff, not a power policy chosen
      // for the entered kernel.
      && SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
        packageControl: probe_evidence(123), threadControl: probe_evidence(124),
        hardwareDutyCycleSupport: probe_evidence(125))
      // IA32_HWP_REQUEST is live per-processor performance and energy policy
      // as well as supervisor XSAVE component 16. The exact architectural
      // initial constant is required on the complete machine contract.
      && SoftRebootTrampolineEntryControl.x64HardwarePStateRequestNeutral(
        request: probe_evidence(127), hardwarePStateSupport: probe_evidence(126))
      // IA32_HWP_REQUEST_PKG is shared package policy with the same control-free
      // autonomous request shape, while IA32_HWP_INTERRUPT owns a live thermal-vector
      // interrupt source until both enables are zero. The package proof uses
      // exact support because its architectural initial value is nonzero.
      && SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
        packageRequest: probe_evidence(129), packageRequestSupport: probe_evidence(128),
        interruptEnable: probe_evidence(130))
      // IA32_HWP_CTL bit zero reverses the package-control meaning of every
      // later thread request. It is persistent routing ownership independent
      // of the request values themselves; exact zero is the reset polarity.
      && SoftRebootTrampolineEntryControl.x64HardwarePStateControlNeutral(
        control: probe_evidence(133))
      // IA32_HWP_STATUS is the RWC0 notification handshake for the replaced
      // kernel's HWP composition, while the underlying thermal and electrical
      // evidence remains in IA32_THERM_STATUS. Hardware alone sets the
      // feedback bits, so the probe validates the exact reset handoff rather
      // than manufacturing a positive fixture.
      && SoftRebootTrampolineEntryControl.x64HardwarePStateFeedbackNeutral(
        status: probe_evidence(151))
      // IA32_ENERGY_PERF_BIAS is a separate per-logical-processor power and
      // latency preference. HWP neutralisation does not erase this dormant or
      // active bias, so exact zero is required wherever the mechanism exists;
      // absent implementations retain zero padding.
      && SoftRebootTrampolineEntryControl.x64EnergyPerformanceBiasNeutral(bias: probe_evidence(131))
      // IA32_CLOCK_MODULATION's enable and duty-cycle bits are live software
      // clock throttling of the replacement logical processor. Thermal status
      // and interrupt delivery are outside this ownership sample; the control
      // word itself must be exactly the disabled handoff.
      && SoftRebootTrampolineEntryControl.x64ClockModulationControlNeutral(
        modulation: probe_evidence(132))
      // LIMIT_CPUID and XD_DISABLE are enumeration ownership rather than
      // ordinary mixed IA32_MISC_ENABLE state: while either is set, neither
      // the copied trampoline nor the entered kernel can trust the feature
      // leaves used for every later ownership proof. The old kernel arms them
      // only after its own feature poisoning; the entered kernel isolates
      // those bits while firmware and power bits in the same MSR remain
      // outside the exact-zero contract.
      && SoftRebootTrampolineEntryControl.x64CPUIDEnumerationControlNeutral(
        miscEnable: probe_evidence(147))
      // Split-lock and UC-lock disable are execution-control ownership in a
      // mixed model-specific MSR. The support words select exactly the
      // architectural controls the machine enumerates; unrelated
      // implementation bits remain outside the proof.
      && SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
        memoryControl: probe_evidence(148), splitLockSupport: probe_evidence(149),
        ucLockSupport: probe_evidence(150))
      // Thermal interrupt generation enables are live interrupt ownership:
      // masking the thermal LVT does not retract generation control the
      // entered kernel has not yet audited. Zero is the architectural reset
      // handoff; absent facilities contribute zero padding.
      && SoftRebootTrampolineEntryControl.x64ThermalInterruptControlNeutral(
        control: probe_evidence(145), packageControl: probe_evidence(146))
      // Machine-check CTL/CTL2 banks, global reporting, LMCE routing and the
      // CR4 master enable decide which later errors interrupt execution and
      // where. Width-exact zero control reductions close that reporting
      // ownership without consuming the hardware error evidence held in the
      // status, address and miscellaneous banks.
      && SoftRebootTrampolineEntryControl.x64MachineCheckControlNeutral(
        machineCheckSupport: probe_evidence(135), bankCount: probe_evidence(136),
        globalControl: probe_evidence(137), controlOr: probe_evidence(138),
        correctedInterruptSupport: probe_evidence(139),
        correctedInterruptControlOr: probe_evidence(140),
        localMachineCheckSupport: probe_evidence(141),
        localMachineCheckControl: probe_evidence(142),
        cr4Enable: probe_evidence(143))
      // The same positive poison puts threshold bit zero in every CTL2 bank.
      // Firmware threshold composition is not neutralized away with the CMCI
      // enable: where CTL2 exists every poisoned bit must still be present.
      && (probe_evidence(139) == 0 || probe_evidence(144) == 1)
      // Branch-trace generation shares the debug-store area proof above;
      // IA32_DEBUGCTL itself, architectural LBR control/depth, OR-reduced
      // implemented entries and the Last Event Record are explicit
      // execution-history ownership. The maximum depth is CPUID-derived
      // machine evidence, while absent vendor or feature surfaces are zero
      // padding. The old kernel arms nonzero inert controls and records
      // immediately before jumping where the machine enumerates them.
      && SoftRebootTrampolineEntryControl.x64BranchRecordNeutral(
        debugControl: probe_evidence(84), lbrControl: probe_evidence(85),
        lbrDepth: probe_evidence(86), maximumDepth: probe_evidence(87),
        lbrRecordOr: probe_evidence(88), lerRecordOr: probe_evidence(89))
      // Processor-trace control, output cursor, CR3 filter, OR-reduced
      // implemented address filters/trigger configuration and normalized status
      // are asynchronous execution/memory ownership. Neutral output-cursor
      // evidence is the architectural 0x7f reset low bits; control, output,
      // filter, trigger, TriggerEn and every writable status bit are zero,
      // while processor-owned inactive FilterEn/ContextEn indications are
      // excluded architecturally. The old kernel arms nonzero dormant
      // composition where the machine has Intel PT; absent surfaces remain
      // zero padding.
      && SoftRebootTrampolineEntryControl.x64ProcessorTraceControlNeutral(
        control: probe_evidence(77), status: probe_evidence(78),
        outputBase: probe_evidence(79), outputMaskPointers: probe_evidence(80),
        cr3Match: probe_evidence(81), addressFilterOr: probe_evidence(82),
        triggerConfigOr: probe_evidence(83))
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
  }
  func entryBlock() -> UInt64 { probe_evidence(0) }

#else
  @_extern(c, "probe_sbi") func probe_sbi(
    _ ext: UInt64, _ fid: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> Int64
  @_extern(c, "probe_mmu_on") func probe_mmu_on(_ table: UInt64)
  @_extern(c, "probe_table") func probe_table() -> UInt64
  @_extern(c, "probe_secondary_entry") func probe_secondary_entry() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)

  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) { (0, probe_evidence(1)) }

  /// Sv39 with 1 GiB leaves mapping the low 4 GiB at their own addresses.
  func enterOldKernelState() {
    setState(.clockHz, 10_000_000)  // the machine's timebase
    setState(.bootProcessor, probe_evidence(0))
    let table = memory(probe_table(), 4096)
    for i in 0..<4096 { table[i] = 0 }
    for i in UInt64(0)..<4 {
      table.storeBytes(of: (i << 28) | 0xcf, toByteOffset: Int(i) * 8, as: UInt64.self)
    }
    probe_mmu_on(probe_table())
  }

  var hsm: UInt64 { 0x48_534d }
  func startSecondary() -> Bool {
    let other = 1 - state(.bootProcessor)
    setState(.secondary, other)
    // Also for a processor started again after it was parked.
    setState(.parkRequest, 0)
    setState(.secondaryAlive, 0)
    guard probe_sbi(hsm, 0, other, probe_secondary_entry(), stateAddress) == 0 else { return false }
    let start = nanoseconds()
    while state(.secondaryAlive) == 0 {
      if nanoseconds() &- start > 2_000_000_000 { return false }
    }
    return probe_sbi(hsm, 2, other, 0, 0) == 0
  }

  func parkSecondary() -> Bool {
    setState(.parkRequest, 1)
    let start = nanoseconds()
    while probe_sbi(hsm, 2, state(.secondary), 0, 0) != 1 {
      if nanoseconds() &- start > 1_000_000_000 { return false }
    }
    return true
  }

  func secondaryHeld() -> Bool { probe_sbi(hsm, 2, state(.secondary), 0, 0) == 1 }
  func secondaryRunning() -> Bool { probe_sbi(hsm, 2, state(.secondary), 0, 0) == 0 }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func translationPages() -> UInt64 { 0 }
  func gigabytePages() -> Bool { false }
  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {}

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // t2 is the trampoline's branch-register residue while a0 and a1 are
    // the architectural hart and block arguments; every other non-argument
    // integer register must be zero.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<28 { residue[index] = probe_evidence(UInt64(5 + index)) }
    let preJumpInstret = state(.rv64PreJumpInstret)
    let enteredInstret = probe_evidence(48)
    guard enteredInstret >= preJumpInstret, enteredInstret - preJumpInstret >= 5,
      state(.rv64BranchHistoryIterations) <= UInt64(UInt16.max),
      state(.rv64ReturnStackDepth) <= UInt64(UInt16.max)
    else { return false }
    // The two samples are the same instruction on both sides, so their own
    // retirement cancels. What remains outside the copied trampoline is
    // exactly five instructions: the post-sample store and jump into the
    // copy, the two-instruction medany `lla` at entry and the store that
    // preserves t1's residue before the counter sample uses that register.
    // The counter-read instructions themselves cancel.
    let trampolineInstructions = enteredInstret - preJumpInstret - 5
    return rv64KernelEntryStateValid(
      RV64KernelEntryEvidence(
        privilege: .supervisor, satp: probe_evidence(2), sstatus: probe_evidence(3),
        a0: probe_evidence(0), a1: probe_evidence(1), bootHartID: state(.bootProcessor),
        tbibPhysical: block))
      // senvcfg bits 33...32 (PMM), 7 (CBZE), 6 (CBCFE), 5...4 (CBIE),
      // 3 (SSE), 2 (LPE) and 0 (FIOM), together with
      // sstatus.UBE/SUM/MXR/SPELP/SDT, are the pointer-masking,
      // cache-maintenance access, I/O-fence ordering, control-flow,
      // supervisor user-access, executable-read, endianness and trap-edge
      // state the reserved trampoline must leave clear.
      && SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: probe_evidence(4), sstatus: probe_evidence(3))
      // FS/VS availability is not lane erasure. The old kernel fills every
      // scalar floating-point register and every byte of the vector file,
      // leaves valid nonzero vector controls and closes FS/VS again before
      // jumping; these reductions prove the trampoline erased the physical
      // lanes before restoring Dirty availability and the empty reset image.
      && SoftRebootTrampolineEntryControl.rv64FloatingPointVectorStateNeutral(
        floatingPointOr: probe_evidence(61), fcsr: probe_evidence(62),
        vectorOr: probe_evidence(63), vectorType: probe_evidence(64),
        vectorLength: probe_evidence(65), vectorStart: probe_evidence(66),
        vectorCSR: probe_evidence(67))
      // stvec chooses where even a synchronous exception continues while
      // interrupts are globally disabled, and sie is the old kernel's
      // interrupt-enable policy. Both must be the trampoline's fail-closed
      // zero rather than state that survives into the first trap window.
      && SoftRebootTrampolineEntryControl.rv64TrapControlNeutral(
        stvec: probe_evidence(43), sie: probe_evidence(44))
      // sscratch is the trap entry's user/kernel ownership word. The old
      // kernel leaves its live kernel stack pointer there before jumping;
      // only exact zero is the kernel-mode invariant the entered kernel may
      // inherit before publishing any trap or per-CPU composition.
      && SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(
        sscratch: probe_evidence(46))
      // sepc, scause and stval are live trap-frame attribution evidence of
      // the machine being replaced. The old kernel writes positive aligned
      // instruction, interrupt/cause and memory values immediately before
      // jumping; zero at entry proves the copied trampoline erased that
      // attribution before any entered-kernel diagnostic can inherit it.
      && SoftRebootTrampolineEntryControl.rv64SupervisorTrapFrameNeutral(
        sepc: probe_evidence(78), scause: probe_evidence(79), stval: probe_evidence(80))
      // stimecmp is live countdown ownership independent of the interrupt
      // mask. The old kernel arms an in-past compare before jumping; the
      // maximum unsigned word at entry proves the copied trampoline erased
      // that deadline into the architecture's fail-closed cursor rather than
      // merely preventing its immediate delivery.
      && SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(
        stimecmp: probe_evidence(83))
      // The mandatory H extension has no VMXON-like global enable. The exact
      // baseline is therefore VSXL=2 alone in hstatus, with no guest
      // second-stage translation or inherited delegation, interrupt pending/enable,
      // counter, environment or time control.
      && SoftRebootTrampolineEntryControl.rv64HypervisorControlNeutral(
        hstatus: probe_evidence(33), hgatp: probe_evidence(34), hedeleg: probe_evidence(35),
        hideleg: probe_evidence(36), hvip: probe_evidence(37), hie: probe_evidence(38),
        hcounteren: probe_evidence(39), henvcfg: probe_evidence(40), hgeie: probe_evidence(41),
        htimedelta: probe_evidence(42))
      // hscratch is live context-exchange memory ownership, not trap
      // control. The old kernel poisons it with an aligned nonzero word
      // before jumping; zero here proves no replaced-hypervisor context
      // becomes live with the first hypervisor trap after entry.
      && SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(
        hscratch: probe_evidence(87))
      // htval and htinst are the live hypervisor extension's additional
      // trap-attribution evidence, not virtual-supervisor bank state. The old
      // kernel arms a nonzero aligned address-shaped word and an instruction
      // bit pattern before jumping where the WARL registers retain them;
      // exact zero here proves that replaced-machine attribution cannot be
      // inherited before the first entered-kernel hypervisor trap.
      && SoftRebootTrampolineEntryControl.rv64HypervisorTrapEvidenceNeutral(
        htval: probe_evidence(81), htinst: probe_evidence(82))
      // hvien's first sample is compared with the entered probe's
      // write-ones/write-zero rediscovery. The old kernel arms all-ones
      // writable-enable residue before jumping. Equality proves every
      // writable enable was clear at entry and every surviving one is fixed
      // hardware policy; the probe restores vsie after the architectural
      // unspecified-bit edge before trusting the dormant bank.
      && SoftRebootTrampolineEntryControl.rv64VirtualInterruptEnableNeutral(
        hvien: probe_evidence(88), fixedOnes: probe_evidence(89))
      // hvictl and hviprio1/2 are AIA injection-control and priority policy
      // independent of hvip/hie. The old kernel arms a nonzero virtual-trap
      // control word and all-ones WARL priority residue before jumping; zero
      // here proves neither policy survives for a later virtual machine.
      && SoftRebootTrampolineEntryControl.rv64VirtualInterruptControlNeutral(
        hvictl: probe_evidence(84), hviprio1: probe_evidence(85),
        hviprio2: probe_evidence(86))
      // The physical virtual-supervisor register bank survives hypervisor
      // quiesce. The old kernel arms a valid nonzero dormant guest image,
      // including an in-past timer compare and an indirect pending-bank
      // cursor; only exact reset composition — UXL=2 alone in vsstatus and
      // zero in the other ten words — proves that no replaced-kernel guest
      // state becomes live with a later VM.
      && SoftRebootTrampolineEntryControl.rv64GuestSystemStateNeutral(
        vsstatus: probe_evidence(68), vsie: probe_evidence(69),
        vstvec: probe_evidence(70), vsscratch: probe_evidence(71),
        vsepc: probe_evidence(72), vscause: probe_evidence(73),
        vstval: probe_evidence(74), vsip: probe_evidence(75),
        vsatp: probe_evidence(76), vstimecmp: probe_evidence(77),
        vsiselect: probe_evidence(90))
      // scounteren is the supervisor half of the same counter grant and is
      // independent of hcounteren's hypervisor half above.
      && SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: probe_evidence(45))
      // sstateen and hstateen are the extension-state access boundary. Any
      // implemented grant left across the jump can expose state outside the
      // FS/VS context contract to user mode or to a later guest composition.
      && SoftRebootTrampolineEntryControl.rv64StateEnableControlNeutral(
        sstateen0: probe_evidence(49), sstateen1: probe_evidence(50),
        sstateen2: probe_evidence(51), sstateen3: probe_evidence(52),
        hstateen0: probe_evidence(53), hstateen1: probe_evidence(54),
        hstateen2: probe_evidence(55), hstateen3: probe_evidence(56))
      // The supervisor IMSIC file carries both interrupt policy and
      // unclaimed message state. The two array words are the entered
      // kernel's OR-reduction of the machine's four implemented even rv64
      // banks, so one surviving pending or enable bit anywhere is exact residue.
      && SoftRebootTrampolineEntryControl.rv64InterruptFileNeutral(
        delivery: probe_evidence(57), threshold: probe_evidence(58),
        pendingOr: probe_evidence(59), enableOr: probe_evidence(60),
        selector: probe_evidence(91))
      // Predictor state itself is architecturally unreadable. Under icount
      // the exact retired-instruction count of the copied trampoline is
      // execution evidence: even one missing overwrite iteration retires
      // three fewer instructions. The copied extent and overwrite depths
      // come from the trampoline's own linked image and shared constants.
      && SoftRebootTrampolineEntryControl.rv64PredictionOverwriteObserved(
        retiredInstructions: trampolineInstructions,
        copiedInstructions: state(.rv64TrampolineInstructions),
        branchHistoryIterations: UInt16(truncatingIfNeeded: state(.rv64BranchHistoryIterations)),
        returnStackDepth: UInt16(truncatingIfNeeded: state(.rv64ReturnStackDepth)),
        interruptBanks: 4)
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
  }
  func entryBlock() -> UInt64 { probe_evidence(1) }
#endif
