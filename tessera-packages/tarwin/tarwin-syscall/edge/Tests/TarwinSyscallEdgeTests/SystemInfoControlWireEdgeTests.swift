import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class SystemInfoControlWireEdgeTests: XCTestCase {
  func testMalformedFixedInputStopsBeforeRecordMaterialization() {
    let result = assessSystemInfoControlWire(
      operand: .refused(.unknownTopic(99)), write: .faulted)
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.steps, [.validateTopicVersionAndOutputSpan])
  }

  func testVersionedRecordIsMaterializedBeforeCapacityIsAnswered() {
    let result = assessSystemInfoControlWire(
      operand: .valid(topic: 4, requiredBytes: 96, validatedBytes: 32), write: .faulted)
    XCTAssertEqual(result.outcome, .bufferTooSmall(requiredBytes: 96))
    XCTAssertEqual(
      result.steps,
      [
        .validateTopicVersionAndOutputSpan, .materializeVersionedRecord,
        .compareCallerCapacity,
      ])
    XCTAssertFalse(result.steps.contains(.writeVersionedRecord))
  }

  func testZeroValidatedCapacityIsStillBufferTooSmallWithoutUserAccess() {
    let result = assessSystemInfoControlWire(
      operand: .valid(topic: 0, requiredBytes: 32, validatedBytes: 0), write: .written)
    XCTAssertEqual(result.outcome, .bufferTooSmall(requiredBytes: 32))
    XCTAssertFalse(result.steps.contains(.writeVersionedRecord))
  }

  func testWriteFaultFollowsCapacityEvidence() {
    let result = assessSystemInfoControlWire(
      operand: .valid(topic: 1, requiredBytes: 64, validatedBytes: 64), write: .faulted)
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      result.steps,
      [
        .validateTopicVersionAndOutputSpan, .materializeVersionedRecord,
        .compareCallerCapacity, .writeVersionedRecord,
      ])
  }

  func testSuccessWritesExactlyTheRequiredVersionedRecordSize() {
    for (topic, size) in [(UInt32(0), UInt64(32)), (1, 64), (2, 32), (3, 32), (4, 96), (5, 32)] {
      let result = assessSystemInfoControlWire(
        operand: .valid(topic: topic, requiredBytes: size, validatedBytes: size), write: .written)
      XCTAssertEqual(result.outcome, .answered(bytesWritten: size))
      XCTAssertEqual(result.steps.last, .writeVersionedRecord)
    }
  }
}
