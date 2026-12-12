import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ExceptionControlWireEdgeTests: XCTestCase {
  private func bindPlan(
    space: Bool = true,
    resource: ExceptionControlResourceEvidence = .proven,
    subject: ExceptionSubjectEvidence = .thread,
    channel: ExceptionChannelEvidence = .granted,
    live: Bool = true,
    bound: Bool = false,
    free: Bool = true
  ) -> ExceptionControlWirePlan {
    assessDebugBindExceptionWire(
      exceptionSpaceBound: space, resource: resource, subject: subject,
      channel: channel, subjectLive: live, laneAlreadyBound: bound,
      freeRecordAvailable: free)
  }

  private func unbindPlan(
    space: Bool = true,
    resource: ExceptionControlResourceEvidence = .proven,
    subject: ExceptionSubjectEvidence = .process,
    bound: Bool = true
  ) -> ExceptionControlWirePlan {
    assessDebugUnbindExceptionWire(
      exceptionSpaceBound: space, resource: resource, subject: subject,
      laneBound: bound)
  }

  private func answerPlan(
    response: UInt64 = 1,
    space: Bool = true,
    channel: ExceptionChannelEvidence = .granted,
    exchange: ExceptionExchangeMatchEvidence = ExceptionExchangeMatchEvidence(
      pending: true, threadMatches: true, serialMatches: true, handlerMatches: true)
  ) -> ExceptionControlWirePlan {
    assessDebugAnswerExceptionControlWire(
      response: response, exceptionSpaceBound: space, channel: channel,
      exchange: exchange)
  }

  func testBindAbsentExceptionSpacePrecedesUserCapabilityEvidence() {
    let plan = bindPlan(space: false, resource: .invalidHandle, subject: .invalidHandle)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [.inspectExceptionSpace])
    XCTAssertEqual(plan.ownership, .noMutation)
  }

  func testBindResourceProofPrecedesSubjectAndChannel() {
    for (evidence, error) in [
      (ExceptionControlResourceEvidence.invalidHandle, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.notProven, .notEntitled),
    ] {
      let plan = bindPlan(resource: evidence, subject: .invalidHandle, channel: .invalidHandle)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.inspectExceptionSpace, .proveDebugResource])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testBindSubjectTypeAndRightsPrecedeChannelEvidence() {
    for (evidence, error) in [
      (ExceptionSubjectEvidence.invalidHandle, SyscallErrorCode.invalidHandle),
      (.accessDenied, .accessDenied),
      (.wrongType, .wrongType),
    ] {
      let plan = bindPlan(subject: evidence, channel: .invalidHandle)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps, [.inspectExceptionSpace, .proveDebugResource, .resolveSubject])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testBindRequiresWritableChannelBeforeSubjectStateOrStorage() {
    for (evidence, error) in [
      (ExceptionChannelEvidence.invalidHandle, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.accessDenied, .accessDenied),
    ] {
      let plan = bindPlan(channel: evidence, live: false, free: false)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps,
        [
          .inspectExceptionSpace, .proveDebugResource, .resolveSubject,
          .resolveWritableChannel,
        ])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testBindTerminatedSubjectAndFirstBindingStorageRefuseWithoutMutation() {
    let terminated = bindPlan(live: false)
    XCTAssertEqual(terminated.outcome, .refused(.badState))
    XCTAssertEqual(terminated.ownership, .noMutation)

    let full = bindPlan(bound: false, free: false)
    XCTAssertEqual(full.outcome, .refused(.outOfMemory))
    XCTAssertEqual(full.ownership, .noMutation)
    XCTAssertFalse(full.steps.contains(.publishBinding))
  }

  func testBindFirstAndReplacementOwnershipAndFixedPoolRule() {
    let first = bindPlan(bound: false, free: true)
    XCTAssertEqual(first.outcome, .bound(replaced: false))
    XCTAssertEqual(first.ownership, .installedFirstBinding)
    XCTAssertEqual(first.steps.last, .publishBinding)

    let replacement = bindPlan(bound: true, free: false)
    XCTAssertEqual(replacement.outcome, .bound(replaced: true))
    XCTAssertEqual(replacement.ownership, .replacedAfterPublication)
    XCTAssertEqual(replacement.steps.last, .publishBinding)
  }

  func testUnbindUsesNoChannelAndMissingLaneIsNotFound() {
    let missing = unbindPlan(bound: false)
    XCTAssertEqual(missing.outcome, .refused(.notFound))
    XCTAssertEqual(missing.ownership, .noMutation)
    XCTAssertFalse(missing.steps.contains(.resolveWritableChannel))
    XCTAssertFalse(missing.steps.contains(.removeBinding))
  }

  func testUnbindSuccessRemovesWithoutAnsweringExchanges() {
    let plan = unbindPlan(subject: .job, bound: true)
    XCTAssertEqual(plan.outcome, .unbound)
    XCTAssertEqual(plan.ownership, .removedWithoutAnsweringExchanges)
    XCTAssertEqual(
      plan.steps,
      [.inspectExceptionSpace, .proveDebugResource, .resolveSubject, .removeBinding])
  }

  func testAnswerResponseVocabularyPrecedesSpaceAndHandleEvidence() {
    let plan = answerPlan(response: 3, space: false, channel: .invalidHandle)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateResponseVocabulary])
    XCTAssertEqual(plan.ownership, .noMutation)
  }

  func testAnswerSpacePrecedesReadableChannel() {
    let plan = answerPlan(space: false, channel: .invalidHandle)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [.validateResponseVocabulary, .inspectExceptionSpace])
  }

  func testAnswerRequiresReadableChannelBeforeExchangeEvidence() {
    for (evidence, error) in [
      (ExceptionChannelEvidence.invalidHandle, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.accessDenied, .accessDenied),
    ] {
      let plan = answerPlan(channel: evidence)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps,
        [.validateResponseVocabulary, .inspectExceptionSpace, .resolveReadableChannel])
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testAnswerRequiresTheExactPendingTripleMatch() {
    let base = ExceptionExchangeMatchEvidence(
      pending: true, threadMatches: true, serialMatches: true, handlerMatches: true)
    let mutations: [(inout ExceptionExchangeMatchEvidence) -> Void] = [
      { evidence in evidence.pending = false },
      { evidence in evidence.threadMatches = false },
      { evidence in evidence.serialMatches = false },
      { evidence in evidence.handlerMatches = false },
    ]
    for mutate in mutations {
      var evidence = base
      mutate(&evidence)
      let plan = answerPlan(exchange: evidence)
      XCTAssertEqual(plan.outcome, .refused(.notFound))
      XCTAssertEqual(plan.ownership, .noMutation)
    }
  }

  func testAnswerExactPendingMatchSettlesExchangeOnce() {
    let plan = answerPlan()
    XCTAssertEqual(plan.outcome, .answered)
    XCTAssertEqual(plan.ownership, .settledOpenExchange)
    XCTAssertEqual(
      plan.steps,
      [
        .validateResponseVocabulary, .inspectExceptionSpace, .resolveReadableChannel,
        .matchOpenExchange,
      ])
  }

  func testExceptionExchangeSerialsAreNonzeroAndFailClosedAtExhaustion() {
    XCTAssertEqual(
      assessExceptionExchangeSerialIssue(current: 1),
      .issued(serial: 1, next: 2))
    XCTAssertEqual(
      assessExceptionExchangeSerialIssue(current: UInt64.max - 1),
      .issued(serial: UInt64.max - 1, next: UInt64.max))
    XCTAssertEqual(
      assessExceptionExchangeSerialIssue(current: UInt64.max),
      .issued(serial: UInt64.max, next: 0))
    XCTAssertEqual(assessExceptionExchangeSerialIssue(current: 0), .exhausted)
  }
}
