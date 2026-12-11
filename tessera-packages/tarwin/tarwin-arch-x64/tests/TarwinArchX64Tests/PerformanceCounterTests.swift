import Foundation
import Testing

@testable import TarwinArchX64

private struct PerformanceRegisterMachine: X64PerformanceRegisters {
  var values: [UInt32: UInt64] = [:]
  var droppedWrites: Set<UInt32> = []

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    values[number] ?? 0
  }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    guard !droppedWrites.contains(number) else { return }
    values[number] = value
    // IA32_A_PMCx is a write alias of IA32_PMCx on CPUs that implement it.
    if number >= X64PerformanceCounterMSR.intelFullWidthCounter0,
      number < X64PerformanceCounterMSR.intelFullWidthCounter0 + 32
    {
      values[X64PerformanceCounterMSR.intelCounter0 + number - X64PerformanceCounterMSR.intelFullWidthCounter0] = value
    }
  }
}

private func intelEvidence(
  count: UInt32 = 4,
  width: UInt32 = 48,
  fixedCount: UInt32 = 3,
  fixedWidth: UInt32 = 48,
  unavailable: UInt32 = 0,
  fullWidthWrites: Bool = false
) -> X64PerformanceCounterMachineEvidence {
  let leafAEAX: UInt32 = 2 | count << 8 | width << 16 | 8 << 24
  let leafAEDX: UInt32 = fixedCount | fixedWidth << 5
  return X64PerformanceCounterMachineEvidence(
    evidence: X64InstructionMeterEvidence(
      vendor: .intel,
      leafAEAX: leafAEAX,
      leafAEBX: unavailable,
      leafAECX: 0,
      leafAEDX: leafAEDX),
    fullWidthWrites: fullWidthWrites)
}

private func amdEvidence(
  extended: Bool = true,
  global: Bool = true,
  count: UInt32 = 6,
  family: UInt32 = 0x19
) -> X64PerformanceCounterMachineEvidence {
  X64PerformanceCounterMachineEvidence(
    evidence: X64InstructionMeterEvidence(
      vendor: .amd,
      extendedFeaturesECX: extended ? UInt32(1) << 23 : 0,
      performanceMonitorV2EAX: global ? 1 : 0,
      performanceMonitorV2EBX: count),
    amdFamily: family)
}

@Test func x64PerformanceEvidenceInterpretsIntelAndAMDCPUIDExactly() {
  let intel = intelEvidence(count: 8, width: 48, fixedCount: 3, fixedWidth: 48)
  #expect(intel.hasArchitecturalUnit)
  #expect(intel.generalCounterCount == 8)
  #expect(intel.generalCounterWidth == 48)
  #expect(intel.fixedCounterCount == 3)
  #expect(intel.fixedCounterWidth == 48)
  #expect(intel.width(slot: 0) == 48)
  #expect(intel.width(slot: 7) == 48)
  #expect(intel.width(slot: 8) == nil)
  #expect(intel.width(slot: 32) == 48)
  #expect(intel.width(slot: 34) == 48)
  #expect(intel.width(slot: 35) == nil)

  let noBranchMisses = intelEvidence(unavailable: 1 << 6)
  #expect(noBranchMisses.supports(.instructions))
  #expect(!noBranchMisses.supports(.branchMisses))
  #expect(intel.eventSelect(.instructions) == 0x00c0)
  #expect(intel.eventSelect(.cycles) == 0x003c)
  #expect(intel.eventSelect(.raw(0xff00_00c0)) == 0xff00_00c0)
  #expect(intel.eventSelect(.raw(1 << 22)) == nil)

  let amd = amdEvidence()
  #expect(amd.hasArchitecturalUnit)
  #expect(amd.generalCounterCount == 6)
  #expect(amd.generalCounterWidth == 48)
  #expect(amd.fixedCounterCount == 0)
  #expect(amd.amdExtendedAddresses)
  #expect(amd.amdGlobalRegisters)
  #expect(amd.eventSelect(.cacheReferences) == 0xff60)
  #expect(amd.eventSelect(.cacheMisses) == 0x0964)
  #expect(amd.eventSelect(.raw(0xf_0000_0076)) == 0xf_0000_0076)
  #expect(x64IntelFullWidthCounterWrites(pdcm: true, capabilities: 1 << 13))
  #expect(!x64IntelFullWidthCounterWrites(pdcm: false, capabilities: 1 << 13))
  #expect(!x64IntelFullWidthCounterWrites(pdcm: true, capabilities: 0))

  let hypervisorHidden = X64PerformanceCounterMachineEvidence(
    evidence: X64InstructionMeterEvidence(vendor: .amd, hypervisor: true), amdFamily: 0x19)
  #expect(!hypervisorHidden.hasArchitecturalUnit)

  let narrow = X64PerformanceCounterMachineEvidence(
    vendor: .intel, hasArchitecturalUnit: true,
    generalCounterCount: 1, generalCounterWidth: 16,
    fixedCounterCount: 0, fixedCounterWidth: 0)
  #expect(!narrow.hasArchitecturalUnit)
  #expect(narrow.generalCounterCount == 0)
  #expect(narrow.width(slot: 0) == nil)
}

@Test func x64PerformanceProcessorSetFoldsOnlyCompatibleMachineEvidence() {
  var set = X64PerformanceCounterProcessorSet()
  set.insert(intelEvidence(count: 8, width: 48, fixedCount: 3, fixedWidth: 48, fullWidthWrites: true))
  set.insert(intelEvidence(count: 4, width: 48, fixedCount: 2, fixedWidth: 48, fullWidthWrites: false))
  #expect(set.cpuCount == 2)
  #expect(!set.evidenceOverflowed)
  let wide = set.machineWide
  #expect(wide?.hasArchitecturalUnit == true)
  #expect(wide?.generalCounterCount == 4)
  #expect(wide?.generalCounterWidth == 48)
  #expect(wide?.fixedCounterCount == 2)
  #expect(wide?.fullWidthWrites == false)

  var incompatibleWidth = X64PerformanceCounterProcessorSet()
  incompatibleWidth.insert(intelEvidence(width: 48))
  incompatibleWidth.insert(intelEvidence(width: 32))
  #expect(incompatibleWidth.machineWide?.hasArchitecturalUnit == false)

  var incompatibleVendor = X64PerformanceCounterProcessorSet()
  incompatibleVendor.insert(intelEvidence())
  incompatibleVendor.insert(amdEvidence())
  #expect(incompatibleVendor.machineWide?.hasArchitecturalUnit == false)

  var incompatibleAMD = X64PerformanceCounterProcessorSet()
  incompatibleAMD.insert(amdEvidence(extended: true, global: true))
  incompatibleAMD.insert(amdEvidence(extended: false, global: false, count: 4))
  #expect(incompatibleAMD.machineWide?.hasArchitecturalUnit == false)
}

@Test func x64PerformanceAllocatorPrefersIntelFixedInstructionAndCycleCounters() {
  let evidence = intelEvidence()
  let allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0)
  #expect(allocator != nil)
  guard var claimedAllocator = allocator else { return }
  #expect(claimedAllocator.claim(.instructions) == 32)
  #expect(claimedAllocator.claim(.cycles) == 33)
  #expect(claimedAllocator.claim(.branches) == 0)
  #expect(claimedAllocator.claim(.branchMisses) == 1)
  #expect(claimedAllocator.freeSlots & (UInt64(1) << 32) == 0)
  #expect(claimedAllocator.freeSlots & (UInt64(1) << 33) == 0)
  #expect(claimedAllocator.freeSlots & 3 == 0)
  #expect(claimedAllocator.release(0) == true)
  #expect(claimedAllocator.release(0) == false)
  #expect(claimedAllocator.claim(.branches) == 0)
}

@Test func x64PerformanceAllocatorHonoursReservationsAndExhaustion() {
  let evidence = intelEvidence(count: 2, fixedCount: 0)
  let reserved = UInt64(1) | (UInt64(1) << 1)
  #expect(X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: reserved) == nil)

  let allocator = X64PerformanceCounterAllocator(
    evidence: evidence, reservedSlots: UInt64(1) << 1)
  guard var claimedAllocator = allocator else { return }
  #expect(claimedAllocator.claim(.cycles) == 0)
  #expect(claimedAllocator.claim(.cycles) == nil)
  #expect(claimedAllocator.release(1) == false)
  #expect(claimedAllocator.release(0) == true)
  #expect(claimedAllocator.claim(.cycles) == 0)
}

@Test func x64IntelFixedSamplingCounterArmsReadsAndRestartsOverflowExactly() {
  let evidence = intelEvidence()
  guard let allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0)
  else {
    Issue.record("valid allocator evidence was rejected")
    return
  }
  var mutableAllocator = allocator
  guard let slot = mutableAllocator.claim(.instructions), slot == 32,
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .instructions, scope: .system, mode: .sampling(period: 4096))
  else {
    Issue.record("fixed instruction session construction failed")
    return
  }

  var machine = PerformanceRegisterMachine()
  let mask = (UInt64(1) << 48) - 1
  let initial = (0 &- UInt64(4096)) & mask
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(machine.values[X64PerformanceCounterMSR.intelFixedCounter0] == initial)
  #expect(machine.values[X64PerformanceCounterMSR.intelFixedControl]! & 0xf == 0xb)
  #expect(machine.values[X64PerformanceCounterMSR.intelGlobalControl]! & (UInt64(1) << 32) != 0)

  machine.values[X64PerformanceCounterMSR.intelFixedCounter0] = initial + 100
  let firstRead = session.read(&machine)
  #expect(firstRead == 100)
  machine.values[X64PerformanceCounterMSR.intelFixedCounter0] = 0
  let fixedOverflowClaim = session.serviceOverflow(
    pendingOverflows: UInt64(1) << 32, registers: &machine)
  #expect(fixedOverflowClaim == .restarted)
  #expect(session.overflows == 1)
  #expect(session.total == 4096)
  #expect(machine.values[X64PerformanceCounterMSR.intelFixedCounter0] == initial)
  #expect(machine.values[X64PerformanceCounterMSR.intelGlobalStatusReset]! & (UInt64(1) << 32) != 0)

  machine.values[X64PerformanceCounterMSR.intelFixedControl] = 0
  let ownershipLostRead = session.read(&machine)
  #expect(ownershipLostRead == nil)
  let stopped = session.stop(&machine)
  #expect(stopped.verifiedTotal == nil)
  #expect(!session.running)
}

@Test func x64IntelGeneralCounterProgramsEventPrivilegeAndFullWidthWrite() {
  let evidence = intelEvidence(fullWidthWrites: true)
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.branchMisses),
    slot == 0,
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .branchMisses, scope: .user, mode: .counting)
  else {
    Issue.record("programmable branch-miss session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let armed = session.arm(&machine)
  #expect(armed)
  let load = (UInt64(1) << 48) - (UInt64(1) << 31)
  #expect(machine.values[X64PerformanceCounterMSR.intelFullWidthCounter0] == load)
  #expect(machine.values[X64PerformanceCounterMSR.intelCounter0] == load)
  let control = machine.values[X64PerformanceCounterMSR.intelEventSelect0]
  #expect(control == 0x00c5 | (UInt64(1) << 16) | (UInt64(1) << 20) | (UInt64(1) << 22))
  #expect(machine.values[X64PerformanceCounterMSR.intelGlobalControl]! & 1 != 0)

  machine.values[X64PerformanceCounterMSR.intelCounter0] = load + 1234
  let programmableRead = session.read(&machine)
  #expect(programmableRead == 1234)
  #expect(session.usesOverflowService)

  // The counting checkpoint itself folds exactly 2^31 events and reloads the
  // same architectural start value rather than becoming a sample.
  machine.values[X64PerformanceCounterMSR.intelCounter0] = 0
  let checkpointClaim = session.serviceOverflow(pendingOverflows: 1, registers: &machine)
  #expect(checkpointClaim == .restarted)
  #expect(session.total == UInt64(1) << 31)
  #expect(session.overflows == 1)
  #expect(machine.values[X64PerformanceCounterMSR.intelCounter0] == load)
}

@Test func x64LegacyIntelProgrammableWritesConstrainCountingLoadAndSamplingPeriod() {
  let evidence = intelEvidence(fullWidthWrites: false)
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.branches),
    slot == 0,
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot)
  else {
    Issue.record("legacy Intel counter construction failed")
    return
  }
  #expect(shape.legacyIntelCounterWrites)
  #expect(
    X64PerformanceCounterSession(
      shape: shape, event: .branches, scope: .system, mode: .sampling(period: UInt64(1) << 31)) != nil)
  #expect(
    X64PerformanceCounterSession(
      shape: shape, event: .branches, scope: .system,
      mode: .sampling(period: (UInt64(1) << 31) + 1)) == nil)

  guard var session = X64PerformanceCounterSession(
    shape: shape, event: .branches, scope: .system, mode: .counting)
  else {
    Issue.record("legacy Intel counting session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let armed = session.arm(&machine)
  #expect(armed)
  // The same 2^31-event negative checkpoint required on every narrow counter
  // is exactly representable through sign-extended legacy IA32_PMC0.
  #expect(machine.values[X64PerformanceCounterMSR.intelCounter0] == (UInt64(1) << 48) - (UInt64(1) << 31))
}

@Test func x64AMDExtendedCounterProgramsExactMSRsAndPerfMonV2Overflow() {
  let evidence = amdEvidence()
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.cacheReferences),
    slot == 0,
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .cacheReferences, scope: .kernel, mode: .sampling(period: 8192))
  else {
    Issue.record("AMD cache-reference session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(shape.counterMSR == X64PerformanceCounterMSR.amdExtendedCounter0)
  #expect(shape.eventSelectMSR == X64PerformanceCounterMSR.amdExtendedEventSelect0)
  let control = machine.values[X64PerformanceCounterMSR.amdExtendedEventSelect0]
  #expect(control == 0xff60 | (UInt64(1) << 17) | (UInt64(1) << 20) | (UInt64(1) << 22))
  #expect(machine.values[X64PerformanceCounterMSR.amdGlobalControl]! & 1 != 0)

  machine.values[X64PerformanceCounterMSR.amdExtendedCounter0] = 0
  let amdOverflowClaim = session.serviceOverflow(pendingOverflows: 1, registers: &machine)
  #expect(amdOverflowClaim == .restarted)
  #expect(session.total == 8192)
  #expect(machine.values[X64PerformanceCounterMSR.amdGlobalStatusClear]! & 1 != 0)
}

@Test func x64AMDWithoutGlobalStatusInfersOverflowOnlyAcrossUpperHalfBoundary() {
  let evidence = amdEvidence(extended: false, global: false, count: 4)
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.cycles),
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .cycles, scope: .system, mode: .sampling(period: 4096))
  else {
    Issue.record("legacy AMD session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let armed = session.arm(&machine)
  #expect(armed)

  // Still in the upper half: no overflow may be inferred.
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = UInt64(1) << 47
  let upperHalfClaim = session.serviceAMDInferredOverflow(&machine)
  #expect(upperHalfClaim == .foreign)
  #expect(session.overflows == 0)

  // A lower-half reading after an upper-half start is the architectural
  // overflow evidence required when AMD has no status register.
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0
  let wrappedClaim = session.serviceAMDInferredOverflow(&machine)
  #expect(wrappedClaim == .restarted)
  #expect(session.overflows == 1)
  #expect(session.total == 4096)
}

@Test func x64PerformanceArmRefusesUnimplementedWritesAndLeavesCounterDisabled() {
  let evidence = intelEvidence()
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.branches),
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .branches, scope: .system, mode: .sampling(period: 4096))
  else {
    Issue.record("write-failure session construction failed")
    return
  }

  var brokenCounter = PerformanceRegisterMachine()
  brokenCounter.droppedWrites.insert(X64PerformanceCounterMSR.intelCounter0)
  let counterWriteArmed = session.arm(&brokenCounter)
  #expect(!counterWriteArmed)
  #expect(!session.running)
  #expect(brokenCounter.values[X64PerformanceCounterMSR.intelGlobalControl] == 0)

  var brokenControl = PerformanceRegisterMachine()
  brokenControl.droppedWrites.insert(X64PerformanceCounterMSR.intelEventSelect0)
  let controlWriteArmed = session.arm(&brokenControl)
  #expect(!controlWriteArmed)
  #expect(!session.running)
  let eventSelectAfterFailure = brokenControl.readMSR(X64PerformanceCounterMSR.intelEventSelect0)
  let globalAfterFailure = brokenControl.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
  #expect(eventSelectAfterFailure == 0)
  #expect(globalAfterFailure == 0)
}

@Test func x64PerformanceSessionRejectsForeignOverflowAndMalformedEventOwnership() {
  let evidence = intelEvidence()
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.branches),
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .branches, scope: .system, mode: .sampling(period: 4096))
  else {
    Issue.record("programmable branch session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let armed = session.arm(&machine)
  #expect(armed)
  let emptyBitmapClaim = session.serviceOverflow(pendingOverflows: 0, registers: &machine)
  #expect(emptyBitmapClaim == .foreign)
  #expect(session.overflows == 0)

  // A foreign bit is not consumed even when all of this counter's control
  // state is intact.
  let foreignBitClaim = session.serviceOverflow(pendingOverflows: UInt64(1) << 2, registers: &machine)
  #expect(foreignBitClaim == .foreign)

  // Corrupted event programming makes even the right bit foreign evidence.
  machine.values[X64PerformanceCounterMSR.intelEventSelect0] = 0
  let corruptedControlClaim = session.serviceOverflow(pendingOverflows: 1, registers: &machine)
  #expect(corruptedControlClaim == .foreign)
  #expect(session.overflows == 0)
}

@Test func x64SamplingRearmPreservesUnexpiredPeriodExactly() {
  let evidence = intelEvidence()
  guard var allocator = X64PerformanceCounterAllocator(evidence: evidence, reservedSlots: 0),
    let slot = allocator.claim(.branches),
    let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot),
    var session = X64PerformanceCounterSession(
      shape: shape, event: .branches, scope: .system, mode: .sampling(period: 4096))
  else {
    Issue.record("sampling rearm session construction failed")
    return
  }
  var machine = PerformanceRegisterMachine()
  let mask = (UInt64(1) << 48) - 1
  let firstLoad = (0 &- UInt64(4096)) & mask
  let initiallyArmed = session.arm(&machine)
  #expect(initiallyArmed)
  machine.values[X64PerformanceCounterMSR.intelCounter0] = firstLoad + 1000
  let elapsedRead = session.read(&machine)
  #expect(elapsedRead == 1000)
  #expect(session.samplePeriodElapsed == 1000)
  _ = session.stop(&machine)

  // Rearming does not restart the sample period: only 3096 events remain.
  let resumedLoad = (0 &- UInt64(3096)) & mask
  let rearmed = session.arm(&machine)
  #expect(rearmed)
  #expect(machine.values[X64PerformanceCounterMSR.intelCounter0] == resumedLoad)
  machine.values[X64PerformanceCounterMSR.intelCounter0] = 0
  let claim = session.serviceOverflow(pendingOverflows: 1, registers: &machine)
  #expect(claim == .restarted)
  #expect(session.total == 4096)
  #expect(session.samplePeriodElapsed == 0)
  #expect(machine.values[X64PerformanceCounterMSR.intelCounter0] == firstLoad)
}

@Test func x64PerformanceOverflowSnapshotUsesTarwinSlotNumberingWithoutAcknowledging() {
  let intel = intelEvidence()
  var intelMachine = PerformanceRegisterMachine()
  intelMachine.values[X64PerformanceCounterMSR.intelGlobalStatus] =
    1 | (UInt64(1) << 32) | (UInt64(1) << 34) | (UInt64(1) << 62)
  let intelPending = X64PerformanceCounterOverflow.pendingBitmap(
    evidence: intel, registers: &intelMachine)
  #expect(intelPending == 1 | (UInt64(1) << 32) | (UInt64(1) << 34))
  #expect(intelMachine.values[X64PerformanceCounterMSR.intelGlobalStatusReset] == nil)
  #expect(X64PerformanceCounterOverflow.hasExplicitStatus(evidence: intel))

  let amdGlobal = amdEvidence()
  var amdMachine = PerformanceRegisterMachine()
  amdMachine.values[X64PerformanceCounterMSR.amdGlobalStatus] = 0x21 | (UInt64(1) << 40)
  #expect(
    X64PerformanceCounterOverflow.pendingBitmap(evidence: amdGlobal, registers: &amdMachine) == 0x21)
  #expect(amdMachine.values[X64PerformanceCounterMSR.amdGlobalStatusClear] == nil)
  #expect(X64PerformanceCounterOverflow.hasExplicitStatus(evidence: amdGlobal))

  let amdLegacy = amdEvidence(extended: false, global: false, count: 4)
  #expect(
    X64PerformanceCounterOverflow.pendingBitmap(evidence: amdLegacy, registers: &amdMachine) == 0)
  #expect(!X64PerformanceCounterOverflow.hasExplicitStatus(evidence: amdLegacy))
}

@Test func x64PerformanceSessionsExposeExactWidthWrapping() {
  #expect(X64PerformanceCounterSession.advance(before: 0xffff_ffff, after: 2, width: 32) == 3)
  #expect(X64PerformanceCounterSession.advance(before: .max, after: 2, width: 64) == 3)
  #expect(X64PerformanceCounterSession.advance(before: 10, after: 5, width: 48) == ((UInt64(1) << 48) - 5))
}
