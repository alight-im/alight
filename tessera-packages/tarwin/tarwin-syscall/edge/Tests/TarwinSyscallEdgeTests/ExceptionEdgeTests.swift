import TarwinSyscallEdge
import XCTest

final class ExceptionEdgeTests: XCTestCase {
  func testCanonicalRouteIsThreadProcessAncestorsThenSystem() {
    XCTAssertEqual(
      canonicalExceptionRoute(ancestorJobCount: 3),
      [.thread, .process, .job(depth: 0), .job(depth: 1), .job(depth: 2), .systemCrashHandler])
    XCTAssertEqual(canonicalExceptionRoute(ancestorJobCount: 0), [.thread, .process, .systemCrashHandler])
    XCTAssertEqual(canonicalOwnExceptionRoute(), [.thread, .process])
  }

  func testUnhandledAndFailedLanesPassToNearestAnsweringAncestor() {
    let route = canonicalExceptionRoute(ancestorJobCount: 2)
    let trace = evaluateExceptionRoute(
      route: route,
      events: [.noHandler, .offerFailed, .answerUnhandled, .answerResume])
    XCTAssertEqual(trace.attempted, [.process, .job(depth: 0), .job(depth: 1)])
    XCTAssertEqual(trace.outcome, .resumed(.job(depth: 1)))
  }

  func testTerminatingAnswerEndsRouteBeforeLaterLanes() {
    let route = canonicalExceptionRoute(ancestorJobCount: 2)
    let trace = evaluateExceptionRoute(
      route: route,
      events: [.answerUnhandled, .answerTerminate, .answerResume, .answerResume, .answerResume])
    XCTAssertEqual(trace.attempted, [.thread, .process])
    XCTAssertEqual(trace.outcome, .terminatedByHandler(.process))
  }

  func testStopWhileWaitingIsNotAHandlerDecisionOrCrash() {
    let route = canonicalExceptionRoute(ancestorJobCount: 1)
    let trace = evaluateExceptionRoute(
      route: route, events: [.answerUnhandled, .stopped, .answerResume, .answerResume])
    XCTAssertEqual(trace.attempted, [.thread, .process])
    XCTAssertEqual(trace.outcome, .threadTerminatedWhileWaiting(.process))
  }

  func testNoAnswerAnywhereTerminatesProcessUnhandled() {
    let route = canonicalExceptionRoute(ancestorJobCount: 2)
    let trace = evaluateExceptionRoute(
      route: route,
      events: [.noHandler, .answerUnhandled, .noHandler, .offerFailed, .answerUnhandled])
    XCTAssertEqual(trace.outcome, .processTerminatedUnhandled)
    XCTAssertEqual(
      unhandledExceptionFinishPlan(reporterRegistered: true),
      [.sendCrashReport, .recordCrash, .terminateProcess])
    XCTAssertEqual(
      unhandledExceptionFinishPlan(reporterRegistered: false),
      [.recordCrash, .terminateProcess])
  }
}
