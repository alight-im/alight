import TarwinTime
import TarwinTimeDeep
import XCTest

private final class CPUTimerQueueHardware: DeepDeadlineTimerHardware {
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

final class DeepCPUTimerQueueTests: XCTestCase {
  private func withLaneAndThreadQueue<Result>(
    capacity: Int = 8,
    _ body: (inout DeepTimerLane, inout DeepThreadCPUTimerQueue, DeepDeadlineKey) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 6)
    var cpuSlots = Array(repeating: TimerSlot(), count: capacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            guard let identities = DeepTimerLaneIdentities(
              monotonicQueue: 401, bootQueue: 402, center: 403),
              var lane = DeepTimerLane(
                monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                centerStorage: centerStorage, identities: identities, wakesSystem: false),
              var queue = DeepThreadCPUTimerQueue(
                storage: cpuStorage, identity: 404, thread: 55),
              let source = lane.registerDeadlineSource(token: 405, domain: .monotonic)
            else {
              XCTFail("ThreadCpu composition refused valid fixed storage")
              throw XCTSkip("composition construction failed")
            }
            return try body(&lane, &queue, source)
          }
        }
      }
    }
  }

  private func withLaneAndProcessQueue<Result>(
    capacity: Int = 8,
    _ body: (inout DeepTimerLane, inout DeepProcessCPUTimerQueue, DeepDeadlineKey) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 6)
    var cpuSlots = Array(repeating: TimerSlot(), count: capacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            guard let identities = DeepTimerLaneIdentities(
              monotonicQueue: 501, bootQueue: 502, center: 503),
              var lane = DeepTimerLane(
                monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                centerStorage: centerStorage, identities: identities, wakesSystem: false),
              var queue = DeepProcessCPUTimerQueue(
                storage: cpuStorage, identity: 504, process: 77),
              let source = lane.registerDeadlineSource(token: 505, domain: .monotonic)
            else {
              XCTFail("ProcessCpu composition refused valid fixed storage")
              throw XCTSkip("composition construction failed")
            }
            return try body(&lane, &queue, source)
          }
        }
      }
    }
  }

  private func withThreadMigrationComposition<Result>(
    capacity: Int = 4,
    _ body: (
      inout DeepTimerLane, inout DeepThreadCPUTimerQueue, DeepDeadlineKey,
      inout DeepTimerLane, inout DeepThreadCPUTimerQueue, DeepDeadlineKey
    ) throws -> Result
  ) throws -> Result {
    var timerSlots = Array(repeating: TimerSlot(), count: capacity * 6)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try timerSlots.withUnsafeMutableBufferPointer { allTimers in
      try centerSlots.withUnsafeMutableBufferPointer { allCenters in
        guard let timerBase = allTimers.baseAddress, let centerBase = allCenters.baseAddress else {
          XCTFail("fixed storage allocation failed")
          throw XCTSkip("fixed storage allocation failed")
        }
        func timers(_ region: Int) -> UnsafeMutableBufferPointer<TimerSlot> {
          UnsafeMutableBufferPointer(start: timerBase + region * capacity, count: capacity)
        }
        func centers(_ region: Int) -> UnsafeMutableBufferPointer<DeepDeadlineSlot> {
          UnsafeMutableBufferPointer(start: centerBase + region * 4, count: 4)
        }
        guard let sourceIDs = DeepTimerLaneIdentities(
          monotonicQueue: 601, bootQueue: 602, center: 603),
          let destinationIDs = DeepTimerLaneIdentities(
            monotonicQueue: 611, bootQueue: 612, center: 613),
          var sourceLane = DeepTimerLane(
            monotonicStorage: timers(0), bootStorage: timers(1),
            centerStorage: centers(0), identities: sourceIDs, wakesSystem: false),
          var destinationLane = DeepTimerLane(
            monotonicStorage: timers(3), bootStorage: timers(4),
            centerStorage: centers(1), identities: destinationIDs, wakesSystem: false),
          var sourceQueue = DeepThreadCPUTimerQueue(
            storage: timers(2), identity: 604, thread: 55),
          var destinationQueue = DeepThreadCPUTimerQueue(
            storage: timers(5), identity: 614, thread: 55),
          let sourceKey = sourceLane.registerDeadlineSource(token: 605, domain: .monotonic),
          let destinationKey = destinationLane.registerDeadlineSource(token: 615, domain: .monotonic)
        else {
          XCTFail("ThreadCpu migration composition refused valid fixed storage")
          throw XCTSkip("migration composition construction failed")
        }
        return try body(
          &sourceLane, &sourceQueue, sourceKey,
          &destinationLane, &destinationQueue, destinationKey)
      }
    }
  }

  func testConstructionRequiresTheMeasuredClockIdentity() throws {
    var slots = Array(repeating: TimerSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      XCTAssertTrue(DeepThreadCPUTimerQueue(storage: storage, identity: 1, thread: 0) == nil)
      XCTAssertTrue(DeepProcessCPUTimerQueue(storage: storage, identity: 1, process: 0) == nil)
    }
  }

  func testThreadArmPublicationAndComparatorUseTheCPUCheckpoint() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware

      let armed = queue.armAndReplan(
        into: &lane, key: source, deadline: 301, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardwareReference,
        tolerance: .strict, cookie: 9)

      XCTAssertNotNil(armed.mutation)
      XCTAssertEqual(armed.comparator, .armed(counter: 201, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 201)
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: source, domain: .monotonic, windowEnd: 201, boot: 201, due: false))
    }
  }

  func testWrongLaneDomainFailsBeforeMutationOrHardwareAccess() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 999, domain: .boot))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware

      let result = queue.armAndReplan(
        into: &lane, key: wrong, deadline: 301, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardwareReference,
        tolerance: .strict, cookie: 9)

      XCTAssertNil(result.mutation)
      XCTAssertNil(result.comparator)
      XCTAssertEqual(queue.count, 0)
      XCTAssertTrue(hardware.events.isEmpty)
      XCTAssertEqual(lane.deadlineSourceDomain(source), .monotonic)
    }
  }

  func testEmptyThreadDrainStillRepublishesThePreemptionDelay() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let start = try XCTUnwrap(clock.read(counter: 0))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      _ = try XCTUnwrap(
        queue.arm(
          deadline: 100, consumedCPUTime: 0, at: start, tolerance: .strict, cookie: 1))
      _ = queue.publishAccountingAndReplan(
        into: &lane, key: source, consumedCPUTime: 0, at: start,
        clock: clock, hardware: &hardwareReference)
      XCTAssertEqual(hardware.programmed, 100)

      hardware.counter = 80
      hardware.programmed = 100
      let later = try XCTUnwrap(clock.read(counter: 80))
      var expirations = Array(
        repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false),
        count: 1)
      let result = expirations.withUnsafeMutableBufferPointer { output in
        queue.takeExpirationBatchAndReplan(
          into: &lane, key: source, consumedCPUTime: 50, at: later,
          clock: clock, hardware: &hardwareReference, output: output)
      }

      XCTAssertEqual(result.mutation, 0)
      XCTAssertEqual(result.comparator, .armed(counter: 130, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 130)
      XCTAssertEqual(queue.count, 1)
    }
  }

  func testMissingThreadAccountingSurvivesAsUncertaintyWithoutDroppingTheTimer() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      _ = try XCTUnwrap(
        queue.arm(
          deadline: 301, consumedCPUTime: 100, at: now, tolerance: .strict, cookie: 1))

      let result = queue.publishAccountingAndReplan(
        into: &lane, key: source, consumedCPUTime: nil, at: now,
        clock: clock, hardware: &hardwareReference)

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .idle(cancelled: false, uncertain: true))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(queue.count, 1)
    }
  }

  func testProcessConversionDividesByConsumersAndStoppedSampleDrainsCrossedDeadline() throws {
    try withLaneAndProcessQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let hardware = CPUTimerQueueHardware()
      hardware.counter = 1_000
      var hardwareReference = hardware
      let now = try XCTUnwrap(clock.read(counter: 1_000))
      let running = ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 4)

      let armed = queue.armAndReplan(
        into: &lane, key: source, deadline: 901, sample: running,
        at: now, clock: clock, hardware: &hardwareReference,
        tolerance: .strict, cookie: 7)

      XCTAssertNotNil(armed.mutation)
      XCTAssertEqual(armed.comparator, .armed(counter: 1_051, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 1_051)

      let stopped = ProcessCPUAccountingSample(nanoseconds: 920, activeConsumers: 0)
      var expirations = Array(
        repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false),
        count: 2)
      let drained = expirations.withUnsafeMutableBufferPointer { output in
        queue.takeExpirationBatchAndReplan(
          into: &lane, key: source, sample: stopped, at: now,
          clock: clock, hardware: &hardwareReference, output: output)
      }

      XCTAssertEqual(drained.mutation, 1)
      XCTAssertEqual(expirations[0].cookie, 7)
      XCTAssertEqual(expirations[0].expirations, 1)
      XCTAssertEqual(expirations[0].firedAt, 920)
      XCTAssertEqual(queue.count, 0)
      XCTAssertEqual(drained.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testThreadMigrationPreservesArmingPhaseWindowAndKeyEvidence() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
      let first = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now, tolerance: .interactive,
          slack: 10, cookie: 1))
      let second = try XCTUnwrap(
        sourceQueue.armPeriodic(
          first: 300, period: 50, consumedCPUTime: 0, at: now,
          tolerance: .strict, cookie: 2))
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrationHardware = CPUTimerQueueHardware()
      var migrationHardwareReference = migrationHardware
      let batch = destinationQueue.migrateTimersAndReplan(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now,
        clock: try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0)),
        hardware: &migrationHardwareReference, output: entries)

      XCTAssertEqual(batch.mutation, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(entries[0].cookie, 1)
      XCTAssertEqual(entries[0].source, first)
      XCTAssertNotEqual(entries[0].destination, first)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 1)
      XCTAssertEqual(
        destinationQueue.publication(consumedCPUTime: 0, at: now), .windowEnd(210))

      let rest = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { rest.deallocate() }
      let completed = destinationQueue.migrateTimers(from: &sourceQueue, into: rest)
      XCTAssertEqual(completed, DeepCPUTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
      XCTAssertEqual(rest[0].cookie, 2)
      XCTAssertEqual(rest[0].source, second)

      var expirations = Array(
        repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false),
        count: 3)
      let drained = expirations.withUnsafeMutableBufferPointer { output in
        destinationQueue.takeExpirationBatch(
          consumedCPUTime: 350, at: now, into: output)
      }
      XCTAssertEqual(drained, 2)
      XCTAssertEqual(expirations[0].cookie, 1)
      XCTAssertEqual(expirations[0].firedAt, 350)
      XCTAssertFalse(expirations[0].more)
      XCTAssertEqual(expirations[1].cookie, 2)
      XCTAssertEqual(expirations[1].expirations, 2)
      XCTAssertTrue(expirations[1].more)
    }
  }

  func testMigrationRejectsAWrongLaneDomainBeforeAnyExport() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 1))
      let wrong = try XCTUnwrap(destinationLane.registerDeadlineSource(token: 999, domain: .boot))
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let batch = destinationQueue.migrateTimersAndPublish(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: wrong,
        consumedCPUTime: 0, at: now, output: entries)

      XCTAssertEqual(batch, DeepCPUTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 0)
    }
  }

  func testInterruptSafeArmMasksMutationPublicationAndProgram() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware

      let result = queue.armAndReplanInterrupts(
        into: &lane, key: source, deadline: 301, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardwareReference,
        tolerance: .strict, cookie: 9,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { token in
          hardware.events.append("restore:\(token)")
        })

      XCTAssertNotNil(result.mutation)
      XCTAssertEqual(hardware.events, ["mask", "read", "program:201", "restore:77"])
    }
  }

  /// A full queue's accounting republication must stay root lookup plus heap
  /// repair, never a scan of the timers behind the queue.
  func testFullThreadCPUQueueAccountingReplanBenchmark() throws {
    try withLaneAndThreadQueue(capacity: 1_024) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      for i in 0..<1_024 {
        XCTAssertNotNil(
          queue.arm(
            deadline: 500 + UInt64(i) * 3, consumedCPUTime: 100,
            at: now, tolerance: .strict, cookie: UInt64(i + 1)))
      }
      var hardware = CPUTimerQueueHardware()
      var generation = UInt64(0)
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &queue) { queuePointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          measure {
            for _ in 0..<128 {
              generation &+= 1
              let consumed = UInt64(100) + (generation & 1)
              let result = queuePointer.pointee.publishAccountingAndReplan(
                into: &lanePointer.pointee, key: source,
                consumedCPUTime: consumed, at: now,
                clock: clock, hardware: &hardware)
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

  /// CPU-offline migration is a bulk ownership operation: each measured
  /// round moves a full queue across and back, so scaling is the heap removal
  /// and insertion of the timers actually moved, never a scan of unrelated
  /// queue state.
  func testThreadCPUQueueRoundTripMigrationBenchmark() throws {
    try withThreadMigrationComposition(capacity: 1_024) {
      _, sourceQueue, _, _, destinationQueue, _ in
      let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
      for i in 0..<1_024 {
        XCTAssertNotNil(
          sourceQueue.arm(
            deadline: 500 + UInt64(i) * 3, consumedCPUTime: 100,
            at: now, tolerance: .strict, cookie: UInt64(i + 1)))
      }
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1_024)
      defer { entries.deallocate() }
      withUnsafeMutablePointer(to: &sourceQueue) { sourcePointer in
        withUnsafeMutablePointer(to: &destinationQueue) { destinationPointer in
          measure {
            let forward = unsafe destinationPointer.pointee.migrateTimers(
              from: &sourcePointer.pointee, into: entries)
            let backward = unsafe sourcePointer.pointee.migrateTimers(
              from: &destinationPointer.pointee, into: entries)
            XCTAssertEqual(forward.moved, 1_024)
            XCTAssertEqual(backward.moved, 1_024)
          }
        }
      }
      XCTAssertEqual(sourceQueue.count, 1_024)
      XCTAssertEqual(destinationQueue.count, 0)
    }
  }
}
