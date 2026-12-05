import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class CompletionExactnessTests: XCTestCase {
  private func packed(
    _ code: SyscallErrorCode, _ subsystem: SyscallSubsystem = .kernel, flags: UInt16? = nil
  ) -> UInt64 {
    UInt64(code.rawValue) | (UInt64(subsystem.rawValue) << 32)
      | (UInt64(flags ?? impliedSyscallErrorFlags(code)) << 48)
  }

  func testStructuredErrorFlagsAreExactPerCode() {
    XCTAssertNil(errorWireExactnessIssue(packed: 0, detail: 0))
    XCTAssertEqual(errorWireExactnessIssue(packed: 0, detail: 1), .successDetailNonzero)
    XCTAssertNil(errorWireExactnessIssue(packed: packed(.invalidArgument), detail: 0))
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.invalidArgument, flags: 1), detail: 0),
      .unexpectedErrorFlags(1))
    XCTAssertNil(errorWireExactnessIssue(packed: packed(.notEntitled), detail: 99))
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.notEntitled, flags: 0), detail: 99),
      .missingErrorFlags(1))
    XCTAssertNil(errorWireExactnessIssue(packed: packed(.internal), detail: 77))
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.internal, flags: 0), detail: 77),
      .missingErrorFlags(2))
    XCTAssertNil(errorWireExactnessIssue(packed: packed(.busy), detail: 0))
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.busy, flags: 0), detail: 0),
      .missingErrorFlags(4))
  }

  func testStructuredErrorRetainsCodeOwnershipAndDetailRules() {
    XCTAssertEqual(
      errorWireExactnessIssue(packed: UInt64(140) | (1 << 32), detail: 0),
      .unknownErrorCode(140))
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.notEntitled), detail: 0),
      .missingAuditReference)
    XCTAssertEqual(
      errorWireExactnessIssue(packed: packed(.badState), detail: 1),
      .forbiddenDetail)
    XCTAssertNil(
      errorWireExactnessIssue(
        packed: UInt64(100) | (UInt64(SyscallSubsystem.deviceKit.rawValue) << 32), detail: 0))
  }

  func testCompletionShapeAndCrossFieldErrorRule() {
    let success = CompletionWire.exactnessIssue(
      kindAndFlags: CompletionWire.kindAndFlags(.io), errorPacked: 0, errorDetail: 0,
      result0: 123)
    XCTAssertNil(success)

    let more = CompletionWire.exactnessIssue(
      kindAndFlags: CompletionWire.kindAndFlags(.io, more: true), errorPacked: 0,
      errorDetail: 0, result0: 123)
    XCTAssertNil(more)

    XCTAssertEqual(
      CompletionWire.exactnessIssue(
        kindAndFlags: 99, errorPacked: 0, errorDetail: 0, result0: 0),
      .unknownCompletionKind(99))
    XCTAssertEqual(
      CompletionWire.exactnessIssue(
        kindAndFlags: UInt64(2) << 32, errorPacked: 0, errorDetail: 0, result0: 0),
      .unknownCompletionFlags(2))

    let failed = packed(.timeout)
    XCTAssertNil(
      CompletionWire.exactnessIssue(
        kindAndFlags: CompletionWire.kindAndFlags(.timer), errorPacked: failed,
        errorDetail: 0, result0: 0))
    XCTAssertEqual(
      CompletionWire.exactnessIssue(
        kindAndFlags: CompletionWire.kindAndFlags(.timer), errorPacked: failed,
        errorDetail: 0, result0: 44),
      .errorResult0Nonzero)
    XCTAssertEqual(
      CompletionWire.exactnessIssue(
        kindAndFlags: CompletionWire.kindAndFlags(.timer), errorPacked: failed,
        errorDetail: 1, result0: 0),
      .error(.forbiddenDetail))
  }

  func testValidatingConstructorProducesExactStructuredErrorWords() {
    let packed = CompletionWire.errorPacked(.notEntitled, subsystem: .kernel)
    XCTAssertEqual(UInt32(truncatingIfNeeded: packed), SyscallErrorCode.notEntitled.rawValue)
    XCTAssertEqual(UInt16(truncatingIfNeeded: packed >> 32), SyscallSubsystem.kernel.rawValue)
    XCTAssertEqual(UInt16(truncatingIfNeeded: packed >> 48), 1)
    XCTAssertNil(errorWireExactnessIssue(packed: packed, detail: 7))
    XCTAssertEqual(CompletionWire.errorPacked(.ok, subsystem: .kernel), 0)
  }
}
