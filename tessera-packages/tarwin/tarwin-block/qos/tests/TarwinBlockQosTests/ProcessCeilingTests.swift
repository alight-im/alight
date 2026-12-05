import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// Pinned backing storage for the ceiling directory's host tests. The
/// directory itself never allocates; this harness only supplies the fixed
/// memory a kernel composition would wire at boot.
final class QosCeilingStorage {
  let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init(slotCount: Int, bucketCount: Int) {
    slots = UnsafeMutableBufferPointer<BlockQosCeilingSlot>.allocate(capacity: slotCount)
    for index in slots.indices {
      slots.baseAddress!.advanced(by: index).initialize(to: BlockQosCeilingSlot())
    }
    buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: bucketCount)
    buckets.initialize(repeating: -1)
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

struct ModelExecutionContext: BlockQosExecutionContext {
  var report: BlockQosExecutionReport?
  var reports = 0

  mutating func executionReport() -> BlockQosExecutionReport? {
    reports += 1
    return report
  }
}

/// Behavioral proof of the production ceiling projection: lifecycle
/// publication, exact removal, fresh submission-time reads and fixed-capacity
/// admission. These tests observe the class the scheduler enforcement can
/// resolve, never the directory's internal bucket links.
final class ProcessCeilingTests: XCTestCase {
  func testUnderprovisionedBucketsAreRefusedAtRegistration() {
    // A narrower bucket table would make a full directory's mean chain grow
    // with occupancy. Registration refuses that shape rather than letting a
    // composition discover the growth on submission paths.
    let storage = QosCeilingStorage(slotCount: 3, bucketCount: 2)
    if BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets) != nil {
      XCTFail("a ceiling directory accepted fewer buckets than slots")
    }
  }

  func testPublicationUpdateAndExactRemoval() {
    let storage = QosCeilingStorage(slotCount: 2, bucketCount: 4)
    var ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    XCTAssertEqual(ceilings.count, 0)
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.utility, process: 11))
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.interactive, process: 22))
    XCTAssertEqual(ceilings.count, 2)
    XCTAssertEqual(ceilings.ceiling(forProcess: 11), BlockThreadClass.utility)

    // A policy tightening is a replacement of the live projection, not a
    // second entry behind it.
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.initiated, process: 11))
    XCTAssertEqual(ceilings.ceiling(forProcess: 11), BlockThreadClass.initiated)
    XCTAssertEqual(ceilings.count, 2)

    // Removal is exact: process 11's generation no longer has a ceiling,
    // while another process hashing through the same fixed table is intact.
    XCTAssertTrue(ceilings.remove(process: 11))
    XCTAssertNil(ceilings.ceiling(forProcess: 11))
    XCTAssertFalse(ceilings.remove(process: 11))
    XCTAssertEqual(ceilings.ceiling(forProcess: 22), BlockThreadClass.interactive)
    XCTAssertEqual(ceilings.count, 1)
  }

  func testFixedCapacityRefusesOnlyNewProjections() {
    let storage = QosCeilingStorage(slotCount: 2, bucketCount: 4)
    var ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.utility, process: 11))
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.initiated, process: 22))
    XCTAssertFalse(ceilings.didOverflow)
    XCTAssertFalse(ceilings.apply(ioCeiling: BlockThreadClass.background, process: 33))
    XCTAssertTrue(ceilings.didOverflow)

    // Full fixed storage never prevents a tightening or other update of a
    // process already admitted; that would let a stale higher ceiling live.
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.background, process: 22))
    XCTAssertEqual(ceilings.ceiling(forProcess: 22), BlockThreadClass.background)
    XCTAssertNil(ceilings.ceiling(forProcess: 33))

    // Removal makes exactly one slot available again.
    XCTAssertTrue(ceilings.remove(process: 11))
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.background, process: 33))
    XCTAssertEqual(ceilings.ceiling(forProcess: 33), BlockThreadClass.background)
    XCTAssertTrue(
      ceilings.didOverflow, "a later successful admission does not erase capacity evidence")
  }

  func testReusedStorageCannotCarryARemovedProjectionForward() {
    let storage = QosCeilingStorage(slotCount: 1, bucketCount: 2)
    var ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.deadline, process: 11))
    XCTAssertTrue(ceilings.remove(process: 11))
    XCTAssertTrue(ceilings.apply(ioCeiling: BlockThreadClass.background, process: 12))
    XCTAssertNil(ceilings.ceiling(forProcess: 11))
    XCTAssertEqual(ceilings.ceiling(forProcess: 12), BlockThreadClass.background)
  }

  func testProcessThreadingJoinsFreshExecutionAndCeilingReports() {
    let storage = QosCeilingStorage(slotCount: 4, bucketCount: 4)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(
      report: BlockQosExecutionReport(
        effectiveClass: BlockThreadClass.interactive, process: 77))
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 77))

    let report = threading.threadReport()
    XCTAssertEqual(report?.effectiveClass, BlockThreadClass.interactive)
    XCTAssertEqual(report?.ioCeiling, BlockThreadClass.utility)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .utility)

    // Neither side is cached. A tightened lifecycle projection and a new
    // execution class are both visible at the next submission.
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.background, process: 77))
    threading.context.report = BlockQosExecutionReport(
      effectiveClass: BlockThreadClass.initiated, process: 77)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .background)

    // Removing the process projection unauthenticates the mediated client
    // boundary instead of leaving a stale ceiling behind.
    XCTAssertTrue(threading.remove(process: 77))
    XCTAssertNil(threading.threadReport())
  }

  func testExecutionWithoutAProcessProjectionStampsNothing() {
    let storage = QosCeilingStorage(slotCount: 2, bucketCount: 2)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(
      report: BlockQosExecutionReport(
        effectiveClass: BlockThreadClass.interactive, process: 99))
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    XCTAssertNil(threading.threadReport())

    // The same is true when execution itself is absent: no part of a report
    // is invented for an early-boot or kernel-internal context.
    threading.context.report = nil
    XCTAssertNil(threading.threadReport())
  }

  func testTerminatingPublicationUnauthenticatesBeforeTeardown() {
    let storage = QosCeilingStorage(slotCount: 2, bucketCount: 2)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(
      report: BlockQosExecutionReport(
        effectiveClass: BlockThreadClass.interactive, process: 77))
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 77))
    XCTAssertNotNil(threading.threadReport())

    // TA-005's bounded interval: the terminal job standing is published
    // before process teardown can drain. New mediated client I/O loses its
    // authentication in that interval instead of continuing to look like
    // ordinary runnable work under the old ceiling.
    XCTAssertTrue(threading.apply(
      ioCeiling: BlockThreadClass.utility, process: 77, terminating: true))
    XCTAssertNil(threading.threadReport())
    XCTAssertNil(BlockQosEnforcement.stampedClass(requested: nil, threading: &threading))

    // Terminate is one-way. Even a later nonterminal update of the same
    // projection cannot reauthenticate it; only the exact teardown removal
    // erases the level-state generation.
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.deadline, process: 77))
    XCTAssertNil(threading.threadReport())
    XCTAssertTrue(threading.remove(process: 77))

    // Removal resets the fixed slot completely, so the next generation
    // admitted into it is ordinary live work rather than inheriting the
    // condemned bit.
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 78))
    threading.context.report = BlockQosExecutionReport(
      effectiveClass: BlockThreadClass.interactive, process: 78)
    XCTAssertEqual(threading.threadReport()?.ioCeiling, BlockThreadClass.utility)
  }

  func testTerminalFirstPublicationIsRetainedForExactRemoval() {
    let storage = QosCeilingStorage(slotCount: 1, bucketCount: 1)
    var ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    XCTAssertTrue(ceilings.apply(
      ioCeiling: BlockThreadClass.interactive, process: 91, terminating: true))

    // A collapsed lifecycle delivery may first see a process already
    // condemned. That projection authenticates no ceiling, but it still
    // occupies exactly one level-state record until teardown removal.
    XCTAssertNil(ceilings.ceiling(forProcess: 91))
    XCTAssertEqual(ceilings.count, 1)
    XCTAssertTrue(ceilings.remove(process: 91))
    XCTAssertEqual(ceilings.count, 0)
  }

  func testProjectionReachedSchedulerEnforcementEndToEnd() {
    let storage = QosCeilingStorage(slotCount: 2, bucketCount: 2)
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = ModelExecutionContext(
      report: BlockQosExecutionReport(
        effectiveClass: BlockThreadClass.interactive, process: 77))
    var threading = BlockQosProcessThreading(context: context, ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 77))

    let slab = QosTestSlotSlab(count: 16)
    var queue = BlockQueue(
      limits: BlockLimits(
        capacity: 4096, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
        discard: true, zero: true, readOnly: false, atomicUnit: 1)!,
      queueCount: 1, pendingLimit: 16, depth: 4, slots: slab.slots)!
    let low = queue.enqueue(BlockCommand(op: .write, lba: 0, blocks: 4, qos: .utility, queue: 0))
    XCTAssertEqual(queue.dispatch(0), low)

    // The execution context is interactive, but the published process
    // ceiling is utility. The command therefore receives exactly the same
    // admission treatment as honest utility work: it cannot leapfrog the
    // low-class request already in flight.
    let command = BlockCommand(op: .read, lba: 100, blocks: 1, qos: .interactive, queue: 0)
    let id = BlockQosSubmission.issued(&queue, command, threading: &threading)
    XCTAssertNotEqual(id, 0)
    XCTAssertEqual(queue.dispatch(0), 0)
    let control = queue.enqueue(
      BlockCommand(op: .read, lba: 200, blocks: 1, qos: .interactive, queue: 0))
    XCTAssertEqual(queue.dispatch(0), control)
  }
}
