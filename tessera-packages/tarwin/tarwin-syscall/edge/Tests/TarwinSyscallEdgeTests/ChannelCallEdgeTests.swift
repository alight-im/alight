import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

private func callPlan(
  channelPreflight: ChannelCallEndEvidence = .present,
  portPreflight: ChannelCallEndEvidence = .present,
  wireValid: Bool = true,
  portLocked: ChannelCallEndEvidence = .present,
  channelLocked: ChannelCallEndEvidence = .present,
  header: ChannelCallHeaderEvidence = .valid(transaction: 7),
  storage: ChannelCallReservationEvidence = .reserved,
  deadline: ChannelCallDeadlineEvidence = .open,
  transaction: ChannelCallTransactionEvidence = .fresh,
  endCapacity: ChannelCallReservationEvidence = .reserved,
  completionPair: ChannelCallCompletionPairEvidence = .paired,
  write: ChannelCallWriteEvidence = .accepted
) -> ChannelCallSubmissionPlan {
  assessChannelCallSubmissionWire(
    channelPreflight: channelPreflight, portPreflight: portPreflight,
    wireValid: wireValid, portLocked: portLocked, channelLocked: channelLocked,
    header: header, storage: storage, deadline: deadline, transaction: transaction,
    endCapacity: endCapacity, completionPair: completionPair, write: write)
}

final class ChannelCallEdgeTests: XCTestCase {
  func testChannelPreflightIsFirstAndBeforeThePort() {
    let plan = callPlan(channelPreflight: .lackingRights, portPreflight: .missing)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightChannelCapability])
    XCTAssertEqual(plan.completion, .noCompletion)
  }

  func testPortPreflightPrecedesWireValidation() {
    let plan = callPlan(portPreflight: .wrongType, wireValid: false)
    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(plan.steps, [.preflightChannelCapability, .preflightPortCapability])

    let wire = callPlan(wireValid: false)
    XCTAssertEqual(wire.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      wire.steps,
      [.preflightChannelCapability, .preflightPortCapability, .validateWireShape])
  }

  func testLockedResolutionsObserveCloseRacesInOrder() {
    let port = callPlan(portLocked: .missing)
    XCTAssertEqual(port.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      port.steps,
      [
        .preflightChannelCapability, .preflightPortCapability, .validateWireShape,
        .lockedPortReauthorization,
      ])

    let channel = callPlan(channelLocked: .wrongType)
    XCTAssertEqual(channel.outcome, .refused(.wrongType))
    XCTAssertEqual(
      channel.steps,
      [
        .preflightChannelCapability, .preflightPortCapability, .validateWireShape,
        .lockedPortReauthorization, .lockedChannelResolution,
      ])
  }

  func testMalformedHeaderPrecedesAnyReservation() {
    for header in [
      ChannelCallHeaderEvidence.unreadable, .malformed, .zeroTransaction,
    ] {
      let plan = callPlan(header: header, storage: .noSpace, transaction: .duplicate)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.completion, .noCompletion)
    }
  }

  func testStorageCapacityPrecedesEvenTheExpiredDeadline() {
    let plan = callPlan(storage: .noSpace, deadline: .alreadyExpired)
    XCTAssertEqual(plan.outcome, .capacityRefused)
    XCTAssertEqual(plan.completion, .noCompletion)
  }

  func testExpiredDeadlinePostsTheTimeoutCompletion() {
    let plan = callPlan(deadline: .alreadyExpired)
    XCTAssertEqual(plan.outcome, .taken)
    XCTAssertEqual(plan.completion, .timeoutCompletionPosted)
  }

  func testExpiredDeadlineWithFullCompletionCapacityIsCapacityRefusal() {
    let plan = callPlan(deadline: .alreadyExpired, completionPair: .exhausted)
    XCTAssertEqual(plan.outcome, .capacityRefused)
    XCTAssertEqual(plan.completion, .noCompletion)
  }

  func testDuplicateIsInvalidArgumentEvenBesideEndCapacity() {
    let plan = callPlan(transaction: .duplicate, endCapacity: .noSpace)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.completion, .noCompletion)
  }

  func testEndCapacityIsMeasuredAfterValidation() {
    let plan = callPlan(endCapacity: .noSpace)
    XCTAssertEqual(plan.outcome, .capacityRefused)
    XCTAssertEqual(plan.completion, .noCompletion)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightChannelCapability, .preflightPortCapability, .validateWireShape,
        .lockedPortReauthorization, .lockedChannelResolution, .validateRequestHeader,
        .reserveTransaction,
      ])
  }

  func testCompletionPairExhaustionAbandonsTheReservationExactly() {
    let plan = callPlan(completionPair: .exhausted)
    XCTAssertEqual(plan.outcome, .capacityRefused)
    XCTAssertEqual(plan.completion, .noCompletion)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightChannelCapability, .preflightPortCapability, .validateWireShape,
        .lockedPortReauthorization, .lockedChannelResolution, .validateRequestHeader,
        .reserveTransaction, .pairCompletionOperation,
      ])
  }

  func testAcceptedWriteLeavesTheCallInFlight() {
    let plan = callPlan()
    XCTAssertEqual(plan.outcome, .taken)
    XCTAssertEqual(plan.completion, .inFlight)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightChannelCapability, .preflightPortCapability, .validateWireShape,
        .lockedPortReauthorization, .lockedChannelResolution, .validateRequestHeader,
        .reserveTransaction, .pairCompletionOperation, .activateReservation,
        .writeRequest,
      ])
  }

  func testTransportFailureAfterActivationIsTheOneCompletion() {
    let plan = callPlan(write: .transportFailed(.peerClosed))
    XCTAssertEqual(plan.outcome, .taken)
    XCTAssertEqual(plan.completion, .transportCompletionPosted(.peerClosed))
  }
}
