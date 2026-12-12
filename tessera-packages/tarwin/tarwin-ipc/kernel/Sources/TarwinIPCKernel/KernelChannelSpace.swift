import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPCChannels
import TarwinObject
import TarwinSync

/// The creator-selected depth of a channel queue (Tarwin §32). Storage is
/// always laid out for the space's maximum depth; a standard channel uses
/// only its fixed standard prefix, so selection itself is constant-time and
/// no queue memory is moved or compacted.
public enum KernelChannelQueueDepth: Equatable, Sendable {
  /// The default depth: 1,024 messages in a specification-sized space.
  case standard
  /// The maximum depth the space was built for: 65,536 messages in a
  /// specification-sized space.
  case extended
}

/// The space's bookkeeping for one channel. The pair and its two object
/// headers live in the space's parallel slabs at the same index, and the
/// pair's two queues in fixed regions of the queue slabs.
public struct ChannelSlot: ~Copyable {
  // Serializes every operation on the pair.
  fileprivate let lock = KernelSpinLock()
  // Under the lock. An end is closed once its queues were shut, and gone
  // once its header was destroyed: a gone header is never signalled again.
  fileprivate var closed: (Bool, Bool) = (false, false)
  fileprivate var gone: (Bool, Bool) = (false, false)
  // Under the space's gate: the free or retired chain, the koid index
  // chains, and each end's place in the chain of pending lifecycle work.
  fileprivate var next = -1
  fileprivate var chain: (Int, Int) = (-1, -1)
  fileprivate var koid: (UInt64, UInt64) = (0, 0)
  fileprivate var work: (UInt8, UInt8) = (0, 0)
  fileprivate var workNext: (Int, Int) = (-1, -1)
  fileprivate var liveEnds = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

// Bits of an end's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workClose: UInt8 = 2  // its last closeable handle has gone
private let workDead: UInt8 = 4  // its last reference has gone
private let workDestroyed: UInt8 = 8  // `destroy` was called; sticky

/// The kernel's storage for channels (Tarwin §16.1, §9.2 code 4).
///
/// Nothing is allocated. Channels come from a fixed pool whose size and
/// queue geometry the composition chooses at boot. Creating one takes a
/// slot from a free chain. An end is found from its header address by
/// arithmetic and from its koid through a chained index, so no operation's
/// cost grows with the number of channels.
///
/// Closing is deferred (the `ChannelPair` contract: a retire callback only
/// enqueues destruction). `lastHandleClosed` and `destroy` are what the
/// kernel's `CallMachine` hooks call for a channel; they run under whatever
/// locks the releasing path holds, so they only put the end on a chain of
/// pending work. `settle` does the work outside those locks: it shuts the
/// end's queues, drops every unread handle, tells the peer `PEER_CLOSED`
/// (Tarwin §9.6), and once both ends are destroyed takes the slot out of the
/// koid index and retires it. Dropping an unread handle to another channel,
/// or to this one, therefore neither recurses nor retakes a held lock,
/// however deeply channels were sent through channels.
///
/// A retired slot returns to the pool only after every handle lookup that
/// could still see its headers has left the object space's read epoch
/// (Tarwin §9.3, §15.1). The space drives grace periods of that shared
/// domain itself; the domain admits one at a time, whoever starts it.
///
/// Locks, outermost first: a process's handle-table lock, a channel's lock,
/// a wait table's bucket lock, then the gate here (a leaf). Every entry runs
/// with preemption disabled.
@safe
public struct KernelChannelSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new channel end (Tarwin §9.4): every right a channel
  /// supports, as Channel.create installs them.
  public static var initialRights: UInt64 {
    @_semantics("tarwin.context.any") get { 0x7cf }
  }

  /// The kernel's object space: handle lookups run in its read epoch.
  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  /// The most messages and bytes each direction of a channel can hold.
  public let messages: Int
  public let queueBytes: Int
  /// Messages each direction of a standard channel can hold. In a
  /// specification-sized space this is `ChannelQueue.defaultMessages`.
  public let standardMessages: Int

  private let slots: ChannelSlab<ChannelSlot>
  private let headers: ChannelSlab<ObjectHeader>
  private let pairs: ChannelSlab<ChannelPair>
  private let index: ChannelSlab<Int>
  private let lengths: ChannelSlab<ChannelSize>
  private let bytes: UnsafeMutableRawPointer
  private let grants: ChannelSlab<ObjectGrant>
  private let transfers: ChannelSlab<UInt64>?
  private let owners: ChannelSlab<UInt64>?
  /// The buffer accounts the queued bytes of this space's channels are
  /// charged to (Tarwin §13.13), or nil in a kernel without them.
  public let accounts: ChannelBufferAccounts?

  private let gate = KernelSpinLock()
  // All under the gate. Chains link slots through `next`, ends through
  // `workNext`; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let retiredTail = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTail = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  // Slots on the retired chain and in the batch waiting out its grace period.
  private let waiting = Atomic<Int>(0)
  private let graceCount = Atomic<Int>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. For `n` channel slots: `channelSlots` holds
  /// `n`, `channelHeaders` `2n`, `channelPairs` `n`; `channelIndex` has a
  /// power-of-two count; each of a channel's two queues owns `messages`
  /// entries of `queueLengths`, `queueBytes` bytes of `queueStorage`,
  /// `messages * 64` entries of `queueGrants` and, when the composition
  /// supports copy-on-write transfers, `messages` entries of
  /// `queueTransfers`. `queueLengths`, `queueStorage` and `queueTransfers`
  /// are initialized (zero-filled pages are); the rest may be uninitialized.
  /// With `accounts` and `queueOwners` (`messages` entries for each queue,
  /// uninitialized), the bytes a process has queued are charged to its
  /// buffer account (Tarwin §13.13); the two are given together.
  /// `messages` is the maximum queue depth the storage can form. A standard
  /// channel uses `standardMessages` of those entries, exactly
  /// `ChannelQueue.defaultMessages` in a specification-sized composition;
  /// an extended channel uses all `messages`, exactly
  /// `ChannelQueue.maxMessages` in one. When the parameter is nil the
  /// specification default is bounded by the storage, so a smaller fixed
  /// test or compatibility geometry keeps every channel at `messages`.
  /// Queue storage is touched only for channels in use and, within one,
  /// only for the entries its depth exposes, so the unexposed tail may be
  /// backed on demand. The koid source and the object space outlive this
  /// space.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    channelSlots: UnsafeMutableBufferPointer<ChannelSlot>,
    channelHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    channelPairs: UnsafeMutableBufferPointer<ChannelPair>,
    channelIndex: UnsafeMutableBufferPointer<Int>,
    messages: Int, queueBytes: Int, standardMessages: Int? = nil,
    queueLengths: UnsafeMutableBufferPointer<ChannelSize>,
    queueStorage: UnsafeMutableRawBufferPointer,
    queueGrants: UnsafeMutableBufferPointer<ObjectGrant>,
    queueTransfers: UnsafeMutableBufferPointer<UInt64>? = nil,
    queueOwners: UnsafeMutableBufferPointer<UInt64>? = nil,
    accounts: ChannelBufferAccounts? = nil
  ) {
    let standardDepth =
      standardMessages
      ?? min(ChannelQueue.defaultMessages, messages)
    guard let slots = unsafe ChannelSlab(channelSlots),
      let headers = unsafe ChannelSlab(channelHeaders),
      let pairs = unsafe ChannelSlab(channelPairs), let index = unsafe ChannelSlab(channelIndex),
      let lengths = unsafe ChannelSlab(queueLengths), let grants = unsafe ChannelSlab(queueGrants),
      let bytes = queueStorage.baseAddress,
      (1...ChannelQueue.maxMessages).contains(messages),
      (1...ChannelQueue.maxBytes).contains(queueBytes),
      (1...messages).contains(standardDepth),
      slots.count <= Int.max / (2 * 64 * messages), slots.count <= Int.max / (2 * queueBytes),
      headers.count == slots.count * 2, pairs.count == slots.count,
      index.count & (index.count - 1) == 0,
      lengths.count == slots.count * 2 * messages,
      queueStorage.count == slots.count * 2 * queueBytes,
      grants.count == slots.count * 2 * messages * 64
    else { return nil }
    var owners: ChannelSlab<UInt64>? = nil
    if let queueOwners = unsafe queueOwners {
      guard accounts != nil, let slab = unsafe ChannelSlab(queueOwners),
        slab.count == slots.count * 2 * messages
      else { return nil }
      owners = slab
    } else if accounts != nil {
      return nil
    }
    if let queueTransfers = unsafe queueTransfers {
      guard let transfers = unsafe ChannelSlab(queueTransfers),
        transfers.count == slots.count * 2 * messages
      else { return nil }
      self.transfers = transfers
    } else {
      self.transfers = nil
    }
    self.owners = owners
    self.accounts = accounts
    unsafe self.objects = objects
    unsafe self.koids = koids
    self.messages = messages
    self.queueBytes = queueBytes
    self.standardMessages = standardDepth
    self.slots = slots
    self.headers = headers
    self.pairs = pairs
    self.index = index
    self.lengths = lengths
    unsafe self.bytes = bytes
    self.grants = grants
    for slot in 0..<slots.count {
      slots.initialize(slot, to: ChannelSlot())
      slots[slot].next = slot + 1 < slots.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
  }

  /// Channels that exist: created and not yet destroyed at both ends.
  public var channelCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  /// Ends whose close or destruction `settle` has still to carry out.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }
  /// Destroyed channels whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }

  // MARK: Per-end fields. An entry names one end: slot * 2 + end.

  @_semantics("tarwin.context.any")
  private func work(_ entry: Int) -> UInt8 {
    entry & 1 == 0 ? slots[entry >> 1].work.0 : slots[entry >> 1].work.1
  }
  @_semantics("tarwin.context.any")
  private func setWork(_ entry: Int, _ bits: UInt8) {
    if entry & 1 == 0 { slots[entry >> 1].work.0 = bits } else { slots[entry >> 1].work.1 = bits }
  }
  @_semantics("tarwin.context.any")
  private func setWorkNext(_ entry: Int, _ next: Int) {
    if entry & 1 == 0 {
      slots[entry >> 1].workNext.0 = next
    } else {
      slots[entry >> 1].workNext.1 = next
    }
  }
  @_semantics("tarwin.context.any")
  private func chained(_ entry: Int) -> (koid: UInt64, next: Int) {
    entry & 1 == 0
      ? (slots[entry >> 1].koid.0, slots[entry >> 1].chain.0)
      : (slots[entry >> 1].koid.1, slots[entry >> 1].chain.1)
  }

  // MARK: Koid index. Caller holds the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  @_semantics("tarwin.context.any")
  private func link(_ entry: Int, _ koid: UInt64) {
    let b = bucket(koid)
    if entry & 1 == 0 {
      slots[entry >> 1].koid.0 = koid
      slots[entry >> 1].chain.0 = index[b]
    } else {
      slots[entry >> 1].koid.1 = koid
      slots[entry >> 1].chain.1 = index[b]
    }
    index[b] = entry
  }

  // Chains are as long as the index is loaded, which the composition sizes;
  // they do not grow with the pool.
  @_semantics("tarwin.context.any")
  private func unlink(_ entry: Int) {
    let (koid, next) = chained(entry)
    let b = bucket(koid)
    var at = index[b]
    if at == entry {
      index[b] = next
      return
    }
    while at != -1 {
      let after = chained(at).next
      if after == entry {
        if at & 1 == 0 { slots[at >> 1].chain.0 = next } else { slots[at >> 1].chain.1 = next }
        return
      }
      at = after
    }
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var entry = index[bucket(koid)]
    while entry != -1 {
      let (found, next) = chained(entry)
      if found == koid { return entry }
      entry = next
    }
    return -1
  }

  // MARK: Creation

  @_semantics("tarwin.context.any")
  private func takeFree() -> Int {
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    if slot != -1 { freeHead.store(slots[slot].next, ordering: .relaxed) }
    gate.unlock()
    return slot
  }

  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    gate.lock()
    slots[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  // Invariant: The regions are the fixed, disjoint parts of the queue slabs
  // that belong to queue `q` (two per slot), inside the counts `init` checked.
  // Only the first `depth` entries of the maximum-sized length, grant,
  // transfer and owner regions form this channel's queue. The byte region is
  // not scaled: the byte quota is a separate dimension of every channel.
  @_semantics("tarwin.context.any")
  private func queue(_ q: Int, depth: Int) -> ChannelQueue? {
    unsafe ChannelQueue(
      lengths: lengths.region(q * messages, depth),
      bytes: UnsafeMutableRawBufferPointer(start: bytes + q * queueBytes, count: queueBytes),
      grants: grants.region(q * messages * 64, depth * 64),
      transfers: transfers?.region(q * messages, depth),
      owners: owners?.region(q * messages, depth), accounts: accounts)
  }

  /// Take a slot and build its two headers and its pair at the depth its
  /// creator selected, or nil when the pool is exhausted or koids ran out.
  /// The creator owns one reference to each header, released by `publish`.
  /// Depth selection never reshapes storage: the pair's queues are exactly
  /// the selected prefix (`standardMessages`) or the whole maximum extent
  /// (`messages`) of the slot's fixed regions.
  // Invariant: The slot was taken from the free chain, so its header, pair
  // and queue storage is this caller's alone until the slot is indexed, and
  // the header addresses given to the pair stay inside the slab.
  @_semantics("tarwin.context.any")
  public func create(ownerJob: UInt64, depth: KernelChannelQueueDepth = .standard) -> Int? {
    var slot = takeFree()
    if slot == -1 {
      // The pool may only be waiting for readers to leave: one call starts
      // a grace period, the next ends it.
      reclaim()
      reclaim()
      slot = takeFree()
      guard slot != -1 else { return nil }
    }
    guard
      let a = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.channel,
        maximumRights: Self.initialRights),
      let b = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.channel,
        maximumRights: Self.initialRights)
    else {
      free(slot)
      return nil
    }
    headers.initialize(slot * 2, to: a)
    headers.initialize(slot * 2 + 1, to: b)
    let queueDepth = depth == .standard ? standardMessages : messages
    guard let toA = queue(slot * 2, depth: queueDepth),
      let toB = queue(slot * 2 + 1, depth: queueDepth),
      let pair = unsafe ChannelPair(
        a: UnsafePointer(headers.address(slot * 2)),
        b: UnsafePointer(headers.address(slot * 2 + 1)), toA: toA, toB: toB)
    else {
      free(slot)
      return nil
    }
    pairs.initialize(slot, to: pair)
    slots[slot].closed = (false, false)
    slots[slot].gone = (false, false)
    gate.lock()
    slots[slot].work = (0, 0)
    slots[slot].liveEnds = 2
    link(slot * 2, headers[slot * 2].koid)
    link(slot * 2 + 1, headers[slot * 2 + 1].koid)
    gate.unlock()
    live.wrappingAdd(1, ordering: .relaxed)
    return slot
  }

  /// The two ends of a slot `create` returned.
  // Invariant: `slot` came from `create`; the addresses stay inside the slab.
  @_semantics("tarwin.context.any")
  public func ends(of slot: Int) -> (a: UnsafePointer<ObjectHeader>, b: UnsafePointer<ObjectHeader>) {
    unsafe (UnsafePointer(headers.address(slot * 2)), UnsafePointer(headers.address(slot * 2 + 1)))
  }

  /// Drop the creator's references once the handles are installed; `retire`
  /// receives an end nothing kept.
  // Invariant: `slot` came from `create` and its creator references are
  // still held, so both headers are alive until they are released here.
  @_semantics("tarwin.context.any")
  public func publish(_ slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    for end in 0..<2 where headers[slot * 2 + end].release() == .destroy {
      unsafe retire(UnsafePointer(headers.address(slot * 2 + end)))
    }
  }

  // MARK: Use

  /// True when `header` is one of this space's channel ends.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// Run `body` on the pair `header` is an end of, under its lock, or
  /// return nil when the header is not one of the space's channels. The
  /// caller holds a reference to the header. Retire callbacks `body` passes
  /// on may call `destroy`; nothing else of the space may be reentered.
  /// `writer` is the buffer account of the process the caller acts for
  /// (`ChannelBufferAccounts.open`): what `body` copies into the pair's
  /// queues is charged to it (Tarwin §13.13). Zero is the kernel itself.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled.
  @_semantics("tarwin.context.any")
  public func withPair<R>(
    _ header: UnsafePointer<ObjectHeader>, writer: UInt64 = 0, _ body: (inout ChannelPair) -> R
  ) -> R? {
    guard let end = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    slots[end >> 1].lock.lock()
    defer { slots[end >> 1].lock.unlock() }
    if accounts != nil { pairs[end >> 1].setWriter(writer) }
    return body(&pairs[end >> 1])
  }

  /// The number of channel ends the space has storage for: an end's index
  /// (`end(of:)`) is below it.
  public var endCount: Int {
    @_semantics("tarwin.context.any") get { headers.count }
  }

  /// The index of the end `header` is, stable for the life of its channel,
  /// or nil when the header is not one of the space's channel ends. What
  /// another table keeps per end is kept under this index.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func end(of header: UnsafePointer<ObjectHeader>) -> Int? {
    unsafe headers.slot(of: UnsafeRawPointer(header))
  }

  /// The index of the live channel end with this koid, or nil when no end
  /// of the space has it (any more). One chain of the koid index.
  @_semantics("tarwin.context.any")
  public func end(koid: UInt64) -> Int? {
    gate.lock()
    let entry = find(koid)
    gate.unlock()
    return entry == -1 ? nil : entry
  }

  /// Run `body` on the pair that owns end `end`, under its lock, with that
  /// end's header. The slot may have been retired and reused since the
  /// caller learned the index, so `body` checks, under the lock, whatever it
  /// keeps for the end before it believes the pair is the one it meant.
  // Invariant: `end` is below `endCount`, checked here; a slot's lock, pair
  // and headers are storage of the space for its whole life.
  @_semantics("tarwin.context.any")
  public func withPair<R>(
    end: Int, _ body: (inout ChannelPair, UnsafePointer<ObjectHeader>) -> R
  ) -> R? {
    guard UInt(bitPattern: end) < UInt(bitPattern: headers.count) else { return nil }
    slots[end >> 1].lock.lock()
    defer { slots[end >> 1].lock.unlock() }
    // Work the kernel does on its own is charged to nobody.
    if accounts != nil { pairs[end >> 1].setWriter(0) }
    return unsafe body(&pairs[end >> 1], UnsafePointer(headers.address(end)))
  }

  // MARK: Lifecycle

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueue(_ entry: Int, _ bits: UInt8) {
    let had = work(entry)
    setWork(entry, had | bits | workQueued)
    guard had & workQueued == 0 else { return }
    setWorkNext(entry, -1)
    let tail = workTail.load(ordering: .relaxed)
    if tail == -1 { workHead.store(entry, ordering: .relaxed) } else { setWorkNext(tail, entry) }
    workTail.store(entry, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  /// The last closeable handle to the channel end with this koid has gone
  /// (the kernel's `CallMachine.lastHandleClosed` for a channel). Constant
  /// work under any lock; `settle` closes the end.
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64) {
    gate.lock()
    let entry = find(koid)
    // After `destroy` the end's one remaining piece of work is its death.
    if entry != -1, work(entry) & workDestroyed == 0 { enqueue(entry, workClose) }
    gate.unlock()
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's channel
  /// ends. Constant work under any lock; `settle` closes and retires it.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let entry = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if work(entry) & workDestroyed == 0 { enqueue(entry, workDead | workDestroyed) }
    gate.unlock()
    return true
  }

  /// Carry out at most `limit` pending closes and destructions and return
  /// how many were done. Call it holding no handle-table or channel lock,
  /// after any operation that may have released a channel, and from a timer
  /// tick or an idle CPU while `pendingCount` is nonzero. `retire` receives
  /// the other objects whose last reference an unread message held; `notify`
  /// each live end whose signals changed, under the pair's lock.
  // Invariant: An end taken from the work chain is in a slot that cannot be
  // recycled before this CPU leaves the read epoch entered around it: a slot
  // is retired only by the work of its second destroyed end, and returns to
  // the pool only after the epoch. Header addresses are located in the slab
  // and handed on under that contract.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<Transfers: ChannelPageTransfers & ~Copyable>(
    limit: Int, cpu: Int, transfers: inout Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Int {
    unsafe settle(
      limit: limit, cpu: cpu, transfers: &transfers, retire: retire, notify: notify,
      closed: { _, _, _ in })
  }

  /// `settle` for a kernel with synchronous calls (Tarwin §16.4): `closed`
  /// is given each end right after it closed, with its pair, under the
  /// pair's lock, so the services bound to the pair are torn down
  /// (`KernelServiceSpace.endpointClosed`) before anything else sees the
  /// closed channel. The same transfer owner is handed on inout: routing a
  /// close can release or read copy-on-write captures itself, and those
  /// mutations must remain in the owner's one value state rather than in a
  /// copy made at the settlement boundary.
  // Invariant: As for `settle` above.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<Transfers: ChannelPageTransfers & ~Copyable>(
    limit: Int, cpu: Int, transfers: inout Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void,
    closed: (UnsafePointer<ObjectHeader>, inout ChannelPair, inout Transfers) -> Void
  ) -> Int {
    var done = 0
    while done < limit, pending.load(ordering: .acquiring) != 0 {
      let worked = unsafe objects.pointee.reclaimer.domain.withRead(slot: cpu) { () -> Bool in
        gate.lock()
        let entry = workHead.load(ordering: .relaxed)
        var bits: UInt8 = 0
        if entry != -1 {
          let next = entry & 1 == 0 ? slots[entry >> 1].workNext.0 : slots[entry >> 1].workNext.1
          workHead.store(next, ordering: .relaxed)
          if next == -1 { workTail.store(-1, ordering: .relaxed) }
          bits = work(entry)
          setWork(entry, bits & workDestroyed)
          pending.wrappingSubtract(1, ordering: .relaxed)
        }
        gate.unlock()
        guard entry != -1 else { return false }
        let slot = entry >> 1
        let first = entry & 1 == 0
        slots[slot].lock.lock()
        if bits & workDead != 0 {
          if first { slots[slot].gone.0 = true } else { slots[slot].gone.1 = true }
        }
        if !(first ? slots[slot].closed.0 : slots[slot].closed.1) {
          if first { slots[slot].closed.0 = true } else { slots[slot].closed.1 = true }
          let gone = slots[slot].gone
          unsafe pairs[slot].close(
            first ? .a : .b, transfers: &transfers, retire: retire,
            notify: { header in
              guard let end = unsafe headers.slot(of: UnsafeRawPointer(header)),
                !(end & 1 == 0 ? gone.0 : gone.1)
              else { return }
              unsafe notify(header)
            })
          unsafe closed(headers.address(entry), &pairs[slot], &transfers)
        }
        slots[slot].lock.unlock()
        guard bits & workDead != 0 else { return true }
        gate.lock()
        slots[slot].liveEnds -= 1
        let last = slots[slot].liveEnds == 0
        if last {
          unlink(slot * 2)
          unlink(slot * 2 + 1)
          slots[slot].next = -1
          let tail = retiredTail.load(ordering: .relaxed)
          if tail == -1 {
            retiredHead.store(slot, ordering: .relaxed)
          } else {
            slots[tail].next = slot
          }
          retiredTail.store(slot, ordering: .relaxed)
          waiting.wrappingAdd(1, ordering: .relaxed)
          retired.wrappingAdd(1, ordering: .relaxed)
        }
        gate.unlock()
        if last { live.wrappingSubtract(1, ordering: .relaxed) }
        return true
      }
      guard worked else { break }
      done += 1
    }
    return done
  }

  /// Drive the read epoch: return the batch of destroyed channels whose
  /// readers have all left to the pool, then start a grace period for the
  /// channels destroyed since. Constant work plus one load per CPU, whatever
  /// the batch holds; call it from a timer tick or an idle CPU while
  /// `retiredCount` is nonzero. Creation calls it when the pool is empty.
  /// Returns the number of slots returned to the pool.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      // Splice the whole batch onto the free chain.
      slots[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
      freeHead.store(graceHead.load(ordering: .relaxed), ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTail.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
      freed = graceCount.load(ordering: .relaxed)
      graceCount.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0,
      retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      // Slots retired before the flip; later ones wait for the next batch.
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      graceTail.store(retiredTail.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      retiredTail.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
      graceCount.store(waiting.load(ordering: .relaxed), ordering: .relaxed)
      waiting.store(0, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}
