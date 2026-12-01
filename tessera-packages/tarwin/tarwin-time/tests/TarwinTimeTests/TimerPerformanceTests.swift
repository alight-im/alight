import TarwinTime
import XCTest

final class TimerPerformanceTests: XCTestCase {
  /// Steady-state indexed-heap cancel/rearm operations with every one of the
  /// queue's 4,096 slots occupied. The ring keeps occupancy full while each
  /// iteration performs one cancel and one arm, so the measurement exercises
  /// both heap directions without including storage setup.
  func testFullTimerQueueCancelRearmBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = OneShotTimers(
        storage: storage, identity: 1, domain: .boot, wakesSystem: false)
      else { XCTFail("queue refused"); return }
      for i in 0..<3_072 {
        XCTAssertNotNil(queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 1_507,
          at: now, tolerance: .strict, cookie: UInt64(i + 1)))
      }
      var keys = [TimerKey?](repeating: nil, count: 1_024)
      for i in 0..<1_024 {
        keys[i] = queue.arm(
          deadline: 2_000_000_000 + UInt64(i) * 1_307,
          at: now, tolerance: .strict, cookie: UInt64(3_073 + i))
        XCTAssertNotNil(keys[i])
      }
      XCTAssertEqual(queue.count, 4_096)

      var generation = UInt64(0)
      measure {
        for i in 0..<1_024 {
          if let key = keys[i] { _ = queue.cancel(key) }
          generation &+= 1
          keys[i] = queue.arm(
            deadline: 2_000_000_000 + generation * 1_307 + UInt64((i * 37) % 101),
            at: now, tolerance: .strict, cookie: UInt64(3_073 + i))
        }
      }
      XCTAssertEqual(queue.count, 4_096)
    }
  }
}
