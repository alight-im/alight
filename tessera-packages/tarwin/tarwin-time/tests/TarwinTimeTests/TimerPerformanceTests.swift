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

  /// ProcessCpu accounting snapshots scale only with the fixed lane array,
  /// never with timer or thread history. Keep the physical-limit lane array
  /// mostly idle with eight live consumers so the scan exercises both active
  /// sampling and inactive-lane skipping without allocating thread objects.
  func testProcessCPUAccountingBenchmarkAtPhysicalLimit() throws {
    var lanes = Array(repeating: CPUTimeLane(), count: 4_096)
    lanes.withUnsafeMutableBufferPointer { storage in
      guard var process = ProcessCPUTime(
        id: 77, frequency: 1_000_000_000, lanes: storage),
        var thread0 = ThreadCPUTime(id: 1, process: 77),
        var thread1 = ThreadCPUTime(id: 2, process: 77),
        var thread2 = ThreadCPUTime(id: 3, process: 77),
        var thread3 = ThreadCPUTime(id: 4, process: 77),
        var thread4 = ThreadCPUTime(id: 5, process: 77),
        var thread5 = ThreadCPUTime(id: 6, process: 77),
        var thread6 = ThreadCPUTime(id: 7, process: 77),
        var thread7 = ThreadCPUTime(id: 8, process: 77)
      else { XCTFail("CPU accounting setup refused"); return }
      XCTAssertNotNil(process.begin(&thread0, on: 0, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread1, on: 17, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread2, on: 231, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread3, on: 999, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread4, on: 1_731, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread5, on: 2_048, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread6, on: 3_000, counter: 1_000))
      XCTAssertNotNil(process.begin(&thread7, on: 4_095, counter: 1_000))

      measure {
        for _ in 0..<128 {
          let sample = process.processAccounting { cpu in
            cpu <= 4_095 ? 2_000 : nil
          }
          XCTAssertEqual(sample?.activeConsumers, 8)
        }
      }
    }
  }
}
