import TarwinDeviceKit
import XCTest

final class FamilySessionRecoveryTests: XCTestCase {
  private func plan() -> FamilySessionRecoveryPlan {
    FamilySessionRecoveryPlan(
      steps: [.streamFormat(7), .openHandle(3), .subscription(9)], gapStreams: [7])!
  }

  func testExactRecoverySequenceRetriesUncertaintyAndSignalsGapBeforeResume() {
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    XCTAssertEqual(recovery.driverFailed(generation: 2), [])
    XCTAssertEqual(recovery.driverFailed(generation: 1), [.closeEndpoint(generation: 1)])
    XCTAssertEqual(
      recovery.replacementAvailable(generation: 1, plan: plan()), [])
    XCTAssertEqual(
      recovery.replacementAvailable(generation: 2, plan: plan()),
      [.connectEndpoint(generation: 2)])

    XCTAssertEqual(
      recovery.connectFinished(generation: 2, result: .uncertain),
      [.connectEndpoint(generation: 2)])
    XCTAssertEqual(
      recovery.connectFinished(generation: 1, result: .success), [])
    XCTAssertEqual(
      recovery.connectFinished(generation: 2, result: .success),
      [.restore(item: .streamFormat(7), generation: 2)])

    XCTAssertEqual(
      recovery.restoreFinished(item: .streamFormat(7), generation: 2, result: .uncertain),
      [.restore(item: .streamFormat(7), generation: 2)])
    XCTAssertEqual(
      recovery.restoreFinished(item: .openHandle(3), generation: 2, result: .success), [])
    XCTAssertEqual(
      recovery.restoreFinished(item: .streamFormat(7), generation: 2, result: .success),
      [.restore(item: .openHandle(3), generation: 2)])
    XCTAssertEqual(
      recovery.restoreFinished(item: .openHandle(3), generation: 2, result: .success),
      [.restore(item: .subscription(9), generation: 2)])
    XCTAssertEqual(
      recovery.restoreFinished(item: .subscription(9), generation: 2, result: .success),
      [.signalOverrun(stream: 7, generation: 2)])

    XCTAssertEqual(
      recovery.overrunSignaled(stream: 7, generation: 2, delivered: false),
      [.signalOverrun(stream: 7, generation: 2)])
    XCTAssertEqual(
      recovery.overrunSignaled(stream: 7, generation: 2, delivered: true),
      [.resumeSession(generation: 2)])
    XCTAssertTrue(recovery.isRunning)
  }

  func testFailureDuringRecoveryDiscardsOldProgressAndReplaysFromFirstStep() {
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    _ = recovery.driverFailed(generation: 1)
    _ = recovery.replacementAvailable(generation: 2, plan: plan())
    _ = recovery.connectFinished(generation: 2, result: .success)
    XCTAssertEqual(
      recovery.restoreFinished(item: .streamFormat(7), generation: 2, result: .success),
      [.restore(item: .openHandle(3), generation: 2)])

    XCTAssertEqual(recovery.driverFailed(generation: 2), [.closeEndpoint(generation: 2)])
    // Late answers from the dead instance cannot advance or corrupt recovery.
    XCTAssertEqual(
      recovery.restoreFinished(item: .openHandle(3), generation: 2, result: .success), [])
    XCTAssertEqual(
      recovery.replacementAvailable(generation: 2, plan: plan()), [])
    XCTAssertEqual(
      recovery.replacementAvailable(generation: 3, plan: plan()),
      [.connectEndpoint(generation: 3)])
    XCTAssertEqual(
      recovery.connectFinished(generation: 3, result: .success),
      [.restore(item: .streamFormat(7), generation: 3)])
  }

  func testRejectedRestoreRestartsReplacementWithoutApplicationFailure() {
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    _ = recovery.driverFailed(generation: 1)
    _ = recovery.replacementAvailable(generation: 2, plan: plan())
    _ = recovery.connectFinished(generation: 2, result: .success)
    XCTAssertEqual(
      recovery.restoreFinished(item: .streamFormat(7), generation: 2, result: .rejected),
      [.closeEndpoint(generation: 2), .requestDriverRestart(generation: 2)])
    XCTAssertEqual(
      recovery.replacementAvailable(generation: 3, plan: plan()),
      [.connectEndpoint(generation: 3)])
  }

  func testRejectedConnectRequestsReplacementWithoutClosingAnUnopenedEndpoint() {
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    _ = recovery.driverFailed(generation: 1)
    _ = recovery.replacementAvailable(generation: 2, plan: plan())
    XCTAssertEqual(
      recovery.connectFinished(generation: 2, result: .rejected),
      [.requestDriverRestart(generation: 2)])
  }

  func testDeviceRemovedIsTerminalAndOnlyVisibleFailure() {
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    _ = recovery.driverFailed(generation: 1)
    _ = recovery.replacementAvailable(generation: 2, plan: plan())
    XCTAssertEqual(
      recovery.deviceRemoved(),
      [.closeEndpoint(generation: 2), .reportDeviceRemoved])
    XCTAssertTrue(recovery.isRemoved)
    XCTAssertEqual(recovery.replacementAvailable(generation: 3, plan: plan()), [])
    XCTAssertEqual(recovery.driverFailed(generation: 2), [])
    XCTAssertEqual(recovery.deviceRemoved(), [])
  }

  func testPlanRejectsMalformedOrAmbiguousInventory() {
    XCTAssertNil(FamilySessionRecovery(currentGeneration: 0))
    XCTAssertNil(FamilySessionRecoveryPlan(steps: [.streamFormat(0)], gapStreams: []))
    XCTAssertNil(
      FamilySessionRecoveryPlan(
        steps: [.streamFormat(7), .streamFormat(7)], gapStreams: []))
    XCTAssertNil(
      FamilySessionRecoveryPlan(
        steps: [.openHandle(7)], gapStreams: [7]))
    XCTAssertNil(
      FamilySessionRecoveryPlan(
        steps: [.streamFormat(7)], gapStreams: [0]))
    XCTAssertNil(
      FamilySessionRecoveryPlan(
        steps: [.streamFormat(7)], gapStreams: [7, 7]))
    XCTAssertNotNil(
      FamilySessionRecoveryPlan(
        steps: [.streamFormat(7), .openHandle(7), .subscription(7)], gapStreams: [7]))
  }

  func testMultipleStreamsSignalExactlyOnceInDeterministicOrder() {
    let multi = FamilySessionRecoveryPlan(
      steps: [.streamFormat(9), .streamFormat(4), .openHandle(2)], gapStreams: [9, 4])!
    XCTAssertEqual(multi.gapStreams, [4, 9])
    var recovery = FamilySessionRecovery(currentGeneration: 1)!
    _ = recovery.driverFailed(generation: 1)
    _ = recovery.replacementAvailable(generation: 2, plan: multi)
    _ = recovery.connectFinished(generation: 2, result: .success)
    _ = recovery.restoreFinished(item: .streamFormat(9), generation: 2, result: .success)
    _ = recovery.restoreFinished(item: .streamFormat(4), generation: 2, result: .success)
    XCTAssertEqual(
      recovery.restoreFinished(item: .openHandle(2), generation: 2, result: .success),
      [.signalOverrun(stream: 4, generation: 2)])
    XCTAssertEqual(
      recovery.overrunSignaled(stream: 4, generation: 2, delivered: true),
      [.signalOverrun(stream: 9, generation: 2)])
    XCTAssertEqual(
      recovery.overrunSignaled(stream: 9, generation: 2, delivered: true),
      [.resumeSession(generation: 2)])
  }
}
