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
