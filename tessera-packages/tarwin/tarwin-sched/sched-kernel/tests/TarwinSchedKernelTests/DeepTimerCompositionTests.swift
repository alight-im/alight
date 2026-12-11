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
