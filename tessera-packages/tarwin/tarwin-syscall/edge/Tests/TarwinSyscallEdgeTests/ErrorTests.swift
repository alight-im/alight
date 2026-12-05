import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ErrorTests: XCTestCase {
  func testKernelErrorPackingAndDetailRules() {
    let invalid = kernelErrorResult(.invalidArgument)
    XCTAssertEqual(invalid.code, SyscallErrorCode.invalidArgument.rawValue)
    XCTAssertEqual(invalid.subsystem, SyscallSubsystem.kernel.rawValue)
    XCTAssertEqual(invalid.detail, 0)
    XCTAssertNil(kernelErrorExactnessIssue(of: invalid))

    XCTAssertNotNil(ExactKernelError(code: .invalidArgument))
    XCTAssertNil(ExactKernelError(code: .invalidArgument, detail: 1))
    XCTAssertNil(ExactKernelError(code: .notEntitled))
    XCTAssertNotNil(ExactKernelError(code: .notEntitled, detail: 1))
    XCTAssertNil(ExactKernelError(code: .bufferTooSmall))
    XCTAssertNotNil(ExactKernelError(code: .bufferTooSmall, detail: 32))
    XCTAssertNotNil(ExactKernelError(code: .invalidPath))
    XCTAssertNotNil(ExactKernelError(code: .invalidPath, detail: 0))
  }

  func testResultAssessmentFindsShapeOwnershipAndDetailViolations() {
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: CallResult(status: 0, detail: 1)),
      .successDetailNonzero)
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: CallResult(status: UInt64(1) << 32)),
      .zeroCodeWithSubsystem)
    XCTAssertEqual(
      kernelErrorExactnessIssue(
        of: CallResult(status: UInt64(SyscallErrorCode.invalidArgument.rawValue) | (1 << 50))),
      .statusBitsAboveSubsystem)
    XCTAssertEqual(
      kernelErrorExactnessIssue(
        of: CallResult(status: UInt64(11) | (UInt64(99) << 32))),
      .unknownSubsystem(99))
    XCTAssertEqual(
      kernelErrorExactnessIssue(
        of: CallResult(status: UInt64(140) | (UInt64(SyscallSubsystem.kernel.rawValue) << 32))),
      .unknownErrorCode(140))
    XCTAssertEqual(
      kernelErrorExactnessIssue(
        of: CallResult(status: UInt64(100) | (UInt64(SyscallSubsystem.kernel.rawValue) << 32))),
      .deviceKitCodeOutsideDeviceKit)
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: kernelErrorResult(.notEntitled)),
      .missingAuditReference)
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: kernelErrorResult(.bufferTooSmall)),
      .missingRequiredSize)
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: kernelErrorResult(.badState, detail: 1)),
      .forbiddenDetail)

    let serviceError = CallResult(
      status: UInt64(SyscallErrorCode.notFound.rawValue)
        | (UInt64(SyscallSubsystem.namespace.rawValue) << 32))
    XCTAssertNil(errorExactnessIssue(of: serviceError))
    XCTAssertEqual(
      kernelErrorExactnessIssue(of: serviceError), .nonKernelSubsystem(.namespace))
  }

  func testInternalAndSemanticDetailsRemainRepresentable() {
    XCTAssertNil(kernelErrorExactnessIssue(of: kernelErrorResult(.internal, detail: 0)))
    XCTAssertNil(kernelErrorExactnessIssue(of: kernelErrorResult(.internal, detail: 91)))
    XCTAssertNil(kernelErrorExactnessIssue(of: kernelErrorResult(.invalidPath, detail: 0)))
    XCTAssertNil(kernelErrorExactnessIssue(of: kernelErrorResult(.quotaExceeded, detail: 0)))
  }
}
