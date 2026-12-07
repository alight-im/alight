import TarwinTime
import TarwinTimeDeep
import XCTest

private let startFeatures = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

/// Guest memory holding one wall-clock record and one scaling record with
/// host-wire publication discipline, so the boot composition exercises the
/// production readers rather than test shortcuts.
private final class ClockStartMemory {
  let wall = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 4)
  let system = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 4)

  init() {
    wall.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
    system.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  deinit {
    wall.deallocate()
    system.deallocate()
  }

  func publishWall(seconds: UInt32, nanoseconds: UInt32) {
    wall.storeBytes(of: UInt32(1), as: UInt32.self)
    wall.storeBytes(of: seconds, toByteOffset: 4, as: UInt32.self)
    wall.storeBytes(of: nanoseconds, toByteOffset: 8, as: UInt32.self)
    wall.storeBytes(of: UInt32(2), as: UInt32.self)
  }

  func publishSystem(
    anchor: UInt64, systemTime: UInt64, multiplier: UInt32 = 1 << 31,
    shift: Int8 = 1, stable: Bool = true
  ) {
    system.storeBytes(of: UInt32(1), as: UInt32.self)
    system.storeBytes(of: anchor, toByteOffset: 8, as: UInt64.self)
    system.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
    system.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
    system.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
    system.storeBytes(of: stable ? UInt8(1) : UInt8(0), toByteOffset: 29, as: UInt8.self)
    system.storeBytes(of: UInt32(2), as: UInt32.self)
  }

  /// Leave the scaling record mid-update: an odd starting version is a host
  /// publication in progress forever, so both consistent-copy reads fail.
  func publishSystemTorn(anchor: UInt64, systemTime: UInt64) {
    system.storeBytes(of: UInt32(1), as: UInt32.self)
    system.storeBytes(of: anchor, toByteOffset: 8, as: UInt64.self)
    system.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
  }

  func lane(cpu: UInt64 = 0, cpuCount: UInt64 = 1) -> X64ParavirtualClockLane {
    unsafe X64ParavirtualClockLane(cpu: cpu, cpuCount: cpuCount, record: UnsafeRawPointer(system))!
  }

  func wallBinding() -> X64ParavirtualWallClockBinding {
    unsafe X64ParavirtualWallClockBinding(record: UnsafeRawPointer(wall))!
  }
}

/// A counting architectural counter for exact sampling-order evidence.
private final class ClockStartCounter {
  var value: UInt64
  private(set) var samples = 0

  init(_ value: UInt64) { self.value = value }

  func read() -> UInt64 {
    samples += 1
    return value
  }
}


/// Extract the exact failure of a clock start for outcome assertions; the
/// success side carries non-Equatable ownership evidence.
private func startFailure(
  _ result: Result<DeepParavirtualClockStart, DeepParavirtualClockStartFailure>
) -> DeepParavirtualClockStartFailure? {
  if case .failure(let failure) = result { return failure }
  return nil
}

private struct ParavirtualAdmissionFixtureFailure: Error {}

/// Bind a fixed machine admission table in the synthetic paravirtual clock
/// epoch for the duration of one test body.
private func withParavirtualMachineTable<Result>(
  capacity: Int = 4, frequency: UInt64 = 1_000_000_000,
  _ body: (borrowing DeepMachineClockAdmission) throws -> Result
) throws -> Result {
  var slots = Array(repeating: DeepClockAdmissionSlot(), count: capacity)
  return try slots.withUnsafeMutableBufferPointer { storage in
    guard let table = unsafe DeepMachineClockAdmission(
      storage: storage, frequency: frequency, bootCPU: 0)
    else { throw ParavirtualAdmissionFixtureFailure() }
    return try body(table)
  }
}

final class ParavirtualClockStartTests: XCTestCase {
  private func makeStartedMemory(
    anchor: UInt64 = 1_000, systemTime: UInt64 = 5_000, stable: Bool = true
  ) -> ClockStartMemory {
    let memory = ClockStartMemory()
    memory.publishSystem(anchor: anchor, systemTime: systemTime, stable: stable)
    return memory
  }

  func testUTCSeededStartPairsTheWallClockWithTheExactOriginSnapshot() throws {
    let memory = makeStartedMemory()
    memory.publishWall(seconds: 20, nanoseconds: 500)
    let counter = ClockStartCounter(1_250)

    let result = deepParavirtualClockStart(
      lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    guard case .success(let start) = result else {
      XCTFail("machine-stable evidence refused the clock start: \(result)")
      return
    }
    // Exactly the two samples of the unchanged-scale rendezvous: the origin
    // never pairs UTC or clock state with a casually reread counter.
    XCTAssertEqual(counter.samples, 2)
    XCTAssertTrue(start.utcSeeded)
    XCTAssertEqual(start.frequency, 1_000_000_000)
    XCTAssertEqual(start.resolution, 1)

    let sample = try XCTUnwrap(
      unsafe ParavirtualClock.read(UnsafeRawPointer(memory.system), barrier: {}))
    let systemTime = paravirtualClockNanoseconds(sample, counter: 1_250)
    let synthetic = try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: systemTime))
    XCTAssertEqual(start.originCounter, synthetic)
    XCTAssertEqual(start.snapshot.counter, 1_250)
    XCTAssertEqual(start.snapshot.systemTime, systemTime)

    let origin = try XCTUnwrap(start.clocks.read(counter: synthetic))
    XCTAssertEqual(origin.monotonic, 0)
    XCTAssertEqual(origin.boot, 0)
    XCTAssertEqual(origin.utc, 20 * 1_000_000_000 + 500 + systemTime)

    let later = try XCTUnwrap(start.clocks.read(counter: synthetic + 731))
    XCTAssertEqual(later.monotonic, 731)
    XCTAssertEqual(later.boot, 731)
    XCTAssertEqual(later.utc, 20 * 1_000_000_000 + 500 + systemTime + 731)
  }

  func testUTCAbsentStartIsADeliberateClockShape() throws {
    let memory = makeStartedMemory()
    let counter = ClockStartCounter(1_250)
    let result = deepParavirtualClockStart(
      lane: memory.lane(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    guard case .success(let start) = result else {
      XCTFail("machine-stable evidence refused the clock start: \(result)")
      return
    }
    XCTAssertFalse(start.utcSeeded)
    let time = try XCTUnwrap(start.clocks.read(counter: start.originCounter + 100))
    XCTAssertNil(time.utc)
    XCTAssertEqual(time.monotonic, 100)
  }

  func testBootBindingCompositionCarriesBothRegisteredRecords() throws {
    let memory = makeStartedMemory()
    memory.publishWall(seconds: 20, nanoseconds: 0)
    let counter = ClockStartCounter(1_250)
    let lane = memory.lane()
    let binding = X64ParavirtualClockBinding(wallClock: memory.wallBinding(), lane: lane)

    let result = deepParavirtualBootClockStart(
      binding: binding, hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    guard case .success(let start) = result else {
      XCTFail("bound registration refused the clock start: \(result)")
      return
    }
    XCTAssertEqual(start.lane, lane)
    XCTAssertTrue(start.utcSeeded)
  }

  func testMissingClockFeatureEvidenceNeverSamplesTheCounter() {
    let memory = makeStartedMemory()
    let counter = ClockStartCounter(1_250)
    let noClock = ParavirtualHypervisor(
      tarwin: true, clock: false, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    for hypervisor in [nil as ParavirtualHypervisor?, noClock] {
      let result = deepParavirtualClockStart(
        lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: hypervisor,
        counter: { counter.read() }, barrier: {})
      XCTAssertEqual(startFailure(result), .noClockEvidence)
    }
    XCTAssertEqual(counter.samples, 0)
  }

  func testTornOrBackwardsEvidenceIsScaleUnreadable() {
    let memory = ClockStartMemory()
    memory.publishSystemTorn(anchor: 1_000, systemTime: 5_000)
    let counter = ClockStartCounter(1_250)
    let torn = deepParavirtualClockStart(
      lane: memory.lane(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(torn), .scaleUnreadable)

    let good = makeStartedMemory()
    var backwards: UInt64 = 2_000
    let reversed = deepParavirtualClockStart(
      lane: good.lane(), hypervisor: startFeatures,
      counter: {
        defer { backwards -= 100 }
        return backwards
      }, barrier: {})
    XCTAssertEqual(startFailure(reversed), .scaleUnreadable)
  }

  func testPerCPUOnlyEvidenceIsNotAMachineClock() {
    // Either stability bit missing is per-vCPU evidence: the record flag and
    // the hypervisor feature are independent halves of the host contract.
    let unstableRecord = makeStartedMemory(stable: false)
    let counter = ClockStartCounter(1_250)
    let recordOnly = deepParavirtualClockStart(
      lane: unstableRecord.lane(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(recordOnly), .machineUnstable)

    let noStableFeature = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: false, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    let stableMemory = makeStartedMemory()
    let featureOnly = deepParavirtualClockStart(
      lane: stableMemory.lane(), hypervisor: noStableFeature,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(featureOnly), .machineUnstable)
  }

  func testUnrepresentableSystemTimeIsExactRefusal() {
    // systemTime at the anchor counter converts exactly to the record's
    // system-time field, so UInt64.max reaches the one synthetic word the
    // domain cannot represent.
    let memory = makeStartedMemory(anchor: 1_250, systemTime: UInt64.max)
    let counter = ClockStartCounter(1_250)
    let result = deepParavirtualClockStart(
      lane: memory.lane(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(result), .counterUnrepresentable)
  }

  func testWallClockEvidenceFailureIsNotASilentUTCAbsentBoot() {
    let memory = makeStartedMemory()
    let counter = ClockStartCounter(1_250)
    // Never published: version zero is not a mid-update retry, it is absent
    // evidence that the host ever accepted the wall-clock registration.
    let unpublished = deepParavirtualClockStart(
      lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(unpublished), .wallClockUnreadable)

    memory.wall.storeBytes(of: UInt32(1), as: UInt32.self)
    let midUpdate = deepParavirtualClockStart(
      lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(midUpdate), .wallClockUnreadable)
  }

  func testUTCEvidenceOverflowIsExactRefusal() {
    // A representable but near-maximum system time plus any meaningful
    // wall-clock base overflows the nanosecond sum.
    let memory = makeStartedMemory(anchor: 1_250, systemTime: UInt64.max - 100)
    memory.publishWall(seconds: 20, nanoseconds: 0)
    let counter = ClockStartCounter(1_250)
    let result = deepParavirtualClockStart(
      lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(startFailure(result), .utcEvidenceOverflow)
  }

  func testSecondaryAdmissionRequiresTheLanesOwnMachineStableEvidence() throws {
    let memory = makeStartedMemory()
    let counter = ClockStartCounter(1_250)
    let outcome = deepParavirtualAdmitSecondary(
      lane: memory.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    guard case .admitted(let snapshot) = outcome else {
      XCTFail("machine-stable lane was not admitted: \(outcome)")
      return
    }
    XCTAssertTrue(snapshot.machineStable)
    XCTAssertEqual(counter.samples, 2)

    let unstable = makeStartedMemory(stable: false)
    let perCPU = deepParavirtualAdmitSecondary(
      lane: unstable.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(perCPU, .machineUnstable)

    let tornMemory = ClockStartMemory()
    tornMemory.publishSystemTorn(anchor: 1_000, systemTime: 5_000)
    let torn = deepParavirtualAdmitSecondary(
      lane: tornMemory.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    XCTAssertEqual(torn, .scaleUnreadable)

    XCTAssertEqual(
      deepParavirtualAdmitSecondary(
        lane: memory.lane(cpu: 1, cpuCount: 4), hypervisor: nil,
        counter: { counter.read() }, barrier: {}),
      .noClockEvidence)
  }

  func testJoinedSecondaryAdmissionRecordsExactHostStabilityProof() throws {
    try withParavirtualMachineTable { table in
      let memory = makeStartedMemory()
      let counter = ClockStartCounter(1_250)
      let result = deepParavirtualAdmitSecondary(
        into: table, lane: memory.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
        counter: { counter.read() }, barrier: {})
      XCTAssertNil(result.recording)
      guard case .admitted(let snapshot) = result.outcome else {
        return XCTFail("machine-stable lane was not admitted: \(result.outcome)")
      }
      let proof = try XCTUnwrap(table.proof(forCPU: 1))
      guard case .paravirtualStability(let rawCounter, let systemTime) = proof.evidence else {
        return XCTFail("secondary vCPU membership must be host-stability evidence")
      }
      XCTAssertEqual(rawCounter, snapshot.counter)
      XCTAssertEqual(systemTime, snapshot.systemTime)
      XCTAssertEqual(proof.frequency, 1_000_000_000)
      XCTAssertEqual(table.refreshParticipation(forCPU: 1), .participating)
    }
  }

  func testJoinedSecondaryAdmissionRecordsRecordingRefusalExactly() throws {
    try withParavirtualMachineTable(capacity: 2) { table in
      let memory = makeStartedMemory()
      let result = deepParavirtualAdmitSecondary(
        into: table, lane: memory.lane(cpu: 2, cpuCount: 4), hypervisor: startFeatures,
        counter: { 1_250 }, barrier: {})
      guard case .admitted = result.outcome else {
        return XCTFail("machine-stable lane must admit even when the table cannot hold it")
      }
      XCTAssertEqual(result.recording, .cpuOutOfRange)
      XCTAssertNil(table.proof(forCPU: 2))
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .outOfRange)
    }

    try withParavirtualMachineTable(frequency: 24_000_000) { table in
      let memory = makeStartedMemory()
      let result = deepParavirtualAdmitSecondary(
        into: table, lane: memory.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
        counter: { 1_250 }, barrier: {})
      guard case .admitted = result.outcome else {
        return XCTFail("machine-stable lane must admit before table epoch validation")
      }
      XCTAssertEqual(result.recording, .foreignEpoch)
      XCTAssertNil(table.proof(forCPU: 1))
      XCTAssertEqual(table.refreshParticipation(forCPU: 1), .unproven)
    }
  }

  func testJoinedSecondaryAdmissionFailureRecordsExactCPURefusal() throws {
    try withParavirtualMachineTable { table in
      let unstable = makeStartedMemory(stable: false)
      let unstableResult = deepParavirtualAdmitSecondary(
        into: table, lane: unstable.lane(cpu: 1, cpuCount: 4), hypervisor: startFeatures,
        counter: { 1_250 }, barrier: {})
      XCTAssertEqual(unstableResult.outcome, .machineUnstable)
      XCTAssertNil(unstableResult.recording)
      XCTAssertEqual(
        table.state(forCPU: 1), DeepClockAdmissionSlot.refusedHostMachineUnstable)
      XCTAssertEqual(table.refreshParticipation(forCPU: 1), .unproven)

      let torn = ClockStartMemory()
      torn.publishSystemTorn(anchor: 1_000, systemTime: 5_000)
      let tornResult = deepParavirtualAdmitSecondary(
        into: table, lane: torn.lane(cpu: 2, cpuCount: 4), hypervisor: startFeatures,
        counter: { 1_250 }, barrier: {})
      XCTAssertEqual(tornResult.outcome, .scaleUnreadable)
      XCTAssertNil(tornResult.recording)
      XCTAssertEqual(
        table.state(forCPU: 2), DeepClockAdmissionSlot.refusedScalePublicationUnreadable)
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .unproven)
    }
  }

  func testJoinedSecondaryAdmissionMissingClockEvidenceIsMachineConstruction() throws {
    try withParavirtualMachineTable { table in
      let memory = makeStartedMemory()
      let hypervisor = ParavirtualHypervisor(
        tarwin: true, clock: false, stealTime: false, kick: false, yield: false,
        stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
      var sampled = false
      let result = deepParavirtualAdmitSecondary(
        into: table, lane: memory.lane(cpu: 1, cpuCount: 4), hypervisor: hypervisor,
        counter: {
          sampled = true
          return 1_250
        }, barrier: {})
      XCTAssertEqual(result.outcome, .noClockEvidence)
      XCTAssertNil(result.recording)
      XCTAssertFalse(sampled)
      XCTAssertEqual(table.state(forCPU: 1), 0)
    }
  }

  func testTimePagePublicationFromParavirtualStartIsExact() throws {
    let memory = makeStartedMemory()
    memory.publishWall(seconds: 20, nanoseconds: 0)
    let counter = ClockStartCounter(1_250)
    guard case .success(let start) = deepParavirtualClockStart(
      lane: memory.lane(), wallClock: memory.wallBinding(), hypervisor: startFeatures,
      counter: { counter.read() }, barrier: {})
    else {
      XCTFail("machine-stable evidence refused the clock start")
      return
    }

    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    guard let clock = unsafe DeepTimePageClock(
      freshPage: bytes, paravirtualStart: start, clockResource: 7, powerResource: 9,
      verificationCounter: { start.originCounter })
    else {
      XCTFail("time page refused the paravirtual start")
      return
    }
    XCTAssertEqual(clock.frequency, 1_000_000_000)
    XCTAssertEqual(clock.resolution, 1)
    let time = try XCTUnwrap(clock.read(counter: { start.originCounter + 250 }))
    XCTAssertEqual(time.monotonic, 250)
    XCTAssertEqual(time.boot, 250)
    XCTAssertEqual(
      time.utc, 20 * 1_000_000_000 + start.snapshot.systemTime + 250)
  }

  func testStartConstructionCannotBeAssembledFromPerCPUEvidence() {
    let memory = makeStartedMemory(stable: false)
    let counter = ClockStartCounter(1_250)
    let lane = memory.lane()
    guard let snapshot = lane.snapshot(
      hypervisor: startFeatures, counter: { counter.read() }, barrier: {})
    else {
      XCTFail("per-CPU snapshot itself is valid evidence")
      return
    }
    XCTAssertFalse(snapshot.machineStable)
    XCTAssertNil(DeepParavirtualClockStart(snapshot: snapshot, lane: lane, utc: nil))
  }
}
