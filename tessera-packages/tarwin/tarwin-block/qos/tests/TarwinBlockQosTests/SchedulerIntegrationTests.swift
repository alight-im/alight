import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

final class QosTestSlotSlab {
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  init(count: Int) {
    slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockSlot()) }
  }
  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

/// End-to-end behavioral proof of section 20.2's enforcement chain: the
/// class the enforcement stamps on a command — and nothing else — decides
/// the bypass and admission treatment the scheduler gives it. The scheduler
/// never hears what the client asked for or what the thread's own class
/// was; the stamp is the whole story.
final class SchedulerIntegrationTests: XCTestCase {
  func cmd(_ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos, _ queue: UInt32)
    -> BlockCommand
  {
    BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: queue)
  }

  func queueLimits(_ capacity: UInt64) -> BlockLimits {
    BlockLimits(
      capacity: capacity, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, atomicUnit: 1)!
  }

  func makeQueue(_ slab: QosTestSlotSlab, count: Int) -> BlockQueue {
    BlockQueue(
      limits: queueLimits(4096), queueCount: 1, pendingLimit: count, depth: 4,
      slots: slab.slots)!
  }

  func testEnforcedBypassReachesTheScheduler() {
    // An interactive thread in an uncapped job submits through enforcement;
    // its read bypasses the queued low-class work exactly as section 20.2
    // requires — while never itself being admission-limited by the one
    // low-class request already in flight.
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab, count: 16)
    let low = q.enqueue(cmd(.write, 0, 4, .utility, 0))
    XCTAssertEqual(q.dispatch(0), low)
    let queued = q.enqueue(cmd(.read, 100, 1, .background, 0))
    XCTAssertNotEqual(queued, 0)
    XCTAssertEqual(q.dispatch(0), 0)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let stamped = BlockQosEnforcement.stampedClass(requested: nil, threading: &threading)
    XCTAssertEqual(stamped, .interactive)
    let read = q.enqueue(cmd(.read, 200, 1, stamped!, 0))
    XCTAssertEqual(q.dispatch(0), read)
  }

  func testCeilingCappedStampDoesNotBypass() {
    // Same submission, same request, but the job's I/O ceiling is utility:
    // the stamped class is utility and the scheduler treats it as what it
    // is — admission-limited behind the low-class request already in
    // flight. A client that asked for interactive, or a thread that runs
    // interactive, changes nothing: the bypass is the ceiling's to deny.
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab, count: 16)
    let low = q.enqueue(cmd(.write, 0, 4, .utility, 0))
    XCTAssertEqual(q.dispatch(0), low)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)
    let stamped = BlockQosEnforcement.stampedClass(
      requested: .interactive, threading: &threading)
    XCTAssertEqual(stamped, .utility)
    let capped = q.enqueue(cmd(.read, 200, 1, stamped!, 0))
    XCTAssertNotEqual(capped, 0)
    // The capped request cannot leave while one low-class request is in
    // flight — exactly as an honest utility request could not.
    XCTAssertEqual(q.dispatch(0), 0)
    // A genuinely interactive request still bypasses both, proving the
    // queue itself was open to foreground work all along.
    let control = q.enqueue(cmd(.read, 300, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), control)
    XCTAssertTrue(q.complete(0, 1, low))
    // With the lane free the capped request leaves in its class's order,
    // ahead of background work queued before it.
    let background = q.enqueue(cmd(.read, 400, 1, .background, 0))
    XCTAssertNotEqual(background, 0)
    XCTAssertEqual(q.dispatch(0), capped)
  }

  func testVoluntaryLoweringReachesTheThrottleClasses() {
    // A server thread at interactive asks for background on a tenant's
    // read: the stamp is background and the scheduler admits it as
    // background — behind the one low request already in flight — even
    // though the thread could have had interactive for the asking.
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab, count: 16)
    let low = q.enqueue(cmd(.write, 0, 4, .background, 0))
    XCTAssertEqual(q.dispatch(0), low)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let stamped = BlockQosEnforcement.stampedClass(
      requested: .background, threading: &threading)
    XCTAssertEqual(stamped, .background)
    let tenant = q.enqueue(cmd(.read, 200, 1, stamped!, 0))
    XCTAssertNotEqual(tenant, 0)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, low))
    XCTAssertEqual(q.dispatch(0), tenant)
  }

  func testIssuerPathStampsKernelWorkAtTheRunningThread() {
    // The kernel's own client (TRFS) resolution end to end: two threads of
    // a job-capped and an uncapped kind submit reads through the issuer
    // resolution, and the scheduler's order between them is the enforced
    // order — the capped interactive thread's read queues behind the
    // uncapped initiated thread's one.
    let slab = QosTestSlotSlab(count: 16)
    var q = makeQueue(slab, count: 16)
    var cappedThread = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)
    var plainThread = ModelThreading(
      effective: BlockThreadClass.initiated, ceiling: BlockThreadClass.deadline)
    let cappedClass = BlockQosIssuer.issuerClass(&cappedThread)
    let plainClass = BlockQosIssuer.issuerClass(&plainThread)
    XCTAssertEqual(cappedClass, .utility)
    XCTAssertEqual(plainClass, .initiated)
    let capped = q.enqueue(cmd(.read, 100, 1, cappedClass!, 0))
    let plain = q.enqueue(cmd(.read, 200, 1, plainClass!, 0))
    // Older first within nothing: the initiated read outranks the older
    // utility read even though the utility one was accepted first.
    XCTAssertEqual(q.dispatch(0), plain)
    XCTAssertEqual(q.dispatch(0), capped)
  }
}
