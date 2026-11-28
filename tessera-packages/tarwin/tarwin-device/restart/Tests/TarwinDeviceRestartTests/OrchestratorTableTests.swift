import TarwinDevice
import TarwinDeviceRestart
import XCTest

final class OrchestratorTableTests: XCTestCase {
  func testEventsResolveByNodeGroupProcessAndLeaseWithoutScanning() {
    var table = DriverRestartOrchestratorTable()
    XCTAssertTrue(table.insert(testOrchestrator(node: 10, group: 70, process: 900, epoch: 1)))
    XCTAssertTrue(table.insert(testOrchestrator(node: 11, group: 71, process: 901, epoch: 1)))
    XCTAssertEqual(table.count, 2)

    let hung = table.watchdogHung(process: 900, at: 10)
    XCTAssertEqual(hung.filter {
      if case .terminateProcess = $0 { return true }
      return false
    }.count, 1)
    XCTAssertEqual(table.orchestrator(for: 10)?.state, .containing)
    XCTAssertEqual(table.orchestrator(for: 11)?.state, .running)

    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    // Containment was ordered with the hang decision itself; the process-end
    // confirmation now only completes the replacement gate.
    XCTAssertTrue(table.processTerminationConfirmed(lease: lease, at: 20).isEmpty)
    XCTAssertFalse(containsStart(table.containmentFinished(group: 71, epoch: 1, at: 30)))
    XCTAssertTrue(containsStart(table.containmentFinished(group: 70, epoch: 1, at: 30)))
  }

  func testASharedProcessFailureRestartsEveryNodeItServes() {
    var table = DriverRestartOrchestratorTable()
    XCTAssertTrue(table.insert(testOrchestrator(node: 10, group: 70, process: 900, epoch: 1)))
    XCTAssertTrue(table.insert(testOrchestrator(node: 11, group: 71, process: 900, epoch: 1)))
    let effects = table.processTerminated(process: 900, at: 100)
    let contained = effects.filter {
      if case .containDevice = $0 { return true }
      return false
    }
    XCTAssertEqual(contained.count, 2)
    XCTAssertEqual(table.orchestrator(for: 10)?.state, .containing)
    XCTAssertEqual(table.orchestrator(for: 11)?.state, .containing)
  }

  func testReplacementLeaseIsIndexedAndStaleLeaseEventsDoNotReachTheReplacement() {
    var table = DriverRestartOrchestratorTable()
    XCTAssertTrue(table.insert(testOrchestrator()))
    let first = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = table.processTerminated(process: 900, at: 0)
    _ = table.processTerminationConfirmed(lease: first, at: 1)
    // A crash already has processEnded true; the duplicate confirmation is
    // ignored. Containment completion starts the replacement.
    _ = table.containmentFinished(group: 70, epoch: 1, at: 2)
    let replacement = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    XCTAssertTrue(table.replacementLeaseCreated(node: 10, lease: replacement))

    // The old process identity no longer owns the node's restart machine.
    XCTAssertTrue(table.watchdogHung(process: 900, at: 10).isEmpty)
    let restored = table.replacementStartSucceeded(lease: replacement, at: 20)
    XCTAssertEqual(restored.count, 1)
    XCTAssertEqual(table.orchestrator(for: 10)?.activeLease, replacement)
    XCTAssertTrue(table.processTerminationConfirmed(lease: first, at: 30).isEmpty)
  }
}
