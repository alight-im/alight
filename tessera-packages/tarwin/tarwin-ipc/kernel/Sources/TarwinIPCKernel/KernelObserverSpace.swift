import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync

/// One chain of the koid index and the lock of that chain.
public struct ObserverBucket: ~Copyable {
  fileprivate let lock = KernelSpinLock()
  // Under the lock; -1 ends the chain.
  fileprivate var head = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The space's bookkeeping for the observers of one object. The observer
/// list is in the space's parallel slab at the same index.
@safe
public struct ObserverRecord: ~Copyable {
  // Serializes arming and delivery on the object's list.
  fileprivate let lock = KernelSpinLock()
  // Under the lock: the list at the same index is bound and holds a
  // reference to the object at `header`.
  fileprivate var live = false
  fileprivate var header: UnsafePointer<ObjectHeader>? = nil
  // Written under the lock of the koid's bucket; zero while the record is
  // free. Read anywhere to recognize a record that changed hands.
  fileprivate let koid = Atomic<UInt64>(0)
  // Under the bucket's lock.
  fileprivate var chain = -1
  // Under the space's gate: the free chain, the chain of pending work, and
  // what is pending. For each list slot, the events of the operation with
  // the highest generation seen there.
  fileprivate var freeNext = -1
  fileprivate var workNext = -1
  fileprivate var work: UInt8 = 0
  fileprivate var pendingBits = InlineArray<8, UInt8>(repeating: 0)
  fileprivate var pendingGeneration = InlineArray<8, UInt64>(repeating: 0)
  @_semantics("tarwin.context.any")
  public init() {}
}

// Bits of a record's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workChanged: UInt8 = 2  // the object's signals changed
// Bits pending for one operation.
private let eventConsumed: UInt8 = 1  // its MORE packet was taken
private let eventCancelled: UInt8 = 2  // `Port.cancel` reached it
private let eventClosed: UInt8 = 4  // its port was shut

/// What `KernelObserverSpace.tryWithList` did.
public enum ObserverListAttempt<R> {
  /// The body ran on the object's list.
  case ran(R)
  /// The object has no list and the pool has none left, or the object is
  /// being destroyed.
  case exhausted
  /// The list's lock is held; nothing was done.
  case busy
}

/// The kernel's asynchronous signal observers (Tarwin §9.6): for each object
/// that has any, the list `Object.waitAsync` arms and a signal change
/// delivers in arming order.
///
/// Nothing is allocated. The lists come from a fixed pool the composition
/// sizes at boot, eight observers an object. An object's list is found from
/// its koid through a chained index whose every chain has its own lock, so
/// neither arming nor a signal change costs more as observed objects grow,
/// and a change to an object nobody observes takes no lock at all while the
/// pool is empty and one bucket lock otherwise.
///
/// An armed observer is an operation in flight on its object, and the list
/// holds one kernel reference to the object for as long as it has an
/// observer (Tarwin §9.1 counts kernel references with handles). The header
/// a list evaluates is therefore never recycled under it, and an object is
/// destroyed only once its observers have completed, been cancelled or
/// lost their ports. The reference is not a handle: closing the last handle
/// of an event-pair end or of a port has its effect while observers remain.
///
/// Delivery is deferred. A signal change, a consumed repeating completion,
/// `Port.cancel` and a port being shut are all reported under locks an
/// observer's delivery would have to take again (the object's, a port's, a
/// handle table's). Each report only sets a flag in the list's record and
/// puts the record on a chain; `settle` does the work outside those locks.
/// The flags are fixed storage: one bit of change for the object and three
/// bits for each of its observers, so no burst of reports can exhaust them.
/// An operation is named by the generation it was armed with, which only
/// rises, so a report about an operation that has since left its slot never
/// reaches the one armed there after it.
///
/// Locks, outermost first: a process's handle-table lock, a list's lock, a
/// port's lock, a wait table's bucket lock, an index bucket's lock, then
/// the gate here (a leaf). Every entry runs with preemption disabled.
@safe
public struct KernelObserverSpace: ~Copyable, @unchecked Sendable {
  /// Observers one object can have.
  public static var observersPerObject: Int {
    @_semantics("tarwin.context.any") get { 8 }
  }

  private let records: ChannelSlab<ObserverRecord>
  private let lists: ChannelSlab<SignalObservers>
  private let slots: ChannelSlab<ObserverSlot>
  private let buckets: ChannelSlab<ObserverBucket>

  private let gate = KernelSpinLock()
  // Under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let generation = Atomic<UInt64>(1)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. For `n` observed objects: `records` and
  /// `lists` hold `n` each, `slots` holds `n * observersPerObject` and
  /// `index` has a power-of-two count. All of it may be uninitialized; the
  /// initializer fills every list position with an empty initialized list
  /// before the space can bind one.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    records: UnsafeMutableBufferPointer<ObserverRecord>,
    lists: UnsafeMutableBufferPointer<SignalObservers>,
    slots: UnsafeMutableBufferPointer<ObserverSlot>,
    index: UnsafeMutableBufferPointer<ObserverBucket>
  ) {
    guard let records = unsafe ChannelSlab(records), let lists = unsafe ChannelSlab(lists),
      let slots = unsafe ChannelSlab(slots), let buckets = unsafe ChannelSlab(index),
      lists.count == records.count, records.count <= Int.max / Self.observersPerObject,
      slots.count == records.count * Self.observersPerObject,
      buckets.count & (buckets.count - 1) == 0
    else { return nil }
    self.records = records
    self.lists = lists
    self.slots = slots
    self.buckets = buckets
    for slot in 0..<records.count {
      records.initialize(slot, to: ObserverRecord())
      records[slot].freeNext = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<buckets.count { buckets.initialize(bucket, to: ObserverBucket()) }
    for list in 0..<lists.count { lists.initialize(list, to: SignalObservers()) }
  }

  /// Objects that have an observer list.
  public var observedCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  /// Lists with reports `settle` has still to act on.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }

  // MARK: Koid index

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (buckets.count - 1)
  }

  // Caller holds the bucket's lock. Chains are as long as the index is
  // loaded, which the composition sizes; they do not grow with the pool.
  @_semantics("tarwin.context.any")
  private func find(_ b: Int, _ koid: UInt64) -> Int {
    var slot = buckets[b].head
    while slot != -1 {
      if records[slot].koid.load(ordering: .relaxed) == koid { return slot }
      slot = records[slot].chain
    }
    return -1
  }

  // Caller holds the bucket's lock.
  @_semantics("tarwin.context.any")
  private func unlink(_ b: Int, _ slot: Int) {
    let next = records[slot].chain
    var at = buckets[b].head
    if at == slot {
      buckets[b].head = next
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

  // MARK: Lists

  // Caller holds the record's lock and found the list empty (or never
  // made). Takes the record out of the index and returns it to the pool;
  // the reference the list held is the caller's to drop, outside the lock.
  // Invariant: The stored header is the one retained when the list was made.
  @_semantics("tarwin.context.any")
  private func releaseLocked(_ slot: Int) -> UnsafePointer<ObjectHeader>? {
    let b = bucket(records[slot].koid.load(ordering: .relaxed))
    buckets[b].lock.lock()
    unlink(b, slot)
    records[slot].koid.store(0, ordering: .releasing)
    gate.lock()
    // A record still on the work chain stays there with nothing to do.
    records[slot].work &= workQueued
    records[slot].pendingBits = InlineArray(repeating: 0)
    records[slot].freeNext = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
    buckets[b].lock.unlock()
    let held = unsafe records[slot].header
    unsafe records[slot].header = nil
    if records[slot].live {
      records[slot].live = false
      lists[slot] = SignalObservers()
      live.wrappingSubtract(1, ordering: .relaxed)
    }
    return unsafe held
  }

  // Outside every lock of the space: drop the reference a released list held.
  // Invariant: The header is the one the list retained; it is alive until
  // this release, and goes to its owner when the release was the last.
  @_semantics("tarwin.context.any")
  private func drop(
    _ held: UnsafePointer<ObjectHeader>?, _ retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    if let held = unsafe held, unsafe held.pointee.release() == .destroy { unsafe retire(held) }
  }

  /// Run `body` on the observer list of `header`'s object under the list's
  /// lock, making the list when the object has none; nil when the pool is
  /// exhausted. The caller holds a reference to `header` (its handle table's,
  /// under that table's lock) and no port lock. A list `body` leaves empty
  /// is given back. `retire` receives an object whose last reference was
  /// its list's.
  // Invariant: The caller's reference keeps `header` alive across the call;
  // the list's own, taken here, keeps it alive while the list exists. The
  // slot storage handed to a list is its record's region.
  @_semantics("tarwin.context.any")
  public func withList<R>(
    for header: UnsafePointer<ObjectHeader>,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    _ body: (inout SignalObservers) -> R
  ) -> R? {
    let koid = unsafe header.pointee.koid
    let b = bucket(koid)
    while true {
      buckets[b].lock.lock()
      var slot = find(b, koid)
      if slot == -1 {
        gate.lock()
        slot = freeHead.load(ordering: .relaxed)
        if slot != -1 { freeHead.store(records[slot].freeNext, ordering: .relaxed) }
        gate.unlock()
        guard slot != -1 else {
          buckets[b].lock.unlock()
          return nil
        }
        records[slot].koid.store(koid, ordering: .releasing)
        records[slot].chain = buckets[b].head
        buckets[b].head = slot
      }
      buckets[b].lock.unlock()
      records[slot].lock.lock()
      // The record may have been given back and taken for another object
      // between the two locks.
      guard records[slot].koid.load(ordering: .acquiring) == koid else {
        records[slot].lock.unlock()
        continue
      }
      return unsafe runLocked(slot, header, retire: retire, body)
    }
  }

  // Caller holds the record's lock, and the record is in the index under
  // the koid of `header`. Makes the list when the record has none, runs
  // `body`, gives back a list left empty and drops the lock.
  // Invariant: As for `withList`.
  @_semantics("tarwin.context.any")
  private func runLocked<R>(
    _ slot: Int, _ header: UnsafePointer<ObjectHeader>,
    retire: (UnsafePointer<ObjectHeader>) -> Void, _ body: (inout SignalObservers) -> R
  ) -> R? {
    if !records[slot].live {
      guard unsafe header.pointee.retainIfLive() else {
        _ = unsafe releaseLocked(slot)
        records[slot].lock.unlock()
        return nil
      }
      unsafe records[slot].header = header
      let per = Self.observersPerObject
      lists[slot] = unsafe SignalObservers(
        object: header, storage: slots.region(slot * per, per))
      records[slot].live = true
      live.wrappingAdd(1, ordering: .relaxed)
    }
    lists[slot].generation = generation.wrappingAdd(1, ordering: .relaxed).newValue
    let result = body(&lists[slot])
    let held = unsafe lists[slot].count == 0 ? releaseLocked(slot) : nil
    records[slot].lock.unlock()
    unsafe drop(held, retire)
    return result
  }

  // Take a record's lock without waiting behind a holder that will not let
  // go: a few attempts cover a holder that is only passing through.
  @_semantics("tarwin.context.any")
  private func tryRecord(_ slot: Int) -> Bool {
    for _ in 0..<64 where records[slot].lock.tryLock() { return true }
    return false
  }

  /// `withList` for a caller that holds a port's lock: a ring turn arming a
  /// wait its submission ring carried (Tarwin §10.5 rule 2). A list's lock
  /// is ordered before a port's, because a delivery holds the list and then
  /// takes the port, so this never waits for a list: when the list's lock
  /// is held it answers `busy` and nothing has changed. The caller holds a
  /// reference to `header` (its handle table's, under that table's lock).
  // Invariant: As for `withList`.
  @_semantics("tarwin.context.any")
  public func tryWithList<R>(
    for header: UnsafePointer<ObjectHeader>,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    _ body: (inout SignalObservers) -> R
  ) -> ObserverListAttempt<R> {
    let koid = unsafe header.pointee.koid
    let b = bucket(koid)
    // A record found in the index can change hands before its lock is
    // taken; each such turn is another object's release, so they end.
    while true {
      buckets[b].lock.lock()
      var slot = find(b, koid)
      if slot == -1 {
        gate.lock()
        slot = freeHead.load(ordering: .relaxed)
        if slot != -1 { freeHead.store(records[slot].freeNext, ordering: .relaxed) }
        gate.unlock()
        guard slot != -1 else {
          buckets[b].lock.unlock()
          return .exhausted
        }
        // A free record's lock is held only by a path that found it under
        // its last object and is about to let go without taking a bucket,
        // so trying it under the bucket's lock cannot deadlock. The record
        // enters the index only once its lock is held, so a failure leaves
        // nothing behind.
        guard tryRecord(slot) else {
          gate.lock()
          records[slot].freeNext = freeHead.load(ordering: .relaxed)
          freeHead.store(slot, ordering: .relaxed)
          gate.unlock()
          buckets[b].lock.unlock()
          return .busy
        }
        records[slot].koid.store(koid, ordering: .releasing)
        records[slot].chain = buckets[b].head
        buckets[b].head = slot
        buckets[b].lock.unlock()
      } else {
        buckets[b].lock.unlock()
        guard tryRecord(slot) else { return .busy }
        guard records[slot].koid.load(ordering: .acquiring) == koid else {
          records[slot].lock.unlock()
          continue
        }
      }
      guard let result = unsafe runLocked(slot, header, retire: retire, body) else {
        return .exhausted
      }
      return .ran(result)
    }
  }

  // MARK: Reports. Constant work under any lock.

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueue(_ slot: Int) {
    guard records[slot].work & workQueued == 0 else { return }
    records[slot].work |= workQueued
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

  /// The signal word of the object with this koid changed (the kernel's
  /// `CallMachine.signalsChanged`). `settle` delivers to its observers.
  @_semantics("tarwin.context.any")
  public func signalsChanged(koid: UInt64) {
    let bit = workChanged
    guard live.load(ordering: .acquiring) != 0 else { return }
    let b = bucket(koid)
    buckets[b].lock.lock()
    let slot = find(b, koid)
    if slot != -1 {
      gate.lock()
      records[slot].work |= bit
      enqueue(slot)
      gate.unlock()
    }
    buckets[b].lock.unlock()
  }

  @_semantics("tarwin.context.any")
  private func report(_ operation: PortOperation, _ bit: UInt8) {
    // Kind 1 is a signal wait; every other operation has another owner.
    guard operation.kind == 1, live.load(ordering: .acquiring) != 0 else { return }
    let named = SignalObservers.decode(attachment: operation.attachment)
    guard named.slot < Self.observersPerObject else { return }
    let b = bucket(operation.source)
    buckets[b].lock.lock()
    let slot = find(b, operation.source)
    if slot != -1 {
      gate.lock()
      let known = records[slot].pendingGeneration[named.slot]
      if named.generation > known {
        records[slot].pendingGeneration[named.slot] = named.generation
        records[slot].pendingBits[named.slot] = bit
        enqueue(slot)
      } else if named.generation == known {
        records[slot].pendingBits[named.slot] |= bit
        enqueue(slot)
      }
      gate.unlock()
    }
    buckets[b].lock.unlock()
  }

  /// A repeating observer's completion was taken from its port (the
  /// `rearm` event of the port): it is evaluated again.
  @_semantics("tarwin.context.any")
  public func consumed(_ operation: PortOperation) { report(operation, eventConsumed) }
  /// `Port.cancel` reached an observer's operation (the kernel's
  /// `PortCallMachine.cancelOperation`): the observer is taken off its
  /// object and the cancellation completed on the port.
  @_semantics("tarwin.context.any")
  public func cancelled(_ operation: PortOperation) { report(operation, eventCancelled) }
  /// The port an observer delivers to is being shut (the kernel's
  /// `PortCallMachine.disarmOperation`): the observer is taken off its
  /// object and nothing is delivered.
  @_semantics("tarwin.context.any")
  public func portClosed(_ operation: PortOperation) { report(operation, eventClosed) }

  // MARK: Delivery

  /// Act on at most `limit` lists with pending reports and return how many
  /// were done. Call it holding no handle-table, list or port lock: before a
  /// system call returns, and from a timer tick or an idle CPU, while
  /// `pendingCount` is nonzero. `ports` reaches the ports observers deliver
  /// to; `retire` receives an object whose last reference was its list's.
  // Invariant: `retire` is handed on untouched.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<P: SignalPorts & ~Copyable>(
    limit: Int, now: UInt64, ports: inout P, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Int {
    var done = 0
    while done < limit, pending.load(ordering: .acquiring) != 0 {
      guard unsafe settleOne(now: now, ports: &ports, retire: retire) else { break }
      done += 1
    }
    return done
  }

  // False when there was nothing to take.
  // Invariant: A list is evaluated only under its record's lock while the
  // record is live, when it holds a reference to its object.
  @_semantics("tarwin.context.any")
  private func settleOne<P: SignalPorts & ~Copyable>(
    now: UInt64, ports: inout P, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    do {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      var bits: UInt8 = 0
      var events = InlineArray<8, UInt8>(repeating: 0)
      var generations = InlineArray<8, UInt64>(repeating: 0)
      var koid: UInt64 = 0
      if slot != -1 {
        let next = records[slot].workNext
        workHead.store(next, ordering: .relaxed)
        if next == -1 { workTail.store(-1, ordering: .relaxed) }
        bits = records[slot].work
        records[slot].work = 0
        events = records[slot].pendingBits
        generations = records[slot].pendingGeneration
        records[slot].pendingBits = InlineArray(repeating: 0)
        koid = records[slot].koid.load(ordering: .relaxed)
        pending.wrappingSubtract(1, ordering: .relaxed)
      }
      gate.unlock()
      guard slot != -1 else { return false }
      guard koid != 0 else { return true }
      records[slot].lock.lock()
      // Reports about an object whose list has since been given back, or is
      // only being made, have nothing left to reach.
      guard records[slot].live, records[slot].koid.load(ordering: .acquiring) == koid else {
        records[slot].lock.unlock()
        return true
      }
      for index in 0..<Self.observersPerObject where events[index] != 0 {
        guard let armed = lists[slot].armed(at: index),
          SignalObservers.decode(attachment: armed.operation.attachment).generation
            == generations[index]
        else { continue }
        if events[index] & eventClosed != 0 {
          lists[slot].portClosed(armed.operation, port: armed.port)
        } else if events[index] & eventCancelled != 0 {
          lists[slot].cancelled(armed.operation, port: armed.port, at: now, ports: &ports)
        } else {
          lists[slot].consumed(armed.operation, port: armed.port, at: now, ports: &ports)
        }
      }
      if bits & workChanged != 0 { lists[slot].changed(at: now, ports: &ports) }
      let held = unsafe lists[slot].count == 0 ? releaseLocked(slot) : nil
      records[slot].lock.unlock()
      unsafe drop(held, retire)
      return true
    }
  }
}
