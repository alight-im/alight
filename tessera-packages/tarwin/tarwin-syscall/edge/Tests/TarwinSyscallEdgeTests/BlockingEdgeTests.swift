import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class BlockingEdgeTests: XCTestCase {
  func testDeadlineEdgesArePollExactInstantFutureAndInfinite() {
    XCTAssertEqual(syscallDeadlineAdmission(deadline: 0, now: 0), .expired)
    XCTAssertEqual(syscallDeadlineAdmission(deadline: 10, now: 10), .expired)
    XCTAssertEqual(syscallDeadlineAdmission(deadline: 10, now: 11), .expired)
    XCTAssertEqual(syscallDeadlineAdmission(deadline: 10, now: 9), .park)
    XCTAssertEqual(syscallDeadlineAdmission(deadline: UInt64.max, now: UInt64.max - 1), .parkForever)
  }

  func testThreadSleepExpiryIsSuccessNotTimeout() {
    XCTAssertEqual(admitThreadSleep(deadline: 0, now: 0), .successNow)
    XCTAssertEqual(admitThreadSleep(deadline: 100, now: 100), .successNow)
    XCTAssertEqual(admitThreadSleep(deadline: 100, now: 99), .park)
    XCTAssertEqual(admitThreadSleep(deadline: UInt64.max, now: 99), .parkForever)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .threadSleep, event: .deadline),
      .finishSuccess)
    XCTAssertNil(
      waitOnAddressImmediateError(.park))
  }

  func testBlockingPrimitiveOfCurrentCallNumbers() {
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.threadSleep), .threadSleep)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.syncWait32), .waitOnAddress)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.syncWait64), .waitOnAddress)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.portWait), .portWait)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.objectWait), .objectWait)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.portEnter), .portEnter)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.serviceReceive), .serviceReceive)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.virtualCpuRun), .virtualCpuRun)
    XCTAssertEqual(syscallBlockingPrimitive(of: TarwinCall.fenceWait), .fenceWait)
    XCTAssertNil(syscallBlockingPrimitive(of: TarwinCall.handleClose))
  }

  func testSpuriousWakeEdgesAreKindAwareAndNoInterruptedErrorExists() {
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .waitOnAddress, event: .spuriousSchedulerWake),
      .finishSuccess)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .threadSleep, event: .spuriousSchedulerWake),
      .revalidateDeadline)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .portWait, event: .spuriousSchedulerWake),
      .revalidateCondition)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .objectWait, event: .spuriousSchedulerWake),
      .revalidateCondition)
    for primitive in [SyscallBlockingPrimitive.threadSleep, .waitOnAddress, .portWait, .objectWait] {
      XCTAssertEqual(
        syscallBlockingRestartDisposition(primitive: primitive, event: .freeze), .remainParked)
      XCTAssertEqual(
        syscallBlockingRestartDisposition(primitive: primitive, event: .terminateThread),
        .terminateNoResult)
    }
  }

  func testCancellationIsNotInventedWhereTheCallDefinesNone() {
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .virtualCpuRun, event: .explicitCancel),
      .finishCancelledRun)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .fenceWait, event: .explicitCancel),
      .finishCancelled)
    for primitive in [SyscallBlockingPrimitive.threadSleep, .waitOnAddress, .portWait, .objectWait] {
      XCTAssertEqual(
        syscallBlockingRestartDisposition(primitive: primitive, event: .explicitCancel),
        .notApplicable)
    }
  }

  func testChannelCallPrimitiveIsOperandSelectedAndCancellable() {
    XCTAssertEqual(syscallChannelCallPrimitive(port: 0), .channelCall)
    XCTAssertNil(syscallChannelCallPrimitive(port: 1))
    XCTAssertNil(syscallChannelCallPrimitive(port: UInt64.max))
    // The number-only table cannot name it: the same number is the
    // asynchronous form whenever the port word is nonzero.
    XCTAssertNil(syscallBlockingPrimitive(of: TarwinCall.channelCall))

    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .freeze), .remainParked)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .terminateThread),
      .terminateNoResult)
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .terminateProcess),
      .terminateNoResult)
    // A reply or the peer's close is the operation's own result.
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .objectCompletion),
      .finishWithOperationResult)
    // A passed deadline completes the call as Timeout, never as success.
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .deadline),
      .finishTimeout)
    // A wake without a reason re-collects: the caller looks for its reply
    // again at the head of its end.
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .spuriousSchedulerWake),
      .revalidateCondition)
    // Cancellation is this primitive's own contract (IP-050, IP-056): the
    // wait ends as Cancelled where no reply raced it.
    XCTAssertEqual(
      syscallBlockingRestartDisposition(primitive: .channelCall, event: .explicitCancel),
      .finishCancelled)
  }

  func testWaitOnAddressNaturalAlignmentAndUserRangeAreExact() {
    let user: Range<UInt64> = 0x2000..<0x2008
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2000, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .park)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2004, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .park)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits64, address: 0x2004, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .invalid(.misaligned))
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits64, address: 0x2000, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .park)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2004, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .park)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits64, address: 0x1ff8, userRange: user,
        valueMatches: true, deadline: 100, now: 1),
      .invalid(.belowUserRange))
  }

  func testWaitOnAddressAtomicMismatchPrecedesDeadlineAndExactErrors() {
    let user: Range<UInt64> = 0x2000..<0x3000
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2000, userRange: user,
        valueMatches: false, deadline: 0, now: 0),
      .mismatch)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2000, userRange: user,
        valueMatches: true, deadline: 0, now: 0),
      .timeout)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2000, userRange: user,
        valueMatches: true, deadline: 100, now: 100),
      .timeout)
    XCTAssertEqual(
      admitWaitOnAddress(
        width: .bits32, address: 0x2000, userRange: user,
        valueMatches: true, deadline: UInt64.max, now: 100),
      .parkForever)

    let mismatch = waitOnAddressImmediateError(.mismatch)
    XCTAssertEqual(mismatch?.code, SyscallErrorCode.badState.rawValue)
    XCTAssertEqual(mismatch?.subsystem, SyscallSubsystem.kernel.rawValue)
    XCTAssertEqual(mismatch?.detail, 0)
    XCTAssertNil(mismatch.flatMap { kernelErrorExactnessIssue(of: $0) })
    let timeout = waitOnAddressImmediateError(.timeout)
    XCTAssertEqual(timeout?.code, SyscallErrorCode.timeout.rawValue)
    XCTAssertNil(timeout.flatMap { kernelErrorExactnessIssue(of: $0) })
    let invalid = waitOnAddressImmediateError(.invalid(.misaligned))
    XCTAssertEqual(invalid?.code, SyscallErrorCode.invalidArgument.rawValue)
    XCTAssertNil(invalid.flatMap { kernelErrorExactnessIssue(of: $0) })
  }
}
