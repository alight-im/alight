import TarwinTime
import TarwinTimeDeep
import XCTest

private struct FakeDeadlineHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var programs = 0
  var cancels = 0
  var refuses = false

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard !refuses else { return false }
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}

final class DeepTicklessTests: XCTestCase {
  private func center(
    _ slots: UnsafeMutableBufferPointer<DeepDeadlineSlot>, identity: UInt64
  ) -> DeepDeadlineCenter? {
    DeepDeadlineCenter(storage: slots, identity: identity)
  }

  func testProgramsTheEarlierWindowOnceAndReprogramsOnlyWhenItChanges() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 21) else { XCTFail("center refused"); return }
      let monotonic = try XCTUnwrap(center.register(token: 1, domain: .monotonic))
      let boot = try XCTUnwrap(center.register(token: 2, domain: .boot))
      XCTAssertTrue(center.publish(monotonic, windowEnd: 100))
      XCTAssertTrue(center.publish(boot, windowEnd: 80))

      var hardware = FakeDeadlineHardware()
      var cpu = DeepTicklessCPU()
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))

      XCTAssertEqual(cpu.replan(clock: clock, center: center, hardware: &hardware), .armed(counter: 80, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 80)
      XCTAssertEqual(hardware.programs, 1)
      XCTAssertEqual(cpu.replan(clock: clock, center: center, hardware: &hardware), .armed(counter: 80, changed: false, uncertain: false))
      XCTAssertEqual(hardware.programs, 1)

      XCTAssertTrue(center.publish(boot, windowEnd: nil))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 100)

      XCTAssertTrue(center.publish(monotonic, windowEnd: nil))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
      XCTAssertNil(cpu.programmed)
    }
  }

  func testAClosedWindowFiresNowWithoutArmingTheComparator() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 22) else { XCTFail("center refused"); return }
      let key = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(key, windowEnd: 10))
      var hardware = FakeDeadlineHardware(counter: 20)
      var cpu = DeepTicklessCPU()
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertEqual(cpu.replan(clock: clock, center: center, hardware: &hardware), .fireNow)
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(hardware.programs, 0)
    }
  }

  func testHardwareRefusalIsReportedAndDoesNotPretendTheDeadlineIsArmed() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 23) else { XCTFail("center refused"); return }
      let key = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(key, windowEnd: 100))
      var hardware = FakeDeadlineHardware()
      hardware.refuses = true
      var cpu = DeepTicklessCPU()
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .programmingRefused(counter: 100))
      XCTAssertNil(cpu.programmed)
    }
  }

  func testComparatorInterruptAndHardwareLossResetOnlyLocalProgramState() throws {
    var hardware = FakeDeadlineHardware()
    var cpu = DeepTicklessCPU()
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 24) else { XCTFail("center refused"); return }
      let key = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(key, windowEnd: 100))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
      cpu.noteComparatorFired()
      XCTAssertNil(cpu.programmed)
      XCTAssertEqual(hardware.programmed, 100) // one-shot hardware is already consumed in a real port

      cpu.noteHardwareLost()
      XCTAssertTrue(cpu.disarm(hardware: &hardware) == false)
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
    }
  }

  func testSuspendedClockIsUnreadableRatherThanProgrammedFromAStaleEpoch() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 25) else { XCTFail("center refused"); return }
      let key = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(key, windowEnd: 100))
      var hardware = FakeDeadlineHardware()
      var cpu = DeepTicklessCPU()
      var clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertTrue(clock.suspend(counter: 0))
      XCTAssertEqual(cpu.replan(clock: clock, center: center, hardware: &hardware), .clockUnreadable)
      XCTAssertEqual(hardware.programs, 0)
    }
  }

  func testUncertaintyStaysVisibleBesideConcreteProgramming() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 3)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 26) else { XCTFail("center refused"); return }
      let uncertain = try XCTUnwrap(center.register(token: 1, domain: .monotonic))
      let concrete = try XCTUnwrap(center.register(token: 2, domain: .boot))
      XCTAssertTrue(center.publish(uncertain, publication: .unavailable))

      var hardware = FakeDeadlineHardware()
      var cpu = DeepTicklessCPU()
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .idle(cancelled: false, uncertain: true))

      XCTAssertTrue(center.publish(concrete, windowEnd: 100))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: true))
      XCTAssertEqual(hardware.programmed, 100)

      XCTAssertTrue(center.publish(uncertain, publication: .windowEnd(150)))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 100, changed: false, uncertain: false))
    }
  }

  func testComparatorConversionRoundsCounterTicksUpAtAnArchitecturalFrequency() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 27) else { XCTFail("center refused"); return }
      let key = try XCTUnwrap(center.register(token: 1, domain: .boot))
      XCTAssertTrue(center.publish(key, windowEnd: 100))
      var hardware = FakeDeadlineHardware()
      var cpu = DeepTicklessCPU()
      // 25 MHz ticks are 40 ns; a 100 ns Boot deadline needs the third tick
      // after the epoch because the second is still early.
      let clock = try XCTUnwrap(SystemClocks(frequency: 25_000_000, counter: 0))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 3, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 3)
    }
  }

  /// Replanning with no deadline change is the hot path after every
  /// scheduler operation and interrupt. It must remain a clock read, two
  /// heap-root reads and one comparison even at full source capacity.
  func testFullCenterTicklessReplanBenchmark() throws {
    var slots = Array(repeating: DeepDeadlineSlot(), count: 1_024)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var center = center(storage, identity: 28) else { XCTFail("center refused"); return }
      for i in 0..<1_024 {
        let key = try XCTUnwrap(
          center.register(token: UInt64(i + 1), domain: i % 2 == 0 ? .monotonic : .boot))
        XCTAssertTrue(center.publish(key, windowEnd: 1_000_000 + UInt64(i) * 19))
      }
      var hardware = FakeDeadlineHardware()
      var cpu = DeepTicklessCPU()
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertEqual(
        cpu.replan(clock: clock, center: center, hardware: &hardware),
        .armed(counter: 1_000_000, changed: true, uncertain: false))
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &center) { centerPointer in
        measure {
          for _ in 0..<1_024 {
            if case .armed(let counter, _, _) = cpu.replan(
              clock: clock, center: centerPointer.pointee, hardware: &hardware)
            {
              observed &+= counter
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
    }
  }

  func testCPUAccountingCheckpointScalesWithActiveProcessConsumers() throws {
    let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
    XCTAssertEqual(
      deepCPUAccountingCheckpointPlan(
        checkpoint: 500, consumedCPUTime: 700, activeConsumers: 0, at: now),
      .atMonotonic(1_000))
    XCTAssertEqual(
      deepCPUAccountingCheckpointPlan(
        checkpoint: 900, consumedCPUTime: 700, activeConsumers: 1, at: now),
      .atMonotonic(1_200))
    XCTAssertEqual(
      deepCPUAccountingCheckpointPlan(
        checkpoint: 901, consumedCPUTime: 700, activeConsumers: 4, at: now),
      .atMonotonic(1_051))
    XCTAssertEqual(
      deepCPUAccountingCheckpointPlan(
        checkpoint: 900, consumedCPUTime: 700, activeConsumers: 0, at: now),
      .stopped)
    XCTAssertEqual(
      deepCPUAccountingCheckpointPlan(
        checkpoint: .max, consumedCPUTime: 0, activeConsumers: 1, at: now),
      .unavailable)
  }

  func testCPUAccountingPublicationKeepsStoppedAndUnavailableDistinct() throws {
    let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
    XCTAssertEqual(
      deepCPUAccountingPublication(
        checkpoint: 900, consumedCPUTime: 700, activeConsumers: 2, at: now),
      .windowEnd(1_100))
    XCTAssertEqual(
      deepCPUAccountingPublication(
        checkpoint: 900, consumedCPUTime: 700, activeConsumers: 0, at: now),
      .none)
    XCTAssertEqual(
      deepCPUAccountingPublication(
        checkpoint: .max, consumedCPUTime: 0, activeConsumers: 1, at: now),
      .unavailable)
  }
}
