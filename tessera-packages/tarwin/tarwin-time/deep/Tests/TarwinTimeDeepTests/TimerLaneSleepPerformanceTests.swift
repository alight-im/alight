import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type box around the noncopyable lane so the escaping `measure`
/// closure captures only the box.
private final class LaneBox {
  var lane: DeepTimerLane

  init(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>
  ) {
    guard let constructed = DeepTimerLane(
      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
      centerStorage: centerStorage,
      identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
      wakesSystem: true)
    else { fatalError("lane refused valid fixed storage") }
    lane = constructed
  }
}

final class TimerLaneSleepPerformanceTests: XCTestCase {
  /// Sleep folding reads the two wake/admission heap roots and never scans
  /// timer storage. Run it with both lane queues full so a scan or allocation
  /// is visible in CI's benchmark baseline.
  func testLaneSleepFoldBenchmarkAtFullLaneCapacity() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 1_024)
    var bootSlots = Array(repeating: TimerSlot(), count: 1_024)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          let box = LaneBox(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage)
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          for index in 0..<1_024 {
            XCTAssertNotNil(box.lane.arm(
              on: .monotonic, deadline: 10_000 + UInt64(index), clock: clock, counter: 0,
              tolerance: .strict, cookie: UInt64(index + 1), wakeSource: false))
            XCTAssertNotNil(box.lane.arm(
              on: .boot, deadline: 20_000 + UInt64(index), clock: clock, counter: 0,
              tolerance: .strict, cookie: UInt64(index + 2_000), wakeSource: index == 1_023))
          }

          var folded = SystemSleepTimers()
          var accepted = 0
          measure {
            for _ in 0..<65_536 {
              folded = SystemSleepTimers()
              box.lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
              if folded.admission == .admissible { accepted += 1 }
            }
          }
          XCTAssertEqual(folded.wake, .atBoot(20_000 + 1_023))
          XCTAssertGreaterThan(accepted, 0)
        }
      }
    }
  }
}
