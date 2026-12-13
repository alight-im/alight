import TarwinUpdate
import Testing

@Suite struct TrampolineEntryStateTests {
  /// Each control-flow, privileged-access or stale translation bit the
  /// aarch64 trampoline owns independently makes an entry non-neutral;
  /// unrelated implemented state does not.
  @Test func aarch64NeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64Neutral(sctlrEL2: 0, pan: 0, tco: 0, gcscrEL2: 0, gcscre0EL1: 0))
    for bit in [0, 2, 10, 26, 27, 30, 31, 35, 36, 38, 39, 40, 41, 42, 43, 57] {
      #expect(
        !SoftRebootTrampolineEntryControl.aarch64Neutral(
          sctlrEL2: UInt64(1) << bit, pan: 0, tco: 0, gcscrEL2: 0, gcscre0EL1: 0))
    }
    // The instruction-cache enable is not old control-flow state: section
    // 6.6 requires cache coherency, not that instruction caching be off.
    #expect(
      SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 1 << 12, pan: 0, tco: 0, gcscrEL2: 0, gcscre0EL1: 0))
    // PAN and TCO are security state the entered kernel installs for itself.
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, pan: 1, tco: 0, gcscrEL2: 0, gcscre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, pan: 0, tco: 1, gcscrEL2: 0, gcscre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, pan: 0, tco: 0, gcscrEL2: 1, gcscre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, pan: 0, tco: 0, gcscrEL2: 0, gcscre0EL1: 1 << 63))
  }

  /// aarch64 user-access override is exact: the entered kernel must meet
  /// the architectural unprivileged-access meaning rather than the replaced
  /// kernel's privileged override, and reserved upper read state is not
  /// tolerated in the one-bit field.
  @Test func aarch64UserAccessOverrideNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(uao: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(uao: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(uao: 3))
    #expect(!SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(uao: 1 << 63))
  }

  /// aarch64 data-independent timing is exact: the entered kernel must not
  /// execute under a stopped thread's timing-policy selection, and reserved
  /// upper read state is not tolerated in the one-bit field.
  @Test func aarch64DataIndependentTimingNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(dit: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(dit: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(dit: 3))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(dit: 1 << 63))
  }

  /// Every aarch64 guarded-control-stack pointer is independently
  /// observable: one surviving memory cursor makes the handoff non-neutral.
  @Test func aarch64GCSPointerNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0, gcsprEL1: 0, gcsprEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0x1000, gcsprEL1: 0, gcsprEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0, gcsprEL1: 0x1800, gcsprEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0, gcsprEL1: 0, gcsprEL0: 0x2000))
    #expect(!SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0x1000, gcsprEL1: 0x1800, gcsprEL0: 0x2000))
  }

  /// The dormant non-host guarded-control-stack control is independent of
  /// the live host and stopped-user control words: one surviving enable,
  /// lock or trap-policy bit makes the handoff non-neutral.
  @Test func aarch64DormantGCSControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(gcscrEL12: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(gcscrEL12: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(gcscrEL12: 1 << 6))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(gcscrEL12: 1 << 63))
  }

  /// aarch64 stack ownership is exact: the host must select its dedicated
  /// EL2 bank and both lower banks' dormant machine and thread cursors must
  /// be empty. Reserved upper read state is not tolerated in the selection
  /// sample because the architectural field is one bit.
  @Test func aarch64StackOwnershipNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 0, spEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 0, spEL1: 0, spEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 3, spEL1: 0, spEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 0, spEL0: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 0, spEL0: 1 << 63))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 0, spEL1: 0, spEL0: 0x5151))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 1, spEL0: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 1 << 63, spEL0: 0))
  }

  /// Every aarch64 thread-identity register is independently observable:
  /// one surviving per-CPU or thread-local identity word is not neutral.
  @Test func aarch64ThreadIdentityNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0, tpidrEL0: 0, tpidrroEL0: 0, tpidr2EL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0x1000, tpidrEL1: 0, tpidrEL0: 0, tpidrroEL0: 0, tpidr2EL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0x1800, tpidrEL0: 0, tpidrroEL0: 0, tpidr2EL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0, tpidrEL0: 0x2000, tpidrroEL0: 0, tpidr2EL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0, tpidrEL0: 0, tpidrroEL0: 0x2800, tpidr2EL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0, tpidrEL0: 0, tpidrroEL0: 0, tpidr2EL0: 0x3000))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0x1000, tpidrEL1: 0x1800, tpidrEL0: 0x2000, tpidrroEL0: 0x2800, tpidr2EL0: 0x3000))
  }

  /// Context-identifier neutrality is exact in the live host and dormant
  /// non-host halves: one surviving process/context identity is not neutral.
  @Test func aarch64ContextIdentityNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(contextidrEL2: 0, contextidrEL12: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(contextidrEL2: 1, contextidrEL12: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(contextidrEL2: 0, contextidrEL12: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(contextidrEL2: 0x5351, contextidrEL12: 0x5351))
  }

  /// Software context-number neutrality is exact across the live host,
  /// dormant non-host and stopped-user halves: one surviving speculation
  /// context identity is not neutral.
  @Test func aarch64SoftwareContextNumberNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: 0, scxtnumEL12: 0, scxtnumEL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: 1, scxtnumEL12: 0, scxtnumEL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: 0, scxtnumEL12: 1, scxtnumEL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: 0, scxtnumEL12: 0, scxtnumEL0: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
        scxtnumEL2: 0x5352, scxtnumEL12: 0x5352, scxtnumEL0: 0x5352))
  }

  /// aarch64 speculative-store-bypass neutrality has fail-closed polarity:
  /// both the live PSTATE control and the exception-entry default must be set.
  @Test func aarch64SpeculationControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: 1 << 44, ssbs: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: 0, ssbs: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: 1 << 44, ssbs: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: 0, ssbs: 0))
  }

  /// The architectural aarch64 host regime is exact: the baseline bits must
  /// be present, while every inherited optional trap or vector encoding makes
  /// the handoff non-neutral.
  @Test func aarch64HostControlNeutralStateIsExact() {
    let host: UInt64 = (1 << 34) | (1 << 31) | (1 << 27)
    let vector: UInt64 = 3 << 20
    #expect(
      SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
        hcrEL2: host, cptrEL2: vector, cpacrEL1: vector))
    for bit in [0, 3, 4, 5, 8, 26, 28, 33, 35, 63] {
      #expect(
        !SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
          hcrEL2: host | (UInt64(1) << bit), cptrEL2: vector, cpacrEL1: vector))
    }
    for bit in [27, 31, 34] {
      #expect(
        !SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
          hcrEL2: host & ~(UInt64(1) << bit), cptrEL2: vector, cpacrEL1: vector))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
        hcrEL2: host, cptrEL2: 1 << 20, cpacrEL1: vector))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
        hcrEL2: host, cptrEL2: vector, cpacrEL1: vector | (3 << 16)))
  }

  /// Every one of the ten aarch64 PAC-key words is independently observable:
  /// one surviving nonzero word makes the whole bank non-neutral.
  @Test func aarch64PACKeyBankNeutralStateIsExact() {
    func neutral(
      apiaLow: UInt64 = 0, apiaHigh: UInt64 = 0, apibLow: UInt64 = 0, apibHigh: UInt64 = 0,
      apdaLow: UInt64 = 0, apdaHigh: UInt64 = 0, apdbLow: UInt64 = 0, apdbHigh: UInt64 = 0,
      apgaLow: UInt64 = 0, apgaHigh: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64PACKeyBankNeutral(
        apiaLow: apiaLow, apiaHigh: apiaHigh, apibLow: apibLow, apibHigh: apibHigh,
        apdaLow: apdaLow, apdaHigh: apdaHigh, apdbLow: apdbLow, apdbHigh: apdbHigh,
        apgaLow: apgaLow, apgaHigh: apgaHigh)
    }
    #expect(neutral())
    #expect(!neutral(apiaLow: 1))
    #expect(!neutral(apiaHigh: 1))
    #expect(!neutral(apibLow: 1))
    #expect(!neutral(apibHigh: 1))
    #expect(!neutral(apdaLow: 1))
    #expect(!neutral(apdaHigh: 1))
    #expect(!neutral(apdbLow: 1))
    #expect(!neutral(apdbHigh: 1))
    #expect(!neutral(apgaLow: 1))
    #expect(!neutral(apgaHigh: 1))
  }

  /// Every implemented indexed aarch64 breakpoint and watchpoint control or
  /// address word is independently observable, while DCC status and padding
  /// above the implementation's resource count are outside the contract.
  @Test func aarch64DebugControlNeutralStateIsExact() {
    var breakpointControls = InlineArray<16, UInt64>(repeating: 0)
    var breakpointValues = InlineArray<16, UInt64>(repeating: 0)
    var watchpointControls = InlineArray<16, UInt64>(repeating: 0)
    var watchpointValues = InlineArray<16, UInt64>(repeating: 0)
    func neutral(
      mdscr: UInt64 = 0, mdcr: UInt64 = 0, osdlr: UInt64 = 0, oslsr: UInt64 = 0,
      breakpoints: Int = 2, watchpoints: Int = 2
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64DebugControlNeutral(
        mdscrEL1: mdscr, mdcrEL2: mdcr, osdlrEL1: osdlr, oslsrEL1: oslsr,
        breakpointCount: breakpoints, watchpointCount: watchpoints,
        breakpointControls: breakpointControls, breakpointValues: breakpointValues,
        watchpointControls: watchpointControls, watchpointValues: watchpointValues)
    }
    #expect(neutral())
    // ERR, RXfull and TXfull report what already happened or the state of the
    // debug communication channel; they are not execution-control enables.
    #expect(neutral(mdscr: (1 << 6) | (1 << 30) | (1 << 31)))
    for bit in [0, 12, 13, 14, 15] {
      #expect(!neutral(mdscr: UInt64(1) << bit))
    }
    // The OS-lock model field describes what the machine implements; only
    // OSLK (bit 1) is inherited execution-control residue.
    #expect(neutral(oslsr: (1 << 3) | 1))
    #expect(!neutral(mdcr: 1))
    #expect(!neutral(osdlr: 1))
    #expect(!neutral(oslsr: 2))
    #expect(!neutral(breakpoints: 1))
    #expect(!neutral(breakpoints: 17))
    #expect(!neutral(watchpoints: 1))
    #expect(!neutral(watchpoints: 17))

    breakpointControls[1] = 1
    #expect(!neutral())
    breakpointControls[1] = 0
    breakpointValues[1] = 1
    #expect(!neutral())
    breakpointValues[1] = 0
    watchpointControls[1] = 1
    #expect(!neutral())
    watchpointControls[1] = 0
    watchpointValues[1] = 1
    #expect(!neutral())
    watchpointValues[1] = 0

    // Indexed registers above the machine's implemented count cannot be
    // observed and are zero padding in a fixed-width sample.
    breakpointControls[15] = 1
    breakpointValues[15] = 1
    watchpointControls[15] = 1
    watchpointValues[15] = 1
    #expect(neutral())
    #expect(!neutral(breakpoints: 16))
    #expect(!neutral(watchpoints: 16))
  }

  /// The aarch64 countdown timers' ENABLE and IMASK bits are independently
  /// observable in each of the four control registers, while the read-only
  /// ISTATUS report of an already met condition is outside the contract.
  @Test func aarch64TimerControlNeutralStateIsExact() {
    func neutral(
      cnthp: UInt64 = 0, cnthv: UInt64 = 0, cntp: UInt64 = 0, cntv: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64TimerControlNeutral(
        cnthp: cnthp, cnthv: cnthv, cntp: cntp, cntv: cntv)
    }
    #expect(neutral())
    // ISTATUS (bit 2) observes whether the condition is already met; it is
    // not a control the replaced kernel chose.
    #expect(neutral(cnthp: 4, cnthv: 4, cntp: 4, cntv: 4))
    #expect(!neutral(cnthp: 1))
    #expect(!neutral(cnthp: 2))
    #expect(!neutral(cnthv: 1))
    #expect(!neutral(cnthv: 2))
    #expect(!neutral(cntp: 1))
    #expect(!neutral(cntp: 2))
    #expect(!neutral(cntv: 1))
    #expect(!neutral(cntv: 2))
  }

  /// aarch64 counter access is exact in both architectural halves: the live
  /// EL2&0 host control and the dormant non-host control are each fail-closed
  /// zero, while one surviving counter, event-stream or timer-access bit in
  /// either is the old kernel's policy.
  @Test func aarch64CounterAccessNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.aarch64CounterAccessNeutral(
      cnthctlEL2: 0, cntkctlEL1: 0)
    for bit in [0, 1, 2, 3, 4, 7, 8, 9, 31, 63] {
      exact = exact && !SoftRebootTrampolineEntryControl.aarch64CounterAccessNeutral(
        cnthctlEL2: UInt64(1) << bit, cntkctlEL1: 0)
      exact = exact && !SoftRebootTrampolineEntryControl.aarch64CounterAccessNeutral(
        cnthctlEL2: 0, cntkctlEL1: UInt64(1) << bit)
    }
    #expect(exact)
  }

  /// Every word of the aarch64 host translation tuple is independently
  /// observable: a root, ASID, input geometry, walk policy or memory-attribute
  /// meaning left by the old kernel makes the handoff non-neutral even though
  /// stage-one translation itself is already off.
  @Test func aarch64HostTranslationControlNeutralStateIsExact() {
    func neutral(
      ttbr0: UInt64 = 0, ttbr1: UInt64 = 0, tcr: UInt64 = 0, mair: UInt64 = 0, amair: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64HostTranslationControlNeutral(
        ttbr0EL2: ttbr0, ttbr1EL2: ttbr1, tcrEL2: tcr, mairEL2: mair, amairEL2: amair)
    }
    #expect(neutral())
    #expect(!neutral(ttbr0: 1))
    #expect(!neutral(ttbr0: 1 << 48))
    #expect(!neutral(ttbr1: 1))
    #expect(!neutral(ttbr1: 1 << 48))
    #expect(!neutral(tcr: 1))
    #expect(!neutral(tcr: 1 << 39))
    #expect(!neutral(mair: 1))
    #expect(!neutral(mair: UInt64.max))
    #expect(!neutral(amair: 1))
    #expect(!neutral(amair: UInt64.max))
  }

  /// Dormant system-control neutrality is exact in M and C while tolerating
  /// preserved RES1 and feature-dependent residue in every other position.
  @Test func aarch64DormantSystemControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(sctlrEL12: 0))
    #expect(
      SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(
        sctlrEL12: UInt64.max & ~UInt64(0b101)))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(sctlrEL12: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(sctlrEL12: 4))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(sctlrEL12: 5))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(
        sctlrEL12: UInt64.max))
  }

  /// The stage-two overlay word is exact: one surviving index is not
  /// neutral even while stage two is closed.
  @Test func aarch64Stage2OverlayNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64Stage2OverlayNeutral(s2porEL1: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64Stage2OverlayNeutral(s2porEL1: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64Stage2OverlayNeutral(s2porEL1: UInt64.max))
  }

  /// Every extended memory-attribute word is independently observable in
  /// both banks: one surviving MAIR2 or AMAIR2 byte is not neutral.
  @Test func aarch64ExtendedMemoryAttributeNeutralStateIsExact() {
    func neutral(
      mair2: UInt64 = 0, amair2: UInt64 = 0, mair2Dormant: UInt64 = 0, amair2Dormant: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64ExtendedMemoryAttributeNeutral(
        mair2EL2: mair2, amair2EL2: amair2, mair2EL12: mair2Dormant, amair2EL12: amair2Dormant)
    }
    #expect(neutral())
    #expect(!neutral(mair2: 1))
    #expect(!neutral(mair2: UInt64.max))
    #expect(!neutral(amair2: 1))
    #expect(!neutral(amair2: 1 << 63))
    #expect(!neutral(mair2Dormant: 1))
    #expect(!neutral(mair2Dormant: UInt64.max))
    #expect(!neutral(amair2Dormant: 1))
    #expect(!neutral(amair2Dormant: 1 << 63))
  }

  /// Every word of the dormant non-host aarch64 translation tuple is
  /// independently observable as well: a surviving root, ASID, geometry,
  /// walk policy or memory-attribute meaning is replaced-kernel composition
  /// even while no lower machine currently runs.
  @Test func aarch64DormantTranslationControlNeutralStateIsExact() {
    func neutral(
      ttbr0: UInt64 = 0, ttbr1: UInt64 = 0, tcr: UInt64 = 0, mair: UInt64 = 0, amair: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64DormantTranslationControlNeutral(
        ttbr0EL12: ttbr0, ttbr1EL12: ttbr1, tcrEL12: tcr, mairEL12: mair, amairEL12: amair)
    }
    #expect(neutral())
    #expect(!neutral(ttbr0: 1))
    #expect(!neutral(ttbr0: 1 << 48))
    #expect(!neutral(ttbr1: 1))
    #expect(!neutral(ttbr1: 1 << 48))
    #expect(!neutral(tcr: 1))
    #expect(!neutral(tcr: 1 << 39))
    #expect(!neutral(mair: 1))
    #expect(!neutral(mair: UInt64.max))
    #expect(!neutral(amair: 1))
    #expect(!neutral(amair: UInt64.max))
  }

  /// Memory-tag fault neutrality is exact in the live host, dormant non-host
  /// and stopped-user halves: one surviving sticky asynchronous fault bit is
  /// not neutral.
  @Test func aarch64TagFaultStatusNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 0, tfsrEL12: 0, tfsre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 1, tfsrEL12: 0, tfsre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 0, tfsrEL12: 1, tfsre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 0, tfsrEL12: 0, tfsre0EL1: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 3, tfsrEL12: 3, tfsre0EL1: 3))
  }

  /// Memory-tag generation neutrality is exact in the single architectural
  /// seed/policy file: one surviving nonzero word is not neutral.
  @Test func aarch64TagGenerationControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
        rgsrEL1: 0, gcrEL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
        rgsrEL1: 1, gcrEL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
        rgsrEL1: 0, gcrEL1: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
        rgsrEL1: 0x5151, gcrEL1: 0x1_00ff))
  }

  /// Optional permission-indirection and overlay policy is nonzero in normal
  /// use but is not a state of either kernel while translation is closed. The
  /// entered kernel therefore meets exact zero rather than merely having
  /// TCR2's enable bits cleared while permissive tables remain installed.
  @Test func aarch64ExtendedTranslationControlNeutralStateIsExact() {
    func neutral(
      tcr2: UInt64 = 0, pir: UInt64 = 0, pire0: UInt64 = 0, s2pir: UInt64 = 0,
      porEL2: UInt64 = 0, porEL0: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64ExtendedTranslationControlNeutral(
        tcr2EL2: tcr2, pirEL2: pir, pire0EL2: pire0, s2pirEL2: s2pir,
        porEL2: porEL2, porEL0: porEL0)
    }
    #expect(neutral())
    #expect(!neutral(tcr2: 1 << 3))
    #expect(!neutral(pir: 0x7777))
    #expect(!neutral(pire0: 0x7777))
    #expect(!neutral(s2pir: 0x7777))
    #expect(!neutral(porEL2: 0x7777))
    #expect(!neutral(porEL0: 7))
  }

  /// Dormant non-host permission-indirection and overlay policy is exact in
  /// every implemented optional word: zero is fail-closed absence of the
  /// replaced kernel's memory-permission composition, not an unrestricted
  /// lower-machine policy.
  @Test func aarch64DormantExtendedTranslationControlNeutralStateIsExact() {
    func neutral(
      tcr2: UInt64 = 0, pir: UInt64 = 0, pire0: UInt64 = 0, por: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64DormantExtendedTranslationControlNeutral(
        tcr2EL12: tcr2, pirEL12: pir, pire0EL12: pire0, porEL12: por)
    }
    #expect(neutral())
    #expect(!neutral(tcr2: 1 << 1))
    #expect(!neutral(tcr2: 1 << 3))
    #expect(!neutral(pir: 0x7777))
    #expect(!neutral(pire0: 0x7777))
    #expect(!neutral(por: 0x7777))
  }

  /// Extended system control is exact in both banks: zero is fail-closed
  /// absence of the replaced kernel's execution policy in the live host and
  /// dormant non-host registers, not initial state inherited across the
  /// jump. One surviving bit in either word fails entry.
  @Test func aarch64ExtendedSystemControlNeutralStateIsExact() {
    func neutral(sctlr2: UInt64 = 0, sctlr2_12: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64ExtendedSystemControlNeutral(
        sctlr2EL2: sctlr2, sctlr2EL12: sctlr2_12)
    }
    #expect(neutral())
    #expect(!neutral(sctlr2: 1 << 2))
    #expect(!neutral(sctlr2: 1 << 12))
    #expect(!neutral(sctlr2: 0x1ffc))
    #expect(!neutral(sctlr2_12: 1 << 7))
    #expect(!neutral(sctlr2_12: 0x1ffc))
    #expect(!neutral(sctlr2: 0x1ffc, sctlr2_12: 0x1ffc))
  }

  /// SPE composition must be erased exactly, while PMBSR's writable low
  /// architectural state is exact. High RES0 bits do not fail entry because
  /// they are not writable composition; no sticky syndrome, collision or
  /// service cause may cross the jump.
  @Test func aarch64StatisticalProfilingNeutralStateIsExact() {
    func neutral(
      pmscr: UInt64 = 0, pmscr12: UInt64 = 0, pmsicr: UInt64 = 0,
      pmsirr: UInt64 = 0, pmsfcr: UInt64 = 0, pmsevfr: UInt64 = 0,
      pmslatfr: UInt64 = 0, pmsnevfr: UInt64 = 0, pmsdsfr: UInt64 = 0,
      pmblimitr: UInt64 = 0, pmbptr: UInt64 = 0, pmbsr: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64StatisticalProfilingNeutral(
        pmscrEL2: pmscr, pmscrEL12: pmscr12, pmsicrEL1: pmsicr,
        pmsirrEL1: pmsirr, pmsfcrEL1: pmsfcr, pmsevfrEL1: pmsevfr,
        pmslatfrEL1: pmslatfr, pmsnevfrEL1: pmsnevfr, pmsdsfrEL1: pmsdsfr,
        pmblimitrEL1: pmblimitr, pmbptrEL1: pmbptr, pmbsrEL1: pmbsr)
    }
    #expect(neutral())
    #expect(neutral(pmbsr: 1 << 63))
    #expect(!neutral(pmscr: 3))
    #expect(!neutral(pmscr12: 3))
    #expect(!neutral(pmsicr: 0xffff_ff00))
    #expect(!neutral(pmsirr: 0xffff_ff00))
    #expect(!neutral(pmsfcr: 7))
    #expect(!neutral(pmsevfr: 7))
    #expect(!neutral(pmslatfr: 7))
    #expect(!neutral(pmsnevfr: 7))
    #expect(!neutral(pmsdsfr: 7))
    #expect(!neutral(pmblimitr: 1))
    #expect(!neutral(pmbptr: 0x2000))
    #expect(!neutral(pmbsr: 1))
    #expect(!neutral(pmbsr: 1 << 16))
    #expect(!neutral(pmbsr: 1 << 17))
    #expect(!neutral(pmbsr: 1 << 26))
  }

  /// Trace-filter neutrality is exact in the live host and dormant non-host
  /// halves: one surviving enable, timestamp choice or context-selection bit
  /// is not neutral.
  @Test func aarch64TraceFilterNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(trfcrEL2: 0, trfcrEL12: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(trfcrEL2: 1, trfcrEL12: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(trfcrEL2: 0, trfcrEL12: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(trfcrEL2: 0x6b, trfcrEL12: 0x6b))
  }

  /// TRBE neutrality covers both the closed memory ring and all dormant
  /// composition which would become live if trace were reopened. Only the
  /// RES0 top byte of TRBSR is excluded; IRQ, service and supplementary
  /// architectural status must be clear.
  @Test func aarch64TraceBufferNeutralStateIsExact() {
    func neutral(
      limit: UInt64 = 0, pointer: UInt64 = 0, base: UInt64 = 0,
      status: UInt64 = 0, attributes: UInt64 = 0, trigger: UInt64 = 0,
      mpam: UInt64 = 0, evidence: UInt64 = 1
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64TraceBufferNeutral(
        trblimitrEL1: limit, trbptrEL1: pointer, trbbaserEL1: base,
        trbsrEL1: status, trbmarEL1: attributes, trbtrgEL1: trigger,
        trbmpamEL1: mpam, trbeEvidence: evidence)
    }
    #expect(neutral())
    #expect(neutral(status: 0xff << 56))
    #expect(neutral(status: 0, evidence: 0))
    #expect(!neutral(status: 0xff << 56, evidence: 0))
    #expect(!neutral(limit: 1))
    #expect(!neutral(pointer: 0x6000))
    #expect(!neutral(base: 0x6000))
    #expect(!neutral(status: 1 << 22))
    #expect(!neutral(status: 1 << 55))
    #expect(!neutral(attributes: 0x6ff))
    #expect(!neutral(trigger: 1))
    #expect(!neutral(mpam: 0x111))
  }

  /// BRBE control is fail closed rather than merely zeroed: with the feature
  /// present the buffer stays paused while every enable, filter, bank and
  /// timestamp choice is erased. Without the feature the same sample words
  /// are architectural zero padding rather than a demand for nonexistent
  /// pause state.
  @Test func aarch64BranchRecordControlNeutralStateIsExact() {
    func neutral(
      host: UInt64 = 0, nonHost: UInt64 = 0, filter: UInt64 = 0,
      timestamp: UInt64 = 0, evidence: UInt64 = 1
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64BranchRecordControlNeutral(
        brbcrEL2: host, brbcrEL12: nonHost, brbfcrEL1: filter,
        brbtsEL1: timestamp, brbeEvidence: evidence)
    }
    #expect(neutral(filter: 1 << 7))
    #expect(neutral(evidence: 0))
    #expect(!neutral(filter: 1 << 7, evidence: 0))
    #expect(!neutral())
    #expect(!neutral(host: 0x3b, filter: 1 << 7))
    #expect(!neutral(nonHost: 0x3b, filter: 1 << 7))
    #expect(!neutral(filter: (1 << 7) | (1 << 16)))
    #expect(!neutral(filter: 1 << 7, timestamp: 0x5151))
  }

  /// aarch64 scalable-vector control has exact polarity rather than generic
  /// zeroing: SVCR and every live/dormant length field is closed, FA64 is
  /// closed in both banks, EZT0 is present exactly for admitted SME2, and
  /// implementation-defined upper control bits are preserved rather than
  /// mistaken for residue.
  @Test func aarch64ScalableVectorControlNeutralStateIsExact() {
    let upperZcr = (UInt64(1) << 63) | (1 << 4)
    let upperSmcr = (UInt64(1) << 63) | (1 << 29)
    let ezt0 = UInt64(1) << 30
    func neutral(
      svcr: UInt64 = 0, zcr: UInt64? = nil, zcr12: UInt64? = nil,
      smcr: UInt64? = nil, smcr12: UInt64? = nil, sme2: UInt64 = 1
    ) -> Bool {
      let hostZcr = zcr ?? upperZcr
      let hostSmcr = smcr ?? (upperSmcr | ezt0)
      return SoftRebootTrampolineEntryControl.aarch64ScalableVectorControlNeutral(
        svcr: svcr, zcrEL2: hostZcr, zcrEL12: zcr12 ?? hostZcr,
        smcrEL2: hostSmcr, smcrEL12: smcr12 ?? hostSmcr, sme2Evidence: sme2)
    }
    #expect(neutral())
    // Without SME2 the same machine evidence is zero padding and EZT0 must
    // not survive as an unadmitted streaming-state activation.
    #expect(neutral(zcr: 0, smcr: 0, sme2: 0))
    for mode in [UInt64(1), 2, 3, UInt64.max] {
      #expect(!neutral(svcr: mode))
    }
    for length in [UInt64(1), 2, 0xf] {
      #expect(!neutral(zcr: upperZcr | length))
      #expect(!neutral(zcr12: upperZcr | length))
      #expect(!neutral(smcr: upperSmcr | ezt0 | length))
      #expect(!neutral(smcr12: upperSmcr | ezt0 | length))
    }
    #expect(!neutral(smcr: upperSmcr | ezt0 | (UInt64(1) << 31)))
    #expect(!neutral(smcr12: upperSmcr | ezt0 | (UInt64(1) << 31)))
    // SME2's ZT0 state is part of Tarwin's exact streaming profile: neither
    // its loss on an admitted machine nor its activation without that machine
    // evidence is neutral.
    #expect(!neutral(smcr: upperSmcr))
    #expect(!neutral(smcr12: upperSmcr))
    #expect(!neutral(zcr: 0, smcr: ezt0, sme2: 0))
    #expect(!neutral(zcr: 0, smcr: 0, smcr12: ezt0, sme2: 0))
  }

  /// The ordinary vector lane is neutral only when the exact OR reduction
  /// of every q register and both floating-point control/status words are
  /// zero; no one word cancels residue in another.
  @Test func aarch64OrdinaryVectorStateNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: 0, vectorOrHigh: 0, fpcr: 0, fpsr: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: 1, vectorOrHigh: 0, fpcr: 0, fpsr: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: 0, vectorOrHigh: 1 << 63, fpcr: 0, fpsr: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: 0, vectorOrHigh: 0, fpcr: 1 << 22, fpsr: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
        vectorOrLow: 0, vectorOrHigh: 0, fpcr: 0, fpsr: 0x1f))
  }

  /// Every scalable-vector reduction is independently observable: one
  /// surviving bit in non-streaming z/p/FFR state, streaming z/p state, the
  /// ZA matrix or SME2's ZT0 table makes the lane non-neutral.
  @Test func aarch64ScalableVectorStateNeutralStateIsExact() {
    func neutral(
      z: UInt64 = 0, predicate: UInt64 = 0, ffr: UInt64 = 0,
      streamingZ: UInt64 = 0, streamingPredicate: UInt64 = 0,
      za: UInt64 = 0, zt0: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64ScalableVectorStateNeutral(
        zOr: z, predicateOr: predicate, ffrOr: ffr,
        streamingZOr: streamingZ, streamingPredicateOr: streamingPredicate,
        zaOr: za, zt0Or: zt0)
    }
    #expect(neutral())
    #expect(!neutral(z: 1))
    #expect(!neutral(predicate: 1 << 63))
    #expect(!neutral(ffr: 0x100))
    #expect(!neutral(streamingZ: 2))
    #expect(!neutral(streamingPredicate: 4))
    #expect(!neutral(za: 8))
    #expect(!neutral(zt0: 16))
    #expect(!neutral(z: 1, predicate: 2, ffr: 4, streamingZ: 8, streamingPredicate: 16, za: 32, zt0: 64))
  }

  /// Every aarch64 hypervisor translation or auxiliary trap control word is
  /// independently observable: exact zero is the only neutral dormant-machine
  /// handoff once HCR_EL2's master enable has been closed.
  @Test func aarch64HypervisorControlNeutralStateIsExact() {
    func neutral(
      vtcr: UInt64 = 1 << 31, vttbr: UInt64 = 0, hstr: UInt64 = 0, hacr: UInt64 = 0,
      cntvoff: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64HypervisorControlNeutral(
        vtcrEL2: vtcr, vttbrEL2: vttbr, hstrEL2: hstr, hacrEL2: hacr,
        cntvoffEL2: cntvoff)
    }
    #expect(neutral())
    #expect(!neutral(vtcr: 0))
    #expect(!neutral(vtcr: 1))
    #expect(!neutral(vtcr: (1 << 31) | 1))
    #expect(!neutral(vttbr: 1))
    #expect(!neutral(vttbr: 1 << 48))
    #expect(!neutral(hstr: 1))
    #expect(!neutral(hacr: 1))
    #expect(!neutral(cntvoff: 1))
    #expect(!neutral(vtcr: 0x51, vttbr: 0x51, hstr: 0xfff, hacr: 0x51, cntvoff: 0x1234))
  }

  /// Virtual processor identity neutrality is exact equality with the host
  /// identity pair, not zero: the architectural reset handoff is
  /// tarboot-equivalent while replaced-hypervisor identity is residue.
  @Test func aarch64ProcessorIdentityControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: 0x410f_d080, vmpidrEL2: 0x8000_0001,
        midrEL1: 0x410f_d080, mpidrEL1: 0x8000_0001))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: 0, vmpidrEL2: 0x8000_0001,
        midrEL1: 0x410f_d080, mpidrEL1: 0x8000_0001))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: 0x410f_d080, vmpidrEL2: 0,
        midrEL1: 0x410f_d080, mpidrEL1: 0x8000_0001))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: 0, vmpidrEL2: 0,
        midrEL1: 0x410f_d080, mpidrEL1: 0x8000_0001))
  }

  /// HPFAR neutrality is exact: one surviving stage-two fault address is not
  /// neutral on an aarch64 EL2 machine.
  @Test func aarch64HypervisorFaultAddressNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64HypervisorFaultAddressNeutral(hpfarEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64HypervisorFaultAddressNeutral(hpfarEL2: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64HypervisorFaultAddressNeutral(hpfarEL2: 0x1000))
  }

  /// HDBSS neutrality is exact in both ownership words: one surviving dirty-
  /// page ring base, size composition or producer cursor is not neutral.
  @Test func aarch64HardwareDirtyTrackingNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(hdbssbrEL2: 0, hdbssprodEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(hdbssbrEL2: 0x1000, hdbssprodEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(hdbssbrEL2: 0, hdbssprodEL2: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(hdbssbrEL2: 0x1000, hdbssprodEL2: 1))
  }

  /// RAS virtual error neutrality is exact in either syndrome word: one
  /// surviving deferred or SError syndrome is not neutral.
  @Test func aarch64VirtualErrorControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(vdisrEL2: 0, vsesrEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(vdisrEL2: 1, vsesrEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(vdisrEL2: 0, vsesrEL2: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(vdisrEL2: 0x5454, vsesrEL2: 0x5454))
  }

  /// VNCR neutrality is exact: one surviving nested-redirection memory base
  /// is not neutral even while HCR_EL2.NV2 is closed.
  @Test func aarch64NestedVirtualizationControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64NestedVirtualizationControlNeutral(vncrEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64NestedVirtualizationControlNeutral(vncrEL2: 0x1000))
    #expect(!SoftRebootTrampolineEntryControl.aarch64NestedVirtualizationControlNeutral(vncrEL2: UInt64.max))
  }

  /// HCRX neutrality is exact: one extended hypervisor enable or policy bit
  /// of the replaced kernel is not neutral even when FEAT_HCX is present.
  @Test func aarch64ExtendedHypervisorControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(hcrxEL2: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(hcrxEL2: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(hcrxEL2: 1 << 34))
    #expect(!SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(hcrxEL2: 0x5252))
  }

  /// Every aarch64 fine-grained trap-control word is independently
  /// observable: one surviving first- or second-generation policy word is
  /// not neutral even when every optional feature surface is represented.
  @Test func aarch64FineGrainedTrapControlNeutralStateIsExact() {
    func neutral(
      hfgrtr: UInt64 = 0, hfgwtr: UInt64 = 0, hfgitr: UInt64 = 0,
      hdfgrtr: UInt64 = 0, hdfgwtr: UInt64 = 0, hafgrtr: UInt64 = 0,
      hfgrtr2: UInt64 = 0, hfgwtr2: UInt64 = 0, hfgitr2: UInt64 = 0,
      hdfgrtr2: UInt64 = 0, hdfgwtr2: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64FineGrainedTrapControlNeutral(
        hfgrtrEL2: hfgrtr, hfgwtrEL2: hfgwtr, hfgitrEL2: hfgitr,
        hdfgrtrEL2: hdfgrtr, hdfgwtrEL2: hdfgwtr, hafgrtrEL2: hafgrtr,
        hfgrtr2EL2: hfgrtr2, hfgwtr2EL2: hfgwtr2, hfgitr2EL2: hfgitr2,
        hdfgrtr2EL2: hdfgrtr2, hdfgwtr2EL2: hdfgwtr2)
    }
    #expect(neutral())
    #expect(!neutral(hfgrtr: 1))
    #expect(!neutral(hfgwtr: 1))
    #expect(!neutral(hfgitr: 1))
    #expect(!neutral(hdfgrtr: 1))
    #expect(!neutral(hdfgwtr: 1))
    #expect(!neutral(hafgrtr: 1))
    #expect(!neutral(hfgrtr2: 1))
    #expect(!neutral(hfgwtr2: 1))
    #expect(!neutral(hfgitr2: 1))
    #expect(!neutral(hdfgrtr2: 1))
    #expect(!neutral(hdfgwtr2: 1))
    #expect(
      !neutral(
        hfgrtr: 0x5656, hfgwtr: 0x5656, hfgitr: 0x5656,
        hdfgrtr: 0x5656, hdfgwtr: 0x5656, hafgrtr: 0x5656,
        hfgrtr2: 0x5656, hfgwtr2: 0x5656, hfgitr2: 0x5656,
        hdfgrtr2: 0x5656, hdfgwtr2: 0x5656))
  }

  /// GIC virtual CPU-interface neutrality masks only ICH_HCR's machine-owned
  /// EOIcount: every writeable maintenance/trap/enable control, VMCR word,
  /// implemented list register and active-priority word is exact residue.
  @Test func aarch64InterruptVirtualizationNeutralStateIsExact() {
    func neutral(
      hcr: UInt64 = 0, vmcr: UInt64 = 0, lists: UInt64 = 0, active: UInt64 = 0,
      listCount: UInt64 = 4, preemptionBits: UInt64 = 5
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64InterruptVirtualizationNeutral(
        ichHCREL2: hcr, ichVMCREL2: vmcr,
        listRegisterOr: lists, activePriorityOr: active,
        listRegisterCount: listCount, preemptionBitCount: preemptionBits)
    }
    #expect(neutral())
    // EOIcount is machine-maintained completion evidence, not writeable
    // hypervisor composition. Every control bit below it remains exact.
    #expect(neutral(hcr: 0xf800_0000))
    #expect(!neutral(hcr: 1 << 8))
    #expect(!neutral(hcr: 1 << 15))
    #expect(!neutral(hcr: 1 << 32))
    for bit in [UInt64(0), 1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 13, 14] {
      #expect(!neutral(hcr: 1 << bit))
    }
    #expect(!neutral(vmcr: 1))
    #expect(!neutral(vmcr: 1 << 31))
    #expect(!neutral(lists: 1))
    #expect(!neutral(lists: UInt64.max))
    #expect(!neutral(active: 1))
    #expect(!neutral(active: UInt64.max))
    #expect(neutral(listCount: 1, preemptionBits: 5))
    #expect(neutral(listCount: 16, preemptionBits: 7))
    #expect(!neutral(listCount: 0))
    #expect(!neutral(listCount: 17))
    #expect(!neutral(preemptionBits: 4))
    #expect(!neutral(preemptionBits: 8))
  }

  /// GIC physical CPU-interface neutrality masks ICC_CTLR_EL1's
  /// machine-owned capability lanes: both group enables, the priority mask,
  /// both binary points, every writeable or architecturally reserved control
  /// bit and every implemented active-priority word of both groups are exact
  /// residue, and an impossible width is not evidence.
  @Test func aarch64InterruptControlNeutralStateIsExact() {
    func neutral(
      igrpen0: UInt64 = 0, igrpen1: UInt64 = 0, pmr: UInt64 = 0,
      bpr0: UInt64 = 0, bpr1: UInt64 = 0,
      ctlr: UInt64 = (4 << 8) | (1 << 11) | (1 << 15), active: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64InterruptControlNeutral(
        iccIGRPEN0EL1: igrpen0, iccIGRPEN1EL1: igrpen1, iccPMREL1: pmr,
        iccBPR0EL1: bpr0, iccBPR1EL1: bpr1, iccCTLREL1: ctlr,
        activePriorityOr: active)
    }
    #expect(neutral())
    // PRIbits is machine width evidence, not writeable composition: the
    // architectural four-to-eight-bit lane is neutral at every width and
    // impossible widths are never neutrality evidence. IDbits, SEIS and A3V
    // are read-only machine capabilities of the same class; a QEMU-shaped
    // nonzero IDbits/A3V answer is already the default above.
    #expect(neutral(ctlr: 3 << 8))
    #expect(neutral(ctlr: 7 << 8))
    #expect(!neutral(ctlr: 0))
    #expect(!neutral(ctlr: 1 << 8))
    #expect(!neutral(ctlr: 2 << 8))
    for bit in [UInt64(11), 12, 13, 14, 15] {
      #expect(neutral(ctlr: (4 << 8) | (1 << bit)))
    }
    // Every other control-register bit is the replaced kernel's composition
    // or impossible machine evidence: the writeable CBPR/EOImode/PMHE lane
    // and any reserved non-capability lane alike.
    #expect(!neutral(ctlr: (4 << 8) | 1))
    #expect(!neutral(ctlr: (4 << 8) | 2))
    #expect(!neutral(ctlr: (4 << 8) | 4))
    #expect(!neutral(ctlr: (4 << 8) | (1 << 6)))
    #expect(!neutral(ctlr: (4 << 8) | (1 << 16)))
    #expect(!neutral(ctlr: (4 << 8) | (1 << 32)))
    #expect(!neutral(igrpen0: 1))
    #expect(!neutral(igrpen1: 1))
    #expect(!neutral(pmr: 0xff))
    #expect(!neutral(pmr: 1 << 8))
    #expect(!neutral(bpr0: 1))
    #expect(!neutral(bpr1: 7))
    #expect(!neutral(active: 1))
    #expect(!neutral(active: UInt64.max))
  }

  /// Active aarch64 PMU counting, interrupt, sticky-overflow and user-access
  /// state is independently observable residue; counter values and event
  /// filters remain outside the active-control contract.
  @Test func aarch64PerformanceMonitorNeutralStateIsExact() {
    func neutral(
      pmcr: UInt64 = 0, counters: UInt64 = 0, interrupts: UInt64 = 0,
      overflow: UInt64 = 0, user: UInt64 = 0, pmu: UInt64 = 1
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64PerformanceMonitorNeutral(
        pmcrEL0: pmcr, counterEnable: counters, interruptEnable: interrupts,
        overflowStatus: overflow, userEnable: user, pmuEvidence: pmu)
    }
    #expect(neutral())
    #expect(neutral(pmcr: 0x1f << 11))
    #expect(!neutral(pmcr: 1))
    #expect(!neutral(counters: 1))
    #expect(!neutral(counters: 1 << 31))
    #expect(!neutral(interrupts: 1))
    #expect(!neutral(overflow: 1))
    #expect(!neutral(user: 1))
    #expect(neutral(pmu: 0))
    #expect(!neutral(pmcr: 1, pmu: 0))
  }

  /// Activity-monitor user access is neutral only when every architected
  /// and auxiliary group grant is closed; counter operation itself is not
  /// part of the control word.
  @Test func aarch64ActivityMonitorAccessNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(amuserenrEL0: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(amuserenrEL0: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(
        amuserenrEL0: 1 << 1))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(
        amuserenrEL0: 0xffff_ffff_ffff_ffff))
  }

  /// Memory-partitioning neutrality covers live, dormant, stopped-thread and
  /// virtual-mapping resource composition. The implemented mapping count is
  /// machine evidence, while entries above it remain fixed-width padding.
  @Test func aarch64MemoryPartitioningNeutralStateIsExact() {
    var maps = InlineArray<8, UInt64>(repeating: 0)
    let hcrWithFourMaps = (UInt64(1) << 17) | (UInt64(3) << 18)
    func neutral(
      evidence: UInt64 = 1, el3: UInt64 = 0, v2: UInt64 = 0,
      idr: UInt64 = hcrWithFourMaps,
      mpam0: UInt64 = 0, mpam2: UInt64 = 0, mpam1Dormant: UInt64 = 0,
      mpamsm: UInt64 = 0, hcr: UInt64 = 0, vpmv: UInt64 = 0, count: Int = 4,
      ctl2: UInt64 = 0, ctl1: UInt64 = 0, vidcr: UInt64 = 0, vidsr: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64MemoryPartitioningNeutral(
        mpamEvidence: evidence, el3Evidence: el3, mpamv2Evidence: v2,
        mpamidrEL1: idr,
        mpam0EL1: mpam0, mpam2EL2: mpam2, mpam1EL12: mpam1Dormant,
        mpamsmEL1: mpamsm, mpamhcrEL2: hcr, mpamvpmvEL2: vpmv,
        vpmCount: count, mpamctl2EL2: ctl2, mpamctl1EL12: ctl1,
        mpamvidcrEL2: vidcr, mpamvidsrEL2: vidsr, virtualPartitionMaps: maps)
    }
    #expect(neutral())
    #expect(neutral(idr: hcrWithFourMaps | 0xffff | (0xff << 32)))
    #expect(neutral(idr: 0, count: 0))
    #expect(neutral(evidence: 0, idr: 0, count: 0))
    #expect(!neutral(evidence: 0, idr: 0, mpam0: 1, count: 0))
    #expect(!neutral(mpam0: 1))
    #expect(!neutral(mpam2: UInt64(1) << 63))
    #expect(!neutral(mpam1Dormant: UInt64(1) << 63))
    // With EL3, MPAMEN is the read-only MPAM3_EL3 machine enable rather
    // than state either EL2 kernel can clear. Every writable selection and
    // trap/space-control bit remains exact.
    #expect(neutral(el3: 1, mpam2: UInt64(1) << 63))
    #expect(neutral(el3: 1, mpam1Dormant: UInt64(1) << 63))
    #expect(neutral(el3: 1, mpam2: UInt64(1) << 63, mpam1Dormant: UInt64(1) << 63))
    #expect(!neutral(el3: 1, mpam2: (UInt64(1) << 63) | 1))
    #expect(!neutral(el3: 1, mpam1Dormant: (UInt64(1) << 63) | 1))
    #expect(!neutral(mpamsm: 1))
    #expect(!neutral(hcr: UInt64(1) << 31))
    #expect(!neutral(vpmv: 1))
    #expect(!neutral(count: 0))
    #expect(!neutral(count: 3))
    #expect(!neutral(count: 5))
    #expect(!neutral(idr: 0, count: 1))

    #expect(neutral(v2: 1, idr: 1 << 17, count: 0))
    #expect(neutral(el3: 1, v2: 1, idr: 1 << 17, count: 0,
      ctl2: UInt64(1) << 63, ctl1: UInt64(1) << 63))
    #expect(!neutral(v2: 1, idr: 1 << 17, count: 0, ctl2: 1 << 58))
    #expect(!neutral(v2: 1, idr: 1 << 17, count: 0, vidcr: 1 << 12))
    #expect(!neutral(v2: 1, idr: 1 << 17, count: 0, vidsr: 0x82))

    maps[0] = 1
    #expect(!neutral())
    maps[0] = 0
    maps[3] = 1
    #expect(!neutral())
    maps[3] = 0

    // Entries at or above VPMR_MAX + 1 cannot be observed architecturally
    // and are padding in the fixed-width sample; widening the machine count
    // makes the same word implemented residue.
    maps[4] = 1
    #expect(neutral())
    #expect(!neutral(idr: (UInt64(1) << 17) | (UInt64(4) << 18), count: 5))
    maps[4] = 0

    // Without an MPAM implementation every MPAM sample is architectural
    // padding, including the fixed-width virtual-map file.
    maps[7] = 1
    #expect(!neutral(evidence: 0, idr: 0, count: 0))
    maps[7] = 0
  }

  /// Every banked aarch64 exception-state word is independently observable:
  /// a surviving saved status, link, syndrome or fault address is evidence of
  /// the machine being replaced in either the live host or dormant non-host
  /// half, even though the replacement kernel was entered by a branch.

  @Test func aarch64MemoryBandwidthNeutralStateIsExact() {
    let bothLimits: UInt64 = 1  // BWA_WD one, MAX_LIM zero (both behaviors)
    let hardOnly = bothLimits | (UInt64(2) << 30)
    let idr = UInt64(1) << 56
    func neutral(
      evidence: UInt64 = 1, bwidr: UInt64 = bothLimits,
      bw0: UInt64 = 0, bw2: UInt64 = 0, bw1: UInt64 = 0,
      bwsm: UInt64 = 0, cap: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64MemoryBandwidthNeutral(
        bandwidthEvidence: evidence, mpamidrEL1: idr, mpambwidrEL1: bwidr,
        mpambw0EL1: bw0, mpambw2EL2: bw2, mpambw1EL12: bw1,
        mpambwsmEL1: bwsm, mpambwcapEL2: cap)
    }
    #expect(neutral())
    #expect(neutral(evidence: 0, bwidr: 0))
    #expect(!neutral(evidence: 0, bwidr: 0, bw0: 1))
    #expect(!neutral(bw0: 1))
    #expect(!neutral(bw2: 1 << 62))
    #expect(!neutral(bw1: 1 << 63))
    #expect(!neutral(bwsm: 1 << 61))
    #expect(!neutral(cap: 1))
    #expect(neutral(bwidr: hardOnly, bw0: 1 << 61, bw2: 1 << 61,
      bw1: 1 << 61, bwsm: 1 << 61))
    #expect(!neutral(bwidr: hardOnly, bw0: (1 << 61) | 1))
  }

  @Test func aarch64ExceptionStateNeutralStateIsExact() {
    func neutral(
      spsr: UInt64 = 0, elr: UInt64 = 0, esr: UInt64 = 0, far: UInt64 = 0,
      spsrDormant: UInt64 = 0, elrDormant: UInt64 = 0, esrDormant: UInt64 = 0,
      farDormant: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64ExceptionStateNeutral(
        spsrEL2: spsr, elrEL2: elr, esrEL2: esr, farEL2: far,
        spsrEL12: spsrDormant, elrEL12: elrDormant, esrEL12: esrDormant,
        farEL12: farDormant)
    }
    #expect(neutral())
    #expect(!neutral(spsr: 1))
    #expect(!neutral(spsr: 0xf000_0000))
    #expect(!neutral(elr: 1))
    #expect(!neutral(elr: UInt64.max))
    #expect(!neutral(esr: 1))
    #expect(!neutral(esr: 1 << 63))
    #expect(!neutral(far: 1))
    #expect(!neutral(far: UInt64.max))
    #expect(!neutral(spsrDormant: 1))
    #expect(!neutral(spsrDormant: 0xf000_0000))
    #expect(!neutral(elrDormant: 1))
    #expect(!neutral(elrDormant: UInt64.max))
    #expect(!neutral(esrDormant: 1))
    #expect(!neutral(esrDormant: 1 << 63))
    #expect(!neutral(farDormant: 1))
    #expect(!neutral(farDormant: UInt64.max))
  }

  /// Auxiliary fault status is exact in both halves of the exception bank:
  /// even implementation-defined syndrome is evidence residue rather than
  /// neutral state when any bit survives.
  @Test func aarch64AuxiliaryFaultStatusNeutralStateIsExact() {
    func neutral(
      afsr0: UInt64 = 0, afsr1: UInt64 = 0, afsr0Dormant: UInt64 = 0,
      afsr1Dormant: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.aarch64AuxiliaryFaultStatusNeutral(
        afsr0EL2: afsr0, afsr1EL2: afsr1,
        afsr0EL12: afsr0Dormant, afsr1EL12: afsr1Dormant)
    }
    #expect(neutral())
    #expect(!neutral(afsr0: 1))
    #expect(!neutral(afsr0: UInt64.max))
    #expect(!neutral(afsr1: 1))
    #expect(!neutral(afsr1: 1 << 63))
    #expect(!neutral(afsr0Dormant: 1))
    #expect(!neutral(afsr0Dormant: UInt64.max))
    #expect(!neutral(afsr1Dormant: 1))
    #expect(!neutral(afsr1Dormant: 1 << 63))
  }

  /// Deferred RAS error syndrome is exact: a nonzero physical host word is
  /// inherited error evidence rather than a neutral first-instruction state.
  @Test func aarch64DeferredErrorStatusNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(disrEL1: 0))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(disrEL1: 1))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(disrEL1: 1 << 31))
    #expect(!SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(disrEL1: UInt64.max))
  }

  /// A nonzero aarch64 vector base in either the live host or dormant
  /// non-host half is control over a later exception edge; only the
  /// trampoline's fail-closed zero pair is neutral.
  @Test func aarch64TrapVectorNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0, vbarEL12: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 1, vbarEL12: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0x4000_0000, vbarEL12: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0xffff_ffff_ffff_ffff, vbarEL12: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0, vbarEL12: 1)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0, vbarEL12: 0x4000_0000)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0, vbarEL12: 0xffff_ffff_ffff_ffff)
    #expect(exact)
  }

  /// CET, event delivery, address-space separation and linear-address
  /// masking, segment-control instructions, supervisor and user protection
  /// keys, supervisor access protections, write enforcement, RFLAGS debug,
  /// interrupt, direction, privilege, task and alignment control,
  /// user counter, Key Locker and user-interrupt activation, process-context
  /// identifiers and global translations must not cross the x64 trampoline's
  /// root switch, while the long-mode enables of the machine remain
  /// architectural state.
  @Test func x64NeutralStateIsExact() {
    let architecturalCR4: UInt64 = (1 << 5) | (1 << 2) | (1 << 9) | (1 << 10)
    // PAE and the boot vector baseline, with TSD closed.
    let architecturalCR0: UInt64 = 0x8000_0001  // PG and PE, with WP/TS/EM clear.
    let flags: UInt64 = 0x2
    #expect(
      SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00, rflags: flags))
    // Carry, parity, adjust, zero, sign and overflow are transient arithmetic
    // results rather than machine-control residue.
    #expect(
      SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00,
        rflags: flags | 0x8d5))
    // TSD must be present rather than absent: it is the fail-closed user
    // timestamp-counter access control until the entered kernel publishes its grant.
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4 & ~(UInt64(1) << 2), efer: 0xd00,
        rflags: flags))
    // OSFXSR and OSXMMEXCPT are handoff controls in the opposite polarity:
    // their absence, not only residue such as OSXSAVE, breaks entry equivalence.
    for bit in [9, 10] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4 & ~(UInt64(1) << bit), efer: 0xd00,
          rflags: flags))
    }
    for bit in [7, 8, 11, 12, 13, 14, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 27, 28, 32] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4 | (UInt64(1) << bit), efer: 0xd00,
          rflags: flags))
    }
    for bit in [2, 3, 16, 29, 30] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0 | (UInt64(1) << bit), cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00,
          rflags: flags))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00 | (1 << 12), rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00 | 1, rflags: flags))
    for bit in [9, 10, 12, 13, 14, 18] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00,
          rflags: flags | (UInt64(1) << bit)))
    }
    // CR3 control bits are not part of the root's physical address: PCID,
    // cache controls and user linear-address masking are old-kernel residue.
    for control in [UInt64(1), UInt64(1) << 3, UInt64(1) << 4, UInt64(1) << 61, UInt64(1) << 62] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000 | control, cr4: architecturalCR4, efer: 0xd00,
          rflags: flags))
    }
  }

  /// VM_HSAVE_PA is exact ownership rather than dormant register contents:
  /// zero is the only unowned handoff, while any surviving page pointer would
  /// make the entered kernel's cold-start SVM activation refuse pre-existing
  /// ownership.
  @Test func x64VirtualizationHostStateNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64VirtualizationHostStateNeutral(vmHsavePA: 0))
    for residue in [UInt64(1), 0x1000, 0x20_0000, 0xffff_ffff_ffff_f000, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64VirtualizationHostStateNeutral(vmHsavePA: residue))
    }
  }

  /// XCR0 is exact boot state rather than generic zero state: x87 alone is
  /// architectural reset state, while even mandatory SSE/AVX component use
  /// and every optional component belong to the entered kernel's composition.
  @Test func x64ExtendedStateControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ExtendedStateControlNeutral(xcr0: 1))
    for residue in [UInt64(0), 3, 7 | (1 << 5), 7 | (1 << 9), 7 | (1 << 16), UInt64.max] as [UInt64] {
      #expect(!SoftRebootTrampolineEntryControl.x64ExtendedStateControlNeutral(xcr0: residue))
    }
    #expect(SoftRebootTrampolineEntryControl.x64SupervisorExtendedStateControlNeutral(xss: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64SupervisorExtendedStateControlNeutral(xss: 1 << 12))
    #expect(
      !SoftRebootTrampolineEntryControl.x64SupervisorExtendedStateControlNeutral(
        xss: 0xffff_ffff_ffff_ffff))
    #expect(SoftRebootTrampolineEntryControl.x64ExtendedStateFaultControlNeutral(xfd: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64ExtendedStateFaultControlNeutral(xfd: 1 << 18))
    #expect(
      !SoftRebootTrampolineEntryControl.x64ExtendedStateFaultControlNeutral(
        xfd: 0xffff_ffff_ffff_ffff))
    #expect(SoftRebootTrampolineEntryControl.x64ExtendedStateFaultEvidenceNeutral(xfdError: 0))
    for residue in [UInt64(1), 1 << 17, 1 << 18, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64ExtendedStateFaultEvidenceNeutral(
          xfdError: residue))
    }
  }

  /// The x87/SSE reset controls are exact rather than generically zero, and
  /// every ordinary or wide vector lane byte is folded into the scalar OR
  /// reductions. Optional wider-lane samples are zero padding when the lane
  /// does not exist, not permission to accept residue when it does.
  @Test func x64VectorStateNeutralStateIsExact() {
    func neutral(
      x87Control: UInt64 = 0x37f, x87Status: UInt64 = 0, x87Tag: UInt64 = 0xffff,
      mxcsr: UInt64 = 0x1f80, x87ExceptionOr: UInt64 = 0, x87DataOr: UInt64 = 0,
      xmmOr: UInt64 = 0, ymmOr: UInt64 = 0, zmmOr: UInt64 = 0, opmaskOr: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64VectorStateNeutral(
        x87Control: x87Control, x87Status: x87Status, x87Tag: x87Tag, mxcsr: mxcsr,
        x87ExceptionOr: x87ExceptionOr, x87DataOr: x87DataOr, xmmOr: xmmOr, ymmOr: ymmOr,
        zmmOr: zmmOr, opmaskOr: opmaskOr)
    }
    #expect(neutral())
    #expect(!neutral(x87Control: 0))
    #expect(!neutral(x87Control: 0x77f))
    #expect(!neutral(x87Status: 1))
    #expect(!neutral(x87Status: 0x8000))
    #expect(!neutral(x87Tag: 0))
    #expect(!neutral(x87Tag: 0xfffe))
    #expect(!neutral(mxcsr: 0))
    #expect(!neutral(mxcsr: 0x1f81))
    #expect(!neutral(x87ExceptionOr: 1))
    #expect(!neutral(x87ExceptionOr: UInt64.max))
    #expect(!neutral(x87DataOr: 1))
    #expect(!neutral(x87DataOr: UInt64.max))
    #expect(!neutral(xmmOr: 1))
    #expect(!neutral(ymmOr: 1 << 63))
    #expect(!neutral(zmmOr: UInt64.max))
    #expect(!neutral(opmaskOr: 1))
    #expect(!neutral(opmaskOr: 0xffff_ffff_ffff_ffff))
  }

  /// PKRU is the user half of protection-key ownership: inactive while PKE is
  /// closed, but live again under the next kernel unless its exact reset word
  /// crossed the trampoline.
  @Test func x64UserProtectionKeyStateNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64UserProtectionKeyStateNeutral(pkru: 0))
    for residue in [UInt64(1), 2, 0x5555_5555, 0xffff_ffff, 0x1_0000_0000, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64UserProtectionKeyStateNeutral(pkru: residue))
    }
  }

  /// AMX tile configuration decides the meaning of later tile data even when
  /// the tile file itself has already been released; every configuration byte
  /// must therefore reduce exactly to zero.
  @Test func x64AMXTileControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64AMXTileControlNeutral(tileConfigurationOr: 0))
    for residue in [UInt64(1), 1 << 8, 1 << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64AMXTileControlNeutral(tileConfigurationOr: residue))
    }
  }

  /// IA32_PKRS is exact dormant ownership: zero is the reset and fail-closed
  /// handoff, while any surviving pair would become the next kernel's live
  /// supervisor-page policy when PKS is enabled again.
  @Test func x64ProtectionKeyControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ProtectionKeyControlNeutral(pkrs: 0))
    for residue in [UInt64(1), 2, 0x5555_5555, 0xffff_ffff, 0x1_0000_0000, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64ProtectionKeyControlNeutral(pkrs: residue))
    }
  }

  /// IA32_PAT is exact memory-type ownership rather than generic zero state:
  /// the architectural reset table is the only live handoff, one changed entry
  /// is residue, and absence of the mechanism has zero padding rather than a
  /// demand for a nonexistent register.
  @Test func x64MemoryTypeControlNeutralStateIsExact() {
    let reset: UInt64 = 0x0007_0406_0007_0406
    #expect(SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(pat: reset, patEvidence: 1))
    #expect(SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(pat: 0, patEvidence: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(pat: reset, patEvidence: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(pat: 0, patEvidence: 1))
    for residue in [UInt64(1), 0x0101_0101_0101_0101, reset ^ (1 << 63), UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(
          pat: residue, patEvidence: 1))
    }
  }

  /// Active x64 counting, sticky overflow state and dormant PEBS/IBS
  /// composition are independently observable. Status outside the caller's
  /// implemented-counter mask is auxiliary mechanism state rather than the
  /// ownership boundary this proof covers.
  @Test func x64PerformanceMonitorNeutralStateIsExact() {
    func neutral(
      fixed: UInt64 = 0, global: UInt64 = 0, status: UInt64 = 0,
      mask: UInt64 = 0x1_0000_0007, events: UInt64 = 0,
      pebs: UInt64 = 0, pebsData: UInt64 = 0, area: UInt64 = 0, ibs: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64PerformanceMonitorNeutral(
        fixedControl: fixed, globalControl: global, overflowStatus: status,
        overflowCounterMask: mask, eventSelectOr: events, pebsEnable: pebs,
        pebsDataConfiguration: pebsData, debugStoreArea: area, ibsOpControl: ibs)
    }
    #expect(neutral())
    #expect(neutral(status: 1 << 58, mask: 7))
    #expect(!neutral(fixed: 1))
    #expect(!neutral(global: 1 << 32))
    #expect(!neutral(status: 1, mask: 7))
    #expect(!neutral(status: 1 << 62, mask: 1 << 62))
    #expect(!neutral(events: 1 << 22))
    #expect(!neutral(pebs: 1))
    #expect(!neutral(pebsData: 1))
    #expect(!neutral(area: 0x1000))
    #expect(!neutral(ibs: 1 << 17))
  }

  /// Hardware-feedback pointer validity and enable state are exact memory
  /// ownership rather than performance information: any surviving bit in
  /// either word leaves part of the replaced kernel's asynchronous writer
  /// composition behind.
  @Test func x64HardwareFeedbackControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwareFeedbackControlNeutral(
        pointer: 0, configuration: 0))
    for residue in [UInt64(1), 0x1000, 0xffff_ffff_ffff_f001, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwareFeedbackControlNeutral(
          pointer: residue, configuration: 0))
    }
    for residue in [UInt64(1), 2, 0x8000_0000, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwareFeedbackControlNeutral(
          pointer: 0, configuration: residue))
    }
  }

  /// Logical-processor Thread Director control is exact scheduler ownership.
  /// Only zero is the disabled reset handoff; enable or reserved-bit residue
  /// is not neutral.
  @Test func x64ThreadDirectorControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ThreadDirectorControlNeutral(control: 0))
    for residue in [UInt64(1), 2, 3, 1 << 32, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64ThreadDirectorControlNeutral(control: residue))
    }
  }

  /// User-interrupt pending state, receiving composition, memory descriptor
  /// ownership, sender routing and the independent UIF delivery mask are one
  /// exact per-thread control file.
  @Test func x64UserInterruptControlNeutralStateIsExact() {
    func neutral(
      request: UInt64 = 0, handler: UInt64 = 0, stackAdjust: UInt64 = 0,
      misc: UInt64 = 0, postedInterrupt: UInt64 = 0, targetTable: UInt64 = 0,
      flag: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64UserInterruptControlNeutral(
        request: request, handler: handler, stackAdjust: stackAdjust, misc: misc,
        postedInterrupt: postedInterrupt, targetTable: targetTable, flag: flag)
    }
    #expect(neutral())
    #expect(!neutral(request: 1))
    #expect(!neutral(handler: 0x1000))
    #expect(!neutral(stackAdjust: 0x80))
    #expect(!neutral(misc: 0x30_0000_0007))
    #expect(!neutral(postedInterrupt: 0x2000))
    #expect(!neutral(targetTable: 0x3001))
    #expect(!neutral(flag: 1))
  }

  /// APX's R16...R31 reduction is exact zero residue outside the ordinary
  /// integer-register file.
  @Test func x64APXRegisterStateNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64APXRegisterStateNeutral(extendedRegisterOr: 0))
    for residue in [UInt64(1), 0x1000, 1 << 63, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64APXRegisterStateNeutral(
          extendedRegisterOr: residue))
    }
  }

  /// User-wait policy is zero control, user monitoring is disarmed where the
  /// machine enumerates that control, monitor mitigation is architectural
  /// default and absent mechanisms carry zero padding.
  @Test func x64UserWaitControlNeutralStateIsExact() {
    func neutral(
      umwait: UInt64 = 0, ignore: UInt64 = 1, ignoreSupport: UInt64 = 1,
      mitigation: UInt64 = 0, mitigationSupport: UInt64 = 1
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64UserWaitControlNeutral(
        umwaitControl: umwait,
        ignoreUserMonitor: ignore, ignoreUserMonitorSupport: ignoreSupport,
        monitorMitigation: mitigation, monitorMitigationSupport: mitigationSupport)
    }
    #expect(neutral())
    #expect(neutral(ignore: 0, ignoreSupport: 0, mitigationSupport: 0))
    #expect(!neutral(umwait: 1))
    #expect(!neutral(umwait: 1 << 31))
    #expect(!neutral(ignore: 0))
    #expect(!neutral(ignore: 2))
    #expect(!neutral(ignore: 1, ignoreSupport: 0))
    #expect(!neutral(mitigation: 1))
    #expect(!neutral(mitigation: 1, mitigationSupport: 0))
  }

  /// Microcode side-channel disable bits are old-kernel security policy:
  /// SRBDS, RTM development-mode, fill-buffer-clear and GDS controls must all be clear,
  /// while the GDS lock and unrelated option bits are not exact-zero residue.
  /// Without any enumerated control surface the sample must be zero padding.
  @Test func x64MicrocodeMitigationControlNeutralStateIsExact() {
    func neutral(control: UInt64 = 0, support: UInt64 = 15) -> Bool {
      SoftRebootTrampolineEntryControl.x64MicrocodeMitigationControlNeutral(
        control: control, support: support)
    }
    #expect(neutral())
    #expect(neutral(control: 1 << 5))
    #expect(neutral(control: 1 << 8))
    #expect(neutral(control: (1 << 5) | (1 << 8) | (UInt64(1) << 32)))
    for residue in [UInt64(1), 1 << 1, 1 << 3, 1 << 4, 0x1b, UInt64(1) | (1 << 5)] {
      #expect(!neutral(control: residue))
    }
    // Unenumerated bit positions are outside the ownership proof.
    #expect(neutral(control: 1, support: 6))
    #expect(neutral(control: 1 << 3, support: 3))
    #expect(neutral(control: 1 << 4, support: 3))
    #expect(neutral(control: 1 << 1, support: 13))
    #expect(!neutral(control: 0, support: 16))
    #expect(neutral(control: 0, support: 0))
    #expect(!neutral(control: 1, support: 0))
    #expect(!neutral(control: 1 << 5, support: 0))
  }

  /// IA32_PQR_ASSOC is the logical processor's live RMID/CLOS ownership and
  /// only exact zero is the architectural default association.
  @Test func x64ResourceControlAssociationNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ResourceControlAssociationNeutral(association: 0))
    for residue in [UInt64(1), 1 << 9, UInt64(1) << 32, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64ResourceControlAssociationNeutral(
        association: residue))
    }
  }

  /// IA32_QM_EVTSEL is the live resource-monitoring query cursor and only
  /// exact zero is the architectural reset event/RMID selection.
  @Test func x64ResourceMonitorSelectionNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ResourceMonitorSelectionNeutral(selection: 0))
    for residue in [UInt64(1), 1 << 7, UInt64(1) << 32, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64ResourceMonitorSelectionNeutral(
        selection: residue))
    }
  }

  /// ENQCMD's PASID is live process-address-space identity and only zero is
  /// the unowned initial component state.
  @Test func x64PASIDStateNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64PASIDStateNeutral(pasid: 0))
    for residue in [UInt64(1), 0x53, 0x8000_0053, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64PASIDStateNeutral(pasid: residue))
    }
  }

  /// MPX supervisor bounds configuration is privileged memory ownership:
  /// enable, preservation and every directory-address bit must be zero.
  @Test func x64MPXSupervisorControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64MPXSupervisorControlNeutral(
        boundsConfiguration: 0))
    for residue in [UInt64(1), 2, 0x1000, 0x1001, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64MPXSupervisorControlNeutral(
          boundsConfiguration: residue))
    }
  }

  /// MPX user state is the architectural initial component pair: every
  /// bound-register byte and every user configuration/status byte is zero.
  @Test func x64MPXUserStateNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64MPXUserStateNeutral(
        boundRegistersOr: 0, boundsControlStatusOr: 0))
    for residue in [UInt64(1), 0x1000, 1 << 63, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64MPXUserStateNeutral(
          boundRegistersOr: residue, boundsControlStatusOr: 0))
      #expect(
        !SoftRebootTrampolineEntryControl.x64MPXUserStateNeutral(
          boundRegistersOr: 0, boundsControlStatusOr: residue))
    }
  }

  /// Hardware duty cycling is neutral only when package force-idle ownership
  /// is disabled and a supporting logical processor carries the architectural
  /// participation default rather than a stopped kernel's block.
  @Test func x64HardwareDutyCycleControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
        packageControl: 0, threadControl: 0, hardwareDutyCycleSupport: 0))
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
        packageControl: 0, threadControl: 1, hardwareDutyCycleSupport: 1))
    for residue in [UInt64(1), 2, 1 << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
          packageControl: residue, threadControl: 1, hardwareDutyCycleSupport: 1))
    }
    for residue in [UInt64(2), 3, 1 << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
          packageControl: 0, threadControl: residue, hardwareDutyCycleSupport: 1))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
        packageControl: 0, threadControl: 0, hardwareDutyCycleSupport: 1))
  }

  /// Hardware P-state request state is the exact architectural initial
  /// component constant on a supporting machine, not merely an approximate
  /// autonomous policy or a zeroed hint file.
  @Test func x64HardwarePStateRequestNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwarePStateRequestNeutral(
        request: 0, hardwarePStateSupport: 0))
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwarePStateRequestNeutral(
        request: 0x8000ff01, hardwarePStateSupport: 1))
    for residue in [UInt64(0), 1, 0x1ff01, 0x8000ff00, 0x8000ff02, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwarePStateRequestNeutral(
          request: residue, hardwarePStateSupport: 1))
    }
  }

  /// Package HWP composition and notification ownership are exact handoff
  /// state independent of the per-thread request component. Positive residue
  /// proves both surfaces were live before entry.
  @Test func x64HardwarePStateMachineControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
        packageRequest: 0, packageRequestSupport: 0, interruptEnable: 0))
    #expect(
      SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
        packageRequest: 0x8000ff01, packageRequestSupport: 1, interruptEnable: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
        packageRequest: 0, packageRequestSupport: 1, interruptEnable: 0))
    for residue in [UInt64(1), 0x1ff01, 0x8000ff00, 0x8000ff02, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
          packageRequest: residue, packageRequestSupport: 1, interruptEnable: 0))
    }
    for residue in [UInt64(1), 2, 3, UInt64(1) << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
          packageRequest: 0x8000ff01, packageRequestSupport: 1, interruptEnable: residue))
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
          packageRequest: 0, packageRequestSupport: 0, interruptEnable: residue))
    }
    for residue in [UInt64(1), 0x8000ff01] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
          packageRequest: residue, packageRequestSupport: 0, interruptEnable: 0))
    }
  }

  /// HWP package-control polarity is persistent routing ownership rather
  /// than a consequence of either request file. Only exact zero is the
  /// architectural reset meaning; any residue, including reserved bits, is
  /// non-neutral machine state.
  @Test func x64HardwarePStateControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64HardwarePStateControlNeutral(control: 0))
    for residue in [UInt64(1), 2, 3, 1 << 32, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64HardwarePStateControlNeutral(control: residue))
    }
  }

  /// HWP feedback is the RWC0 notification handshake for replaced-kernel
  /// hints, not durable hardware-fault evidence. Only exact zero is the
  /// reset handoff; every feedback or reserved bit is non-neutral residue.
  @Test func x64HardwarePStateFeedbackNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64HardwarePStateFeedbackNeutral(status: 0))
    for residue in [UInt64(1), UInt64(1) << 2, UInt64(1) << 3,
      UInt64(1) << 4, UInt64(1) << 5, UInt64(1) << 32, UInt64.max]
    {
      #expect(!SoftRebootTrampolineEntryControl.x64HardwarePStateFeedbackNeutral(status: residue))
    }
  }

  /// Energy/performance bias is live power policy even when it is dormant
  /// behind HWP on a newer machine. Only exact zero is the architectural
  /// handoff; nonzero padding can never be residue-neutral either.
  @Test func x64EnergyPerformanceBiasNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64EnergyPerformanceBiasNeutral(bias: 0))
    for residue in [UInt64(1), 4, 8, 15, 1 << 4, 1 << 32, UInt64.max] {
      #expect(!SoftRebootTrampolineEntryControl.x64EnergyPerformanceBiasNeutral(bias: residue))
    }
  }

  /// Software clock modulation is live power and scheduling ownership. Only
  /// exact zero is the disabled architectural handoff; any enable or duty-cycle
  /// residue is the replaced kernel throttling the replacement machine.
  @Test func x64ClockModulationControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64ClockModulationControlNeutral(modulation: 0))
    for residue in [UInt64(1), 2, 0xe, 0x10, 0x1e, 1 << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64ClockModulationControlNeutral(modulation: residue))
    }
  }

  /// CPUID enumeration control decides whether every later feature leaf is
  /// machine evidence at all. The mixed IA32_MISC_ENABLE word is not exact-zero
  /// state: firmware and power bits may remain nonzero, while LIMIT_CPUID and
  /// XD_DISABLE must both be clear. Zero padding on a non-Intel vendor is neutral.
  @Test func x64CPUIDEnumerationControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64CPUIDEnumerationControlNeutral(miscEnable: 0))
    let featureVisibilityControls = (UInt64(1) << 22) | (UInt64(1) << 34)
    for firmwareOrPowerState in [UInt64(1), UInt64(1) << 0, UInt64(1) << 12,
      UInt64(1) << 16, UInt64(1) << 20, UInt64(1) << 32,
      UInt64.max & ~featureVisibilityControls]
    {
      #expect(
        SoftRebootTrampolineEntryControl.x64CPUIDEnumerationControlNeutral(
          miscEnable: firmwareOrPowerState))
    }
    for residue in [UInt64(1) << 22, UInt64(1) << 34,
      (UInt64(1) << 22) | 1, (UInt64(1) << 34) | (UInt64(1) << 16),
      featureVisibilityControls, UInt64.max]
    {
      #expect(
        !SoftRebootTrampolineEntryControl.x64CPUIDEnumerationControlNeutral(
          miscEnable: residue))
    }
  }

  /// Bus-lock violation controls are execution policy in a mixed
  /// model-specific register. Unsupported surfaces are exact zero padding;
  /// unrelated implementation bits are not exact-zero state, while every
  /// enumerated split/UC disable control itself must be clear.
  @Test func x64BusLockControlNeutralStateIsExact() {
    for support in [(UInt64(0), UInt64(0)), (1, 0), (0, 1), (1, 1)] {
      #expect(
        SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: 0, splitLockSupport: support.0, ucLockSupport: support.1))
    }
    for padding in [UInt64(1) << 28, UInt64(1) << 29, UInt64(1), UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: padding, splitLockSupport: 0, ucLockSupport: 0))
    }
    for unrelated in [UInt64(1), UInt64(1) << 27, UInt64(1) << 31, UInt64(1) << 63] {
      #expect(
        SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: unrelated, splitLockSupport: 1, ucLockSupport: 1))
    }
    for residue in [UInt64(1) << 29, (UInt64(1) << 29) | 1] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: residue, splitLockSupport: 1, ucLockSupport: 0))
      #expect(
        !SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: residue, splitLockSupport: 1, ucLockSupport: 1))
    }
    for residue in [UInt64(1) << 28, (UInt64(1) << 28) | (UInt64(1) << 63)] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: residue, splitLockSupport: 0, ucLockSupport: 1))
      #expect(
        !SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: residue, splitLockSupport: 1, ucLockSupport: 1))
    }
    #expect(
      SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
        memoryControl: UInt64(1) << 28, splitLockSupport: 1, ucLockSupport: 0))
    #expect(
      SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
        memoryControl: UInt64(1) << 29, splitLockSupport: 0, ucLockSupport: 1))
  }

  /// Thermal interrupt generation enables are live interrupt ownership.
  /// Only exact zero in both registers is the architectural reset handoff;
  /// any enable residue in either the core or the package control is the
  /// replaced kernel's generation composition surviving the jump.
  @Test func x64ThermalInterruptControlNeutralStateIsExact() {
    #expect(
      SoftRebootTrampolineEntryControl.x64ThermalInterruptControlNeutral(
        control: 0, packageControl: 0))
    for residue in [UInt64(1), 2, 0x10, 0x8000, 1 << 24, 1 << 32, UInt64.max] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64ThermalInterruptControlNeutral(
          control: residue, packageControl: 0))
      #expect(
        !SoftRebootTrampolineEntryControl.x64ThermalInterruptControlNeutral(
          control: 0, packageControl: residue))
    }
  }

  /// Machine-check CTL/CTL2, global, local-routing and CR4 master controls
  /// are execution-control composition. Exact width evidence is required on a
  /// supporting machine; hardware error status/address/miscellaneous records
  /// remain evidence and are deliberately outside the neutral-control proof.
  @Test func x64MachineCheckControlNeutralStateIsExact() {
    func neutral(
      support: UInt64 = 1, banks: UInt64 = 4,
      global: UInt64 = 0, controls: UInt64 = 0,
      correctedSupport: UInt64 = 0, correctedControls: UInt64 = 0,
      localSupport: UInt64 = 0, localControl: UInt64 = 0,
      cr4Enable: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64MachineCheckControlNeutral(
        machineCheckSupport: support, bankCount: banks,
        globalControl: global, controlOr: controls,
        correctedInterruptSupport: correctedSupport,
        correctedInterruptControlOr: correctedControls,
        localMachineCheckSupport: localSupport,
        localMachineCheckControl: localControl,
        cr4Enable: cr4Enable)
    }
    #expect(neutral(support: 0, banks: 0))
    #expect(neutral())
    #expect(neutral(banks: 1))
    #expect(neutral(banks: 32, correctedSupport: 1, localSupport: 1))
    #expect(!neutral(support: 2))
    #expect(!neutral(support: 0, banks: 1))
    #expect(!neutral(support: 0, correctedSupport: 1))
    #expect(!neutral(banks: 0))
    #expect(!neutral(banks: 33))
    #expect(!neutral(global: 1))
    #expect(!neutral(global: UInt64.max))
    #expect(!neutral(controls: 1))
    #expect(!neutral(controls: UInt64(1) << 63))
    #expect(!neutral(correctedControls: 1))
    #expect(!neutral(correctedControls: 1 << 30))
    #expect(!neutral(localControl: 1))
    #expect(!neutral(cr4Enable: 1))
    #expect(!neutral(cr4Enable: 2))
    #expect(!neutral(correctedSupport: 2))
    #expect(!neutral(localSupport: 2))
  }

  /// Branch-trace generation, architectural LBR composition and explicit
  /// control-flow records are independently observable. Zero depth padding is
  /// neutral only for a machine without the architectural feature; with the
  /// feature the entered depth is exactly the machine's maximum reset depth.
  @Test func x64BranchRecordNeutralStateIsExact() {
    func neutral(
      debugControl: UInt64 = 0, control: UInt64 = 0, depth: UInt64 = 0,
      maximum: UInt64 = 0, records: UInt64 = 0, ler: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64BranchRecordNeutral(
        debugControl: debugControl, lbrControl: control, lbrDepth: depth,
        maximumDepth: maximum, lbrRecordOr: records, lerRecordOr: ler)
    }
    #expect(neutral())
    #expect(neutral(depth: 32, maximum: 32))
    #expect(neutral(depth: 64, maximum: 64))
    #expect(!neutral(debugControl: 1))
    #expect(!neutral(debugControl: 1 << 7))
    #expect(!neutral(debugControl: 1 << 24))
    #expect(!neutral(control: 1))
    #expect(!neutral(control: 1 << 22))
    #expect(!neutral(depth: 8, maximum: 0))
    #expect(!neutral(depth: 0, maximum: 32))
    #expect(!neutral(depth: 8, maximum: 32))
    #expect(!neutral(depth: 7, maximum: 7))
    #expect(!neutral(depth: 72, maximum: 72))
    #expect(!neutral(records: 1))
    #expect(!neutral(records: UInt64(1) << 63))
    #expect(!neutral(ler: 1))
    #expect(!neutral(ler: UInt64.max))
  }

  /// Processor-trace control, output, filtering, trigger composition and
  /// sticky status are independently observable. Zero padding is neutral only
  /// as fixed-width absence evidence; an implemented output cursor instead
  /// resets to exactly the architectural forced-one low bits.
  @Test func x64ProcessorTraceControlNeutralStateIsExact() {
    func neutral(
      control: UInt64 = 0, status: UInt64 = 0, outputBase: UInt64 = 0,
      outputMask: UInt64 = 0, cr3Match: UInt64 = 0, addresses: UInt64 = 0,
      triggers: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.x64ProcessorTraceControlNeutral(
        control: control, status: status, outputBase: outputBase,
        outputMaskPointers: outputMask, cr3Match: cr3Match, addressFilterOr: addresses,
        triggerConfigOr: triggers)
    }
    #expect(neutral())
    #expect(neutral(outputMask: 0x7f))
    #expect(!neutral(control: 1))
    #expect(!neutral(control: 1 << 8))
    // FilterEn and ContextEn are processor-owned dynamic indications whose
    // writes are architecturally ignored while tracing is inactive. TriggerEn
    // is different: clearing TraceEn deasserts it, so it remains exact
    // ownership evidence, as does every writable sticky or byte-count bit.
    #expect(neutral(status: 1))
    #expect(neutral(status: 2))
    #expect(neutral(status: 3))
    #expect(!neutral(status: 1 << 2))
    #expect(!neutral(status: 1 << 3))
    #expect(!neutral(status: 1 << 4))
    #expect(!neutral(status: 1 << 5))
    #expect(!neutral(status: UInt64(1) << 32))
    #expect(!neutral(outputBase: 0x1000))
    #expect(!neutral(outputMask: 1))
    #expect(!neutral(outputMask: 0x80))
    #expect(!neutral(outputMask: 1 << 32))
    #expect(!neutral(cr3Match: 0x1000))
    #expect(!neutral(addresses: 1))
    #expect(!neutral(addresses: UInt64.max))
    #expect(!neutral(triggers: 1))
    #expect(!neutral(triggers: UInt64(1) << 63))
  }

  /// Every x64 CET and FRED control, event-stack or shadow-stack pointer word is
  /// independently observable: one surviving nonzero word makes entry unclean.
  @Test func x64ControlFlowMSRNeutralStateIsExact() {
    var words = InlineArray<16, UInt64>(repeating: 0)
    #expect(SoftRebootTrampolineEntryControl.x64ControlFlowMSRNeutral(words))
    for index in words.indices {
      words[index] = 1
      #expect(!SoftRebootTrampolineEntryControl.x64ControlFlowMSRNeutral(words))
      words[index] = 0
    }
  }

  /// Every x64 hardware-debug address and enable is independently observable:
  /// one surviving nonzero word makes entry unclean, while zeroed DR6 status
  /// is outside the contract rather than required of it.
  @Test func x64DebugControlNeutralStateIsExact() {
    func neutral(dr0: UInt64 = 0, dr1: UInt64 = 0, dr2: UInt64 = 0, dr3: UInt64 = 0, dr7: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.x64DebugControlNeutral(
        dr0: dr0, dr1: dr1, dr2: dr2, dr3: dr3, dr7: dr7)
    }
    #expect(neutral())
    // DR7 bit 10 is architectural fixed state on implementations which read
    // it as one; it is not a debug enable or condition chosen by the old kernel.
    #expect(neutral(dr7: 1 << 10))
    #expect(!neutral(dr0: 1))
    #expect(!neutral(dr1: 1))
    #expect(!neutral(dr2: 1))
    #expect(!neutral(dr3: 1))
    #expect(!neutral(dr7: 1))
  }

  /// x64 CR2 is exact: zero is neutral and any surviving linear address is
  /// architectural evidence of the old machine's most recent page fault.
  @Test func x64PageFaultAddressNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(cr2: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(cr2: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(
        cr2: 0x0000_5151_5151_5000))
    #expect(
      !SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(
        cr2: 0xffff_ffff_ffff_ffff))
  }

  /// x64 CR8 is exact: zero passes every interrupt priority as at reset,
  /// and any surviving priority or reserved bit is interrupt-acceptance
  /// control of the old machine.
  @Test func x64TaskPriorityControlNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(cr8: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(cr8: 1))
    #expect(!SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(cr8: 15))
    #expect(
      !SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(
        cr8: 0xffff_ffff_ffff_ffff))
  }

  /// The x64 TSC-deadline timer is exact: zero is the disarmed state and any
  /// surviving deadline is countdown execution control of the old kernel.
  @Test func x64TscDeadlineNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 0xffff_ffff_ffff_ffff))
  }

  /// The x64 timestamp adjustment is exact: zero is the reset time base and
  /// any surviving offset belongs to the old kernel's clock composition.
  @Test func x64TscAdjustNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64TscAdjustNeutral(adjust: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64TscAdjustNeutral(adjust: 1))
    #expect(!SoftRebootTrampolineEntryControl.x64TscAdjustNeutral(adjust: 0xffff_ffff_ffff_ffff))
  }

  /// The x64 timestamp auxiliary word is exact: zero is the reset processor
  /// identity handoff and any surviving value is the old kernel's composition.
  @Test func x64TscAuxNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64TscAuxNeutral(aux: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64TscAuxNeutral(aux: 1))
    #expect(!SoftRebootTrampolineEntryControl.x64TscAuxNeutral(aux: 0xffff_ffff_ffff_ffff))
  }

  /// x64 descriptor, segment-base and system-entry neutrality are exact:
  /// every surviving nonzero word is control or a pointer owned before the jump.
  @Test func x64EntryControlNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.x64DescriptorTableNeutral(gdtBase: 0, gdtLimit: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64DescriptorTableNeutral(gdtBase: 1, gdtLimit: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64DescriptorTableNeutral(gdtBase: 0, gdtLimit: 1)
    exact = exact && SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(
      fsBase: 0, gsBase: 0, kernelGSBase: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(
      fsBase: 1, gsBase: 0, kernelGSBase: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(
      fsBase: 0, gsBase: 1, kernelGSBase: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(
      fsBase: 0, gsBase: 0, kernelGSBase: 1)
    exact = exact && SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(
      star: 0, lstar: 0, sfmask: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(
      star: 1, lstar: 0, sfmask: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(
      star: 0, lstar: 1, sfmask: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(
      star: 0, lstar: 0, sfmask: 1)
    exact = exact && SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
      cstar: 0, sysenterCS: 0, sysenterESP: 0, sysenterEIP: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
      cstar: 1, sysenterCS: 0, sysenterESP: 0, sysenterEIP: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
      cstar: 0, sysenterCS: 1, sysenterESP: 0, sysenterEIP: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
      cstar: 0, sysenterCS: 0, sysenterESP: 1, sysenterEIP: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
      cstar: 0, sysenterCS: 0, sysenterESP: 0, sysenterEIP: 1)
    #expect(exact)
  }

  /// x64 branch-prediction neutrality is fail closed rather than zeroed:
  /// every enumerated stationary barrier is on, no other control survives,
  /// IBPB has no persistent bit, and Automatic IBRS is proven in EFER.
  @Test func x64SpeculationControlNeutralStateIsExact() {
    func neutral(specCtrl: UInt64, capabilities: UInt64, efer: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.x64SpeculationControlNeutral(
        specCtrl: specCtrl, capabilities: capabilities, efer: efer)
    }
    #expect(neutral(specCtrl: 0, capabilities: 0))
    #expect(neutral(specCtrl: 0, capabilities: 2))  // IBPB alone is a command, not state.
    #expect(neutral(specCtrl: 1, capabilities: 1))
    #expect(neutral(specCtrl: 1 | 0x40 | 0x400, capabilities: 1 | 2 | 4 | 8))
    #expect(
      neutral(specCtrl: 1 | 0x40 | 0x400, capabilities: 1 | 2 | 4 | 8 | 32))
    #expect(neutral(specCtrl: 0x40 | 0x400, capabilities: 4 | 8))
    #expect(
      neutral(specCtrl: 1, capabilities: 1 | 16, efer: 1 << 21))
    #expect(!neutral(specCtrl: 0, capabilities: 1))
    #expect(!neutral(specCtrl: 1, capabilities: 4))
    #expect(!neutral(specCtrl: 1 | 2, capabilities: 1))
    #expect(!neutral(specCtrl: 1 | 0x40 | 0x400 | 0x800, capabilities: 1 | 4 | 8))
    #expect(!neutral(specCtrl: 1, capabilities: 1 | 16, efer: 0))
    #expect(!neutral(specCtrl: 1, capabilities: 1, efer: 1 << 21))
  }

  /// x64's null IDTR is exact: either a nonzero base or a nonzero limit is
  /// live failure-edge control inherited from the old kernel.
  @Test func x64InterruptVectorNeutralStateIsExact() {
    func neutral(base: UInt64 = 0, limit: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.x64InterruptVectorNeutral(idtBase: base, idtLimit: limit)
    }
    var exact = neutral()
    exact = exact && !neutral(base: 1)
    exact = exact && !neutral(limit: 1)
    exact = exact && !neutral(base: 0xffff_f000, limit: 0xff)
    #expect(exact)
  }

  /// rv64's unrelated environment and floating-point/vector state survive;
  /// pointer masking, cache-maintenance access, I/O-fence ordering,
  /// control-flow enforcement, supervisor user access, executable-memory
  /// data reads, user endianness, landing-pad expectation and the armed
  /// double-trap edge are trampoline-owned residue.
  @Test func rv64NeutralStateIsExact() {
    let configuration: UInt64 = (1 << 1) | (1 << 8) | (1 << 34)
    let status: UInt64 = 0x6600  // FS=Dirty and VS=Dirty, as kernel entry establishes.
    #expect(
      SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: configuration, sstatus: status))
    for control in [UInt64(1), 1 << 4, 1 << 5, 1 << 6, 1 << 7] {
      #expect(
        !SoftRebootTrampolineEntryControl.rv64Neutral(
          senvcfg: configuration | control, sstatus: status))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: configuration | 0x4, sstatus: status))
    #expect(
      !SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: configuration | 0x8, sstatus: status))
    #expect(
      !SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: configuration | (1 << 32), sstatus: status))
    #expect(
      !SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: configuration | (1 << 33), sstatus: status))
    for control in [UInt64(1) << 6, 1 << 18, 1 << 19, 1 << 23, 1 << 24] {
      #expect(
        !SoftRebootTrampolineEntryControl.rv64Neutral(
          senvcfg: configuration, sstatus: status | control))
    }
    for lazyOrUnknown in [UInt64(0), 0x200, 0x400, 0x2000, 0x4000, 0x600, 0x6000] {
      #expect(
        !SoftRebootTrampolineEntryControl.rv64Neutral(
          senvcfg: configuration, sstatus: lazyOrUnknown))
    }
  }

  /// rv64 scalar floating-point and vector neutrality is exact whole-lane
  /// erasure, not merely the correct FS/VS availability fields: one surviving
  /// data, rounding, type, length, start or fixed-point-control bit fails.
  @Test func rv64FloatingPointVectorStateNeutralStateIsExact() {
    func neutral(
      floatingPointOr: UInt64 = 0, fcsr: UInt64 = 0, vectorOr: UInt64 = 0,
      vectorType: UInt64 = 0, vectorLength: UInt64 = 0, vectorStart: UInt64 = 0,
      vectorCSR: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64FloatingPointVectorStateNeutral(
        floatingPointOr: floatingPointOr, fcsr: fcsr, vectorOr: vectorOr,
        vectorType: vectorType, vectorLength: vectorLength, vectorStart: vectorStart,
        vectorCSR: vectorCSR)
    }
    var exact = neutral()
    exact = exact && !neutral(floatingPointOr: 1)
    exact = exact && !neutral(fcsr: 1)
    exact = exact && !neutral(vectorOr: 1)
    exact = exact && !neutral(vectorType: 1)
    exact = exact && !neutral(vectorLength: 1)
    exact = exact && !neutral(vectorStart: 1)
    exact = exact && !neutral(vectorCSR: 1)
    exact = exact && !neutral(vectorType: 1 << 63)
    #expect(exact)
  }

  /// rv64 trap control is exact independently of pending status: any vector
  /// or interrupt-enable bit crosses execution-control ownership.
  @Test func rv64TrapControlNeutralStateIsExact() {
    func neutral(stvec: UInt64 = 0, sie: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.rv64TrapControlNeutral(stvec: stvec, sie: sie)
    }
    var exact = neutral()
    exact = exact && !neutral(stvec: 4)
    exact = exact && !neutral(sie: 1)
    exact = exact && !neutral(stvec: 0x8000_1000, sie: 0x222)
    #expect(exact)
  }

  /// rv64 supervisor scratch is exact kernel-mode ownership: only zero is
  /// the state in which kernel text may trap, while any residue can become
  /// live context-exchange memory identity after a new vector is installed.
  @Test func rv64SupervisorScratchNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(sscratch: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(sscratch: 1)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(
      sscratch: 0x8000_1000)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(
      sscratch: UInt64.max)
    #expect(exact)
  }

  /// rv64 live trap-frame evidence is exact: the interrupted instruction,
  /// its cause and its trap-specific evidence all belong to a trap of the
  /// machine being replaced until a new trap publishes them, so even one
  /// surviving bit fails boot-equivalent entry.
  @Test func rv64SupervisorTrapFrameNeutralStateIsExact() {
    func neutral(sepc: UInt64 = 0, scause: UInt64 = 0, stval: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.rv64SupervisorTrapFrameNeutral(
        sepc: sepc, scause: scause, stval: stval)
    }
    var exact = neutral()
    exact = exact && !neutral(sepc: 4)
    exact = exact && !neutral(sepc: 0xffff_ffff_ffff_fffc)
    exact = exact && !neutral(scause: 9)
    exact = exact && !neutral(scause: (1 << 63) | 9)
    exact = exact && !neutral(stval: 1)
    exact = exact && !neutral(stval: 0x5a5a_5a5a)
    #expect(exact)
  }

  /// rv64 supervisor countdown ownership has fail-closed polarity: zero is
  /// an already reached compare rather than neutral state, while only the
  /// maximum unsigned cursor is disarmed. One missing bit is a deadline
  /// choice that can become live before the replacement publishes its own.
  @Test func rv64SupervisorTimerNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(
      stimecmp: UInt64.max)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(stimecmp: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(stimecmp: 1)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(stimecmp: 0x1000)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(
      stimecmp: UInt64.max - 1)
    #expect(exact)
  }

  /// rv64 supervisor counter access is exact: zero is fail closed and every
  /// surviving bit is user-visible counter policy of the replaced kernel.
  @Test func rv64CounterAccessNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: 1)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: 2)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: 4)
    exact = exact && !SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(
      scounteren: 0xffff_ffff_ffff_ffff)
    #expect(exact)
  }

  /// rv64 predictor overwrite evidence is relational rather than a restated
  /// trampoline size: the retired count must move from the copied instruction
  /// count by the dynamic overwrite work exactly, rejecting omitted,
  /// truncated and extended overwrites.
  @Test func rv64PredictionOverwriteEvidenceFollowsExecution() {
    func expected(
      _ copied: UInt64, branch: UInt16, returnStack: UInt16, interruptBanks: UInt16 = 1
    ) -> UInt64 {
      var count = copied + 3 * (UInt64(branch) - 1)
      let returned = 3 * UInt64(returnStack)
      if returned >= 4 { count += returned - 4 } else { count -= 4 - returned }
      return count + 10 * (UInt64(interruptBanks) - 1)
    }
    func observed(
      _ retired: UInt64, copied: UInt64, branch: UInt16, returnStack: UInt16,
      interruptBanks: UInt16 = 1
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64PredictionOverwriteObserved(
        retiredInstructions: retired, copiedInstructions: copied,
        branchHistoryIterations: branch, returnStackDepth: returnStack,
        interruptBanks: interruptBanks)
    }
    for copied in [UInt64(8), 37, 4096] {
      for depths in [(UInt16(1), UInt16(1)), (UInt16(2), UInt16(4)), (UInt16(64), UInt16(32))] {
        let exactCount = expected(copied, branch: depths.0, returnStack: depths.1)
        var exact = observed(exactCount, copied: copied, branch: depths.0, returnStack: depths.1)
        exact = exact && !observed(exactCount - 1, copied: copied, branch: depths.0, returnStack: depths.1)
        exact = exact && !observed(exactCount + 1, copied: copied, branch: depths.0, returnStack: depths.1)
        #expect(exact)
      }
      // More overwrite work requires more retired instructions: the count
      // exact for the shallow form is not evidence of the deeper form.
      let shallow = expected(copied, branch: 2, returnStack: 2)
      #expect(!observed(shallow, copied: copied, branch: 64, returnStack: 32))
      for banks in [UInt16(4), 32] {
        let wide = expected(copied, branch: 2, returnStack: 2, interruptBanks: banks)
        #expect(observed(wide, copied: copied, branch: 2, returnStack: 2, interruptBanks: banks))
        #expect(!observed(wide, copied: copied, branch: 2, returnStack: 2, interruptBanks: banks - 1))
      }
    }
    #expect(!observed(4096, copied: 128, branch: 0, returnStack: 1))
    #expect(!observed(4096, copied: 128, branch: 1, returnStack: 0))
    #expect(!observed(4096, copied: 128, branch: 1, returnStack: 1, interruptBanks: 0))
    #expect(!observed(4096, copied: 128, branch: 1, returnStack: 1, interruptBanks: 33))
    #expect(!observed(UInt64.max, copied: UInt64.max, branch: 64, returnStack: 32))
  }

  /// rv64 has no VMXON-like hypervisor enable because the H extension is the
  /// supervisor profile itself. The neutral handoff is therefore exact:
  /// hstatus carries only the 64-bit virtual-supervisor baseline while guest
  /// translation and every delegation, interrupt, counter, environment,
  /// time control is zero.
  @Test func rv64HypervisorControlNeutralStateIsExact() {
    func neutral(
      hstatus: UInt64 = 2 << 32, hgatp: UInt64 = 0, hedeleg: UInt64 = 0,
      hideleg: UInt64 = 0, hvip: UInt64 = 0, hie: UInt64 = 0, hcounteren: UInt64 = 0,
      henvcfg: UInt64 = 0, hgeie: UInt64 = 0, htimedelta: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64HypervisorControlNeutral(
        hstatus: hstatus, hgatp: hgatp, hedeleg: hedeleg, hideleg: hideleg, hvip: hvip,
        hie: hie, hcounteren: hcounteren, henvcfg: henvcfg, hgeie: hgeie,
        htimedelta: htimedelta)
    }
    var exact = neutral()
    exact = exact && !neutral(hstatus: 0)
    exact = exact && !neutral(hstatus: (2 << 32) | (1 << 21))
    exact = exact && !neutral(hgatp: 1)
    exact = exact && !neutral(hedeleg: 1)
    exact = exact && !neutral(hideleg: 4)
    exact = exact && !neutral(hvip: 4)
    exact = exact && !neutral(hie: 4)
    exact = exact && !neutral(hcounteren: 1)
    exact = exact && !neutral(henvcfg: 1)
    exact = exact && !neutral(hgeie: 2)
    exact = exact && !neutral(htimedelta: 1)
    #expect(exact)
  }

  /// Live hypervisor scratch ownership is exact independently of trap
  /// control: a residue is memory ownership of the replaced hypervisor, not
  /// initial state of a kernel that has installed no hypervisor trap
  /// composition.
  @Test func rv64HypervisorScratchNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(hscratch: 0))
    #expect(!SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(hscratch: 1))
    #expect(!SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(hscratch: 0x1000))
    #expect(!SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(hscratch: UInt64.max))
  }

  /// AIA virtual interrupt enables are exact only after fixed-one hardware
  /// policy is separated from writable residue: matching zero or fixed-one
  /// masks are neutral, while any writable bit present only in the entered
  /// sample is replaced-hypervisor ownership.
  @Test func rv64VirtualInterruptEnableNeutralStateIsExact() {
    func neutral(hvien: UInt64, fixedOnes: UInt64) -> Bool {
      SoftRebootTrampolineEntryControl.rv64VirtualInterruptEnableNeutral(
        hvien: hvien, fixedOnes: fixedOnes)
    }
    var exact = neutral(hvien: 0, fixedOnes: 0)
    exact = exact && neutral(hvien: 1 << 13, fixedOnes: 1 << 13)
    exact = exact && neutral(
      hvien: (1 << 13) | (1 << 63), fixedOnes: (1 << 13) | (1 << 63))
    exact = exact && !neutral(hvien: 1 << 13, fixedOnes: 0)
    exact = exact && !neutral(hvien: (1 << 13) | (1 << 16), fixedOnes: 1 << 13)
    exact = exact && !neutral(hvien: 0, fixedOnes: 1 << 13)
    exact = exact && !neutral(hvien: UInt64.max, fixedOnes: 0)
    #expect(exact)
  }

  /// AIA virtual interrupt control and priority policy are exact: one
  /// surviving injection-control or priority bit is dormant policy of the
  /// replaced hypervisor, while zero is representable even where a priority
  /// byte is read-only zero.
  @Test func rv64VirtualInterruptControlNeutralStateIsExact() {
    func neutral(hvictl: UInt64 = 0, hviprio1: UInt64 = 0, hviprio2: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.rv64VirtualInterruptControlNeutral(
        hvictl: hvictl, hviprio1: hviprio1, hviprio2: hviprio2)
    }
    var exact = neutral()
    exact = exact && !neutral(hvictl: 1 << 30)
    exact = exact && !neutral(hvictl: 1)
    exact = exact && !neutral(hvictl: 0x4010_0301)
    exact = exact && !neutral(hviprio1: 1)
    exact = exact && !neutral(hviprio1: 0x0101_0101_0101_0101)
    exact = exact && !neutral(hviprio2: 1 << 56)
    exact = exact && !neutral(hviprio2: UInt64.max)
    #expect(exact)
  }

  /// Live hypervisor trap-specific evidence is exact independently of the
  /// control file: a surviving address/access word or instruction word is
  /// attribution evidence of the machine being replaced, never initial state
  /// of a kernel that has not yet trapped.
  @Test func rv64HypervisorTrapEvidenceNeutralStateIsExact() {
    func neutral(htval: UInt64 = 0, htinst: UInt64 = 0) -> Bool {
      SoftRebootTrampolineEntryControl.rv64HypervisorTrapEvidenceNeutral(
        htval: htval, htinst: htinst)
    }
    var exact = neutral()
    exact = exact && !neutral(htval: 1)
    exact = exact && !neutral(htval: 0x1000)
    exact = exact && !neutral(htinst: 1)
    exact = exact && !neutral(htinst: 0x0000_0013)
    exact = exact && !neutral(htval: UInt64.max, htinst: UInt64.max)
    #expect(exact)
  }

  /// The dormant virtual-supervisor bank is exact reset state rather than
  /// zeroed noise: vsstatus must retain the mandatory 64-bit UXL baseline,
  /// while every trap, interrupt, translation, scratch and timer word is zero.
  /// One surviving bit in any independent word fails entry.
  @Test func rv64GuestSystemStateNeutralStateIsExact() {
    func neutral(
      vsstatus: UInt64 = 2 << 32, vsie: UInt64 = 0, vstvec: UInt64 = 0,
      vsscratch: UInt64 = 0, vsepc: UInt64 = 0, vscause: UInt64 = 0,
      vstval: UInt64 = 0, vsip: UInt64 = 0, vsatp: UInt64 = 0,
      vstimecmp: UInt64 = 0, vsiselect: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64GuestSystemStateNeutral(
        vsstatus: vsstatus, vsie: vsie, vstvec: vstvec, vsscratch: vsscratch,
        vsepc: vsepc, vscause: vscause, vstval: vstval, vsip: vsip,
        vsatp: vsatp, vstimecmp: vstimecmp, vsiselect: vsiselect)
    }
    var exact = neutral()
    exact = exact && !neutral(vsstatus: 0)
    exact = exact && !neutral(vsstatus: (2 << 32) | 2)
    exact = exact && !neutral(vsstatus: (2 << 32) | 0x6600)
    exact = exact && !neutral(vsie: 2)
    exact = exact && !neutral(vstvec: 0x1000)
    exact = exact && !neutral(vsscratch: 1)
    exact = exact && !neutral(vsepc: 0x4000)
    exact = exact && !neutral(vscause: (1 << 63) | 9)
    exact = exact && !neutral(vstval: 1)
    exact = exact && !neutral(vsip: 1 << 5)
    exact = exact && !neutral(vsatp: 1)
    exact = exact && !neutral(vsatp: UInt64(8) << 60)
    exact = exact && !neutral(vstimecmp: 1)
    exact = exact && !neutral(vsiselect: 1)
    exact = exact && !neutral(vsiselect: 0x80)
    #expect(exact)
  }

  /// Every supervisor and hypervisor state-enable word is independently
  /// observable: a surviving grant exposes extension state Tarwin does not
  /// context-switch or makes that grant available to a later guest.
  @Test func rv64StateEnableControlNeutralStateIsExact() {
    func neutral(
      sstateen0: UInt64 = 0, sstateen1: UInt64 = 0, sstateen2: UInt64 = 0,
      sstateen3: UInt64 = 0, hstateen0: UInt64 = 0, hstateen1: UInt64 = 0,
      hstateen2: UInt64 = 0, hstateen3: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64StateEnableControlNeutral(
        sstateen0: sstateen0, sstateen1: sstateen1, sstateen2: sstateen2,
        sstateen3: sstateen3, hstateen0: hstateen0, hstateen1: hstateen1,
        hstateen2: hstateen2, hstateen3: hstateen3)
    }
    var exact = neutral()
    exact = exact && !neutral(sstateen0: 1)
    exact = exact && !neutral(sstateen1: 1 << 63)
    exact = exact && !neutral(sstateen2: 1)
    exact = exact && !neutral(sstateen3: 1 << 63)
    exact = exact && !neutral(hstateen0: 1)
    exact = exact && !neutral(hstateen1: 1 << 63)
    exact = exact && !neutral(hstateen2: 1 << 63)
    exact = exact && !neutral(hstateen3: 1 << 63)
    #expect(exact)
  }

  /// Interrupt-file delivery, threshold composition, pending messages and
  /// enable policy are independently observable even though the two arrays
  /// are OR-reduced for fixed-width evidence.
  @Test func rv64InterruptFileNeutralStateIsExact() {
    func neutral(
      delivery: UInt64 = 0, threshold: UInt64 = 1,
      pending: UInt64 = 0, enable: UInt64 = 0, selector: UInt64 = 0
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64InterruptFileNeutral(
        delivery: delivery, threshold: threshold, pendingOr: pending, enableOr: enable,
        selector: selector)
    }
    var exact = neutral()
    exact = exact && !neutral(delivery: 1)
    exact = exact && !neutral(delivery: 0x4000_0000)
    exact = exact && !neutral(threshold: 0)
    exact = exact && !neutral(threshold: 2)
    exact = exact && !neutral(threshold: 2047)
    exact = exact && !neutral(pending: 1)
    exact = exact && !neutral(pending: UInt64(1) << 63)
    exact = exact && !neutral(enable: 1)
    exact = exact && !neutral(enable: UInt64.max)
    exact = exact && !neutral(selector: 1)
    exact = exact && !neutral(selector: 0x72)
    #expect(exact)
  }

  /// Every sampled non-argument integer register is independently
  /// observable: one surviving nonzero word makes trampoline entry unclean.
  @Test func integerRegisterResidueIsExact() {
    var words = InlineArray<32, UInt64>(repeating: 0)
    #expect(SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(words))
    for index in words.indices {
      words[index] = 1
      #expect(!SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(words))
      words[index] = 0
    }
  }
}
