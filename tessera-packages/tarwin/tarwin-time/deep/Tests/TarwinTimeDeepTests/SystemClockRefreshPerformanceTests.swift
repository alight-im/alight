import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type box around the noncopyable external timer queue so XCTest's
/// measuring closure captures only the box.
private final class SystemClockRefreshBenchmarkQueueBox {
  var queue: OneShotTimers

  init?(storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, domain: TimerDomain) {
    guard let bound = unsafe OneShotTimers(
      storage: storage, identity: identity, domain: domain, wakesSystem: true)
    else { return nil }
    queue = consume bound
  }
}

final class SystemClockRefreshPerformanceTests: XCTestCase {
  /// A typed system-clock lane refresh republishes one coalesced projection
  /// and repairs one comparator. At 1,024 live queue timers the measured
  /// refresh must not scan the queue: the projection is the heap root's
  /// window, so cost is flat in queue occupancy. Arming is outside the
  /// measured block.
  func testTypedSystemClockLaneRefreshBenchmarkAtTimerScale() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0)
    guard let start,
      var clock = DeepTimePageClock(
        freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
    else { return XCTFail("time page clock refused valid storage") }

    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var queueSlots = Array(repeating: TimerSlot(), count: 1_024)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try queueSlots.withUnsafeMutableBufferPointer { queueStorage in
            guard let identities = DeepTimerLaneIdentities(
              monotonicQueue: 111, bootQueue: 222, center: 333),
              var lane = DeepTimerLane(
                monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                centerStorage: centerStorage, identities: identities, wakesSystem: true),
              let key = lane.registerDeadlineSource(token: 444, domain: .monotonic),
              let binding = DeepSystemClockRefreshBinding(
                domain: .monotonic, key: key, queueIdentity: 444)
            else { return XCTFail("system-clock refresh composition refused fixed storage") }
            let queueBox = try XCTUnwrap(SystemClockRefreshBenchmarkQueueBox(
              storage: queueStorage, identity: 444, domain: .monotonic))

            let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
            let clocks = try XCTUnwrap(snapshot)
            let now = try XCTUnwrap(clocks.read(counter: 0))
            for index in 0..<1_024 {
              XCTAssertNotNil(
                queueBox.queue.arm(
                  deadline: 30_000 + UInt64(index) * 17,
                  at: now, tolerance: .strict, cookie: UInt64(index + 1)))
            }
            XCTAssertTrue(
              binding.publish(queue: queueBox.queue, into: &lane, clock: clocks, counter: 0))

            var hardware = SystemClockRefreshBenchmarkHardware()
            withUnsafeMutablePointer(to: &clock) { clockPointer in
              withUnsafeMutablePointer(to: &lane) { lanePointer in
                withUnsafeMutablePointer(to: &hardware) { hardwarePointer in
                  measure {
                    for _ in 0..<16 {
                      let refresh = binding.refreshLaneAfterClockPublication(
                        queue: queueBox.queue,
                        clock: clockPointer.pointee, into: &lanePointer.pointee,
                        hardware: &hardwarePointer.pointee)
                      if refresh == nil {
                        XCTFail("typed system-clock lane refresh lost its snapshot")
                        return
                      }
                    }
                  }
                }
              }
            }
            XCTAssertNotNil(hardware.programmed)
          }
        }
      }
    }
  }
}

private struct SystemClockRefreshBenchmarkHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
  }
}
