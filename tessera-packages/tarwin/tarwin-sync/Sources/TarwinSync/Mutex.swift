import Synchronization

public struct MutexWaiter {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var next = -1
  fileprivate var previous = -1
  /// Position of this waiter in the intrusive maximum-precedence heap.
  fileprivate var heapIndex = -1
  /// The waiter slot at the heap position numbered by this entry's own index.
  /// The waiter array therefore carries both nodes and heap storage without an
  /// allocation or a second fixed array at the composition boundary.
  fileprivate var heapSlot = -1
  #if TARWIN_LOCK_ORDER
    /// Lock-order context in which this thread's acquisition was recorded.
    /// It remains there while the thread sleeps: ownership may be handed to
    /// it, and an ungranted cancellation must remove the acquisition from
    /// exactly this stack even when another thread drives the cancellation.
    fileprivate var orderContext = -1
  #endif
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct MutexQueueState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  fileprivate var heapCount = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct MutexTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public struct MutexDonation: Equatable, Sendable {
  public let owner: UInt64
  public let context: UInt64
  public let precedence: UInt32
}

public enum MutexAcquireResult: Equatable {
  case acquired
  case queued(MutexTicket, donation: MutexDonation?)
  case full
  case invalid
}

public struct MutexHandoff: Equatable, Sendable {
  public let thread: UInt64
  public let context: UInt64
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32
}

public enum MutexUnlockResult: Equatable {
  case unlocked
  case handedOff(MutexHandoff)
  case invalid
}

/// Sleeping mutex with a bounded adaptive-spin fast path, FIFO waiter handoff
/// and priority/context inheritance. The queue is fixed scheduler storage. A
/// successful handoff transfers ownership before the wake is reported, so no
/// race can relock the mutex ahead of the awakened owner. Thread identifiers
/// are nonzero scheduler identifiers and must fit in 32 bits.
public struct KernelMutex: ~Copyable {
  private let ownerWord = Atomic<UInt64>(0)
  private let ownerBaseContext = Atomic<UInt64>(0)
  private let ownerBasePrecedence = Atomic<UInt32>(0)
  private let inheritedContext = Atomic<UInt64>(0)
  private let inheritedPrecedence = Atomic<UInt32>(0)
  private let gate = KernelSpinLock(class: .mutexState)
  private let waiters: PinnedSlab<MutexWaiter>
  private let queue: PinnedCell<MutexQueueState>
  #if TARWIN_LOCK_ORDER
    private let lockClass: UInt16
  #endif

  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    waiters: UnsafeMutableBufferPointer<MutexWaiter>,
    state: UnsafeMutablePointer<MutexQueueState>,
    class lockClass: LockClass = .none
  ) {
    guard let waiters = unsafe PinnedSlab(waiters) else { return nil }
    let state = unsafe PinnedCell(state)
    state.pointee = MutexQueueState()
    state.pointee.freeHead = 0
    for i in waiters.indices {
      waiters[i] = MutexWaiter()
      waiters[i].next = i + 1 == waiters.count ? -1 : i + 1
    }
    self.waiters = waiters
    self.queue = state
    #if TARWIN_LOCK_ORDER
      self.lockClass = lockClass.raw
    #endif
  }

  @_semantics("tarwin.context.any")
  public static func adaptiveSpinLimit(ownerRunning: Bool) -> Int {
    ownerRunning ? 64 : 0
  }

  /// Bit one marks an ownership transition whose base and inherited
  /// scheduling state is not yet complete. Bit zero is the existing owned
  /// bit; thread identifiers live above bit 31, so no flag aliases one.
  private static let publishing: UInt64 = 2

  @_semantics("tarwin.context.any")
  private static func word(_ thread: UInt64, publishing: Bool = false) -> UInt64 {
    1 | (thread << 32) | (publishing ? Self.publishing : 0)
  }

  @_semantics("tarwin.context.any")
  private func owner() -> UInt64 {
    ownerWord.load(ordering: .acquiring) >> 32
  }

  /// Ownership transitions are tiny and never wait on this queue's gate:
  /// acquisition completes before `lock` returns, while unlock holds the gate.
  /// A slow-path waiter or scheduler snapshot therefore finishes the short
  /// bounded spin rather than reading a half-published owner.
  @_semantics("tarwin.context.any")
  private func waitForPublication() {
    while ownerWord.load(ordering: .acquiring) & Self.publishing != 0 {}
  }

  @_semantics("tarwin.context.any")
  private func tryAcquire(thread: UInt64, context: UInt64, precedence: UInt32) -> Bool {
    guard ownerWord.compareExchange(
      expected: 0, desired: Self.word(thread, publishing: true),
      ordering: .acquiringAndReleasing
    ).exchanged else { return false }
    ownerBaseContext.store(context, ordering: .releasing)
    ownerBasePrecedence.store(precedence, ordering: .releasing)
    inheritedContext.store(context, ordering: .releasing)
    inheritedPrecedence.store(precedence, ordering: .releasing)
    ownerWord.store(Self.word(thread), ordering: .releasing)
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool
  ) -> MutexAcquireResult {
    guard thread != 0, thread <= UInt64(UInt32.max), context != 0 else { return .invalid }
    if owner() == thread { return .invalid }
    #if TARWIN_LOCK_ORDER
      // A sleeping wait is an ordering edge too: the opposite order in
      // another thread would be a deadlock even though this thread has not
      // been handed ownership yet. The acquisition therefore enters the
      // validator before the adaptive spin, stays in the sleeping thread's
      // held stack while it is queued, and is removed by cancellation only
      // after the queue gate proves no handoff happened.
      let orderContext = LockOrderDebug.acquire(lockClass)
      var releaseAcquisition = true
    #endif
    // Ownership and inherited scheduling state are one linearizable state.
    // Spin while the lock is occupied, but serialize the acquisition attempt
    // with unlock, handoff and cancellation: a lock-word CAS alone cannot
    // carry the owner's context pair, and a half-published inheritance state
    // is a correctness bug rather than a performance optimization.
    var spins = Self.adaptiveSpinLimit(ownerRunning: ownerRunning)
    while ownerWord.load(ordering: .acquiring) != 0, spins != 0 {
      spins -= 1
    }

    gate.lock()
    defer {
      gate.unlock()
      #if TARWIN_LOCK_ORDER
        if releaseAcquisition { LockOrderDebug.release(lockClass, context: orderContext) }
      #endif
    }
    waitForPublication()
    if owner() == thread { return .invalid }
    if tryAcquire(thread: thread, context: context, precedence: precedence) {
      #if TARWIN_LOCK_ORDER
        releaseAcquisition = false
      #endif
      return .acquired
    }
    // A thread that receives .queued is owned by the scheduler until wake,
    // timeout or cancellation, so it cannot synchronously queue here again.
    // Policing that contract by scanning every waiter would make admission
    // capacity-dependent on the lock hot path.
    guard let slot = takeFreeSlot(), waiters[slot].serial != .max else { return .full }

    waiters[slot].serial += 1
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].queued = true
    #if TARWIN_LOCK_ORDER
      waiters[slot].orderContext = orderContext
      releaseAcquisition = false
    #endif
    append(slot)
    heapInsert(slot)

    var donation: MutexDonation?
    if precedence > inheritedPrecedence.load(ordering: .acquiring) {
      inheritedPrecedence.store(precedence, ordering: .releasing)
      inheritedContext.store(context, ordering: .releasing)
      donation = MutexDonation(owner: owner(), context: context, precedence: precedence)
    }
    return .queued(MutexTicket(slot: slot, serial: waiters[slot].serial), donation: donation)
  }

  @_semantics("tarwin.context.any")
  private func takeFreeSlot() -> Int? {
    let slot = queue.pointee.freeHead
    guard slot != -1 else { return nil }
    queue.pointee.freeHead = waiters[slot].next
    waiters[slot].next = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireSlot(_ slot: Int) {
    let serial = waiters[slot].serial
    // This entry may simultaneously carry heap-array position `slot`; that
    // storage belongs to the queue, not to the waiter being retired.
    let heapStorage = waiters[slot].heapSlot
    waiters[slot] = MutexWaiter()
    waiters[slot].serial = serial
    waiters[slot].heapSlot = heapStorage
    guard serial != .max else { return }
    waiters[slot].next = queue.pointee.freeHead
    queue.pointee.freeHead = slot
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let previous = queue.pointee.tail
    waiters[slot].previous = previous
    waiters[slot].next = -1
    if previous == -1 { queue.pointee.head = slot } else { waiters[previous].next = slot }
    queue.pointee.tail = slot
  }

  @_semantics("tarwin.context.any")
  private func heapHigher(_ first: Int, _ second: Int) -> Bool {
    waiters[first].precedence > waiters[second].precedence
  }

  @_semantics("tarwin.context.any")
  private func heapSwap(_ first: Int, _ second: Int) {
    let firstSlot = waiters[first].heapSlot
    let secondSlot = waiters[second].heapSlot
    waiters[first].heapSlot = secondSlot
    waiters[second].heapSlot = firstSlot
    waiters[firstSlot].heapIndex = second
    waiters[secondSlot].heapIndex = first
  }

  @_semantics("tarwin.context.any")
  private func heapSiftUp(_ position: Int) {
    var child = position
    while child > 0 {
      let parent = (child - 1) / 2
      guard heapHigher(waiters[child].heapSlot, waiters[parent].heapSlot) else { return }
      heapSwap(child, parent)
      child = parent
    }
  }

  @_semantics("tarwin.context.any")
  private func heapSiftDown(_ position: Int) {
    var parent = position
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      guard left < queue.pointee.heapCount else { return }
      var largest = parent
      if heapHigher(waiters[left].heapSlot, waiters[largest].heapSlot) { largest = left }
      if right < queue.pointee.heapCount,
        heapHigher(waiters[right].heapSlot, waiters[largest].heapSlot)
      {
        largest = right
      }
      guard largest != parent else { return }
      heapSwap(parent, largest)
      parent = largest
    }
  }

  @_semantics("tarwin.context.any")
  private func heapInsert(_ slot: Int) {
    let position = queue.pointee.heapCount
    queue.pointee.heapCount += 1
    waiters[position].heapSlot = slot
    waiters[slot].heapIndex = position
    heapSiftUp(position)
  }

  @_semantics("tarwin.context.any")
  private func heapRemove(_ slot: Int) {
    let position = waiters[slot].heapIndex
    guard position != -1 else { return }
    let lastPosition = queue.pointee.heapCount - 1
    let lastSlot = waiters[lastPosition].heapSlot
    queue.pointee.heapCount -= 1
    waiters[lastPosition].heapSlot = -1
    if position != lastPosition {
      waiters[position].heapSlot = lastSlot
      waiters[lastSlot].heapIndex = position
      if position > 0,
        heapHigher(lastSlot, waiters[(position - 1) / 2].heapSlot)
      {
        heapSiftUp(position)
      } else {
        heapSiftDown(position)
      }
    }
    waiters[slot].heapIndex = -1
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) -> (thread: UInt64, context: UInt64, precedence: UInt32, serial: UInt64)? {
    guard waiters.indices.contains(slot), waiters[slot].queued else { return nil }
    let previous = waiters[slot].previous
    let next = waiters[slot].next
    if previous == -1 { queue.pointee.head = next } else { waiters[previous].next = next }
    if next == -1 { queue.pointee.tail = previous } else { waiters[next].previous = previous }
    heapRemove(slot)
    let found = (
      waiters[slot].thread, waiters[slot].context, waiters[slot].precedence,
      waiters[slot].serial
    )
    retireSlot(slot)
    return found
  }

  @_semantics("tarwin.context.any")
  private func recomputeInheritedLocked() {
    var precedence = ownerBasePrecedence.load(ordering: .acquiring)
    var context = ownerBaseContext.load(ordering: .acquiring)
    if queue.pointee.heapCount != 0 {
      let highest = waiters[0].heapSlot
      if waiters[highest].precedence > precedence {
        precedence = waiters[highest].precedence
        context = waiters[highest].context
      }
    }
    inheritedPrecedence.store(precedence, ordering: .releasing)
    inheritedContext.store(context, ordering: .releasing)
  }

  /// Stale tickets fail without disturbing a later use of the same slot.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(_ ticket: MutexTicket) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    #if TARWIN_LOCK_ORDER
      let orderContext = waiters[ticket.slot].orderContext
    #endif
    guard unlink(ticket.slot) != nil else { return false }
    #if TARWIN_LOCK_ORDER
      // The queue gate has proved this waiter was not handed ownership, and
      // the sleeping thread cannot be using its validator stack. Remove the
      // acquisition before the cancellation can make that thread run again.
      LockOrderDebug.release(lockClass, context: orderContext)
    #endif
    recomputeInheritedLocked()
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock(thread: UInt64) -> MutexUnlockResult {
    gate.lock()
    defer { gate.unlock() }
    guard ownerWord.load(ordering: .acquiring) == Self.word(thread) else { return .invalid }
    if queue.pointee.head == -1 {
      ownerWord.store(Self.word(thread, publishing: true), ordering: .releasing)
      ownerBaseContext.store(0, ordering: .releasing)
      ownerBasePrecedence.store(0, ordering: .releasing)
      inheritedContext.store(0, ordering: .releasing)
      inheritedPrecedence.store(0, ordering: .releasing)
      ownerWord.store(0, ordering: .releasing)
      #if TARWIN_LOCK_ORDER
        LockOrderDebug.release(lockClass)
      #endif
      return .unlocked
    }
    let slot = queue.pointee.head
    guard let next = unlink(slot) else { return .invalid }
    ownerWord.store(Self.word(next.thread, publishing: true), ordering: .releasing)
    ownerBaseContext.store(next.context, ordering: .releasing)
    ownerBasePrecedence.store(next.precedence, ordering: .releasing)
    recomputeInheritedLocked()
    let handoff = MutexHandoff(
      thread: next.thread, context: next.context,
      inheritedContext: inheritedContext.load(ordering: .acquiring),
      inheritedPrecedence: inheritedPrecedence.load(ordering: .acquiring))
    ownerWord.store(Self.word(next.thread), ordering: .releasing)
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
    return .handedOff(handoff)
  }

  @_semantics("tarwin.context.any")
  public borrowing func currentOwner() -> UInt64 {
    owner()
  }

  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedContext() -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedContext.load(ordering: .acquiring)
  }

  /// Snapshot of the precedence currently inherited by the owner. Waiter
  /// cancellation recomputes this value before the scheduler applies it.
  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedPrecedence() -> UInt32 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedPrecedence.load(ordering: .acquiring)
  }
}
