import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep
import XCTest

private struct CompositionHardware: DeepDeadlineTimerHardware {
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

final class DeepTimerCompositionTests: XCTestCase {
  private func withLane<Result>(
    centerSlots count: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: count)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 41, bootQueue: 42, center: 43),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  /// Two pinned lane fixtures with production-shaped distinct identities.
  /// The arrays remain borrowed for exactly the lifetime of `body`, as the
  /// lane contract requires; no lane or backing storage escapes it.
  private func withMigrationLanes<Result>(
    _ body: (inout DeepTimerLane, inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var sourceMonotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var sourceBootSlots = Array(repeating: TimerSlot(), count: 4)
    var sourceCenterSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationMonotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var destinationBootSlots = Array(repeating: TimerSlot(), count: 4)
    var destinationCenterSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try sourceMonotonicSlots.withUnsafeMutableBufferPointer { sourceMonotonic in
      try sourceBootSlots.withUnsafeMutableBufferPointer { sourceBoot in
        try sourceCenterSlots.withUnsafeMutableBufferPointer { sourceCenter in
          try destinationMonotonicSlots.withUnsafeMutableBufferPointer { destinationMonotonic in
            try destinationBootSlots.withUnsafeMutableBufferPointer { destinationBoot in
              try destinationCenterSlots.withUnsafeMutableBufferPointer { destinationCenter in
                guard let sourceIdentities = DeepTimerLaneIdentities(
                  monotonicQueue: 4, bootQueue: 5, center: 6),
                  let destinationIdentities = DeepTimerLaneIdentities(
                    monotonicQueue: 8, bootQueue: 9, center: 10),
                  var sourceLane = DeepTimerLane(
                    monotonicStorage: sourceMonotonic, bootStorage: sourceBoot,
                    centerStorage: sourceCenter, identities: sourceIdentities,
                    wakesSystem: false),
                  var destinationLane = DeepTimerLane(
                    monotonicStorage: destinationMonotonic, bootStorage: destinationBoot,
                    centerStorage: destinationCenter, identities: destinationIdentities,
                    wakesSystem: false)
                else {
                  XCTFail("migration lanes refused valid fixed storage")
                  throw XCTSkip("migration lane construction failed")
                }
                return try body(&sourceLane, &destinationLane)
              }
            }
          }
        }
      }
    }
  }

  /// Two exact processor sleep queues whose construction identities are the
  /// nonzero scheduler namespace for CPUs zero and one.
  private func withSchedulerSleepQueues<Result>(
    _ body: (inout OneShotTimers, inout OneShotTimers) throws -> Result
  ) throws -> Result {
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    return try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        guard var sourceQueue = unsafe OneShotTimers(
          storage: sourceStorage, identity: 1, domain: .monotonic, wakesSystem: false),
          var destinationQueue = unsafe OneShotTimers(
            storage: destinationStorage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("scheduler sleep queues refused valid fixed storage")
          throw XCTSkip("scheduler sleep queue construction failed")
        }
        return try body(&sourceQueue, &destinationQueue)
      }
    }
  }

  func testPublicationKeepsTheSchedulerWindowInItsOwnMonotonicSource() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(80)))
      let result = programKernelSchedulerWake(
        lane: &lane, source: scheduler, schedulerWake: .atMonotonic(150),
        clock: clock, hardware: &hardware)

      XCTAssertEqual(result, .programmed(80))
      XCTAssertEqual(hardware.programmed, 80)
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: timerObjects, domain: .boot, windowEnd: 80, boot: 80, due: false))
    }
  }

  func testUnprovenSchedulerEvidenceForbidsDeepIdleEvenBehindAConcreteProgram() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(1_000)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .unavailable,
          clock: clock, hardware: &hardware),
        .programmed(0))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(hardware.programmed, 1_000)

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .none,
          clock: clock, hardware: &hardware),
        .programmed(1_000))
      XCTAssertFalse(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(hardware.programmed, 1_000)
    }
  }

  func testWithdrawingEveryWindowDisarmsTheComparator() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(120),
          clock: clock, hardware: &hardware),
        .programmed(120))
      XCTAssertEqual(hardware.programmed, 120)
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .none,
          clock: clock, hardware: &hardware),
        .programmed(nil))
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(hardware.cancels, 1)
    }
  }

  func testWrongSourceDomainAndHardwareRefusalDoNotPretendToProgram() throws {
    try withLane { lane in
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .boot))
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: wrong, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .refused)
      XCTAssertNil(hardware.programmed)

      hardware.refuses = true
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .refused)
      XCTAssertNil(hardware.programmed)
    }
  }

  func testSplitInterruptRoutesTheDueSchedulerRootAndFinishesWithOneProgram() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, token: 7))
      let later = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      XCTAssertEqual(lane.deadlineSourceDomain(scheduler), .monotonic)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(later, publication: .windowEnd(500)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))
      XCTAssertEqual(hardware.programmed, 100)
      _ = try XCTUnwrap(
        lane.arm(
          on: .monotonic, deadline: 110, clock: clock, counter: 0,
          tolerance: .strict, cookie: 44))
      hardware.counter = 120

      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let begin = try XCTUnwrap(output.withUnsafeMutableBufferPointer { buffer in
        beginKernelSchedulerComparatorInterrupt(
          lane: &lane, schedulerSource: scheduler, clock: clock,
          hardware: &hardware, into: buffer)
      })

      XCTAssertTrue(begin.schedulerWorkDue)
      XCTAssertEqual(begin.batch.deadline?.source, scheduler)
      XCTAssertEqual(begin.batch.drained, 1)
      XCTAssertEqual(output[0].expiration.cookie, 44)

      let programsBeforeOwnerDrain = hardware.programs
      XCTAssertTrue(
        publishKernelSchedulerWake(lane: &lane, source: scheduler, schedulerWake: .none))
      XCTAssertEqual(hardware.programs, programsBeforeOwnerDrain)
      let end = finishKernelSchedulerComparatorInterrupt(
        lane: &lane, clock: clock, hardware: &hardware)

      XCTAssertEqual(end.update, .armed(counter: 500, changed: true, uncertain: false))
      XCTAssertEqual(end.wake, .programmed(500))
      XCTAssertEqual(hardware.programs, programsBeforeOwnerDrain + 1)
      XCTAssertEqual(hardware.programmed, 500)
    }
  }

  /// The publication-only result carries the same center-derived idle
  /// evidence as a normal program while leaving the comparator untouched for
  /// the split interrupt's single finish write.
  func testPublicationResultReportsCenterWakeWithoutProgramming() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, token: 7))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 20)
      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(90)))

      let result = try XCTUnwrap(
        publishKernelSchedulerWakeResult(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(120),
          clock: clock, counter: hardware.counter))

      XCTAssertEqual(result, .programmed(90))
      XCTAssertEqual(hardware.programs, 0)
      XCTAssertNil(hardware.programmed)
      let now = try XCTUnwrap(clock.read(counter: hardware.counter))
      XCTAssertEqual(lane.nextDeadline(at: now)?.source, timerObjects)
    }
  }

  func testSplitInterruptDoesNotScanBehindAnotherOwnersDueRoot() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, token: 7))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 250)

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(100)))
      XCTAssertTrue(
        publishKernelSchedulerWake(lane: &lane, source: scheduler, schedulerWake: .atMonotonic(200)))
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let begin = try XCTUnwrap(output.withUnsafeMutableBufferPointer { buffer in
        beginKernelSchedulerComparatorInterrupt(
          lane: &lane, schedulerSource: scheduler, clock: clock,
          hardware: &hardware, into: buffer)
      })

      XCTAssertFalse(begin.schedulerWorkDue)
      XCTAssertEqual(begin.batch.deadline?.source, timerObjects)
      let end = finishKernelSchedulerComparatorInterrupt(
        lane: &lane, clock: clock, hardware: &hardware)
      XCTAssertEqual(end.update, .fireNow)
      XCTAssertEqual(end.wake, .programmed(250))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testSplitInterruptRefusesARegistrationThatIsNotTheSchedulerSource() throws {
    try withLane { lane in
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)

      XCTAssertNil(output.withUnsafeMutableBufferPointer { buffer in
        beginKernelSchedulerComparatorInterrupt(
          lane: &lane, schedulerSource: wrong, clock: clock,
          hardware: &hardware, into: buffer)
      })
      XCTAssertEqual(lane.timerCount, 0)
      XCTAssertNil(hardware.programmed)
    }
  }

  func testIdentityBindingRequiresTheExactSchedulerTokenAndLiveRegistration() throws {
    try withLane { lane in
      XCTAssertNil(kernelSchedulerDeepDeadlineToken(on: -1))
      XCTAssertNil(kernelSchedulerSleepQueueIdentity(on: -1))
      XCTAssertEqual(kernelSchedulerSleepQueueIdentity(on: 0), 1)
      XCTAssertNil(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: -1))

      let wrongToken = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      XCTAssertNil(KernelSchedulerDeepDeadlineBinding(cpu: 0, key: wrongToken, lane: lane))

      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      XCTAssertEqual(binding.token, (UInt64(1) << 63) | 1)
      XCTAssertTrue(binding.isValid(in: lane))
      XCTAssertNil(KernelSchedulerDeepDeadlineBinding(cpu: 1, key: binding.key, lane: lane))

      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(120),
          clock: clock, hardware: &hardware),
        .programmed(120))
      XCTAssertEqual(hardware.programmed, 120)

      XCTAssertTrue(withdrawKernelSchedulerDeadlineSource(lane: &lane, binding: binding))
      XCTAssertFalse(binding.isValid(in: lane))
      XCTAssertFalse(withdrawKernelSchedulerDeadlineSource(lane: &lane, binding: binding))
      XCTAssertFalse(
        publishKernelSchedulerWake(lane: &lane, binding: binding, schedulerWake: .atMonotonic(200)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(200),
          clock: clock, hardware: &hardware),
        .refused)
      XCTAssertEqual(hardware.programmed, 120)
    }
  }

  /// Sleep-queue ownership is the generic typed system-clock evidence: the
  /// exact queue projection registration is live, its token is the nonzero
  /// construction identity and the queue has the same Monotonic meaning and
  /// no system-wake capability. The namespaced execution source is not part
  /// of that key/queue equality proof.
  func testSleepQueueOwnershipRequiresExactTypedIdentityEvidence() throws {
    try withLane { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))
      let sources = KernelSchedulerDeepDeadlineSources(
        execution: execution, sleepTimer: sleepTimer)
      var exactSlots = Array(repeating: TimerSlot(), count: 2)
      exactSlots.withUnsafeMutableBufferPointer { storage in
        guard let exact = unsafe OneShotTimers(
          storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact queue construction refused")
          return
        }
        XCTAssertTrue(sources.ownsSleepQueue(exact, in: lane))
      }

      var wrongIdentitySlots = Array(repeating: TimerSlot(), count: 2)
      wrongIdentitySlots.withUnsafeMutableBufferPointer { storage in
        guard let wrongIdentity = unsafe OneShotTimers(
          storage: storage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("wrong-identity queue construction refused")
          return
        }
        XCTAssertFalse(sources.ownsSleepQueue(wrongIdentity, in: lane))
      }

      var wrongClockSlots = Array(repeating: TimerSlot(), count: 2)
      wrongClockSlots.withUnsafeMutableBufferPointer { storage in
        guard let wrongClock = unsafe OneShotTimers(
          storage: storage, identity: 1, domain: .boot, wakesSystem: false)
        else {
          XCTFail("wrong-clock queue construction refused")
          return
        }
        XCTAssertFalse(sources.ownsSleepQueue(wrongClock, in: lane))
      }

      var wakeCapableSlots = Array(repeating: TimerSlot(), count: 2)
      wakeCapableSlots.withUnsafeMutableBufferPointer { storage in
        guard let wakeCapable = unsafe OneShotTimers(
          storage: storage, identity: 1, domain: .monotonic, wakesSystem: true)
        else {
          XCTFail("wake-capable queue construction refused")
          return
        }
        XCTAssertFalse(sources.ownsSleepQueue(wakeCapable, in: lane))
      }

      var exactSlotsAfterWithdrawal = Array(repeating: TimerSlot(), count: 2)
      exactSlotsAfterWithdrawal.withUnsafeMutableBufferPointer { storage in
        guard let exact = unsafe OneShotTimers(
          storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("post-withdrawal queue construction refused")
          return
        }
        XCTAssertTrue(lane.unregisterDeadlineSource(sleepTimer.key))
        XCTAssertFalse(sources.ownsSleepQueue(exact, in: lane))
      }
    }
  }

  /// The production deep composition publishes execution and sleep evidence
  /// under independent registrations. The sleep registration is the exact
  /// typed system-clock source whose token is the queue construction
  /// identity; the execution registration remains the namespaced scheduler
  /// identity. One comparator program still represents their earliest root.
  func testSplitSourcesPublishExactExecutionAndSleepProjections() throws {
    try withLane { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))
      let sources = KernelSchedulerDeepDeadlineSources(
        execution: execution, sleepTimer: sleepTimer)
      XCTAssertTrue(sources.isValid(in: lane))
      XCTAssertEqual(
        lane.deadlineSourceToken(sleepTimer.key), kernelSchedulerSleepQueueIdentity(on: 0))
      XCTAssertEqual(execution.token, (UInt64(1) << 63) | 1)

      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      let wake = KernelSchedulerWakeSources(
        execution: .atMonotonic(150), sleepTimers: .atMonotonic(100))
      XCTAssertEqual(wake.combined, .atMonotonic(100))
      XCTAssertEqual(
        programKernelSchedulerWakeSources(
          lane: &lane, sources: sources, schedulerWake: wake,
          clock: clock, hardware: &hardware),
        .programmed(100))
      XCTAssertEqual(hardware.programmed, 100)
      var now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(lane.nextDeadline(at: now)?.source, sleepTimer.key)

      XCTAssertEqual(
        programKernelSchedulerWakeSources(
          lane: &lane, sources: sources,
          schedulerWake: KernelSchedulerWakeSources(
            execution: .atMonotonic(150), sleepTimers: .none),
          clock: clock, hardware: &hardware),
        .programmed(150))
      now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(lane.nextDeadline(at: now)?.source, execution.key)

      var exactSlots = Array(repeating: TimerSlot(), count: 2)
      exactSlots.withUnsafeMutableBufferPointer { storage in
        guard let exact = unsafe OneShotTimers(
          storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact queue construction refused")
          return
        }
        XCTAssertTrue(sources.ownsSleepQueue(exact, in: lane))
      }
    }
  }

  /// A due exact sleep-queue projection is scheduler-routed work even though
  /// it is no longer hidden inside the namespaced execution projection.
  func testSplitInterruptRoutesTheDueSleepTimerRoot() throws {
    try withLane { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))
      let sources = KernelSchedulerDeepDeadlineSources(
        execution: execution, sleepTimer: sleepTimer)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 120)
      XCTAssertTrue(
        publishKernelSchedulerWakeSources(
          lane: &lane, sources: sources,
          schedulerWake: KernelSchedulerWakeSources(
            execution: .none, sleepTimers: .atMonotonic(100))))
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)

      let begin = try XCTUnwrap(output.withUnsafeMutableBufferPointer { buffer in
        beginKernelSchedulerComparatorInterrupt(
          lane: &lane, sources: sources, clock: clock,
          hardware: &hardware, into: buffer)
      })

      XCTAssertTrue(begin.schedulerWorkDue)
      XCTAssertEqual(begin.batch.deadline?.source, sleepTimer.key)
    }
  }

  /// The scheduler migration helper is the one policy shared by hosted and
  /// target compositions. When execution is already on the destination lane
  /// owner, movement, projection publication and comparator repair are all
  /// complete before remote evidence is formed; otherwise the stale pre-move
  /// comparator belief would look like needed owner work and, worse, an
  /// interrupt could consume the moved projection before hardware was exact.
  func testSleepMigrationOnDestinationOwnerRepairsComparatorBeforeReturning() throws {
    try withMigrationLanes { sourceLane, destinationLane in
      let sourceRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &sourceLane, cpu: 0))
      let destinationRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &destinationLane, cpu: 1))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      try withSchedulerSleepQueues { sourceQueue, destinationQueue in
        let now = try XCTUnwrap(clock.read(counter: 0))
        let key = try XCTUnwrap(sourceQueue.arm(
          deadline: now.monotonic + 200, at: now, tolerance: .strict, cookie: 91))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let remote = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
          from: 0, to: 1,
          sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
          sourceLane: &sourceLane, destinationLane: &destinationLane,
          sourceKey: sourceRegistration.key, destinationKey: destinationRegistration.key,
          executingCPU: 1, clock: clock, counter: 0,
          hardware: &hardware, output: entries)

        XCTAssertEqual(
          remote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(sourceQueue.count, 0)
        XCTAssertEqual(destinationQueue.count, 1)
        XCTAssertEqual(entries[0].cookie, 91)
        XCTAssertEqual(hardware.programmed, 200)
        XCTAssertEqual(destinationLane.programmedComparator, 200)
        XCTAssertNotNil(remote.sourceNeed)
        XCTAssertEqual(remote.destinationNeed?.action, DeepRemoteComparatorAction.none)
        XCTAssertEqual(remote.destinationNeed?.uncertain, false)
        XCTAssertEqual(remote.destinationNeed?.requiresKick, false)
      }
    }
  }

  /// A migration not executing on the destination owner must publish the
  /// moved projection but must never write that owner's architectural
  /// comparator. The exact post-move evidence is the interrupt owed to the
  /// owner; without it the earlier migrated deadline could sleep behind a
  /// stale compare.
  func testSleepMigrationAwayFromDestinationOwnerNeverWritesForeignHardware() throws {
    try withMigrationLanes { sourceLane, destinationLane in
      let sourceRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &sourceLane, cpu: 0))
      let destinationRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &destinationLane, cpu: 1))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      try withSchedulerSleepQueues { sourceQueue, destinationQueue in
        let now = try XCTUnwrap(clock.read(counter: 0))
        let key = try XCTUnwrap(sourceQueue.arm(
          deadline: now.monotonic + 200, at: now, tolerance: .strict, cookie: 92))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let remote = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
          from: 0, to: 1,
          sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
          sourceLane: &sourceLane, destinationLane: &destinationLane,
          sourceKey: sourceRegistration.key, destinationKey: destinationRegistration.key,
          executingCPU: 2, clock: clock, counter: 0,
          hardware: &hardware, output: entries)

        XCTAssertEqual(
          remote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(hardware.programs, 0)
        XCTAssertNil(hardware.programmed)
        XCTAssertNil(sourceLane.programmedComparator)
        XCTAssertNil(destinationLane.programmedComparator)
        XCTAssertEqual(
          remote.destinationNeed?.action, .program(counter: 200))
        XCTAssertEqual(remote.destinationNeed?.requiresKick, true)
      }
    }
  }

  /// A migration executing on the source owner must repair that owner's
  /// comparator before returning. Exporting the earliest sleep deadline
  /// otherwise leaves the source hardware programmed for ownership the queue
  /// no longer has. The destination is still foreign hardware: it receives
  /// exact kick evidence rather than a write from the source CPU.
  func testSleepMigrationOnSourceOwnerRepairsComparatorBeforeReturning() throws {
    try withMigrationLanes { sourceLane, destinationLane in
      let sourceRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &sourceLane, cpu: 0))
      let destinationRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &destinationLane, cpu: 1))
      let independent = try XCTUnwrap(
        sourceLane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertTrue(sourceLane.publishDeadlineSource(independent, publication: .windowEnd(400)))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      try withSchedulerSleepQueues { sourceQueue, destinationQueue in
        let now = try XCTUnwrap(clock.read(counter: 0))
        let key = try XCTUnwrap(sourceQueue.arm(
          deadline: now.monotonic + 200, at: now, tolerance: .strict, cookie: 94))
        _ = sourceLane.publishDeadlineSourceAndReplan(
          sourceRegistration.key,
          publication: deepSystemClockQueuePublication(
            queue: sourceQueue, domain: .monotonic, clock: clock, counter: 0),
          clock: clock, hardware: &hardware)
        XCTAssertEqual(hardware.programmed, 200)
        hardware.programs = 0
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let remote = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
          from: 0, to: 1,
          sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
          sourceLane: &sourceLane, destinationLane: &destinationLane,
          sourceKey: sourceRegistration.key, destinationKey: destinationRegistration.key,
          executingCPU: 0, clock: clock, counter: 0,
          hardware: &hardware, output: entries)

        XCTAssertEqual(
          remote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(sourceQueue.count, 0)
        XCTAssertEqual(destinationQueue.count, 1)
        XCTAssertEqual(entries[0].cookie, 94)
        XCTAssertEqual(hardware.programs, 1)
        XCTAssertEqual(hardware.programmed, 400)
        XCTAssertEqual(sourceLane.programmedComparator, 400)
        XCTAssertNil(destinationLane.programmedComparator)
        XCTAssertEqual(remote.sourceNeed?.action, DeepRemoteComparatorAction.none)
        XCTAssertEqual(remote.sourceNeed?.requiresKick, false)
        XCTAssertEqual(remote.destinationNeed?.action, .program(counter: 200))
        XCTAssertEqual(remote.destinationNeed?.requiresKick, true)
      }
    }
  }

  /// Source-owner refusal is nondestructive too, but the serialized access
  /// still repairs source hardware from the unchanged center. Plan
  /// construction failure must not skip that proof merely because no timer
  /// ownership could move.
  func testSleepMigrationRefusalOnSourceOwnerStillRepairsUnchangedCenter() throws {
    try withMigrationLanes { sourceLane, destinationLane in
      let sourceRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &sourceLane, cpu: 0))
      let destinationRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &destinationLane, cpu: 1))
      let independent = try XCTUnwrap(
        sourceLane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertTrue(sourceLane.publishDeadlineSource(independent, publication: .windowEnd(400)))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      try withSchedulerSleepQueues { sourceQueue, destinationQueue in
        let now = try XCTUnwrap(clock.read(counter: 0))
        let key = try XCTUnwrap(sourceQueue.arm(
          deadline: now.monotonic + 200, at: now, tolerance: .strict, cookie: 95))
        XCTAssertTrue(sourceLane.publishDeadlineSource(
          sourceRegistration.key,
          publication: deepSystemClockQueuePublication(
            queue: sourceQueue, domain: .monotonic, clock: clock, counter: 0)))
        sourceLane.noteComparatorHardwareLost()
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let remote = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
          from: 0, to: 1,
          sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
          sourceLane: &sourceLane, destinationLane: &destinationLane,
          sourceKey: sourceRegistration.key, destinationKey: nil,
          executingCPU: 0, clock: clock, counter: 0,
          hardware: &hardware, output: entries)

        XCTAssertTrue(remote.batch.refused)
        XCTAssertEqual(remote.batch.moved, 0)
        XCTAssertEqual(remote.batch.remaining, 1)
        XCTAssertNil(remote.sourceNeed)
        XCTAssertNil(remote.destinationNeed)
        XCTAssertEqual(hardware.programmed, 200)
        XCTAssertEqual(sourceLane.programmedComparator, 200)
        XCTAssertEqual(sourceQueue.count, 1)
        XCTAssertEqual(destinationQueue.count, 0)
        XCTAssertEqual(destinationLane.deadlineSourceDomain(destinationRegistration.key), .monotonic)
      }
    }
  }

  /// Refusal is nondestructive, but the destination owner's serialized access
  /// is still a chance to repair hardware from the unchanged center. The
  /// helper therefore applies the same destination-owner comparator contract
  /// to plan-construction refusal instead of returning before the lane can
  /// prove that its compare is exact.
  func testSleepMigrationRefusalOnDestinationOwnerStillRepairsUnchangedCenter() throws {
    try withMigrationLanes { sourceLane, destinationLane in
      let sourceRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &sourceLane, cpu: 0))
      let destinationRegistration = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &destinationLane, cpu: 1))
      let independent = try XCTUnwrap(
        destinationLane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertTrue(
        destinationLane.publishDeadlineSource(independent, publication: .windowEnd(300)))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      try withSchedulerSleepQueues { sourceQueue, destinationQueue in
        let now = try XCTUnwrap(clock.read(counter: 0))
        let key = try XCTUnwrap(sourceQueue.arm(
          deadline: now.monotonic + 200, at: now, tolerance: .strict, cookie: 93))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        // A missing destination key cannot form an ownership plan. This is
        // deliberately below the migration plan's own validation: even this
        // earliest refusal must close the owner-local hardware window.
        let remote = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
          from: 0, to: 1,
          sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
          sourceLane: &sourceLane, destinationLane: &destinationLane,
          sourceKey: sourceRegistration.key, destinationKey: nil,
          executingCPU: 1, clock: clock, counter: 0,
          hardware: &hardware, output: entries)

        XCTAssertTrue(remote.batch.refused)
        XCTAssertEqual(remote.batch.moved, 0)
        XCTAssertEqual(remote.batch.remaining, 1)
        XCTAssertNil(remote.sourceNeed)
        XCTAssertNil(remote.destinationNeed)
        XCTAssertEqual(hardware.programmed, 300)
        XCTAssertEqual(destinationLane.programmedComparator, 300)
        XCTAssertEqual(sourceQueue.count, 1)
        XCTAssertEqual(destinationQueue.count, 0)
        XCTAssertEqual(destinationLane.deadlineSourceDomain(destinationRegistration.key), .monotonic)
      }
    }
  }

  func testRemoteSchedulerPublicationCarriesExactOwnerKickEvidence() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(500),
          clock: clock, hardware: &hardware),
        .programmed(500))
      XCTAssertEqual(hardware.programmed, 500)
      let programs = hardware.programs

      let remote = publishKernelSchedulerWakeAndRemoteNeed(
        lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
        clock: clock, counter: 0)

      XCTAssertTrue(remote.mutation)
      XCTAssertEqual(
        remote.need?.action, .reprogramEarlier(counter: 100, programmed: 500))
      XCTAssertEqual(remote.need?.uncertain, false)
      XCTAssertEqual(remote.need?.requiresKick, true)
      XCTAssertEqual(hardware.programs, programs)
      XCTAssertEqual(hardware.programmed, 500)

      XCTAssertTrue(withdrawKernelSchedulerDeadlineSource(lane: &lane, binding: binding))
      let dead = publishKernelSchedulerWakeAndRemoteNeed(
        lane: &lane, binding: binding, schedulerWake: .atMonotonic(50),
        clock: clock, counter: 0)
      XCTAssertFalse(dead.mutation)
      XCTAssertNil(dead.need)
    }
  }

  func testSchedulerWithdrawalRepairsTheOwningComparatorBeforeReturning() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(300)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))
      XCTAssertEqual(hardware.programmed, 100)

      let withdrawn = withdrawKernelSchedulerDeadlineSourceAndReplan(
        lane: &lane, binding: binding, clock: clock, hardware: &hardware)

      XCTAssertTrue(withdrawn.mutation)
      XCTAssertEqual(withdrawn.comparator, .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 300)
      XCTAssertFalse(binding.isValid(in: lane))

      let repeated = withdrawKernelSchedulerDeadlineSourceAndReplan(
        lane: &lane, binding: binding, clock: clock, hardware: &hardware)
      XCTAssertFalse(repeated.mutation)
      XCTAssertNil(repeated.comparator)
      XCTAssertEqual(hardware.programmed, 300)
    }
  }

  func testRemoteSchedulerWithdrawalIsQuietWhenRemovalCannotMakeWakeEarlier() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(300)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))

      let remote = withdrawKernelSchedulerDeadlineSourceAndRemoteNeed(
        lane: &lane, binding: binding, clock: clock, counter: 0)

      XCTAssertTrue(remote.mutation)
      XCTAssertEqual(remote.need?.action, DeepRemoteComparatorAction.none)
      XCTAssertEqual(remote.need?.uncertain, false)
      XCTAssertEqual(remote.need?.requiresKick, false)
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertFalse(binding.isValid(in: lane))

      let repeated = withdrawKernelSchedulerDeadlineSourceAndRemoteNeed(
        lane: &lane, binding: binding, clock: clock, counter: 0)
      XCTAssertFalse(repeated.mutation)
      XCTAssertNil(repeated.need)

      XCTAssertEqual(lane.programmedComparator, 100)
      XCTAssertNil(restoreKernelSchedulerDeadlineSourceAfterHardwareLoss(lane: &lane, cpu: -1))
      XCTAssertEqual(lane.programmedComparator, 100)
      let restored = try XCTUnwrap(
        restoreKernelSchedulerDeadlineSourceAfterHardwareLoss(lane: &lane, cpu: 0))
      XCTAssertNil(lane.programmedComparator)
      XCTAssertEqual(restored.cpu, 0)
      XCTAssertTrue(restored.isValid(in: lane))
    }
  }

  func testEvacuationEvidenceGatesOwningSchedulerWithdrawal() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))
      var evacuation = KernelSchedulerEvacuation()
      evacuation.remainingThreads = 1

      let occupied = withdrawEvacuatedKernelSchedulerDeadlineSourceAndReplan(
        lane: &lane, binding: binding, evacuation: evacuation,
        clock: clock, hardware: &hardware)
      XCTAssertFalse(occupied.mutation)
      XCTAssertNil(occupied.comparator)
      XCTAssertTrue(binding.isValid(in: lane))
      XCTAssertEqual(hardware.programmed, 100)

      evacuation.remainingThreads = 0
      evacuation.scanIncomplete = true
      XCTAssertFalse(kernelSchedulerEvacuationEmptiedProcessor(evacuation))
      let partialScan = withdrawEvacuatedKernelSchedulerDeadlineSourceAndReplan(
        lane: &lane, binding: binding, evacuation: evacuation,
        clock: clock, hardware: &hardware)
      XCTAssertFalse(partialScan.mutation)
      XCTAssertTrue(binding.isValid(in: lane))

      evacuation.scanIncomplete = false
      XCTAssertTrue(kernelSchedulerEvacuationEmptiedProcessor(evacuation))
      let empty = withdrawEvacuatedKernelSchedulerDeadlineSourceAndReplan(
        lane: &lane, binding: binding, evacuation: evacuation,
        clock: clock, hardware: &hardware)
      XCTAssertTrue(empty.mutation)
      XCTAssertEqual(empty.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
      XCTAssertFalse(binding.isValid(in: lane))
    }
  }

  func testEvacuationEvidenceGatesRemoteSchedulerWithdrawal() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))
      var evacuation = KernelSchedulerEvacuation()
      evacuation.remainingTimers = 1

      let occupied = withdrawEvacuatedKernelSchedulerDeadlineSourceAndRemoteNeed(
        lane: &lane, binding: binding, evacuation: evacuation, clock: clock, counter: 0)
      XCTAssertFalse(occupied.mutation)
      XCTAssertNil(occupied.need)
      XCTAssertTrue(binding.isValid(in: lane))
      XCTAssertEqual(hardware.programmed, 100)

      evacuation.remainingTimers = 0
      let empty = withdrawEvacuatedKernelSchedulerDeadlineSourceAndRemoteNeed(
        lane: &lane, binding: binding, evacuation: evacuation, clock: clock, counter: 0)
      XCTAssertTrue(empty.mutation)
      XCTAssertEqual(empty.need?.action, DeepRemoteComparatorAction.none)
      XCTAssertEqual(empty.need?.requiresKick, false)
      XCTAssertFalse(binding.isValid(in: lane))
    }
  }

  func testInterruptSafeSchedulerWithdrawalRestoresTheTicketAfterReplanning() throws {
    try withLane { lane in
      let binding = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, binding: binding, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .programmed(100))
      var maskCalls = 0
      var restored = [UInt64]()

      let withdrawn = withdrawKernelSchedulerDeadlineSourceAndReplanInterrupts(
        lane: &lane, binding: binding, clock: clock, hardware: &hardware,
        mask: {
          maskCalls += 1
          return 0x5a
        },
        restore: { restored.append($0) })

      XCTAssertTrue(withdrawn.mutation)
      XCTAssertEqual(withdrawn.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(maskCalls, 1)
      XCTAssertEqual(restored, [0x5a])
    }
  }

  /// Publish the scheduler's one coalesced source beside a full fixed center.
  /// The operation repairs indexed heaps only; it never scans timer-object or
  /// thread queues, so the measurement is a function of the fixed center
  /// capacity rather than system thread count.
  func testDeepPublicationBenchmarkBesideCenterSources() throws {
    try withLane(centerSlots: 64) { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      for token in UInt64(100)..<UInt64(160) {
        let domain: DeepDeadlineDomain = token & 1 == 0 ? .monotonic : .boot
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: token, domain: domain))
        XCTAssertTrue(
          lane.publishDeadlineSource(source, publication: .windowEnd(10_000 + token)))
      }

      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for iteration in UInt64(0)..<UInt64(1_024) {
            XCTAssertEqual(
              programKernelSchedulerWake(
                lane: &lanePointer.pointee, source: scheduler,
                schedulerWake: .atMonotonic(20_000 + iteration), clock: clock,
                hardware: &hardware),
              .programmed(10_100))
          }
        }
      }
    }
  }

  /// Restoration after comparator loss is a pair transaction. Foreign
  /// withdrawal cannot write the outgoing owner's comparator, so the lane can
  /// still believe in a compare that power loss may have erased. Replacement
  /// must discard that belief and hand hotplug both positive identities: the
  /// execution source and the exact sleep-queue projection. Returning either
  /// one alone would leave migration ownership unproven.
  func testSchedulerRestorationReplacesBothSourcesAndDiscardsLostComparator() throws {
    try withLane(centerSlots: 6) { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))
      let sources = try XCTUnwrap(KernelSchedulerDeepDeadlineSources(
        cpu: 0, executionKey: execution.key, sleepTimerKey: sleepTimer.key, lane: lane))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWakeSources(
          lane: &lane, sources: sources,
          schedulerWake: KernelSchedulerWakeSources(
            execution: .atMonotonic(100), sleepTimers: .none),
          clock: clock, hardware: &hardware),
        .programmed(100))
      XCTAssertEqual(lane.programmedComparator, 100)

      let withdrawal = withdrawKernelSchedulerDeadlineSourcesAndRemoteNeed(
        lane: &lane, sources: sources, clock: clock, counter: 0)
      XCTAssertTrue(withdrawal.mutation)
      XCTAssertFalse(sources.isValid(in: lane))
      XCTAssertEqual(lane.programmedComparator, 100)

      let restored = try XCTUnwrap(
        restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
          lane: &lane, cpu: 0,
          executionKey: execution.key, sleepTimerKey: sleepTimer.key))
      XCTAssertNil(lane.programmedComparator)
      XCTAssertNotEqual(restored.execution.key, execution.key)
      XCTAssertNotEqual(restored.sleepTimer.key, sleepTimer.key)
      XCTAssertTrue(restored.isValid(in: lane))
      XCTAssertEqual(restored.execution.cpu, 0)
      XCTAssertEqual(
        lane.deadlineSourceToken(restored.sleepTimer.key),
        kernelSchedulerSleepQueueIdentity(on: 0))
    }
  }

  /// A live pair can be reused only because restoration is positive
  /// hardware-loss evidence in its own right. Reuse must still discard the
  /// compare word the lane believed before the power transition; otherwise a
  /// disorderly offline/online sequence could trust hardware state that no
  /// longer exists.
  func testSchedulerRestorationReusesLivePairAndDiscardsComparator() throws {
    try withLane(centerSlots: 6) { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))
      let sources = try XCTUnwrap(KernelSchedulerDeepDeadlineSources(
        cpu: 0, executionKey: execution.key, sleepTimerKey: sleepTimer.key, lane: lane))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      XCTAssertEqual(
        programKernelSchedulerWakeSources(
          lane: &lane, sources: sources,
          schedulerWake: KernelSchedulerWakeSources(
            execution: .atMonotonic(100), sleepTimers: .none),
          clock: clock, hardware: &hardware),
        .programmed(100))
      XCTAssertEqual(lane.programmedComparator, 100)

      let restored = try XCTUnwrap(
        restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
          lane: &lane, cpu: 0,
          executionKey: execution.key, sleepTimerKey: sleepTimer.key))

      XCTAssertEqual(restored, sources)
      XCTAssertNil(lane.programmedComparator)
      XCTAssertEqual(hardware.programmed, 100)
    }
  }

  /// Restoration never repairs conflicting center evidence by duplication.
  /// A half-live pair, a missing stored half and a live foreign-token key all
  /// refuse the transaction while the surviving live registration remains the
  /// only projection of its kind.
  func testSchedulerRestorationRefusesConflictingStoredEvidence() throws {
    try withLane(centerSlots: 8) { lane in
      let execution = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, cpu: 0))
      let sleepTimer = try XCTUnwrap(
        registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: 0))

      XCTAssertNil(
        restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
          lane: &lane, cpu: 0,
          executionKey: nil, sleepTimerKey: sleepTimer.key))

      let foreign = try XCTUnwrap(lane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertNil(
        restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
          lane: &lane, cpu: 0,
          executionKey: foreign, sleepTimerKey: sleepTimer.key))
      XCTAssertEqual(lane.deadlineSourceToken(execution.key), kernelSchedulerDeepDeadlineToken(on: 0))

      XCTAssertTrue(lane.unregisterDeadlineSource(sleepTimer.key))
      XCTAssertNil(
        restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
          lane: &lane, cpu: 0,
          executionKey: execution.key, sleepTimerKey: sleepTimer.key))
      XCTAssertEqual(lane.deadlineSourceToken(execution.key), kernelSchedulerDeepDeadlineToken(on: 0))
    }
  }

  /// A lane with room for only the execution half cannot keep that half when
  /// the sleep registration fails. The rollback is exact ownership evidence:
  /// the one free external center slot is available to a later unrelated
  /// source rather than leaked as a duplicate scheduler projection.
  func testSchedulerRestorationRollsBackExecutionWhenSleepRegistrationFails() throws {
    try withLane(centerSlots: 3) { lane in
      XCTAssertNil(restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(lane: &lane, cpu: 0))
      let independent = try XCTUnwrap(
        lane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertEqual(lane.deadlineSourceDomain(independent), .monotonic)
      XCTAssertNil(lane.registerDeadlineSource(token: 100, domain: .monotonic))
    }
  }

  /// Service due work beside a full fixed center. Routing reads the center
  /// root and each pass handles one bounded batch; neither operation walks
  /// the timer tables behind the registered subsystem sources.
  func testSplitInterruptBenchmarkBesideCenterSources() throws {
    try withLane(centerSlots: 64) { lane in
      let scheduler = try XCTUnwrap(registerKernelSchedulerDeadlineSource(lane: &lane, token: 7))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 20_000)
      for token in UInt64(100)..<UInt64(160) {
        let domain: DeepDeadlineDomain = token & 1 == 0 ? .monotonic : .boot
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: token, domain: domain))
        XCTAssertTrue(
          lane.publishDeadlineSource(source, publication: .windowEnd(10_000 + token)))
      }
      XCTAssertTrue(
        publishKernelSchedulerWake(lane: &lane, source: scheduler, schedulerWake: .atMonotonic(5_000)))
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)

      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for _ in 0..<256 {
            output.withUnsafeMutableBufferPointer { buffer in
              guard
                let begin = beginKernelSchedulerComparatorInterrupt(
                  lane: &lanePointer.pointee, schedulerSource: scheduler, clock: clock,
                  hardware: &hardware, into: buffer)
              else {
                XCTFail("the live scheduler registration refused interrupt routing")
                return
              }
              if begin.schedulerWorkDue {
                XCTAssertTrue(
                  publishKernelSchedulerWake(
                    lane: &lanePointer.pointee, source: scheduler, schedulerWake: .none))
              }
              XCTAssertEqual(
                finishKernelSchedulerComparatorInterrupt(
                  lane: &lanePointer.pointee, clock: clock, hardware: &hardware).update,
                .fireNow)
              XCTAssertTrue(
                publishKernelSchedulerWake(
                  lane: &lanePointer.pointee, source: scheduler, schedulerWake: .atMonotonic(5_000)))
            }
          }
        }
      }
    }
  }
}
