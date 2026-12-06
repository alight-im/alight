import TarwinTime
import TarwinTimeDeep
import XCTest

private let paravirtualFeatures = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

private func writeScalingRecord(
  _ memory: UnsafeMutableRawPointer, version: UInt32, anchor: UInt64,
  systemTime: UInt64, multiplier: UInt32, shift: Int8, stable: Bool = true
) {
  memory.storeBytes(of: version | 1, as: UInt32.self)
  memory.storeBytes(of: anchor, toByteOffset: 8, as: UInt64.self)
  memory.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
  memory.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
  memory.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
  memory.storeBytes(of: stable ? UInt8(1) : UInt8(0), toByteOffset: 29, as: UInt8.self)
  memory.storeBytes(of: version + 1, as: UInt32.self)
}

private func makeScalingRecord(
  anchor: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8,
  stable: Bool = true
) -> UnsafeMutableRawPointer {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  writeScalingRecord(
    memory, version: 1, anchor: anchor, systemTime: systemTime,
    multiplier: multiplier, shift: shift, stable: stable)
  return memory
}

private final class FakeParavirtualPort: DeepParavirtualX64Port {
  let clockRecord: UnsafeRawPointer
  let hypervisor: ParavirtualHypervisor
  var rawCounter: UInt64
  private(set) var barriers = 0

  init(record: UnsafeRawPointer, hypervisor: ParavirtualHypervisor, rawCounter: UInt64) {
    self.clockRecord = record
    self.hypervisor = hypervisor
    self.rawCounter = rawCounter
  }

  func readRawCounter() -> UInt64 { rawCounter }

  func memoryBarrier() { barriers += 1 }
}

private struct FakeRawDeadlineHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  private(set) var programmed: UInt64?
  private(set) var programs = 0
  private(set) var cancels = 0
  var accepts = true

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard accepts else { return false }
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}

final class ParavirtualTimerHardwareTests: XCTestCase {
  private func makeAdapter(
    record: UnsafeMutableRawPointer, rawCounter: UInt64,
    architectural: FakeRawDeadlineHardware = FakeRawDeadlineHardware()
  ) -> DeepParavirtualX64TimerHardware<FakeParavirtualPort, FakeRawDeadlineHardware>? {
    let port = FakeParavirtualPort(
      record: UnsafeRawPointer(record), hypervisor: paravirtualFeatures,
      rawCounter: rawCounter)
    return unsafe DeepParavirtualX64TimerHardware(
      port: port, architectural: architectural)
  }

  func testSyntheticCounterReadsUseTheExactFixedPointScale() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 1_250))

    let sample = try XCTUnwrap(
      unsafe ParavirtualClock.read(UnsafeRawPointer(record), barrier: {}))
    let expectedSystemTime = paravirtualClockNanoseconds(sample, counter: 1_250)
    XCTAssertEqual(
      adapter.readCounter(),
      try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: expectedSystemTime)))
    XCTAssertNil(ParavirtualCounterFrequency(sample)?.hz)
  }

  func testDeadlineProgrammingUsesTheMinimumCounterThatCannotFireEarly() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 1_250))
    let sample = try XCTUnwrap(
      unsafe ParavirtualClock.read(UnsafeRawPointer(record), barrier: {}))
    let currentSystemTime = paravirtualClockNanoseconds(sample, counter: 1_250)
    let target = currentSystemTime + 731

    XCTAssertTrue(
      adapter.programDeadline(
        try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: target))))
    let rawDeadline = try XCTUnwrap(adapter.architectural.programmed)
    XCTAssertGreaterThanOrEqual(
      paravirtualClockNanoseconds(sample, counter: rawDeadline), target)
    if rawDeadline != 0 {
      XCTAssertLessThan(
        paravirtualClockNanoseconds(sample, counter: rawDeadline - 1), target)
    }
    XCTAssertEqual(
      rawDeadline,
      try XCTUnwrap(paravirtualClockCounter(sample, systemTime: target)).counter)
  }

  func testDeadlineInverseStaysExactAcrossScaleSweep() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 1_250))
    let sample = try XCTUnwrap(
      unsafe ParavirtualClock.read(UnsafeRawPointer(record), barrier: {}))
    let currentSystemTime = paravirtualClockNanoseconds(sample, counter: 1_250)
    var state = UInt64(0x0123_4567_89ab_cdef)
    for _ in 0..<512 {
      state = state &* 2862933555777941757 &+ 3037000493
      let target = currentSystemTime + 1 + (state >> 24) % 16_384
      XCTAssertTrue(
        adapter.programDeadline(
          try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: target))))
      let rawDeadline = try XCTUnwrap(adapter.architectural.programmed)
      XCTAssertEqual(
        rawDeadline,
        try XCTUnwrap(paravirtualClockCounter(sample, systemTime: target)).counter)
      XCTAssertGreaterThanOrEqual(
        paravirtualClockNanoseconds(sample, counter: rawDeadline), target)
      if rawDeadline != 0 {
        XCTAssertLessThan(
          paravirtualClockNanoseconds(sample, counter: rawDeadline - 1), target)
      }
    }
  }

  func testDeepTicklessReplanProgramsRawComparatorThroughTheScaleEpoch() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 1_000))
    let snapshot = try XCTUnwrap(
      unsafe ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(record), hypervisor: paravirtualFeatures,
        counter: { 1_000 }, barrier: {}))
    let bootstrap = try XCTUnwrap(ParavirtualSystemClockBootstrap(snapshot: snapshot))

    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = unsafe DeepDeadlineCenter(storage: storage, identity: 91)
      else {
        XCTFail("center refused fixed storage")
        return
      }
      let boot = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(boot, windowEnd: 100))
      var cpu = DeepTicklessCPU()
      let update = cpu.replan(
        clock: bootstrap.clocks, center: center, hardware: &adapter)
      let expectedSynthetic = bootstrap.counter + 100
      XCTAssertEqual(update, .armed(counter: expectedSynthetic, changed: true, uncertain: false))
      XCTAssertEqual(cpu.programmed, expectedSynthetic)

      let sample = try XCTUnwrap(
        unsafe ParavirtualClock.read(UnsafeRawPointer(record), barrier: {}))
      let targetSystemTime = bootstrap.snapshot.systemTime + 100
      XCTAssertEqual(
        adapter.architectural.programmed,
        try XCTUnwrap(paravirtualClockCounter(sample, systemTime: targetSystemTime)).counter)
    }
  }

  func testScaleUpdateIsConsumedAsANewEpochRatherThanCached() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0x8000_0000, shift: 1)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 2_000))

    writeScalingRecord(
      record, version: 3, anchor: 2_000, systemTime: 20_000,
      multiplier: 0x4000_0000, shift: 1)
    let sample = try XCTUnwrap(
      unsafe ParavirtualClock.read(UnsafeRawPointer(record), barrier: {}))
    let target = UInt64(20_100)
    XCTAssertTrue(
      adapter.programDeadline(
        try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: target))))
    XCTAssertEqual(
      adapter.architectural.programmed,
      try XCTUnwrap(paravirtualClockCounter(sample, systemTime: target)).counter)
  }

  func testTornOrUnstableEvidenceFailsClosedWithoutProgramming() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0x8000_0000, shift: 1)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 1_000))

    record.storeBytes(of: UInt32(3), as: UInt32.self)
    XCTAssertEqual(adapter.readCounter(), ParavirtualSyntheticClock.unreadableCounter)
    XCTAssertFalse(adapter.programDeadline(5_100))
    XCTAssertNil(adapter.architectural.programmed)

    writeScalingRecord(
      record, version: 5, anchor: 1_000, systemTime: 5_000,
      multiplier: 0x8000_0000, shift: 1, stable: false)
    XCTAssertEqual(adapter.readCounter(), ParavirtualSyntheticClock.unreadableCounter)
    XCTAssertFalse(adapter.programDeadline(5_100))
    XCTAssertNil(adapter.architectural.programmed)
  }

  func testTargetAlreadyReachedInANewScaleEpochProgramsImmediateDelivery() throws {
    let record = makeScalingRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0x8000_0000, shift: 1)
    defer { record.deallocate() }
    var adapter = try XCTUnwrap(makeAdapter(record: record, rawCounter: 2_100))

    writeScalingRecord(
      record, version: 3, anchor: 2_000, systemTime: 20_000,
      multiplier: 0x8000_0000, shift: 1)
    XCTAssertTrue(
      adapter.programDeadline(
        try XCTUnwrap(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: 5_100))))
    XCTAssertEqual(adapter.architectural.programmed, 2_100)
  }

  func testConstructionRequiresClockAndStableClockEvidence() throws {
    let record = makeScalingRecord(
      anchor: 0, systemTime: 0, multiplier: 0x8000_0000, shift: 1)
    defer { record.deallocate() }
    for stableClock in [false, true] {
      let features = ParavirtualHypervisor(
        tarwin: true, clock: false, stealTime: false, kick: false, yield: false,
        stableClock: stableClock, featureBase: ParavirtualGuestABI.x64CompatibleBase)
      let port = FakeParavirtualPort(
        record: UnsafeRawPointer(record), hypervisor: features, rawCounter: 0)
      XCTAssertNil(
        unsafe DeepParavirtualX64TimerHardware(
          port: port, architectural: FakeRawDeadlineHardware()))
    }
    let unstableFeatures = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: false, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    let port = FakeParavirtualPort(
      record: UnsafeRawPointer(record), hypervisor: unstableFeatures, rawCounter: 0)
    XCTAssertNil(
      unsafe DeepParavirtualX64TimerHardware(
        port: port, architectural: FakeRawDeadlineHardware()))
  }
}
