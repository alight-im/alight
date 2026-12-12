import TarwinSyscallEdge
import XCTest

final class WorkIntervalWireEdgeTests: XCTestCase {
  func testBeginExplicitStartMustPrecedeDeadline() {
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 100, deadline: 101),
      .valid(start: 100, deadline: 101))
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 100, deadline: 100),
      .refused(.deadlineNotAfterExplicitStart(start: 100, deadline: 100)))
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 100, deadline: 99),
      .refused(.deadlineNotAfterExplicitStart(start: 100, deadline: 99)))
  }

  func testBeginZeroStartDefersOrderingToClockAndFloorEvidence() {
    // Zero is the valid start-now encoding. Even a small deadline is not
    // malformed wire when it is nonzero because the effective start is the
    // later scheduler clock/completion-floor value, which is implementation
    // evidence. Zero itself can never be after that nonnegative effective
    // start and is malformed.
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 0, deadline: 0),
      .refused(.zeroDeadline))
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 0, deadline: 1),
      .valid(start: 0, deadline: 1))
    XCTAssertEqual(
      assessWorkIntervalBeginWire(start: 0, deadline: .max),
      .valid(start: 0, deadline: .max))
  }

  func testCompleteEpochZeroCannotBeIssued() {
    XCTAssertEqual(assessWorkIntervalCompleteWire(epoch: 1), .valid(epoch: 1))
    XCTAssertEqual(assessWorkIntervalCompleteWire(epoch: .max), .valid(epoch: .max))
    XCTAssertEqual(assessWorkIntervalCompleteWire(epoch: 0), .refused(.zeroEpoch))
  }
}
