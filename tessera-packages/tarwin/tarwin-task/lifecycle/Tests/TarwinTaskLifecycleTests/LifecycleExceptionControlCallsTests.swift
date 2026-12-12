import TarwinABI
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ExceptionControlBoundaryContext {
  enum Event: Equatable {
    case bind(resource: UInt64, subject: UInt64, channel: UInt64)
    case unbind(resource: UInt64, subject: UInt64)
    case answer(channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64)
  }

  var events: [Event] = []
  var outcome: ExceptionControlOutcome = .bound
}

extension ExceptionControlBoundaryContext: ExceptionControlContext {
  func bindException(resource: UInt64, subject: UInt64, channel: UInt64) -> ExceptionControlOutcome {
    events.append(.bind(resource: resource, subject: subject, channel: channel))
    return outcome
  }

  func unbindException(resource: UInt64, subject: UInt64) -> ExceptionControlOutcome {
    events.append(.unbind(resource: resource, subject: subject))
    return outcome
  }

  func answerException(
    channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64
  ) -> ExceptionControlOutcome {
    events.append(.answer(channel: channel, thread: thread, exchange: exchange, response: response))
    return outcome
  }
}

private func invokeExceptionControl(
  _ calls: inout LifecycleExceptionControlCalls<ExceptionControlBoundaryContext>,
  _ number: UInt64,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { buffer in
    calls.invoke(number: number, words: buffer)
  }
}

final class LifecycleExceptionControlCallsTests: XCTestCase {
  private func makeCalls()
    -> (LifecycleExceptionControlCalls<ExceptionControlBoundaryContext>, ExceptionControlBoundaryContext)
  {
    let context = ExceptionControlBoundaryContext()
    return (LifecycleExceptionControlCalls(context: context), context)
  }

  func testExactWidthsAreExposedAndMalformedWidthsNeverDelegate() {
    var (calls, context) = makeCalls()
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugBindException), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugUnbindException), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugAnswerException), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadKill))

    XCTAssertEqual(
      invokeExceptionControl(&calls, TarwinCall.debugBindException, [1, 2]).status,
      syscallStatus(1, 1))
    XCTAssertEqual(
      invokeExceptionControl(&calls, TarwinCall.debugUnbindException, [1, 2, 3]).status,
      syscallStatus(1, 1))
    XCTAssertEqual(
      invokeExceptionControl(&calls, TarwinCall.debugAnswerException, [1, 2, 3]).status,
      syscallStatus(1, 1))
    XCTAssertEqual(invokeExceptionControl(&calls, 0xffff, []).status, syscallStatus(10, 1))
    XCTAssertTrue(context.events.isEmpty)
  }

  func testValidOperationsReachContextInCanonicalOrder() {
    var (calls, context) = makeCalls()
    XCTAssertEqual(invokeExceptionControl(&calls, TarwinCall.debugBindException, [9, 8, 7]).status, 0)
    XCTAssertEqual(invokeExceptionControl(&calls, TarwinCall.debugUnbindException, [9, 8]).status, 0)
    XCTAssertEqual(invokeExceptionControl(&calls, TarwinCall.debugAnswerException, [6, 5, 4, 2]).status, 0)
    XCTAssertEqual(context.events, [
      .bind(resource: 9, subject: 8, channel: 7),
      .unbind(resource: 9, subject: 8),
      .answer(channel: 6, thread: 5, exchange: 4, response: 2),
    ])
  }

  func testOutOfDomainAnswerResponseIsMalformedBeforeDelegation() {
    var (calls, context) = makeCalls()
    for response in [UInt64(3), UInt64.max] {
      XCTAssertEqual(
        invokeExceptionControl(&calls, TarwinCall.debugAnswerException, [6, 5, 4, response]).status,
        syscallStatus(1, 1))
    }
    XCTAssertTrue(context.events.isEmpty)
  }

  func testOutcomeMappingIsPreserved() {
    var (calls, context) = makeCalls()
    for (outcome, code) in [
      (ExceptionControlOutcome.invalidHandle, UInt32(2)),
      (.wrongType, 3),
      (.accessDenied, 4),
      (.notEntitled, 5),
      (.notFound, 20),
      (.badState, 23),
      (.outOfMemory, 30),
    ] {
      context.outcome = outcome
      XCTAssertEqual(
        invokeExceptionControl(&calls, TarwinCall.debugBindException, [1, 2, 3]).status,
        syscallStatus(code, 1))
    }
  }
}
