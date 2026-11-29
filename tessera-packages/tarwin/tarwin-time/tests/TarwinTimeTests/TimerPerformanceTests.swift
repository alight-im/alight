import TarwinTime
import XCTest


/// Reference-type box around the noncopyable timer queue so the escaping
/// `measure` closure captures only the box. Capturing the queue itself trips
/// noncopyable-capture verification in the compiler.
final class QueueBox {
  var queue: OneShotTimers

  init(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, domain: TimerDomain,
    wakesSystem: Bool = true
  ) {
    guard let constructed = OneShotTimers(
      storage: storage, identity: identity, domain: domain, wakesSystem: wakesSystem)
    else { fatalError("queue refused") }
    queue = constructed
  }
}

final class TimerPerformanceTests: XCTestCase {
  /// Steady-state indexed-heap cancel/rearm operations with every one of the
  /// queue's 4,096 slots occupied. Half of the timers carry wake-source marks,
  /// so each mutation exercises all three heaps (deadline, slack horizon and
  /// wake-source horizon). The ring keeps occupancy full while each iteration
  /// performs one cancel and one arm, excluding storage setup.
  func testFullTimerQueueCancelRearmBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      let box = QueueBox(
        storage: storage, identity: 1, domain: .boot)
      // `queue` is the box property: `measure` captures only the box.
      for i in 0..<3_072 {
        XCTAssertNotNil(box.queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 1_507,
          at: now, tolerance: .strict, cookie: UInt64(i + 1), wakeSource: i % 2 == 0))
      }
      var keys = [TimerKey?](repeating: nil, count: 1_024)
      for i in 0..<1_024 {
        keys[i] = box.queue.arm(
          deadline: 2_000_000_000 + UInt64(i) * 1_307,
          at: now, tolerance: .strict, cookie: UInt64(3_073 + i), wakeSource: i % 2 == 1)
        XCTAssertNotNil(keys[i])
      }
      XCTAssertEqual(box.queue.count, 4_096)

      var generation = UInt64(0)
      measure {
        for i in 0..<1_024 {
          if let key = keys[i] { _ = box.queue.cancel(key) }
          generation &+= 1
          keys[i] = box.queue.arm(
            deadline: 2_000_000_000 + generation * 1_307 + UInt64((i * 37) % 101),
            at: now, tolerance: .strict, cookie: UInt64(3_073 + i),
            wakeSource: (i + Int(generation & 1)) % 2 == 0)
        }
      }
      XCTAssertEqual(box.queue.count, 4_096)
    }
  }

  /// Suspend admission's wake-source query is an indexed heap-root read even
  /// when half of a full queue is deferred rather than wake-marked. The loop
  /// includes clock sampling; it must never scan the timer storage.
  func testFullTimerQueueWakeSourceQueryBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      let box = QueueBox(
        storage: storage, identity: 2, domain: .boot)
      // `queue` is the box property: `measure` captures only the box.
      for i in 0..<4_096 {
        XCTAssertNotNil(box.queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 1_507,
          at: now, tolerance: .strict, cookie: UInt64(i + 1), wakeSource: i % 2 == 0))
      }
      var observed = TimerWakePlan.none
      measure {
        for _ in 0..<1_024 {
          observed = box.queue.nextWake(clock: clock, counter: 0, preparingSleep: true)
        }
      }
      XCTAssertEqual(observed, .atBoot(1_000_000_000))
    }
  }

  /// Sleep admission is a constant-time wake-heap count read even at full
  /// timer capacity. It is on the suspend path and must never scan timers.
  func testFullTimerQueueSleepAdmissionBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      let box = QueueBox(
        storage: storage, identity: 9, domain: .monotonic)
      // `queue` is the box property: `measure` captures only the box.
      for i in 0..<4_096 {
        XCTAssertNotNil(box.queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 1_507,
          at: now, tolerance: .strict, cookie: UInt64(i + 1), wakeSource: i == 4_095))
      }
      var observed = TimerSleepAdmission.admissible
      measure {
        for _ in 0..<1_024 {
          observed = box.queue.systemSleepAdmission
        }
      }
      XCTAssertEqual(observed, .refuseMonotonicWakeSource)
    }
  }

  /// Wake-mark mutation at full occupancy must stay logarithmic in the
  /// wake-source heap while leaving the deadline and slack heaps untouched.
  /// Every one of 1,024 sampled timers flips its mark in each iteration, so
  /// the measurement includes both insertion and removal rather than only the
  /// no-op fast path.
  func testFullTimerQueueWakeSourceMutationBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      let box = QueueBox(
        storage: storage, identity: 3, domain: .boot)
      // `queue` is the box property: `measure` captures only the box.
      for i in 0..<3_072 {
        XCTAssertNotNil(box.queue.arm(
          deadline: 1_000_000_000 + UInt64(i) * 1_507,
          at: now, tolerance: .strict, cookie: UInt64(i + 1), wakeSource: i % 3 == 0))
      }
      var keys = [TimerKey?](repeating: nil, count: 1_024)
      for i in 0..<1_024 {
        keys[i] = box.queue.arm(
          deadline: 2_000_000_000 + UInt64(i) * 1_307,
          at: now, tolerance: .strict, cookie: UInt64(3_073 + i), wakeSource: i % 2 == 0)
        XCTAssertNotNil(keys[i])
      }
      XCTAssertEqual(box.queue.count, 4_096)

      var generation = UInt64(1)
      measure {
        for i in 0..<1_024 {
          if let key = keys[i] {
            _ = box.queue.setWakeSource(key, (i + Int(generation & 1)) % 2 == 0)
          }
        }
        generation &+= 1
      }
      XCTAssertEqual(box.queue.count, 4_096)
    }
  }

  /// ProcessCpu accounting snapshots scale with this process's live consumers,
  /// never with timer/thread history or the number of inactive CPUs. Keep the
  /// physical-limit lane array mostly idle with eight live consumers; the
  /// sampler also proves the snapshot does not even read the other 4,088 lanes.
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

      let activeCPUs: Set<Int> = [0, 17, 231, 999, 1_731, 2_048, 3_000, 4_095]
      var sampledInactiveLane = false
      measure {
        for _ in 0..<128 {
          var sampled = 0
          let sample = process.processAccounting { cpu in
            sampled += 1
            if !activeCPUs.contains(cpu) { sampledInactiveLane = true }
            return activeCPUs.contains(cpu) ? 2_000 : nil
          }
          XCTAssertEqual(sample?.activeConsumers, 8)
          XCTAssertEqual(sampled, 8)
        }
      }
      XCTAssertFalse(sampledInactiveLane)
    }
  }

  /// Periodic catch-up is one division plus the same indexed-heap repair as
  /// any rearm, even when each delivery is roughly a billion periods late.
  /// The queue remains full and wake-source indexed, so the measured drain is
  /// the complete scheduler-visible operation rather than a best-case fast
  /// path. A loop over missed periods would make this measurement at least
  /// nine orders of magnitude slower.
  func testFullTimerQueuePeriodicCatchupBenchmark() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var slots = Array(repeating: TimerSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      let box = QueueBox(
        storage: storage, identity: 4, domain: .boot)
      // `queue` is the box property: `measure` captures only the box.
      for i in 0..<4_096 {
        XCTAssertNotNil(box.queue.armPeriodic(
          first: 1_000_000_000 + UInt64(i) * 1_000, period: 1_000,
          at: now, tolerance: .strict, cookie: UInt64(i + 1), wakeSource: i % 2 == 0))
      }
      XCTAssertEqual(box.queue.count, 4_096)

      var counter = UInt64(0)
      var expirations = UInt64(0)
      measure {
        for _ in 0..<1_024 {
          counter += 1_000_000_000_000
          guard let sample = clock.read(counter: counter) else {
            XCTFail("clock sample overflowed")
            return
          }
          if let expiry = box.queue.takeExpiration(at: sample) {
            expirations += expiry.expirations
          }
        }
      }
      XCTAssertGreaterThan(expirations, 0)
      XCTAssertEqual(box.queue.count, 4_096)
    }
  }

}
