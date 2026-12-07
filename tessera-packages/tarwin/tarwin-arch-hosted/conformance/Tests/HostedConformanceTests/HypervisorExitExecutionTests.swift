import XCTest

@testable import HostedConformance

/// Executes the exact hosted hypervisor rows added for section 23.3 and
/// section 23.4. Each assertion is behavioral evidence from a fresh machine:
/// the guest either reaches the architectural boundary and returns the fixed
/// row, or the test fails with that row's own summary.
final class HypervisorExitExecutionTests: XCTestCase {
  private func run(_ key: String, behavior: String) {
    guard let kase = allHostedCases().first(where: { $0.key == key }) else {
      XCTFail("no \(key) case in the registry")
      return
    }
    let result = HostedRunner().run(kase)
    XCTAssertEqual(result.outcome.status, .pass, "\(key) wrong: \(result.outcome.summary)")
    XCTAssertEqual(
      result.outcome.rows.last,
      "hypervisor-behavior\t\(behavior)\tcompleted-passed")
  }

  func testMMIOExitPreservesAccessEvidenceAndCompletion() {
    run("hv.exit.mmio", behavior: "exit-mmio")
  }

  func testHypercallExitPreservesArchitectureEvidenceAndContinuation() {
    run("hv.exit.hypercall", behavior: "exit-hypercall")
  }

  func testSystemRegisterExitsPreserveDirectionAndRegisterEvidence() {
    run("hv.exit.system-register", behavior: "exit-system-register")
  }

  func testWaitExitCompletesWhenAnInterruptBecomesPending() {
    run("hv.exit.wait", behavior: "exit-wait")
  }

  func testExceptionExitCarriesTheExactStoppedProgramCounter() {
    run("hv.exit.exception", behavior: "exit-exception")
  }

  func testBreakpointExitIsDebugEvidence() {
    run("hv.exit.debug", behavior: "exit-debug")
  }

  func testShutdownAndResetRemainDistinctTerminalExits() {
    run("hv.exit.shutdown-reset", behavior: "exit-shutdown-reset")
  }

  func testX64PortIOExitsCarryPortDirectionWidthAndCompletion() {
    run("hv.exit.port-io", behavior: "exit-port-io")
  }

  func testArchitecturalTimerOffsetIsObservableByTheGuest() {
    run("hv.timer-offset", behavior: "timer-offset")
  }

  func testX64TscScalingComposesBeforeOffset() {
    run("hv.tsc-offset-scale", behavior: "tsc-offset-scale")
  }

  func testUnmapShootsDownATranslationCachedOnAnotherCPU() {
    run("hv.remote-shootdown", behavior: "remote-shootdown")
  }

  func testMessageRoutingDeliversDirectlyIntoTheGuestFile() {
    run("hv.interrupt-routing", behavior: "interrupt-routing")
  }
}
