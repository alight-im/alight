import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ChannelDataPlaneEdgeTests: XCTestCase {
  // MARK: - Channel.write

  func testChannelWritePreflightPrecedesUserMemoryCapture() {
    for (evidence, error) in [
      (ChannelDataEndEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = assessChannelWriteDataWire(
        preflight: evidence, capture: .namesFaulted, locked: .missing,
        batch: [.missing], queue: .peerClosed)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.preflightCapabilityResolution])
      XCTAssertEqual(plan.ownership, .unmovedBatch)
    }
  }

  func testChannelWriteNamesCaptureFaultConsumesNothing() {
    let plan = assessChannelWriteDataWire(
      preflight: .present, capture: .namesFaulted, locked: .present,
      batch: [.transferable], queue: .writable)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution, .captureUserInput])
    XCTAssertEqual(plan.ownership, .unmovedBatch)
  }

  func testChannelWriteLockedReresolutionObservesCloseRace() {
    let plan = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .missing,
      batch: [.transferable], queue: .writable)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [.preflightCapabilityResolution, .captureUserInput, .lockedCapabilityResolution])
    XCTAssertEqual(plan.ownership, .unmovedBatch)
  }

  func testChannelWriteTransferBatchIsWholeOrNothingBeforeQueueEvidence() {
    let missing = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .present,
      batch: [.transferable, .missing], queue: .peerClosed)
    XCTAssertEqual(missing.outcome, .refused(.invalidHandle))
    XCTAssertEqual(missing.ownership, .unmovedBatch)
    XCTAssertEqual(
      missing.steps,
      [
        .preflightCapabilityResolution, .captureUserInput, .lockedCapabilityResolution,
        .validateTransferBatch,
      ])

    let denied = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .present,
      batch: [.notTransferable, .transferable], queue: .full)
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertEqual(denied.ownership, .unmovedBatch)
  }

  func testChannelWritePayloadFaultDestroysTheProvenBatch() {
    let plan = assessChannelWriteDataWire(
      preflight: .present, capture: .payloadFaulted, locked: .present,
      batch: [.transferable, .transferable], queue: .writable)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.ownership, .destroyedWithFailedWrite)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .captureUserInput, .lockedCapabilityResolution,
        .validateTransferBatch,
      ])
  }

  func testChannelWritePayloadFaultNeverConsumesPartOfAnInvalidList() {
    let plan = assessChannelWriteDataWire(
      preflight: .present, capture: .payloadFaulted, locked: .present,
      batch: [.transferable, .missing], queue: .writable)
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.ownership, .unmovedBatch)
  }

  func testChannelWritePeerClosedPrecedesOccupancyAndDestroysTheProvenBatch() {
    let closed = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .present,
      batch: [.transferable], queue: .peerClosed)
    XCTAssertEqual(closed.outcome, .refused(.peerClosed))
    XCTAssertEqual(closed.ownership, .destroyedWithFailedWrite)

    let full = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .present,
      batch: [.transferable], queue: .full)
    XCTAssertEqual(full.outcome, .refused(.shouldWait))
    XCTAssertEqual(full.ownership, .destroyedWithFailedWrite)
  }

  func testChannelWriteSuccessMovesTheWholeBatchInOperandOrder() {
    let plan = assessChannelWriteDataWire(
      preflight: .present, capture: .captured, locked: .present,
      batch: [.transferable, .transferable, .transferable], queue: .writable)
    XCTAssertEqual(plan.outcome, .enqueued)
    XCTAssertEqual(plan.ownership, .movedIntoQueue)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .captureUserInput, .lockedCapabilityResolution,
        .validateTransferBatch, .inspectQueueState, .enqueueMessage,
      ])
  }

  // MARK: - Channel.read

  func testChannelReadPreflightPrecedesOutputPinning() {
    let plan = assessChannelReadDataWire(
      preflight: .lackingRights, output: .pinFaulted, locked: .missing,
      queue: .emptyOpen, byteCapacity: 0, handleCapacity: 0, freeSlots: 0)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution])
  }

  func testChannelReadPinFaultPrecedesQueueEvidence() {
    let plan = assessChannelReadDataWire(
      preflight: .present, output: .pinFaulted, locked: .present,
      queue: .message(bytes: 24, handles: 1),
      byteCapacity: 65_536, handleCapacity: 64, freeSlots: 64)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.preflightCapabilityResolution, .pinWritableOutput])
  }

  func testChannelReadLockedReresolutionObservesCloseRace() {
    let plan = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .wrongType,
      queue: .message(bytes: 24, handles: 0),
      byteCapacity: 65_536, handleCapacity: 64, freeSlots: 64)
    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(
      plan.steps,
      [.preflightCapabilityResolution, .pinWritableOutput, .lockedCapabilityResolution])
  }

  func testChannelReadEmptyOpenWaitsAndEmptyClosedIsPeerClosed() {
    let open = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .emptyOpen, byteCapacity: 65_536, handleCapacity: 64, freeSlots: 64)
    XCTAssertEqual(open.outcome, .refused(.shouldWait))
    let closed = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .emptyClosed, byteCapacity: 65_536, handleCapacity: 64, freeSlots: 64)
    XCTAssertEqual(closed.outcome, .refused(.peerClosed))
  }

  func testChannelReadShortCapacityStaysQueuedAndPrecedesTableRoom() {
    let plan = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .message(bytes: 100, handles: 4),
      byteCapacity: 99, handleCapacity: 4, freeSlots: 0)
    XCTAssertEqual(plan.outcome, .refused(.bufferTooSmall))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinWritableOutput, .lockedCapabilityResolution,
        .inspectQueueHead, .measureHeadAgainstCapacities,
      ])

    let handles = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .message(bytes: 24, handles: 5),
      byteCapacity: 65_536, handleCapacity: 4, freeSlots: 0)
    XCTAssertEqual(handles.outcome, .refused(.bufferTooSmall))
  }

  func testChannelReadFullReceiverTableStaysQueued() {
    let plan = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .message(bytes: 24, handles: 3),
      byteCapacity: 65_536, handleCapacity: 64, freeSlots: 2)
    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinWritableOutput, .lockedCapabilityResolution,
        .inspectQueueHead, .measureHeadAgainstCapacities, .measureReceiverTableRoom,
      ])
  }

  func testChannelReadSuccessDequeuesExactlyOnceWithExactCounts() {
    let plan = assessChannelReadDataWire(
      preflight: .present, output: .pinned, locked: .present,
      queue: .message(bytes: 128, handles: 2),
      byteCapacity: 128, handleCapacity: 2, freeSlots: 2)
    XCTAssertEqual(plan.outcome, .dequeued(bytes: 128, handles: 2))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightCapabilityResolution, .pinWritableOutput, .lockedCapabilityResolution,
        .inspectQueueHead, .measureHeadAgainstCapacities, .measureReceiverTableRoom,
        .dequeueMessage,
      ])
  }
}
