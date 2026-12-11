import TarwinTime
import TarwinTimeDeep
import XCTest

private final class SystemClockRefreshInterruptRecorder {
  var events: [String] = []
  let ticket: UInt64 = 77

  func mask() -> UInt64 {
    events.append("mask")
    return ticket
  }

  func restore(_ ticket: UInt64) {
    events.append("restore(\(ticket))")
  }
}

private struct SystemClockRefreshHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var recorder: SystemClockRefreshInterruptRecorder?

  mutating func readCounter() -> UInt64 {
    counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    recorder?.events.append("program(\(counter))")
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    recorder?.events.append("cancel")
    programmed = nil
  }
}

/// One lane, one external system-clock queue and the queue's typed refresh
/// binding in caller-pinned storage. The box is the lifetime contract the
/// kernel objects state: every backing store outlives the test body.
private final class SystemClockRefreshTargetBox {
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

private func withSystemClockRefreshTarget<Result>(
  monotonicQueue: UInt64 = 101, bootQueue: UInt64 = 202, center: UInt64 = 303,
  queueIdentity: UInt64 = 404, domain: DeepDeadlineDomain = .monotonic, token: UInt64? = nil,
  queueDomain: TimerDomain? = nil,
  _ body: (SystemClockRefreshTargetBox) throws -> Result
) throws -> Result {
  var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
  var bootSlots = Array(repeating: TimerSlot(), count: 8)
  var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
  var queueSlots = Array(repeating: TimerSlot(), count: 8)
  return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
    try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
      try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
        try queueSlots.withUnsafeMutableBufferPointer { queueStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: monotonicQueue, bootQueue: bootQueue, center: center)
          else {
            XCTFail("lane identities refused")
            throw XCTSkip("composition construction failed")
          }
          let box = try XCTUnwrap(SystemClockRefreshTargetBox(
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

final class DeepSystemClockRefreshTests: XCTestCase {
  private func withRendezvous<Result>(
    cpuCount: Int = 4,
    _ body: (borrowing DeepClockRefreshRendezvous) throws -> Result
  ) throws -> Result {
    let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(capacity: cpuCount)
    for index in states.indices {
      states.initializeElement(at: index, to: DeepClockRefreshCpuState())
    }
    defer {
      states.deinitialize()
      states.deallocate()
    }
    var references: [DeepClockRefreshCpuReference] = []
    references.reserveCapacity(cpuCount)
    for index in states.indices {
      references.append(DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress! + index)))
    }
    var scratch = Array(repeating: 0, count: cpuCount)
    return try references.withUnsafeBufferPointer { cpuBuffer in
      try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        guard let rendezvous = DeepClockRefreshRendezvous(
          cpus: cpuBuffer, targetScratch: scratchBuffer)
        else {
          XCTFail("rendezvous refused valid fixed storage")
          throw XCTSkip("rendezvous construction failed")
        }
        return try body(rendezvous)
      }
    }
  }

  private func withClockAndRendezvous<Result>(
    _ body: (
      inout DeepTimePageClock, SystemClockRefreshTargetBox, inout SystemClockRefreshHardware,
      borrowing DeepClockRefreshRendezvous
    ) throws -> Result
  ) throws -> Result {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0)
    guard let start,
      var clock = DeepTimePageClock(
        freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
    else {
      XCTFail("time page clock refused valid storage")
      throw XCTSkip("clock construction failed")
    }
    var hardware = SystemClockRefreshHardware()
    return try withSystemClockRefreshTarget { box in
      try withRendezvous { rendezvous in
        try body(&clock, box, &hardware, rendezvous)
      }
    }
  }

  /// The typed lane refresh republishes the system-clock projection before
  /// the one comparator repair: a Monotonic deadline 100 ns in the future is
  /// programmed as compare 100 in the same snapshot.
  func testLaneRefreshRepublishesMonotonicProjectionBeforeComparatorRepair() throws {
    try withClockAndRendezvous { clock, box, hardware, _ in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        box.queue.arm(deadline: 100, at: try XCTUnwrap(clocks.read(counter: 0)),
          tolerance: .strict, cookie: 21))

      let refresh = try XCTUnwrap(
        box.binding.refreshLaneAfterClockPublication(
          queue: box.queue, clock: clock, into: &box.lane, hardware: &hardware))
      XCTAssertEqual(
        refresh,
        DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 100, changed: true, uncertain: false)))
      XCTAssertEqual(hardware.programmed, 100)
    }
  }

  /// A registration in the wrong clock domain can never become this queue's
  /// projection evidence. The refresh still runs and repairs the lane, but
  /// carries exact false publication evidence rather than acknowledging a
  /// projection written under a foreign clock meaning.
  func testWrongDomainRegistrationIsFalsePublicationEvidence() throws {
    try withSystemClockRefreshTarget(domain: .boot) { box in
      // The box's registration is in Boot; a binding built over a Monotonic
      // key of the same lane must not publish the Boot queue's projection.
      let foreignKey = try XCTUnwrap(box.lane.registerDeadlineSource(token: 404, domain: .monotonic))
      let foreign = try XCTUnwrap(
        DeepSystemClockRefreshBinding(
          domain: .monotonic, key: foreignKey, queueIdentity: 404))
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
      defer { bytes.deallocate() }
      let start = DeepClockStart(
        calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
        reference: nil, originCounter: 0)
      let clockStart = try XCTUnwrap(start)
      guard var clock = DeepTimePageClock(
        freshPage: bytes, start: clockStart, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
      else {
        XCTFail("time page clock refused valid storage")
        return
      }
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        box.queue.arm(deadline: 100, at: try XCTUnwrap(clocks.read(counter: 0)),
          tolerance: .strict, cookie: 22))
      var hardware = SystemClockRefreshHardware()

      let refresh = try XCTUnwrap(
        foreign.refreshLaneAfterClockPublication(
          queue: box.queue, clock: clock, into: &box.lane, hardware: &hardware))
      XCTAssertFalse(refresh.publicationsCurrent)
    }
  }

  /// A queue whose deadlines are not the binding's clock is not projection
  /// evidence either: a Monotonic binding over a Boot queue publishes nothing
  /// and the refresh reports false publication evidence rather than
  /// reinterpreting deadline meaning.
  func testQueueClockMismatchIsFalsePublicationEvidence() throws {
    try withSystemClockRefreshTarget(domain: .monotonic, queueDomain: .boot) { box in
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
      defer { bytes.deallocate() }
      let start = DeepClockStart(
        calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
        reference: nil, originCounter: 0)
      let clockStart = try XCTUnwrap(start)
      guard var clock = DeepTimePageClock(
        freshPage: bytes, start: clockStart, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
      else {
        XCTFail("time page clock refused valid storage")
        return
      }
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        box.queue.arm(deadline: 100, at: try XCTUnwrap(clocks.read(counter: 0)),
          tolerance: .strict, cookie: 23))
      var hardware = SystemClockRefreshHardware()

      let refresh = try XCTUnwrap(
        box.binding.refreshLaneAfterClockPublication(
          queue: box.queue, clock: clock, into: &box.lane, hardware: &hardware))
      XCTAssertFalse(refresh.publicationsCurrent)
    }
  }

  /// The registration token is positive ownership evidence for the typed
  /// binding: it is exactly the nonzero construction identity of the queue
  /// whose projection the registration names.
  func testRegistrationTokenIsTheBoundQueueIdentity() throws {
    try withSystemClockRefreshTarget { box in
      XCTAssertEqual(box.lane.deadlineSourceToken(box.binding.key), box.queue.queueIdentity)
    }
  }

  /// A zero queue identity cannot construct a binding because no valid
  /// `OneShotTimers` queue can ever prove it.
  func testZeroQueueIdentityCannotConstructRefreshBinding() throws {
    try withSystemClockRefreshTarget { box in
      XCTAssertNil(
        DeepSystemClockRefreshBinding(
          domain: .monotonic, key: box.binding.key, queueIdentity: 0))
    }
  }

  /// A same-domain queue with a different construction identity is not the
  /// source behind this registration. The live registration is failed closed
  /// to unavailable rather than accepting the foreign queue's projection.
  func testQueueIdentityMismatchIsFalsePublicationEvidence() throws {
    try withSystemClockRefreshTarget { box in
      var wrongSlots = Array(repeating: TimerSlot(), count: 2)
      wrongSlots.withUnsafeMutableBufferPointer { storage in
        guard let wrongQueue = unsafe OneShotTimers(
          storage: storage, identity: 606, domain: .monotonic, wakesSystem: true)
        else {
          XCTFail("wrong-identity queue refused valid fixed storage")
          return
        }
        guard let clocks = SystemClocks(frequency: 1_000_000_000, counter: 0) else {
          XCTFail("valid clock construction failed")
          return
        }
        XCTAssertFalse(
          box.binding.publish(
            queue: wrongQueue, into: &box.lane, clock: clocks, counter: 0))
        XCTAssertTrue(box.lane.hasUnavailableDeadlineEvidence)
      }
    }
  }

  /// A registration whose token is not the queue identity is not positive
  /// key/queue agreement evidence even when the presented queue is the one
  /// the caller intended. The projection still fails closed as unavailable.
  func testRegistrationTokenMismatchIsFalsePublicationEvidence() throws {
    try withSystemClockRefreshTarget(token: 999) { box in
      guard let clocks = SystemClocks(frequency: 1_000_000_000, counter: 0) else {
        XCTFail("valid clock construction failed")
        return
      }
      XCTAssertFalse(
        box.binding.publish(
          queue: box.queue, into: &box.lane, clock: clocks, counter: 0))
      XCTAssertTrue(box.lane.hasUnavailableDeadlineEvidence)
    }
  }

  /// Typed target service carries machine evidence without a hand-written
  /// republication closure: acknowledgment of the machine step is ordered
  /// after the remote CPU's system-clock projection and comparator repair.
  func testTargetServiceRepublishesMonotonicProjectionBeforeAcknowledging() throws {
    try withClockAndRendezvous { clock, box, hardware, rendezvous in
      let targets = [0, 2]
      let started = targets.withUnsafeBufferPointer { targetBuffer in
        deepStepUTCAndRefreshMachine(
          to: 10_000, clock: &clock, lane: &box.lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in true })
      }
      guard case .pending(let ticket, _) = started else {
        XCTFail("machine step did not leave the target pending: \(started)")
        return
      }

      try withSystemClockRefreshTarget(
        monotonicQueue: 111, bootQueue: 222, center: 333,
        queueIdentity: 505, domain: .monotonic
      ) { remote in
        var remoteHardware = SystemClockRefreshHardware()
        let remoteSnapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let remoteClocks = try XCTUnwrap(remoteSnapshot)
        _ = try XCTUnwrap(
          remote.queue.arm(
            deadline: 2_000, at: try XCTUnwrap(remoteClocks.read(counter: 0)),
            tolerance: .strict, cookie: 25))
        XCTAssertTrue(
          remote.binding.publish(
            queue: remote.queue, into: &remote.lane,
            clock: remoteClocks, counter: 0))

        let outcome = remote.binding.serveClockRefresh(
          queue: remote.queue,
          on: 2, clock: clock, into: &remote.lane,
          hardware: &remoteHardware, rendezvous: rendezvous)
        XCTAssertEqual(
          outcome,
          .acknowledged(
            ticket: ticket,
            refresh: DeepLaneClockRefresh(
              publicationsCurrent: true,
              comparator: .armed(counter: 2_000, changed: true, uncertain: false))))
        XCTAssertEqual(remoteHardware.programmed, 2_000)
        XCTAssertEqual(rendezvous.completion(), .complete(ticket))
      }
    }
  }

  /// Boot deadlines count sleep: a Boot timer 100 ns in the future before a
  /// 1,000 ns sleep is already closed in the resumed epoch. The typed resume
  /// service acknowledges only after the refreshed projection becomes
  /// fire-now comparator evidence, never after the stale pre-sleep compare.
  func testTargetResumeServiceMakesSleepExpiredBootDeadlineImmediate() throws {
    try withSystemClockRefreshTarget(domain: .boot) { localBox in
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
      defer { bytes.deallocate() }
      let start = DeepClockStart(
        calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
        reference: nil, originCounter: 0)
      let clockStart = try XCTUnwrap(start)
      guard var clock = DeepTimePageClock(
        freshPage: bytes, start: clockStart, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
      else {
        XCTFail("time page clock refused valid storage")
        return
      }
      try withRendezvous { rendezvous in
        try withSystemClockRefreshTarget(
          monotonicQueue: 111, bootQueue: 222, center: 333,
          queueIdentity: 505, domain: .boot
        ) { remote in
          var localHardware = SystemClockRefreshHardware()
          var remoteHardware = SystemClockRefreshHardware()
          let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
          let clocks = try XCTUnwrap(snapshot)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          _ = try XCTUnwrap(
            remote.queue.arm(deadline: 100, at: now, tolerance: .strict, cookie: 26))
          XCTAssertTrue(
            remote.binding.publish(
              queue: remote.queue, into: &remote.lane, clock: clocks, counter: 0))
          _ = try XCTUnwrap(
            remote.binding.refreshLaneAfterClockPublication(
              queue: remote.queue, clock: clock, into: &remote.lane,
              hardware: &remoteHardware))
          XCTAssertEqual(remoteHardware.programmed, 100)

          XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
          // Power loss removes any architectural program; no pre-sleep
          // compare word survives into the resumed epoch.
          localHardware.programmed = nil
          remoteHardware.programmed = nil
          localHardware.counter = 1_000
          remoteHardware.counter = 1_000
          let targets = [0, 2]
          let started = targets.withUnsafeBufferPointer { targetBuffer in
            deepResumeClockAndRefreshMachine(
              sleptNS: 1_000, clock: &clock, lane: &localBox.lane,
              hardware: &localHardware,
              authorizedBy: 9, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer,
              kick: { _, _ in true })
          }
          guard case .pending(let ticket, _) = started else {
            XCTFail("machine resume did not leave the remote target pending: \(started)")
            return
          }

          let outcome = remote.binding.serveClockResumeRefresh(
            queue: remote.queue,
            on: 2, clock: clock, into: &remote.lane,
            hardware: &remoteHardware, rendezvous: rendezvous)
          XCTAssertEqual(
            outcome,
            .acknowledged(
              ticket: ticket,
              refresh: DeepLaneClockRefresh(
                publicationsCurrent: true, comparator: .fireNow)))
          XCTAssertNil(remoteHardware.programmed)
          XCTAssertEqual(rendezvous.completion(), .complete(ticket))
        }
      }
    }
  }

  /// Monotonic deadlines do not count sleep, but the counter epoch does not
  /// survive it: the resumed epoch begins at counter 1,000 with Monotonic
  /// still at 0, so a Monotonic deadline at 2,000 ns is compare 3,000 rather
  /// than the pre-sleep 2,000. Reprogramming the resumed comparator from the
  /// republished projection — not the lane's remembered compare word — is
  /// the exact behavior the typed form exists to guarantee.
  func testTargetResumeServiceReprogramsMonotonicDeadlineIntoNewCounterEpoch() throws {
    try withSystemClockRefreshTarget { localBox in
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
      defer { bytes.deallocate() }
      let start = DeepClockStart(
        calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
        reference: nil, originCounter: 0)
      let clockStart = try XCTUnwrap(start)
      guard var clock = DeepTimePageClock(
        freshPage: bytes, start: clockStart, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
      else {
        XCTFail("time page clock refused valid storage")
        return
      }
      try withRendezvous { rendezvous in
        try withSystemClockRefreshTarget(
          monotonicQueue: 111, bootQueue: 222, center: 333,
          queueIdentity: 505, domain: .monotonic
        ) { remote in
          var localHardware = SystemClockRefreshHardware()
          var remoteHardware = SystemClockRefreshHardware()
          let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
          let clocks = try XCTUnwrap(snapshot)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          _ = try XCTUnwrap(
            remote.queue.arm(deadline: 2_000, at: now, tolerance: .strict, cookie: 27))
          XCTAssertTrue(
            remote.binding.publish(
              queue: remote.queue, into: &remote.lane, clock: clocks, counter: 0))
          _ = try XCTUnwrap(
            remote.binding.refreshLaneAfterClockPublication(
              queue: remote.queue, clock: clock, into: &remote.lane,
              hardware: &remoteHardware))
          XCTAssertEqual(remoteHardware.programmed, 2_000)

          XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
          localHardware.programmed = nil
          remoteHardware.programmed = nil
          localHardware.counter = 1_000
          remoteHardware.counter = 1_000
          let targets = [0, 2]
          let started = targets.withUnsafeBufferPointer { targetBuffer in
            deepResumeClockAndRefreshMachine(
              sleptNS: 1_000, clock: &clock, lane: &localBox.lane,
              hardware: &localHardware,
              authorizedBy: 9, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer,
              kick: { _, _ in true })
          }
          guard case .pending(let ticket, _) = started else {
            XCTFail("machine resume did not leave the remote target pending: \(started)")
            return
          }

          let outcome = remote.binding.serveClockResumeRefresh(
            queue: remote.queue,
            on: 2, clock: clock, into: &remote.lane,
            hardware: &remoteHardware, rendezvous: rendezvous)
          XCTAssertEqual(
            outcome,
            .acknowledged(
              ticket: ticket,
              refresh: DeepLaneClockRefresh(
                publicationsCurrent: true,
                comparator: .armed(counter: 3_000, changed: true, uncertain: false))))
          XCTAssertEqual(remoteHardware.programmed, 3_000)
          XCTAssertEqual(rendezvous.completion(), .complete(ticket))
        }
      }
    }
  }

  /// The typed interrupt-safe lane refresh is a real critical section:
  /// masking is first, restoration is last and the comparator program happens
  /// between them.
  func testInterruptRefreshRestoresOnlyAfterProgramming() throws {
    try withClockAndRendezvous { clock, box, hardware, _ in
      let recorder = SystemClockRefreshInterruptRecorder()
      hardware.recorder = recorder
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        box.queue.arm(deadline: 100, at: try XCTUnwrap(clocks.read(counter: 0)),
          tolerance: .strict, cookie: 28))

      let refresh = try XCTUnwrap(
        box.binding.refreshLaneAfterClockPublicationInterrupts(
          queue: box.queue, clock: clock, into: &box.lane, hardware: &hardware,
          mask: recorder.mask, restore: recorder.restore))
      XCTAssertTrue(refresh.publicationsCurrent)
      XCTAssertEqual(recorder.events.first, "mask")
      XCTAssertEqual(recorder.events.last, "restore(77)")
      XCTAssertTrue(recorder.events.contains("program(100)"))
    }
  }

  /// With no outstanding request the typed target service is a no-op and
  /// neither republishes nor programs; the masked form still restores the
  /// exact token.
  func testTargetServiceWithoutARequestIsNoneAndProgramsNothing() throws {
    try withClockAndRendezvous { clock, box, hardware, rendezvous in
      let recorder = SystemClockRefreshInterruptRecorder()
      hardware.recorder = recorder
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        box.queue.arm(deadline: 100, at: try XCTUnwrap(clocks.read(counter: 0)),
          tolerance: .strict, cookie: 29))

      let plain = box.binding.serveClockRefresh(
        queue: box.queue, on: 2, clock: clock, into: &box.lane,
        hardware: &hardware, rendezvous: rendezvous)
      XCTAssertEqual(plain, .none)
      let masked = box.binding.serveClockResumeRefreshInterrupts(
        queue: box.queue, on: 2, clock: clock, into: &box.lane,
        hardware: &hardware, rendezvous: rendezvous,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertEqual(masked, .none)
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(recorder.events, ["mask", "restore(77)"])
    }
  }
}
