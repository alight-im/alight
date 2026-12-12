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
              let source = lane.registerDeadlineSource(token: 404, domain: .monotonic)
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
              let source = lane.registerDeadlineSource(token: 504, domain: .monotonic)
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
          let sourceKey = sourceLane.registerDeadlineSource(token: 604, domain: .monotonic),
          let destinationKey = destinationLane.registerDeadlineSource(token: 614, domain: .monotonic)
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

  private func withProcessMigrationComposition<Result>(
    capacity: Int = 4,
    _ body: (
      inout DeepTimerLane, inout DeepProcessCPUTimerQueue, DeepDeadlineKey,
      inout DeepTimerLane, inout DeepProcessCPUTimerQueue, DeepDeadlineKey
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
          monotonicQueue: 621, bootQueue: 622, center: 623),
          let destinationIDs = DeepTimerLaneIdentities(
            monotonicQueue: 631, bootQueue: 632, center: 633),
          var sourceLane = DeepTimerLane(
            monotonicStorage: timers(0), bootStorage: timers(1),
            centerStorage: centers(0), identities: sourceIDs, wakesSystem: false),
          var destinationLane = DeepTimerLane(
            monotonicStorage: timers(3), bootStorage: timers(4),
            centerStorage: centers(1), identities: destinationIDs, wakesSystem: false),
          var sourceQueue = DeepProcessCPUTimerQueue(
            storage: timers(2), identity: 624, process: 77),
          var destinationQueue = DeepProcessCPUTimerQueue(
            storage: timers(5), identity: 634, process: 77),
          let sourceKey = sourceLane.registerDeadlineSource(token: 624, domain: .monotonic),
          let destinationKey = destinationLane.registerDeadlineSource(token: 634, domain: .monotonic)
        else {
          XCTFail("ProcessCpu migration composition refused valid fixed storage")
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

  func testThreadMutationRejectsRegistrationIdentityMismatchBeforeMutation() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let timer = try XCTUnwrap(
        queue.arm(
          deadline: 301, consumedCPUTime: 100, at: now, tolerance: .strict, cookie: 1))
      let wrongToken = try XCTUnwrap(
        lane.registerDeadlineSource(token: 999, domain: .monotonic))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware

      let armed = queue.armAndReplan(
        into: &lane, key: wrongToken, deadline: 401, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardwareReference,
        tolerance: .strict, cookie: 2)
      let cancelled = queue.cancelAndRemoteNeed(
        into: &lane, key: wrongToken, timer, consumedCPUTime: 100,
        at: now, clock: clock, counter: 0)

      XCTAssertNil(armed.mutation)
      XCTAssertNil(armed.comparator)
      XCTAssertFalse(cancelled.mutation)
      XCTAssertNil(cancelled.need)
      XCTAssertEqual(queue.count, 1)
      XCTAssertTrue(hardware.events.isEmpty)
      XCTAssertNil(lane.nextDeadline(at: now))
      XCTAssertEqual(lane.deadlineSourceToken(source), queue.queueIdentity)
    }
  }

  func testProcessMutationRejectsRegistrationIdentityMismatchBeforeDrainOrMutation() throws {
    try withLaneAndProcessQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1)
      let timer = try XCTUnwrap(
        queue.arm(deadline: 301, sample: sample, at: now, tolerance: .strict, cookie: 1))
      let wrongToken = try XCTUnwrap(
        lane.registerDeadlineSource(token: 999, domain: .monotonic))
      var expirations = Array(
        repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false),
        count: 1)
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware

      XCTAssertFalse(
        queue.publishAccounting(
          into: &lane, key: wrongToken, sample: sample, at: now))
      let drained = expirations.withUnsafeMutableBufferPointer { output in
        queue.takeExpirationBatchAndPublish(
          into: &lane, key: wrongToken, sample: sample, at: now, output: output)
      }
      let cancelled = queue.cancelAndReplan(
        into: &lane, key: wrongToken, timer, sample: sample,
        at: now, clock: clock, hardware: &hardwareReference)

      XCTAssertNil(drained)
      XCTAssertFalse(cancelled.mutation)
      XCTAssertNil(cancelled.comparator)
      XCTAssertEqual(queue.count, 1)
      XCTAssertEqual(expirations[0].cookie, 0)
      XCTAssertTrue(hardware.events.isEmpty)
      XCTAssertNil(lane.nextDeadline(at: now))
      XCTAssertEqual(lane.deadlineSourceToken(source), queue.queueIdentity)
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

  func testThreadRemoteMigrationCarriesSourceAndDestinationKickEvidence() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now,
          tolerance: .interactive, slack: 10, cookie: 1))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 2))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      _ = sourceQueue.publishAccountingAndReplan(
        into: &sourceLane, key: sourceKey, consumedCPUTime: 0, at: now,
        clock: clock, hardware: &hardwareReference)
      XCTAssertEqual(hardware.programmed, 210)
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0, output: entries)

      XCTAssertEqual(
        migrated.batch, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.sourceNeed,
        DeepRemoteComparatorNeed(action: .none, uncertain: false))
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(action: .program(counter: 210), uncertain: false))
      XCTAssertEqual(entries[0].cookie, 1)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 1)
    }
  }

  /// Source-owner ThreadCpu migration uses the same accounting snapshot for
  /// both projections, retires the exported earliest retest from source
  /// hardware before returning and carries exact destination kick evidence.
  func testThreadSourceMigrationRepairsSourceAndCarriesDestinationKick() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let first = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now,
          tolerance: .interactive, slack: 10, cookie: 11))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 12))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      _ = sourceQueue.publishAccountingAndReplan(
        into: &sourceLane, key: sourceKey, consumedCPUTime: 0, at: now,
        clock: clock, hardware: &hardwareReference)
      XCTAssertEqual(hardware.programmed, 210)
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanSource(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0,
        hardware: &hardwareReference, output: entries)

      XCTAssertEqual(
        migrated.batch, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.comparator,
        .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(action: .program(counter: 210), uncertain: false))
      XCTAssertEqual(entries[0].source, first)
      XCTAssertEqual(hardware.programmed, 300)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 1)
    }
  }

  /// The interrupt-safe ThreadCpu source-owner form keeps validation,
  /// ownership transfer, republication, comparator repair and destination
  /// kick evidence inside one masked interval.
  func testThreadSourceMigrationInterruptFormCoversRepairAndKickEvidence() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 180, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 13))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 14))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanSourceInterrupts(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0,
        hardware: &hardwareReference, output: entries,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { ticket in
          hardware.events.append("restore:\(ticket)")
        })

      XCTAssertEqual(migrated.batch.moved, 1)
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(action: .program(counter: 180), uncertain: false))
      XCTAssertEqual(hardware.events, ["mask", "read", "program:300", "restore:77"])
    }
  }

  func testMigrationRejectsAWrongLaneDomainBeforeAnyExport() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 1))
      let wrong = try XCTUnwrap(destinationLane.registerDeadlineSource(token: 999, domain: .boot))
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let batch = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: wrong,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0, output: entries)

      XCTAssertEqual(
        batch.batch, DeepCPUTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertNil(batch.sourceNeed)
      XCTAssertNil(batch.destinationNeed)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 0)
    }
  }

  func testMigrationRejectsRegistrationTokenMismatchBeforeAnyExport() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 1))
      let wrongSource = try XCTUnwrap(
        sourceLane.registerDeadlineSource(token: 999, domain: .monotonic))
      let wrongDestination = try XCTUnwrap(
        destinationLane.registerDeadlineSource(token: 999, domain: .monotonic))
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let sourceMismatch = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: wrongSource,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0, output: entries)
      let destinationMismatch = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: wrongDestination,
        consumedCPUTime: 0, at: now, clock: clock, counter: 0, output: entries)

      for result in [sourceMismatch, destinationMismatch] {
        XCTAssertEqual(
          result.batch, DeepCPUTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
        XCTAssertNil(result.sourceNeed)
        XCTAssertNil(result.destinationNeed)
      }
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 0)
    }
  }

  /// Source-owner ProcessCpu migration carries the same aggregate-consumption
  /// and active-consumer sample through both projections while repairing only
  /// source hardware and returning foreign destination kick evidence.
  func testProcessSourceMigrationRepairsSourceAndCarriesDestinationKick() throws {
    try withProcessMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 0, activeConsumers: 1)
      let first = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, sample: sample, at: now,
          tolerance: .interactive, slack: 10, cookie: 21))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, sample: sample, at: now, tolerance: .strict, cookie: 22))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      _ = sourceQueue.publishAccountingAndReplan(
        into: &sourceLane, key: sourceKey, sample: sample, at: now,
        clock: clock, hardware: &hardwareReference)
      XCTAssertEqual(hardware.programmed, 210)
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanSource(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock, counter: 0,
        hardware: &hardwareReference, output: entries)

      XCTAssertEqual(
        migrated.batch, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.comparator,
        .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(action: .program(counter: 210), uncertain: false))
      XCTAssertEqual(entries[0].source, first)
      XCTAssertEqual(hardware.programmed, 300)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 1)
    }
  }

  func testProcessMigrationRequiresQueueRegistrationIdentityAndMovesExactOwnership() throws {
    try withProcessMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 200, activeConsumers: 2)
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 500, sample: sample, at: now, tolerance: .strict, cookie: 1))
      let wrongSource = try XCTUnwrap(
        sourceLane.registerDeadlineSource(token: 999, domain: .monotonic))
      let wrongDestination = try XCTUnwrap(
        destinationLane.registerDeadlineSource(token: 999, domain: .monotonic))
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let sourceMismatch = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: wrongSource,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock, counter: 0, output: entries)
      let destinationMismatch = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: wrongDestination,
        sample: sample, at: now, clock: clock, counter: 0, output: entries)
      XCTAssertEqual(
        sourceMismatch.batch, DeepCPUTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertEqual(
        destinationMismatch.batch, DeepCPUTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 0)

      let migrated = destinationQueue.migrateTimersAndRemoteNeed(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock, counter: 0, output: entries)

      XCTAssertEqual(
        migrated.batch, DeepCPUTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
      XCTAssertNotNil(migrated.sourceNeed)
      XCTAssertNotNil(migrated.destinationNeed)
      XCTAssertEqual(entries[0].cookie, 1)
      XCTAssertEqual(sourceQueue.count, 0)
      XCTAssertEqual(destinationQueue.count, 1)
    }
  }

  /// Destination-owner ProcessCpu migration moves exact ownership and
  /// reprograms the destination CPU's comparator to the migrated earliest
  /// window before returning.
  func testProcessDestinationMigrationRepairsDestinationComparator() throws {
    try withProcessMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 0, activeConsumers: 1)
      let first = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 200, sample: sample, at: now,
          tolerance: .interactive, slack: 10, cookie: 31))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, sample: sample, at: now, tolerance: .strict, cookie: 32))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplan(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock,
        hardware: &hardwareReference, output: entries)

      XCTAssertEqual(
        migrated.mutation, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.comparator,
        .armed(counter: 210, changed: true, uncertain: false))
      XCTAssertEqual(entries[0].source, first)
      XCTAssertEqual(entries[0].cookie, 31)
      XCTAssertEqual(hardware.programmed, 210)
      XCTAssertEqual(sourceQueue.count, 1)
      XCTAssertEqual(destinationQueue.count, 1)
    }
  }

  /// The interrupt-safe ProcessCpu source-owner form keeps validation,
  /// ownership transfer, republication, comparator repair and destination
  /// kick evidence inside one masked interval.
  func testProcessSourceMigrationInterruptFormCoversRepairAndKickEvidence() throws {
    try withProcessMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 0, activeConsumers: 1)
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 180, sample: sample, at: now, tolerance: .strict, cookie: 33))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, sample: sample, at: now, tolerance: .strict, cookie: 34))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanSourceInterrupts(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock, counter: 0,
        hardware: &hardwareReference, output: entries,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { ticket in
          hardware.events.append("restore:\(ticket)")
        })

      XCTAssertEqual(migrated.batch.moved, 1)
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(action: .program(counter: 180), uncertain: false))
      XCTAssertEqual(hardware.events, ["mask", "read", "program:300", "restore:77"])
    }
  }

  /// The interrupt-safe ThreadCpu destination-owner form masks validation,
  /// ownership transfer, both republications and the destination comparator
  /// program as one interval.
  func testThreadDestinationMigrationInterruptFormCoversRepair() throws {
    try withThreadMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 180, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 41))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, consumedCPUTime: 0, at: now, tolerance: .strict, cookie: 42))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanInterrupts(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: 0, at: now, clock: clock,
        hardware: &hardwareReference, output: entries,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { ticket in
          hardware.events.append("restore:\(ticket)")
        })

      XCTAssertEqual(
        migrated.mutation, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(hardware.events, ["mask", "read", "program:180", "restore:77"])
    }
  }

  /// The interrupt-safe ProcessCpu destination-owner form masks validation,
  /// ownership transfer, both republications and the destination comparator
  /// program as one interval.
  func testProcessDestinationMigrationInterruptFormCoversRepair() throws {
    try withProcessMigrationComposition {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let sample = ProcessCPUAccountingSample(nanoseconds: 0, activeConsumers: 1)
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 180, sample: sample, at: now, tolerance: .strict, cookie: 43))
      _ = try XCTUnwrap(
        sourceQueue.arm(
          deadline: 300, sample: sample, at: now, tolerance: .strict, cookie: 44))
      let hardware = CPUTimerQueueHardware()
      var hardwareReference = hardware
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = destinationQueue.migrateTimersAndReplanInterrupts(
        from: &sourceQueue, sourceLane: &sourceLane, sourceKey: sourceKey,
        into: &destinationLane, key: destinationKey,
        sample: sample, at: now, clock: clock,
        hardware: &hardwareReference, output: entries,
        mask: {
          hardware.events.append("mask")
          return 77
        },
        restore: { ticket in
          hardware.events.append("restore:\(ticket)")
        })

      XCTAssertEqual(
        migrated.mutation, DeepCPUTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(hardware.events, ["mask", "read", "program:180", "restore:77"])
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

  func testThreadRemoteMutationCarriesExactKickEvidence() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))

      let armed = queue.armAndRemoteNeed(
        into: &lane, key: source, deadline: 301, consumedCPUTime: 100,
        at: now, clock: clock, counter: 0, tolerance: .strict, cookie: 9)
      let timer = try XCTUnwrap(armed.mutation)
      let armNeed = try XCTUnwrap(armed.need)
      XCTAssertEqual(
        armNeed, DeepRemoteComparatorNeed(action: .program(counter: 201), uncertain: false))
      XCTAssertTrue(armNeed.requiresKick)

      var hardware = CPUTimerQueueHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 201, changed: true, uncertain: false))

      let rearmed = queue.rearmAndRemoteNeed(
        into: &lane, key: source, timer, deadline: 201, consumedCPUTime: 100,
        at: now, clock: clock, counter: 0, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(
        rearmed.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 101, programmed: 201), uncertain: false))

      let cancelled = queue.cancelAndRemoteNeed(
        into: &lane, key: source, timer, consumedCPUTime: 100,
        at: now, clock: clock, counter: 0)
      XCTAssertTrue(cancelled.mutation)
      XCTAssertEqual(
        cancelled.need, DeepRemoteComparatorNeed(action: .none, uncertain: false))
      XCTAssertEqual(queue.count, 0)
    }
  }

  func testThreadRemoteMutationRejectsAWrongLaneDomainBeforeMutation() throws {
    try withLaneAndThreadQueue { lane, queue, source in
      _ = source
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 999, domain: .boot))

      let result = queue.armAndRemoteNeed(
        into: &lane, key: wrong, deadline: 301, consumedCPUTime: 100,
        at: now, clock: clock, counter: 0, tolerance: .strict, cookie: 9)

      XCTAssertNil(result.mutation)
      XCTAssertNil(result.need)
      XCTAssertEqual(queue.count, 0)
      XCTAssertNil(lane.nextDeadline(at: now))
    }
  }

  func testProcessRemoteMutationUsesTheCoherentConsumerSample() throws {
    try withLaneAndProcessQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 1_000))
      let running = ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 4)

      let armed = queue.armAndRemoteNeed(
        into: &lane, key: source, deadline: 901, sample: running,
        at: now, clock: clock, counter: 1_000, tolerance: .strict, cookie: 7)

      XCTAssertNotNil(armed.mutation)
      XCTAssertEqual(
        armed.need,
        DeepRemoteComparatorNeed(action: .program(counter: 1_051), uncertain: false))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: source, domain: .monotonic, windowEnd: 1_051, boot: 1_051, due: false))
    }
  }

  func testProcessRemoteCancellationPublishesMissingEvidenceAsUncertainty() throws {
    try withLaneAndProcessQueue { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 1_000))
      let running = ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 4)
      let first = try XCTUnwrap(
        queue.arm(
          deadline: 901, sample: running, at: now, tolerance: .strict, cookie: 1))
      _ = try XCTUnwrap(
        queue.arm(
          deadline: 1_200, sample: running, at: now, tolerance: .strict, cookie: 2))

      let cancelled = queue.cancelAndRemoteNeed(
        into: &lane, key: source, first, sample: nil,
        at: now, clock: clock, counter: 1_000)

      XCTAssertTrue(cancelled.mutation)
      let need = try XCTUnwrap(cancelled.need)
      XCTAssertTrue(need.uncertain)
      XCTAssertTrue(need.requiresKick)
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(queue.count, 1)
    }
  }

  /// Foreign-CPU arm/cancel is a timer hot path. With the queue otherwise
  /// full, each round must cost only the one heap mutation, root publication
  /// and center/comparator-belief inspection — never a scan of the timers
  /// behind the queue.
  func testFullThreadCPUQueueRemoteMutationBenchmark() throws {
    try withLaneAndThreadQueue(capacity: 1_024) { lane, queue, source in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      for i in 0..<1_023 {
        XCTAssertNotNil(
          queue.arm(
            deadline: 500 + UInt64(i) * 3, consumedCPUTime: 100,
            at: now, tolerance: .strict, cookie: UInt64(i + 1)))
      }
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &queue) { queuePointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          measure {
            for _ in 0..<128 {
              let armed = queuePointer.pointee.armAndRemoteNeed(
                into: &lanePointer.pointee, key: source, deadline: 10_000,
                consumedCPUTime: 100, at: now, clock: clock, counter: 0,
                tolerance: .strict, cookie: 9_999)
              guard let key = armed.mutation, let need = armed.need else { continue }
              observed &+= need.requiresKick ? 1 : 0
              let cancelled = queuePointer.pointee.cancelAndRemoteNeed(
                into: &lanePointer.pointee, key: source, key,
                consumedCPUTime: 100, at: now, clock: clock, counter: 0)
              observed &+= cancelled.mutation ? 1 : 0
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
      XCTAssertEqual(queue.count, 1_023)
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

  /// Foreign-CPU migration carries the same bulk ownership cost as local
  /// migration plus two center publications and root/belief samples. The
  /// round-trip benchmark proves that evidence remains part of the migrated
  /// batch rather than becoming a scan over unrelated lane state.
  func testThreadCPUQueueRemoteMigrationBenchmark() throws {
    try withThreadMigrationComposition(capacity: 1_024) {
      sourceLane, sourceQueue, sourceKey, destinationLane, destinationQueue, destinationKey in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let now = try XCTUnwrap(clock.read(counter: 0))
      for i in 0..<1_024 {
        XCTAssertNotNil(
          sourceQueue.arm(
            deadline: 500 + UInt64(i) * 3, consumedCPUTime: 100,
            at: now, tolerance: .strict, cookie: UInt64(i + 1)))
      }
      let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: 1_024)
      defer { entries.deallocate() }
      withUnsafeMutablePointer(to: &sourceLane) { sourceLanePointer in
        withUnsafeMutablePointer(to: &destinationLane) { destinationLanePointer in
          withUnsafeMutablePointer(to: &sourceQueue) { sourcePointer in
            withUnsafeMutablePointer(to: &destinationQueue) { destinationPointer in
              measure {
                let forward = unsafe destinationPointer.pointee.migrateTimersAndRemoteNeed(
                  from: &sourcePointer.pointee,
                  sourceLane: &sourceLanePointer.pointee, sourceKey: sourceKey,
                  into: &destinationLanePointer.pointee, key: destinationKey,
                  consumedCPUTime: 100, at: now, clock: clock, counter: 0,
                  output: entries)
                let backward = unsafe sourcePointer.pointee.migrateTimersAndRemoteNeed(
                  from: &destinationPointer.pointee,
                  sourceLane: &destinationLanePointer.pointee, sourceKey: destinationKey,
                  into: &sourceLanePointer.pointee, key: sourceKey,
                  consumedCPUTime: 100, at: now, clock: clock, counter: 0,
                  output: entries)
                XCTAssertEqual(forward.batch.moved, 1_024)
                XCTAssertEqual(backward.batch.moved, 1_024)
              }
            }
          }
        }
      }
      XCTAssertEqual(sourceQueue.count, 1_024)
      XCTAssertEqual(destinationQueue.count, 0)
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
