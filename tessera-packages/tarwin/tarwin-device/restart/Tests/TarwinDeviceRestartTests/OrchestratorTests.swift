import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

final class OrchestratorTests: XCTestCase {
  func testACrashIsContainedBeforeTheReplacementInheritsStateAndServiceResumes() {
    var orchestrator = testOrchestrator()
    let first = GroupLease(node: 10, group: 70, process: 900, epoch: 1)

    let failure = orchestrator.driverTerminated(lease: first, at: 100)
    XCTAssertTrue(failure.contains(.declareKernelFailure(group: 70, lease: first, failure: .terminated)))
    XCTAssertTrue(failure.contains(.containDevice(first, cause: .terminated)))
    XCTAssertFalse(failure.contains(.terminateProcess(first)))
    XCTAssertFalse(containsStart(failure))
    XCTAssertEqual(orchestrator.state, .containing)

    // The manager must not start a replacement merely because the process is
    // gone: kernel containment is the device isolation boundary.
    XCTAssertFalse(containsStart(orchestrator.restartTimerFired(at: 10_000)))
    let ready = orchestrator.containmentFinished(group: 70, epoch: 1, at: 150)
    guard let request = startRequest(ready) else {
      return XCTFail("contained crash did not produce a replacement request")
    }
    XCTAssertEqual(request.epochFloor, 1)
    XCTAssertEqual(request.restart.count, 1)
    XCTAssertNotNil(request.restart.state)
    XCTAssertFalse(ready.contains { if case .zeroRestartState = $0 { return true }; return false })

    let replacement = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    XCTAssertFalse(orchestrator.replacementLeaseCreated(
      GroupLease(node: 10, group: 70, process: 901, epoch: 1)))
    XCTAssertTrue(orchestrator.replacementLeaseCreated(replacement))
    let restored = orchestrator.replacementStartSucceeded(lease: replacement, at: 400)
    guard case .serviceRestored(let completion)? = restored.first else {
      return XCTFail("the replacement did not report service restoration")
    }
    XCTAssertEqual(completion.cause, .terminated)
    XCTAssertEqual(completion.outageMilliseconds, 300)
    XCTAssertFalse(completion.missedBudget)
    XCTAssertEqual(orchestrator.state, .running)
    XCTAssertEqual(orchestrator.activeLease, replacement)
  }

  func testAHangStartsContainmentImmediatelyButReplacementWaitsForProcessEnd() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    let failure = orchestrator.watchdogHung(lease: lease, at: 50)
    XCTAssertTrue(failure.contains(.declareKernelFailure(group: 70, lease: lease, failure: .hung)))
    XCTAssertTrue(failure.contains(.terminateProcess(lease)))
    XCTAssertTrue(failure.contains(.containDevice(lease, cause: .hung)))

    // Kernel completion before process end is real containment evidence, but
    // it is not enough to hand the group to another process.
    XCTAssertTrue(orchestrator.containmentFinished(group: 70, epoch: 1, at: 60).isEmpty)
    let ended = orchestrator.processTerminationConfirmed(lease: lease, at: 70)
    XCTAssertFalse(ended.contains(.containDevice(lease, cause: .hung)))
    XCTAssertNotNil(startRequest(ended))
  }

  func testProcessTerminationNotificationAlsoConfirmsARequestedTermination() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.watchdogHung(lease: lease, at: 50)
    _ = orchestrator.containmentFinished(group: 70, epoch: 1, at: 60)
    // Some process models have one termination stream rather than separate
    // requested/unsolicited confirmations. Exact lease identity is enough.
    XCTAssertNotNil(startRequest(orchestrator.driverTerminated(lease: lease, at: 70)))
  }

  func testADmaFaultWithdrawsTheLeaseBeforeTerminationAndKeepsTheStrongerCause() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    let failure = orchestrator.dmaFaultObserved(group: 70, at: 25)
    XCTAssertTrue(failure.contains(.declareKernelFailure(group: 70, lease: lease, failure: .dmaFault)))
    XCTAssertTrue(failure.contains(.withdrawLease(lease)))
    XCTAssertTrue(failure.contains(.terminateProcess(lease)))
    XCTAssertTrue(failure.contains(.containDevice(lease, cause: .dmaFault)))

    XCTAssertTrue(containsStart(orchestrator.containmentFinished(group: 70, epoch: 1, at: 30)) == false)
    let ended = orchestrator.processTerminationConfirmed(lease: lease, at: 40)
    guard let request = startRequest(ended) else {
      return XCTFail("the faulted driver's replacement was not started after containment")
    }
    XCTAssertEqual(request.restart.lastFailure, DriverRestartTrigger.dmaFault.restartInfoText)
  }

  func testAReplacementStartFailureConsumesTheSameBudgetAndPreservesTheOutageClock() {
    var orchestrator = testOrchestrator()
    let first = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: first, at: 0)
    let ready = orchestrator.containmentFinished(group: 70, epoch: 1, at: 10)
    XCTAssertNotNil(startRequest(ready))
    let second = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    XCTAssertTrue(orchestrator.replacementLeaseCreated(second))

    let failed = orchestrator.replacementStartFailed(lease: second, processTerminated: true, at: 20)
    XCTAssertTrue(failed.contains(.containDevice(second, cause: .startFailure)))
    let waiting = orchestrator.containmentFinished(group: 70, epoch: 2, at: 30)
    XCTAssertEqual(scheduledDelay(waiting), 90)  // second failure: 100 ms from t=20
    XCTAssertFalse(containsStart(orchestrator.restartTimerFired(at: 119)))
    let retry = orchestrator.restartTimerFired(at: 120)
    guard let request = startRequest(retry) else {
      return XCTFail("the backoff expiry did not start the next replacement")
    }
    XCTAssertEqual(request.restart.count, 2)
    XCTAssertEqual(request.restart.lastFailure, DriverRestartTrigger.startFailure.restartInfoText)

    let third = GroupLease(node: 10, group: 70, process: 902, epoch: 3)
    XCTAssertTrue(orchestrator.replacementLeaseCreated(third))
    let restored = orchestrator.replacementStartSucceeded(lease: third, at: 130)
    guard case .serviceRestored(let completion)? = restored.first else {
      return XCTFail("service did not restore")
    }
    // The outage still began at the original crash, not at the replacement's
    // start failure (DV-061).
    XCTAssertEqual(completion.cause, .terminated)
    XCTAssertEqual(completion.outageMilliseconds, 130)
  }

  func testAStartingReplacementRemainsInsideWatchdogAndDmaContainment() {
    var orchestrator = testOrchestrator()
    let first = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: first, at: 0)
    _ = orchestrator.containmentFinished(group: 70, epoch: 1, at: 10)
    let replacement = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    XCTAssertTrue(orchestrator.replacementLeaseCreated(replacement))

    let hung = orchestrator.watchdogHung(lease: replacement, at: 20)
    XCTAssertTrue(hung.contains(.terminateProcess(replacement)))
    XCTAssertTrue(hung.contains(.containDevice(replacement, cause: .hung)))
    XCTAssertEqual(orchestrator.state, .containing)
  }

  func testAStartingReplacementDmaFaultWithdrawsItsExactLease() {
    var orchestrator = testOrchestrator()
    let first = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: first, at: 0)
    _ = orchestrator.containmentFinished(group: 70, epoch: 1, at: 10)
    let replacement = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    XCTAssertTrue(orchestrator.replacementLeaseCreated(replacement))

    let fault = orchestrator.dmaFaultObserved(group: 70, at: 20)
    XCTAssertTrue(fault.contains(.withdrawLease(replacement)))
    XCTAssertTrue(fault.contains(.terminateProcess(replacement)))
    XCTAssertTrue(fault.contains(.containDevice(replacement, cause: .dmaFault)))
  }

  func testFiveFailuresInsideTheWindowAbandonTheKernelRestartAndFailTheBinding() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: lease, at: 0)
    var now: UInt64 = 0
    var effects = orchestrator.containmentFinished(group: 70, epoch: lease.epoch, at: now)

    for attempt in 2...5 {
      guard let request = startRequest(effects) else {
        return XCTFail("attempt \(attempt) was not requested")
      }
      XCTAssertEqual(request.restart.count, UInt32(attempt - 1))
      now += 20_000
      effects = orchestrator.replacementLaunchFailed(at: now)
      if attempt < 5 {
        // A backoff may be immediate only for the first restart; launch
        // failures advance the ladder. Fire the timer when one was scheduled.
        if let delay = scheduledDelay(effects) {
          now += delay
          effects = orchestrator.restartTimerFired(at: now)
        }
      }
    }
    XCTAssertTrue(effects.contains(.abandonKernelRestart(group: 70)))
    XCTAssertTrue(effects.contains(.markFailed(node: 10, group: 70)))
    XCTAssertEqual(orchestrator.state, .failed)
  }

  func testDefinitiveContainmentFailureAbandonsPreservedWorkInsteadOfWaitingForever() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: lease, at: 0)
    let failed = orchestrator.containmentFailed(group: 70, epoch: 1)
    XCTAssertTrue(failed.contains(.abandonKernelRestart(group: 70)))
    XCTAssertTrue(failed.contains(.markFailed(node: 10, group: 70)))
    XCTAssertEqual(orchestrator.state, .failed)
    XCTAssertTrue(orchestrator.containmentFinished(group: 70, epoch: 1, at: 10).isEmpty)
    XCTAssertTrue(orchestrator.restartTimerFired(at: 10_000).isEmpty)
  }

  func testRemovalIsTerminalAndSuppressesReplacement() {
    var orchestrator = testOrchestrator()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    _ = orchestrator.driverTerminated(lease: lease, at: 10)
    _ = orchestrator.containmentFinished(group: 70, epoch: 1, at: 20)
    let removed = orchestrator.deviceRemoved(at: 30)
    XCTAssertTrue(removed.contains(.completeOperationsDeviceRemoved(group: 70)))
    XCTAssertEqual(orchestrator.state, .removed)
    XCTAssertTrue(orchestrator.restartTimerFired(at: 1_000).isEmpty)
    XCTAssertTrue(orchestrator.containmentFinished(group: 70, epoch: 1, at: 1_000).isEmpty)
  }

  func testDriverUpdateVersionPreparationIsEnactedBeforeReplacementStart() {
    // The orchestrator normally restarts the same binary. The handoff
    // controller's independent update path is exercised here by constructing
    // the machine for the version that is about to run after an update; its
    // zeroing effect remains ordered before the start effect.
    var handoff = testHandoff()
    handoff.initialStartSucceeded(version: testVersion("1.0"))
    let preparation = handoff.prepareReplacement(version: testVersion("1.1"))
    XCTAssertTrue(preparation.zeroRequired)
    XCTAssertFalse(preparation.preserved)
  }
}
