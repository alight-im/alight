import TarwinBlockWire
import XCTest

@testable import NVMeDriver

/// A doorbell-driven model of the admin queue and the controller registers,
/// faithful enough to check multi-queue startup exactly: admin commands are
/// fetched in submission order when the tail doorbell is written, completions
/// carry the exact head, identifier and phase, Set Features Number of Queues
/// answers a programmable allocation, and queue creation is recorded in
/// order. I/O commands are fetched but never completed by the model; the
/// test posts their completions itself.
private final class MultiQueueModel: NVMeAccess {
  var barBytes: UInt64 = 0x2000
  var words = [UInt64: UInt32](), registers = [UInt64: UInt32]()
  var clock: UInt64 = 0
  /// (opcode, queue identifier, cdw10, cdw11, prp1) of every command fetched.
  var commands = [(op: UInt8, qid: UInt32, d10: UInt32, d11: UInt32, prp1: UInt64)]()
  /// The zero-based pair count the controller grants at most; nil grants all.
  var grantCap: UInt32?
  var diskBlocks: UInt64 = 4096
  var completionsPosted = 0
  private var cqHead = 0, phase = 1
  private var submissionEntryBytes = 64, completionEntryBytes = 16

  init() {
    registers = [0: 7, 4: 32, 8: 0x10400]
  }

  func nowNs() -> UInt64 { clock }
  func pause() { clock += 500_000_000 }
  func load(_ addr: UInt64) -> UInt32 { words[addr] ?? 0 }
  func store(_ addr: UInt64, _ value: UInt32) { words[addr] = value }
  func register(_ at: UInt64) -> UInt32 { registers[at] ?? 0 }
  func release() {}
  func acquire() {}

  func setRegister(_ at: UInt64, _ v: UInt32) {
    registers[at] = v
    if at == 20 {
      submissionEntryBytes = 1 << Int((v >> 16) & 15)
      completionEntryBytes = 1 << Int((v >> 20) & 15)
      var state: UInt32 = v & 1 != 0 ? 1 : 0
      if v & 0x4000 != 0 { state |= 8 }  // shutdown notification completes
      registers[28] = state
    }
    // Admin submission tail doorbell: stride 4, index 0 at 0x1000.
    if at == 0x1000 { serveAdmin(tail: Int(v)) }
  }

  private func serveAdmin(tail: Int) {
    // The driver issues one admin command at a time and waits for it.
    let i = (tail + 7) % 8
    let sq = UInt64(0x1000 + i * submissionEntryBytes)
    let cdw0 = load(sq)
    let op = UInt8(truncatingIfNeeded: cdw0)
    let cid = cdw0 >> 16
    let d10 = load(sq + 40), d11 = load(sq + 44)
    let prp1 = UInt64(load(sq + 24)) | UInt64(load(sq + 28)) << 32
    var result: UInt32 = 0
    var status: UInt32 = 0
    switch op {
    case 6:  // Identify
      for j in stride(from: UInt64(0), to: 4096, by: 4) { store(0x5000 + j, 0) }
      switch d10 {
      case 1:
        store(0x5200, 0x4466)
        store(0x5204, 1)
        store(0x5208, 8 | 4)  // write zeroes and dataset management
      case 6:
        store(0x5000, 1 << 24 | 3 << 8)
        store(0x5004, 32)
        store(0x5008, 7)
      case 2:
        store(0x5000, 3)
      case 0:
        store(0x5000, UInt32(truncatingIfNeeded: diskBlocks))
        store(0x5004, UInt32(diskBlocks >> 32))
        store(0x5008, UInt32(truncatingIfNeeded: diskBlocks))
        store(0x500c, UInt32(diskBlocks >> 32))
        store(0x5080, 9 << 16)
      default:
        status = 2
      }
    case 9:  // Set Features
      if d10 == 7 {
        let requested = min(d11 >> 16, d11 & 0xffff)
        let granted = min(requested, grantCap ?? requested)
        result = granted << 16 | granted
      }
    case 5, 1:  // Create I/O completion / submission queue
      commands.append((op, d10 & 0xffff, d10, d11, prp1))
      // A submission queue whose completion queue was never created.
      if op == 1 {
        let cqid = d11 >> 16
        if !commands.contains(where: { $0.op == 5 && $0.qid == cqid }) { status = 8 }
      }
    default:
      status = 1
    }
    if op != 5, op != 1 { commands.append((op, 0, d10, d11, prp1)) }
    let at = UInt64(0x2000 + cqHead * completionEntryBytes)
    store(at, result)
    store(at + 8, UInt32(tail))
    store(at + 12, status << 17 | UInt32(phase << 16) | UInt32(cid))
    cqHead += 1
    if cqHead == 8 {
      cqHead = 0
      phase ^= 1
    }
    completionsPosted += 1
  }

  /// Post one I/O completion of queue identifier `qid` on its completion
  /// queue at IOVA `cq`, with the submission head the driver last rung.
  func completeIO(cq: UInt64, qid: UInt32, head: Int, cid: UInt16, phase: Int, status: UInt16 = 0)
  {
    let at = cq
    store(at + 8, qid << 16 | UInt32(head))
    store(at + 12, UInt32(status) << 17 | UInt32(phase << 16) | UInt32(cid))
  }
}

private func multiPages(extras: Int) -> NVMePages? {
  var queues: [NVMeIOQueuePages] = []
  for i in 0..<extras {
    let base = UInt64(0x8000 + i * 0x2000)
    queues.append(NVMeIOQueuePages(submission: base, completion: base + 0x1000)!)
  }
  return NVMePages(
    adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
    completion: 0x4000, identify: 0x5000, ioQueues: queues)
}

final class MultiQueueTests: XCTestCase {
  func testStartupCreatesEveryGrantedPairInOrder() throws {
    let m = MultiQueueModel()
    var driver = try NVMeController.start(m, pages: multiPages(extras: 2)!, depth: 8, epoch: 1) {
      $0.first
    }
    XCTAssertEqual(driver.queueCount, 3)
    // Number of Queues requested two additional pairs, zero based.
    let features = m.commands.first { $0.op == 9 }
    XCTAssertEqual(features?.d11, 2 << 16 | 2)
    // Pair creation in queue-identifier order: completion before submission.
    let creations = m.commands.filter { $0.op == 5 || $0.op == 1 }
    XCTAssertEqual(creations.map(\.op), [5, 1, 5, 1, 5, 1])
    XCTAssertEqual(creations.map(\.qid), [1, 1, 2, 2, 3, 3])
    XCTAssertEqual(creations[2].prp1, 0x9000)  // pair 2 completion queue page
    XCTAssertEqual(creations[3].prp1, 0x8000)  // pair 2 submission queue page
    XCTAssertEqual(creations[3].d11, 2 << 16 | 1)  // names its completion queue
    XCTAssertEqual(creations[4].prp1, 0xa000 + 0x1000)
    XCTAssertEqual(creations[5].prp1, 0xa000)
    XCTAssertEqual(creations[5].d11, 3 << 16 | 1)
  }

  func testStartupUsesOnlyWhatTheControllerGrants() throws {
    let m = MultiQueueModel()
    m.grantCap = 0  // zero based: exactly one pair allocated
    var driver = try NVMeController.start(m, pages: multiPages(extras: 2)!, depth: 8, epoch: 1) {
      $0.first
    }
    XCTAssertEqual(driver.queueCount, 1)
    let creations = m.commands.filter { $0.op == 5 || $0.op == 1 }
    XCTAssertEqual(creations.map(\.qid), [1, 1])
    // A request naming a queue the controller never granted is refused
    // before anything reaches the device.
    let writes = m.words.count
    let r = BlockRequest(
      id: 1, epoch: 1, lba: 0, blocks: 1, queue: 1, op: .write, qos: .standard,
      payload: .init(list: 0x20000, vectors: 1))!
    XCTAssertThrowsError(
      try driver.submit(
        r.record(), allows: { _, _, _ in true }, readVector: { _ in nil }))
    XCTAssertEqual(m.words.count, writes)
  }

  func testRequestsRouteToTheirOwnHardwareQueue() throws {
    let m = MultiQueueModel()
    var driver = try NVMeController.start(m, pages: multiPages(extras: 1)!, depth: 8, epoch: 1) {
      $0.first
    }
    XCTAssertEqual(driver.queueCount, 2)
    func write(_ id: UInt64, queue: UInt32) throws {
      let r = BlockRequest(
        id: id, epoch: 1, lba: 0, blocks: 1, queue: queue, op: .write, qos: .standard,
        payload: .init(list: 0x20000, vectors: 1))!
      try driver.submit(
        r.record(), allows: { _, _, _ in true },
        readVector: { _ in BlockDmaVector(address: 0x30000, bytes: 512) })
    }
    let doorbellsBefore = m.registers[0x1008]
    try write(11, queue: 0)
    // Wire queue 0 is queue identifier 1: submission entry in its page,
    // tail doorbell at index 2 (0x1000 + 2*4).
    XCTAssertEqual(m.load(0x3000) & 255, 1)
    XCTAssertEqual(m.load(0x3004), 3)  // namespace 3
    XCTAssertEqual(m.registers[0x1008], 1)
    try write(12, queue: 1)
    // Wire queue 1 is queue identifier 2 at 0x8000, doorbell index 4.
    XCTAssertEqual(m.load(0x8000) & 255, 1)
    XCTAssertEqual(m.registers[0x1010], 1)
    XCTAssertEqual(m.load(0x3000 + 64) & 255, 0)  // queue 1 holds no second command
    XCTAssertEqual(doorbellsBefore, nil)
  }

  func testChainedPRPListsUseTheSelectedQueueOwnPool() throws {
    let m = MultiQueueModel()
    m.diskBlocks = 8192
    let extra = NVMeIOQueuePages(
      submission: 0x8000, completion: 0x9000, prpLists: [0xc000, 0xd000])!
    let pages = NVMePages(
      adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
      completion: 0x4000, identify: 0x5000, prpLists: [0x6000, 0x7000],
      ioQueues: [extra])!
    var driver = try NVMeController.start(m, pages: pages, depth: 8, epoch: 1) { $0.first }
    XCTAssertEqual(driver.maxTransferBytes, 4 << 20)
    XCTAssertEqual(driver.limits.maxVectors, 1024)

    func write(_ id: UInt64, queue: UInt32) throws {
      let r = BlockRequest(
        id: id, epoch: 1, lba: 0, blocks: 8192, queue: queue, op: .write, qos: .standard,
        payload: .init(list: 0x20000, vectors: 1))!
      try driver.submit(
        r.record(), allows: { _, _, _ in true },
        readVector: { _ in BlockDmaVector(address: 0x100000, bytes: 4 << 20) })
    }
    try write(51, queue: 0)
    try write(52, queue: 1)

    // A 4 MiB contiguous write names 1,024 data pages: PRP1 directly,
    // 511 entries before the first chain link and 512 in the second list
    // page. Each wire queue uses only its own private pair of pages.
    XCTAssertEqual(m.load(0x3020), 0x6000)
    XCTAssertEqual(m.load(0x6000 + 511 * 8), 0x7000)
    XCTAssertEqual(m.load(0x7000 + 511 * 8), 0x4ff000)
    XCTAssertEqual(m.load(0x8020), 0xc000)
    XCTAssertEqual(m.load(0xc000 + 511 * 8), 0xd000)
    XCTAssertEqual(m.load(0xd000 + 511 * 8), 0x4ff000)
    XCTAssertEqual(m.load(0x6000), 0x101000)
    XCTAssertEqual(m.load(0xc000), 0x101000)
  }

  func testCompletionsSurfaceOnTheirOwnQueue() throws {
    let m = MultiQueueModel()
    var driver = try NVMeController.start(m, pages: multiPages(extras: 1)!, depth: 8, epoch: 1) {
      $0.first
    }
    func write(_ id: UInt64, queue: UInt32) throws {
      let r = BlockRequest(
        id: id, epoch: 1, lba: 0, blocks: 1, queue: queue, op: .write, qos: .standard,
        payload: .init(list: 0x20000, vectors: 1))!
      try driver.submit(
        r.record(), allows: { _, _, _ in true },
        readVector: { _ in BlockDmaVector(address: 0x30000, bytes: 512) })
    }
    try write(21, queue: 0)
    try write(22, queue: 1)
    // The device completes queue 2's command first. Polling queue 0 must
    // not consume it; polling queue 1 surfaces it with its own queue number.
    m.completeIO(cq: 0x9000, qid: 2, head: 1, cid: 0, phase: 1)
    XCTAssertNil(try driver.poll(queue: 0))
    let done = try XCTUnwrap(try driver.poll(queue: 1))
    XCTAssertEqual(done.id, 22)
    XCTAssertEqual(done.queue, 1)
    XCTAssertEqual(done.status, .ok)
    // Queue 1's completion completes independently.
    m.completeIO(cq: 0x4000, qid: 1, head: 1, cid: 0, phase: 1)
    let first = try XCTUnwrap(try driver.poll(queue: 0))
    XCTAssertEqual(first.id, 21)
    XCTAssertEqual(first.queue, 0)
  }

  func testShutdownRefusesWhileAnyQueueIsLive() throws {
    let m = MultiQueueModel()
    var driver = try NVMeController.start(m, pages: multiPages(extras: 1)!, depth: 8, epoch: 1) {
      $0.first
    }
    let r = BlockRequest(
      id: 31, epoch: 1, lba: 0, blocks: 1, queue: 1, op: .write, qos: .standard,
      payload: .init(list: 0x20000, vectors: 1))!
    try driver.submit(
      r.record(), allows: { _, _, _ in true },
      readVector: { _ in BlockDmaVector(address: 0x30000, bytes: 512) })
    // The live command sits on queue 1; an empty queue 0 is not enough.
    XCTAssertThrowsError(try driver.shutdown(timeoutNs: 1_000_000))
    m.completeIO(cq: 0x9000, qid: 2, head: 1, cid: 0, phase: 1)
    _ = try driver.poll(queue: 1)
    try driver.shutdown(timeoutNs: 1_000_000)
  }

  func testSingleQueueCompositionUnchanged() throws {
    let m = MultiQueueModel()
    var driver = try NVMeController.start(
      m,
      pages: NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000)!,
      depth: 8, epoch: 1
    ) { $0.first }
    XCTAssertEqual(driver.queueCount, 1)
    // One pair requested, zero based: dword 11 of the feature is zero,
    // exactly what the driver has always written.
    let features = m.commands.first { $0.op == 9 }
    XCTAssertEqual(features?.d11, 0)
    let creations = m.commands.filter { $0.op == 5 || $0.op == 1 }
    XCTAssertEqual(creations.map(\.qid), [1, 1])
    XCTAssertEqual(creations[0].d11, 1)
    XCTAssertEqual(creations[1].d11, 0x1_0001)
    // Polling through the legacy single-queue entry point is queue 0.
    let r = BlockRequest(
      id: 41, epoch: 1, lba: 0, blocks: 1, queue: 0, op: .write, qos: .standard,
      payload: .init(list: 0x20000, vectors: 1))!
    try driver.submit(
      r.record(), allows: { _, _, _ in true },
      readVector: { _ in BlockDmaVector(address: 0x30000, bytes: 512) })
    m.completeIO(cq: 0x4000, qid: 1, head: 1, cid: 0, phase: 1)
    let done = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(done.id, 41)
    XCTAssertEqual(done.queue, 0)
  }

  func testExtraQueuePagesValidateDistinctnessAndCeiling() {
    // Pages overlapping another pair are refused at construction.
    XCTAssertNil(
      NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000,
        ioQueues: [NVMeIOQueuePages(submission: 0x3000, completion: 0x9000)!]))
    // Sixty-three extra pairs are the composition ceiling, not sixty-four.
    XCTAssertNotNil(multiPages(extras: 63))
    var queues: [NVMeIOQueuePages] = []
    for i in 0..<64 {
      queues.append(
        NVMeIOQueuePages(
          submission: UInt64(0x10000 + i * 0x2000), completion: UInt64(0x11000 + i * 0x2000))!)
    }
    XCTAssertNil(
      NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000, ioQueues: queues))
  }
}
