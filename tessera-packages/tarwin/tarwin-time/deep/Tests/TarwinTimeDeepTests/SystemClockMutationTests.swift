import TarwinTime
import TarwinTimeDeep
import XCTest

private final class SystemClockMutationInterruptRecorder {
  var events: [String] = []
  let ticket: UInt64 = 91

  func mask() -> UInt64 {
    events.append("mask")
    return ticket
  }

  func restore(_ ticket: UInt64) {
    events.append("restore(\(ticket))")
  }
}

private struct SystemClockMutationHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var programs = 0
  var recorder: SystemClockMutationInterruptRecorder?

  mutating func readCounter() -> UInt64 {
    counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programs += 1
    recorder?.events.append("program(\(counter))")
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    recorder?.events.append("cancel")
    programmed = nil
  }
}

/// One lane, one external system-clock queue and its positive projection
/// binding in fixed test storage. The class box is only a lifetime owner; all
/// mutation goes through the typed binding under test.
private final class SystemClockMutationTargetBox {
  var lane: DeepTimerLane
  var queue: OneShotTimers
  let binding: DeepSystemClockRefreshBinding

  init?(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>,
    queueStorage: UnsafeMutableBufferPointer<TimerSlot>,
    laneIdentities: DeepTimerLaneIdentities,
    queueIdentity: UInt64, domain: DeepDeadlineDomain, token: UInt64,
    queueDomain: TimerDomain? = nil
  ) {
    guard var boundLane = unsafe DeepTimerLane(
      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
      centerStorage: centerStorage, identities: laneIdentities, wakesSystem: true),
      let key = boundLane.registerDeadlineSource(token: token, domain: domain),
      let boundQueue = unsafe OneShotTimers(
        storage: queueStorage, identity: queueIdentity,
        domain: queueDomain ?? (domain == .boot ? .boot : .monotonic), wakesSystem: true),
      let boundBinding = DeepSystemClockRefreshBinding(
        domain: domain, key: key, queueIdentity: queueIdentity)
    else { return nil }
    lane = consume boundLane
    queue = consume boundQueue
    binding = boundBinding
  }
}

private func withSystemClockMutationTarget<Result>(
  queueIdentity: UInt64 = 404, domain: DeepDeadlineDomain = .monotonic,
  token: UInt64? = nil, queueDomain: TimerDomain? = nil,
  queueSlotsCount: Int = 8,
  _ body: (SystemClockMutationTargetBox) throws -> Result
) throws -> Result {
  var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
  var bootSlots = Array(repeating: TimerSlot(), count: 8)
  var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
  var queueSlots = Array(repeating: TimerSlot(), count: queueSlotsCount)
  return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
    try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
      try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
        try queueSlots.withUnsafeMutableBufferPointer { queueStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 101, bootQueue: 202, center: 303)
          else {
            XCTFail("lane identities refused")
            throw XCTSkip("composition construction failed")
          }
          let box = try XCTUnwrap(SystemClockMutationTargetBox(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, queueStorage: queueStorage,
            laneIdentities: identities,
            queueIdentity: queueIdentity, domain: domain, token: token ?? queueIdentity,
            queueDomain: queueDomain))
          return try body(box)
        }
      }
    }
  }
}

final class DeepSystemClockMutationTests: XCTestCase {
  private func clock() throws -> SystemClocks {
    try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
  }

  /// A one-shot arm mutates the external queue, publishes the exact center
  /// window and programs the owning CPU's comparator before returning. A
  /// later timer does not rewrite an already adequate program, while
  /// cancelling the earliest timer repairs both center and compare to the
  /// next exact deadline in the same operation.
  func testArmAndCancelRepairProjectionAndComparatorBeforeReturning() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()

      let first = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 200,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 11)
      XCTAssertNotNil(first.mutation)
      XCTAssertEqual(first.comparator, .armed(counter: 200, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 200)
      XCTAssertEqual(hardware.programs, 1)

      let second = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 300,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 12)
      XCTAssertNotNil(second.mutation)
      XCTAssertEqual(second.comparator, .armed(counter: 200, changed: false, uncertain: false))
      XCTAssertEqual(hardware.programs, 1)

      let cancelled = box.binding.cancelAndReplan(
        queue: &box.queue, into: &box.lane, try XCTUnwrap(first.mutation),
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(cancelled.mutation)
      XCTAssertEqual(cancelled.comparator, .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 300)
      XCTAssertEqual(hardware.programs, 2)

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        box.lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: box.binding.key, domain: .monotonic, windowEnd: 300,
          boot: 300, due: false))
    }
  }

  /// Periodic phase mutation and one-shot rearming are projection mutations
  /// too: the exact window, not the queue's internal object layout, reaches
  /// the comparator before either operation returns.
  func testPeriodicArmAndRearmProgramTheirExactPhases() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()

      let periodic = box.binding.armPeriodicAndReplan(
        queue: &box.queue, into: &box.lane, first: 250, period: 100,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 21)
      let key = try XCTUnwrap(periodic.mutation)
      XCTAssertEqual(periodic.comparator, .armed(counter: 250, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 250)

      let rearmed = box.binding.rearmAndReplan(
        queue: &box.queue, into: &box.lane, key, deadline: 180,
        clock: clock, counter: 0, hardware: &hardware, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(rearmed.comparator, .armed(counter: 180, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 180)

      let periodicAgain = box.binding.rearmPeriodicAndReplan(
        queue: &box.queue, into: &box.lane, key, first: 275, period: 50,
        clock: clock, counter: 0, hardware: &hardware, tolerance: .strict)
      XCTAssertTrue(periodicAgain.mutation)
      XCTAssertEqual(periodicAgain.comparator, .armed(counter: 275, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 275)
    }
  }

  /// Token identity is positive evidence, not a convention: a registration
  /// made for another token, or a queue constructed for the other clock,
  /// refuses before the queue, center or comparator changes.
  func testIdentityOrClockMismatchRefusesBeforeMutation() throws {
    let clock = try self.clock()

    try withSystemClockMutationTarget(token: 999) { wrongToken in
      var hardware = SystemClockMutationHardware()
      let refused = wrongToken.binding.armAndReplan(
        queue: &wrongToken.queue, into: &wrongToken.lane, deadline: 100,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 31)
      XCTAssertNil(refused.mutation)
      XCTAssertNil(refused.comparator)
      XCTAssertEqual(wrongToken.queue.count, 0)
      XCTAssertNil(hardware.programmed)
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNil(wrongToken.lane.nextDeadline(at: now))
    }

    try withSystemClockMutationTarget(queueDomain: .boot) { wrongClock in
      var hardware = SystemClockMutationHardware()
      let refused = wrongClock.binding.armAndReplan(
        queue: &wrongClock.queue, into: &wrongClock.lane, deadline: 100,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 32)
      XCTAssertNil(refused.mutation)
      XCTAssertNil(refused.comparator)
      XCTAssertEqual(wrongClock.queue.count, 0)
      XCTAssertNil(hardware.programmed)
    }
  }

  /// A foreign-CPU mutation never writes the architectural comparator. The
  /// exact owner-kick evidence is nevertheless sampled in the same serialized
  /// operation: here an existing 300 compare must move earlier to the newly
  /// armed 200 window.
  func testForeignArmCarriesEarlierKickEvidenceWithoutProgrammingHardware() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let first = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 300,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 41)
      XCTAssertNotNil(first.mutation)
      XCTAssertEqual(hardware.programmed, 300)
      let programsBeforeRemote = hardware.programs

      let remote = box.binding.armAndRemoteNeed(
        queue: &box.queue, into: &box.lane, deadline: 200,
        clock: clock, counter: 0, tolerance: .strict, cookie: 42)
      XCTAssertNotNil(remote.mutation)
      XCTAssertEqual(
        remote.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 200, programmed: 300), uncertain: false))
      XCTAssertEqual(remote.need?.requiresKick, true)
      XCTAssertEqual(hardware.programmed, 300)
      XCTAssertEqual(hardware.programs, programsBeforeRemote)
    }
  }

  /// Foreign rearm and cancellation mutations carry evidence from the exact
  /// center state they create. Rearming earlier asks the owner to move its
  /// existing compare, while cancelling the only timer needs no kick: the
  /// already programmed earlier wake is harmless and replans when it fires.
  func testForeignRearmAndCancelCarryExactPostMutationEvidence() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 400,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 56)
      let key = try XCTUnwrap(armed.mutation)
      XCTAssertEqual(hardware.programmed, 400)
      let programs = hardware.programs

      let rearmed = box.binding.rearmAndRemoteNeed(
        queue: &box.queue, into: &box.lane, key, deadline: 350,
        clock: clock, counter: 0, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(
        rearmed.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 350, programmed: 400), uncertain: false))
      XCTAssertEqual(hardware.programs, programs)

      let periodic = box.binding.rearmPeriodicAndRemoteNeed(
        queue: &box.queue, into: &box.lane, key, first: 360, period: 40,
        clock: clock, counter: 0, tolerance: .strict)
      XCTAssertTrue(periodic.mutation)
      XCTAssertEqual(
        periodic.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 360, programmed: 400), uncertain: false))
      XCTAssertEqual(hardware.programs, programs)

      let cancelled = box.binding.cancelAndRemoteNeed(
        queue: &box.queue, into: &box.lane, key, clock: clock, counter: 0)
      XCTAssertTrue(cancelled.mutation)
      XCTAssertEqual(
        cancelled.need,
        DeepRemoteComparatorNeed(action: .none, uncertain: false))
      XCTAssertEqual(box.queue.count, 0)
      XCTAssertEqual(hardware.programs, programs)
    }
  }

  /// Wake-source marks do not alter awake ordering, but a successful foreign
  /// mark still republishes and exposes that no owner program exists. Failure
  /// carries no evidence and mutates nothing.
  func testForeignWakeMarkRepublishesUnprogrammedOwnerEvidence() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 220,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 51)
      let key = try XCTUnwrap(armed.mutation)

      // Remove only the lane's comparator belief, as hardware loss or owner
      // startup can; the queue and center publication remain live.
      box.lane.noteComparatorHardwareLost()
      let marked = box.binding.setWakeSourceAndRemoteNeed(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0)
      XCTAssertTrue(marked.mutation)
      XCTAssertEqual(
        marked.need,
        DeepRemoteComparatorNeed(action: .program(counter: 220), uncertain: false))

      XCTAssertTrue(box.queue.cancel(key))
      let missing = box.binding.setWakeSourceAndRemoteNeed(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0)
      XCTAssertFalse(missing.mutation)
      XCTAssertNil(missing.need)
    }
  }

  /// An owning-CPU wake-mark mutation is part of the same projection and
  /// comparator operation as deadline mutation. An intact program is not
  /// rewritten merely because sleep policy changed, while lost hardware
  /// evidence is repaired before the mutation returns.
  func testOwnerWakeMarkRepublishesAndRepairsComparatorBeforeReturning() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 220,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 57)
      let key = try XCTUnwrap(armed.mutation)
      XCTAssertEqual(hardware.programmed, 220)
      XCTAssertEqual(hardware.programs, 1)
      XCTAssertFalse(box.queue.isWakeSource(key))

      let marked = box.binding.setWakeSourceAndReplan(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(marked.mutation)
      XCTAssertEqual(marked.comparator, .armed(counter: 220, changed: false, uncertain: false))
      XCTAssertTrue(box.queue.isWakeSource(key))
      XCTAssertEqual(hardware.programs, 1)

      box.lane.noteComparatorHardwareLost()
      let unmarked = box.binding.setWakeSourceAndReplan(
        queue: &box.queue, into: &box.lane, key, false,
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(unmarked.mutation)
      XCTAssertEqual(unmarked.comparator, .armed(counter: 220, changed: true, uncertain: false))
      XCTAssertFalse(box.queue.isWakeSource(key))
      XCTAssertEqual(hardware.programmed, 220)
      XCTAssertEqual(hardware.programs, 2)

      XCTAssertTrue(box.queue.cancel(key))
      let missing = box.binding.setWakeSourceAndReplan(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertFalse(missing.mutation)
      XCTAssertNil(missing.comparator)
      XCTAssertEqual(hardware.programs, 2)
    }
  }

  /// The interrupt-safe wake-mark form masks before queue mutation and
  /// restores only after comparator repair, exactly as deadline mutation
  /// does. The wake mark's sleep-policy meaning does not create a weaker
  /// serialization boundary.
  func testInterruptWakeMarkRestoresOnlyAfterComparatorRepair() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 180,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 58)
      let key = try XCTUnwrap(armed.mutation)
      let recorder = SystemClockMutationInterruptRecorder()
      hardware.recorder = recorder
      box.lane.noteComparatorHardwareLost()

      let marked = box.binding.setWakeSourceAndReplanInterrupts(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertTrue(marked.mutation)
      XCTAssertEqual(marked.comparator, .armed(counter: 180, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(180)", "restore(91)"])
    }
  }

  /// Wake-mark mutation uses the same positive key/queue ownership evidence
  /// as arm and cancellation. A registration-token mismatch refuses before
  /// the queue's sleep policy, center projection or comparator changes.
  func testWakeMarkIdentityMismatchRefusesBeforeMutation() throws {
    try withSystemClockMutationTarget(token: 999) { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let now = try XCTUnwrap(clock.read(counter: 0))
      let key = try XCTUnwrap(
        box.queue.arm(deadline: 210, at: now, tolerance: .strict, cookie: 59))

      let refused = box.binding.setWakeSourceAndReplan(
        queue: &box.queue, into: &box.lane, key, true,
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertFalse(refused.mutation)
      XCTAssertNil(refused.comparator)
      XCTAssertFalse(box.queue.isWakeSource(key))
      XCTAssertNil(hardware.programmed)
      XCTAssertNil(box.lane.nextDeadline(at: now))
    }
  }

  /// The split comparator-interrupt drain consumes exact expirations and
  /// republishes post-drain evidence without writing the comparator. Bounded
  /// output remains the only bound on batch work.
  func testExpirationDrainRepublishesWithoutProgrammingComparator() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 100,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 61)
      XCTAssertNotNil(armed.mutation)
      XCTAssertEqual(hardware.programmed, 100)
      let programsBeforeDrain = hardware.programs

      var output = Array(
        repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false),
        count: 2)
      let drained = output.withUnsafeMutableBufferPointer { buffer in
        box.binding.takeExpirationBatchAndPublish(
          queue: &box.queue, into: &box.lane, clock: clock, counter: 100,
          output: buffer)
      }
      XCTAssertEqual(drained, 1)
      XCTAssertEqual(output[0].cookie, 61)
      XCTAssertEqual(hardware.programs, programsBeforeDrain)

      let now = try XCTUnwrap(clock.read(counter: 100))
      XCTAssertNil(box.lane.nextDeadline(at: now))
    }
  }

  /// The typed interrupt-safe arm is a real critical section: mask first,
  /// comparator program inside and restoration of the exact ticket last.
  func testInterruptArmRestoresOnlyAfterComparatorProgramming() throws {
    try withSystemClockMutationTarget { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let recorder = SystemClockMutationInterruptRecorder()
      hardware.recorder = recorder

      let armed = box.binding.armAndReplanInterrupts(
        queue: &box.queue, into: &box.lane, deadline: 140,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 71,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertNotNil(armed.mutation)
      XCTAssertEqual(recorder.events, ["mask", "program(140)", "restore(91)"])
    }
  }

  /// System-sleep evidence comes from owner-authenticated wake marks rather
  /// than the awake projection. An earlier ordinary Boot timer does not set
  /// the alarm; the earliest marked wake source does, with exact window-end
  /// coalescing, and the folded evidence drives the independent-alarm plan.
  func testBootSleepEvidenceUsesOnlyExactWakeMarks() throws {
    try withSystemClockMutationTarget(domain: .boot) { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let ordinary = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 200,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 81, wakeSource: false)
      XCTAssertNotNil(ordinary.mutation)
      let wake = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 400,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 82, wakeSource: true)
      XCTAssertNotNil(wake.mutation)

      XCTAssertEqual(
        box.binding.systemSleepAdmission(queue: box.queue, in: box.lane),
        .admissible)
      XCTAssertEqual(
        box.binding.nextWakeForSystemSleep(
          queue: box.queue, in: box.lane, clock: clock, counter: 0),
        .atBoot(400))

      var folded = SystemSleepTimers()
      XCTAssertTrue(
        box.binding.includeSleepTimers(
          queue: box.queue, in: box.lane, into: &folded, clock: clock, counter: 0))
      XCTAssertEqual(folded.wake, .atBoot(400))
      XCTAssertEqual(folded.admission, .admissible)
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .alarm(counter: 400, boot: 400))
    }
  }

  /// Monotonic wake-source admission is exact positive evidence rather than
  /// an invented alarm: the timer has no sleep wake plan because its clock
  /// stops, and its presence refuses sleep admission.
  func testMonotonicSleepEvidenceRefusesWakeSourceAdmission() throws {
    try withSystemClockMutationTarget(domain: .monotonic) { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      let armed = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 300,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 83, wakeSource: true)
      XCTAssertNotNil(armed.mutation)

      XCTAssertEqual(
        box.binding.systemSleepAdmission(queue: box.queue, in: box.lane),
        .refuseMonotonicWakeSource)
      XCTAssertEqual(
        box.binding.nextWakeForSystemSleep(
          queue: box.queue, in: box.lane, clock: clock, counter: 0),
        TimerWakePlan.none)

      var folded = SystemSleepTimers()
      XCTAssertTrue(
        box.binding.includeSleepTimers(
          queue: box.queue, in: box.lane, into: &folded, clock: clock, counter: 0))
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .refuseMonotonicWakeSource)
    }
  }

  /// Ownership mismatch cannot be read as an empty queue. Even when the
  /// foreign queue really contains a wake source, the typed fold refuses and
  /// carries unavailable wake evidence, so continuing to the sleep plan is
  /// fail-closed rather than loss of the obligation.
  func testSleepEvidenceOwnershipMismatchIsFailClosed() throws {
    try withSystemClockMutationTarget(domain: .boot, token: 999) { box in
      let clock = try self.clock()
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertNotNil(
        box.queue.arm(
          deadline: 250, at: now, tolerance: .strict, cookie: 84, wakeSource: true))

      XCTAssertNil(box.binding.systemSleepAdmission(queue: box.queue, in: box.lane))
      XCTAssertNil(
        box.binding.nextWakeForSystemSleep(
          queue: box.queue, in: box.lane, clock: clock, counter: 0))

      var folded = SystemSleepTimers()
      XCTAssertFalse(
        box.binding.includeSleepTimers(
          queue: box.queue, in: box.lane, into: &folded, clock: clock, counter: 0))
      XCTAssertEqual(folded.wake, .unavailable)
      XCTAssertEqual(folded.admission, .admissible)
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .wakeUnavailable)
    }
  }

  /// Every mutation remains constant-storage at machine-scale occupancy. A
  /// full queue refuses the next arm before touching projection or hardware,
  /// while cancellation of the earliest arming still repairs to the exact
  /// next window in one operation.
  func testMachineScaleMutationKeepsExactEarliestWindow() throws {
    let slots = 1_024
    try withSystemClockMutationTarget(queueSlotsCount: slots) { box in
      let clock = try self.clock()
      var hardware = SystemClockMutationHardware()
      var firstKey: TimerKey?
      for index in 0..<slots {
        let deadline = UInt64(10_000 + index)
        let armed = box.binding.armAndReplan(
          queue: &box.queue, into: &box.lane, deadline: deadline,
          clock: clock, counter: 0, hardware: &hardware,
          tolerance: .strict, cookie: UInt64(index + 1))
        if index == 0 { firstKey = armed.mutation }
        XCTAssertNotNil(armed.mutation)
      }
      XCTAssertEqual(box.queue.count, slots)
      XCTAssertEqual(hardware.programmed, 10_000)

      let overflow = box.binding.armAndReplan(
        queue: &box.queue, into: &box.lane, deadline: 1,
        clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 99_999)
      XCTAssertNil(overflow.mutation)
      XCTAssertNil(overflow.comparator)
      XCTAssertEqual(box.queue.count, slots)
      XCTAssertEqual(hardware.programmed, 10_000)

      let cancelled = box.binding.cancelAndReplan(
        queue: &box.queue, into: &box.lane, try XCTUnwrap(firstKey),
        clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(cancelled.mutation)
      XCTAssertEqual(cancelled.comparator, .armed(counter: 10_001, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 10_001)
    }
  }
}
