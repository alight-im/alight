import TarwinTime
import Testing

private let laneHost = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
  featureBase: ParavirtualGuestABI.x64CompatibleBase)

/// Host-owned record storage with independent implementations of the three
/// wire layouts. Publication writes the update sequence around the payload,
/// then commits the next even sequence exactly as a real host does.
private final class LaneStealMemory: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init(byteCount: Int = 64, alignment: Int = 64) {
    memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  }

  deinit { memory.deallocate() }

  func publish(stolen: UInt64, preempted: Bool, format: ParavirtualStealFormat) {
    switch format {
    case .x64:
      memory.storeBytes(of: UInt32(3), toByteOffset: 8, as: UInt32.self)
      memory.storeBytes(of: stolen, toByteOffset: 0, as: UInt64.self)
      memory.storeBytes(of: UInt32(0), toByteOffset: 12, as: UInt32.self)
      memory.storeBytes(of: preempted ? UInt8(1) : UInt8(0), toByteOffset: 16, as: UInt8.self)
      memory.storeBytes(of: UInt32(4), toByteOffset: 8, as: UInt32.self)
    case .sbi:
      memory.storeBytes(of: UInt32(3), toByteOffset: 0, as: UInt32.self)
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
      memory.storeBytes(of: preempted ? UInt8(1) : UInt8(0), toByteOffset: 16, as: UInt8.self)
      memory.storeBytes(of: UInt32(4), toByteOffset: 0, as: UInt32.self)
    case .arm:
      memory.storeBytes(of: UInt64(0), toByteOffset: 0, as: UInt64.self)
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
    }
  }

  func beginUpdate(format: ParavirtualStealFormat) {
    memory.storeBytes(
      of: UInt32(5), toByteOffset: format == .x64 ? 8 : 0, as: UInt32.self)
  }

  func finishUpdate(stolen: UInt64, preempted: Bool, format: ParavirtualStealFormat) {
    switch format {
    case .x64:
      memory.storeBytes(of: stolen, toByteOffset: 0, as: UInt64.self)
      memory.storeBytes(of: preempted ? UInt8(1) : UInt8(0), toByteOffset: 16, as: UInt8.self)
      memory.storeBytes(of: UInt32(6), toByteOffset: 8, as: UInt32.self)
    case .sbi:
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
      memory.storeBytes(of: preempted ? UInt8(1) : UInt8(0), toByteOffset: 16, as: UInt8.self)
      memory.storeBytes(of: UInt32(6), toByteOffset: 0, as: UInt32.self)
    case .arm:
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
    }
  }
}

/// Minimal MSR owner for lane-composition tests: it records exact traffic,
/// accepts writes unless told to fault and answers readback from the written
/// architectural state. Registration-placement behavior itself is covered by
/// the lower-level execution tests.
private final class LaneMSREndpoint {
  private(set) var writes: [(UInt32, UInt64)] = []
  private(set) var reads: [UInt32] = []
  private var values: [UInt32: UInt64] = [:]
  var refuseWrites = false
  var unreadable = false
  var readbackOverride: UInt64?

  func write(_ msr: UInt32, _ value: UInt64) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((msr, value))
    values[msr] = value
    return true
  }

  func read(_ msr: UInt32) -> UInt64? {
    reads.append(msr)
    guard !unreadable else { return nil }
    return readbackOverride ?? values[msr]
  }
}

@Suite struct ParavirtualStealLaneTests {
  @Test func x64SetupRegistersBeforeBindingAndExactsCPUAndPreemptionEvidence() throws {
    let memory = LaneStealMemory()
    memory.publish(stolen: 1_234, preempted: true, format: .x64)
    let endpoint = LaneMSREndpoint()

    var translations = 0
    let outcome = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 3, cpuCount: 8, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { pointer in
        translations += 1
        return pointer == UnsafeRawPointer(memory.memory) ? 0x6000 : nil
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)

    guard case .bound(let lane) = outcome else {
      Issue.record("completed exact registration did not bind a lane")
      return
    }
    #expect(lane.cpu == 3)
    #expect(lane.format == .x64)
    #expect(endpoint.writes.map { $0.0 } == [ParavirtualGuestABI.x64StealTimeMSR])
    #expect(endpoint.writes.map { $0.1 } == [0x6000 | 1])
    #expect(endpoint.reads == [ParavirtualGuestABI.x64StealTimeMSR])
    #expect(translations == 1)
    #expect(
      lane.evidence(barrier: {})
        == ParavirtualStealEvidence(
          cpu: 3, sample: ParavirtualStealSample(stolen: 1_234, preempted: true),
          preemption: .preempted))
  }

  @Test func x64SetupNeverInvokesMSRsForInvalidCPUOrMissingFeature() {
    let memory = LaneStealMemory()
    let endpoint = LaneMSREndpoint()
    var translations = 0
    let invalidCPU = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 8, cpuCount: 8, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0x6000
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(invalidCPU == .invalidCPU)

    let noSteal = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
    let unavailable = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 8, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: noSteal,
      translate: { _ in
        translations += 1
        return 0x6000
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(unavailable == .unavailable)
    #expect(endpoint.writes.isEmpty)
    #expect(endpoint.reads.isEmpty)
    #expect(translations == 0)
  }

  @Test func x64MisalignedVirtualMemoryIsRejectedBeforeAnyRegistration() {
    let memory = LaneStealMemory()
    // The backing allocation is 64-byte aligned, so the next byte is
    // definitely a misaligned virtual record address.
    let offset = 1
    let endpoint = LaneMSREndpoint()
    var translations = 0
    let outcome = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory.advanced(by: offset)), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0x6000
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(outcome == .invalidRecord)
    #expect(endpoint.writes.isEmpty)
    #expect(endpoint.reads.isEmpty)
    #expect(translations == 0)
  }

  @Test func translationIsNotConsultedForInvalidPhysicalPlacement() {
    let memory = LaneStealMemory()
    let endpoint = LaneMSREndpoint()
    var translations = 0
    let x64 = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0, physicalBits: 5,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(x64 == .invalidPlacement)
    #expect(endpoint.writes.isEmpty)

    var calls = 0
    let rv64 = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0, physicalBits: 5,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0
      },
      ecall: { _, _, _, _, _ in
        calls += 1
        return (0, 0)
      })
    #expect(rv64 == .invalidPlacement)
    #expect(calls == 0)
    #expect(translations == 0)
  }

  @Test func x64MissingOrMismatchedTranslationIsRejectedBeforeAnyMSR() {
    let memory = LaneStealMemory()
    let endpoint = LaneMSREndpoint()
    var translations = 0
    let untranslated = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { pointer in
        translations += 1
        return pointer == UnsafeRawPointer(memory.memory) ? nil : 0x6000
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(untranslated == .untranslatedRecord)
    #expect(translations == 1)
    #expect(endpoint.writes.isEmpty)
    #expect(endpoint.reads.isEmpty)

    let mismatched = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0x7000
      },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(mismatched == .translationMismatch(0x7000))
    #expect(translations == 2)
    #expect(endpoint.writes.isEmpty)
    #expect(endpoint.reads.isEmpty)
  }

  @Test func x64FailedReadbackCannotBecomeAMemoryBinding() {
    let memory = LaneStealMemory()
    let endpoint = LaneMSREndpoint()
    endpoint.readbackOverride = 0x6000
    let outcome = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x6000, physicalBits: 48,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in 0x6000 },
      writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(outcome == .readbackMismatch(0x6000))
    #expect(endpoint.writes.count == 1)
    #expect(endpoint.reads.count == 1)
  }

  @Test func rv64SetupUsesOneExactSTARegistrationAndBindsTheCurrentHart() throws {
    let memory = LaneStealMemory()
    memory.publish(stolen: 777, preempted: false, format: .sbi)
    var operands: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = []
    var translations = 0
    let outcome = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 5, cpuCount: 6, address: 0x8000_1000, physicalBits: 41,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { pointer in
        translations += 1
        return pointer == UnsafeRawPointer(memory.memory) ? 0x8000_1000 : nil
      },
      ecall: { a7, a6, a0, a1, a2 in
        operands.append((a7, a6, a0, a1, a2))
        return (0, 0)
      })

    guard case .bound(let lane) = outcome else {
      Issue.record("completed exact SBI registration did not bind a lane")
      return
    }
    #expect(operands.count == 1)
    #expect(operands[0].0 == ParavirtualGuestABI.sbiStealTime)
    #expect(operands[0].1 == 0)
    #expect(operands[0].2 == 0x8000_1000)
    #expect(operands[0].3 == 0 && operands[0].4 == 0)
    #expect(lane.cpu == 5 && lane.format == .sbi)
    #expect(translations == 1)
    #expect(
      lane.evidence(barrier: {})
        == ParavirtualStealEvidence(
          cpu: 5, sample: ParavirtualStealSample(stolen: 777, preempted: false),
          preemption: .running))
  }

  @Test func rv64MisalignedVirtualMemoryIsRejectedBeforeAnyEcall() {
    let memory = LaneStealMemory()
    // The backing allocation is 64-byte aligned, so the next byte is
    // definitely a misaligned virtual record address.
    let offset = 1
    var calls = 0
    var translations = 0
    let outcome = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x8000_1000, physicalBits: 41,
      record: UnsafeRawPointer(memory.memory.advanced(by: offset)), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0x8000_1000
      },
      ecall: { _, _, _, _, _ in
        calls += 1
        return (0, 0)
      })
    #expect(outcome == .invalidRecord)
    #expect(calls == 0)
    #expect(translations == 0)
  }

  @Test func rv64MissingOrMismatchedTranslationIsRejectedBeforeAnyEcall() {
    let memory = LaneStealMemory()
    var calls = 0
    var translations = 0
    let untranslated = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x8000_1000, physicalBits: 41,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { pointer in
        translations += 1
        return pointer == UnsafeRawPointer(memory.memory) ? nil : 0x8000_1000
      },
      ecall: { _, _, _, _, _ in
        calls += 1
        return (0, 0)
      })
    #expect(untranslated == .untranslatedRecord)
    #expect(translations == 1)
    #expect(calls == 0)

    let mismatched = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x8000_1000, physicalBits: 41,
      record: UnsafeRawPointer(memory.memory), hypervisor: laneHost,
      translate: { _ in
        translations += 1
        return 0x8000_2000
      },
      ecall: { _, _, _, _, _ in
        calls += 1
        return (0, 0)
      })
    #expect(mismatched == .translationMismatch(0x8000_2000))
    #expect(translations == 2)
    #expect(calls == 0)
  }

  @Test func armDiscoveryMapsTheValidatedIPAOnceAndKeepsPreemptionUnknown() {
    let memory = LaneStealMemory(byteCount: 16, alignment: 8)
    memory.publish(stolen: 9182, preempted: false, format: .arm)
    var hypercalls = 0
    var mapped: [UInt64] = []
    let outcome = unsafe ParavirtualStealLanes.armForCurrentCPU(
      cpu: 2, cpuCount: 4, intermediatePhysicalBits: 41, hypervisor: laneHost,
      hvc: { x0, x1 in
        hypercalls += 1
        guard x0 == ParavirtualGuestABI.armStealTime, x1 == 0 else {
          return [UInt64(bitPattern: -1), 0, 0, 0]
        }
        return [0x8000, 0, 0, 0]
      },
      mapRecord: { ipa in
        mapped.append(ipa)
        return UnsafeRawPointer(memory.memory)
      })

    guard case .bound(let lane) = outcome else {
      Issue.record("valid host IPA did not map into a lane")
      return
    }
    #expect(hypercalls == 1)
    #expect(mapped == [0x8000])
    #expect(lane.cpu == 2 && lane.format == .arm)
    let evidence = lane.evidence(barrier: {})
    #expect(evidence?.sample.stolen == 9182)
    #expect(evidence?.preemption == .unknown)
  }

  @Test func armUnmappedOrMisalignedTranslationsNeverBecomeLanes() {
    var hypercalls = 0
    let unmapped = unsafe ParavirtualStealLanes.armForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: laneHost,
      hvc: { _, _ in
        hypercalls += 1
        return [0x8000, 0, 0, 0]
      },
      mapRecord: { _ in nil })
    #expect(unmapped == .unmapped(0x8000))
    #expect(hypercalls == 1)

    let misalignedMemory = LaneStealMemory(byteCount: 16, alignment: 8)
    // The backing allocation is eight-byte aligned, so the next byte is
    // definitely misaligned for Arm's atomic stolen-time count.
    let offset = 1
    let invalidMapping = unsafe ParavirtualStealLanes.armForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: laneHost,
      hvc: { _, _ in [0x8000, 0, 0, 0] },
      mapRecord: { _ in UnsafeRawPointer(misalignedMemory.memory.advanced(by: offset)) })
    #expect(invalidMapping == .invalidMapping(0x8000))
  }

  @Test func x64TeardownRequiresAnExactDisabledReadbackBeforeMemoryMayBeUnpinned() {
    let endpoint = LaneMSREndpoint()
    let completed = ParavirtualStealLanes.teardownX64ForCurrentCPU(
      cpu: 1, cpuCount: 2, writeMSR: endpoint.write, readMSR: endpoint.read)
    #expect(completed == .completed)
    #expect(endpoint.writes.map { $0.0 } == [ParavirtualGuestABI.x64StealTimeMSR])
    #expect(endpoint.writes.map { $0.1 } == [0])
    #expect(endpoint.reads == [ParavirtualGuestABI.x64StealTimeMSR])

    let mismatch = LaneMSREndpoint()
    mismatch.readbackOverride = 1
    #expect(
      ParavirtualStealLanes.teardownX64ForCurrentCPU(
        cpu: 0, cpuCount: 1, writeMSR: mismatch.write, readMSR: mismatch.read)
        == .readbackMismatch(1))

    let refused = LaneMSREndpoint()
    refused.refuseWrites = true
    #expect(
      ParavirtualStealLanes.teardownX64ForCurrentCPU(
        cpu: 0, cpuCount: 1, writeMSR: refused.write, readMSR: refused.read)
        == .writeRefused)
    #expect(refused.reads.isEmpty)

    let unreadable = LaneMSREndpoint()
    unreadable.unreadable = true
    #expect(
      ParavirtualStealLanes.teardownX64ForCurrentCPU(
        cpu: 0, cpuCount: 1, writeMSR: unreadable.write, readMSR: unreadable.read)
        == .readbackUnavailable)

    let invalid = LaneMSREndpoint()
    #expect(
      ParavirtualStealLanes.teardownX64ForCurrentCPU(
        cpu: 2, cpuCount: 2, writeMSR: invalid.write, readMSR: invalid.read)
        == .invalidCPU)
    #expect(invalid.writes.isEmpty)
  }

  @Test func rv64TeardownUsesTheWideAllOnesEncodingAndPreservesRefusal() {
    var operands: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = []
    let completed = ParavirtualStealLanes.teardownRv64ForCurrentCPU(
      cpu: 0, cpuCount: 4
    ) { a7, a6, a0, a1, a2 in
      operands.append((a7, a6, a0, a1, a2))
      return (0, 0)
    }
    #expect(completed == .completed)
    #expect(operands.count == 1)
    #expect(operands[0].0 == ParavirtualGuestABI.sbiStealTime)
    #expect(operands[0].2 == .max && operands[0].3 == .max && operands[0].4 == 0)

    let denied = UInt64(bitPattern: -4)
    let refused = ParavirtualStealLanes.teardownRv64ForCurrentCPU(
      cpu: 1, cpuCount: 4
    ) { _, _, _, _, _ in (denied, 0) }
    #expect(refused == .refused(denied))

    let callsBeforeInvalid = operands.count
    let invalid = ParavirtualStealLanes.teardownRv64ForCurrentCPU(
      cpu: 4, cpuCount: 4
    ) { a7, a6, a0, a1, a2 in
      operands.append((a7, a6, a0, a1, a2))
      return (0, 0)
    }
    #expect(invalid == .invalidCPU)
    #expect(operands.count == callsBeforeInvalid)
  }

  @Test func laneConstructionRejectsWrongCPUIdentityAndMisalignedVirtualMemory() {
    let memory = LaneStealMemory()
    #expect(
      unsafe ParavirtualStealLane(
        cpu: 2, cpuCount: 2, format: .x64, record: UnsafeRawPointer(memory.memory)) == nil)
    // The backing allocation is 64-byte aligned, so the next byte is
    // definitely a misaligned virtual record address.
    let offset = 1
    #expect(
      unsafe ParavirtualStealLane(
        cpu: 1, cpuCount: 2, format: .x64,
        record: UnsafeRawPointer(memory.memory.advanced(by: offset))) == nil)
    #expect(ParavirtualStealLane.alignment(for: .arm) == 8)
    #expect(ParavirtualStealLane.alignment(for: .x64) == 64)
    #expect(ParavirtualStealLane.alignment(for: .sbi) == 64)
  }

  @Test func accountantChargesOnlyTheStolenDeltaAndCarriesCoarsePublications() throws {
    let memory = LaneStealMemory()
    memory.publish(stolen: 100, preempted: false, format: .x64)
    let lane = try #require(
      unsafe ParavirtualStealLane(
        cpu: 0, cpuCount: 1, format: .x64, record: UnsafeRawPointer(memory.memory)))
    var accountant = try #require(ParavirtualStealAccountant(lane: lane, barrier: {}))

    memory.finishUpdate(stolen: 130, preempted: false, format: .x64)
    #expect(
      accountant.account(elapsed: 100, barrier: {})
        == .accounted(ran: 70, stolen: 30))

    memory.finishUpdate(stolen: 380, preempted: false, format: .x64)
    #expect(
      accountant.account(elapsed: 100, barrier: {})
        == .accounted(ran: 0, stolen: 100))
    #expect(
      accountant.account(elapsed: 100, barrier: {})
        == .accounted(ran: 0, stolen: 100))
    #expect(
      accountant.account(elapsed: 100, barrier: {})
        == .accounted(ran: 50, stolen: 50))
  }

  @Test func tornSamplesConsumeNothingAndRegressingHostTotalsTerminateTheEpoch() throws {
    let memory = LaneStealMemory()
    memory.publish(stolen: 1_000, preempted: false, format: .x64)
    let lane = try #require(
      unsafe ParavirtualStealLane(
        cpu: 0, cpuCount: 1, format: .x64, record: UnsafeRawPointer(memory.memory)))
    var accountant = try #require(ParavirtualStealAccountant(lane: lane, barrier: {}))

    memory.beginUpdate(format: .x64)
    #expect(
      accountant.account(elapsed: 40, barrier: {}) == .unavailable)
    memory.finishUpdate(stolen: 1_010, preempted: false, format: .x64)
    #expect(
      accountant.account(elapsed: 40, barrier: {})
        == .accounted(ran: 30, stolen: 10))

    memory.finishUpdate(stolen: 900, preempted: false, format: .x64)
    #expect(
      accountant.account(elapsed: 40, barrier: {})
        == .regressed(previous: 1_010, current: 900))
    memory.finishUpdate(stolen: 2_000, preempted: false, format: .x64)
    #expect(
      accountant.account(elapsed: 40, barrier: {}) == .corrupted)
  }
}
