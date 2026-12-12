import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class DebugCrashWireEdgeTests: XCTestCase {
  private func reporterPlan(
    handle: CrashReporterHandleEvidence = .writeChannelGranted,
    entitled: Bool = true,
    process: CrashReporterProcessEvidence = .live(
      freeRecordAvailable: true, alreadyRegistered: false)
  ) -> CrashReporterWirePlan {
    assessCrashReporterWire(handle: handle, entitled: entitled, process: process)
  }

  func testCrashReporterHandleResolutionPrecedesEntitlement() {
    for (evidence, error) in [
      (CrashReporterHandleEvidence.invalidHandle, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.accessDenied, .accessDenied),
    ] {
      let plan = reporterPlan(handle: evidence, entitled: false, process: .noExceptionSpace)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.resolveChannelHandle])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testCrashReporterEntitlementPrecedesExceptionSpaceEvidence() {
    let plan = reporterPlan(entitled: false, process: .noExceptionSpace)
    XCTAssertEqual(plan.outcome, .refused(.notEntitled))
    XCTAssertEqual(plan.steps, [.resolveChannelHandle, .askCrashReporterEntitlement])
    XCTAssertEqual(plan.ownership, .noMutation)
  }

  func testCrashReporterNoSpaceOrTerminatingProcessIsBadState() {
    for process in [CrashReporterProcessEvidence.noExceptionSpace, .terminating] {
      let plan = reporterPlan(process: process)
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(
        plan.steps,
        [.resolveChannelHandle, .askCrashReporterEntitlement, .inspectExceptionSpace])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testCrashReporterFirstRegistrationNeedsAFixedRecord() {
    let full = reporterPlan(
      process: .live(freeRecordAvailable: false, alreadyRegistered: false))
    XCTAssertEqual(full.outcome, .refused(.outOfMemory))
    XCTAssertEqual(full.ownership, .noMutation)

    let installed = reporterPlan(
      process: .live(freeRecordAvailable: true, alreadyRegistered: false))
    XCTAssertEqual(installed.outcome, .registered(replaced: false))
    XCTAssertEqual(installed.ownership, .installedFirstReporter)
    XCTAssertEqual(
      installed.steps,
      [
        .resolveChannelHandle, .askCrashReporterEntitlement, .inspectExceptionSpace,
        .publishRegistration,
      ])
  }

  func testCrashReporterReplacementReusesItsRecordAndPublishesBeforeRelease() {
    let replaced = reporterPlan(
      process: .live(freeRecordAvailable: false, alreadyRegistered: true))
    XCTAssertEqual(replaced.outcome, .registered(replaced: true))
    XCTAssertEqual(replaced.ownership, .replacedAfterPublication)
    XCTAssertEqual(replaced.steps.last, .publishRegistration)
  }

  func testDebugIsAttachedResultIsStrictBoolean() {
    XCTAssertEqual(assessDebugIsAttachedResultWire(firstWord: 0), .valid(attached: false))
    XCTAssertEqual(assessDebugIsAttachedResultWire(firstWord: 1), .valid(attached: true))
    XCTAssertEqual(assessDebugIsAttachedResultWire(firstWord: 2), .nonBoolean(2))
    XCTAssertEqual(assessDebugIsAttachedResultWire(firstWord: .max), .nonBoolean(.max))
  }

  func testDebugAttachmentCountsOnlyThreadAndProcessLanes() {
    XCTAssertFalse(
      assessDebugAttachmentWire(
        DebugAttachmentEvidence(
          threadLaneBound: false, processLaneBound: false,
          jobLaneBound: true, systemLaneBound: true)))
    XCTAssertTrue(
      assessDebugAttachmentWire(
        DebugAttachmentEvidence(
          threadLaneBound: true, processLaneBound: false,
          jobLaneBound: false, systemLaneBound: false)))
    XCTAssertTrue(
      assessDebugAttachmentWire(
        DebugAttachmentEvidence(
          threadLaneBound: false, processLaneBound: true,
          jobLaneBound: true, systemLaneBound: true)))
  }

  func testDebugBreakWithoutOwnDebuggerHasNoRouteOrFatalEdge() {
    let trace = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: false, processLaneBound: false,
        jobLaneBound: true, systemLaneBound: true),
      events: [.answerTerminate])
    XCTAssertEqual(trace.attempted, [])
    XCTAssertEqual(trace.outcome, .noDebuggerNoOperation)
  }

  func testDebugBreakUnhandledOwnLanesEndAsNoOperation() {
    let trace = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: true, processLaneBound: true,
        jobLaneBound: true, systemLaneBound: true),
      events: [.answerUnhandled, .offerFailed])
    XCTAssertEqual(trace.attempted, [.thread, .process])
    XCTAssertEqual(trace.outcome, .unhandledNoOperation)
  }

  func testDebugBreakFirstOwnLaneAnswerEndsRoute() {
    let resumed = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: true, processLaneBound: true,
        jobLaneBound: false, systemLaneBound: false),
      events: [.answerResume, .answerTerminate])
    XCTAssertEqual(resumed.attempted, [.thread])
    XCTAssertEqual(resumed.outcome, .resumed(.thread))

    let terminated = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: true, processLaneBound: true,
        jobLaneBound: false, systemLaneBound: false),
      events: [.answerUnhandled, .answerTerminate])
    XCTAssertEqual(terminated.attempted, [.thread, .process])
    XCTAssertEqual(terminated.outcome, .terminatedByHandler(.process))
  }

  func testDebugBreakDetachmentRacePassesOnlyToRemainingOwnLane() {
    let trace = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: true, processLaneBound: true,
        jobLaneBound: false, systemLaneBound: false),
      events: [.noHandler, .answerResume])
    XCTAssertEqual(trace.attempted, [.process])
    XCTAssertEqual(trace.outcome, .resumed(.process))
  }

  func testDebugBreakStoppedThreadEndsWithoutCrashOutcome() {
    let trace = evaluateDebugBreakWire(
      evidence: DebugAttachmentEvidence(
        threadLaneBound: true, processLaneBound: true,
        jobLaneBound: true, systemLaneBound: true),
      events: [.stopped])
    XCTAssertEqual(trace.attempted, [.thread])
    XCTAssertEqual(trace.outcome, .threadStopped(.thread))
  }
}
