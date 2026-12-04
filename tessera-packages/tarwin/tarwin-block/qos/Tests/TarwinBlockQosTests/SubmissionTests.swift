import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// The submission helpers are the end of the enforcement chain: the command
/// whose class was resolved is the command the scheduler accepts. These tests
/// observe only scheduler behavior — bypass, admission and dispatch order —
/// never a stored copy of the class.
final class SubmissionTests: XCTestCase {
  func cmd(_ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos) -> BlockCommand {
    BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: 0)
  }

  func makeQueue(_ slab: QosTestSlotSlab) -> BlockQueue {
    BlockQueue(
      limits: BlockLimits(
        capacity: 4096, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
        discard: true, zero: true, readOnly: false, atomicUnit: 1)!,
      queueCount: 1, pendingLimit: 16, depth: 4, slots: slab.slots)!
  }

  func testKernelSubmissionEntersQueueAtTheRunningThreadClass() {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    let low = q.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(q.dispatch(0), low)

    let threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    // The volume link's fallback class on the command is Background. If the
    // queue saw it, this read would wait behind the low-class request in
    // flight; the running interactive thread's class bypasses instead.
    let id = BlockQosSubmission.issued(
      &q, cmd(.read, 100, 1, .background), threading: threading)
    XCTAssertNotEqual(id, 0)
    XCTAssertEqual(q.dispatch(0), id)
  }

  func testClientSubmissionEntersQueueAtItsLoweredClass() throws {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    let low = q.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(q.dispatch(0), low)

    let threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let id = try XCTUnwrap(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .interactive), requested: .background,
        threading: threading))
    XCTAssertNotEqual(id, 0)
    // The thread could run interactive, but asked for Background on this
    // tenant's behalf. What entered the queue is therefore admission-limited
    // exactly as honest Background work is.
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, low))
    XCTAssertEqual(q.dispatch(0), id)
  }

  func testClientSubmissionWithNoPreferenceEntersAtTheAuthenticatedClass() throws {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    let low = q.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(q.dispatch(0), low)

    let threading = ModelThreading(
      effective: BlockThreadClass.initiated, ceiling: BlockThreadClass.deadline)
    let id = try XCTUnwrap(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .background), requested: nil, threading: threading))
    XCTAssertEqual(q.dispatch(0), id)
  }

  func testThreadlessClientSubmissionEntersNothing() {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    let threading = ModelThreading(
      effective: nil, ceiling: BlockThreadClass.deadline)
    XCTAssertNil(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .interactive), requested: nil, threading: threading))
    XCTAssertEqual(q.dispatch(0), 0)

    // The queue itself was open: the empty dispatch above is the absent
    // submission, not a device or shape refusal.
    let control = q.enqueue(cmd(.read, 200, 1, .interactive))
    XCTAssertEqual(q.dispatch(0), control)
  }
}
