import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinSched
import TarwinSync

/// The lock class of the work-interval space's pool (Tarwin §15.1), 29 of
/// the call kernel's range: a leaf, held for a few stores.
extension LockClass {
  /// `KernelWorkIntervalSpace.gate`.
  public static var workIntervalPool: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(29) }
  }
}

/// What the work-interval calls need from the kernel besides the call
/// machine (Tarwin §12.4): the scheduler's lock, which guards every
/// interval's state, and the scheduler's side of a group's boost.
public protocol WorkIntervalMachine: CallMachine {
  /// Run `body` under the scheduler's lock. The space's functions that the
  /// scheduler calls itself (`charge`, `threadExited`, `forEachActive`,
  /// `withInterval`) are called with that lock already held.
  func withScheduler<R>(_ body: () -> R) -> R
  /// Whether the scheduler knows `thread` (it was started and has not been
  /// taken off for good). Called under the scheduler's lock.
  @_semantics("tarwin.context.any") func isScheduled(thread: UInt64) -> Bool
  /// The interval's members, its declared window or its history changed:
  /// raise or clear each member's boost from `interval.boostNeeded`
  /// (`SchedulerSMPCoordinator.applyWorkIntervalBoosts`). Called under the
  /// scheduler's lock.
  @_semantics("tarwin.context.any")
  func intervalChanged(_ interval: borrowing WorkInterval, now: UInt64)
  /// `thread` is in no interval any more: clear the boost an interval
  /// raised for it. Called under the scheduler's lock.
  @_semantics("tarwin.context.any") func memberLeft(thread: UInt64, now: UInt64)
}

/// The space's record for one WorkInterval object.
@safe
public struct WorkIntervalRecord: ~Copyable {
  // Under the scheduler's lock: the group and what the space remembers of
  // its declared window. Nil in a free slot.
  fileprivate var interval: WorkInterval? = nil
  fileprivate var active = false
  fileprivate var epoch: UInt64 = 0
  fileprivate var start: UInt64 = 0
  // No later interval starts before this: the last completion or charge.
  fileprivate var floor: UInt64 = 0
  fileprivate var activeNext = -1
  fileprivate var activePrevious = -1
  // Under the gate: the free, retired or grace chain, and the work chain.
  fileprivate var next = -1
  fileprivate var workNext = -1
  fileprivate var dead = false
  // The owner and exact fixed bytes admitted while this slot is occupied.
  // They survive object destruction until epoch storage reclamation because
  // the record and its dedicated member slice are the shared registration.
  fileprivate var chargedOwnerJob: UInt64 = 0
  fileprivate var chargedMemory: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// What the scheduler learns from charging one accounting slice.
public struct WorkIntervalCharge: Equatable, Sendable {
  /// The slice was the work of an interval in progress.
  public var charged: Bool
  /// The thread's group is about to miss its deadline: it runs boosted
  /// until the interval completes.
  public var boost: Bool
}

/// What became of one work-interval operation.
public enum WorkIntervalOutcome: Equatable, Sendable {
  /// The new handle, the epoch of the interval begun, or zero.
  case ok(UInt64)
  case invalidArgument, invalidHandle, wrongType, accessDenied
  /// Begin while an interval is in progress, complete while none is, a
  /// thread that is in an interval already or that the scheduler does not
  /// know.
  case badState
  /// Leave of a thread that is not a member.
  case notFound
  /// No object, handle or member place is free.
  case limit
  /// The owning job or its ancestry refused the object's fixed memory.
  case outOfMemory
}

/// The kernel's storage for WorkInterval objects (Tarwin §9.2 type 30,
/// §12.4).
///
/// Nothing is allocated. Objects come from a fixed pool, an object is found
/// from its header's address by arithmetic and a thread's interval from the
/// thread's koid through a hashed index, so no operation's cost grows with
/// the number of intervals or threads; joining and leaving shift at most
/// one interval's members.
///
/// The scheduler's lock guards every interval: the calls take it through
/// `WorkIntervalMachine.withScheduler`, and the scheduler calls `charge`,
/// `threadExited`, `forEachActive` and `withInterval` holding it. The gate
/// is a leaf below it that guards only the pool's chains.
///
/// Destruction is deferred as for the other pooled objects: `destroy` (the
/// `CallMachine.destroy` hook) only queues, `settle` empties the group with
/// no lock of the call layer held, and `reclaim` returns a slot after every
/// handle lookup that could still see its header has left the read epoch.
@safe
public struct KernelWorkIntervalSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new WorkInterval handle: `write` declares intervals,
  /// `manage` changes the membership. The exact mask is owned by the object
  /// layer's central rights vocabulary so the object ceiling and initial
  /// handle cannot drift apart.
  public static var intervalRights: UInt64 {
    @_semantics("tarwin.context.any") get { TarwinObjectRights.workIntervalCreated }
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  let koids: UnsafePointer<KoidSource>
  private let records: WorkIntervalSlab<WorkIntervalRecord>
  private let headers: WorkIntervalSlab<ObjectHeader>
  private let members: UnsafeMutableBufferPointer<UInt64>
  // The thread index: open addressing with linear probing. A key of zero
  // is an empty place; koids are never zero.
  private let indexKeys: WorkIntervalSlab<UInt64>
  private let indexSlots: WorkIntervalSlab<Int32>
  private let indexShift: UInt64
  /// The most threads one interval groups.
  public let membersPerInterval: Int
  /// The fixed memory one occupied interval registration charges its owner
  /// job: its record, object header and dedicated member-word slice. The
  /// thread-index arrays are shared pinned capacity, as the event index is,
  /// and are not per-object occupied memory.
  public var memoryPerInterval: UInt64 {
    @_semantics("tarwin.context.any") get {
      UInt64(
        MemoryLayout<WorkIntervalRecord>.stride + MemoryLayout<ObjectHeader>.stride
          + membersPerInterval * MemoryLayout<UInt64>.stride)
    }
  }
  /// The capacity work is measured against, in `CpuOffer.capacity` units.
  public let referenceCapacity: UInt32
  private let gate = KernelSpinLock(class: .workIntervalPool)
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)
  // Under the scheduler's lock: the intervals in progress.
  private let activeHead = Atomic<Int>(-1)
  private let activeTotal = Atomic<Int>(0)

  /// `objects` and `koids` are pinned for the kernel's life. `records` and
  /// `headers` are uninitialized pinned storage of one length, the most
  /// intervals that exist at once; `members` has `membersPerInterval` words
  /// for each; `indexKeys` and `indexSlots` have one length, a power of two
  /// at least twice the length of `members`. The space alone touches them
  /// from now. Nil when the sizes disagree.
  // Invariant: The caller's promises above, taken once; every index used
  // to fill the storage is below its count.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    records: UnsafeMutableBufferPointer<WorkIntervalRecord>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    members: UnsafeMutableBufferPointer<UInt64>,
    indexKeys: UnsafeMutableBufferPointer<UInt64>, indexSlots: UnsafeMutableBufferPointer<Int32>,
    membersPerInterval: Int, referenceCapacity: UInt32
  ) {
    guard let records = unsafe WorkIntervalSlab(records),
      let headers = unsafe WorkIntervalSlab(headers),
      let keys = unsafe WorkIntervalSlab(indexKeys), let slots = unsafe WorkIntervalSlab(indexSlots),
      records.count == headers.count, records.count < 1 << 31, membersPerInterval > 0,
      referenceCapacity > 0, members.count == records.count * membersPerInterval,
      keys.count == slots.count, keys.count >= members.count * 2,
      keys.count & (keys.count - 1) == 0
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    self.records = records
    self.headers = headers
    unsafe self.members = members
    self.indexKeys = keys
    self.indexSlots = slots
    self.indexShift = UInt64(64 - keys.count.trailingZeroBitCount)
    self.membersPerInterval = membersPerInterval
    self.referenceCapacity = referenceCapacity
    for place in 0..<keys.count {
      keys.initialize(place, to: 0)
      slots.initialize(place, to: -1)
    }
    var slot = records.count - 1
    while slot >= 0 {
      records.initialize(slot, to: WorkIntervalRecord())
      records[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
  }

  /// The intervals that exist.
  public var intervalCount: Int { live.load(ordering: .relaxed) }
  /// The destroyed intervals `settle` has yet to empty.
  public var pendingCount: Int { pending.load(ordering: .relaxed) }
  /// The destroyed intervals whose slots `reclaim` has yet to return.
  public var retiredCount: Int { retired.load(ordering: .relaxed) }
  /// The intervals in progress.
  public var activeCount: Int {
    @_semantics("tarwin.context.any") get { activeTotal.load(ordering: .relaxed) }
  }

  /// Whether `header` is one of the space's objects. The address is only
  /// compared.
  // Invariant: `headers` is the slab the space was made over; the address
  // is only compared against its cells, never dereferenced.
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  // MARK: The thread index (under the scheduler's lock)

  // Fibonacci hashing: the high bits of the product choose the place.
  @_semantics("tarwin.context.any")
  private func home(_ thread: UInt64) -> Int {
    indexShift == 64 ? 0 : Int((thread &* 0x9E37_79B9_7F4A_7C15) >> indexShift)
  }

  /// The slot of the interval `thread` is in. The index is at most half
  /// full, so a probe ends at an empty place.
  @_semantics("tarwin.context.any")
  private func find(_ thread: UInt64) -> (place: Int, slot: Int)? {
    guard thread != 0 else { return nil }
    let mask = indexKeys.count - 1
    var place = home(thread)
    while indexKeys[place] != 0 {
      if indexKeys[place] == thread { return (place, Int(indexSlots[place])) }
      place = (place + 1) & mask
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private func insert(_ thread: UInt64, slot: Int) {
    let mask = indexKeys.count - 1
    var place = home(thread)
    while indexKeys[place] != 0 { place = (place + 1) & mask }
    indexKeys[place] = thread
    indexSlots[place] = Int32(slot)
  }

  /// Empty `place` and move back the entries a probe would no longer reach
  /// across the hole, so the index needs no deleted marks.
  @_semantics("tarwin.context.any")
  private func remove(at place: Int) {
    let mask = indexKeys.count - 1
    var hole = place
    var probe = (place + 1) & mask
    while indexKeys[probe] != 0 {
      let wanted = home(indexKeys[probe])
      // The entry stays when its home lies cyclically in (hole, probe].
      let stays = hole <= probe ? (wanted > hole && wanted <= probe) : (wanted > hole || wanted <= probe)
      if !stays {
        indexKeys[hole] = indexKeys[probe]
        indexSlots[hole] = indexSlots[probe]
        hole = probe
      }
      probe = (probe + 1) & mask
    }
    indexKeys[hole] = 0
    indexSlots[hole] = -1
  }

  // MARK: The active list (under the scheduler's lock)

  @_semantics("tarwin.context.any")
  private func activate(_ slot: Int) {
    let head = activeHead.load(ordering: .relaxed)
    records[slot].activePrevious = -1
    records[slot].activeNext = head
    if head != -1 { records[head].activePrevious = slot }
    activeHead.store(slot, ordering: .relaxed)
    records[slot].active = true
    activeTotal.wrappingAdd(1, ordering: .relaxed)
  }

  @_semantics("tarwin.context.any")
  private func deactivate(_ slot: Int) {
    guard records[slot].active else { return }
    let (before, after) = (records[slot].activePrevious, records[slot].activeNext)
    if before != -1 { records[before].activeNext = after } else {
      activeHead.store(after, ordering: .relaxed)
    }
    if after != -1 { records[after].activePrevious = before }
    records[slot].activePrevious = -1
    records[slot].activeNext = -1
    records[slot].active = false
    activeTotal.wrappingSubtract(1, ordering: .relaxed)
  }

  // MARK: Objects

  /// Make an empty interval and return its header, holding the creator's
  /// reference. Nil when the pool is empty, the owner refuses the fixed
  /// memory or the koids ran out; `memoryRefused` separates the owner's
  /// accounting refusal from capacity and identity exhaustion. The complete
  /// registration memory is charged before the object identity is issued.
  // Invariant: `koids` is the pinned source the initializer was promised;
  // the slot is the caller's alone until its header is published, and its
  // members are the `membersPerInterval` words the initializer's size check
  // gave it.
  func create(ownerJob: UInt64, memoryRefused: inout Bool) -> UnsafePointer<ObjectHeader>? {
    memoryRefused = false
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    if slot != -1 {
      freeHead.store(records[slot].next, ordering: .relaxed)
      records[slot].next = -1
      records[slot].workNext = -1
      records[slot].dead = false
    }
    gate.unlock()
    guard slot != -1 else { return nil }
    let bytes = memoryPerInterval
    guard unsafe objects.pointee.chargeObjectMemory(ownerJob: ownerJob, bytes: bytes) else {
      memoryRefused = true
      returnCreationSlot(slot)
      return nil
    }
    records[slot].chargedOwnerJob = ownerJob
    records[slot].chargedMemory = bytes
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.workInterval,
        maximumRights: Self.intervalRights)
    else {
      unchargeMemory(of: slot)
      returnCreationSlot(slot)
      return nil
    }
    let first = slot * membersPerInterval
    let storage = unsafe UnsafeMutableBufferPointer(
      rebasing: members[first..<first + membersPerInterval])
    // The owner the scheduler's group checks is the object: authority over
    // it is the handle's rights (decision EX-189).
    records[slot].interval = unsafe WorkInterval(
      owner: header.koid, referenceCapacity: referenceCapacity, members: storage)
    records[slot].epoch = 0
    records[slot].start = 0
    records[slot].floor = 0
    headers.initialize(slot, to: header)
    live.wrappingAdd(1, ordering: .relaxed)
    return unsafe UnsafePointer(headers.address(slot))
  }

  // Return a slot whose creation never published to the pool. The caller has
  // already reversed every other creation edge.
  // Invariant: `slot` is off the free chain and unreachable except here.
  @_semantics("tarwin.context.any")
  private func returnCreationSlot(_ slot: Int) {
    gate.lock()
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  // Reverse a live or rolled-back interval registration's exact memory
  // charge. Zero evidence means the slot is unoccupied or already reversed.
  // Invariant: called only while the slot is unreachable except by the
  // creation or reclamation edge; failure is corruption, not a retry outcome.
  @_semantics("tarwin.context.any")
  private func unchargeMemory(of slot: Int) {
    let bytes = records[slot].chargedMemory
    guard bytes != 0 else { return }
    let owner = records[slot].chargedOwnerJob
    precondition(unsafe objects.pointee.unchargeObjectMemory(ownerJob: owner, bytes: bytes))
    records[slot].chargedOwnerJob = 0
    records[slot].chargedMemory = 0
  }

  /// The last reference to `header` has gone (the `CallMachine.destroy`
  /// hook). False when the object is not this space's. Only queues.
  // Invariant: The address is only located in the slab.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if !records[slot].dead {
      records[slot].dead = true
      records[slot].workNext = workHead.load(ordering: .relaxed)
      workHead.store(slot, ordering: .relaxed)
      pending.wrappingAdd(1, ordering: .relaxed)
    }
    gate.unlock()
    return true
  }

  /// Empty the intervals destroyed since the last call and retire their
  /// slots: every member leaves and loses the boost the interval raised.
  /// Called with no lock held; one compare when there is nothing to do.
  public func settle<M: WorkIntervalMachine>(machine: M) {
    guard pending.load(ordering: .acquiring) != 0 else { return }
    while true {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      if slot != -1 { workHead.store(records[slot].workNext, ordering: .relaxed) }
      gate.unlock()
      guard slot != -1 else { return }
      machine.withScheduler {
        let now = machine.monotonic()
        deactivate(slot)
        if let interval = records[slot].interval.take() {
          interval.forEachMember { thread in
            if let entry = find(thread) { remove(at: entry.place) }
            machine.memberLeft(thread: thread, now: now)
          }
        }
      }
      gate.lock()
      records[slot].next = retiredHead.load(ordering: .relaxed)
      retiredHead.store(slot, ordering: .relaxed)
      gate.unlock()
      retired.wrappingAdd(1, ordering: .relaxed)
      live.wrappingSubtract(1, ordering: .relaxed)
      pending.wrappingSubtract(1, ordering: .releasing)
    }
  }

  /// Drive the read epoch: return the destroyed objects whose readers have
  /// all left to the pool, then start a grace period for those destroyed
  /// since. Call it from a timer tick or an idle CPU while `retiredCount`
  /// is nonzero. Returns the number returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are object slots.
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var batch = -1
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      batch = graceHead.load(ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    var freed = 0
    while batch != -1 {
      let next = records[batch].next
      unchargeMemory(of: batch)
      gate.lock()
      records[batch].next = freeHead.load(ordering: .relaxed)
      freeHead.store(batch, ordering: .relaxed)
      gate.unlock()
      freed += 1
      batch = next
    }
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }

  // MARK: The calls (the caller holds a reference to `header`)

  /// Run `body` on the group of `slot` under the scheduler's lock, which
  /// the caller holds.
  @_semantics("tarwin.context.any")
  private func withGroup<R>(_ slot: Int, _ body: (inout WorkInterval) -> R) -> R? {
    guard var interval = records[slot].interval.take() else { return nil }
    let value = body(&interval)
    records[slot].interval = consume interval
    return value
  }

  /// `thread` joins the interval of `header`.
  // Invariant: The address is only located in the slab.
  func join<M: WorkIntervalMachine>(
    _ header: UnsafePointer<ObjectHeader>, thread: UInt64, machine: M
  ) -> WorkIntervalOutcome {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return .wrongType }
    let owner = unsafe header.pointee.koid
    return machine.withScheduler {
      // A thread works to one deadline at a time, and a thread the
      // scheduler has let go would never leave again.
      guard find(thread) == nil, machine.isScheduled(thread: thread) else { return .badState }
      let now = machine.monotonic()
      let joined = withGroup(slot) { interval -> Bool in
        guard interval.join(thread, by: owner) else { return false }
        machine.intervalChanged(interval, now: now)
        return true
      }
      guard joined == true else { return .limit }
      insert(thread, slot: slot)
      return .ok(0)
    }
  }

  /// `thread` leaves the interval of `header`.
  // Invariant: The address is only located in the slab.
  func leave<M: WorkIntervalMachine>(
    _ header: UnsafePointer<ObjectHeader>, thread: UInt64, machine: M
  ) -> WorkIntervalOutcome {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return .wrongType }
    return machine.withScheduler {
      guard let entry = find(thread), entry.slot == slot else { return .notFound }
      _ = withGroup(slot) { $0.leave(thread) }
      remove(at: entry.place)
      machine.memberLeft(thread: thread, now: machine.monotonic())
      return .ok(0)
    }
  }

  /// Declare an interval of `header`'s group: it starts at `start`
  /// (Monotonic; zero, or a time before the group's last completion or
  /// charge, starts there instead) and is due at `deadline`. Answers the
  /// interval's epoch, which completes it.
  // Invariant: The address is only located in the slab.
  func begin<M: WorkIntervalMachine>(
    _ header: UnsafePointer<ObjectHeader>, start: UInt64, deadline: UInt64, machine: M
  ) -> WorkIntervalOutcome {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return .wrongType }
    let owner = unsafe header.pointee.koid
    return machine.withScheduler {
      guard !records[slot].active else { return .badState }
      let now = machine.monotonic()
      let from = max(start == 0 ? now : start, records[slot].floor)
      guard deadline > from else { return .invalidArgument }
      let epoch = withGroup(slot) { interval -> UInt64? in
        guard let epoch = interval.begin(by: owner, start: from, deadline: deadline) else {
          return nil
        }
        machine.intervalChanged(interval, now: now)
        return epoch
      }
      guard let epoch, let epoch else { return .limit }
      records[slot].epoch = epoch
      records[slot].start = from
      activate(slot)
      return .ok(epoch)
    }
  }

  /// The work of interval `epoch` of `header`'s group is done: its cost
  /// enters the group's history and its boost ends.
  // Invariant: The address is only located in the slab.
  func complete<M: WorkIntervalMachine>(
    _ header: UnsafePointer<ObjectHeader>, epoch: UInt64, machine: M
  ) -> WorkIntervalOutcome {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return .wrongType }
    let owner = unsafe header.pointee.koid
    return machine.withScheduler {
      guard records[slot].active else { return .badState }
      guard epoch == records[slot].epoch else { return .invalidArgument }
      // An interval declared to start later is completed no earlier.
      let now = max(machine.monotonic(), records[slot].start, records[slot].floor)
      let done = withGroup(slot) { interval -> Bool in
        guard interval.complete(by: owner, epoch: epoch, now: now) else { return false }
        machine.intervalChanged(interval, now: now)
        return true
      }
      guard done == true else { return .badState }
      records[slot].floor = now
      deactivate(slot)
      return .ok(0)
    }
  }

  // MARK: The scheduler's side (under the scheduler's lock)

  /// Charge the accounting slice `from ..< to` that `thread` ran on a CPU
  /// of `capacity` to the interval its group has in progress. The part of
  /// a slice before the interval's start is not its work. One index lookup
  /// for a thread in no interval.
  @_semantics("tarwin.context.any")
  public func charge(thread: UInt64, from: UInt64, to: UInt64, capacity: UInt32)
    -> WorkIntervalCharge
  {
    guard let entry = find(thread), records[entry.slot].active, to > records[entry.slot].start
    else { return WorkIntervalCharge(charged: false, boost: false) }
    let slot = entry.slot
    let first = max(from, records[slot].start)
    let epoch = records[slot].epoch
    let result = withGroup(slot) { interval -> WorkIntervalCharge in
      let charged = interval.charge(thread, epoch: epoch, from: first, to: to, capacity: capacity)
      return WorkIntervalCharge(charged: charged, boost: interval.boostNeeded(thread, now: to))
    }
    guard let result else { return WorkIntervalCharge(charged: false, boost: false) }
    if result.charged, to > records[slot].floor { records[slot].floor = to }
    return result
  }

  /// The scheduler let `thread` go for good: it leaves its interval.
  @_semantics("tarwin.context.any")
  public func threadExited(_ thread: UInt64) {
    guard let entry = find(thread) else { return }
    _ = withGroup(entry.slot) { $0.leave(thread) }
    remove(at: entry.place)
  }

  /// Run `body` on the interval `thread` is in, for the placement and
  /// boost decisions the scheduler makes for one thread. Nil for a thread
  /// in no interval.
  @_semantics("tarwin.context.any")
  public func withInterval<R>(ofThread thread: UInt64, _ body: (borrowing WorkInterval) -> R)
    -> R?
  {
    guard let entry = find(thread) else { return nil }
    return withGroup(entry.slot) { body($0) }
  }

  /// Visit the intervals in progress, for the frequency a cluster's work
  /// intervals demand (Tarwin §12.7 rule 1). The cost is the number in
  /// progress, not the number that exist.
  @_semantics("tarwin.context.any")
  public func forEachActive(_ body: (borrowing WorkInterval) -> Void) {
    var slot = activeHead.load(ordering: .relaxed)
    while slot != -1 {
      let next = records[slot].activeNext
      _ = withGroup(slot) { body($0) }
      slot = next
    }
  }
}
