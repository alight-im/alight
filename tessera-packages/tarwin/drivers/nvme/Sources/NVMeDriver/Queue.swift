/// Access is relative to a mapped BAR or to retained coherent DMA grants,
/// never physical host addresses. Release orders SQ writes before a doorbell;
/// acquire orders reads of CQ and payload after observing the phase tag.
public protocol NVMeAccess: AnyObject {
  var barBytes: UInt64 { get }
  func register(_ offset: UInt64) -> UInt32
  func setRegister(_ offset: UInt64, _ value: UInt32)
  func load(_ iova: UInt64) -> UInt32
  func store(_ iova: UInt64, _ value: UInt32)
  func acquire()
  func release()
  func nowNs() -> UInt64
  func pause()
}
public enum NVMeError: Error, Equatable {
  case configuration, busy, timeout, device, protocolFault
  case command(UInt16)
}
/// The pages of one additional I/O queue pair, wire queue 1 and above
/// (queue identifiers 2 and above). Each pair owns its private
/// device-readable PRP list pool: a list page is a command's until that
/// command's validated completion, and two queues complete independently,
/// so no page is ever shared across pairs.
public struct NVMeIOQueuePages {
  let sq: UInt64, cq: UInt64
  let lists: [UInt64]
  var pages: [UInt64] { [sq, cq] + lists }
  public init?(submission: UInt64, completion: UInt64, prpLists: [UInt64] = []) {
    sq = submission
    cq = completion
    lists = prpLists
    guard lists.count <= 63, pages.allSatisfy({ $0 != 0 && $0 & 4095 == 0 }),
      Set(pages).count == pages.count
    else { return nil }
  }
}
public struct NVMePages {
  let aSQ: UInt64, aCQ: UInt64, sq: UInt64, cq: UInt64, scratch: UInt64
  let lists: [UInt64]
  let ioQueues: [NVMeIOQueuePages]
  var pages: [UInt64] {
    [aSQ, aCQ, sq, cq, scratch] + lists + ioQueues.flatMap(\.pages)
  }
  /// Queue, Identify and optional device-readable PRP list pages are pinned
  /// and exclusive to this controller epoch. `ioQueues`
  /// supplies the pages of additional I/O queue pairs in wire-queue order:
  /// wire queue 0 is always the pair of `submission`/`completion` (queue
  /// identifier 1), and `ioQueues[i]` is wire queue i + 1 (queue identifier
  /// i + 2). At most 63 additional pairs, a 64-pair composition ceiling:
  /// reference machines expose far fewer hardware queues than processors
  /// and Tarwin's block layer assigns one ring pair per hardware queue.
  /// Without `ioQueues` the controller is composed exactly as it always
  /// was: one I/O queue pair, requests naming any other queue refused.
  public init?(
    adminSubmission: UInt64, adminCompletion: UInt64, submission: UInt64, completion: UInt64,
    identify: UInt64, prpLists: [UInt64] = [], ioQueues: [NVMeIOQueuePages] = []
  ) {
    aSQ = adminSubmission
    aCQ = adminCompletion
    sq = submission
    cq = completion
    scratch = identify
    lists = prpLists
    self.ioQueues = ioQueues
    guard lists.count <= 63, ioQueues.count <= 63,
      pages.allSatisfy({ $0 != 0 && $0 & 4095 == 0 }),
      Set(pages).count == pages.count
    else { return nil }
  }
  func disjoint(_ addr: UInt64, _ length: UInt64) -> Bool {
    length != 0 && length - 1 <= .max - addr
      && pages.allSatisfy { addr >= $0 ? addr - $0 >= 4096 : $0 - addr >= length }
  }
}
struct Command {
  let opcode: UInt8
  var ns: UInt32 = 0, prp1: UInt64 = 0, prp2: UInt64 = 0, d10: UInt32 = 0, d11: UInt32 = 0,
    d12: UInt32 = 0, d13: UInt32 = 0
  init(_ op: UInt8) { opcode = op }
}
enum PrivatePayload {
  case none
  case prpList(ArraySlice<UInt64>)
  case deallocate(lba: UInt64, blocks: UInt32)
}
struct Done { let token: UInt64, status: UInt16, result: UInt32 }
@usableFromInline internal let defaultNVMeCommandTimeoutNs: UInt64 = 5_000_000_000
struct Queue: ~Copyable {
  let id: Int, depth: Int, sq: UInt64, cq: UInt64, db: UInt64, stride: UInt64
  private var tail = 0, sqHead = 0, head = 0, phase: UInt32 = 1, next: UInt16 = 0
  private var live: [UInt16: (
    token: UInt64, fetchedAfter: UInt64, lists: [UInt64], submittedAt: UInt64
  )] = [:]
  private let listPages: [UInt64], commandTimeoutNs: UInt64
  private var issued: UInt64 = 0, fetched: UInt64 = 0
  private var pending: [Done] = []
  private(set) var poisoned = false
  private(set) var timedOut = false
  var listPageCount: Int { listPages.count }
  var idle: Bool { live.isEmpty && pending.isEmpty }
  init(
    id: Int, depth: Int, sq: UInt64, cq: UInt64, stride: UInt64, lists: [UInt64] = [],
    commandTimeoutNs: UInt64 = defaultNVMeCommandTimeoutNs
  ) {
    self.id = id
    self.depth = depth
    self.sq = sq
    self.cq = cq
    self.stride = stride
    self.commandTimeoutNs = commandTimeoutNs
    listPages = lists
    db = 0x1000 + UInt64(2 * id) * stride
  }
  private func expired(_ io: any NVMeAccess) -> Bool {
    let now = io.nowNs()
    return live.values.contains { now &- $0.submittedAt >= commandTimeoutNs }
  }
  mutating func submit(
    _ cmd: Command, _ token: UInt64, _ io: any NVMeAccess,
    payload: PrivatePayload = .none
  ) throws {
    guard !poisoned else { throw NVMeError.protocolFault }
    guard !timedOut else { throw NVMeError.timeout }
    // Admission first takes every completion the device has already made
    // visible. Only then is a live command's deadline judged; this keeps a
    // completion the caller had not yet polled from being misread as a
    // timeout, and frees that completion's queue credit and private list.
    try reapVisible(io)
    if expired(io) {
      timedOut = true
      throw NVMeError.timeout
    }
    let new = (tail + 1) % depth
    guard new != sqHead, issued != .max, live.count < depth - 1,
      !live.values.contains(where: { $0.token == token })
    else {
      throw NVMeError.busy
    }
    while live[next] != nil { next &+= 1 }
    func privatePages(_ count: Int) throws -> [UInt64] {
      guard !listPages.isEmpty, count <= listPages.count else { throw NVMeError.configuration }
      var chosen: [UInt64] = []
      for page in listPages where chosen.count < count {
        if !live.values.contains(where: { $0.lists.contains(page) }) { chosen.append(page) }
      }
      guard chosen.count == count else { throw NVMeError.busy }
      return chosen
    }
    var lists: [UInt64] = []
    var prp1 = cmd.prp1
    var prp2 = cmd.prp2
    switch payload {
    case .none: break
    case .prpList(let listEntries):
      guard listEntries.count >= 2,
        listEntries.count <= prpListEntryCapacity(listPages: listPages.count), prp2 == 0
      else { throw NVMeError.configuration }
      let pages = try privatePages(prpListPagesNeeded(entries: listEntries.count))
      lists = pages
      prp2 = pages[0]
      var entries = listEntries.makeIterator()
      var remaining = listEntries.count
      for (position, page) in pages.enumerated() {
        let last = position == pages.count - 1
        let dataEntries = last ? min(512, remaining) : 511
        for slot in 0..<dataEntries {
          guard let addr = entries.next() else { throw NVMeError.configuration }
          io.store(page + UInt64(slot * 8), UInt32(truncatingIfNeeded: addr))
          io.store(page + UInt64(slot * 8 + 4), UInt32(addr >> 32))
        }
        remaining -= dataEntries
        if !last {
          let next = pages[position + 1]
          io.store(page + 511 * 8, UInt32(truncatingIfNeeded: next))
          io.store(page + 511 * 8 + 4, UInt32(next >> 32))
        }
      }
      guard remaining == 0, entries.next() == nil else { throw NVMeError.configuration }
    case .deallocate(let lba, let blocks):
      guard cmd.opcode == 9, cmd.d10 == 0, cmd.d11 == 4, cmd.d12 == 0, blocks != 0,
        prp1 == 0, prp2 == 0
      else { throw NVMeError.configuration }
      let page = try privatePages(1)[0]
      lists = [page]
      prp1 = page
      io.store(page, 0)
      io.store(page + 4, blocks)
      io.store(page + 8, UInt32(truncatingIfNeeded: lba))
      io.store(page + 12, UInt32(lba >> 32))
    }
    let cid = next
    next &+= 1
    let entry = sq + UInt64(tail * 64)
    for i in 0..<16 {
      let v: UInt32 =
        switch i {
        case 0: UInt32(cid) << 16 | UInt32(cmd.opcode)
        case 1: cmd.ns
        case 6: UInt32(truncatingIfNeeded: prp1)
        case 7: UInt32(prp1 >> 32)
        case 8: UInt32(truncatingIfNeeded: prp2)
        case 9: UInt32(prp2 >> 32)
        case 10: cmd.d10
        case 11: cmd.d11
        case 12: cmd.d12
        case 13: cmd.d13
        default: 0
        }
      io.store(entry + UInt64(i * 4), v)
    }
    issued += 1
    tail = new
    io.release()
    io.setRegister(db, UInt32(tail))
    live[cid] = (token, issued, lists, io.nowNs())
  }
  private mutating func reap(_ io: any NVMeAccess) throws -> Done? {
    let entry = cq + UInt64(head * 16)
    let last = io.load(entry + 12)
    guard (last >> 16) & 1 == phase else { return nil }
    io.acquire()
    let sqInfo = io.load(entry + 8)
    let new = Int(sqInfo & 0xffff)
    let cid = UInt16(truncatingIfNeeded: last)
    let advanced = UInt64((new - sqHead + depth) % depth)
    guard Int(sqInfo >> 16) == id, new < depth, advanced <= issued - fetched,
      let item = live[cid], item.fetchedAfter <= fetched + advanced
    else {
      poisoned = true
      throw NVMeError.protocolFault
    }
    fetched += advanced
    live.removeValue(forKey: cid)
    let result = Done(token: item.token, status: UInt16(last >> 17), result: io.load(entry))
    sqHead = new
    head += 1
    if head == depth {
      head = 0
      phase ^= 1
    }
    io.release()
    io.setRegister(db + stride, UInt32(head))
    return result
  }
  private mutating func reapVisible(_ io: any NVMeAccess) throws {
    while let done = try reap(io) { pending.append(done) }
  }
  mutating func poll(_ io: any NVMeAccess) throws -> Done? {
    if poisoned || timedOut {
      // Validated completions taken before the terminal evidence are exact
      // evidence and cost no device access.
      if !pending.isEmpty { return pending.removeFirst() }
      throw poisoned ? NVMeError.protocolFault : .timeout
    }
    try reapVisible(io)
    // Every completion visible at this sample has been taken before deadlines
    // are judged, so a visible completion cannot be mistaken for a timeout
    // and unrelated completions cannot starve timeout detection.
    if expired(io) {
      timedOut = true
      throw NVMeError.timeout
    }
    if !pending.isEmpty { return pending.removeFirst() }
    return nil
  }
}

/// PRP data entries a pool can hold, excluding the direct PRP1. One page
/// holds 512 entries when it is the whole list; once a chain is needed,
/// every non-final page's last entry is the next page's address, so a pool
/// of n pages holds 512 + (n - 1) * 511 data entries.
func prpListEntryCapacity(listPages count: Int) -> Int {
  count == 0 ? 0 : 512 + (count - 1) * 511
}

/// Data pages PRP1 plus a pool of list pages can name. Without a list the
/// two direct PRPs name two pages.
func prpDataPageCapacity(listPages count: Int) -> Int {
  count == 0 ? 2 : 1 + prpListEntryCapacity(listPages: count)
}

func prpListPagesNeeded(entries count: Int) -> Int {
  count <= 512 ? 1 : 1 + (count - 512 + 510) / 511
}
