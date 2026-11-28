import HostedConformance
import XCTest

// The suites' behavior against the production kernel packages: the object
// population matches the sealed vocabulary, handle lifetime holds, and the
// scheduling behaviors the machine observed are the ones section 12
// requires. A failure here is evidence against the kernel package, not the
// harness — which is exactly what the conformance exists to report.
final class SuiteExecutionTests: XCTestCase {
  private func run(_ key: String) -> HostedCaseResult {
    guard let kase = allHostedCases().first(where: { $0.key == key }) else {
      XCTFail("no case \(key) in the registry")
      fatalError()
    }
    return HostedRunner().run(kase)
  }

  func testObjectPopulationMatchesTheSealedVocabulary() {
    let result = run("objects.types-rights-signals")
    // The rows exist whatever the outcome; the outcome must be pass because
    // TarwinObject implements the object model of sections 3 and 4.
    XCTAssertEqual(
      result.outcome.status, .pass,
      "object population wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-type\t17\treserved-rejected") })
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-right\t0\tenforced") })
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-signal\t24\tobserved") })
  }

  func testHandleLifetimeHolds() {
    let result = run("objects.handle-lifetime")
    XCTAssertEqual(
      result.outcome.status, .pass, "handle lifetime wrong: \(result.outcome.summary)")
  }

  func testRingSemanticsHold() {
    let result = run("objects.ring-semantics")
    XCTAssertEqual(
      result.outcome.status, .pass, "ring semantics wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("ring-behavior\tstride-64-ordered-capacity-notifications\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("ring-behavior\thostile-cursor-fails-closed\tcompleted-passed")
      })
  }

  func testPortCompletionSemanticsHold() {
    let result = run("objects.port-completion-semantics")
    XCTAssertEqual(
      result.outcome.status, .pass, "port semantics wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("port-completion\tcompletion-ring-backpressure-no-loss\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("port-completion\tclose-disarms-and-invalidates\tcompleted-passed")
      })
  }

  func testSystemCallDispatchSemanticsHold() {
    let result = run("syscalls.dispatch-origin-arguments")
    XCTAssertEqual(
      result.outcome.status, .pass, "system-call dispatch wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tvalid-register-call-observer-pairing\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tx64-user-argument-tail\tcompleted-passed")
      })
  }

  func testUserCopyFaultIsolationHolds() {
    let result = run("syscalls.user-copy-fault-isolation")
    XCTAssertEqual(
      result.outcome.status, .pass, "user copies wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\trange-preflight-and-input-zeroing\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tprovider-composed-tail-copy\tcompleted-passed")
      })
  }

  func testChannelMessageSemanticsHold() {
    let result = run("objects.channel-message-semantics")
    XCTAssertEqual(
      result.outcome.status, .pass, "channel messages wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("channel-message\tfifo-byte-quota-wrap-and-signals\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("channel-message\thandles-move-exactly-once-atomically\tcompleted-passed")
      })
  }

  func testChannelCompletionCancellationAndPeerDeathHold() {
    let result = run("objects.channel-completion-cancel-close")
    XCTAssertEqual(
      result.outcome.status, .pass,
      "channel completion ownership wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("channel-completion\tcancellation-completion-exactly-once\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("channel-completion\tpeer-close-completion-exactly-once\tcompleted-passed")
      })
  }

  func testSynchronousCallSemanticsHold() {
    let result = run("objects.synchronous-call-semantics")
    XCTAssertEqual(
      result.outcome.status, .pass, "synchronous calls wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("synchronous-call\tdirect-switch-charges-caller\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("synchronous-call\ttransaction-matching-exactly-once\tcompleted-passed")
      })
  }

  func testSchedulingPrecedenceHolds() {
    let result = run("sched.precedence-starvation")
    XCTAssertEqual(
      result.outcome.status, .pass, "precedence wrong: \(result.outcome.summary)")
  }

  func testSchedulingKernelFloatingPointHolds() {
    let result = run("sched.kernel-floating-point")
    XCTAssertEqual(
      result.outcome.status, .pass, "kernel floating point wrong: \(result.outcome.summary)")
  }

  func testSchedulingLazyExtendedVectorHolds() {
    let result = run("sched.lazy-extended-vector")
    XCTAssertEqual(
      result.outcome.status, .pass, "lazy extended vector wrong: \(result.outcome.summary)")
  }

  func testSchedulingFairnessHolds() {
    let result = run("sched.fairness")
    XCTAssertEqual(
      result.outcome.status, .pass, "fairness wrong: \(result.outcome.summary)")
  }

  func testDeadlineAdmissionHolds() {
    let result = run("sched.deadline-admission-budget")
    XCTAssertEqual(
      result.outcome.status, .pass, "deadline admission wrong: \(result.outcome.summary)")
  }

  func testInheritanceDonationHolds() {
    let result = run("sched.inheritance-donation")
    XCTAssertEqual(
      result.outcome.status, .pass, "donation wrong: \(result.outcome.summary)")
  }

  func testWorkIntervalHolds() {
    let result = run("sched.work-interval")
    XCTAssertEqual(
      result.outcome.status, .pass, "work interval wrong: \(result.outcome.summary)")
  }

  func testHeterogeneousPlacementHolds() {
    let result = run("sched.heterogeneous-placement")
    XCTAssertEqual(
      result.outcome.status, .pass, "placement wrong: \(result.outcome.summary)")
  }

  func testPreemptionCriticalSectionHolds() {
    let result = run("sched.preemption-critical-section")
    XCTAssertEqual(
      result.outcome.status, .pass, "preemption budget wrong: \(result.outcome.summary)")
  }
}
