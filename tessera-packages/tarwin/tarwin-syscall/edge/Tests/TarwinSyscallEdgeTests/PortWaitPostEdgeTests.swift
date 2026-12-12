import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class PortWaitPostEdgeTests: XCTestCase {
  // MARK: - Port.wait

  func testPortWaitPreflightPrecedesOutputPinning() {
    for (evidence, error) in [
      (PortAccessEndEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = assessPortWaitEdgeWire(
        preflight: evidence, output: .pinFaulted, locked: .missing,
        pinMatch: .mismatched, ring: .ringOwned, available: 3,
        deadline: .nonblocking, enrollment: .exhausted)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.preflightCapabilityResolution])
    }
  }

  func testPortWaitPinFaultPrecedesLockedResolution() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinFaulted, locked: .present,
      pinMatch: .samePort, ring: .ringless, available: 1,
      deadline: .open, enrollment: .enrolled)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution, .pinCompletionOutput])
  }

  func testPortWaitPinMismatchIsInvalidHandleBeforeRingEvidence() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinned, locked: .present,
      pinMatch: .mismatched, ring: .ringOwned, available: 1,
      deadline: .open, enrollment: .enrolled)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinCompletionOutput,
        .lockedResolutionAndPinMatch,
      ])
  }

  func testPortWaitRingOwnedPortIsBusyBeforeQueueEvidence() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinned, locked: .present,
      pinMatch: .samePort, ring: .ringOwned, available: 4,
      deadline: .open, enrollment: .enrolled)
    XCTAssertEqual(plan.outcome, .refused(.busy))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinCompletionOutput,
        .lockedResolutionAndPinMatch, .checkRingOwnership,
      ])
  }

  func testPortWaitAvailableCompletionsDequeueWithoutEnrolling() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinned, locked: .present,
      pinMatch: .samePort, ring: .ringless, available: 2,
      deadline: .nonblocking, enrollment: .exhausted)
    XCTAssertEqual(plan.outcome, .dequeued(count: 2))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinCompletionOutput,
        .lockedResolutionAndPinMatch, .checkRingOwnership,
        .dequeueAvailableCompletions,
      ])
  }

  func testPortWaitEmptyQueueNonblockingAndExpiredAreTimeoutBeforeEnrollment() {
    for deadline in [PortWaitDeadlineEvidence.nonblocking, .alreadyExpired] {
      let plan = assessPortWaitEdgeWire(
        preflight: .present, output: .pinned, locked: .present,
        pinMatch: .samePort, ring: .ringless, available: 0,
        deadline: deadline, enrollment: .enrolled)
      XCTAssertEqual(plan.outcome, .refused(.timeout))
      XCTAssertEqual(
        plan.steps,
        [
          .preflightCapabilityResolution, .pinCompletionOutput,
          .lockedResolutionAndPinMatch, .checkRingOwnership,
          .dequeueAvailableCompletions, .measureDeadline,
        ])
    }
  }

  func testPortWaitEnrollmentExhaustionIsOutOfMemory() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinned, locked: .present,
      pinMatch: .samePort, ring: .ringless, available: 0,
      deadline: .open, enrollment: .exhausted)
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
  }

  func testPortWaitOpenDeadlineEnrollsAtomically() {
    let plan = assessPortWaitEdgeWire(
      preflight: .present, output: .pinned, locked: .present,
      pinMatch: .samePort, ring: .ringless, available: 0,
      deadline: .open, enrollment: .enrolled)
    XCTAssertEqual(plan.outcome, .enrolledWaiter)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinCompletionOutput,
        .lockedResolutionAndPinMatch, .checkRingOwnership,
        .dequeueAvailableCompletions, .measureDeadline, .enrollWaiterAtomically,
      ])
  }

  func testPortWaitParkOutcomesOwnExactlyOneWake() {
    XCTAssertEqual(
      assessPortWaitParkOutcome(park: .woken, reattempt: .dequeued), .success)
    XCTAssertEqual(
      assessPortWaitParkOutcome(park: .woken, reattempt: .reenrolled), .stillBlocked)
    XCTAssertEqual(
      assessPortWaitParkOutcome(park: .woken, reattempt: .refused, reattemptError: .badState),
      .refusedWithWakePassed(.badState))
    XCTAssertEqual(
      assessPortWaitParkOutcome(park: .timeout, reattempt: .refused), .timedOut)
    XCTAssertEqual(
      assessPortWaitParkOutcome(park: .cancelled, reattempt: .dequeued), .cancelled)
  }

  // MARK: - Port.post

  func testPortPostPreflightPrecedesPacketCapture() {
    let plan = assessPortPostEdgeWire(
      preflight: .lackingRights, capture: .copyFaulted, locked: .missing,
      capacity: .full)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution])
  }

  func testPortPostCaptureFaultPrecedesLockedResolution() {
    let plan = assessPortPostEdgeWire(
      preflight: .present, capture: .copyFaulted, locked: .present,
      capacity: .room)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution, .capturePacket])
  }

  func testPortPostLockedReresolutionObservesCloseRace() {
    let plan = assessPortPostEdgeWire(
      preflight: .present, capture: .captured, locked: .missing,
      capacity: .room)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [.preflightCapabilityResolution, .capturePacket, .lockedCapabilityResolution])
  }

  func testPortPostFullPortIsBackpressureWithoutPublication() {
    let plan = assessPortPostEdgeWire(
      preflight: .present, capture: .captured, locked: .present,
      capacity: .full)
    XCTAssertEqual(plan.outcome, .refused(.shouldWait))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .capturePacket, .lockedCapabilityResolution,
        .measureCompletionCapacity,
      ])
  }

  func testPortPostSuccessPublishesAndWakesExactlyOne() {
    let plan = assessPortPostEdgeWire(
      preflight: .present, capture: .captured, locked: .present,
      capacity: .room)
    XCTAssertEqual(plan.outcome, .posted)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .capturePacket, .lockedCapabilityResolution,
        .measureCompletionCapacity, .publishAndWakeOne,
      ])
  }
}
