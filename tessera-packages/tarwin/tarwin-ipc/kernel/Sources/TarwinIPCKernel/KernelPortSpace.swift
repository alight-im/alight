import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync

/// The space's bookkeeping for one port. The port and its object header
/// live in the space's parallel slabs at the same index, and its completion
/// queue in a fixed region of the packet slab.
public struct PortRecord: ~Copyable {
  // Serializes every operation on the port.
  fileprivate let lock = KernelSpinLock()
  // Under the lock: the queue was shut; the header was destroyed and is
  // never signalled again.
  fileprivate var closed = false
  fileprivate var gone = false
  // Under the lock: the pin of the Memory range the port's rings live in,
  // held from creation until the port is destroyed.
  fileprivate var ringPinned = false
  fileprivate var ringPin: UInt64 = 0
  // Under the space's gate: the free or retired chain, the koid index chain
  // and the port's place in the chain of pending lifecycle work.
  fileprivate var next = -1
  fileprivate var chain = -1
  fileprivate var koid: UInt64 = 0
  fileprivate var work: UInt8 = 0
  fileprivate var workNext = -1
  // Under the gate: how many of the port's completion slots are in the
  // index of handle names.
  fileprivate var owned = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One completion slot of one port in the space's index of handle names
/// (see `KernelPortSpace.invalidated`). The entry at the same position as a
/// port's completion slot says which handle name the operation last
/// reserved there was started through. Each entry is also the head of one
/// chain of the index. Everything is under the space's gate.
public struct PortOwnerEntry {
  // Zero while the entry is in no chain.
  fileprivate var process: UInt64 = 0
  fileprivate var name: UInt64 = 0
  fileprivate var head = -1
  fileprivate var previous = -1
  fileprivate var next = -1
  // The chain of entries whose name stopped naming its object.
  fileprivate var workNext = -1
  fileprivate var queued = false
  fileprivate var invalidated = false
  @_semantics("tarwin.context.any")
  public init() {}
}

// Bits of a port's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workClose: UInt8 = 2  // its last closeable handle has gone
private let workDead: UInt8 = 4  // its last reference has gone
private let workDestroyed: UInt8 = 8  // `destroy` was called; sticky

/// The kernel's storage for completion ports (Tarwin §16.3, §9.2 code 5).
///
/// Nothing is allocated. Ports come from a fixed pool whose size and queue
/// capacity the composition chooses at boot. Creating one takes a slot from
/// a free chain. A port is found from its header address by arithmetic and
/// from its koid through a chained index, so no operation's cost grows with
/// the number of ports.
///
/// Closing is deferred. `lastHandleClosed` and `destroy` are what the
/// kernel's `CallMachine` hooks call for a port; they run under whatever
/// locks the releasing path holds, so they only put the port on a chain of
/// pending work. `settle` does the work outside those locks: it shuts the
/// queue, which discards the undelivered completions and disarms the signal
/// observers that deliver to it, and once the port is destroyed takes the
/// slot out of the koid index and retires it.
///
/// A port created with rings (Tarwin §10.5) keeps the Memory range they live
/// in pinned from its creation. `settle` hands the pin back when it carries
/// out the port's destruction, after the queue is shut, so nothing reads or
/// writes a ring whose memory was released.
///
/// A retired slot returns to the pool only after every handle lookup that
/// could still see its header has left the object space's read epoch
/// (Tarwin §9.3, §15.1), as for channels.
///
/// Closing a handle name cancels the asynchronous operations started
/// through it (Tarwin §9.1). The kernel's `CallMachine.invalidated` gives
/// only the process and the name, so the space keeps an index from the two
/// to the completion slots of the operations reserved through them, in
/// storage parallel to the completion slots: nothing can exhaust it. Every
/// path that locks a port takes the port's new reservations into the index
/// before it unlocks, and an arming holds the handle table of the name it
/// resolved until then, so a close that follows finds the operation. An
/// entry is not removed when its operation ends: it is replaced when its
/// slot is reserved again and removed with its port. `invalidated` marks the
/// entries of the name; `settle` then asks the port of each to cancel what
/// is still pending for exactly that name, which the port answers from its
/// own chains, so an entry whose operation has ended costs one look. A
/// space made without `portOwners` keeps no index and cancels nothing.
///
/// Locks, outermost first: a process's handle-table lock, a port's lock, a
/// wait table's bucket lock, then the gate here (a leaf). Every entry runs
/// with preemption disabled.
@safe
public struct KernelPortSpace: ~Copyable, @unchecked Sendable {
  /// The kernel's object space: handle lookups run in its read epoch.
  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  /// Completion slots each port's queue has.
  public let capacity: Int

  private let records: ChannelSlab<PortRecord>
  private let headers: ChannelSlab<ObjectHeader>
  private let ports: ChannelSlab<PortObject>
  private let index: ChannelSlab<Int>
  private let packets: ChannelSlab<PortSlot>
  private let owners: ChannelSlab<PortOwnerEntry>?

  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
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
  private let ownerWorkHead = Atomic<Int>(-1)
  private let ownerWorkTail = Atomic<Int>(-1)
  // Entries in the index of handle names. Read without the gate.
  private let owned = Atomic<Int>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. For `n` ports: `portRecords`, `portHeaders`
  /// and `portObjects` hold `n` each, `portIndex` has a power-of-two count
  /// and `portPackets` holds `n * capacity`, as does `portOwners` when it is
  /// given. All of it may be uninitialized.
  /// The koid source and the object space outlive this space.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    portRecords: UnsafeMutableBufferPointer<PortRecord>,
    portHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    portObjects: UnsafeMutableBufferPointer<PortObject>,
    portIndex: UnsafeMutableBufferPointer<Int>,
    capacity: Int, portPackets: UnsafeMutableBufferPointer<PortSlot>,
    portOwners: UnsafeMutableBufferPointer<PortOwnerEntry>? = nil
  ) {
    guard let records = unsafe ChannelSlab(portRecords),
      let headers = unsafe ChannelSlab(portHeaders), let ports = unsafe ChannelSlab(portObjects),
      let index = unsafe ChannelSlab(portIndex), let packets = unsafe ChannelSlab(portPackets),
      capacity > 0, records.count <= Int.max / capacity,
      headers.count == records.count, ports.count == records.count,
      index.count & (index.count - 1) == 0, packets.count == records.count * capacity
    else { return nil }
    if let portOwners = unsafe portOwners {
      guard let owners = unsafe ChannelSlab(portOwners), owners.count == packets.count else {
        return nil
      }
      for entry in 0..<owners.count { owners.initialize(entry, to: PortOwnerEntry()) }
      self.owners = owners
    } else {
      self.owners = nil
    }
    unsafe self.objects = objects
    unsafe self.koids = koids
    self.capacity = capacity
    self.records = records
    self.headers = headers
    self.ports = ports
    self.index = index
    self.packets = packets
    for slot in 0..<records.count {
      records.initialize(slot, to: PortRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
  }

  /// Ports that exist: created and not yet destroyed.
  public var portCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  /// Ports whose close or destruction, and operations of closed handle
  /// names whose cancellation, `settle` has still to carry out.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }
  /// Destroyed ports whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }

  // MARK: Koid index. Caller holds the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  // Chains are as long as the index is loaded, which the composition sizes;
  // they do not grow with the pool.
  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    let b = bucket(records[slot].koid)
    let next = records[slot].chain
    var at = index[b]
    if at == slot {
      index[b] = next
      return
    }
    while at != -1 {
      let after = records[at].chain
      if after == slot {
        records[at].chain = next
        return
      }
      at = after
    }
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var slot = index[bucket(koid)]
    while slot != -1 {
      if records[slot].koid == koid { return slot }
      slot = records[slot].chain
    }
    return -1
  }

  // MARK: Creation

  @_semantics("tarwin.context.any")
  private func takeFree() -> Int {
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    if slot != -1 { freeHead.store(records[slot].next, ordering: .relaxed) }
    gate.unlock()
    return slot
  }

  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    gate.lock()
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  /// Take a slot and build its header and its port, or nil when the pool is
  /// exhausted or koids ran out. The creator owns one reference to the
  /// header, released by `publish`. A caller that finds the pool empty may
  /// `settle` and `reclaim` and try again. `ringPin` is the pin of the
  /// Memory range a ring-backed port is about to bind: the port owns it from
  /// here, and `settle` returns it when the port is destroyed. When nil comes
  /// back the pin is still the caller's.
  // Invariant: The slot was taken from the free chain, so its header, port
  // and packet storage is this caller's alone until the slot is indexed, and
  // the header address given to the port stays inside the slab.
  @_semantics("tarwin.context.any")
  public func create(ownerJob: UInt64, ringPin: UInt64? = nil) -> Int? {
    let slot = takeFree()
    guard slot != -1 else { return nil }
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.port,
        maximumRights: PortObject.initialRights)
    else {
      free(slot)
      return nil
    }
    headers.initialize(slot, to: header)
    let storage = unsafe packets.region(slot * capacity, capacity)
    unsafe storage.initialize(repeating: PortSlot())
    guard
      let port = unsafe PortObject(header: UnsafePointer(headers.address(slot)), storage: storage)
    else {
      free(slot)
      return nil
    }
    ports.initialize(slot, to: port)
    records[slot].closed = false
    records[slot].gone = false
    records[slot].ringPinned = ringPin != nil
    records[slot].ringPin = ringPin ?? 0
    let koid = headers[slot].koid
    gate.lock()
    records[slot].work = 0
    records[slot].koid = koid
    let b = bucket(koid)
    records[slot].chain = index[b]
    index[b] = slot
    gate.unlock()
    live.wrappingAdd(1, ordering: .relaxed)
    return slot
  }

  /// The header of a slot `create` returned.
  // Invariant: `slot` came from `create`; the address stays inside the slab.
  @_semantics("tarwin.context.any")
  public func header(of slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers.address(slot))
  }

  /// Drop the creator's reference once the handle is installed; `retire`
  /// receives a port nothing kept.
  // Invariant: `slot` came from `create` and its creator reference is still
  // held, so the header is alive until it is released here.
  @_semantics("tarwin.context.any")
  public func publish(_ slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    if headers[slot].release() == .destroy { unsafe retire(UnsafePointer(headers.address(slot))) }
  }

  // MARK: Use

  /// True when `header` is one of this space's ports.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// Run `body` on the port `header` belongs to, under its lock, or return
  /// nil when the header is not one of the space's ports. The caller holds a
  /// reference to the header. Nothing of the space may be reentered except
  /// `destroy` and `lastHandleClosed`.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled.
  @_semantics("tarwin.context.any")
  public func withPort<R>(
    _ header: UnsafePointer<ObjectHeader>, _ body: (inout PortObject) -> R
  ) -> R? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    records[slot].lock.lock()
    defer {
      reportOwners(slot)
      records[slot].lock.unlock()
    }
    return body(&ports[slot])
  }

  /// Run `body` on the open port with this koid, under its lock, with the
  /// header its signals are published through; nil when no such port is
  /// open. This is how the owner of an operation delivers its completion: it
  /// holds the koid, never a reference (Tarwin §9.6). The lookup runs in the
  /// read epoch, so a port destroyed meanwhile is still in its slot when the
  /// lock is taken and is recognized there. Nothing of the space may be
  /// reentered except `destroy` and `lastHandleClosed`.
  // Invariant: A slot found in the index is recycled only after this CPU
  // leaves the read epoch entered here; the header address is located in
  // the slab and handed on under that contract.
  @_semantics("tarwin.context.any")
  public func withPort<R>(
    koid: UInt64, cpu: Int, _ body: (inout PortObject, UnsafePointer<ObjectHeader>) -> R
  ) -> R? {
    unsafe objects.pointee.reclaimer.domain.withRead(slot: cpu) { () -> R? in
      gate.lock()
      let slot = find(koid)
      gate.unlock()
      guard slot != -1 else { return nil }
      records[slot].lock.lock()
      defer {
        reportOwners(slot)
        records[slot].lock.unlock()
      }
      // `closed` and `gone` are the lock's; the koid is the gate's, and is
      // rewritten only when the slot is created anew, after the epoch.
      guard !records[slot].closed, !records[slot].gone else { return nil }
      return unsafe body(&ports[slot], UnsafePointer(headers.address(slot)))
    }
  }

  // MARK: Handle names

  @_semantics("tarwin.context.any")
  private func ownerBucket(
    _ owners: ChannelSlab<PortOwnerEntry>, process: UInt64, name: UInt64
  ) -> Int {
    fixedBucket(process ^ (name &* 0x9e37_79b9_7f4a_7c15), slots: owners.count)
  }

  // Caller holds the gate; the entry is in a chain.
  @_semantics("tarwin.context.any")
  private func unlinkOwner(_ owners: ChannelSlab<PortOwnerEntry>, _ entry: Int) {
    let previous = owners[entry].previous
    let next = owners[entry].next
    if previous == -1 {
      let b = ownerBucket(owners, process: owners[entry].process, name: owners[entry].name)
      owners[b].head = next
    } else {
      owners[previous].next = next
    }
    if next != -1 { owners[next].previous = previous }
    owners[entry].process = 0
    owners[entry].name = 0
    owners[entry].previous = -1
    owners[entry].next = -1
    // What was owed for the name is not owed by whatever comes next.
    owners[entry].invalidated = false
    records[entry / capacity].owned -= 1
    owned.wrappingSubtract(1, ordering: .relaxed)
  }

  /// Take the port's new reservations into the index. The caller holds the
  /// port's lock and is about to release it.
  @_semantics("tarwin.context.any")
  private func reportOwners(_ slot: Int) {
    guard let owners else { return }
    while let reserved = ports[slot].takeNewOwner() {
      let entry = slot * capacity + reserved.slot
      gate.lock()
      if owners[entry].process != 0 { unlinkOwner(owners, entry) }
      if let owner = reserved.owner {
        let b = ownerBucket(owners, process: owner.process, name: owner.name)
        let first = owners[b].head
        owners[entry].process = owner.process
        owners[entry].name = owner.name
        owners[entry].previous = -1
        owners[entry].next = first
        if first != -1 { owners[first].previous = entry }
        owners[b].head = entry
        records[slot].owned += 1
        owned.wrappingAdd(1, ordering: .relaxed)
      }
      gate.unlock()
    }
  }

  /// Take a dead port's slots out of the index, a bounded run under the gate
  /// at a time. The port is shut, so nothing is reserved on it again.
  @_semantics("tarwin.context.any")
  private func forgetOwners(_ slot: Int) {
    guard let owners else { return }
    var at = 0
    while at < capacity {
      gate.lock()
      guard records[slot].owned != 0 else {
        gate.unlock()
        return
      }
      let end = Swift.min(capacity, at + 64)
      while at < end {
        if owners[slot * capacity + at].process != 0 { unlinkOwner(owners, slot * capacity + at) }
        at += 1
      }
      gate.unlock()
    }
  }

  /// A handle name of `process` stopped naming its object (the kernel's
  /// `CallMachine.invalidated`): the operations started through it that are
  /// still pending on a port are cancelled and complete with Cancelled.
  /// Work under the gate in proportion to the operations ever reserved
  /// through the name and not replaced since, under any lock; `settle`
  /// carries the cancellations out.
  @_semantics("tarwin.context.any")
  public func invalidated(process: UInt64, name: UInt64) {
    guard let owners, process != 0, name != 0, owned.load(ordering: .acquiring) != 0 else {
      return
    }
    gate.lock()
    var entry = owners[ownerBucket(owners, process: process, name: name)].head
    while entry != -1 {
      if owners[entry].process == process, owners[entry].name == name,
        !owners[entry].invalidated
      {
        owners[entry].invalidated = true
        if !owners[entry].queued {
          owners[entry].queued = true
          owners[entry].workNext = -1
          let tail = ownerWorkTail.load(ordering: .relaxed)
          if tail == -1 {
            ownerWorkHead.store(entry, ordering: .relaxed)
          } else {
            owners[tail].workNext = entry
          }
          ownerWorkTail.store(entry, ordering: .relaxed)
          pending.wrappingAdd(1, ordering: .relaxed)
        }
      }
      entry = owners[entry].next
    }
    gate.unlock()
  }

  // One entry of the chain `invalidated` fills. False when it is empty.
  // Invariant: The entry's port is in a slot that cannot be recycled before
  // this CPU leaves the read epoch the caller entered; its header address is
  // located in the slab and handed on under that contract.
  @_semantics("tarwin.context.any")
  private func settleOwner(
    cancel: (_ port: UInt64, _ source: UInt64, PortOperation) -> Void,
    event: (UnsafePointer<ObjectHeader>, PortQueueEvent) -> Void
  ) -> Bool {
    guard let owners else { return false }
    gate.lock()
    let entry = ownerWorkHead.load(ordering: .relaxed)
    var owner: OperationHandle? = nil
    if entry != -1 {
      let next = owners[entry].workNext
      ownerWorkHead.store(next, ordering: .relaxed)
      if next == -1 { ownerWorkTail.store(-1, ordering: .relaxed) }
      owners[entry].queued = false
      owners[entry].workNext = -1
      // An entry replaced or removed since owes nothing.
      if owners[entry].invalidated {
        owners[entry].invalidated = false
        owner = OperationHandle(process: owners[entry].process, name: owners[entry].name)
      }
      pending.wrappingSubtract(1, ordering: .relaxed)
    }
    gate.unlock()
    guard entry != -1 else { return false }
    guard let owner else { return true }
    let slot = entry / capacity
    records[slot].lock.lock()
    if !records[slot].closed, !records[slot].gone {
      let koid = records[slot].koid
      let header = unsafe UnsafePointer(headers.address(slot))
      // The port answers from its own chain of the name, so every operation
      // of the name on this port is cancelled at its first entry.
      ports[slot].withQueue(
        notify: { unsafe event(header, $0) },
        { queue in _ = queue.cancel(owner: owner) { cancel(koid, $0.source, $0) } })
    }
    reportOwners(slot)
    records[slot].lock.unlock()
    return true
  }

  // MARK: Lifecycle

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueue(_ slot: Int, _ bits: UInt8) {
    let had = records[slot].work
    records[slot].work = had | bits | workQueued
    guard had & workQueued == 0 else { return }
    records[slot].workNext = -1
    let tail = workTail.load(ordering: .relaxed)
    if tail == -1 {
      workHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].workNext = slot
    }
    workTail.store(slot, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  /// The last closeable handle to the port with this koid has gone (the
  /// kernel's `CallMachine.lastHandleClosed` for a port). Constant work
  /// under any lock; `settle` shuts the queue.
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64) {
    gate.lock()
    let slot = find(koid)
    // After `destroy` the port's one remaining piece of work is its death.
    if slot != -1, records[slot].work & workDestroyed == 0 { enqueue(slot, workClose) }
    gate.unlock()
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's ports.
  /// Constant work under any lock; `settle` shuts and retires it.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if records[slot].work & workDestroyed == 0 { enqueue(slot, workDead | workDestroyed) }
    gate.unlock()
    return true
  }

  /// Carry out at most `limit` pending closes, destructions and
  /// cancellations for closed handle names and return how many were done.
  /// Call it holding no handle-table or port lock, and from a timer tick or
  /// an idle CPU while `pendingCount` is nonzero.
  /// `disarm` receives the port's koid, the source object and the operation
  /// of each signal observer that still delivered to a port being shut;
  /// `notify` a port that is still referenced and whose signals changed,
  /// under its lock. `cancel` receives the port's koid, the source object
  /// and the operation of each pending operation whose handle name was
  /// closed, as `Port.cancel` would report it, and `event` what the port
  /// reports while it is asked, both under the port's lock. None may
  /// reenter the port. `unpin` receives the ring pin of a destroyed port,
  /// with no lock held, and `shut` the koid of a ring-backed port whose
  /// queue was just shut, with no lock held, before the pin is returned.
  // Invariant: A port taken from the work chain is in a slot that cannot be
  // recycled before this CPU leaves the read epoch entered around it: a slot
  // is retired only by the work of its destruction, and returns to the pool
  // only after the epoch. The header address is located in the slab and
  // handed on under that contract.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle(
    limit: Int, cpu: Int,
    disarm: (_ port: UInt64, _ source: UInt64, PortOperation) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void,
    unpin: (_ ringPin: UInt64) -> Void,
    cancel: (_ port: UInt64, _ source: UInt64, PortOperation) -> Void = { _, _, _ in },
    event: (UnsafePointer<ObjectHeader>, PortQueueEvent) -> Void = { _, _ in },
    shut: (_ port: UInt64) -> Void = { _ in }
  ) -> Int {
    var done = 0
    while done < limit, pending.load(ordering: .acquiring) != 0 {
      // Invariant: `objects` is the kernel's pinned object space, alive
      // while the space lives, and `cpu` names a read-epoch slot of it.
      let worked = unsafe objects.pointee.reclaimer.domain.withRead(slot: cpu) { () -> Bool in
        gate.lock()
        let slot = workHead.load(ordering: .relaxed)
        var bits: UInt8 = 0
        if slot != -1 {
          let next = records[slot].workNext
          workHead.store(next, ordering: .relaxed)
          if next == -1 { workTail.store(-1, ordering: .relaxed) }
          bits = records[slot].work
          records[slot].work = bits & workDestroyed
          pending.wrappingSubtract(1, ordering: .relaxed)
        }
        gate.unlock()
        // Invariant: the space's slabs are the pinned storage the
        // initializer was promised.
        guard slot != -1 else { return unsafe settleOwner(cancel: cancel, event: event) }
        let dead = bits & workDead != 0
        records[slot].lock.lock()
        if dead { records[slot].gone = true }
        var shutRing: UInt64 = 0
        if !records[slot].closed {
          records[slot].closed = true
          let koid = records[slot].koid
          if records[slot].ringPinned { shutRing = koid }
          var changed = false
          ports[slot].withQueue(
            notify: { event in
              if case .readiness = event { changed = true }
            },
            { queue in queue.close(disarmSignal: { source, operation in disarm(koid, source, operation) }) })
          // Invariant: `slot` names a live record, so its header slot is
          // inside the pinned header slab the initializer was promised.
          if changed, !dead { unsafe notify(UnsafePointer(headers.address(slot))) }
        }
        // The queue is shut, so no turn or flush reaches the rings again.
        let pinned = dead && records[slot].ringPinned
        let pin = records[slot].ringPin
        if pinned { records[slot].ringPinned = false }
        records[slot].lock.unlock()
        if shutRing != 0 { shut(shutRing) }
        if pinned { unpin(pin) }
        guard dead else { return true }
        forgetOwners(slot)
        gate.lock()
        unlink(slot)
        records[slot].next = -1
        let tail = retiredTail.load(ordering: .relaxed)
        if tail == -1 {
          retiredHead.store(slot, ordering: .relaxed)
        } else {
          records[tail].next = slot
        }
        retiredTail.store(slot, ordering: .relaxed)
        waiting.wrappingAdd(1, ordering: .relaxed)
        retired.wrappingAdd(1, ordering: .relaxed)
        gate.unlock()
        live.wrappingSubtract(1, ordering: .relaxed)
        return true
      }
      guard worked else { break }
      done += 1
    }
    return done
  }

  /// Drive the read epoch: return the batch of destroyed ports whose readers
  /// have all left to the pool, then start a grace period for the ports
  /// destroyed since. Constant work plus one load per CPU, whatever the
  /// batch holds; call it from a timer tick or an idle CPU while
  /// `retiredCount` is nonzero. Returns the number of slots returned.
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
      records[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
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
