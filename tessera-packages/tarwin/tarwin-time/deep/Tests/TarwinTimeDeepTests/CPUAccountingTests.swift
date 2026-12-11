import TarwinTime
import TarwinTimeDeep
import XCTest

private struct CPUAccountingBenchmarkHardware: DeepDeadlineTimerHardware {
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

private final class CPUAccountingFakeHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var events: [String] = []

  func readCounter() -> UInt64 {
    events.append("read")
    return counter
  }

  func programDeadline(_ counter: UInt64) -> Bool {
    events.append("program:\(counter)")
    programmed = counter
    return true
  }

  func cancelDeadline() {
    events.append("cancel")
    programmed = nil
  }
}

final class DeepCPUAccountingTests: XCTestCase {
  private func withQueue<Result>(
    domain: TimerDomain, binding: TimerClockBinding,
    _ body: (inout OneShotTimers) throws -> Result
  ) throws -> Result {
    var slots = Array(repeating: TimerSlot(), count: 4)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = OneShotTimers(
        storage: storage, identity: 91, domain: domain, wakesSystem: false,
        clockBinding: binding)
      else {
        XCTFail("CPU timer queue refused valid storage")
        throw XCTSkip("queue construction failed")
      }
      return try body(&queue)
    }
  }

  private func withLaneAndCPUQueue<Result>(
    domain: TimerDomain, binding: TimerClockBinding, capacity: Int = 4,
    _ body: (inout DeepTimerLane, inout OneShotTimers, DeepDeadlineKey) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var cpuSlots = Array(repeating: TimerSlot(), count: capacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            guard let identities = DeepTimerLaneIdentities(
              monotonicQueue: 301, bootQueue: 302, center: 303),
              var lane = DeepTimerLane(
                monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                centerStorage: centerStorage, identities: identities, wakesSystem: false),
              var queue = OneShotTimers(
                storage: cpuStorage, identity: 304, domain: domain,
                wakesSystem: false, clockBinding: binding),
              let source = lane.registerDeadlineSource(token: 304, domain: .monotonic)
            else {
              XCTFail("CPU accounting composition refused valid fixed storage")
              throw XCTSkip("composition construction failed")
            }
            return try body(&lane, &queue, source)
          }
        }
      }
    }
  }

  func testThreadCPUCheckpointUsesOneConsumerAndRoundsUp() throws {
    try withQueue(domain: .threadCpu, binding: .thread(55)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      let sampled = now.withCPUTime(thread: 100)
      XCTAssertNotNil(
        queue.arm(deadline: 301, at: sampled, tolerance: .strict, cookie: 1))

      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: 100, at: now),
        .windowEnd(1_201))
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: nil, at: now),
        .unavailable)
    }
  }

  func testProcessCPUCheckpointUsesTheSnapshottedConsumerCount() throws {
    try withQueue(domain: .processCpu, binding: .process(77)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      let sampled = now.withCPUTime(process: 700)
      XCTAssertNotNil(
        queue.arm(deadline: 901, at: sampled, tolerance: .strict, cookie: 1))

      XCTAssertEqual(
        deepProcessCPUAccountingPublication(
          queue: queue,
          sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 4),
          at: now),
        .windowEnd(1_051))
      XCTAssertEqual(
        deepProcessCPUAccountingPublication(
          queue: queue,
          sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 0),
          at: now),
        .none)
      XCTAssertEqual(
        deepProcessCPUAccountingPublication(queue: queue, sample: nil, at: now),
        .unavailable)
    }
  }

  func testEmptyQueuePublishesNoWakeEvenWhenAccountingEvidenceIsMissing() throws {
    try withQueue(domain: .threadCpu, binding: .thread(55)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: nil, at: now),
        .none)
    }
  }

  func testWrongClockDomainIsUnavailableRatherThanSilentlyWithdrawn() throws {
    try withQueue(domain: .monotonic, binding: .system) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      XCTAssertNotNil(queue.arm(deadline: 300, at: now, tolerance: .strict, cookie: 1))
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: 100, at: now),
        .unavailable)
    }
  }

  func testPublicationHelpersWriteThroughTheLanesRegisteredSource() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var cpuSlots = Array(repeating: TimerSlot(), count: 4)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            guard var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage,
              identities: DeepTimerLaneIdentities(monotonicQueue: 1, bootQueue: 2, center: 3)!,
              wakesSystem: false),
              var queue = OneShotTimers(
                storage: cpuStorage, identity: 4, domain: .threadCpu,
                wakesSystem: false, clockBinding: .thread(55))
            else {
              XCTFail("composition refused valid storage")
              return
            }
            let source = try XCTUnwrap(lane.registerDeadlineSource(token: 4, domain: .monotonic))
            let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
            XCTAssertNotNil(
              queue.arm(
                deadline: 300, at: now.withCPUTime(thread: 100), tolerance: .strict,
                cookie: 1))
            XCTAssertTrue(
              deepPublishThreadCPUAccounting(
                lane: &lane, source: source, queue: queue, consumedCPUTime: 100, at: now))
            XCTAssertEqual(
              lane.nextDeadline(at: now),
              DeepNextDeadline(
                source: source, domain: .monotonic, windowEnd: 1_200,
                boot: 2_200, due: false))

            let wrongDomain = try XCTUnwrap(lane.registerDeadlineSource(token: 41, domain: .boot))
            XCTAssertFalse(
              deepPublishThreadCPUAccounting(
                lane: &lane, source: wrongDomain, queue: queue, consumedCPUTime: 100, at: now))
            XCTAssertFalse(
              deepPublishProcessCPUAccounting(
                lane: &lane, source: wrongDomain, queue: queue,
                sample: ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1),
                at: now))
            XCTAssertEqual(
              lane.nextDeadline(at: now),
              DeepNextDeadline(
                source: source, domain: .monotonic, windowEnd: 1_200,
                boot: 2_200, due: false))
          }
        }
      }
    }
  }

  func testThreadCPUAccountingPublicationReplansComparator() throws {
    try withLaneAndCPUQueue(domain: .threadCpu, binding: .thread(55)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: now.withCPUTime(thread: 100), tolerance: .strict, cookie: 1))
      var hardware = CPUAccountingFakeHardware()

      let result = deepPublishThreadCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardware)

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .armed(counter: 201, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 201)
    }
  }

  func testProcessCPUStoppedTransitionPublishesNoneAndDisarmsComparator() throws {
    try withLaneAndCPUQueue(domain: .processCpu, binding: .process(77)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 901, at: now.withCPUTime(process: 700), tolerance: .strict, cookie: 1))
      var hardware = CPUAccountingFakeHardware()

      let running = deepPublishProcessCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue,
        sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 2),
        at: now, clock: clock, hardware: &hardware)
      XCTAssertEqual(running.comparator, .armed(counter: 101, changed: true, uncertain: false))

      let stopped = deepPublishProcessCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue,
        sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 0),
        at: now, clock: clock, hardware: &hardware)

      XCTAssertTrue(stopped.mutation)
      XCTAssertEqual(stopped.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testCPUAccountingReplanRejectsWrongClockDomainWithoutTouchingHardware() throws {
    try withLaneAndCPUQueue(domain: .threadCpu, binding: .thread(55)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: now.withCPUTime(thread: 100), tolerance: .strict, cookie: 1))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 999, domain: .boot))
      var hardware = CPUAccountingFakeHardware()

      let result = deepPublishThreadCPUAccountingAndReplan(
        lane: &lane, source: wrong, queue: queue, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardware)

      XCTAssertFalse(result.mutation)
      XCTAssertNil(result.comparator)
      XCTAssertTrue(hardware.events.isEmpty)
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(lane.deadlineSourceDomain(source), .monotonic)
    }
  }

  func testCPUAccountingPublicationRequiresExactQueueIdentityEvidence() throws {
    try withLaneAndCPUQueue(domain: .threadCpu, binding: .thread(55)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: now.withCPUTime(thread: 100), tolerance: .strict, cookie: 1))
      let wrongToken = try XCTUnwrap(
        lane.registerDeadlineSource(token: 999, domain: .monotonic))
      var hardware = CPUAccountingFakeHardware()

      XCTAssertFalse(
        deepPublishThreadCPUAccounting(
          lane: &lane, source: wrongToken, queue: queue, consumedCPUTime: 100, at: now))
      XCTAssertFalse(
        deepPublishProcessCPUAccounting(
          lane: &lane, source: wrongToken, queue: queue,
          sample: ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1), at: now))
      let replan = deepPublishThreadCPUAccountingAndReplan(
        lane: &lane, source: wrongToken, queue: queue, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardware)
      let remote = deepPublishProcessCPUAccountingAndRemoteNeed(
        lane: &lane, source: wrongToken, queue: queue,
        sample: ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1),
        at: now, clock: clock, counter: 0)

      XCTAssertFalse(replan.mutation)
      XCTAssertNil(replan.comparator)
      XCTAssertFalse(remote.mutation)
      XCTAssertNil(remote.need)
      XCTAssertTrue(hardware.events.isEmpty)
      XCTAssertNil(lane.nextDeadline(at: now))
      XCTAssertEqual(lane.deadlineSourceDomain(source), .monotonic)
    }
  }

  func testUnavailableThreadCPUAccountingSurvivesComparatorReplanningAsUncertainty() throws {
    try withLaneAndCPUQueue(domain: .threadCpu, binding: .thread(55)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: now.withCPUTime(thread: 100), tolerance: .strict, cookie: 1))
      var hardware = CPUAccountingFakeHardware()

      let result = deepPublishThreadCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue, consumedCPUTime: nil,
        at: now, clock: clock, hardware: &hardware)

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .idle(cancelled: false, uncertain: true))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertNil(hardware.programmed)
    }
  }

  func testInterruptSafeThreadCPUAccountingMasksReadPublicationAndProgram() throws {
    try withLaneAndCPUQueue(domain: .threadCpu, binding: .thread(55)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 301, at: now.withCPUTime(thread: 100), tolerance: .strict, cookie: 1))
      let hardware = CPUAccountingFakeHardware()
      var hardwareReference = hardware

      let result = deepPublishThreadCPUAccountingAndReplanInterrupts(
        lane: &lane, source: source, queue: queue, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardwareReference,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { token in
          hardware.events.append("restore:\(token)")
        })

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(hardware.events, ["mask", "read", "program:201", "restore:77"])
    }
  }

  func testInterruptSafeProcessCPUAccountingMasksStoppedCancellation() throws {
    try withLaneAndCPUQueue(domain: .processCpu, binding: .process(77)) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        queue.arm(
          deadline: 901, at: now.withCPUTime(process: 700), tolerance: .strict, cookie: 1))
      let hardware = CPUAccountingFakeHardware()
      var hardwareReference = hardware
      _ = deepPublishProcessCPUAccountingAndReplan(
        lane: &lane, source: source, queue: queue,
        sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 2),
        at: now, clock: clock, hardware: &hardwareReference)
      hardware.events = []

      let result = deepPublishProcessCPUAccountingAndReplanInterrupts(
        lane: &lane, source: source, queue: queue,
        sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 0),
        at: now, clock: clock, hardware: &hardwareReference,
        mask: {
          hardware.events.append("mask")
          return 88
        },
        restore: { token in
          hardware.events.append("restore:\(token)")
        })

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertEqual(hardware.events, ["mask", "read", "cancel", "restore:88"])
    }
  }

  /// Scheduler accounting transitions are on the CPU hot path. At full queue
  /// scale one republication must remain a heap-root checkpoint read, one
  /// center heap repair and one exact comparator update, never a scan of the
  /// timers behind the queue.
  func testFullCPUQueueAccountingReplanBenchmark() throws {
    try withLaneAndCPUQueue(
      domain: .threadCpu, binding: .thread(55), capacity: 1_024
    ) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sampled = now.withCPUTime(thread: 100)
      for i in 0..<1_024 {
        XCTAssertNotNil(
          queue.arm(
            deadline: 500 + UInt64(i) * 3, at: sampled, tolerance: .strict,
            cookie: UInt64(i + 1)))
      }
      var hardware = CPUAccountingBenchmarkHardware()
      var generation = UInt64(0)
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &queue) { queuePointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          measure {
            for _ in 0..<128 {
              generation &+= 1
              let consumed = UInt64(100) + (generation & 1)
              let result = deepPublishThreadCPUAccountingAndReplan(
                lane: &lanePointer.pointee, source: source, queue: queuePointer.pointee,
                consumedCPUTime: consumed, at: now, clock: clock, hardware: &hardware)
              if case .armed(let counter, _, _)? = result.comparator {
                observed &+= counter
              }
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
      XCTAssertEqual(queue.count, 1_024)
    }
  }
}
