import Testing

@testable import TarwinArchX64

private struct CacheMaintenanceRecordingMachine: X64CacheMaintenanceMachine {
  enum Event: Equatable {
    case line(UInt64, X64CacheMaintenanceInstruction)
    case fence
  }

  private(set) var events: [Event] = []

  mutating func maintainCacheLine(
    address: UInt64, instruction: X64CacheMaintenanceInstruction
  ) {
    events.append(.line(address, instruction))
  }

  mutating func fenceCacheMaintenance() {
    events.append(.fence)
  }
}

private func cacheFeatures(
  lineUnits: UInt64 = 8,
  flush: Bool = true,
  clflushopt: Bool = false,
  clwb: Bool = false,
  cldemote: Bool = false
) -> X64CacheMaintenanceFeatures? {
  X64CacheMaintenanceFeatures(
    cpuid1EBX: lineUnits << 8,
    cpuid1EDX: flush ? UInt64(1) << 19 : 0,
    cpuid7EBX: (clflushopt ? UInt64(1) << 23 : 0) | (clwb ? UInt64(1) << 24 : 0),
    cpuid7ECX: cldemote ? UInt64(1) << 25 : 0)
}

@Test func cacheMaintenanceEvidenceRequiresBaselineFlushAndARealLineWidth() throws {
  #expect(cacheFeatures(lineUnits: 0) == nil)
  #expect(cacheFeatures(flush: false) == nil)

  let features = try #require(cacheFeatures(clflushopt: true, clwb: true, cldemote: true))
  #expect(features.lineBytes == 64)
  #expect(x64CacheMaintenanceInstruction(for: .writeBack, features: features) == .clwb)
  #expect(
    x64CacheMaintenanceInstruction(for: .writeBackAndInvalidate, features: features)
      == .clflushopt)
  #expect(x64CacheMaintenanceInstruction(for: .demote, features: features) == .cldemote)
}

@Test func instructionSelectionNeverSubstitutesAWeakerCacheMeaning() throws {
  let optimized = try #require(cacheFeatures(clflushopt: true))
  #expect(x64CacheMaintenanceInstruction(for: .writeBack, features: optimized) == .clflushopt)
  #expect(x64CacheMaintenanceInstruction(for: .demote, features: optimized) == nil)

  let baseline = try #require(cacheFeatures())
  #expect(x64CacheMaintenanceInstruction(for: .writeBack, features: baseline) == .clflush)
  #expect(
    x64CacheMaintenanceInstruction(for: .writeBackAndInvalidate, features: baseline)
      == .clflush)

  // CLWB writes back but does not guarantee invalidation, so it is never an
  // invalidating answer even when it is the best writeback instruction.
  let writebackOnly = try #require(cacheFeatures(clwb: true))
  #expect(
    x64CacheMaintenanceInstruction(for: .writeBackAndInvalidate, features: writebackOnly)
      == .clflush)
}

@Test func machineWideCacheEvidenceKeepsCommonInstructionsAndAConservativeLineInterval() throws {
  let narrow = try #require(cacheFeatures(lineUnits: 8, clflushopt: true, clwb: true))
  let wide = try #require(cacheFeatures(lineUnits: 16, clflushopt: true))
  let common = narrow.intersected(with: wide)
  #expect(common.lineBytes == 64)
  #expect(x64CacheMaintenanceInstruction(for: .writeBack, features: common) == .clflushopt)
}

@Test func cacheRangeValidationStaysInsideOneCanonicalHalf() throws {
  let features = try #require(cacheFeatures())
  let user = try #require(
    X64CacheMaintenanceRange(
      address: UInt64(1) << 32, count: 64, la57: false, features: features))
  #expect(user.space == .user)
  #expect(user.lineCount == 1)

  let kernel = try #require(
    X64CacheMaintenanceRange(
      address: x64KernelHalfBase(la57: false), count: 64, la57: false,
      features: features))
  #expect(kernel.space == .kernel)

  #expect(
    X64CacheMaintenanceRange(
      address: (UInt64(1) << 47) - 1, count: 2, la57: false, features: features) == nil)
  #expect(
    X64CacheMaintenanceRange(
      address: x64KernelHalfBase(la57: false) - 1, count: 2, la57: false,
      features: features) == nil)
  #expect(
    X64CacheMaintenanceRange(
      address: UInt64.max, count: 2, la57: false, features: features) == nil)
  #expect(
    X64CacheMaintenanceRange(
      address: UInt64(1) << 32, count: 0, la57: false, features: features) == nil)
}

@Test func unalignedCacheRangeProbesEveryIntersectedLineWithoutLeavingTheRange() throws {
  let features = try #require(cacheFeatures())
  let address = (UInt64(1) << 32) + 63
  let range = try #require(
    X64CacheMaintenanceRange(address: address, count: 130, la57: false, features: features))

  #expect(range.lineCount == 4)
  var probes: [UInt64] = []
  var index: UInt64 = 0
  while let probe = range.probeAddress(index: index) {
    probes.append(probe)
    index += 1
  }
  #expect(probes.count == 4)
  #expect(probes.allSatisfy { $0 >= range.address && $0 <= range.lastByte })
  #expect(Set(probes).count == probes.count)
  #expect(range.probeAddress(index: 4) == nil)
}

@Test func executionUsesTheSelectedInstructionOnEveryLineAndFencesWeakOrderingOnce() throws {
  let features = try #require(cacheFeatures(clflushopt: true, clwb: true))
  let range = try #require(
    X64CacheMaintenanceRange(
      address: UInt64(1) << 32, count: 130, la57: false, features: features))
  var machine = CacheMaintenanceRecordingMachine()

  #expect(
    x64ExecuteCacheMaintenance(
      range: range, intent: .writeBack, features: features, machine: &machine))

  let lineEvents = machine.events.compactMap { event -> (UInt64, X64CacheMaintenanceInstruction)? in
    guard case .line(let address, let instruction) = event else { return nil }
    return (address, instruction)
  }
  #expect(lineEvents.count == 3)
  #expect(lineEvents.allSatisfy { $0.1 == .clwb })
  #expect(machine.events.last == .fence)
  #expect(machine.events.dropLast().allSatisfy {
    if case .line = $0 { return true }
    return false
  })
}

@Test func executionRefusesUnavailableDemotionBeforeTouchingTheMachine() throws {
  let features = try #require(cacheFeatures())
  let range = try #require(
    X64CacheMaintenanceRange(
      address: UInt64(1) << 32, count: 64, la57: false, features: features))
  var machine = CacheMaintenanceRecordingMachine()

  #expect(
    !x64ExecuteCacheMaintenance(
      range: range, intent: .demote, features: features, machine: &machine))
  #expect(machine.events.isEmpty)
}

@Test func orderedFlushDoesNotAddAnOrderingFenceAndMismatchedEvidenceDoesNotRun() throws {
  let features = try #require(cacheFeatures())
  let otherFeatures = try #require(cacheFeatures(lineUnits: 16))
  let range = try #require(
    X64CacheMaintenanceRange(
      address: UInt64(1) << 32, count: 64, la57: false, features: features))
  var machine = CacheMaintenanceRecordingMachine()

  #expect(
    x64ExecuteCacheMaintenance(
      range: range, intent: .writeBackAndInvalidate, features: features, machine: &machine))
  #expect(machine.events == [.line(UInt64(1) << 32, .clflush)])

  machine = CacheMaintenanceRecordingMachine()
  #expect(
    !x64ExecuteCacheMaintenance(
      range: range, intent: .writeBack, features: otherFeatures, machine: &machine))
  #expect(machine.events.isEmpty)
}

@Test func exactUnalignedProbeAddressesAndFenceRulesAreArchitectural() throws {
  let features = try #require(cacheFeatures(clflushopt: true, clwb: true, cldemote: true))
  let base = (UInt64(1) << 32) + 65
  let range = try #require(
    X64CacheMaintenanceRange(address: base, count: 254, la57: false, features: features))

  #expect(range.lineCount == 4)
  #expect(range.probeAddress(index: 0) == base)
  #expect(range.probeAddress(index: 1) == base + 64)
  #expect(range.probeAddress(index: 2) == base + 128)
  #expect(range.probeAddress(index: 3) == base + 192)
  #expect(range.probeAddress(index: 4) == nil)
  #expect(!X64CacheMaintenanceInstruction.clflush.requiresCompletionFence)
  #expect(X64CacheMaintenanceInstruction.clflushopt.requiresCompletionFence)
  #expect(X64CacheMaintenanceInstruction.clwb.requiresCompletionFence)
  #expect(X64CacheMaintenanceInstruction.cldemote.requiresCompletionFence)
}

@Test func cacheRangeValidationRunsAtScale() throws {
  let features = try #require(cacheFeatures())
  let clock = ContinuousClock()
  var accepted: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      let user = X64CacheMaintenanceRange(
        address: (UInt64(1) << 32) + UInt64(i * 128), count: 97,
        la57: i & 1 == 0, features: features)
      let kernel = X64CacheMaintenanceRange(
        address: x64KernelHalfBase(la57: i & 1 == 0) + UInt64(i * 128), count: 97,
        la57: i & 1 == 0, features: features)
      if user != nil { accepted &+= 1 }
      if kernel != nil { accepted &+= 1 }
    }
  }
  #expect(accepted == 200_000)
  print("x64 cache-maintenance range validation: 200000 validations in \(elapsed)")
}
