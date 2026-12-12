import Synchronization

public struct AddressBucket: ~Copyable {
  private let gate = TicketSpin()
  fileprivate var first = -1, last = -1
  @_semantics("tarwin.context.any")
  public init() {}

  // Diagnostic ticket evidence for the same deterministic fairness tests as
  // `KernelSpinLock`; the two loads do not form a synchronized pair.
  @_semantics("tarwin.context.any")
  var ticketSnapshot: (owner: UInt64, next: UInt64) { gate.ticketSnapshot }

  @_semantics("tarwin.context.any")
  borrowing func acquire(second: Bool = false, pause: () -> Void = {}) {
    #if TARWIN_LOCK_ORDER
      // Two buckets nest only in `requeue`, lower index first, which orders
      // them inside the class; the class is validated against the others
      // when the first is taken.
      if second {
        LockOrderDebug.holdUnordered(LockClass.waitBucket.raw)
      } else {
        LockOrderDebug.acquire(LockClass.waitBucket.raw, pause: pause)
      }
    #endif
    gate.lock(pause: pause)
  }
  @_semantics("tarwin.context.any")
  borrowing func release() {
    gate.unlock()
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(LockClass.waitBucket.raw)
    #endif
  }
}

/// One slot owned by the scheduler for each thread. Its number stays valid
/// until all callbacks and timers have gone; do not reset it on thread reuse.
public struct AddressSleeper: ~Copyable {
  fileprivate let bucket = Atomic<Int>(-1)
  fileprivate var serial: UInt64 = 0
  fileprivate var key = WaitAddress(frame: 0, offset: 0)
  fileprivate var owner: UInt64 = 0
  fileprivate var objectMask: UInt32 = 0
  // Signal word at the publication that satisfied an object wait. It is
  // snapshot state, not a sample at the later thread-resumption time: a
  // concurrent clear must not erase the evidence that made the wait complete.
  fileprivate let objectWakeSignals = Atomic<UInt32>(0)
  fileprivate var width: UInt8 = 0
  fileprivate var prev = -1, next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One sleep of one thread slot in one table. A ticket of another table,
/// or of an earlier sleep of the same slot, is equal to no live ticket and
/// completes nothing.
public struct SleepTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
  // The table that issued the ticket: the address of its bucket storage.
  fileprivate let table: UInt
}

public enum WaitEnd: Equatable, Sendable { case woken, timeout, cancelled }
public enum ArmResult {
  case blocked(SleepTicket)
  case invalidArgument, badState, timeout, fault
}
public enum ObjectArmResult: Equatable {
  case blocked(SleepTicket)
  case ready(UInt32)
  case invalidArgument, badState, timeout, fault
}
public enum AddressChange: Equatable, Sendable {
  case block(SleepTicket, key: WaitAddress, owner: UInt64)
  case move(SleepTicket, from: WaitAddress, to: WaitAddress, oldOwner: UInt64, newOwner: UInt64)
  case ready(SleepTicket, from: WaitAddress, owner: UInt64, reason: WaitEnd)
}

/// Physical frame/offset wait queues. The two disjoint, initialized slabs must
/// outlive this table and all users and must be exclusively managed through it.
/// Disable preemption on every path. The unmasked forms require the caller to
/// prevent same-CPU interrupt re-entry; use the `Interrupts` forms where a
/// timeout, cancellation, wake or object publication can enter from interrupt
/// context. Those forms mask before taking bucket gates and restore the exact
/// token after releasing them. Tickets are local to this table. State-moving
/// forms accept a caller-shaped non-sleeping relaxation hint. It shapes only a
/// lost retry of a bucket gate, including both ordered gates of one requeue;
/// it never represents the wait itself, deadline or cancellation policy, the
/// pinned-word or object samples, or scheduler blocking. Load only pinned
/// memory; change callbacks take/drop backing pins and mark scheduler states
/// (including donation) without sleeping, faulting or re-entering. Switch only
/// after return and only if the ticket remains blocked: a concurrent wake may
/// already win.
public struct AddressQueue: ~Copyable {
  private let buckets: PinnedSlab<AddressBucket>
  private let sleepers: PinnedSlab<AddressSleeper>
  private let pageBytes: UInt32
  // What this table's tickets carry: the address of its pinned buckets,
  // which no other table has.
  private let identity: UInt
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    buckets: UnsafeMutableBufferPointer<AddressBucket>,
    sleepers: UnsafeMutableBufferPointer<AddressSleeper>, pageBytes: UInt32
  ) {
    let identity = UInt(bitPattern: buckets.baseAddress)
    guard let buckets = unsafe PinnedSlab(buckets), let sleepers = unsafe PinnedSlab(sleepers),
      pageBytes == 4096 || pageBytes == 16384
    else {
      return nil
    }
    self.buckets = buckets
    self.sleepers = sleepers
    self.pageBytes = pageBytes
    self.identity = identity
  }

  /// Whether `ticket` was issued by this table.
  @_semantics("tarwin.context.any")
  public func issued(_ ticket: SleepTicket) -> Bool { ticket.table == identity }

  @_semantics("tarwin.context.any")
  private func bucket(_ key: WaitAddress) -> Int { Int(key.bucketHash() % UInt64(buckets.count)) }
  @_semantics("tarwin.context.any")
  private func append(_ i: Int, _ b: Int) {
    let prev = buckets[b].last
    sleepers[i].prev = prev
    sleepers[i].next = -1
    if prev == -1 { buckets[b].first = i } else { sleepers[prev].next = i }
    buckets[b].last = i
  }
  @_semantics("tarwin.context.any")
  private func unlink(_ i: Int, _ b: Int) {
    let prev = sleepers[i].prev
    let next = sleepers[i].next
    if prev == -1 { buckets[b].first = next } else { sleepers[prev].next = next }
    if next == -1 { buckets[b].last = prev } else { sleepers[next].prev = prev }
    sleepers[i].prev = -1
    sleepers[i].next = -1
  }

  @_semantics("tarwin.context.any")
  private func validArm(
    slot: Int, key: WaitAddress, width: UInt32, expected: UInt64, owner: UInt64
  ) -> Bool {
    sleepers.indices.contains(slot) && key.valid(pageBytes, width)
      && (width == 8 || expected <= UInt64(UInt32.max))
      && (width == 4 || owner == 0)
  }

  // Caller holds bucket `b`. The word and clock are sampled only inside that
  // critical section, so a publication either precedes the sample or observes
  // the appended waiter.
  @_semantics("tarwin.context.any")
  private func armLocked(
    slot: Int, key: WaitAddress, width: UInt32, expected: UInt64,
    deadline: UInt64, owner: UInt64, b: Int, load: () -> UInt64?,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard let word = load() else { return .fault }
    guard word == expected else { return .badState }
    if width == 4 && owner != 0 {
      guard WaitAddress.owner32(word) == owner else { return .invalidArgument }
    }
    guard deadline == .max || now() < deadline else { return .timeout }
    guard
      sleepers[slot].bucket.compareExchange(
        expected: -1, desired: b,
        ordering: .acquiringAndReleasing
      ).exchanged
    else { return .badState }
    guard sleepers[slot].serial != .max else {
      sleepers[slot].bucket.store(-1, ordering: .releasing)
      return .badState
    }
    sleepers[slot].serial += 1
    let ticket = SleepTicket(slot: slot, serial: sleepers[slot].serial, table: identity)
    sleepers[slot].key = key
    sleepers[slot].owner = owner
    sleepers[slot].objectMask = 0
    sleepers[slot].objectWakeSignals.store(0, ordering: .releasing)
    sleepers[slot].width = UInt8(width)
    append(slot, b)
    change(.block(ticket, key: key, owner: owner))
    return .blocked(ticket)
  }

  /// load and now are sampled after taking the key lock, never before. A
  /// nonzero owner is accepted only when it is exactly the owner encoded in
  /// the live 32-bit PI word; callers cannot forge another thread's boost.
  /// Use `armInterrupts` where interrupt context can enter this table.
  @_semantics("tarwin.context.any")
  public func arm(
    pause: () -> Void = {},
    slot: Int, key: WaitAddress, width: UInt32, expected: UInt64,
    deadline: UInt64, owner: UInt64 = 0, load: () -> UInt64?,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard validArm(slot: slot, key: key, width: width, expected: expected, owner: owner)
    else { return .invalidArgument }
    let b = bucket(key)
    buckets[b].acquire(pause: pause)
    defer { buckets[b].release() }
    return armLocked(
      slot: slot, key: key, width: width, expected: expected, deadline: deadline,
      owner: owner, b: b, load: load, now: now, change: change)
  }

  /// Interrupt-safe address-wait admission. Interrupts are masked before the
  /// bucket gate is taken and restored only after it is released; the pinned
  /// word load, deadline sample, insertion and scheduler block publication all
  /// remain inside that one critical section because they form the atomic wait
  /// edge. The closures must remain bounded, non-sleeping and non-locking.
  @_semantics("tarwin.context.any")
  public func armInterrupts(
    pause: () -> Void = {},
    slot: Int, key: WaitAddress, width: UInt32, expected: UInt64,
    deadline: UInt64, owner: UInt64 = 0,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    load: () -> UInt64?, now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard validArm(slot: slot, key: key, width: width, expected: expected, owner: owner)
    else { return .invalidArgument }
    let b = bucket(key)
    let token = mask()
    buckets[b].acquire(pause: pause)
    defer {
      buckets[b].release()
      restore(token)
    }
    return armLocked(
      slot: slot, key: key, width: width, expected: expected, deadline: deadline,
      owner: owner, b: b, load: load, now: now, change: change)
  }

  // Caller holds the private sleeper key's bucket. Sleep insertion has the
  // same atomic clock edge as address waiting even though no address wake can
  // satisfy it.
  @_semantics("tarwin.context.any")
  private func armSleepLocked(
    slot: Int, key: WaitAddress, deadline: UInt64, b: Int,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard deadline == .max || now() < deadline else { return .timeout }
    guard
      sleepers[slot].bucket.compareExchange(
        expected: -1, desired: b,
        ordering: .acquiringAndReleasing
      ).exchanged
    else { return .badState }
    guard sleepers[slot].serial != .max else {
      sleepers[slot].bucket.store(-1, ordering: .releasing)
      return .badState
    }
    sleepers[slot].serial += 1
    let ticket = SleepTicket(slot: slot, serial: sleepers[slot].serial, table: identity)
    sleepers[slot].key = key
    sleepers[slot].owner = 0
    sleepers[slot].objectMask = 0
    sleepers[slot].objectWakeSignals.store(0, ordering: .releasing)
    sleepers[slot].width = 8
    append(slot, b)
    change(.block(ticket, key: key, owner: 0))
    return .blocked(ticket)
  }

  /// Put thread `slot` to sleep until `deadline` with nothing to wake it: it
  /// ends by `finish`, as a timeout when its timer fires or as a
  /// cancellation. The sleeper is queued under a key of its own that is no
  /// word's (its offset is odd, which `wake`, `requeue` and `arm` refuse), so
  /// sleepers share no chain with each other or with a wait word and no
  /// wake by address reaches them. `now` is sampled under the key lock. Use
  /// `armSleepInterrupts` where interrupt context can enter this table.
  @_semantics("tarwin.context.any")
  public func armSleep(
    pause: () -> Void = {},
    slot: Int, deadline: UInt64, now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard sleepers.indices.contains(slot) else { return .invalidArgument }
    let key = WaitAddress(frame: UInt64(slot), offset: 1)
    let b = bucket(key)
    buckets[b].acquire(pause: pause)
    defer { buckets[b].release() }
    return armSleepLocked(
      slot: slot, key: key, deadline: deadline, b: b, now: now, change: change)
  }

  /// Interrupt-safe sleep admission. The mask covers the deadline sample,
  /// private-key insertion and scheduler block publication exactly as it
  /// covers the bucket gate itself. `finishInterrupts` is the matching
  /// completion form for a timer or cancellation running in interrupt context.
  @_semantics("tarwin.context.any")
  public func armSleepInterrupts(
    pause: () -> Void = {},
    slot: Int, deadline: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ArmResult {
    guard sleepers.indices.contains(slot) else { return .invalidArgument }
    let key = WaitAddress(frame: UInt64(slot), offset: 1)
    let b = bucket(key)
    let token = mask()
    buckets[b].acquire(pause: pause)
    defer {
      buckets[b].release()
      restore(token)
    }
    return armSleepLocked(
      slot: slot, key: key, deadline: deadline, b: b, now: now, change: change)
  }

  // Caller holds bucket `b`. Both object-word samples are part of the
  // insertion edge: the second sample rechecks a publication that could have
  // preceded queue insertion while no scheduler block had yet been committed.
  @_semantics("tarwin.context.any")
  private func armObjectLocked(
    slot: Int, key: WaitAddress, objectMask: UInt32,
    deadline: UInt64, b: Int, load: () -> UInt64?,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ObjectArmResult {
    guard let word = load() else { return .fault }
    let signals = UInt32(truncatingIfNeeded: word)
    if signals & objectMask != 0 { return .ready(signals) }
    guard deadline == .max || now() < deadline else { return .timeout }
    guard
      sleepers[slot].bucket.compareExchange(
        expected: -1, desired: b,
        ordering: .acquiringAndReleasing
      ).exchanged
    else { return .badState }
    guard sleepers[slot].serial != .max else {
      sleepers[slot].bucket.store(-1, ordering: .releasing)
      return .badState
    }
    sleepers[slot].serial += 1
    let ticket = SleepTicket(slot: slot, serial: sleepers[slot].serial, table: identity)
    sleepers[slot].key = key
    sleepers[slot].owner = 0
    sleepers[slot].objectMask = objectMask
    sleepers[slot].objectWakeSignals.store(0, ordering: .releasing)
    sleepers[slot].width = 4
    append(slot, b)
    // Close the publication race after enqueueing, while the bucket lock still
    // serializes against wakeObject. If the first sample was stale and the
    // matching publication already passed this queue, the second sample must
    // complete the wait locally; otherwise a wake after this point observes
    // the appended waiter. Retraction is private because no block event has
    // been committed to the scheduler yet.
    guard let republished = load() else {
      retractUnpublished(slot, b)
      return .fault
    }
    let republishedSignals = UInt32(truncatingIfNeeded: republished)
    if republishedSignals & objectMask != 0 {
      retractUnpublished(slot, b)
      return .ready(republishedSignals)
    }
    change(.block(ticket, key: key, owner: 0))
    return .blocked(ticket)
  }

  /// Arm a level-triggered synchronous object wait. Unlike Sync.wait there is
  /// no expected word to match: any signal change is valid queueing behavior.
  /// If a matching bit is already asserted when the bucket lock is taken, the
  /// wait completes immediately rather than failing as a stale snapshot. Use
  /// `armObjectInterrupts` where interrupt context can enter this table.
  @_semantics("tarwin.context.any")
  public func armObject(
    pause: () -> Void = {},
    slot: Int, key: WaitAddress, objectMask: UInt32,
    deadline: UInt64, load: () -> UInt64?,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ObjectArmResult {
    guard sleepers.indices.contains(slot), key.valid(pageBytes, 4), objectMask != 0
    else { return .invalidArgument }
    let b = bucket(key)
    buckets[b].acquire(pause: pause)
    defer { buckets[b].release() }
    return armObjectLocked(
      slot: slot, key: key, objectMask: objectMask, deadline: deadline, b: b,
      load: load, now: now, change: change)
  }

  /// Interrupt-safe object-wait admission. The mask covers both level samples,
  /// insertion or private retraction, the deadline sample and the block commit.
  /// Moving the second sample outside the mask would reopen the exact lost-
  /// publication race the two-phase edge exists to close.
  @_semantics("tarwin.context.any")
  public func armObjectInterrupts(
    pause: () -> Void = {},
    slot: Int, key: WaitAddress, objectMask: UInt32,
    deadline: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64, change: (AddressChange) -> Void
  ) -> ObjectArmResult {
    guard sleepers.indices.contains(slot), key.valid(pageBytes, 4), objectMask != 0
    else { return .invalidArgument }
    let b = bucket(key)
    let token = mask()
    buckets[b].acquire(pause: pause)
    defer {
      buckets[b].release()
      restore(token)
    }
    return armObjectLocked(
      slot: slot, key: key, objectMask: objectMask, deadline: deadline, b: b,
      load: load, now: now, change: change)
  }

  /// Remove a waiter that was appended but whose scheduler block event was
  /// never committed. This is not a ready/timeout/cancel completion and must
  /// not synthesize one.
  @_semantics("tarwin.context.any")
  private func retractUnpublished(_ slot: Int, _ b: Int) {
    unlink(slot, b)
    sleepers[slot].objectMask = 0
    sleepers[slot].width = 0
    sleepers[slot].bucket.store(-1, ordering: .releasing)
  }

  @_semantics("tarwin.context.any")
  private func ready(_ slot: Int, _ b: Int, _ reason: WaitEnd, _ change: (AddressChange) -> Void) {
    let ticket = SleepTicket(slot: slot, serial: sleepers[slot].serial, table: identity)
    unlink(slot, b)
    change(.ready(ticket, from: sleepers[slot].key, owner: sleepers[slot].owner, reason: reason))
    if reason != .woken { sleepers[slot].objectWakeSignals.store(0, ordering: .releasing) }
    sleepers[slot].objectMask = 0
    sleepers[slot].width = 0
    sleepers[slot].bucket.store(-1, ordering: .releasing)
  }

  /// Signal word frozen when `wakeObject` satisfied this exact ticket. A nil
  /// result means the ticket is stale or did not complete through object-signal
  /// publication; callers must not substitute a later, racier object sample.
  @_semantics("tarwin.context.any")
  public func objectWakeSnapshot(_ ticket: SleepTicket) -> UInt32? {
    guard ticket.table == identity, sleepers.indices.contains(ticket.slot) else { return nil }
    let snapshot = sleepers[ticket.slot].objectWakeSignals.load(ordering: .acquiring)
    guard sleepers[ticket.slot].serial == ticket.serial, snapshot != 0 else { return nil }
    return snapshot
  }

  // Caller holds bucket `b` and has proved the ticket's slot is still in it.
  // The serial check is the exactly-once edge shared by timeout and cancel.
  @_semantics("tarwin.context.any")
  private func finishLocked(
    _ ticket: SleepTicket, _ b: Int, reason: WaitEnd, change: (AddressChange) -> Void
  ) -> Bool {
    guard sleepers[ticket.slot].serial == ticket.serial else { return false }
    ready(ticket.slot, b, reason, change)
    return true
  }

  /// A stale timeout can neither remove a successor nor lose a requeued waiter,
  /// and a ticket of another table completes nothing here. Use
  /// `finishInterrupts` for a timer or cancellation running in interrupt
  /// context.
  @_semantics("tarwin.context.any")
  public func finish(
    pause: () -> Void = {},
    _ ticket: SleepTicket, reason: WaitEnd, change: (AddressChange) -> Void
  ) -> Bool
  {
    guard ticket.table == identity, sleepers.indices.contains(ticket.slot) else { return false }
    while true {
      let b = sleepers[ticket.slot].bucket.load(ordering: .acquiring)
      if b == -1 { return false }
      buckets[b].acquire(pause: pause)
      if sleepers[ticket.slot].bucket.load(ordering: .acquiring) != b {
        buckets[b].release()
        continue
      }
      defer { buckets[b].release() }
      return finishLocked(ticket, b, reason: reason, change: change)
    }
  }

  /// Interrupt-safe timeout or cancellation. Each retry masks before taking
  /// the bucket the ticket currently names and restores that exact token after
  /// releasing it, including when a concurrent requeue makes the retry move to
  /// another bucket. The serial check and ready publication remain inside the
  /// same masked critical section, preserving the exactly-once completion edge
  /// against a same-CPU interrupt wake.
  @_semantics("tarwin.context.any")
  public func finishInterrupts(
    pause: () -> Void = {},
    _ ticket: SleepTicket, reason: WaitEnd,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    change: (AddressChange) -> Void
  ) -> Bool {
    guard ticket.table == identity, sleepers.indices.contains(ticket.slot) else { return false }
    while true {
      let b = sleepers[ticket.slot].bucket.load(ordering: .acquiring)
      if b == -1 { return false }
      let token = mask()
      buckets[b].acquire(pause: pause)
      if sleepers[ticket.slot].bucket.load(ordering: .acquiring) != b {
        buckets[b].release()
        restore(token)
        continue
      }
      defer {
        buckets[b].release()
        restore(token)
      }
      return finishLocked(ticket, b, reason: reason, change: change)
    }
  }

  /// Exact upfront validation of the key every physical-address wake and
  /// object-signal publication performs. Wake keys are always validated at
  /// the 32-bit width because `Sync.wake` takes only an address, so a
  /// composition that must know whether publication can be refused before
  /// committing unrelated work can ask exactly the question the publication
  /// edge will ask, without entering a bucket gate or mutating queue state.
  @_semantics("tarwin.context.any")
  public func validWakeKey(_ key: WaitAddress) -> Bool {
    key.valid(pageBytes, 4)
  }

  /// Exact validation of the static key shape every requeue publication
  /// performs. `Sync.requeue` itself has only 32-bit key validity: both
  /// addresses must be naturally aligned for that width and distinct. Whether
  /// a live exact FIFO move selection also satisfies the target's 64-bit
  /// width constraint is intentionally not part of this predicate; answering
  /// that requires the ordered bucket gates and the queue state at the
  /// publication edge.
  @_semantics("tarwin.context.any")
  public func validRequeueKeys(from: WaitAddress, to: WaitAddress) -> Bool {
    from.valid(pageBytes, 4) && to.valid(pageBytes, 4) && !from.same(to)
  }

  @_semantics("tarwin.context.any")
  public func wake(
    pause: () -> Void = {},
    _ key: WaitAddress, count: UInt32, change: (AddressChange) -> Void
  ) -> UInt32? {
    guard key.valid(pageBytes, 4) else { return nil }
    let b = bucket(key)
    buckets[b].acquire(pause: pause)
    defer { buckets[b].release() }
    return wakeLocked(key, b, count, change)
  }

  /// Interrupt-safe physical-address wake publication. FIFO removal and every
  /// ready publication stay inside one masked bucket critical section, so an
  /// interrupt publisher cannot spin on a gate already held by the interrupted
  /// lower-priority waiter or completion path on the same CPU.
  @_semantics("tarwin.context.any")
  public func wakeInterrupts(
    pause: () -> Void = {},
    _ key: WaitAddress, count: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    change: (AddressChange) -> Void
  ) -> UInt32? {
    guard key.valid(pageBytes, 4) else { return nil }
    let b = bucket(key)
    let token = mask()
    buckets[b].acquire(pause: pause)
    defer {
      buckets[b].release()
      restore(token)
    }
    return wakeLocked(key, b, count, change)
  }

  // Caller holds bucket `b`. Matching object waiters complete in arming order
  // and carry this publication's complete signal word as their snapshot.
  @_semantics("tarwin.context.any")
  private func wakeObjectLocked(
    _ key: WaitAddress, _ b: Int, signals: UInt32, change: (AddressChange) -> Void
  ) -> UInt32 {
    var i = buckets[b].first
    var woken: UInt32 = 0
    while i >= 0 {
      let next = sleepers[i].next
      if sleepers[i].key.same(key), sleepers[i].objectMask & signals != 0 {
        sleepers[i].objectWakeSignals.store(signals, ordering: .releasing)
        ready(i, b, .woken, change)
        woken += 1
      }
      i = next
    }
    return woken
  }

  /// Wake every synchronous object waiter whose armed mask intersects the
  /// object's new signal word. Object waits are level-triggered and do not
  /// share Sync.wait's permission to complete spuriously, so a change in an
  /// unrelated signal bit must leave their tickets queued. Iteration follows
  /// the bucket's FIFO list, which is the objects' arming order. Use
  /// `wakeObjectInterrupts` where signal publication can run in interrupt
  /// context.
  @_semantics("tarwin.context.any")
  public func wakeObject(
    pause: () -> Void = {},
    _ key: WaitAddress, signals: UInt32, change: (AddressChange) -> Void
  ) -> UInt32? {
    guard key.valid(pageBytes, 4) else { return nil }
    let b = bucket(key)
    buckets[b].acquire(pause: pause)
    defer { buckets[b].release() }
    return wakeObjectLocked(key, b, signals: signals, change: change)
  }

  /// Interrupt-safe object-signal publication. The complete signal word is
  /// frozen into each matching ticket inside the same masked critical section
  /// that removes it in FIFO order; unrelated bits leave level-triggered
  /// waiters queued exactly as in the unmasked form.
  @_semantics("tarwin.context.any")
  public func wakeObjectInterrupts(
    pause: () -> Void = {},
    _ key: WaitAddress, signals: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    change: (AddressChange) -> Void
  ) -> UInt32? {
    guard key.valid(pageBytes, 4) else { return nil }
    let b = bucket(key)
    let token = mask()
    buckets[b].acquire(pause: pause)
    defer {
      buckets[b].release()
      restore(token)
    }
    return wakeObjectLocked(key, b, signals: signals, change: change)
  }

  @_semantics("tarwin.context.any")
  private func wakeLocked(
    _ key: WaitAddress, _ b: Int, _ limit: UInt32, _ change: (AddressChange) -> Void
  ) -> UInt32 {
    var i = buckets[b].first
    var n: UInt32 = 0
    while i >= 0 && n < limit {
      let next = sleepers[i].next
      // Object waits share this table for scheduling but are a distinct key
      // space: a physical-address wake must never consume one merely because
      // a koid numerically collides with a physical frame number.
      if sleepers[i].key.same(key), sleepers[i].objectMask == 0 {
        ready(i, b, .woken, change)
        n += 1
      }
      i = next
    }
    return n
  }

  // Caller holds the source and target bucket gates in increasing bucket
  // order. Validate the exact FIFO move selection before the first wake so an
  // incompatible wide target remains atomic failure rather than partial work.
  @_semantics("tarwin.context.any")
  private func requeueLocked(
    from: WaitAddress, wake: UInt32, to: WaitAddress, move: UInt32,
    a: Int, b: Int,
    newOwner: () -> UInt64, change: (AddressChange) -> Void
  ) -> (woken: UInt32, moved: UInt32)? {
    // Sync.requeue has no width argument. A 64-bit waiter can share an
    // aligned source word with 32-bit waiters, but it may move only to a
    // naturally aligned 64-bit target. Validate exactly the waiters the FIFO
    // operation would move: width is irrelevant to waiters consumed by
    // wakeCount and to waiters beyond requeueCount. Detect incompatibility
    // before waking anyone, so a failed requeue is atomic.
    var scan = buckets[a].first
    var wakePreview: UInt32 = 0
    var movePreview: UInt32 = 0
    while scan >= 0, movePreview < move {
      if sleepers[scan].key.same(from), sleepers[scan].objectMask == 0 {
        if wakePreview < wake {
          wakePreview += 1
        } else {
          if sleepers[scan].width == 8, !to.valid(pageBytes, 8) { return nil }
          movePreview += 1
        }
      }
      scan = sleepers[scan].next
    }
    let woken = wakeLocked(from, a, wake, change)
    var i = buckets[a].first
    var moved: UInt32 = 0
    var resolvedOwner: UInt64?
    let last = buckets[a].last
    while i >= 0 && moved < move {
      let next = sleepers[i].next
      if sleepers[i].key.same(from), sleepers[i].objectMask == 0 {
        let old = sleepers[i].owner
        // Priority inheritance through owner identifiers is defined only for
        // the 32-bit PI word. Requeueing must not manufacture a donation for
        // a 64-bit waiter, whose arm path requires owner zero.
        let owner: UInt64
        if sleepers[i].width == 4 {
          owner = resolvedOwner ?? newOwner()
          resolvedOwner = owner
        } else {
          owner = 0
        }
        unlink(i, a)
        append(i, b)
        sleepers[i].key = to
        sleepers[i].owner = owner
        sleepers[i].bucket.store(b, ordering: .releasing)
        change(
          .move(
            SleepTicket(slot: i, serial: sleepers[i].serial, table: identity), from: from, to: to, oldOwner: old,
            newOwner: owner))
        moved += 1
      }
      if i == last { break }
      i = next
    }
    return (woken, moved)
  }

  /// Source and target are keys, not word reads. Acquire distinct locks in
  /// bucket order even for opposing requeues. Preserve FIFO at the target.
  /// `newOwner` is sampled lazily with both bucket locks held: it is the PI
  /// owner at the queueing decision, never a word value read before locking.
  /// Use `requeueInterrupts` where interrupt context can enter either bucket.
  @_semantics("tarwin.context.any")
  public func requeue(
    pause: () -> Void = {},
    from: WaitAddress, wake: UInt32, to: WaitAddress, move: UInt32,
    newOwner: () -> UInt64 = { 0 }, change: (AddressChange) -> Void
  ) -> (woken: UInt32, moved: UInt32)? {
    guard validRequeueKeys(from: from, to: to) else { return nil }
    let a = bucket(from)
    let b = bucket(to)
    let lo = min(a, b)
    let hi = max(a, b)
    buckets[lo].acquire(pause: pause)
    if hi != lo { buckets[hi].acquire(second: true, pause: pause) }
    defer {
      if hi != lo { buckets[hi].release() }
      buckets[lo].release()
    }
    return requeueLocked(
      from: from, wake: wake, to: to, move: move, a: a, b: b,
      newOwner: newOwner, change: change)
  }

  /// Interrupt-safe requeue. One mask covers the ordered acquisition of both
  /// bucket gates, the exact FIFO width preflight, every wake/move publication
  /// and the unlock sequence; the caller's exact token is restored only after
  /// both gates have been released. Keeping one mask across the pair avoids
  /// the intermediate window in which an interrupt could re-enter the target
  /// or source bucket while the opposing bucket remains held.
  @_semantics("tarwin.context.any")
  public func requeueInterrupts(
    pause: () -> Void = {},
    from: WaitAddress, wake: UInt32, to: WaitAddress, move: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    newOwner: () -> UInt64 = { 0 }, change: (AddressChange) -> Void
  ) -> (woken: UInt32, moved: UInt32)? {
    guard validRequeueKeys(from: from, to: to) else { return nil }
    let a = bucket(from)
    let b = bucket(to)
    let lo = min(a, b)
    let hi = max(a, b)
    let token = mask()
    buckets[lo].acquire(pause: pause)
    if hi != lo { buckets[hi].acquire(second: true, pause: pause) }
    defer {
      if hi != lo { buckets[hi].release() }
      buckets[lo].release()
      restore(token)
    }
    return requeueLocked(
      from: from, wake: wake, to: to, move: move, a: a, b: b,
      newOwner: newOwner, change: change)
  }
}
