import TarwinABI
import TarwinKernelCalls
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class DiagnosticScalarBoundaryContext {
  var reporterChannels: [UInt64] = []
  var reporterOutcome: CrashReporterLookup = .registered
  var breaks = 0
  var attachedReads = 0
  var attached = false
}

extension DiagnosticScalarBoundaryContext: CrashReporterContext {
  func registerCrashReporter(named channel: UInt64) -> CrashReporterLookup {
    reporterChannels.append(channel)
    return reporterOutcome
  }
}

extension DiagnosticScalarBoundaryContext: DebugCallContext {
  func breakIntoDebugger() {
    breaks += 1
  }

  func debuggerAttached() -> Bool {
    attachedReads += 1
    return attached
  }
}

private func invokeReporter(
  _ calls: inout LifecycleCrashReporterCalls<DiagnosticScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.crashSetReporter, words: $0) }
}

private func invokeDebug(
  _ calls: inout LifecycleDebugCalls<DiagnosticScalarBoundaryContext>,
  _ number: UInt64,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
}

final class LifecycleDiagnosticScalarCallsTests: XCTestCase {
  func testCrashReporterUsesCanonicalWidthAndForwardsOpaqueChannel() {
    let base = DiagnosticScalarBoundaryContext()
    var calls = LifecycleCrashReporterCalls(context: base)

    XCTAssertEqual(invokeReporter(&calls, [66]).status, 0)
    XCTAssertEqual(base.reporterChannels, [66])

    for input in [[], [66, 66]] as [[UInt64]] {
      let refused = invokeReporter(&calls, input)
      XCTAssertEqual(refused.code, 1)
    }
    XCTAssertEqual(base.reporterChannels, [66])
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.crashSetReporter), 1)
  }

  func testCrashReporterZeroChannelRemainsObjectEvidence() {
    let base = DiagnosticScalarBoundaryContext()
    base.reporterOutcome = .invalidHandle
    var calls = LifecycleCrashReporterCalls(context: base)

    let result = invokeReporter(&calls, [0])

    XCTAssertEqual(result.code, 2)
    XCTAssertEqual(base.reporterChannels, [0])
  }

  func testCrashReporterOutcomeMappingIsPreserved() {
    let outcomes: [(CrashReporterLookup, UInt32)] = [
      (.registered, 0), (.accessDenied, 4), (.notEntitled, 5), (.invalidHandle, 2),
      (.wrongType, 3), (.badState, 23), (.outOfMemory, 30),
    ]
    for (outcome, code) in outcomes {
      let base = DiagnosticScalarBoundaryContext()
      base.reporterOutcome = outcome
      var calls = LifecycleCrashReporterCalls(context: base)

      let result = invokeReporter(&calls, [66])

      XCTAssertEqual(result.code, code)
      XCTAssertEqual(base.reporterChannels, [66])
    }
  }

  func testDebugBreakAndIsAttachedUseCanonicalZeroWidth() {
    let base = DiagnosticScalarBoundaryContext()
    base.attached = true
    var calls = LifecycleDebugCalls(context: base)

    XCTAssertEqual(invokeDebug(&calls, TarwinCall.debugBreak, []).status, 0)
    XCTAssertEqual(base.breaks, 1)
    XCTAssertEqual(invokeDebug(&calls, TarwinCall.debugIsAttached, []).first, 1)
    XCTAssertEqual(base.attachedReads, 1)

    for number in [TarwinCall.debugBreak, TarwinCall.debugIsAttached] {
      let refused = invokeDebug(&calls, number, [0])
      XCTAssertEqual(refused.code, 1)
    }
    XCTAssertEqual(base.breaks, 1)
    XCTAssertEqual(base.attachedReads, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugBreak), 0)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugIsAttached), 0)
  }

  func testUnknownDiagnosticNumbersFailClosedBeforeContextEntry() {
    let base = DiagnosticScalarBoundaryContext()
    var reporter = LifecycleCrashReporterCalls(context: base)
    var debug = LifecycleDebugCalls(context: base)

    XCTAssertEqual(invokeReporter(&reporter, [1]).status, 0)
    base.reporterChannels.removeAll()
    let wrong: [UInt64] = [1]
    XCTAssertEqual(wrong.withUnsafeBufferPointer {
      reporter.invoke(number: 0xffff_ffff, words: $0)
    }.code, 10)
    XCTAssertEqual(wrong.withUnsafeBufferPointer {
      debug.invoke(number: 0xffff_ffff, words: $0)
    }.code, 10)
    XCTAssertTrue(base.reporterChannels.isEmpty)
    XCTAssertEqual(base.breaks, 0)
    XCTAssertEqual(base.attachedReads, 0)
  }
}
