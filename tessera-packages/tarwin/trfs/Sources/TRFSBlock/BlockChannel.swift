import TRFS
import TarwinBlock
import TarwinBlockWire
import TarwinIPC

/// The kernel halves of one hardware queue's A.4 ring pair: the request
/// producer and the completion consumer. A restarted driver gets a fresh
/// pair; a reset or exhausted mapping is never reattached.
public struct TrfsBlockRings: ~Copyable {
  public var requests: RingEndpoint
  public var completions: RingEndpoint
  public init(requests: consuming RingEndpoint, completions: consuming RingEndpoint) {
    self.requests = requests
    self.completions = completions
  }
}

public enum TrfsBlockEvent: ~Copyable {
  /// The driver signalled the completion ring, or another thread's turn in
  /// the channel made progress since this thread last held it.
  case completion
  /// The old driver instance is quiesced, its queues and DMA are reset and a
  /// new instance is attached to these fresh rings. Reported to one waiter,
  /// once.
  case restarted(TrfsBlockRings)
  /// The device is gone or its driver will not be restarted. Reported to
  /// every waiter from then on.
  case removed
}

/// What the device owner supplies to the kernel's own block client. Every
/// method is called with the channel serialized. Nothing here carries a key,
/// a CPU pointer to file-system memory or plaintext: the driver's whole view
/// of a transfer is the ring record plus the two DMA spans granted below.
public protocol TrfsBlockLink: ~Copyable {
  /// Map exactly `bytes` at `data` (device-writable only when the device
  /// fills it) and the 16-byte vector list at `list` (read-only) into the
  /// current driver's DMA domain. False means nothing was mapped.
  mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool
  /// Revoke both spans and finish cache maintenance. Returns only once no
  /// device access to them occurred after this call or remains possible,
  /// whatever happened to the driver. It is a no-op for spans not granted.
  mutating func retire(data: UInt64, bytes: Int, list: UInt64)
  /// Wake the driver: a request was published while it was idle.
  mutating func notify(queue: UInt32)
  /// Sleep until one of the events. The link gives up the channel's
  /// serialization while the thread sleeps and holds it again when this
  /// returns, so other threads submit and collect in the meantime. An event
  /// that arrived after the caller last held the channel is not lost: the
  /// call then returns at once. Returning `completion` with nothing new is
  /// allowed; every caller looks again. There is no timeout: an
  /// unresponsive driver is the device owner's to restart or remove, which
  /// ends the wait.
  mutating func wait(queue: UInt32) -> TrfsBlockEvent
  /// The driver broke the ring protocol (a malformed, duplicate, stale or
  /// unknown completion, or a corrupted cursor). The owner must quarantine
  /// it; a later `wait` then reports `restarted` or `removed`.
  mutating func fault(queue: UInt32)
  /// A section 27.3 block event of this device: a request that reached the
  /// driver or a completion accepted from it. The device owner forwards it
  /// to the device's hook point and trace ring; the default observes
  /// nothing.
  mutating func observe(_ event: BlockEvent)
  /// Section 20.2: the I/O class of the thread running this call, which is
  /// the thread a command made now is issued for; `IoQos(threadQos:
  /// ioCeiling:)` of its effective class and its job's I/O ceiling. Nil
  /// where no thread exists yet (the boot path before the scheduler runs);
  /// the command then carries the class its volume link was made with.
  ///
  /// Reporting is mutable for the same reason as
  /// `BlockQosThreading.threadReport`: answering the current effective class
  /// can first fold elapsed execution, inheritance or wake accounting into
  /// the running thread's scheduler slot. A threadless or purely fielded
  /// implementation simply does not mutate.
  mutating func issuer() -> IoQos?
}

extension TrfsBlockLink where Self: ~Copyable {
  public mutating func observe(_ event: BlockEvent) {}
  public mutating func issuer() -> IoQos? { nil }
}

/// One command a thread has submitted and not yet collected. The channel's
/// table of these is kernel-owned pinned storage; position `n` owns vector
/// list element `n`.
public struct TrfsBlockSubmission {
  var id: UInt64 = 0
  var data: UInt64 = 0
  var bytes: Int = 0
  var queue: UInt32 = 0
  /// First position whose ID hashes here, and the next position with the
  /// same hash or, for an empty position, the next empty one.
  var bucket: Int32 = -1
  var chain: Int32 = -1
  var transfers = false
  var deviceWrites = false
  var status: BlockStatus?
  public init() {}
}

public enum TrfsBlockBegin: Equatable {
  /// Accepted; the token names the submission until `end`.
  case started(Int)
  /// Every submission position or scheduler slot is taken, or the channel is
  /// serving another hardware queue. Collecting a command makes room.
  case busy
  /// Refused before any device access: the device is gone or does not
  /// support the command, or its span is malformed or was not granted.
  case refused
}

/// The channel's pinned submission storage: a slab of elements allocated
/// and pinned by the caller, who keeps it alive for as long as the channel
/// exists and touches it only through the channel. Tarwin
/// section 8.1 rule 1: the unsafe pointer enters here once. The slab is
/// indexed only with a token the channel issued, a position its own bucket
/// chain produced or an index it has compared with `count`; the accessor
/// asserts that. Mutual exclusion between accesses is the channel's
/// serialization.
@safe
struct SubmissionTable: @unchecked Sendable {
  private let base: UnsafeMutablePointer<TrfsBlockSubmission>
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` outlives every
  // copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init(_ storage: UnsafeMutableBufferPointer<TrfsBlockSubmission>) {
    unsafe self.base = storage.baseAddress!
    self.count = storage.count
  }

  subscript(index: Int) -> TrfsBlockSubmission {
    // Invariant: `index` is a slot of this slab (the channel's obligation,
    // stated on the type and asserted here), and the slab is initialized and
    // alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    unsafeAddress {
      assert(index >= 0 && index < count)
      return unsafe UnsafePointer(base + index)
    }
    // Invariant: As for the read accessor.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress {
      assert(index >= 0 && index < count)
      return unsafe base + index
    }
  }

  /// Initialize every slot as empty, linked into one free chain.
  // Invariant: `index` is a slot of this slab by construction of the loop,
  // the slab is alive by the initializer's contract and the channel's public
  // initialization contract leaves it uninitialized, so this initializes
  // rather than overwriting it.
  @_semantics("tarwin.context.any")
  func initializeEmpty() {
    for index in 0..<count {
      var empty = TrfsBlockSubmission()
      empty.chain = index + 1 < count ? Int32(index + 1) : -1
      unsafe (base + index).initialize(to: empty)
    }
  }
}

/// The kernel file system's exclusive client of one block device:
/// scheduler, rings, and one pinned vector-list element per command it can
/// have outstanding. Calls are serialized, but a thread sleeping in `run`
/// has let go, so the commands of several threads are outstanding together
/// and the scheduler orders them by the class each was issued at (section
/// 20.2). Commands are published, replayed across driver restarts and
/// retired here.
@safe
public struct TrfsBlockChannel<Link: TrfsBlockLink & ~Copyable>: ~Copyable {
  public var scheduler: BlockQueue
  public var link: Link
  var rings: TrfsBlockRings
  let list: SectorPin
  let table: SubmissionTable
  var vacant: Int32 = -1
  /// Submissions begun and not yet ended.
  public private(set) var outstanding = 0
  var serving: UInt32 = 0

  /// `submissions` is uninitialized kernel-owned pinned storage for as many
  /// commands as may be outstanding together; `vectorList` is a kernel-owned
  /// pinned span holding one 16-byte vector element for each of them,
  /// disjoint from every data pin used with this channel.
  public init?(
    scheduler: consuming BlockQueue, rings: consuming TrfsBlockRings, link: consuming Link,
    vectorList: SectorPin, submissions: UnsafeMutableBufferPointer<TrfsBlockSubmission>
  ) {
    guard vectorList.physical % 8 == 0, !scheduler.offline, scheduler.count == 0,
      submissions.count > 0, submissions.count <= Int(Int32.max),
      unsafe vectorList.bytes.count / 16 >= submissions.count
    else { return nil }
    // Invariant: `submissions` is the caller-pinned slab the type contract
    // states; the table only ever indexes it inside `count`, asserted in
    // the accessor.
    let table = unsafe SubmissionTable(submissions)
    table.initializeEmpty()
    self.scheduler = scheduler
    self.rings = rings
    self.link = link
    self.list = vectorList
    self.table = table
    self.vacant = 0
  }

  public var limits: BlockLimits { scheduler.limits }
  public var removed: Bool { scheduler.offline }

  private func disjoint(_ data: UInt64, _ bytes: Int) -> Bool {
    guard bytes > 0, bytes <= Int(UInt32.max), UInt64(bytes - 1) <= UInt64.max - data else {
      return false
    }
    let span = UInt64(table.count) * 16
    return data >= list.physical ? data - list.physical >= span : list.physical - data >= UInt64(bytes)
  }

  private func element(_ token: Int) -> UInt64 { list.physical + UInt64(token) * 16 }

  private static func find(
    _ id: UInt64, in table: SubmissionTable
  ) -> Int? {
    guard id != 0 else { return nil }
    var at = table[Int(id % UInt64(table.count))].bucket
    while at >= 0 {
      if table[Int(at)].id == id { return Int(at) }
      at = table[Int(at)].chain
    }
    return nil
  }

  private static func record(
    _ status: BlockStatus, for id: UInt64,
    in table: SubmissionTable
  ) {
    if let at = find(id, in: table), table[at].status == nil { table[at].status = status }
  }

  /// Submit one command. For a data command the span is granted here and
  /// stays granted until `end`.
  public mutating func begin(_ command: BlockCommand, data: UInt64 = 0, bytes: Int = 0)
    -> TrfsBlockBegin
  {
    let transfers = command.op == .read || command.op == .write || command.op == .fua
      || command.op == .atomic
    if transfers {
      let (expected, overflow) = command.blocks.multipliedReportingOverflow(
        by: UInt64(limits.blockBytes))
      guard !overflow, disjoint(data, bytes), UInt64(bytes) == expected else { return .refused }
    }
    if scheduler.offline { return .refused }
    guard vacant >= 0, scheduler.count < scheduler.pendingLimit,
      outstanding == 0 || serving == command.queue
    else { return .busy }
    guard scheduler.accepts(command) else { return .refused }
    let token = Int(vacant)
    if transfers {
      let at = token * 16
      // Invariant: `at` is the first byte of the token's own 16-byte element
      // of the pinned vector list, which is alive for the channel's whole
      // life, so the whole element is writable here.
      unsafe list.bytes.storeBytes(of: data.littleEndian, toByteOffset: at, as: UInt64.self)
      unsafe list.bytes.storeBytes(of: UInt32(bytes).littleEndian, toByteOffset: at + 8, as: UInt32.self)
      unsafe list.bytes.storeBytes(of: 0, toByteOffset: at + 12, as: UInt32.self)
      guard
        link.grant(
          data: data, bytes: bytes, deviceWrites: command.op == .read, list: element(token))
      else { return .refused }
    }
    let id = scheduler.enqueue(command)
    guard id != 0 else {
      if transfers { link.retire(data: data, bytes: bytes, list: element(token)) }
      return .refused
    }
    vacant = table[token].chain
    let home = Int(id % UInt64(table.count))
    table[token].id = id
    table[token].data = data
    table[token].bytes = bytes
    table[token].queue = command.queue
    table[token].transfers = transfers
    table[token].deviceWrites = command.op == .read
    table[token].status = nil
    table[token].chain = table[home].bucket
    table[home].bucket = Int32(token)
    outstanding += 1
    serving = command.queue
    return .started(token)
  }

  /// The terminal status of a submission, nil while it has none.
  public func status(_ token: Int) -> BlockStatus? {
    token >= 0 && token < table.count && table[token].id != 0 ? table[token].status : nil
  }

  /// Collect a finished submission: retire its spans and free its position.
  /// Nil, and nothing changes, while it has no terminal status.
  public mutating func end(_ token: Int) -> BlockStatus? {
    guard let status = status(token) else { return nil }
    let entry = table[token]
    if entry.transfers { link.retire(data: entry.data, bytes: entry.bytes, list: element(token)) }
    let home = Int(entry.id % UInt64(table.count))
    if table[home].bucket == Int32(token) {
      table[home].bucket = entry.chain
    } else {
      var at = table[home].bucket
      while at >= 0 {
        let following = table[Int(at)].chain
        if following == Int32(token) {
          table[Int(at)].chain = entry.chain
          break
        }
        at = following
      }
    }
    table[token].id = 0
    table[token].status = nil
    table[token].chain = vacant
    vacant = Int32(token)
    outstanding -= 1
    return status
  }

  /// One turn of the channel: accept the completions the driver has posted,
  /// then publish every command the scheduler will issue now. Whoever holds
  /// the channel does this for all submitters.
  public mutating func pump(queue: UInt32) {
    let table = table
    var record = RingRecord()
    drain: while true {
      switch rings.completions.pop(into: &record) {
      case .transferred:
        var finished: BlockEvent?
        let known = scheduler.finish(
          queue: queue, record: record, events: { finished = $0 }
        ) { done, result in
          Self.record(result, for: done, in: table)
        }
        if let finished { link.observe(finished) }
        if !known {
          link.fault(queue: queue)
          break drain
        }
      case .wait:
        break drain
      default:
        link.fault(queue: queue)
        break drain
      }
    }
    let first = list.physical
    var wake = false
    publish: while true {
      var raised: BlockEvent?
      let published = scheduler.publish(
        queue: queue,
        payload: { issued, _ in
          guard let at = Self.find(issued, in: table) else { return nil }
          return table[at].transfers
            ? BlockPayload(list: first + UInt64(at) * 16, vectors: 1) : BlockPayload()
        }, ring: &rings.requests, events: { raised = $0 })
      if let raised { link.observe(raised) }
      switch published {
      case .ring(.transferred(let idle)):
        if idle { wake = true }
      case .idle, .ring(.wait):
        break publish
      case .invalid, .ring:
        link.fault(queue: queue)
        break publish
      }
    }
    if wake { link.notify(queue: queue) }
  }

  private mutating func remove() {
    let table = table
    scheduler.removeDevice { Self.record(.removed, for: $0, in: table) }
  }

  /// Take in what a wait reported. A restart replays every unfinished
  /// command in its original order under fresh grants; a removal ends them
  /// all.
  public mutating func absorb(_ event: consuming TrfsBlockEvent) {
    switch consume event {
    case .completion:
      break
    case .restarted(let fresh):
      rings = fresh
      // Grants die with the old DMA domain; the replay needs the new one.
      for token in 0..<table.count where table[token].id != 0 && table[token].transfers {
        link.retire(data: table[token].data, bytes: table[token].bytes, list: element(token))
      }
      guard scheduler.restart() else { return remove() }
      for token in 0..<table.count
      where table[token].id != 0 && table[token].transfers && table[token].status == nil {
        guard
          link.grant(
            data: table[token].data, bytes: table[token].bytes,
            deviceWrites: table[token].deviceWrites, list: element(token))
        else { return remove() }
      }
    case .removed:
      remove()
    }
  }

  /// Run one command to its terminal status, sleeping in the link while the
  /// device works. For a data command the span is granted first and always
  /// retired before this returns. Nil means the command was refused before
  /// any device access.
  public mutating func run(_ command: BlockCommand, data: UInt64 = 0, bytes: Int = 0)
    -> BlockStatus?
  {
    var token = -1
    while token < 0 {
      switch begin(command, data: data, bytes: bytes) {
      case .started(let started):
        token = started
      case .refused:
        return nil
      case .busy:
        // Other threads' commands fill the channel; one of them finishing
        // makes room once its thread has collected it. This thread takes
        // its turn for them meanwhile.
        pump(queue: serving)
        absorb(link.wait(queue: serving))
      }
    }
    while table[token].status == nil {
      pump(queue: command.queue)
      if table[token].status != nil { break }
      absorb(link.wait(queue: command.queue))
    }
    return end(token)
  }
}
