import XCTest

@testable import VirtioGuest

final class NetMultiQueueTests: XCTestCase {
  func testQueueIndexArithmeticFollowsTheArchitectedInterleaving() {
    // §5.1.2: 0 receiveq1, 1 transmitq1, ..., 2(N-1) receiveqN,
    // 2(N-1)+1 transmitqN, 2N controlq.
    for pair: UInt32 in 0..<8 {
      XCTAssertEqual(NetQueueIndex.receive(pair: pair), pair * 2)
      XCTAssertEqual(NetQueueIndex.transmit(pair: pair), pair * 2 + 1)
    }
    // A four-pair device: controlq at 8, and it does not move when fewer
    // pairs are in use because N is max_virtqueue_pairs.
    XCTAssertEqual(NetQueueIndex.control(maximumPairs: 4), 8)
    XCTAssertEqual(NetQueueIndex.control(maximumPairs: 1), 2)
    XCTAssertEqual(NetQueueIndex.control(maximumPairs: 0x8000), 0x10000)
    XCTAssertNil(NetQueueIndex.control(maximumPairs: 0))
    XCTAssertNil(NetQueueIndex.control(maximumPairs: 0x8001))
  }

  func testPlanValidationRefusesMalformedEvidence() {
    XCTAssertNil(NetMultiQueue(maximum: 0, chosen: 1, controlQueue: true))
    XCTAssertNil(NetMultiQueue(maximum: 0x8001, chosen: 1, controlQueue: true))
    XCTAssertNil(NetMultiQueue(maximum: 4, chosen: 0, controlQueue: true))
    XCTAssertNil(NetMultiQueue(maximum: 4, chosen: 5, controlQueue: true))
    XCTAssertNil(
      NetMultiQueue(maximum: 0x8000, chosen: 33, controlQueue: true))
    // More than one chosen pair without a control queue can never activate.
    XCTAssertNil(NetMultiQueue(maximum: 4, chosen: 2, controlQueue: false))
    // A single pair needs no control queue: multiqueue stays disabled.
    XCTAssertNotNil(NetMultiQueue(maximum: 4, chosen: 1, controlQueue: false))
    // A device exposing more than the tracking ceiling is fine; the
    // composition simply never chooses above it.
    XCTAssertNotNil(NetMultiQueue(maximum: 0x8000, chosen: 32, controlQueue: true))
  }

  func testControlIndexFollowsTheDeviceMaximumNotTheChosenCount() {
    let plan = NetMultiQueue(maximum: 8, chosen: 2, controlQueue: true)!
    XCTAssertEqual(plan.controlIndex, 16)
    XCTAssertNil(NetMultiQueue(maximum: 8, chosen: 1, controlQueue: false)!.controlIndex)
  }

  func testActivationIsRefusedUntilEveryChosenQueueIsConfigured() {
    var plan = NetMultiQueue(maximum: 4, chosen: 2, controlQueue: true)!
    XCTAssertNil(plan.activation())
    XCTAssertFalse(plan.placedActivation())
    // Establishing queues outside the chosen set is rejected.
    XCTAssertFalse(plan.establishedReceive(pair: 2))
    XCTAssertFalse(plan.establishedTransmit(pair: 9))
    // Partial establishment never opens activation.
    XCTAssertTrue(plan.establishedReceive(pair: 0))
    XCTAssertTrue(plan.establishedTransmit(pair: 0))
    XCTAssertTrue(plan.establishedReceive(pair: 1))
    XCTAssertNil(plan.activation())
    XCTAssertFalse(plan.readyToActivate)
    XCTAssertTrue(plan.establishedTransmit(pair: 1))
    XCTAssertFalse(plan.readyToActivate)  // control queue still missing
    XCTAssertTrue(plan.establishedControl())
    XCTAssertTrue(plan.readyToActivate)
    XCTAssertEqual(plan.activation(), 2)
    // Activation is a query: asking twice before placement is the same
    // answer. Once the command is placed, no second command may activate
    // until the completion.
    XCTAssertEqual(plan.activation(), 2)
    XCTAssertTrue(plan.placedActivation())
    XCTAssertNil(plan.activation())
  }

  func testTransmitQueuesFollowThePlacedCommandExactly() {
    var plan = NetMultiQueue(maximum: 4, chosen: 3, controlQueue: true)!
    // Before any command only transmit queue zero is open.
    XCTAssertTrue(plan.transmitQueueOpen(0))
    XCTAssertFalse(plan.transmitQueueOpen(1))
    XCTAssertFalse(plan.transmitQueueOpen(2))
    for pair: UInt32 in 0..<3 {
      XCTAssertTrue(plan.establishedReceive(pair: pair))
      XCTAssertTrue(plan.establishedTransmit(pair: pair))
    }
    XCTAssertTrue(plan.establishedControl())
    XCTAssertEqual(plan.activation(), 3)
    XCTAssertTrue(plan.placedActivation())
    // Once placed, queues up to the commanded count are open even before the
    // acknowledgement — the specification keys the limit on the command.
    XCTAssertTrue(plan.transmitQueueOpen(0))
    XCTAssertTrue(plan.transmitQueueOpen(1))
    XCTAssertTrue(plan.transmitQueueOpen(2))
    // A queue outside the chosen set is never open: none was built.
    XCTAssertFalse(plan.transmitQueueOpen(3))
    XCTAssertEqual(plan.activePairs, 1)
    XCTAssertEqual(plan.requestedPairs, 3)
    // Acknowledged: the count is in force.
    XCTAssertTrue(plan.completeActivation(.ok))
    XCTAssertEqual(plan.activePairs, 3)
    XCTAssertNil(plan.requestedPairs)
    XCTAssertTrue(plan.transmitQueueOpen(2))
  }

  func testRefusedActivationKeepsTheSinglePairInForce() {
    var plan = NetMultiQueue(maximum: 2, chosen: 2, controlQueue: true)!
    XCTAssertTrue(plan.establishedReceive(pair: 0))
    XCTAssertTrue(plan.establishedTransmit(pair: 0))
    XCTAssertTrue(plan.establishedReceive(pair: 1))
    XCTAssertTrue(plan.establishedTransmit(pair: 1))
    XCTAssertTrue(plan.establishedControl())
    XCTAssertEqual(plan.activation(), 2)
    XCTAssertTrue(plan.placedActivation())
    XCTAssertTrue(plan.completeActivation(.refused))
    // Nothing changed in force; the queues the command opened by placement
    // close again with the refusal.
    XCTAssertEqual(plan.activePairs, 1)
    XCTAssertFalse(plan.transmitQueueOpen(1))
    XCTAssertTrue(plan.transmitQueueOpen(0))
  }

  func testMalformedCompletionClosesEveryTransmitQueue() {
    var plan = NetMultiQueue(maximum: 2, chosen: 2, controlQueue: true)!
    for pair: UInt32 in 0..<2 {
      XCTAssertTrue(plan.establishedReceive(pair: pair))
      XCTAssertTrue(plan.establishedTransmit(pair: pair))
    }
    XCTAssertTrue(plan.establishedControl())
    XCTAssertEqual(plan.activation(), 2)
    XCTAssertTrue(plan.placedActivation())
    XCTAssertTrue(plan.completeActivation(.invalid))
    XCTAssertTrue(plan.broken)
    XCTAssertFalse(plan.transmitQueueOpen(0))
    XCTAssertFalse(plan.transmitQueueOpen(1))
    XCTAssertNil(plan.activation())
  }

  func testSinglePairPlanNeverActivates() {
    var plan = NetMultiQueue(maximum: 4, chosen: 1, controlQueue: true)!
    XCTAssertFalse(plan.readyToActivate)  // the one pair is not built yet
    XCTAssertTrue(plan.establishedReceive(pair: 0))
    XCTAssertTrue(plan.establishedTransmit(pair: 0))
    XCTAssertTrue(plan.readyToActivate)
    XCTAssertNil(plan.activation())
    XCTAssertFalse(plan.placedActivation())
    // Transmit queue zero is the one pair and it is open without any command.
    XCTAssertTrue(plan.transmitQueueOpen(0))
    XCTAssertFalse(plan.transmitQueueOpen(1))
  }

  func testEstablishmentIsConstantCostAcrossTheTrackingCeiling() {
    // The whole 32-pair ceiling establishes and reads readiness without
    // scanning: this is behavioral evidence the mask covers every bit.
    var plan = NetMultiQueue(maximum: 0x8000, chosen: 32, controlQueue: true)!
    XCTAssertFalse(plan.readyToActivate)
    for pair: UInt32 in 0..<32 {
      XCTAssertTrue(plan.establishedReceive(pair: pair))
      XCTAssertTrue(plan.establishedTransmit(pair: pair))
    }
    XCTAssertFalse(plan.readyToActivate)
    XCTAssertTrue(plan.establishedControl())
    XCTAssertTrue(plan.readyToActivate)
    XCTAssertEqual(plan.activation(), 32)
    // The control index still follows the device maximum, not the ceiling.
    XCTAssertEqual(plan.controlIndex, 0x10000)
  }
}
