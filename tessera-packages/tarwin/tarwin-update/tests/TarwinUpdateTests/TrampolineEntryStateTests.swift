import TarwinUpdate
import Testing

@Suite struct TrampolineEntryStateTests {
  /// Each control-flow, privileged-access or stale translation bit the
  /// aarch64 trampoline owns independently makes an entry non-neutral;
  /// unrelated implemented state does not.
  @Test func aarch64NeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64Neutral(sctlrEL2: 0, pan: 0, tco: 0, gcscrEL2: 0, gcscre0EL1: 0))
    for bit in [0, 2, 26, 27, 30, 31, 35, 36, 38, 39, 40, 41, 42, 43, 57] {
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

  /// CET, address-space separation, supervisor and user protection keys,
  /// supervisor access protections, write enforcement, process-context
  /// identifiers and global translations must not cross the x64 trampoline's
  /// root switch, while the long-mode enables of the machine remain
  /// architectural state.
  @Test func x64NeutralStateIsExact() {
    let architecturalCR4: UInt64 = 1 << 5  // PAE
    let architecturalCR0: UInt64 = 0x8000_0001  // PG and PE, with WP clear.
    let flags: UInt64 = 0x2
    #expect(
      SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr4: architecturalCR4, efer: 0xd00, rflags: flags))
    for bit in [7, 11, 13, 14, 17, 20, 21, 22, 23, 24, 27, 32] {
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: architecturalCR0, cr4: architecturalCR4 | (UInt64(1) << bit), efer: 0xd00,
          rflags: flags))
    }
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0 | (1 << 16), cr4: architecturalCR4, efer: 0xd00, rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr4: architecturalCR4, efer: 0xd00 | (1 << 12), rflags: flags))
    #expect(
      !SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: architecturalCR0, cr4: architecturalCR4, efer: 0xd00, rflags: flags | (1 << 18)))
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
