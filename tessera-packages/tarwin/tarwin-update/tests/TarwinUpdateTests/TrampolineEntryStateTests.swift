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

  /// A nonzero aarch64 vector base is control over every later synchronous
  /// exception; only the trampoline's fail-closed zero is neutral.
  @Test func aarch64TrapVectorNeutralStateIsExact() {
    var exact = SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(vbarEL2: 0)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(vbarEL2: 1)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(vbarEL2: 0x4000_0000)
    exact = exact && !SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(
      vbarEL2: 0xffff_ffff_ffff_ffff)
    #expect(exact)
  }

  /// CET, event delivery, address-space separation and linear-address
  /// masking, segment-control instructions, supervisor and user protection
  /// keys, supervisor access protections, write enforcement, process-context
  /// identifiers and global translations must not cross the x64 trampoline's
  /// root switch, while the long-mode enables of the machine remain
  /// architectural state.
  @Test func x64NeutralStateIsExact() {
    let architecturalCR4: UInt64 = (1 << 5) | (1 << 2)  // PAE, with TSD closed.
    let architecturalCR0: UInt64 = 0x8000_0001  // PG and PE, with WP clear.
    let flags: UInt64 = 0x2
    #expect(
      SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00, rflags: flags))
    // TSD must be present rather than absent: it is the fail-closed user
    // timestamp-counter access control until the entered kernel publishes its grant.
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4 & ~(UInt64(1) << 2), efer: 0xd00,
        rflags: flags))
    for bit in [7, 11, 12, 13, 14, 16, 17, 20, 21, 22, 23, 24, 27, 28, 32] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4 | (UInt64(1) << bit), efer: 0xd00,
          rflags: flags))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0 | (1 << 16), cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00, rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00 | (1 << 12), rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00 | 1, rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr3: 0x1000, cr4: architecturalCR4, efer: 0xd00, rflags: flags | (1 << 18)))
    // CR3 control bits are not part of the root's physical address: PCID,
    // cache controls and user linear-address masking are old-kernel residue.
    for control in [UInt64(1), UInt64(1) << 3, UInt64(1) << 4, UInt64(1) << 61, UInt64(1) << 62] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr3: 0x1000 | control, cr4: architecturalCR4, efer: 0xd00,
          rflags: flags))
    }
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

  /// The x64 TSC-deadline timer is exact: zero is the disarmed state and any
  /// surviving deadline is countdown execution control of the old kernel.
  @Test func x64TscDeadlineNeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 0))
    #expect(!SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 1))
    #expect(
      !SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 0xffff_ffff_ffff_ffff))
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
  /// pointer masking, control-flow enforcement and supervisor user access are
  /// trampoline-owned residue.
  @Test func rv64NeutralStateIsExact() {
    let configuration: UInt64 = 1 | (1 << 4) | (1 << 6)
    let status: UInt64 = 0x6600  // FS=Dirty and VS=Dirty, as kernel entry establishes.
    #expect(
      SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: configuration, sstatus: status))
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
    #expect(
      !SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: configuration, sstatus: status | (1 << 18)))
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
    func expected(_ copied: UInt64, branch: UInt16, returnStack: UInt16) -> UInt64 {
      var count = copied + 3 * (UInt64(branch) - 1)
      let returned = 3 * UInt64(returnStack)
      if returned >= 4 { count += returned - 4 } else { count -= 4 - returned }
      return count
    }
    func observed(
      _ retired: UInt64, copied: UInt64, branch: UInt16, returnStack: UInt16
    ) -> Bool {
      SoftRebootTrampolineEntryControl.rv64PredictionOverwriteObserved(
        retiredInstructions: retired, copiedInstructions: copied,
        branchHistoryIterations: branch, returnStackDepth: returnStack)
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
    }
    #expect(!observed(4096, copied: 128, branch: 0, returnStack: 1))
    #expect(!observed(4096, copied: 128, branch: 1, returnStack: 0))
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
