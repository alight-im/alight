import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// An instrumented composition adapter. Reporting mutates it, as a real
/// adapter may when folding scheduler accounting into the running thread;
/// the count makes plain whether submission reads the machine again or
/// replays an earlier answer. Tests change `effective` between submissions
/// exactly as inheritance or donation may change it while the thread runs.
private struct MutatingReportThreading: BlockQosThreading {
  var effective: UInt8
  var reports = 0

  mutating func threadReport() -> BlockQosThreadReport? {
    reports += 1
    return BlockQosThreadReport(
      effectiveClass: effective, ioCeiling: BlockThreadClass.deadline)
  }
}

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

    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    // The volume link's fallback class on the command is Background. If the
    // queue saw it, this read would wait behind the low-class request in
    // flight; the running interactive thread's class bypasses instead.
    let id = BlockQosSubmission.issued(
      &q, cmd(.read, 100, 1, .background), threading: &threading)
    XCTAssertNotEqual(id, 0)
    XCTAssertEqual(q.dispatch(0), id)
  }

  func testClientSubmissionEntersQueueAtItsLoweredClass() throws {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    let low = q.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(q.dispatch(0), low)

    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let id = try XCTUnwrap(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .interactive), requested: .background,
        threading: &threading))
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

    var threading = ModelThreading(
      effective: BlockThreadClass.initiated, ceiling: BlockThreadClass.deadline)
    let id = try XCTUnwrap(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .background), requested: nil, threading: &threading))
    XCTAssertEqual(q.dispatch(0), id)
  }

  func testMutableThreadReportIsRereadAtEverySubmission() {
    var threading = MutatingReportThreading(effective: BlockThreadClass.interactive)

    let firstSlab = QosTestSlotSlab(count: 16)
    var firstQueue = makeQueue(firstSlab)
    let firstLow = firstQueue.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(firstQueue.dispatch(0), firstLow)
    let first = BlockQosSubmission.issued(
      &firstQueue, cmd(.read, 100, 1, .background), threading: &threading)
    XCTAssertNotEqual(first, 0)
    // The first report sees the live boost, so this kernel read bypasses
    // the low-class request already in flight.
    XCTAssertEqual(firstQueue.dispatch(0), first)
    XCTAssertEqual(threading.reports, 1)

    // Donation or inheritance may end before the very next submission. The
    // adapter is mutable machine state, not a snapshot cached by enforcement.
    threading.effective = BlockThreadClass.background
    let secondSlab = QosTestSlotSlab(count: 16)
    var secondQueue = makeQueue(secondSlab)
    let secondLow = secondQueue.enqueue(cmd(.write, 0, 4, .utility))
    XCTAssertEqual(secondQueue.dispatch(0), secondLow)
    let second = BlockQosSubmission.issued(
      &secondQueue, cmd(.read, 100, 1, .interactive), threading: &threading)
    XCTAssertNotEqual(second, 0)
    XCTAssertEqual(threading.reports, 2)
    // The same adapter is read again, not replayed from the first stamp:
    // the thread is Background now and waits behind one low-class request
    // in flight exactly as section 20.2 requires.
    XCTAssertEqual(secondQueue.dispatch(0), 0)
    let control = secondQueue.enqueue(cmd(.read, 200, 1, .interactive))
    XCTAssertEqual(secondQueue.dispatch(0), control)
  }

  func testClientSubmissionOfARefusedCommandIsNotConfusedWithNoThread() {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    // Beyond the device's capacity: the command is stamped and offered, and
    // the scheduler's ordinary zero refusal comes back as a present result.
    // Only the unauthenticated threadless boundary is nil.
    let result = BlockQosSubmission.stamped(
      &q, cmd(.read, 4096, 1, .interactive), requested: nil, threading: &threading)
    guard case .some(0) = result else {
      XCTFail("stamped device refusal was \(String(describing: result))")
      return
    }
  }

  func testThreadlessClientSubmissionEntersNothing() {
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab)
    var threading = ModelThreading(
      effective: nil, ceiling: BlockThreadClass.deadline)
    XCTAssertNil(
      BlockQosSubmission.stamped(
        &q, cmd(.read, 100, 1, .interactive), requested: nil, threading: &threading))
    XCTAssertEqual(q.dispatch(0), 0)

    // The queue itself was open: the empty dispatch above is the absent
    // submission, not a device or shape refusal.
    let control = q.enqueue(cmd(.read, 200, 1, .interactive))
    XCTAssertEqual(q.dispatch(0), control)
  }
}
