import TarwinTime
import TarwinTimeDeep
import XCTest

private struct RendezvousTransitionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var counterReads = 0
  var readHook: (() -> Void)?
  var programHook: ((UInt64) -> Void)?
  var cancelHook: (() -> Void)?

  mutating func readCounter() -> UInt64 {
    counterReads += 1
    readHook?()
    return counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programHook?(counter)
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    cancelHook?()
    programmed = nil
  }
}

/// Test control that can supersede a rendezvous generation reentrantly while
/// a target CPU is in the middle of servicing the abandoned one.
private final class RendezvousSuperseder {
  var rendezvous: UnsafePointer<DeepClockRefreshRendezvous>?
  var attempted = false

  func supersede() {
    guard !attempted, let rendezvous else { return }
    attempted = true
    let targets = [2]
    _ = targets.withUnsafeBufferPointer { targetBuffer in
      rendezvous.pointee.beginAfterPublication(
        initiatingCpu: 0, targets: targetBuffer,
        publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
    }
  }
}

final class DeepClockRefreshRendezvousTests: XCTestCase {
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

  func testPublicationPrecedesRefreshAndCompletionWaitsForExactTickets() throws {
    try withRendezvous { rendezvous in
      var events: [String] = []
      let targets = [0, 2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: {
            events.append("publish")
            return true
          },
          refreshLocal: { ticket in
            events.append("local(\(ticket))")
            return true
          },
          kick: { cpu, ticket in
            events.append("kick(\(cpu),\(ticket))")
            return true
          })
      }
      XCTAssertEqual(result, .pending(1))
      XCTAssertEqual(events, ["publish", "local(1)", "kick(2,1)"])
      XCTAssertEqual(rendezvous.requestedRefresh(on: 2), 1)
      XCTAssertEqual(rendezvous.completion(), .pending(1))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 2, ticket: 1))
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
      XCTAssertEqual(rendezvous.completion(), .complete(1))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testRejectedPublicationRequestsNoCpuAndSkipsNoTicketEvidence() throws {
    try withRendezvous { rendezvous in
      let targets = [0]
      var result = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { false }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(result, .rejected)
      XCTAssertNil(rendezvous.requestedRefresh(on: 0))
      XCTAssertEqual(rendezvous.completion(), .idle)

      result = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(result, .complete(3))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testBusyInvalidAndZeroTargetOutcomesAreExact() throws {
    try withRendezvous { rendezvous in
      let targets = [1]
      let pending = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(pending, .pending(1))
      let busy = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(busy, .busy)
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: 1))
      XCTAssertEqual(rendezvous.completion(), .complete(1))

      let invalidTargets = [0, 9]
      XCTAssertEqual(
        invalidTargets.withUnsafeBufferPointer { targetBuffer in
          rendezvous.beginAfterPublication(
            initiatingCpu: 0, targets: targetBuffer,
            publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
        }, .invalid)
      XCTAssertEqual(
        targets.withUnsafeBufferPointer { targetBuffer in
          rendezvous.beginAfterPublication(
            initiatingCpu: -1, targets: targetBuffer,
            publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
        }, .invalid)

      let empty: [Int] = []
      var published = false
      let zero = empty.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: {
            published = true
            return true
          },
          refreshLocal: { _ in
            XCTFail("no target may run the local refresh")
            return false
          },
          kick: { _, _ in
            XCTFail("no target may be kicked")
            return false
          })
      }
      XCTAssertTrue(published)
      XCTAssertEqual(zero, .complete(3))
    }
  }

  func testKickFailureIsExplicitAndStaleTicketsCannotCompleteRetry() throws {
    try withRendezvous { rendezvous in
      let targets = [1, 2]
      var kickCalls: [String] = []
      let failed = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true },
          refreshLocal: { _ in true },
          kick: { cpu, ticket in
            kickCalls.append("\(cpu):\(ticket)")
            return cpu != 2
          })
      }
      XCTAssertEqual(failed, .failed)
      XCTAssertEqual(kickCalls, ["1:1", "2:1"])
      XCTAssertEqual(rendezvous.completion(), .idle)
      XCTAssertEqual(rendezvous.requestedRefresh(on: 1), 1)

      let retry = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(retry, .pending(3))
      XCTAssertEqual(rendezvous.requestedRefresh(on: 1), 3)
      XCTAssertFalse(rendezvous.acknowledgeRefresh(on: 1, ticket: 1))
      XCTAssertEqual(rendezvous.completion(), .pending(3))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: 3))
      XCTAssertEqual(rendezvous.completion(), .pending(3))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 2, ticket: 3))
      XCTAssertEqual(rendezvous.completion(), .complete(3))
    }
  }

  func testLocalRefreshRefusalHappensBeforeAnyRemoteKick() throws {
    try withRendezvous { rendezvous in
      let targets = [0, 1]
      var kicked = false
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true },
          refreshLocal: { _ in false },
          kick: { _, _ in
            kicked = true
            return true
          })
      }
      XCTAssertEqual(result, .failed)
      XCTAssertFalse(kicked)
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  private func withClockLaneAndRendezvous<Result>(
    _ body: (
      inout DeepTimePageClock, inout DeepTimerLane, inout RendezvousTransitionHardware,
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

    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 101, bootQueue: 202, center: 303),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid storage")
            throw XCTSkip("lane construction failed")
          }
          var hardware = RendezvousTransitionHardware()
          return try withRendezvous { rendezvous in
            try body(&clock, &lane, &hardware, rendezvous)
          }
        }
      }
    }
  }

  private func withRemoteClockLane<Result>(
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 111, bootQueue: 222, center: 333),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("remote lane refused valid storage")
            throw XCTSkip("remote lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testMachineUTCStepPublishesOnceRefreshesLocalAndWaitsForRemote() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 44))
      var kicks: [String] = []
      let targets = [0, 2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepStepUTCAndRefreshMachine(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, ticket in
            kicks.append("\(cpu):\(ticket)")
            return true
          })
      }
      guard case .pending(let ticket, let local) = result else {
        XCTFail("machine step did not leave exact remote evidence pending: \(result)")
        return
      }
      XCTAssertEqual(ticket, 1)
      XCTAssertEqual(
        local,
        DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 100, changed: true, uncertain: false)))
      XCTAssertEqual(kicks, ["2:1"])
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertEqual(clock.read(counter: { 0 })?.utc, 10_000)
      XCTAssertEqual(rendezvous.completion(), .pending(ticket))
      XCTAssertEqual(rendezvous.requestedRefresh(on: 2), ticket)
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 2, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .complete(ticket))
    }
  }

  func testMachineCompositionRejectsAnInitiatorOutsideTheTargetSetBeforePublishing() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let targets = [2]
      var kicked = false
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepStepUTCAndRefreshMachine(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in
            kicked = true
            return true
          })
      }
      XCTAssertEqual(result, .invalid)
      XCTAssertFalse(kicked)
      XCTAssertNil(clock.read(counter: { 0 })?.utc)
      XCTAssertNil(hardware.programmed)
    }
  }

  func testMachineKickFailureCarriesLocalEvidenceAndPublicationIsNotHidden() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let targets = [0, 2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepStepUTCAndRefreshMachine(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in false })
      }
      XCTAssertEqual(
        result,
        .failed(local: DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .idle(cancelled: false, uncertain: false))))
      XCTAssertEqual(clock.read(counter: { 0 })?.utc, 10_000)
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testMachineInterruptFormRestoresItsExactTokenOnRejection() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let targets = [0]
      var events: [String] = []
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepStepUTCAndRefreshMachineInterrupts(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in true },
          mask: {
            events.append("mask")
            return 91
          },
          restore: { ticket in
            events.append("restore(\(ticket))")
          })
      }
      XCTAssertEqual(result, .rejected)
      XCTAssertEqual(events, ["mask", "restore(91)"])
      XCTAssertNil(clock.read(counter: { 0 })?.utc)
    }
  }

  func testTargetClockRefreshServiceRefreshesRemoteLaneBeforeCompletion() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 160, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 45))
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepStepUTCAndRefreshMachine(
            to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 7, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, _) = started else {
          XCTFail("machine step did not leave the remote target pending: \(started)")
          return
        }
        XCTAssertEqual(remoteHardware.counterReads, 0)

        let outcome = deepServeClockRefresh(
          on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous)
        XCTAssertEqual(
          outcome,
          .acknowledged(
            ticket: ticket,
            refresh: DeepLaneClockRefresh(
              publicationsCurrent: true,
              comparator: .armed(counter: 160, changed: true, uncertain: false))))
        XCTAssertEqual(remoteHardware.programmed, 160)
        XCTAssertNil(rendezvous.requestedRefresh(on: 2))
        XCTAssertEqual(rendezvous.completion(), .complete(ticket))
      }
    }
  }

  /// The machine evidence a UTC correction is required to carry: a remote
  /// CPU's wall-clock deadline is reprogrammed for the post-step projection
  /// before its acknowledgment can count toward completion. Serving without
  /// the projection owners would reprogram the pre-transition window — the
  /// hole the republication hook closes — so this test would observe
  /// compare 100 where the corrected machine programs 50.
  func testTargetServiceRepublishesUTCProjectionBeforeAcknowledging() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        var utcSlots = Array(repeating: TimerSlot(), count: 4)
        try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
          guard var queue = DeepUTCTimerQueue(storage: utcStorage, identity: 55, wakesSystem: true)
          else {
            XCTFail("UTC queue refused valid fixed storage")
            return
          }
          XCTAssertTrue(clock.update(.stepUTC(10_000), counter: 0, authorizedBy: 7))
          let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
          let clocks = try XCTUnwrap(snapshot)
          _ = try XCTUnwrap(
            queue.arm(deadlineUTC: 10_100, clock: clocks, counter: 0,
              tolerance: .strict, cookie: 9))
          let source = try XCTUnwrap(remoteLane.registerDeadlineSource(token: 55, domain: .boot))
          XCTAssertTrue(queue.publish(into: &remoteLane, key: source, clock: clocks, counter: 0))

          let targets = [0, 2]
          let started = targets.withUnsafeBufferPointer { targetBuffer in
            deepStepUTCAndRefreshMachine(
              to: 10_050, clock: &clock, lane: &lane, hardware: &hardware,
              authorizedBy: 7, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer,
              kick: { _, _ in true })
          }
          guard case .pending(let ticket, _) = started else {
            XCTFail("machine step did not leave the remote target pending: \(started)")
            return
          }

          var republished = false
          let outcome = deepServeClockRefresh(
            on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
            rendezvous: rendezvous,
            republishExternal: { refreshingLane, snapshotClocks, snapshotCounter in
              republished = true
              return queue.publish(
                into: &refreshingLane, key: source, clock: snapshotClocks,
                counter: snapshotCounter)
            })
          XCTAssertTrue(republished)
          XCTAssertEqual(
            outcome,
            .acknowledged(
              ticket: ticket,
              refresh: DeepLaneClockRefresh(
                publicationsCurrent: true,
                comparator: .armed(counter: 50, changed: true, uncertain: false))))
          XCTAssertEqual(remoteHardware.programmed, 50)
          XCTAssertEqual(rendezvous.completion(), .complete(ticket))
        }
      }
    }
  }

  /// The queue-owned refresh service carries the same machine evidence as a
  /// correctly hand-written republication closure, without depending on the
  /// caller to write that closure. Acknowledgment is still ordered after the
  /// corrected UTC Boot projection and comparator repair.
  func testTypedTargetServiceRepublishesUTCProjectionBeforeAcknowledging() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        var utcSlots = Array(repeating: TimerSlot(), count: 4)
        try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
          guard var queue = DeepUTCTimerQueue(storage: utcStorage, identity: 55, wakesSystem: true)
          else {
            XCTFail("UTC queue refused valid fixed storage")
            return
          }
          XCTAssertTrue(clock.update(.stepUTC(10_000), counter: 0, authorizedBy: 7))
          let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
          let clocks = try XCTUnwrap(snapshot)
          _ = try XCTUnwrap(
            queue.arm(deadlineUTC: 10_100, clock: clocks, counter: 0,
              tolerance: .strict, cookie: 9))
          let source = try XCTUnwrap(remoteLane.registerDeadlineSource(token: 55, domain: .boot))
          XCTAssertTrue(queue.publish(into: &remoteLane, key: source, clock: clocks, counter: 0))

          let targets = [0, 2]
          let started = targets.withUnsafeBufferPointer { targetBuffer in
            deepStepUTCAndRefreshMachine(
              to: 10_050, clock: &clock, lane: &lane, hardware: &hardware,
              authorizedBy: 7, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer,
              kick: { _, _ in true })
          }
          guard case .pending(let ticket, _) = started else {
            XCTFail("machine step did not leave the remote target pending: \(started)")
            return
          }

          let outcome = queue.serveClockRefresh(
            on: 2, clock: clock, into: &remoteLane, key: source,
            hardware: &remoteHardware, rendezvous: rendezvous)
          XCTAssertEqual(
            outcome,
            .acknowledged(
              ticket: ticket,
              refresh: DeepLaneClockRefresh(
                publicationsCurrent: true,
                comparator: .armed(counter: 50, changed: true, uncertain: false))))
          XCTAssertEqual(remoteHardware.programmed, 50)
          XCTAssertEqual(rendezvous.completion(), .complete(ticket))

          var masks = 0
          var restores: [UInt64] = []
          let noAwakeRequest = queue.serveClockRefreshInterrupts(
            on: 2, clock: clock, into: &remoteLane, key: source,
            hardware: &remoteHardware, rendezvous: rendezvous,
            mask: {
              masks += 1
              return 71
            },
            restore: { restores.append($0) })
          let noResumeRequest = queue.serveClockResumeRefreshInterrupts(
            on: 2, clock: clock, into: &remoteLane, key: source,
            hardware: &remoteHardware, rendezvous: rendezvous,
            mask: {
              masks += 1
              return 72
            },
            restore: { restores.append($0) })
          XCTAssertEqual(noAwakeRequest, .none)
          XCTAssertEqual(noResumeRequest, .none)
          XCTAssertEqual(masks, 2)
          XCTAssertEqual(restores, [71, 72])
        }
      }
    }
  }

  func testTargetClockRefreshServiceWithoutARequestDoesNotTouchTheLaneOrComparator() throws {
    try withClockLaneAndRendezvous { clock, _, _, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let outcome = deepServeClockRefresh(
          on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous)
        XCTAssertEqual(outcome, .none)
        XCTAssertEqual(remoteHardware.counterReads, 0)
        XCTAssertNil(remoteHardware.programmed)
      }
    }
  }

  func testTargetClockRefreshServiceInterruptsAcknowledgesBeforeRestoring() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepStepUTCAndRefreshMachine(
            to: 10_000, clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 7, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, _) = started else {
          XCTFail("machine step did not leave the remote target pending: \(started)")
          return
        }
        var events: [String] = []
        let outcome = deepServeClockRefreshInterrupts(
          on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous,
          mask: {
            events.append("mask")
            return 91
          },
          restore: { interruptTicket in
            events.append("restore(\(interruptTicket))")
            XCTAssertEqual(rendezvous.completion(), .complete(ticket))
          })
        guard case .acknowledged(let acknowledgedTicket, _) = outcome else {
          XCTFail("target service did not acknowledge: \(outcome)")
          return
        }
        XCTAssertEqual(acknowledgedTicket, ticket)
        XCTAssertEqual(events, ["mask", "restore(91)"])
      }
    }
  }

  func testTargetClockRefreshServiceReportsASupersededTicketWithoutAcknowledgingIt() throws {
    try withClockLaneAndRendezvous { clock, _, _, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let targets = [2]
        let abandoned = targets.withUnsafeBufferPointer { targetBuffer in
          rendezvous.beginAfterPublication(
            initiatingCpu: 0, targets: targetBuffer,
            publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in false })
        }
        XCTAssertEqual(abandoned, .failed)
        XCTAssertEqual(rendezvous.requestedRefresh(on: 2), 1)

        let superseder = RendezvousSuperseder()
        withUnsafePointer(to: rendezvous) { rendezvousPointer in
          superseder.rendezvous = rendezvousPointer
          remoteHardware.readHook = superseder.supersede
          let outcome = deepServeClockRefresh(
            on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
            rendezvous: rendezvous)
          guard case .superseded(let staleTicket, let refresh) = outcome else {
            XCTFail("target service hid a superseded ticket: \(outcome)")
            return
          }
          XCTAssertEqual(staleTicket, 1)
          XCTAssertTrue(refresh.publicationsCurrent)
          XCTAssertTrue(superseder.attempted)
          XCTAssertEqual(rendezvous.requestedRefresh(on: 2), 3)
          XCTAssertEqual(rendezvous.completion(), .pending(3))
        }
      }
    }
  }

  func testAbandoningPublishedRefreshCancelsOnlyItsTicketAndAdmitsRepair() throws {
    try withRendezvous { rendezvous in
      let targets = [0, 1]
      let started = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(started, .pending(1))
      XCTAssertEqual(rendezvous.abandon(), .abandoned(ticket: 1, unacknowledged: 1))
      XCTAssertNil(rendezvous.requestedRefresh(on: 1))
      XCTAssertFalse(rendezvous.acknowledgeRefresh(on: 1, ticket: 1))
      XCTAssertEqual(rendezvous.completion(), .idle)
      XCTAssertEqual(rendezvous.abandon(), .idle)

      let retry = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(retry, .pending(3))
      XCTAssertEqual(rendezvous.requestedRefresh(on: 1), 3)
      XCTAssertFalse(rendezvous.acknowledgeRefresh(on: 1, ticket: 1))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: 3))
      XCTAssertEqual(rendezvous.completion(), .complete(3))
    }
  }

  func testAbandonmentAfterEveryAcknowledgmentCompletesInsteadOfDiscardingEvidence() throws {
    try withRendezvous { rendezvous in
      let targets = [0, 1]
      let started = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(started, .pending(1))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: 1))
      XCTAssertEqual(rendezvous.abandon(), .complete(1))
      XCTAssertEqual(rendezvous.completion(), .idle)

      let empty: [Int] = []
      let next = empty.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      XCTAssertEqual(next, .complete(3))
    }
  }

  /// Completion evidence is a captured-target scan. Even with a machine-sized
  /// CPU table, polling a sparse 128-CPU transition does not scan the other
  /// 1,920 CPUs. This benchmark keeps that complexity contract executable.
  func testClockRefreshCompletionBenchmarkScansOnlyCapturedTargets() throws {
    try withRendezvous(cpuCount: 2_048) { rendezvous in
      var targets: [Int] = []
      for position in 0..<128 { targets.append(position * 16) }
      XCTAssertEqual(targets.first, 0)
      let started = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      }
      guard case .pending(let ticket) = started else {
        XCTFail("sparse rendezvous did not start pending: \(started)")
        return
      }
      for cpu in targets.dropFirst().dropLast() {
        XCTAssertTrue(rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket))
      }
      withUnsafePointer(to: rendezvous) { rendezvousPointer in
        measure {
          for _ in 0..<128 {
            XCTAssertEqual(rendezvousPointer.pointee.completion(), .pending(ticket))
          }
        }
      }
    }
  }

  /// Resume repair must not be skipped when the new epoch needs exactly the
  /// compare value the lane believed was programmed before power was lost.
  /// Here both lanes believed compare 2000 was armed before the sleep, the
  /// hardware lost it, and the post-sleep epoch also needs compare 2000.
  func testMachineResumeDiscardsPreSleepComparatorBeliefOnEveryTarget() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 71))
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 72))
        XCTAssertEqual(
          lane.replanComparator(clock: clocks, hardware: &hardware),
          .armed(counter: 2_000, changed: true, uncertain: false))
        XCTAssertEqual(
          remoteLane.replanComparator(clock: clocks, hardware: &remoteHardware),
          .armed(counter: 2_000, changed: true, uncertain: false))
        XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))

        // Power loss removed the architectural programs but not the lanes'
        // bookkeeping. The resumed epoch begins at counter 1000 with Boot at
        // 1000 ns, so the 2000 ns Boot deadline needs compare 2000 again.
        hardware.programmed = nil
        remoteHardware.programmed = nil
        hardware.counter = 1_000
        remoteHardware.counter = 1_000
        var events: [String] = []
        hardware.programHook = { counter in events.append("localProgram(\(counter))") }
        remoteHardware.programHook = { counter in events.append("remoteProgram(\(counter))") }
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepResumeClockAndRefreshMachine(
            sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true },
            republishExternal: { _, _, _ in
              events.append("projection")
              return true
            })
        }
        guard case .pending(let ticket, let local) = started else {
          XCTFail("machine resume did not leave exact remote evidence pending: \(started)")
          return
        }
        XCTAssertEqual(
          local,
          DeepLaneClockRefresh(
            publicationsCurrent: true,
            comparator: .armed(counter: 2_000, changed: true, uncertain: false)))
        XCTAssertEqual(hardware.programmed, 2_000)

        let outcome = deepServeClockResumeRefresh(
          on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous,
          republishExternal: { _, _, _ in
            events.append("projection")
            return true
          })
        XCTAssertEqual(
          outcome,
          .acknowledged(
            ticket: ticket,
            refresh: DeepLaneClockRefresh(
              publicationsCurrent: true,
              comparator: .armed(counter: 2_000, changed: true, uncertain: false))))
        XCTAssertEqual(remoteHardware.programmed, 2_000)
        XCTAssertEqual(
          events,
          ["projection", "localProgram(2000)", "projection", "remoteProgram(2000)"])
        XCTAssertEqual(rendezvous.completion(), .complete(ticket))
        let time = try XCTUnwrap(clock.read(counter: { 1_000 }))
        XCTAssertEqual(time.monotonic, 0)
        XCTAssertEqual(time.boot, 1_000)
      }
    }
  }

  /// Typed UTC resume service makes wall-clock expiry machine evidence. A
  /// deadline 100 ns in the future before a 1,000 ns sleep is already closed
  /// in the resumed epoch, so the remote target acknowledges only after its
  /// refreshed projection becomes fire-now comparator evidence.
  func testTypedTargetResumeServiceMakesSleepExpiredUTCDeadlineImmediate() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        var utcSlots = Array(repeating: TimerSlot(), count: 4)
        try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
          guard var queue = DeepUTCTimerQueue(storage: utcStorage, identity: 77, wakesSystem: true)
          else {
            XCTFail("UTC queue refused valid fixed storage")
            return
          }
          XCTAssertTrue(clock.update(.stepUTC(10_000), counter: 0, authorizedBy: 7))
          let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
          let clocks = try XCTUnwrap(snapshot)
          _ = try XCTUnwrap(
            queue.arm(deadlineUTC: 10_100, clock: clocks, counter: 0,
              tolerance: .strict, cookie: 19))
          let source = try XCTUnwrap(remoteLane.registerDeadlineSource(token: 77, domain: .boot))
          XCTAssertTrue(queue.publish(into: &remoteLane, key: source, clock: clocks, counter: 0))
          _ = try XCTUnwrap(
            queue.refreshLaneAfterClockPublication(
              clock: clock, into: &remoteLane, key: source, hardware: &remoteHardware))
          XCTAssertEqual(remoteHardware.programmed, 100)

          XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
          // The machine suspend composition disarms every comparator before
          // parking, and power loss removes any architectural program either
          // way: no pre-sleep compare word survives into the resumed epoch.
          hardware.programmed = nil
          remoteHardware.programmed = nil
          hardware.counter = 1_000
          remoteHardware.counter = 1_000
          let targets = [0, 2]
          let started = targets.withUnsafeBufferPointer { targetBuffer in
            deepResumeClockAndRefreshMachine(
              sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
              authorizedBy: 9, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer,
              kick: { _, _ in true })
          }
          guard case .pending(let ticket, _) = started else {
            XCTFail("machine resume did not leave the remote target pending: \(started)")
            return
          }

          let outcome = queue.serveClockResumeRefresh(
            on: 2, clock: clock, into: &remoteLane, key: source,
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

  func testMachineResumeWithWrongPowerResourcePublishesNothingAndRequestsNoCpu() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
      hardware.counter = 1_000
      let targets = [0, 2]
      var kicked = false
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepResumeClockAndRefreshMachine(
          sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in
            kicked = true
            return true
          })
      }
      XCTAssertEqual(result, .rejected)
      XCTAssertFalse(kicked)
      XCTAssertNil(clock.read(counter: { 1_000 }))
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testMachineResumeRequiresTheInitiatorInTheTargetSetBeforePublishing() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
      let targets = [2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepResumeClockAndRefreshMachine(
          sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in true })
      }
      XCTAssertEqual(result, .invalid)
      XCTAssertNil(clock.read(counter: { 0 }))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testMachineResumeInterruptFormKeepsPublicationProgramAndKicksInsideTheMask() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 73))
      XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
      hardware.counter = 1_000
      var events: [String] = []
      hardware.readHook = { events.append("read") }
      hardware.programHook = { counter in events.append("program(\(counter))") }
      let targets = [0, 2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepResumeClockAndRefreshMachineInterrupts(
          sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, ticket in
            events.append("kick(\(cpu),\(ticket))")
            return true
          },
          mask: {
            events.append("mask")
            return 91
          },
          restore: { ticket in
            events.append("restore(\(ticket))")
          })
      }
      guard case .pending = result else {
        XCTFail("machine resume did not start pending: \(result)")
        return
      }
      XCTAssertEqual(events.first, "mask")
      XCTAssertEqual(events.last, "restore(91)")
      guard let kickIndex = events.firstIndex(of: "kick(2,1)"),
        let programIndex = events.firstIndex(of: "program(2000)"),
        let maskIndex = events.firstIndex(of: "mask"),
        let restoreIndex = events.firstIndex(of: "restore(91)")
      else {
        XCTFail("missing interrupt ordering evidence in \(events)")
        return
      }
      XCTAssertLessThan(maskIndex, programIndex)
      XCTAssertLessThan(programIndex, kickIndex)
      XCTAssertLessThan(kickIndex, restoreIndex)
    }
  }

  func testResumeTargetServiceInterruptsProgramsAndAcknowledgesBeforeRestoring() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 74))
        XCTAssertTrue(clock.suspend(counter: 0, authorizedBy: 9))
        hardware.counter = 1_000
        remoteHardware.counter = 1_000
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepResumeClockAndRefreshMachine(
            sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, _) = started else {
          XCTFail("machine resume did not leave the remote target pending: \(started)")
          return
        }
        var events: [String] = []
        remoteHardware.programHook = { counter in events.append("program(\(counter))") }
        let outcome = deepServeClockResumeRefreshInterrupts(
          on: 2, clock: clock, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous,
          mask: {
            events.append("mask")
            return 91
          },
          restore: { interruptTicket in
            events.append("restore(\(interruptTicket))")
            XCTAssertEqual(rendezvous.completion(), .complete(ticket))
          })
        guard case .acknowledged(let acknowledgedTicket, _) = outcome else {
          XCTFail("resume target service did not acknowledge: \(outcome)")
          return
        }
        XCTAssertEqual(acknowledgedTicket, ticket)
        XCTAssertEqual(events.first, "mask")
        XCTAssertEqual(events.last, "restore(91)")
        guard let programIndex = events.firstIndex(of: "program(2000)"),
          let maskIndex = events.firstIndex(of: "mask"),
          let restoreIndex = events.firstIndex(of: "restore(91)")
        else {
          XCTFail("missing target interrupt ordering evidence in \(events)")
          return
        }
        XCTAssertLessThan(maskIndex, programIndex)
        XCTAssertLessThan(programIndex, restoreIndex)
      }
    }
  }

  func testMachineSuspendDisarmsEveryCapturedComparatorBeforeCompletion() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 81))
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 82))
        XCTAssertEqual(
          lane.replanComparator(clock: clocks, hardware: &hardware),
          .armed(counter: 2_000, changed: true, uncertain: false))
        XCTAssertEqual(
          remoteLane.replanComparator(clock: clocks, hardware: &remoteHardware),
          .armed(counter: 2_000, changed: true, uncertain: false))

        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepSuspendClockAndDisarmMachine(
            clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, let localDisarmed) = started else {
          XCTFail("machine suspend did not leave exact remote evidence pending: \(started)")
          return
        }
        XCTAssertTrue(localDisarmed)
        XCTAssertNil(hardware.programmed)
        XCTAssertNil(clock.read(counter: { 0 }))
        XCTAssertEqual(rendezvous.requestedRefresh(on: 2), ticket)

        let outcome = deepServeClockSuspend(
          on: 2, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous)
        XCTAssertEqual(
          outcome, .acknowledged(ticket: ticket, comparatorDisarmed: true))
        XCTAssertNil(remoteHardware.programmed)
        XCTAssertEqual(rendezvous.completion(), .complete(ticket))
      }
    }
  }

  func testMachineSuspendDeliveryRefusalKeepsTheIrreversibleTicketRetriable() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 500, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 83))
        XCTAssertEqual(
          remoteLane.replanComparator(clock: clocks, hardware: &remoteHardware),
          .armed(counter: 500, changed: true, uncertain: false))

        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepSuspendClockAndDisarmMachine(
            clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in false })
        }
        XCTAssertEqual(
          started, .deliveryRefused(ticket: 1, cpu: 2, localDisarmed: false))
        XCTAssertEqual(rendezvous.completion(), .pending(1))
        XCTAssertEqual(rendezvous.requestedRefresh(on: 2), 1)

        var kicks: [String] = []
        let delivery = rendezvous.retryDelivery { cpu, ticket in
          kicks.append("\(cpu):\(ticket)")
          return true
        }
        XCTAssertEqual(delivery, .pending(1))
        XCTAssertEqual(kicks, ["2:1"])
        XCTAssertEqual(
          deepServeClockSuspend(
            on: 2, lane: &remoteLane, hardware: &remoteHardware,
            rendezvous: rendezvous),
          .acknowledged(ticket: 1, comparatorDisarmed: true))
        XCTAssertEqual(rendezvous.completion(), .complete(1))
      }
    }
  }

  func testMachineSuspendRejectsWrongPowerResourceBeforeAnyDisarmOrRequest() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let targets = [0, 2]
      var kicked = false
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepSuspendClockAndDisarmMachine(
          clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 7, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in
            kicked = true
            return true
          })
      }
      XCTAssertEqual(result, .rejected)
      XCTAssertFalse(kicked)
      XCTAssertNotNil(clock.read(counter: { 0 }))
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testMachineSuspendRequiresTheInitiatorInTheTargetSetBeforePublishing() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let targets = [2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepSuspendClockAndDisarmMachine(
          clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { _, _ in true })
      }
      XCTAssertEqual(result, .invalid)
      XCTAssertNotNil(clock.read(counter: { 0 }))
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
    }
  }

  func testMachineSuspendInterruptFormKeepsPublicationDisarmAndKicksInsideTheMask() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 84))
      XCTAssertEqual(
        lane.replanComparator(clock: clocks, hardware: &hardware),
        .armed(counter: 2_000, changed: true, uncertain: false))
      var events: [String] = []
      hardware.readHook = { events.append("read") }
      hardware.cancelHook = { events.append("cancel") }
      let targets = [0, 2]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        deepSuspendClockAndDisarmMachineInterrupts(
          clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, rendezvous: rendezvous,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, ticket in
            events.append("kick(\(cpu),\(ticket))")
            return true
          },
          mask: {
            events.append("mask")
            return 91
          },
          restore: { ticket in
            events.append("restore(\(ticket))")
          })
      }
      guard case .pending = result else {
        XCTFail("machine suspend did not start pending: \(result)")
        return
      }
      XCTAssertEqual(
        events, ["mask", "read", "cancel", "kick(2,1)", "restore(91)"])
    }
  }

  func testSuspendTargetServiceInterruptsDisarmsAndAcknowledgesBeforeRestoring() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 85))
        XCTAssertEqual(
          remoteLane.replanComparator(clock: clocks, hardware: &remoteHardware),
          .armed(counter: 2_000, changed: true, uncertain: false))
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepSuspendClockAndDisarmMachine(
            clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, _) = started else {
          XCTFail("machine suspend did not leave the remote target pending: \(started)")
          return
        }
        var events: [String] = []
        remoteHardware.cancelHook = { events.append("cancel") }
        let outcome = deepServeClockSuspendInterrupts(
          on: 2, lane: &remoteLane, hardware: &remoteHardware,
          rendezvous: rendezvous,
          mask: {
            events.append("mask")
            return 91
          },
          restore: { interruptTicket in
            events.append("restore(\(interruptTicket))")
            XCTAssertEqual(rendezvous.completion(), .complete(ticket))
          })
        XCTAssertEqual(
          outcome, .acknowledged(ticket: ticket, comparatorDisarmed: true))
        XCTAssertEqual(events, ["mask", "cancel", "restore(91)"])
      }
    }
  }

  func testSuspendTargetServiceReportsSupersessionWithoutRearming() throws {
    try withClockLaneAndRendezvous { clock, lane, hardware, rendezvous in
      try withRemoteClockLane { remoteLane in
        var remoteHardware = RendezvousTransitionHardware()
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          remoteLane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 86))
        XCTAssertEqual(
          remoteLane.replanComparator(clock: clocks, hardware: &remoteHardware),
          .armed(counter: 2_000, changed: true, uncertain: false))
        let targets = [0, 2]
        let started = targets.withUnsafeBufferPointer { targetBuffer in
          deepSuspendClockAndDisarmMachine(
            clock: &clock, lane: &lane, hardware: &hardware,
            authorizedBy: 9, rendezvous: rendezvous,
            initiatingCpu: 0, targets: targetBuffer,
            kick: { _, _ in true })
        }
        guard case .pending(let ticket, _) = started else {
          XCTFail("machine suspend did not leave the remote target pending: \(started)")
          return
        }
        withUnsafePointer(to: rendezvous) { rendezvousPointer in
          remoteHardware.cancelHook = {
            _ = rendezvousPointer.pointee.abandon()
          }
          let outcome = deepServeClockSuspend(
            on: 2, lane: &remoteLane, hardware: &remoteHardware,
            rendezvous: rendezvous)
          XCTAssertEqual(
            outcome, .superseded(ticket: ticket, comparatorDisarmed: true))
        }
        XCTAssertNil(remoteHardware.programmed)
        XCTAssertNil(rendezvous.requestedRefresh(on: 2))
        XCTAssertEqual(rendezvous.completion(), .idle)
      }
    }
  }

  /// Delivery retry evidence is a captured-target scan. Even with a
  /// machine-sized CPU table, retrying a sparse 128-CPU suspend generation
  /// does not scan the other 1,920 CPUs.
  func testClockRefreshDeliveryRetryBenchmarkScansOnlyCapturedTargets() throws {
    try withRendezvous(cpuCount: 2_048) { rendezvous in
      var targets: [Int] = []
      for position in 0..<128 { targets.append(position * 16) }
      XCTAssertEqual(targets.first, 0)
      let started = targets.withUnsafeBufferPointer { targetBuffer in
        rendezvous.beginIrreversibleAfterPublication(
          initiatingCpu: 0, targets: targetBuffer,
          publish: { true }, refreshLocal: { _ in }, kick: { _, _ in true })
      }
      guard case .pending(let ticket) = started else {
        XCTFail("sparse irreversible rendezvous did not start pending: \(started)")
        return
      }
      withUnsafePointer(to: rendezvous) { rendezvousPointer in
        measure {
          for _ in 0..<128 {
            XCTAssertEqual(
              rendezvousPointer.pointee.retryDelivery { _, _ in true },
              .pending(ticket))
          }
        }
      }
    }
  }
}
