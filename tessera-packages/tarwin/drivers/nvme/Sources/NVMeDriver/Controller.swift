import TarwinBlockWire
import TarwinIPC

/// One hardware queue's owner inside the controller. A class box is only
/// storage indirection: the enclosing controller is move-only, so each
/// queue still has exactly one owner.
private final class NVMeQueueLane {
  var queue: Queue
  init(_ queue: consuming Queue) { self.queue = queue }
}

/// NVM command set, polling, one admin queue and one I/O queue pair per
/// hardware queue the composition supplied pages for. Wire queue 0 is
/// queue identifier 1; wire queue `q` is identifier `q + 1`. Caller
/// serializes all methods; after timeout/fault keep every pin until the
/// slot drains DMA.
public struct NVMeController: ~Copyable {
  private let io: any NVMeAccess, pages: NVMePages
  private var lanes: [NVMeQueueLane]
  public let namespace: UInt32, limits: BlockLimits, epoch: UInt64
  public let maxTransferBytes: UInt64
  public let maxDiscardBlocks: UInt32
  /// Largest logical-block count admitted in one Write Zeroes command.
  public let maxZeroBlocks: UInt32
  private var stopped = false, timedOut = false, queuePoisoned = false
  /// The I/O queue pairs in service, wire queues 0..<queueCount. Always at
  /// least one: the first pair's pages are a startup requirement.
  public var queueCount: UInt32 { UInt32(lanes.count) }
  private init(
    io: any NVMeAccess, pages: NVMePages, lanes: [NVMeQueueLane], namespace: UInt32,
    limits: BlockLimits, epoch: UInt64, maxTransferBytes: UInt64, maxDiscardBlocks: UInt32,
    maxZeroBlocks: UInt32
  ) {
    self.io = io
    self.pages = pages
    self.lanes = lanes
    self.namespace = namespace
    self.limits = limits
    self.epoch = epoch
    self.maxTransferBytes = maxTransferBytes
    self.maxDiscardBlocks = maxDiscardBlocks
    self.maxZeroBlocks = maxZeroBlocks
  }
  /// Cold start only; no implicit reset of an enabled or shared controller.
  /// The caller selects one active namespace returned by Identify (first
  /// page of the active list). Fail rather than silently bind a different ID.
  public static func start(
    _ io: any NVMeAccess, pages: NVMePages, depth: Int, epoch: UInt64,
    commandTimeoutNs: UInt64 = defaultNVMeCommandTimeoutNs,
    select: ([UInt32]) -> UInt32?
  ) throws -> NVMeController {
    guard epoch != 0, commandTimeoutNs > 0, (2...64).contains(depth), io.barBytes >= 0x1010
    else {
      throw NVMeError.configuration
    }
    let cap = UInt64(io.register(0)) | UInt64(io.register(4)) << 32
    let stride = UInt64(4) << ((cap >> 32) & 15)
    // The completion-queue doorbell of the highest supplied pair sits at
    // index 2q+1; the whole doorbell extent must be inside the BAR.
    let doorbellEnd = 0x1000 + UInt64(2 * (1 + pages.ioQueues.count) + 1) * stride + 4
    guard cap & (1 << 37) != 0, cap >> 48 & 15 == 0, UInt64(depth - 1) <= cap & 65535,
      doorbellEnd <= io.barBytes, io.register(8) >= 0x10100,
      io.register(20) & 1 == 0, io.register(28) & 3 == 0
    else { throw NVMeError.configuration }
    let timeout = max(UInt64(1), (cap >> 24) & 255) * 500_000_000
    for base in pages.pages { for at in strideWords { io.store(base + at, 0) } }
    io.release()
    io.setRegister(12, .max)  // mask all vectors for polled queues
    io.setRegister(36, UInt32(depth - 1) * 0x10001)
    for (reg, addr) in [(UInt64(40), pages.aSQ), (48, pages.aCQ)] {
      io.setRegister(reg, UInt32(truncatingIfNeeded: addr))
      io.setRegister(reg + 4, UInt32(addr >> 32))
    }
    // 64-byte submission entries, 16-byte completion entries, enabled.
    io.setRegister(20, 6 << 16 | 4 << 20 | 1)
    let then = io.nowNs()
    while true {
      let status = io.register(28)
      guard status & 2 == 0 else { throw NVMeError.device }
      if status & 1 != 0 { break }
      guard io.nowNs() &- then < timeout else { throw NVMeError.timeout }
      io.pause()
    }
    var admin = Queue(id: 0, depth: depth, sq: pages.aSQ, cq: pages.aCQ, stride: stride)
    @discardableResult
    func execute(_ cmd: Command) throws -> UInt32 {
      try admin.submit(cmd, 1, io)
      let then = io.nowNs()
      while true {
        guard io.register(28) & 3 == 1 else { throw NVMeError.device }
        if let done = try admin.poll(io) {
          guard done.status == 0 else { throw NVMeError.command(done.status) }
          return done.result
        }
        guard io.nowNs() &- then < 5_000_000_000 else { throw NVMeError.timeout }
        io.pause()
      }
    }
    func identify(_ cns: UInt32, _ ns: UInt32) throws {
      var cmd = Command(6)
      cmd.ns = ns
      cmd.prp1 = pages.scratch
      cmd.d10 = cns
      try execute(cmd)
    }
    try identify(1, 0)
    let controllerPowerFailBlocks = UInt64(io.load(pages.scratch + 528) & 0xffff) + 1
    let mdts = UInt8(truncatingIfNeeded: io.load(pages.scratch + 76) >> 8)
    let sizes = io.load(pages.scratch + 512)
    let oncs = io.load(pages.scratch + 520)
    var writeZeroes = oncs & (1 << 3) != 0
    guard sizes & 15 <= 6, (sizes >> 4) & 15 >= 6, (sizes >> 8) & 15 <= 4, (sizes >> 12) & 15 >= 4,
      io.load(pages.scratch + 516) > 0
    else { throw NVMeError.configuration }
    var maxDiscard: UInt32 = 0
    // Until the command-set-specific page answers otherwise, one 4 KiB
    // controller page is the conservative write-zero ceiling. The value is
    // kept as a power-of-two page exponent because WZSL is encoded that way.
    var maxZeroPageShift = 0
    if oncs & (1 << 2) != 0 {
      // One range of one LBA is safe without optional command-set limits.
      maxDiscard = 1
    }
    if io.register(8) >= 0x10400 {
      do {
        try identify(6, 0)  // NVM command-set-specific Identify Controller, CSI = 0.
        let first = io.load(pages.scratch)
        let zeroShift = Int((first >> 8) & 0xff)
        if zeroShift != 0 {
          // WZSL counts minimum controller pages as a power of two. With the
          // ONCS Write Zeroes bit clear, a nonzero WZSL is itself the
          // controller's Write Zeroes support indication and hard ceiling.
          maxZeroPageShift = zeroShift
          writeZeroes = true
        }
        if maxDiscard != 0 {
          let single = io.load(pages.scratch + 4)
          let total = UInt64(io.load(pages.scratch + 8)) | UInt64(io.load(pages.scratch + 12)) << 32
          if single != 0, total != 0 {
            maxDiscard = UInt32(min(UInt64(single), total))
          }
        }
      } catch NVMeError.command(let status) where [1, 2].contains(status & 0x7ff) {
        // An older NVM controller may not implement this CNS.
      }
    }
    try identify(2, 0)
    var ids = [UInt32]()
    for at in strideWords {
      let n = io.load(pages.scratch + at)
      if n == 0 { break }
      guard n != .max, n > (ids.last ?? 0) else { throw NVMeError.protocolFault }
      ids.append(n)
    }
    guard let ns = select(ids), ids.contains(ns) else { throw NVMeError.configuration }
    try identify(0, ns)
    let blocks = UInt64(io.load(pages.scratch)) | UInt64(io.load(pages.scratch + 4)) << 32
    let capacity = UInt64(io.load(pages.scratch + 8)) | UInt64(io.load(pages.scratch + 12)) << 32
    let caps = io.load(pages.scratch + 24)
    let fmt = (caps >> 16) & 255
    guard capacity != 0, capacity <= blocks, fmt < 16, fmt <= (caps >> 8) & 255,
      io.load(pages.scratch + 28) & 0x0700 == 0
    else {
      throw NVMeError.configuration
    }
    let format = io.load(pages.scratch + 128 + UInt64(fmt) * 4)
    let shift = (format >> 16) & 255
    // Controller AWUPF is the cross-namespace power-fail floor and remains
    // valid even across namespace atomic boundaries. A namespace with
    // NSABP and nonzero NAWUPF may offer a larger unit (both are zero
    // based; zero NAWUPF means the controller baseline). Tarwin exposes one
    // exact aligned unit. A larger namespace unit is used only when it can
    // never straddle its power-fail boundary: the unit must divide both the
    // boundary size and its offset phase. The controller baseline remains
    // the answer when malformed or incompatible namespace parameters offer
    // no larger exact unit.
    var unit = min(controllerPowerFailBlocks, blocks)
    if caps & 2 != 0 {
      let namespaceField = UInt64(io.load(pages.scratch + 36) & 0xffff)
      if namespaceField != 0 {
        let namespaceBlocks = namespaceField + 1
        let boundaryField = UInt64(io.load(pages.scratch + 44) & 0xffff)
        let boundaryOffset = UInt64((io.load(pages.scratch + 40) >> 16) & 0xffff)
        if namespaceBlocks >= controllerPowerFailBlocks {
          var enhanced = min(namespaceBlocks, blocks)
          if boundaryField != 0 {
            let boundary = boundaryField + 1
            if boundary >= namespaceBlocks, boundaryOffset <= boundary {
              if boundary % enhanced != 0 || boundaryOffset % enhanced != 0 {
                enhanced = min(enhanced, boundary)
                while enhanced > 1,
                  boundary % enhanced != 0 || boundaryOffset % enhanced != 0
                { enhanced -= 1 }
              }
            } else {
              enhanced = 0
            }
          }
          unit = max(unit, enhanced)
        }
      }
    }
    let atomicUnit = UInt32(unit)
    guard (9...12).contains(shift), format & 65535 == 0 else { throw NVMeError.configuration }
    // One controller page holds 2^(12 - shift) logical blocks; NLB's
    // sixteen bits cap every command at 65536 blocks regardless of WZSL.
    let zeroBlockShift = maxZeroPageShift + 12 - Int(shift)
    let maxZeroBlocks = writeZeroes
      ? UInt32(zeroBlockShift >= 16 ? 65536 : 1 << zeroBlockShift) : 0
    // Number of Queues, both counts zero based: request exactly one pair
    // per hardware queue the composition supplied pages for. A controller
    // may grant fewer; what it grants is dword 0 of the completion (NSQA
    // in the high half, NCQA in the low). Never use more than requested,
    // whatever the answer claims.
    let requestedPairs = 1 + pages.ioQueues.count
    var number = Command(9)
    number.d10 = 7
    number.d11 = UInt32(requestedPairs - 1) << 16 | UInt32(requestedPairs - 1)
    let allocation = try execute(number)
    let grantedPairs = Int(min(allocation >> 16, allocation & 0xffff)) + 1
    let pairs = min(requestedPairs, grantedPairs)
    // Block limits are device-wide while every queue owns its own PRP pool.
    // The smallest pool of a pair actually established is therefore the
    // composition ceiling: a request admitted under it is within every
    // hardware queue's list capacity, while larger pools still add
    // concurrency on their own queue.
    let listPoolFloor = ([pages.lists.count] + pages.ioQueues.prefix(pairs - 1).map {
      $0.lists.count
    }).min() ?? 0
    if listPoolFloor == 0 { maxDiscard = 0 }
    let maxBytes = transferLimit(mdts: mdts, listPages: listPoolFloor, blockShift: shift)
    guard
      let limits = BlockLimits(
        capacity: blocks, blockBytes: 1 << shift,
        maxVectors: UInt32(prpDataPageCapacity(listPages: listPoolFloor)),
        flush: true, fua: true,
        discard: maxDiscard != 0, zero: writeZeroes,
        readOnly: (io.load(pages.scratch + 96) >> 24) & 1 != 0,
        atomicUnit: atomicUnit)
    else { throw NVMeError.configuration }
    var create = Command(5)
    create.prp1 = pages.cq
    create.d10 = UInt32(depth - 1) << 16 | 1
    create.d11 = 1
    try execute(create)
    create = Command(1)
    create.prp1 = pages.sq
    create.d10 = UInt32(depth - 1) << 16 | 1
    create.d11 = 0x1_0001
    try execute(create)
    var lanes = [
      NVMeQueueLane(
        Queue(
          id: 1, depth: depth, sq: pages.sq, cq: pages.cq, stride: stride, lists: pages.lists,
          commandTimeoutNs: commandTimeoutNs))
    ]
    // Each further pair in queue-identifier order, its completion queue
    // before the submission queue that names it: an identifier's completion
    // queue must exist before its submission queue is created.
    for extra in pages.ioQueues.prefix(pairs - 1) {
      let qid = UInt32(lanes.count + 1)
      create = Command(5)
      create.prp1 = extra.cq
      create.d10 = UInt32(depth - 1) << 16 | qid
      create.d11 = 1
      try execute(create)
      create = Command(1)
      create.prp1 = extra.sq
      create.d10 = UInt32(depth - 1) << 16 | qid
      create.d11 = qid << 16 | 1
      try execute(create)
      lanes.append(
        NVMeQueueLane(
          Queue(
            id: Int(qid), depth: depth, sq: extra.sq, cq: extra.cq, stride: stride,
            lists: extra.lists, commandTimeoutNs: commandTimeoutNs)))
    }
    return NVMeController(
      io: io, pages: pages, lanes: lanes,
      namespace: ns,
      limits: limits, epoch: epoch, maxTransferBytes: maxBytes, maxDiscardBlocks: maxDiscard,
      maxZeroBlocks: maxZeroBlocks)
  }
  /// Caller resolves the validated read-only vector table once, pinning all
  /// granted ranges until completion or positive reset/domain-drain.
  public mutating func submit(
    _ record: borrowing RingRecord, allows: (UInt64, UInt64, Bool) -> Bool,
    readVector: (UInt64) -> BlockDmaVector?
  ) throws {
    guard !timedOut else { throw NVMeError.timeout }
    guard !queuePoisoned else { throw NVMeError.protocolFault }
    guard !stopped, io.register(28) & 3 == 1 else {
      stopped = true
      throw NVMeError.device
    }
    // The record's own queue word names its hardware queue. A queue the
    // composition never established is refused before anything is written.
    let wireQueue = record.words[13]
    guard wireQueue < UInt32(lanes.count),
      let r = BlockRequest(record: record, epoch: epoch, queue: wireQueue), limits.supports(r)
    else {
      throw NVMeError.configuration
    }
    let opcode: UInt8
    switch r.op {
    case .read: opcode = 2
    case .write, .fua, .atomic: opcode = 1
    case .flush: opcode = 0
    case .zero: opcode = 8
    case .discard: opcode = 9
    default: throw NVMeError.configuration
    }
    var cmd = Command(opcode)
    var payload = PrivatePayload.none
    cmd.ns = namespace
    if r.op == .read || r.op == .write || r.op == .fua || r.op == .atomic {
      let listBytes = UInt64(r.payload.vectors) * 16
      guard r.blocks <= maxTransferBytes / UInt64(limits.blockBytes),
        pages.disjoint(r.payload.list, listBytes),
        allows(r.payload.list, listBytes, false)
      else { throw NVMeError.configuration }
      var spans: [BlockDmaVector] = []
      for i in 0..<r.payload.vectors {
        guard let v = readVector(r.payload.list + UInt64(i) * 16),
          pages.disjoint(v.address, UInt64(v.bytes))
        else { throw NVMeError.configuration }
        spans.append(v)
      }
      let laneListPages = lanes[Int(wireQueue)].queue.listPageCount
      guard
        spans.withUnsafeBufferPointer({ limits.checkVectors(r, snapshot: $0, validate: allows) }),
        let prps = pagePointers(spans, maxPages: prpDataPageCapacity(listPages: laneListPages))
      else { throw NVMeError.configuration }
      cmd.prp1 = prps[0]
      if prps.count == 2 { cmd.prp2 = prps[1] }
      if prps.count > 2 { payload = .prpList(prps.dropFirst()) }
    }
    if r.op == .zero {
      // No PRPs and no deallocate bit. NLB is sixteen bits, so a large
      // WZSL can never admit more than 65536 logical blocks in one command.
      guard r.blocks <= UInt64(maxZeroBlocks) else { throw NVMeError.configuration }
    }
    if r.op == .discard {
      guard r.blocks <= UInt64(maxDiscardBlocks) else { throw NVMeError.configuration }
      cmd.d11 = 4  // Single range (NR=0), Deallocate attribute.
      payload = .deallocate(lba: r.lba, blocks: UInt32(r.blocks))
    } else if r.op != .flush {
      cmd.d10 = UInt32(truncatingIfNeeded: r.lba)
      cmd.d11 = UInt32(r.lba >> 32)
      cmd.d12 = UInt32(r.blocks - 1) | (r.op == .fua ? 1 << 30 : 0)
    }
    do {
      try lanes[Int(wireQueue)].queue.submit(cmd, r.id, io, payload: payload)
    } catch {
      throw stopIfTerminal(error)
    }
  }
  private mutating func stopIfTerminal(_ error: Error) -> Error {
    if let nvmeError = error as? NVMeError {
      switch nvmeError {
      case .timeout: timedOut = true
      case .protocolFault: queuePoisoned = true
      default: break
      }
    }
    return error
  }
  /// Poll one hardware queue's completion queue. Completions carry the
  /// wire queue they completed on. Each queue completes independently and
  /// is polled independently: one ring pair per hardware queue means no
  /// queue's polling is another's business. Terminal evidence in any queue
  /// still ends the whole controller — the queues share one device epoch
  /// and one reset boundary.
  public mutating func poll(queue wireQueue: UInt32) throws -> BlockCompletion? {
    guard wireQueue < UInt32(lanes.count) else { throw NVMeError.configuration }
    let lane = lanes[Int(wireQueue)]
    if timedOut || queuePoisoned {
      // A completion validated before terminal evidence was latched is exact
      // evidence and does not require another controller read.
      guard let done = try lane.queue.poll(io) else { return nil }
      return BlockCompletion(
        id: done.token, epoch: epoch, queue: wireQueue, status: done.status == 0 ? .ok : .media)
    }
    guard !stopped, io.register(28) & 3 == 1 else {
      stopped = true
      throw NVMeError.device
    }
    let done: Done?
    do {
      done = try lane.queue.poll(io)
    } catch {
      throw stopIfTerminal(error)
    }
    guard let done else { return nil }
    return BlockCompletion(
      id: done.token, epoch: epoch, queue: wireQueue, status: done.status == 0 ? .ok : .media)
  }
  /// Poll the first hardware queue. In a single-queue composition this is
  /// the only queue; multi-queue compositions poll each queue by number.
  public mutating func poll() throws -> BlockCompletion? {
    try poll(queue: 0)
  }
  public mutating func shutdown(timeoutNs: UInt64) throws {
    guard !stopped, lanes.allSatisfy({ $0.queue.idle && !$0.queue.poisoned }), timeoutNs > 0
    else { throw NVMeError.busy }
    stopped = true
    let start = io.nowNs()
    let cc = io.register(20)
    io.setRegister(20, cc | 0x4000)
    while io.register(28) & 12 != 8 {
      guard io.nowNs() &- start < timeoutNs else { throw NVMeError.timeout }
      io.pause()
    }
    io.setRegister(20, 0)
    while io.register(28) & 1 != 0 {
      guard io.nowNs() &- start < timeoutNs else { throw NVMeError.timeout }
      io.pause()
    }
  }
}
private let strideWords = Swift.stride(from: UInt64(0), to: 4096, by: 4)
func transferLimit(mdts: UInt8, listPages: Int, blockShift: UInt32) -> UInt64 {
  let pageCapacity = prpDataPageCapacity(listPages: listPages)
  let capacityShift = 12 + Int.bitWidth - 1 - pageCapacity.leadingZeroBitCount
  // NLB is sixteen bits in every read and write. The byte ceiling is the
  // largest power-of-two controller-page count both the command's block
  // count and the composed PRP capacity can represent; MDTS lowers it to
  // the controller's own power-of-two transfer bound when there is one.
  var shift = min(16 + Int(blockShift), capacityShift)
  if mdts != 0 { shift = min(shift, 12 + Int(mdts)) }
  return UInt64(1) << shift
}

/// PRP1 may start within a page. A discontiguous grant can follow only
/// after the preceding page is exhausted. Never traverse a data page twice.
func pagePointers(_ spans: [BlockDmaVector], maxPages: Int) -> [UInt64]? {
  guard let first = spans.first, first.address & 3 == 0 else { return nil }
  var pages: [UInt64] = []
  var visited: Set<UInt64> = []
  var last: UInt64?
  for span in spans {
    var a = span.address
    var n = UInt64(span.bytes)
    guard a != 0, n != 0, n - 1 <= UInt64.max - a else { return nil }
    while n > 0 {
      if let last, last & 4095 != 4095 {
        guard a == last + 1 else { return nil }
      } else {
        guard pages.isEmpty || a & 4095 == 0, pages.count < maxPages,
          visited.insert(a >> 12).inserted
        else { return nil }
        pages.append(a)
      }
      let chunk = min(n, 4096 - (a & 4095))
      last = a + (chunk - 1)
      n -= chunk
      if n != 0 { a += chunk }
    }
  }
  return pages
}
