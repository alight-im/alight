import Testing

@testable import TarwinHV

private func words(_ count: Int, _ body: (inout [UInt64]) -> Void = { _ in }) -> [UInt64] {
  var storage = [UInt64](repeating: 0, count: count)
  body(&storage)
  return storage
}

private func validArm(
  _ storage: [UInt64], physicalBits: UInt8 = 40, features: ArmGuestFeatures = []
) -> Bool {
  storage.withUnsafeBufferPointer {
    ArmExtendedRegisters.valid(
      $0, physicalBits: physicalBits, features: features)
  }
}

private func validRV(
  _ storage: [UInt64], physicalBits: UInt8 = 40, sv57: Bool = false, stimecmp: Bool = true,
  pmm: Bool = false, pmm16: Bool = false, asidBits: UInt8 = 0
) -> Bool {
  storage.withUnsafeBufferPointer {
    RVExtendedRegisters.valid(
      $0, physicalBits: physicalBits, sv57: sv57, stimecmp: stimecmp, pmm: pmm, pmm16: pmm16,
      asidBits: asidBits)
  }
}

private func validX64(_ storage: [UInt64]) -> Bool {
  storage.withUnsafeBufferPointer {
    X64ExtendedRegisters.valid($0, physicalBits: 40, components: 7, rdtscp: true)
  }
}

// MARK: - x64 set 4

@Test func x64ExtendedDebugControlRestoresGeneralDetectExactly() {
  var storage = words(X64ExtendedRegisters.wordCount)
  storage.withUnsafeMutableBufferPointer { X64ExtendedRegisters.reset(into: $0) }
  #expect(validX64(storage))

  // GD is guest architectural state: when set, the guest's own debug-register
  // accesses raise #DB, so dropping it in migration would change execution.
  storage[X64ExtendedRegisters.dr7] |= 1 << 13
  #expect(validX64(storage))

  // RTM debug state is outside the admitted feature closure; the remaining
  // named reserved bits are never machine-produced restore data.
  for bit: UInt64 in [11, 12, 14, 15] {
    storage[X64ExtendedRegisters.dr7] = 0x400 | 1 << bit
    #expect(!validX64(storage))
  }
}

@Test func x64ExtendedCR2MustBeACanonicalFaultAddress() {
  var storage = words(X64ExtendedRegisters.wordCount)
  storage.withUnsafeMutableBufferPointer { X64ExtendedRegisters.reset(into: $0) }
  storage[X64ExtendedRegisters.cr2] = 0x0000_7fff_ffff_f000
  #expect(validX64(storage))
  storage[X64ExtendedRegisters.cr2] = 0xffff_8000_0000_1000
  #expect(validX64(storage))
  storage[X64ExtendedRegisters.cr2] = 0x0000_8000_0000_0000
  #expect(!validX64(storage))
  storage[X64ExtendedRegisters.cr2] = 0xffff_7000_0000_0000
  #expect(!validX64(storage))
}

// MARK: - aarch64 set 4

@Test func armExtendedResetLeavesOnlyTheMachineWords() {
  var storage = words(ArmExtendedRegisters.wordCount) { $0[26] = 77; $0[24] = 5; $0[25] = 9 }
  storage.withUnsafeMutableBufferPointer { ArmExtendedRegisters.reset(into: $0) }
  #expect(storage.enumerated().allSatisfy { index, word in
    index == ArmExtendedRegisters.tcr
      || word == (index == ArmExtendedRegisters.clockOrigin ? 77
        : index == ArmExtendedRegisters.stealTime ? 9 : 0)
  })
  #expect(validArm(storage))
}

@Test func armExtendedAcceptsResetStateAndRejectsTableBaseBeyondTheMachine() {
  var storage = words(ArmExtendedRegisters.wordCount)
  storage.withUnsafeMutableBufferPointer { ArmExtendedRegisters.reset(into: $0) }
  #expect(validArm(storage))

  // A 40-bit machine cannot hold a TTBR whose base reaches bit 40.
  storage[ArmExtendedRegisters.ttbr0] = 1 << 40
  #expect(!validArm(storage))
  // The same base is restorable on a wider machine, and the ASID and CnP
  // fields never count toward the width because they are not address bits.
  #expect(validArm(storage, physicalBits: 44))
  storage[ArmExtendedRegisters.ttbr0] |= 0xffff << 48 | 1
  #expect(validArm(storage, physicalBits: 44))
}

@Test func armExtendedRejectsUnallocatedGranulesAndExcessiveInputWidths() {
  var storage = words(ArmExtendedRegisters.wordCount)
  storage[ArmExtendedRegisters.tcr] = 3 << 14  // TG0 unallocated
  #expect(!validArm(storage))
  storage[ArmExtendedRegisters.tcr] = 3 << 30  // TG1 unallocated
  #expect(!validArm(storage))
  // A 53-bit input address is never valid. A 52-bit one needs both LPA2
  // evidence and the matching DS descriptor regime; T1SZ stays at the valid
  // 32-bit input shape in these words.
  storage[ArmExtendedRegisters.tcr] = UInt64(64 - 53) | 32 << 16
  #expect(!validArm(storage, features: .lpa2))
  storage[ArmExtendedRegisters.tcr] = UInt64(64 - 52) | 32 << 16
  #expect(!validArm(storage, features: .lpa2))
  #expect(!validArm(storage))
  storage[ArmExtendedRegisters.tcr] |= UInt64(1) << 59
  #expect(validArm(storage, features: .lpa2))
  // Input addresses below 25 bits are outside the architectural window.
  storage[ArmExtendedRegisters.tcr] = 40 | 32 << 16
  #expect(!validArm(storage))
}

@Test func armExtendedRejectsAnIpsWiderThanTheMachineAndFeaturelessControls() {
  var storage = words(ArmExtendedRegisters.wordCount)
  storage[ArmExtendedRegisters.tcr] = 32 | 32 << 16 | 6 << 32  // IPS 52 on a 40-bit machine
  #expect(!validArm(storage, physicalBits: 40, features: .lpa2))
  // Even on a 52-bit machine, IPS 52 exists only in the DS regime.
  #expect(!validArm(storage, physicalBits: 52, features: .lpa2))
  storage[ArmExtendedRegisters.tcr] |= UInt64(1) << 59
  #expect(validArm(storage, physicalBits: 52, features: .lpa2))
  // DS itself is reserved without the feature.
  storage[ArmExtendedRegisters.tcr] = 32 | 32 << 16 | UInt64(1) << 59
  #expect(!validArm(storage))
  storage[ArmExtendedRegisters.tcr] = 32 | 32 << 16
  #expect(validArm(storage))

  // CPACR vector and matrix trap controls exist only with their feature.
  // ZEN is bits 17:16; bits 19:18 are not guest SVE control and remain
  // reserved even when the machine offers SVE2.
  storage[ArmExtendedRegisters.cpacr] = 3 << 16
  #expect(!validArm(storage))
  #expect(validArm(storage, features: .sve2))
  storage[ArmExtendedRegisters.cpacr] = 3 << 18
  #expect(!validArm(storage, features: .sve2))
  storage[ArmExtendedRegisters.cpacr] = 3 << 24
  #expect(!validArm(storage, features: .sve2))
  #expect(validArm(storage, features: [.sve2, .sme2]))
  storage[ArmExtendedRegisters.cpacr] = 1 << 28
  #expect(!validArm(storage, features: .sve2))
  #expect(validArm(storage, features: [.sve2, .mte2]))

  // Timer controls carry only enable, mask and status in bits 2:0.
  storage[ArmExtendedRegisters.cpacr] = 0
  storage[ArmExtendedRegisters.cntvCtl] = 8
  #expect(!validArm(storage))
  storage[ArmExtendedRegisters.cntvCtl] = 7
  #expect(validArm(storage))

  // A vCPU cannot be both halted in execution and still powered off.
  storage[ArmExtendedRegisters.activity] = 3
  #expect(!validArm(storage))
  storage[ArmExtendedRegisters.activity] = ArmExtendedRegisters.awaitingStartup
  #expect(validArm(storage))

  // The reserved tail is restorable only as zero.
  storage[ArmExtendedRegisters.activity] = 0
  storage[31] = 1
  #expect(!validArm(storage))
}

// MARK: - aarch64 set 6

@Test func armVectorStateRoundTripsEveryRegisterLane() {
  var storage = words(ArmVectorState.wordCount)
  for register in 0..<32 {
    for lane in 0..<4 {
      storage[register * 4 + lane] = UInt64(register) << 32 | UInt64(lane)
    }
  }
  #expect(
    storage.withUnsafeBufferPointer { ArmVectorState.valid($0) })
  // Lane addressing is the architectural little-endian 64-bit order.
  #expect(ArmVectorState.laneRange(register: 0) == 0..<4)
  #expect(ArmVectorState.laneRange(register: 31) == 124..<128)
  #expect(ArmVectorState.laneRange(register: 32) == nil)
  #expect(ArmVectorState.laneRange(register: -1) == nil)
}

@Test func armVectorStateRejectsReservedControlBits() {
  var storage = words(ArmVectorState.wordCount)
  func valid() -> Bool {
    storage.withUnsafeBufferPointer { ArmVectorState.valid($0) }
  }
  #expect(valid())
  // Every defined FPCR control is accepted.
  storage[ArmVectorState.fpcr] = 0x0788_9f07
  #expect(valid())
  // Bit 18 has no meaning in the architecture.
  storage[ArmVectorState.fpcr] = 1 << 18
  #expect(!valid())
  storage[ArmVectorState.fpcr] = 0
  // FPSR cumulative flags and QC are architectural; bit 8 is RES0.
  storage[ArmVectorState.fpsr] = 0x0800_009f
  #expect(valid())
  storage[ArmVectorState.fpsr] = 1 << 8
  #expect(!valid())
}

// MARK: - rv64 set 4

@Test func rvExtendedResetIsBareTranslationWithUserXlen64() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage.withUnsafeMutableBufferPointer { RVExtendedRegisters.reset(into: $0) }
  #expect(storage[RVExtendedRegisters.status] == 2 << 32)
  #expect(storage.enumerated().allSatisfy { index, word in
    index == RVExtendedRegisters.status || word == 0
  })
  #expect(validRV(storage))
}

@Test func rvExtendedStatusValidationDerivesTheReadOnlyBits() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage[RVExtendedRegisters.status] = 2 << 32
  // FS dirty sets the read-only SD summary; a snapshot claiming FS dirty
  // without SD, or SD without any dirty unit, is not a processor state.
  storage[RVExtendedRegisters.status] |= 3 << 13
  #expect(!validRV(storage))
  storage[RVExtendedRegisters.status] |= 1 << 63
  #expect(validRV(storage))
  // SPELP is restorable control-flow state, while UBE is not: Tarwin's rv64
  // guest contract is little-endian throughout.
  storage[RVExtendedRegisters.status] |= 1 << 23
  #expect(validRV(storage))
  storage[RVExtendedRegisters.status] |= 1 << 6
  #expect(!validRV(storage))
  storage[RVExtendedRegisters.status] &= ~(1 << 6)
  #expect(validRV(storage))
  // Bits outside the architectural mask are never restorable.
  storage[RVExtendedRegisters.status] |= 1 << 2
  #expect(!validRV(storage))
  // UXL is a constant on an rv64 guest: a 32-bit user XLEN is not one.
  storage[RVExtendedRegisters.status] = (1 << 32) | (1 << 63) | (3 << 13)
  #expect(!validRV(storage))
}

@Test func rvExtendedRejectsUnknownTranslationModesAndWideRoots() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage[RVExtendedRegisters.status] = 2 << 32
  storage[RVExtendedRegisters.atp] = 8 << 60  // Sv39, root zero
  #expect(validRV(storage))
  storage[RVExtendedRegisters.atp] |= UInt64(1) << 28  // root page 2^40
  #expect(!validRV(storage))
  #expect(validRV(storage, physicalBits: 41))
  // Sv48 and Sv57 are virtual-address widths, not physical-width claims:
  // both can translate on a narrower machine as long as their root PPN is
  // inside it. Sv57 alone needs optional machine evidence.
  storage[RVExtendedRegisters.atp] = 9 << 60
  #expect(validRV(storage))
  storage[RVExtendedRegisters.atp] = 10 << 60
  #expect(!validRV(storage, physicalBits: 44))
  #expect(validRV(storage, physicalBits: 44, sv57: true))
  #expect(validRV(storage, physicalBits: 56, sv57: true))
  storage[RVExtendedRegisters.atp] = 11 << 60  // unallocated mode
  #expect(!validRV(storage, physicalBits: 48))
}

@Test func rvExtendedValidationBoundsTheImplementedAsidWidth() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage[RVExtendedRegisters.status] = 2 << 32
  storage[RVExtendedRegisters.atp] = 8 << 60 | 511 << 44
  // A machine without an ASID field reads it zero even though the encoding
  // position exists in vsatp. Nine implemented bits admit every tag below
  // 512, while bit nine is hardware-zero rather than migratable state.
  #expect(!validRV(storage))
  #expect(validRV(storage, asidBits: 9))
  storage[RVExtendedRegisters.atp] |= 1 << 53
  #expect(!validRV(storage, asidBits: 9))
  #expect(validRV(storage, asidBits: 10))
  storage[RVExtendedRegisters.atp] |= 0xffff << 44
  #expect(!validRV(storage, asidBits: 10))
  #expect(validRV(storage, asidBits: 16))
  // Width evidence is itself bounded by the architectural sixteen-bit field.
  #expect(!validRV(storage, asidBits: 17))
}

@Test func rvExtendedRejectsFeaturelessTimerAndUndefinedControls() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage[RVExtendedRegisters.status] = 2 << 32
  storage[RVExtendedRegisters.timecmp] = 1000
  #expect(validRV(storage))
  #expect(!validRV(storage, stimecmp: false))
  // vstvec modes above vectored are unallocated.
  storage[RVExtendedRegisters.timecmp] = 0
  storage[RVExtendedRegisters.tvec] = 2
  #expect(!validRV(storage))
  storage[RVExtendedRegisters.tvec] = 1
  #expect(validRV(storage))
  // Interrupt enables beyond the three standard virtual-supervisor sources
  // are not defined. Those sources are the hypervisor-extension positions
  // 2, 6 and 10, never the nonvirtual supervisor positions 1, 5 and 9.
  storage[RVExtendedRegisters.ie] = 1 << 13
  #expect(!validRV(storage))
  storage[RVExtendedRegisters.ie] = (1 << 1) | (1 << 5) | (1 << 9)
  #expect(!validRV(storage))
  storage[RVExtendedRegisters.ie] = (1 << 2) | (1 << 6) | (1 << 10)
  #expect(validRV(storage))
  // senvcfg pointer masking exists only with the evidence. PMLEN=7 is the
  // mandatory selectable mode; PMLEN=16 additionally needs exact machine
  // evidence, and encoding one is reserved rather than a narrower mask.
  storage[RVExtendedRegisters.envcfg] = 2 << 32
  #expect(!validRV(storage))
  #expect(validRV(storage, pmm: true))
  storage[RVExtendedRegisters.envcfg] = 1 << 32
  #expect(!validRV(storage, pmm: true))
  storage[RVExtendedRegisters.envcfg] = 3 << 32
  #expect(!validRV(storage, pmm: true))
  #expect(validRV(storage, pmm: true, pmm16: true))
  storage[RVExtendedRegisters.envcfg] = 1 << 8
  #expect(!validRV(storage, pmm: true, pmm16: true))
}

@Test func rvEnvironmentConfigurationValidationIsExact() {
  var storage = words(RVExtendedRegisters.wordCount)
  storage[RVExtendedRegisters.status] = 2 << 32

  // Every defined low control is restorable: FIOM, the control-flow enables,
  // the defined CBIE encodings, CBCFE and CBZE.
  for value: UInt64 in [1, 1 << 2, 1 << 3, 1 << 4, 3 << 4, 1 << 6, 1 << 7] {
    storage[RVExtendedRegisters.envcfg] = value
    #expect(validRV(storage, pmm: true))
  }
  storage[RVExtendedRegisters.envcfg] = 1 | (1 << 2) | (1 << 3) | (3 << 4) | (1 << 6) | (1 << 7)
  #expect(validRV(storage, pmm: true))

  // Bit one is reserved even though it lies inside the old byte-wide mask;
  // CBIE encoding two and every bit above the defined low fields have no
  // architectural meaning to restore.
  for value: UInt64 in [1 << 1, 2 << 4, 1 << 8, 1 << 34, 1 << 63] {
    storage[RVExtendedRegisters.envcfg] = value
    #expect(!validRV(storage, pmm: true, pmm16: true))
  }
}

// MARK: - rv64 set 6

@Test func rvVectorStateAcceptsOnlyDefinedRoundingModesAndFlags() {
  var storage = words(RVVectorState.wordCount)
  func valid() -> Bool {
    storage.withUnsafeBufferPointer { RVVectorState.valid($0) }
  }
  for register in 0..<32 { storage[register] = UInt64(register) }
  #expect(valid())
  storage[RVVectorState.fcsr] = 4 << 5 | 0x1f  // round-to-zero, every flag
  #expect(valid())
  storage[RVVectorState.fcsr] = 5 << 5  // an encoding with no meaning
  #expect(!valid())
  storage[RVVectorState.fcsr] = 0
  storage[33] = 1  // the reserved tail word
  #expect(!valid())
}

// MARK: - aarch64 set 5 redistributor slice

@Test func gicv3CpuStateCaptureRestoreRoundTripsThroughDelivery() {
  var gic = VGicv3(cpuCount: 2) { _ in 0 }!
  let redistOn = gic.setRedistributorEnabled(0, true)
  #expect(redistOn)
  let privEn = gic.setPrivateEnabled(0, 8, true)
  #expect(privEn)
  let privPri = gic.setPrivatePriority(0, 8, 0x20)
  #expect(privPri)
  let sgi = gic.receiveSGI(0, 8)
  #expect(sgi)
  let captured = gic.captureCpuInterruptState(0)
  #expect(captured != nil)

  // A second machine accepting the image reaches the same delivery decision:
  // interrupt 8 is its highest priority line for the CPU.
  var clone = VGicv3(cpuCount: 2) { _ in 0 }!
  let cloned = clone.restoreCpuInterruptState(0, state: captured!)
  #expect(cloned)
  let cloneGroups = clone.setGroupEnables(0, group0: true, group1: true)
  #expect(cloneGroups)
  let best = clone.highestInterrupt(for: 0)
  #expect(best?.id == 8)
  #expect(best?.priority == 0x20)
}

@Test func gicv3CpuStateRestoreRejectsUnreachableImages() {
  var gic = VGicv3(cpuCount: 1) { _ in 0 }!
  let redistOn2 = gic.setRedistributorEnabled(0, true)
  #expect(redistOn2)
  let before = gic.captureCpuInterruptState(0)!

  var image = ArmGicv3CpuState()
  // A level-triggered PPI pending while its input is low is a state no line
  // transition or pending write can reach.
  image.words[ArmGicv3CpuState.edge] = 0
  image.words[ArmGicv3CpuState.pending] = 1 << 20
  #expect(!image.valid())
  let refused = gic.restoreCpuInterruptState(0, state: image)
  #expect(!refused)
  #expect(gic.captureCpuInterruptState(0) == before)
  // The same line asserted by its input is reachable and accepted.
  image.words[ArmGicv3CpuState.level] = 1 << 20
  #expect(image.valid())
  let accepted = gic.restoreCpuInterruptState(0, state: image)
  #expect(accepted)

  // Bits above the 32 architectural lines, unknown flags and the reserved
  // tail are not machine state.
  for corrupt in [
    { (i: inout ArmGicv3CpuState) in i.words[ArmGicv3CpuState.enabled] = 1 << 32 },
    { (i: inout ArmGicv3CpuState) in i.words[ArmGicv3CpuState.flags] = 1 << 16 },
    { (i: inout ArmGicv3CpuState) in i.words[11] = 1 },
  ] {
    var bad = image
    corrupt(&bad)
    #expect(!bad.valid())
  }
}

@Test func gicv3CpuStateRestoreRecomputesRunningPriorityFromActiveLines() {
  var gic = VGicv3(cpuCount: 1) { _ in 0 }!
  let groups = gic.setGroupEnables(0, group0: true, group1: true)
  #expect(groups)

  func image(pendingPriority: UInt64) -> ArmGicv3CpuState {
    var image = ArmGicv3CpuState()
    // Active line 5 at priority 0x30, pending line 6 at the given priority.
    // The running-priority ceiling is derived state: it must be recomputed
    // from the active lines on restore rather than trusted from any word.
    image.words[ArmGicv3CpuState.active] = 1 << 5
    image.words[ArmGicv3CpuState.pending] = 1 << 6 | 1 << 5
    image.words[ArmGicv3CpuState.enabled] = 1 << 6 | 1 << 5
    image.words[ArmGicv3CpuState.edge] = 0xffff_ffff
    image.words[ArmGicv3CpuState.group1] = 0xffff_ffff
    image.words[ArmGicv3CpuState.priorities] = 0x30 << 40 | pendingPriority << 48
    image.words[ArmGicv3CpuState.flags] = 1
    return image
  }

  // Line 6 at 0x50 is lower priority than the active 0x30: suppressed.
  let suppressed = gic.restoreCpuInterruptState(0, state: image(pendingPriority: 0x50))
  #expect(suppressed)
  #expect(gic.highestInterrupt(for: 0) == nil)

  // Line 6 at 0x20 preempts the active 0x30 exactly as if the machine had
  // run continuously: restore reached the same delivery decision as the
  // interrupt state machine itself.
  let preempting = gic.restoreCpuInterruptState(0, state: image(pendingPriority: 0x20))
  #expect(preempting)
  #expect(gic.highestInterrupt(for: 0)?.id == 6)
}
