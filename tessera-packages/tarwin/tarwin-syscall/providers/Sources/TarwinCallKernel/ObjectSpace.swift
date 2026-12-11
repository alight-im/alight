import Synchronization
import TarwinObject
import TarwinSync

/// The space's bookkeeping for one event or one linked pair. The record and
/// its one or two object headers live in the space's parallel slabs at the
/// same index.
public struct EventSlot: ~Copyable {
  // Handed to the epoch reclaimer when the last end is destroyed.
  fileprivate var node = EpochRetired()
  // Serializes publication, signalling and endpoint closure of the record.
  fileprivate let lock = KernelSpinLock(class: .callEventSlot)
  // Headers of this slot that have not been destroyed yet.
  fileprivate let liveEnds = Atomic<UInt32>(0)
  // Under the space's gate: the free chain, then the koid index chains.
  fileprivate var nextFree = -1
  fileprivate var chain: (Int, Int) = (-1, -1)
  fileprivate var koid: (UInt64, UInt64) = (0, 0)
  /// Exact occupied-storage charge admitted for this slot, and the job object
  /// koid it was charged to. Zero in both fields means empty or uncharged
  /// storage. The values are immutable while the slot is occupied because the
  /// epoch-reclamation edge reverses exactly what creation admitted; it does
  /// not recompute a possibly different layout or owner.
  fileprivate var chargedOwnerJob: UInt64 = 0
  fileprivate var chargedMemory: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One thread's synchronous `Object.wait`: an exact owner/name reservation
/// made before handle resolution, the reference that keeps the resolved
/// object alive while the thread sleeps, and the current handle generation
/// whose close cancels the wait (Tarwin §9.1). `bucket` is the occupied-pin
/// discriminator because the first reservation has no object yet.
@safe
public struct WaitPin: ~Copyable {
  // Invariant: An empty pin; no pointer is formed or followed.
  fileprivate var object: UnsafePointer<ObjectHeader>? = nil
  fileprivate var process: UInt64 = 0
  fileprivate var name: UInt64 = 0
  fileprivate var ticket: SleepTicket? = nil
  // The thread's latest sleep in a wait table, pinned or not; it may be over.
  fileprivate var sleeping: SleepTicket? = nil
  fileprivate var cancelled = false
  fileprivate var bucket = -1
  fileprivate var previous = -1, next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The kernel's storage for the objects the call layer itself implements
/// (events and event pairs, Tarwin §9.2 codes 2 and 3), and the state every
/// process's calls share: the read epoch handle lookups run in, the two wait
/// tables and the pins of sleeping `Object.wait` callers.
///
/// Nothing is allocated. Events come from a fixed pool whose size the
/// composition chooses at boot; creating one takes a slot from a free chain
/// and destroying its last end hands the slot to the epoch reclaimer, which
/// returns it to the chain only after every handle lookup that could still
/// see its headers has left (Tarwin §9.3, §15.1). An end is found from its
/// header address by arithmetic and from its koid through a chained index,
/// so no operation's cost grows with the number of events.
///
/// Locks, outermost first: a process's handle-table lock, an event slot's
/// lock, a wait table's bucket lock, then the gates here (leaves). Every
/// entry runs with preemption disabled, and a composition that drops object
/// references from interrupt context masks interrupts around the calls
/// (the wait tables' own contract).
@safe
public struct KernelObjectSpace: ~Copyable, @unchecked Sendable {
  /// Handle lookups enter this domain; object storage is retired through it.
  public let reclaimer: EpochReclaimer
  /// `Sync.wait` sleepers, keyed by physical page and offset.
  public let addressWaits: UnsafePointer<AddressQueue>
  /// `Object.wait` sleepers, keyed by koid.
  public let objectWaits: UnsafePointer<AddressQueue>
  let koids: UnsafePointer<KoidSource>
  // The addresses of the kernel's task and resource spaces once `bind` has
  // stored them, else 0.
  private let taskSpace = Atomic<UInt>(0)
  private let resources = Atomic<UInt>(0)

  private let slots: PinnedSlab<EventSlot>
  private let headers: PinnedSlab<ObjectHeader>
  private let records: PinnedSlab<EventEndpoints>
  private let index: PinnedSlab<Int>
  private let gate = KernelSpinLock(class: .callObjectGate)
  private let freeHead = Atomic<Int>(-1)
  private let liveEvents = Atomic<Int>(0)

  private let pins: PinnedSlab<WaitPin>
  private let pinIndex: PinnedSlab<Int>
  private let pinGate = KernelSpinLock(class: .callWaitPins)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. `eventSlots`, `eventHeaders` (two per slot),
  /// `eventRecords` (one per slot), `eventIndex`, `waitPins` (one per thread
  /// slot of the wait tables) and `pinIndex` may be uninitialized; the two
  /// index slabs have power-of-two counts. `readers` is initialized, one
  /// slot per CPU. The koid source and the wait tables outlive the space.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    koids: UnsafePointer<KoidSource>,
    readers: UnsafeMutableBufferPointer<EpochReaderSlot>,
    addressWaits: UnsafePointer<AddressQueue>, objectWaits: UnsafePointer<AddressQueue>,
    eventSlots: UnsafeMutableBufferPointer<EventSlot>,
    eventHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    eventRecords: UnsafeMutableBufferPointer<EventEndpoints>,
    eventIndex: UnsafeMutableBufferPointer<Int>,
    waitPins: UnsafeMutableBufferPointer<WaitPin>,
    pinIndex: UnsafeMutableBufferPointer<Int>
  ) {
    guard let reclaimer = unsafe EpochReclaimer(slots: readers),
      let slots = unsafe PinnedSlab(eventSlots), let headers = unsafe PinnedSlab(eventHeaders),
      let records = unsafe PinnedSlab(eventRecords), let index = unsafe PinnedSlab(eventIndex),
      let pins = unsafe PinnedSlab(waitPins), let pinIndex = unsafe PinnedSlab(pinIndex),
      slots.count <= Int.max / 2, headers.count == slots.count * 2,
      records.count == slots.count, index.count & (index.count - 1) == 0,
      pinIndex.count & (pinIndex.count - 1) == 0
    else { return nil }
    self.reclaimer = reclaimer
    unsafe self.koids = koids
    unsafe self.addressWaits = addressWaits
    unsafe self.objectWaits = objectWaits
    self.slots = slots
    self.headers = headers
    self.records = records
    self.index = index
    self.pins = pins
    self.pinIndex = pinIndex
    for slot in 0..<slots.count {
      slots.initialize(slot, to: EventSlot())
      slots[slot].nextFree = slot + 1 < slots.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
    for slot in 0..<pins.count { pins.initialize(slot, to: WaitPin()) }
    for bucket in 0..<pinIndex.count { pinIndex.initialize(bucket, to: -1) }
  }

  /// Name the kernel's task space, once, before the first call runs: job and
  /// process objects whose last reference goes are then handed to it, and so
  /// is a job's last handle close (Tarwin §11.1).
  // Invariant: The caller's promise: `tasks` is pinned and outlives the
  // space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(tasks: UnsafeMutablePointer<KernelTaskSpace>) {
    taskSpace.store(UInt(bitPattern: tasks), ordering: .releasing)
  }

  var tasks: UnsafeMutablePointer<KernelTaskSpace>? {
    // Invariant: The word is zero or the address `bind` was promised stays
    // pinned for the life of the space.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafeMutablePointer(bitPattern: taskSpace.load(ordering: .acquiring)) }
  }

  /// Name the kernel's Resource creation space, once, before the first call
  /// runs: a Resource object whose last reference goes is then unregistered
  /// instead of falling through to machine-specific destruction (Tarwin §9.4).
  // Invariant: The caller's promise: `resources` is pinned and outlives the
  // space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(resources: UnsafePointer<KernelResourceSpace>) {
    self.resources.store(UInt(bitPattern: resources), ordering: .releasing)
  }

  var resourceSpace: UnsafePointer<KernelResourceSpace>? {
    // Invariant: As `tasks`.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafePointer(bitPattern: resources.load(ordering: .acquiring)) }
  }

  /// Charge fixed kernel memory owned by a job for an object registration
  /// whose storage lifetime is shared rather than exactly one object header.
  /// This is the object-space composition edge for kernel packages whose
  /// objects live outside this module; it uses the same bound task space and
  /// tree serialization as the event registration edge. False means either
  /// the job/ancestry refused the bytes or the kernel has no bound task space.
  // Invariant: as `KernelTaskSpace.chargeObjectMemory`; the object space only
  // forwards the fixed byte evidence and does not interpret it.
  @_semantics("tarwin.context.any")
  public func chargeObjectMemory(ownerJob: UInt64, bytes: UInt64) -> Bool {
    guard let tasks = unsafe self.tasks else { return false }
    return unsafe tasks.pointee.chargeObjectMemory(ownerJob: ownerJob, bytes: bytes)
  }

  /// Reverse one successful shared-registration charge at its exact storage
  /// reclamation edge. False is corruption evidence, never a retry outcome.
  // Invariant: as `KernelTaskSpace.unchargeObjectMemory`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func unchargeObjectMemory(ownerJob: UInt64, bytes: UInt64) -> Bool {
    guard let tasks = unsafe self.tasks else { return false }
    return unsafe tasks.pointee.unchargeObjectMemory(ownerJob: ownerJob, bytes: bytes)
  }

  /// Events and pairs that exist: created and not yet handed back to the pool.
  public var eventCount: Int {
    @_semantics("tarwin.context.any") get { liveEvents.load(ordering: .acquiring) }
  }

  // MARK: Events

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  // Index entries name one end: slot * 2 + end. Caller holds the gate.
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

  @_semantics("tarwin.context.any")
  private func chained(_ entry: Int) -> (koid: UInt64, next: Int) {
    entry & 1 == 0
      ? (slots[entry >> 1].koid.0, slots[entry >> 1].chain.0)
      : (slots[entry >> 1].koid.1, slots[entry >> 1].chain.1)
  }

  // Caller holds the gate. Chains are as long as the index is loaded, which
  // the composition sizes; they do not grow with the pool.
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

  /// Fixed memory occupied for the whole lifetime of one event slot once it
  /// is taken: the slot bookkeeping, its endpoint record and the one or two
  /// object headers in the parallel slab. The koid hash chains are fields of
  /// this same slot, so they are already inside the first term; the bucket
  /// array itself is fixed pool capacity, never an occupied per-object charge.
  /// A pair does not double the shared slot or record, while each end does
  /// occupy its own header.
  private static var occupiedEventFixedMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get {
      UInt64(MemoryLayout<EventSlot>.stride + MemoryLayout<EventEndpoints>.stride)
    }
  }

  @_semantics("tarwin.context.any")
  private static func occupiedEventMemory(pair: Bool) -> UInt64 {
    let headers = UInt64(MemoryLayout<ObjectHeader>.stride) * (pair ? 2 : 1)
    return occupiedEventFixedMemory + headers
  }

  /// Reverse the occupied-storage charge carried by `slot`, if creation had
  /// admitted one. This is used both for pre-publication rollback and for the
  /// post-epoch storage-reclamation edge; the stored bytes make the reversal
  /// exact rather than a recomputation.
  // Invariant: `slot` is occupied by this creation edge and is not visible in
  // the free chain while its charge evidence is cleared.
  @_semantics("tarwin.context.any")
  private func unchargeEvent(_ slot: Int) {
    let ownerJob = slots[slot].chargedOwnerJob
    let bytes = slots[slot].chargedMemory
    guard bytes != 0 else { return }
    if let tasks = unsafe self.tasks {
      unsafe tasks.pointee.unchargeObjectMemory(ownerJob: ownerJob, bytes: bytes)
    }
    slots[slot].chargedOwnerJob = 0
    slots[slot].chargedMemory = 0
  }

  /// Release one object header initialized by this creation edge before any
  /// registry or record address of it escaped. The release is necessarily the
  /// final one; ordinary machine destruction does not apply because no
  /// operation, observer or userspace capability can exist yet.
  // Invariant: `end` is one of this slot's initialized unpublished ends.
  @_semantics("tarwin.context.any")
  private func releaseUnpublishedEventEnd(_ end: Int) {
    precondition(headers[end].release() == .destroy)
  }

  /// Take a slot and build its headers and record, or nil when the pool,
  /// identity or memory accounting of the owning job is exhausted. The
  /// creator owns one reference to each header, released with
  /// `releaseCreator` after the record is published. Occupied slot, record
  /// and header memory is charged before construction; rollback reverses it
  /// immediately, while publication leaves it charged until the destroyed
  /// slot's post-epoch reclamation edge.
  // Invariant: The slot was taken from the free chain, so its header and
  // record storage is this caller's alone until the slot is indexed, and the
  // header addresses given to the record stay inside the slab.
  @_semantics("tarwin.context.any")
  func createEvent(pair: Bool, ownerJob: UInt64) -> Int? {
    gate.lock()
    var slot = freeHead.load(ordering: .relaxed)
    if slot != -1 { freeHead.store(slots[slot].nextFree, ordering: .relaxed) }
    gate.unlock()
    if slot == -1 {
      // The pool may only be waiting for readers to leave.
      guard
        let waited = afterReaders({
          gate.lock()
          defer { gate.unlock() }
          let found = freeHead.load(ordering: .relaxed)
          guard found != -1 else { return nil }
          freeHead.store(slots[found].nextFree, ordering: .relaxed)
          return found
        })
      else { return nil }
      slot = waited
    }
    let occupiedMemory = Self.occupiedEventMemory(pair: pair)
    guard let tasks = unsafe self.tasks,
      unsafe tasks.pointee.chargeObjectMemory(ownerJob: ownerJob, bytes: occupiedMemory)
    else {
      free(slot)
      return nil
    }
    slots[slot].chargedOwnerJob = ownerJob
    slots[slot].chargedMemory = occupiedMemory

    let kind = pair ? TarwinKind.eventPair : TarwinKind.event
    let rights = EventEndpoints.initialRights
    guard
      let first = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: kind, maximumRights: rights)
    else {
      unchargeEvent(slot)
      free(slot)
      return nil
    }
    headers.initialize(slot * 2, to: first)
    if pair {
      guard
        let second = unsafe ObjectHeader(
          source: koids.pointee, ownerJob: ownerJob, kind: kind, maximumRights: rights)
      else {
        releaseUnpublishedEventEnd(slot * 2)
        unchargeEvent(slot)
        free(slot)
        return nil
      }
      headers.initialize(slot * 2 + 1, to: second)
    }
    let a = unsafe UnsafePointer(headers.address(slot * 2))
    let b = unsafe pair ? UnsafePointer(headers.address(slot * 2 + 1)) : nil
    guard let record = unsafe EventEndpoints(first: a, second: b) else {
      releaseUnpublishedEventEnd(slot * 2)
      if pair { releaseUnpublishedEventEnd(slot * 2 + 1) }
      unchargeEvent(slot)
      free(slot)
      return nil
    }
    records.initialize(slot, to: record)
    slots[slot].liveEnds.store(pair ? 2 : 1, ordering: .releasing)
    gate.lock()
    link(slot * 2, headers[slot * 2].koid)
    if pair { link(slot * 2 + 1, headers[slot * 2 + 1].koid) }
    gate.unlock()
    liveEvents.wrappingAdd(1, ordering: .relaxed)
    return slot
  }

  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    gate.lock()
    slots[slot].nextFree = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  /// Run `body` on a fresh slot's record under its lock, then drop the
  /// creator's references; `destroy` receives a header nothing kept.
  // Invariant: `slot` came from `createEvent` and its creator references are
  // still held, so both headers are alive until they are released here.
  @_semantics("tarwin.context.any")
  func publishEvent<R>(
    _ slot: Int, pair: Bool, destroy: (UnsafePointer<ObjectHeader>) -> Void,
    _ body: (inout EventEndpoints) -> R
  ) -> R {
    slots[slot].lock.lock()
    let result = body(&records[slot])
    slots[slot].lock.unlock()
    for end in 0..<(pair ? 2 : 1) where headers[slot * 2 + end].release() == .destroy {
      unsafe destroy(UnsafePointer(headers.address(slot * 2 + end)))
    }
    return result
  }

  /// Run `body` on the record `header` belongs to, under its lock, or return
  /// nil when the header is not one of the space's events. The caller holds
  /// a reference to the header.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled.
  @_semantics("tarwin.context.any")
  func withEvent<R>(
    _ header: UnsafePointer<ObjectHeader>, _ body: (borrowing EventEndpoints) -> R
  ) -> R? {
    guard let end = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    slots[end >> 1].lock.lock()
    defer { slots[end >> 1].lock.unlock() }
    return body(records[end >> 1])
  }

  /// The last closeable handle to the end with this koid has gone: tell the
  /// peer (Tarwin §9.6 `PEER_CLOSED`). The caller is inside the read epoch,
  /// so a slot found in the index cannot be recycled before this returns.
  @_semantics("tarwin.context.any")
  func eventClosed(koid: UInt64, notify: (UnsafePointer<ObjectHeader>) -> Void) {
    gate.lock()
    var entry = index[bucket(koid)]
    while entry != -1 {
      let (found, next) = chained(entry)
      if found == koid { break }
      entry = next
    }
    gate.unlock()
    guard entry != -1 else { return }
    let slot = entry >> 1
    slots[slot].lock.lock()
    // Invariant: The headers the record names are in a slot the read epoch
    // keeps from being recycled, handed on under that contract.
    unsafe records[slot].lastHandleClosed(koid: koid, notify: notify)
    slots[slot].lock.unlock()
  }

  /// The last reference to `header` has gone. True when it was one of the
  /// space's events: its peer learns of the loss if no handle close already
  /// told it, and once both ends of a slot are destroyed the slot leaves the
  /// koid index and waits out the read epoch. Never call this with the
  /// slot's lock held; `notify` runs under it.
  // Invariant: The address is only located in the slab and handed to the
  // record, which compares it; the storage stays mapped until `reclaim`. The
  // slot's node is handed to the reclaimer exactly once, when the count of
  // live ends reaches zero, and is not touched again until `reclaim`.
  @_semantics("tarwin.context.any")
  func retireEvent(
    _ header: UnsafePointer<ObjectHeader>, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard let end = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    let slot = end >> 1
    slots[slot].lock.lock()
    unsafe records[slot].destroy(header, notify: notify)
    slots[slot].lock.unlock()
    guard slots[slot].liveEnds.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == 0
    else { return true }
    let paired = records[slot].paired
    gate.lock()
    unlink(slot * 2)
    if paired { unlink(slot * 2 + 1) }
    gate.unlock()
    // The node is the slot's first stored property, which Swift lays out at
    // offset zero, so the slot's address is the node's.
    unsafe reclaimer.retire(
      UnsafeMutableRawPointer(slots.address(slot)).assumingMemoryBound(to: EpochRetired.self))
    return true
  }

  /// A pool is empty: retry `take` while destroyed objects are only waiting
  /// for readers to leave. A grace period starts on one pass and ends on a
  /// later one, so a bounded number of passes is made; a reader that stays
  /// inside its read section through all of them leaves the pool empty.
  @_semantics("tarwin.context.any")
  func afterReaders(_ take: () -> Int?) -> Int? {
    var passes = 0
    while passes < 4, reclaimer.outstandingCount != 0 {
      reclaim(limit: 8)
      if let slot = take() { return slot }
      passes += 1
    }
    return nil
  }

  /// Drive the read epoch and return at most `limit` destroyed events, jobs
  /// and processes to their pools. Constant work per event; call it from a timer tick or an idle CPU
  /// while `reclaimer.outstandingCount` is nonzero. Creation calls it when
  /// the pool is empty.
  // Invariant: The node is the one `retireEvent` handed over, so its address
  // lies in the slot slab; it is only located there, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reclaim(limit: Int) -> Int {
    unsafe reclaimer.advance(limit: limit) { node in
      guard let slot = unsafe slots.slot(of: UnsafeRawPointer(node)) else {
        // A job or a process: its storage is the task space's.
        unsafe tasks?.pointee.reclaimed(UnsafeRawPointer(node))
        return
      }
      unchargeEvent(slot)
      liveEvents.wrappingSubtract(1, ordering: .relaxed)
      free(slot)
    }
  }

  // MARK: Wait pins

  @_semantics("tarwin.context.any")
  private func pinBucket(_ process: UInt64, _ name: UInt64) -> Int {
    let mixed = (process &* 0x9e37_79b9_7f4a_7c15) ^ (name &* 0xc2b2_ae3d_27d4_eb4f)
    return Int(truncatingIfNeeded: (mixed &* 0x9e37_79b9_7f4a_7c15) >> 32) & (pinIndex.count - 1)
  }

  /// Reserve thread `slot`'s one wait pin before its handle is resolved.
  /// The reservation is already in the exact `(process, name)` index, so a
  /// close or replacement that wins the race against resolution cannot pass
  /// before the operation becomes visible. False when the slot is not a
  /// thread slot or is already pinned.
  // Invariant: No object reference exists yet; `bucket` rather than the
  // object pointer is the occupied-pin discriminator.
  @_semantics("tarwin.context.any")
  func reservePin(slot: Int, process: UInt64, name: UInt64) -> Bool {
    guard UInt(bitPattern: slot) < UInt(bitPattern: pins.count) else { return false }
    pinGate.lock()
    defer { pinGate.unlock() }
    guard pins[slot].bucket == -1 else { return false }
    unsafe pins[slot].object = nil
    pins[slot].process = process
    pins[slot].name = name
    pins[slot].ticket = nil
    pins[slot].cancelled = false
    let b = pinBucket(process, name)
    pins[slot].bucket = b
    pins[slot].previous = -1
    pins[slot].next = pinIndex[b]
    if pinIndex[b] != -1 { pins[pinIndex[b]].previous = slot }
    pinIndex[b] = slot
    return true
  }

  /// Attach the resolved object to a reservation. The pin takes its own
  /// reference. False when the slot holds no reservation, already holds an
  /// object, or the object is being destroyed.
  // Invariant: The caller holds a reference to `object`, so it is alive while
  // the pin's reference is taken; the address is then stored, not followed.
  @_semantics("tarwin.context.any")
  func attachPin(slot: Int, object: UnsafePointer<ObjectHeader>) -> Bool {
    guard UInt(bitPattern: slot) < UInt(bitPattern: pins.count) else { return false }
    pinGate.lock()
    defer { pinGate.unlock() }
    guard pins[slot].bucket != -1, unsafe pins[slot].object == nil,
      unsafe object.pointee.retainIfLive()
    else { return false }
    unsafe pins[slot].object = object
    return true
  }

  /// The wait of thread `slot` is over, or never began: hand back the pinned
  /// object, whose reference is now the caller's to release, or nil when the
  /// pin was only reserved or the slot holds no pin. A reservation is
  /// unlinked in either case.
  // Invariant: The address is the one `attachPin` stored with its own
  // reference, which passes to the caller; it is not followed here.
  @_semantics("tarwin.context.any")
  func unpin(slot: Int) -> UnsafePointer<ObjectHeader>? {
    guard UInt(bitPattern: slot) < UInt(bitPattern: pins.count) else { return nil }
    pinGate.lock()
    defer { pinGate.unlock() }
    guard pins[slot].bucket != -1 else { return nil }
    let previous = pins[slot].previous
    let next = pins[slot].next
    if previous == -1 { pinIndex[pins[slot].bucket] = next } else { pins[previous].next = next }
    if next != -1 { pins[next].previous = previous }
    let object = unsafe pins[slot].object
    unsafe pins[slot].object = nil
    pins[slot].bucket = -1
    return unsafe object
  }

  /// The ticket's thread is now queued under `ticket`, in either wait table;
  /// when it holds a pin, the pinned wait is that sleep.
  // Invariant: The pin's address is only tested for presence.
  @_semantics("tarwin.context.any")
  func blocked(_ ticket: SleepTicket) {
    guard UInt(bitPattern: ticket.slot) < UInt(bitPattern: pins.count) else { return }
    pinGate.lock()
    pins[ticket.slot].sleeping = ticket
    if unsafe pins[ticket.slot].object != nil { pins[ticket.slot].ticket = ticket }
    pinGate.unlock()
  }

  /// End the sleep `ticket` names, in whichever wait table issued it, for
  /// `reason`. False when that sleep is already over: a ticket ends its own
  /// sleep only, so a late timer does nothing to the thread's next wait.
  // Invariant: The wait tables outlive the space.
  @_semantics("tarwin.context.any")
  private func end<M: CallMachine>(_ ticket: SleepTicket, _ reason: WaitEnd, _ machine: M) -> Bool {
    let table = unsafe addressWaits.pointee.issued(ticket) ? addressWaits : objectWaits
    return unsafe table.pointee.finish(
      ticket, reason: reason, change: { machine.schedule($0, deadline: .max) })
  }

  /// The deadline of a sleep passed: complete it with `TimedOut`. The
  /// kernel's timer calls this with the ticket `CallMachine.schedule` was
  /// given with the deadline; it need not know which call the thread made.
  /// False when the sleep had already ended.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func expire<M: CallMachine>(_ ticket: SleepTicket, machine: M) -> Bool {
    end(ticket, .timeout, machine)
  }

  /// Thread `slot` must stop (`CallMachine.stop` named it): if it sleeps in
  /// `Sync.wait`, `Object.wait` or `Thread.sleep`, complete that sleep with
  /// `Cancelled`, so the thread runs to its return to user mode, where
  /// `KernelTaskSpace.gate` stops it (Tarwin §11.5). False when it is not
  /// asleep in a wait table. A thread that is told to stop before it has
  /// queued itself is caught by `CallMachine.park`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func interrupt<M: CallMachine>(slot: Int, machine: M) -> Bool {
    guard UInt(bitPattern: slot) < UInt(bitPattern: pins.count) else { return false }
    pinGate.lock()
    let ticket = pins[slot].sleeping
    pinGate.unlock()
    guard let ticket else { return false }
    return end(ticket, .cancelled, machine)
  }

  /// The exact owner name and cancellation mark of thread `slot`'s object
  /// wait pin. Replacement may have advanced the name since the call's first
  /// resolution; publication-time revalidation must use this current ownership
  /// evidence rather than the userspace word copied before that edge.
  // Invariant: The pin's address is only tested for presence.
  @_semantics("tarwin.context.any")
  func waitPinState(slot: Int) -> (name: UInt64, cancelled: Bool)? {
    guard UInt(bitPattern: slot) < UInt(bitPattern: pins.count) else { return nil }
    pinGate.lock()
    defer { pinGate.unlock() }
    guard unsafe pins[slot].object != nil else { return nil }
    return (pins[slot].name, pins[slot].cancelled)
  }

  /// Replacement advanced `oldName` to `replacementName`: move every wait
  /// whose Wait authority survived to the replacement's index chain. The
  /// walk visits the exact old owner/name chain only; unrelated objects and
  /// unrelated handles are untouched.
  // Invariant: The pin's object reference is unchanged. The caller has
  // already established that the replacement is atomically published.
  @_semantics("tarwin.context.any")
  func migratePins(process: UInt64, from oldName: UInt64, to replacementName: UInt64) {
    pinGate.lock()
    defer { pinGate.unlock() }
    var slot = pinIndex[pinBucket(process, oldName)]
    while slot != -1 {
      let next = pins[slot].next
      if pins[slot].process == process, pins[slot].name == oldName {
        let previous = pins[slot].previous
        if previous == -1 { pinIndex[pins[slot].bucket] = next } else { pins[previous].next = next }
        if next != -1 { pins[next].previous = previous }
        pins[slot].name = replacementName
        let bucket = pinBucket(process, replacementName)
        pins[slot].bucket = bucket
        pins[slot].previous = -1
        pins[slot].next = pinIndex[bucket]
        if pinIndex[bucket] != -1 { pins[pinIndex[bucket]].previous = slot }
        pinIndex[bucket] = slot
      }
      slot = next
    }
  }

  /// `name` of `process` was closed: mark every wait through it cancelled
  /// and return one that is already queued and not yet returned, or nil when
  /// none is left. The walk is one index chain: waits through other names
  /// are not visited.
  // Invariant: The pin's address is only tested for presence.
  @_semantics("tarwin.context.any")
  func nextCancelled(process: UInt64, name: UInt64) -> SleepTicket? {
    pinGate.lock()
    defer { pinGate.unlock() }
    var slot = pinIndex[pinBucket(process, name)]
    while slot != -1 {
      if pins[slot].process == process, pins[slot].name == name, !pins[slot].cancelled {
        pins[slot].cancelled = true
        if let ticket = pins[slot].ticket { return ticket }
      }
      slot = pins[slot].next
    }
    return nil
  }
}
