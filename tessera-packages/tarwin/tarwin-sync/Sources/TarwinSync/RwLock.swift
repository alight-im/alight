public enum RwWaitKind: UInt8, Equatable, Sendable {
  case read = 1
  case write = 2
}

public struct RwWaiter {
  fileprivate var kind = RwWaitKind.read
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var inheritedPrecedence: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  /// Whether this writer-chain node is the read-to-write conversion of an
  /// active reader rather than a new exclusive acquisition. Exactly one such
  /// node may exist and it is kept at the writer head: it already owns a share,
  /// so putting newer or older writer admissions ahead of it would deadlock
  /// conversion while violating no writer's ownership because none has been
  /// handed the lock yet.
  fileprivate var upgrading = false
  // A waiter belongs to either the reader chain or the writer chain, never
  // both, so one intrusive link pair can serve the two kind-specific FIFOs.
  fileprivate var next = -1
  fileprivate var previous = -1
  /// Position of this waiter in the intrusive maximum-precedence heap.
  fileprivate var heapIndex = -1
  /// The waiter slot at the heap position numbered by this entry's own index,
  /// so the fixed array carries both nodes and heap storage without allocation.
  fileprivate var heapSlot = -1
  #if TARWIN_LOCK_ORDER
    /// Lock-order context in which this thread's acquisition was recorded
    /// while it queued. Cancellation uses it after proving no handoff happened.
    fileprivate var orderContext = -1
  #endif
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct RwTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public struct RwReader {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var inheritedContext: UInt64 = 0
  fileprivate var inheritedPrecedence: UInt32 = 0
  fileprivate var active = false
  fileprivate var nextFree = -1
  // Owner lookup is a treap in the active records themselves: thread ids are
  // search keys and mixed values are heap priorities. The active chain lets
  // inheritance publication visit owners without walking inactive capacity.
  fileprivate var activeNext = -1
  fileprivate var activePrevious = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  /// The exactly-once queued admission whose grant activated this reader.
  /// Immediate acquisitions and write downgrades have none because no wake is
  /// published for them. The record is fixed storage and is cleared with the
  /// rest of the owner record when the reader releases.
  fileprivate var wakeTicket: RwTicket?
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct RwLockState {
  fileprivate var writerThread: UInt64 = 0
  fileprivate var writerContext: UInt64 = 0
  fileprivate var writerPrecedence: UInt32 = 0
  fileprivate var writerInheritedContext: UInt64 = 0
  fileprivate var writerInheritedPrecedence: UInt32 = 0
  fileprivate var activeReaders = 0
  fileprivate var activeReaderHead = -1
  fileprivate var activeReaderTail = -1
  fileprivate var readerIndexRoot = -1
  fileprivate var readerFreeHead = -1
  fileprivate var waiterFreeHead = -1
  fileprivate var readHead = -1
  fileprivate var readTail = -1
  fileprivate var writeHead = -1
  fileprivate var writeTail = -1
  /// Active reader whose write conversion is queued, or zero. The reader
  /// remains an owner while queued; cancellation retracts only the conversion
  /// request, and successful conversion removes the reader and activates the
  /// writer in one state-gate edge.
  fileprivate var upgradeThread: UInt64 = 0
  fileprivate var waiterHeapCount = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct RwDonation: Equatable, Sendable {
  public let owner: UInt64
  public let context: UInt64
  public let precedence: UInt32
}

public enum RwAcquireResult: Equatable {
  case acquired
  case queued(RwTicket)
  case full
  case invalid
}

/// Result of a nonblocking reader-writer acquisition. `contended` covers
/// every semantic reason the acquisition would have had to queue: active
/// ownership, writer preference or another already queued reader. `full` is
/// possible only for a shared acquisition whose fast path is otherwise open
/// but whose fixed active-reader storage is exhausted; it is distinct because
/// waiting readers can make progress as owner slots are released.
public enum RwTryAcquireResult: Equatable, Sendable {
  case acquired
  case contended
  case full
  case invalid
}

/// Result of read-to-write conversion admission.
///
/// `.upgraded` means the caller was the sole active reader and became the
/// writer without an intervening unlocked edge. `.queued` means the caller
/// remains an active reader while its conversion waits for every other active
/// reader to release; its exact ticket is woken with write ownership after
/// that drainage. `.upgradeContended` means another reader already has a
/// conversion queued. Queueing a second conversion would deadlock because
/// both readers would remain owners while each waited for the other, so the
/// caller must instead release read ownership and use ordinary writer
/// admission. `.full` is fixed waiter-storage exhaustion and `.invalid` means
/// the caller is not an active reader (or repeated its own queued conversion).
public enum RwUpgradeResult: Equatable {
  case upgraded
  case queued(RwTicket)
  case upgradeContended
  case full
  case invalid
}

/// Result of a nonblocking read-to-write conversion attempt. The conversion
/// succeeds only while the caller is the sole active reader; otherwise it
/// leaves ownership and every queue untouched.
public enum RwTryUpgradeResult: Equatable, Sendable {
  case upgraded
  case contended
  case invalid
}

public struct RwWake: Equatable, Sendable {
  /// Exactly-once admission whose owner activation this wake completes.
  /// Scheduler matching is by this ticket, not merely by thread identity, so
  /// a handoff that loses a timeout race cannot be mistaken for a successor
  /// admission over the same fixed waiter slot.
  public let ticket: RwTicket
  public let kind: RwWaitKind
  public let thread: UInt64
  public let context: UInt64
  /// Scheduling context and precedence the newly activated owner inherited
  /// in the same serialized handoff. The scheduler applies these before
  /// publishing the wake's ready edge; they equal the owner's base state
  /// when no waiter donates higher precedence.
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32

  @_semantics("tarwin.context.any")
  public init(
    ticket: RwTicket, kind: RwWaitKind, thread: UInt64, context: UInt64,
    inheritedContext: UInt64, inheritedPrecedence: UInt32
  ) {
    self.ticket = ticket
    self.kind = kind
    self.thread = thread
    self.context = context
    self.inheritedContext = inheritedContext
    self.inheritedPrecedence = inheritedPrecedence
  }
}

public enum RwUnlockResult: Equatable {
  case unlocked
  case handedOff
  case invalid
}

/// Result of an atomic write-to-read downgrade.
///
/// `.downgraded` and `.downgradedWithGrants` both mean the calling thread
/// remained an owner without any intervening unlocked edge: it is now an
/// active reader. The second form means already queued readers were activated
/// in the same serialized edge because no writer was waiting. `.invalid`
/// means the caller was not the writer and no ownership state changed.
public enum RwDowngradeResult: Equatable, Sendable {
  case downgraded
  case downgradedWithGrants
  case invalid
}

/// Snapshot of one owner's base and inherited scheduling state. Cancellation
/// or timeout of a waiter changes the maximum donation; the scheduler uses
/// these snapshots to restore or replace inheritance without allocation.
public struct RwOwnerState: Equatable, Sendable {
  public let thread: UInt64
  public let context: UInt64
  public let basePrecedence: UInt32
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32
}

/// Sleeping reader-writer lock with writer preference. Once any writer is
/// queued, new readers queue behind it. Write ownership is handed to the
/// earliest writer; with no writers every queued reader that fits in the
/// reader-owner slots is made ready together. Waiter precedence is inherited
/// by the owners that block it. Ownership conversion is continuous in both
/// directions: a writer can downgrade to a reader without an unlocked edge,
/// and at most one reader can upgrade toward write ownership while retaining
/// its share; competing upgrades are refused because two retained reader
/// shares would otherwise wait on each other forever.
///
/// Acquisition is a thread-context operation, but timeout, cancellation and
/// ownership evidence can be interrupt-driven. Where interrupt context can
/// enter the same lock, use the `Interrupts` forms of every gate-protected
/// operation; the unmasked forms are for callers that already hold outer
/// interrupt exclusion.
///
/// Ownership waiting is represented by tickets and scheduler parking, not by
/// spinning inside this primitive. The optional `pause` on ownership-moving
/// operations is narrower: it is the caller's bounded architecture relaxation
/// hint for contention on the short internal state gate shared by admission,
/// release, conversion and cancellation. It therefore never runs on an
/// uncontended gate fast path and is not a sleeping-owner backoff or fairness
/// policy. In interrupt forms it runs inside the caller's mask and must be
/// non-sleeping, non-faulting, non-allocating fixed work.
public struct KernelRwLock: ~Copyable {
  private let gate = KernelSpinLock(class: .rwLockState)
  private let state: PinnedCell<RwLockState>
  private let readers: PinnedSlab<RwReader>
  private let waiters: PinnedSlab<RwWaiter>
  #if TARWIN_LOCK_ORDER
    private let lockClass: UInt16
  #endif

  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<RwLockState>,
    readers: UnsafeMutableBufferPointer<RwReader>,
    waiters: UnsafeMutableBufferPointer<RwWaiter>,
    class lockClass: LockClass = .none
  ) {
    guard let readers = unsafe PinnedSlab(readers), let waiters = unsafe PinnedSlab(waiters) else {
      return nil
    }
    let state = unsafe PinnedCell(state)
    state.pointee = RwLockState()
    state.pointee.readerFreeHead = 0
    state.pointee.waiterFreeHead = 0
    for i in readers.indices {
      readers[i] = RwReader()
      readers[i].nextFree = i + 1 == readers.count ? -1 : i + 1
    }
    for i in waiters.indices {
      waiters[i] = RwWaiter()
      waiters[i].next = i + 1 == waiters.count ? -1 : i + 1
    }
    self.state = state
    self.readers = readers
    self.waiters = waiters
    #if TARWIN_LOCK_ORDER
      self.lockClass = lockClass.raw
    #endif
  }

  @_semantics("tarwin.context.any")
  private func valid(thread: UInt64, context: UInt64) -> Bool {
    thread != 0 && context != 0
  }

  @_semantics("tarwin.context.any")
  private static func indexPriority(_ thread: UInt64) -> UInt64 {
    var h = thread &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  @_semantics("tarwin.context.any")
  private func readerIndex(_ thread: UInt64) -> Int? {
    var current = state.pointee.readerIndexRoot
    while current != -1 {
      if readers[current].thread == thread { return current }
      current = thread < readers[current].thread ? readers[current].indexLeft : readers[current].indexRight
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private func readerRotateUp(_ slot: Int) {
    let parent = readers[slot].indexParent
    guard parent != -1 else {
      state.pointee.readerIndexRoot = slot
      return
    }
    let grandparent = readers[parent].indexParent
    if readers[parent].indexLeft == slot {
      let middle = readers[slot].indexRight
      readers[slot].indexRight = parent
      readers[parent].indexLeft = middle
      if middle != -1 { readers[middle].indexParent = parent }
    } else {
      let middle = readers[slot].indexLeft
      readers[slot].indexLeft = parent
      readers[parent].indexRight = middle
      if middle != -1 { readers[middle].indexParent = parent }
    }
    readers[parent].indexParent = slot
    readers[slot].indexParent = grandparent
    if grandparent == -1 {
      state.pointee.readerIndexRoot = slot
    } else if readers[grandparent].indexLeft == parent {
      readers[grandparent].indexLeft = slot
    } else {
      readers[grandparent].indexRight = slot
    }
  }

  @_semantics("tarwin.context.any")
  private func readerIndexInsert(_ slot: Int, thread: UInt64) {
    readers[slot].indexLeft = -1
    readers[slot].indexRight = -1
    readers[slot].indexParent = -1
    readers[slot].indexPriority = Self.indexPriority(thread)
    if state.pointee.readerIndexRoot == -1 {
      state.pointee.readerIndexRoot = slot
      return
    }
    var current = state.pointee.readerIndexRoot
    while true {
      if thread < readers[current].thread {
        if readers[current].indexLeft == -1 {
          readers[current].indexLeft = slot
          readers[slot].indexParent = current
          break
        }
        current = readers[current].indexLeft
      } else {
        if readers[current].indexRight == -1 {
          readers[current].indexRight = slot
          readers[slot].indexParent = current
          break
        }
        current = readers[current].indexRight
      }
    }
    while readers[slot].indexParent != -1,
      readers[slot].indexPriority > readers[readers[slot].indexParent].indexPriority
    {
      readerRotateUp(slot)
    }
  }

  @_semantics("tarwin.context.any")
  private func readerIndexRemove(_ slot: Int) {
    while readers[slot].indexLeft != -1 || readers[slot].indexRight != -1 {
      let left = readers[slot].indexLeft
      let right = readers[slot].indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1 || readers[left].indexPriority >= readers[right].indexPriority {
        child = left
      } else {
        child = right
      }
      readerRotateUp(child)
    }
    let parent = readers[slot].indexParent
    if parent == -1 {
      state.pointee.readerIndexRoot = -1
    } else if readers[parent].indexLeft == slot {
      readers[parent].indexLeft = -1
    } else {
      readers[parent].indexRight = -1
    }
    readers[slot].indexParent = -1
  }

  @_semantics("tarwin.context.any")
  private func activateReader(
    _ slot: Int, thread: UInt64, context: UInt64, precedence: UInt32,
    inheritedContext: UInt64, inheritedPrecedence: UInt32,
    wakeTicket: RwTicket? = nil
  ) {
    readers[slot].thread = thread
    readers[slot].context = context
    readers[slot].precedence = precedence
    readers[slot].inheritedContext = inheritedContext
    readers[slot].inheritedPrecedence = inheritedPrecedence
    readers[slot].wakeTicket = wakeTicket
    readers[slot].active = true
    readerIndexInsert(slot, thread: thread)
    let tail = state.pointee.activeReaderTail
    readers[slot].activePrevious = tail
    readers[slot].activeNext = -1
    if tail == -1 { state.pointee.activeReaderHead = slot } else { readers[tail].activeNext = slot }
    state.pointee.activeReaderTail = slot
    state.pointee.activeReaders += 1
  }

  @_semantics("tarwin.context.any")
  private func deactivateReader(_ slot: Int) {
    readerIndexRemove(slot)
    let previous = readers[slot].activePrevious
    let next = readers[slot].activeNext
    if previous == -1 { state.pointee.activeReaderHead = next } else { readers[previous].activeNext = next }
    if next == -1 { state.pointee.activeReaderTail = previous } else { readers[next].activePrevious = previous }
    readers[slot] = RwReader()
    retireReaderSlot(slot)
    state.pointee.activeReaders -= 1
  }

  @_semantics("tarwin.context.any")
  private func writerQueued() -> Bool {
    state.pointee.writeHead != -1
  }

  @_semantics("tarwin.context.any")
  private func takeFreeWaiterSlot() -> Int? {
    let slot = state.pointee.waiterFreeHead
    guard slot != -1 else { return nil }
    state.pointee.waiterFreeHead = waiters[slot].next
    waiters[slot].next = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireWaiterSlot(_ slot: Int) {
    let serial = waiters[slot].serial
    // This entry may simultaneously carry heap-array position `slot`; that
    // storage belongs to the queue rather than to the waiter being retired.
    let heapStorage = waiters[slot].heapSlot
    waiters[slot] = RwWaiter()
    waiters[slot].serial = serial
    waiters[slot].heapSlot = heapStorage
    guard serial != .max else { return }
    waiters[slot].next = state.pointee.waiterFreeHead
    state.pointee.waiterFreeHead = slot
  }

  @_semantics("tarwin.context.any")
  private func takeFreeReaderSlot() -> Int? {
    let slot = state.pointee.readerFreeHead
    guard slot != -1 else { return nil }
    state.pointee.readerFreeHead = readers[slot].nextFree
    readers[slot].nextFree = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireReaderSlot(_ slot: Int) {
    readers[slot].nextFree = state.pointee.readerFreeHead
    state.pointee.readerFreeHead = slot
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
      guard left < state.pointee.waiterHeapCount else { return }
      var largest = parent
      if heapHigher(waiters[left].heapSlot, waiters[largest].heapSlot) { largest = left }
      if right < state.pointee.waiterHeapCount,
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
    let position = state.pointee.waiterHeapCount
    state.pointee.waiterHeapCount += 1
    waiters[position].heapSlot = slot
    waiters[slot].heapIndex = position
    heapSiftUp(position)
  }

  @_semantics("tarwin.context.any")
  private func heapRemove(_ slot: Int) {
    let position = waiters[slot].heapIndex
    guard position != -1 else { return }
    let lastPosition = state.pointee.waiterHeapCount - 1
    let lastSlot = waiters[lastPosition].heapSlot
    state.pointee.waiterHeapCount -= 1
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
  private func appendWaiter(_ slot: Int, kind: RwWaitKind) {
    switch kind {
    case .read:
      let previous = state.pointee.readTail
      waiters[slot].previous = previous
      waiters[slot].next = -1
      if previous == -1 { state.pointee.readHead = slot } else { waiters[previous].next = slot }
      state.pointee.readTail = slot
    case .write:
      let previous = state.pointee.writeTail
      waiters[slot].previous = previous
      waiters[slot].next = -1
      if previous == -1 { state.pointee.writeHead = slot } else { waiters[previous].next = slot }
      state.pointee.writeTail = slot
    }
  }

  /// Insert a conversion request ahead of every queued writer. This is not
  /// writer starvation: ownership is already held in shared form by the
  /// upgrading reader, while queued writers are only admissions. If they were
  /// allowed ahead of the conversion they would wait forever on that still
  /// active reader, so conversion must be the first writer-chain edge.
  @_semantics("tarwin.context.any")
  private func insertUpgradeWaiter(_ slot: Int) {
    let oldHead = state.pointee.writeHead
    waiters[slot].previous = -1
    waiters[slot].next = oldHead
    if oldHead == -1 {
      state.pointee.writeTail = slot
    } else {
      waiters[oldHead].previous = slot
    }
    state.pointee.writeHead = slot
  }

  @_semantics("tarwin.context.any")
  private func unlinkWaiter(
    _ slot: Int
  ) -> (ticket: RwTicket, thread: UInt64, context: UInt64, precedence: UInt32)? {
    guard waiters.indices.contains(slot), waiters[slot].queued else { return nil }
    let kind = waiters[slot].kind
    let previous = waiters[slot].previous
    let next = waiters[slot].next
    switch kind {
    case .read:
      if previous == -1 { state.pointee.readHead = next } else { waiters[previous].next = next }
      if next == -1 { state.pointee.readTail = previous } else { waiters[next].previous = previous }
    case .write:
      if previous == -1 { state.pointee.writeHead = next } else { waiters[previous].next = next }
      if next == -1 { state.pointee.writeTail = previous } else { waiters[next].previous = previous }
    }
    heapRemove(slot)
    let result = (
      RwTicket(slot: slot, serial: waiters[slot].serial),
      waiters[slot].thread, waiters[slot].context, waiters[slot].precedence
    )
    retireWaiterSlot(slot)
    return result
  }

  @_semantics("tarwin.context.any")
  private func enqueue(
    _ kind: RwWaitKind, thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwAcquireResult {
    // A thread that receives .queued is owned by the scheduler until wake,
    // timeout or cancellation, so it cannot synchronously queue here again.
    // Policing that contract by scanning every waiter would make admission
    // capacity-dependent on the lock hot path.
    guard let slot = takeFreeWaiterSlot() else { return .full }
    guard waiters[slot].serial != .max else { return .full }
    waiters[slot].serial += 1
    waiters[slot].kind = kind
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].inheritedPrecedence = precedence
    waiters[slot].queued = true
    appendWaiter(slot, kind: kind)
    heapInsert(slot)
    return .queued(RwTicket(slot: slot, serial: waiters[slot].serial))
  }

  /// Queue one active reader's conversion to write ownership. The caller's
  /// base scheduling state comes from its owner record, not from a second
  /// user-supplied copy: conversion cannot change the identity or base context
  /// of the ownership it converts. The reader stays active until drainage;
  /// cancellation removes only this writer-chain request.
  @_semantics("tarwin.context.any")
  private func enqueueUpgrade(
    readerSlot: Int, thread: UInt64
  ) -> RwUpgradeResult {
    guard let slot = takeFreeWaiterSlot() else { return .full }
    guard waiters[slot].serial != .max else { return .full }
    waiters[slot].serial += 1
    waiters[slot].kind = .write
    waiters[slot].thread = thread
    waiters[slot].context = readers[readerSlot].context
    waiters[slot].precedence = readers[readerSlot].precedence
    waiters[slot].inheritedPrecedence = readers[readerSlot].precedence
    waiters[slot].queued = true
    waiters[slot].upgrading = true
    insertUpgradeWaiter(slot)
    heapInsert(slot)
    state.pointee.upgradeThread = thread
    return .queued(RwTicket(slot: slot, serial: waiters[slot].serial))
  }

  @_semantics("tarwin.context.any")
  private func donateToOwners(
    precedence: UInt32, context: UInt64, excluding: UInt64 = 0,
    donate: (RwDonation) -> Void
  ) {
    if state.pointee.writerThread != 0 {
      if state.pointee.writerThread != excluding,
        precedence > state.pointee.writerInheritedPrecedence
      {
        state.pointee.writerInheritedContext = context
        state.pointee.writerInheritedPrecedence = precedence
        donate(RwDonation(owner: state.pointee.writerThread, context: context, precedence: precedence))
      }
      return
    }
    var current = state.pointee.activeReaderHead
    while current != -1 {
      let next = readers[current].activeNext
      if readers[current].thread != excluding,
        precedence > readers[current].inheritedPrecedence
      {
        readers[current].inheritedContext = context
        readers[current].inheritedPrecedence = precedence
        donate(RwDonation(owner: readers[current].thread, context: context, precedence: precedence))
      }
      current = next
    }
  }

  #if TARWIN_LOCK_ORDER
    @_semantics("tarwin.context.any")
    private static func keepsOrderAcquisition(_ result: RwAcquireResult) -> Bool {
      switch result {
      case .acquired, .queued: return true
      case .full, .invalid: return false
      }
    }
  #endif

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func readLockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32, orderContext: Int,
    donate: (RwDonation) -> Void
  ) -> RwAcquireResult {
    if state.pointee.writerThread == thread || readerIndex(thread) != nil { return .invalid }
    if state.pointee.writerThread == 0 && !writerQueued() && state.pointee.readHead == -1,
      let slot = takeFreeReaderSlot()
    {
      activateReader(
        slot, thread: thread, context: context, precedence: precedence,
        inheritedContext: context, inheritedPrecedence: precedence)
      return .acquired
    }
    let result = enqueue(.read, thread: thread, context: context, precedence: precedence)
    if case .queued(let ticket) = result {
      #if TARWIN_LOCK_ORDER
        waiters[ticket.slot].orderContext = orderContext
      #endif
      donateToOwners(precedence: precedence, context: context, donate: donate)
    }
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func writeLockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32, orderContext: Int,
    donate: (RwDonation) -> Void
  ) -> RwAcquireResult {
    if state.pointee.writerThread == thread || readerIndex(thread) != nil { return .invalid }
    if state.pointee.writerThread == 0 && state.pointee.activeReaders == 0 {
      state.pointee.writerThread = thread
      state.pointee.writerContext = context
      state.pointee.writerPrecedence = precedence
      state.pointee.writerInheritedContext = context
      state.pointee.writerInheritedPrecedence = precedence
      return .acquired
    }
    let result = enqueue(.write, thread: thread, context: context, precedence: precedence)
    if case .queued(let ticket) = result {
      #if TARWIN_LOCK_ORDER
        waiters[ticket.slot].orderContext = orderContext
      #endif
      donateToOwners(precedence: precedence, context: context, donate: donate)
    }
    return result
  }

  // Caller holds the gate. Shared try admission deliberately uses the same
  // fast-path predicate as `readLockCritical`: a writer queued behind active
  // readers, or readers already queued by owner-slot capacity, makes the
  // acquisition contended rather than letting a try overtake FIFO waiting.
  @_semantics("tarwin.context.any")
  private borrowing func tryReadLockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwTryAcquireResult {
    if state.pointee.writerThread == thread || readerIndex(thread) != nil { return .invalid }
    guard state.pointee.writerThread == 0, !writerQueued(), state.pointee.readHead == -1 else {
      return .contended
    }
    guard let slot = takeFreeReaderSlot() else { return .full }
    activateReader(
      slot, thread: thread, context: context, precedence: precedence,
      inheritedContext: context, inheritedPrecedence: precedence)
    return .acquired
  }

  // Caller holds the gate. Exclusive try admission is empty-lock ownership
  // exactly as the fast path of `writeLockCritical`, with no waiter storage
  // consumed on failure.
  @_semantics("tarwin.context.any")
  private borrowing func tryWriteLockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwTryAcquireResult {
    if state.pointee.writerThread == thread || readerIndex(thread) != nil { return .invalid }
    guard state.pointee.writerThread == 0, state.pointee.activeReaders == 0 else {
      return .contended
    }
    state.pointee.writerThread = thread
    state.pointee.writerContext = context
    state.pointee.writerPrecedence = precedence
    state.pointee.writerInheritedContext = context
    state.pointee.writerInheritedPrecedence = precedence
    return .acquired
  }

  /// Try shared acquisition without queueing. Success activates one fixed
  /// reader-owner record exactly as `readLock`'s fast path. Contention or
  /// writer preference leaves every queue untouched. In a debug lock-order
  /// image success is validated and recorded as held nesting order before the
  /// caller enters its critical section; a failed try records nothing.
  @_semantics("tarwin.context.any")
  public borrowing func tryReadLock(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwTryAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    gate.lock(pause: pause)
    let result = tryReadLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryReadLock`, masking only the state-gate
  /// critical section shared with any interrupted lower-priority context.
  @_semantics("tarwin.context.any")
  public borrowing func tryReadLockInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwTryAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryReadLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Try exclusive acquisition without queueing. Success publishes the
  /// writer and its base/inherited state exactly as `writeLock`'s empty-lock
  /// fast path; any active ownership is contention and consumes no waiter.
  @_semantics("tarwin.context.any")
  public borrowing func tryWriteLock(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwTryAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    gate.lock(pause: pause)
    let result = tryWriteLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryWriteLock`, masking only the state-gate
  /// critical section.
  @_semantics("tarwin.context.any")
  public borrowing func tryWriteLockInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwTryAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryWriteLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  public borrowing func readLock(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in }
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    var orderContext = -1
    #if TARWIN_LOCK_ORDER
      orderContext = LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    gate.lock(pause: pause)
    let result = readLockCritical(
      thread: thread, context: context, precedence: precedence,
      orderContext: orderContext, donate: donate)
    gate.unlock()
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  /// Interrupt-safe shared acquisition. The mask starts before the state
  /// gate and ends only after it is released; owner activation, waiter
  /// admission and donation publication keep `readLock`'s exact order inside
  /// the masked section.
  @_semantics("tarwin.context.any")
  public borrowing func readLockInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    var orderContext = -1
    #if TARWIN_LOCK_ORDER
      orderContext = LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = readLockCritical(
      thread: thread, context: context, precedence: precedence,
      orderContext: orderContext, donate: donate)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeLock(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in }
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    var orderContext = -1
    #if TARWIN_LOCK_ORDER
      orderContext = LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    gate.lock(pause: pause)
    let result = writeLockCritical(
      thread: thread, context: context, precedence: precedence,
      orderContext: orderContext, donate: donate)
    gate.unlock()
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  /// Interrupt-safe exclusive acquisition. Writer-preference admission and
  /// donation publication are exactly `writeLock`'s, inside one masked state
  /// gate critical section.
  @_semantics("tarwin.context.any")
  public borrowing func writeLockInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    var orderContext = -1
    #if TARWIN_LOCK_ORDER
      orderContext = LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = writeLockCritical(
      thread: thread, context: context, precedence: precedence,
      orderContext: orderContext, donate: donate)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  /// Convert this thread's active read ownership into write ownership.
  ///
  /// Conversion never passes through an unlocked state. If the caller is the
  /// sole active reader it becomes the writer inside the state gate. If other
  /// readers are active, the caller remains a reader and receives a writer
  /// conversion ticket; the ticket is granted only after every other reader
  /// releases. Because the caller still owns a share while waiting, only one
  /// conversion may be queued: a second one would be the classic two-reader
  /// upgrade deadlock. Another reader's attempt therefore fails as
  /// `.upgradeContended` and must instead release before ordinary writer
  /// admission.
  ///
  /// The conversion ticket is ordered ahead of queued writer admissions.
  /// Those admissions have no ownership yet, while putting any of them ahead
  /// of the conversion would deadlock it behind the converting reader itself.
  /// Writer preference still applies to new readers: once conversion is
  /// queued, later readers queue behind it.
  ///
  /// `donate` receives donation evidence for the other active readers when a
  /// conversion queues. `publishInheritance` runs inside the gate for an
  /// immediate conversion because no wake evidence exists on that path. In a
  /// debug lock-order image conversion is continuous ownership: it is neither
  /// a release nor a new acquisition edge.
  @_semantics("tarwin.context.any")
  public borrowing func upgradeRead(
    pause: () -> Void = {},
    thread: UInt64,
    donate: (RwDonation) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in }
  ) -> RwUpgradeResult {
    guard thread != 0 else { return .invalid }
    gate.lock(pause: pause)
    let result = upgradeReadCritical(
      thread: thread, donate: donate, publishInheritance: publishInheritance)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `upgradeRead`. Conversion admission, exact
  /// owner-donation evidence and any immediate inheritance publication occur
  /// inside the caller-supplied architecture mask around the state gate.
  @_semantics("tarwin.context.any")
  public borrowing func upgradeReadInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    donate: (RwDonation) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwUpgradeResult {
    guard thread != 0 else { return .invalid }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = upgradeReadCritical(
      thread: thread, donate: donate, publishInheritance: publishInheritance)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Convert read ownership to write ownership only when this thread is
  /// already the sole active reader. No waiter is consumed. Conversion is
  /// continuous ownership rather than a new admission, while every ungranted
  /// writer or reader remains queued behind the new writer in its existing
  /// order. On success `publishInheritance` receives the exact
  /// post-conversion writer state inside the gate.
  @_semantics("tarwin.context.any")
  public borrowing func tryUpgradeRead(
    pause: () -> Void = {},
    thread: UInt64,
    publishInheritance: (RwOwnerState) -> Void = { _ in }
  ) -> RwTryUpgradeResult {
    guard thread != 0 else { return .invalid }
    gate.lock(pause: pause)
    let result = tryUpgradeReadCritical(
      thread: thread, publishInheritance: publishInheritance)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryUpgradeRead`, masking exactly the ownership
  /// test, conversion and inheritance publication state-gate section.
  @_semantics("tarwin.context.any")
  public borrowing func tryUpgradeReadInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    publishInheritance: (RwOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwTryUpgradeResult {
    guard thread != 0 else { return .invalid }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryUpgradeReadCritical(
      thread: thread, publishInheritance: publishInheritance)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private func takeWriter() -> (
    ticket: RwTicket, thread: UInt64, context: UInt64, precedence: UInt32
  )? {
    guard state.pointee.writeHead != -1 else { return nil }
    return unlinkWaiter(state.pointee.writeHead)
  }

  @_semantics("tarwin.context.any")
  private func takeReader() -> (
    ticket: RwTicket, thread: UInt64, context: UInt64, precedence: UInt32
  )? {
    guard state.pointee.readHead != -1 else { return nil }
    return unlinkWaiter(state.pointee.readHead)
  }

  @_semantics("tarwin.context.any")
  private func highestWaiter() -> (context: UInt64, precedence: UInt32)? {
    guard state.pointee.waiterHeapCount != 0 else { return nil }
    let slot = waiters[0].heapSlot
    return (waiters[slot].context, waiters[slot].precedence)
  }

  @_semantics("tarwin.context.any")
  private func inherited(baseContext: UInt64, basePrecedence: UInt32) -> (context: UInt64, precedence: UInt32) {
    guard let high = highestWaiter(), high.precedence > basePrecedence else {
      return (baseContext, basePrecedence)
    }
    return high
  }

  /// Convert the sole active reader record into writer ownership. The caller
  /// holds the gate and, for a queued conversion, has already removed that
  /// conversion's waiter node, so `inherited` sees exactly the waiters that
  /// will remain blocked behind the new writer. No lock-order release or
  /// acquisition edge exists here: ownership is continuous through conversion.
  @_semantics("tarwin.context.any")
  private func convertSoleReaderToWriter(_ slot: Int) -> RwOwnerState {
    let thread = readers[slot].thread
    let context = readers[slot].context
    let precedence = readers[slot].precedence
    deactivateReader(slot)
    let inherited = inherited(baseContext: context, basePrecedence: precedence)
    state.pointee.writerThread = thread
    state.pointee.writerContext = context
    state.pointee.writerPrecedence = precedence
    state.pointee.writerInheritedContext = inherited.context
    state.pointee.writerInheritedPrecedence = inherited.precedence
    return RwOwnerState(
      thread: thread, context: context, basePrecedence: precedence,
      inheritedContext: inherited.context, inheritedPrecedence: inherited.precedence)
  }

  // Caller holds the gate. Immediate conversion is available only when the
  // caller is the sole active reader. Otherwise admission queues at most one
  // conversion, ahead of ungranted writer admissions but still behind no
  // already active owner except the converting reader itself.
  @_semantics("tarwin.context.any")
  private borrowing func upgradeReadCritical(
    thread: UInt64,
    donate: (RwDonation) -> Void,
    publishInheritance: (RwOwnerState) -> Void
  ) -> RwUpgradeResult {
    guard let readerSlot = readerIndex(thread) else { return .invalid }
    if state.pointee.upgradeThread == thread { return .invalid }
    guard state.pointee.upgradeThread == 0 else { return .upgradeContended }
    if state.pointee.activeReaders == 1 {
      let owner = convertSoleReaderToWriter(readerSlot)
      publishInheritance(owner)
      return .upgraded
    }
    let result = enqueueUpgrade(readerSlot: readerSlot, thread: thread)
    if case .queued = result {
      // The converting reader is not its own blocker: conversion waits for
      // the other active readers to release. Donate exactly to those owners.
      donateToOwners(
        precedence: readers[readerSlot].precedence,
        context: readers[readerSlot].context,
        excluding: thread,
        donate: donate)
    }
    return result
  }

  // Caller holds the gate. Nonblocking conversion never consumes waiter
  // storage and never jumps ahead of other active readers; it is the exact
  // sole-owner fast path of the sleeping conversion.
  @_semantics("tarwin.context.any")
  private borrowing func tryUpgradeReadCritical(
    thread: UInt64,
    publishInheritance: (RwOwnerState) -> Void
  ) -> RwTryUpgradeResult {
    guard let readerSlot = readerIndex(thread) else { return .invalid }
    guard state.pointee.upgradeThread == 0, state.pointee.activeReaders == 1 else {
      return .contended
    }
    let owner = convertSoleReaderToWriter(readerSlot)
    publishInheritance(owner)
    return .upgraded
  }

  /// Complete a queued conversion when every reader except the converting
  /// owner has released. The conversion node is the writer head by invariant;
  /// ownership changes from shared to exclusive inside this one gate edge and
  /// the exact admission ticket is the wake evidence. No unlocked state is
  /// visible to any admission.
  @_semantics("tarwin.context.any")
  private func grantUpgradeIfReady(wake: (RwWake) -> Void) -> Bool {
    let thread = state.pointee.upgradeThread
    guard thread != 0, state.pointee.activeReaders == 1,
      let readerSlot = readerIndex(thread),
      state.pointee.writeHead != -1
    else { return false }
    let head = state.pointee.writeHead
    guard waiters[head].queued, waiters[head].upgrading,
      waiters[head].thread == thread,
      let writer = unlinkWaiter(head)
    else { return false }
    state.pointee.upgradeThread = 0
    let owner = convertSoleReaderToWriter(readerSlot)
    wake(RwWake(
      ticket: writer.ticket, kind: .write,
      thread: owner.thread, context: owner.context,
      inheritedContext: owner.inheritedContext,
      inheritedPrecedence: owner.inheritedPrecedence))
    return true
  }

  @_semantics("tarwin.context.any")
  private func grantReaders(
    wake: (RwWake) -> Void,
    publishInheritance: (RwOwnerState) -> Void
  ) -> Bool {
    let activationBoundary = state.pointee.activeReaderTail
    var granted = false
    while state.pointee.readHead != -1 {
      guard let slot = takeFreeReaderSlot() else { break }
      guard let reader = takeReader() else {
        // The head check above makes this impossible unless the intrusive
        // chain has been corrupted; returning the owner slot keeps the fault
        // from permanently leaking fixed storage.
        retireReaderSlot(slot)
        break
      }
      // Activation is provisional until the batch boundary is known: readers
      // left queued by owner-slot capacity still donate, while readers in this
      // same batch do not. Refresh below installs the exact final state before
      // any wake edge is published.
      activateReader(
        slot, thread: reader.thread, context: reader.context, precedence: reader.precedence,
        inheritedContext: reader.context, inheritedPrecedence: reader.precedence,
        wakeTicket: reader.ticket)
      granted = true
    }
    guard granted else { return false }
    refreshInheritanceLocked(publishInheritance: publishInheritance)
    var current = activationBoundary == -1
      ? state.pointee.activeReaderHead
      : readers[activationBoundary].activeNext
    while current != -1 {
      let next = readers[current].activeNext
      guard let ticket = readers[current].wakeTicket else { preconditionFailure() }
      wake(RwWake(
        ticket: ticket, kind: .read,
        thread: readers[current].thread, context: readers[current].context,
        inheritedContext: readers[current].inheritedContext,
        inheritedPrecedence: readers[current].inheritedPrecedence))
      current = next
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private func grantAfterUnlock(wake: (RwWake) -> Void) -> RwUnlockResult {
    if let writer = takeWriter() {
      let inherited = inherited(baseContext: writer.context, basePrecedence: writer.precedence)
      state.pointee.writerThread = writer.thread
      state.pointee.writerContext = writer.context
      state.pointee.writerPrecedence = writer.precedence
      state.pointee.writerInheritedContext = inherited.context
      state.pointee.writerInheritedPrecedence = inherited.precedence
      wake(RwWake(
        ticket: writer.ticket, kind: .write, thread: writer.thread, context: writer.context,
        inheritedContext: inherited.context, inheritedPrecedence: inherited.precedence))
      return .handedOff
    }
    return grantReaders(wake: wake, publishInheritance: { _ in }) ? .handedOff : .unlocked
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func unlockWriteCritical(thread: UInt64, wake: (RwWake) -> Void) -> RwUnlockResult {
    guard state.pointee.writerThread == thread, thread != 0 else { return .invalid }
    state.pointee.writerThread = 0
    state.pointee.writerContext = 0
    state.pointee.writerPrecedence = 0
    state.pointee.writerInheritedContext = 0
    state.pointee.writerInheritedPrecedence = 0
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
    return grantAfterUnlock(wake: wake)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlockWrite(
    pause: () -> Void = {}, thread: UInt64, wake: (RwWake) -> Void = { _ in }
  ) -> RwUnlockResult {
    gate.lock(pause: pause)
    let result = unlockWriteCritical(thread: thread, wake: wake)
    gate.unlock()
    return result
  }

  /// Interrupt-safe writer release. Ownership withdrawal, writer-preference
  /// handoff and every wake publication stay inside the masked gate critical
  /// section exactly as they stayed inside the unmasked gate.
  @_semantics("tarwin.context.any")
  public borrowing func unlockWriteInterrupts(
    pause: () -> Void = {},
    thread: UInt64, wake: (RwWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwUnlockResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unlockWriteCritical(thread: thread, wake: wake)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the gate. A downgrade is ownership conversion, not release
  // followed by acquisition: no other writer or reader admission can slip
  // between those edges because the state gate remains held throughout.
  @_semantics("tarwin.context.any")
  private borrowing func downgradeWriteCritical(
    thread: UInt64,
    wake: (RwWake) -> Void,
    publishInheritance: (RwOwnerState) -> Void
  ) -> RwDowngradeResult {
    guard state.pointee.writerThread == thread, thread != 0 else { return .invalid }
    // Exclusive ownership proves activeReaders is zero, so every initialized
    // reader slot is on the free chain. A missing slot is therefore fixed
    // storage corruption rather than a capacity outcome callers must handle.
    guard let slot = takeFreeReaderSlot() else { preconditionFailure() }

    let context = state.pointee.writerContext
    let precedence = state.pointee.writerPrecedence
    let inheritedContext = state.pointee.writerInheritedContext
    let inheritedPrecedence = state.pointee.writerInheritedPrecedence
    state.pointee.writerThread = 0
    state.pointee.writerContext = 0
    state.pointee.writerPrecedence = 0
    state.pointee.writerInheritedContext = 0
    state.pointee.writerInheritedPrecedence = 0
    activateReader(
      slot, thread: thread, context: context, precedence: precedence,
      inheritedContext: inheritedContext, inheritedPrecedence: inheritedPrecedence)

    // The downgraded owner is a reader now, so readers already queued behind
    // no writer can join it in the same edge. A queued writer keeps writer
    // preference: those readers remain asleep until the downgraded owner and
    // every other active reader release and the writer receives its handoff.
    var granted = false
    if !writerQueued() {
      granted = grantReaders(wake: wake, publishInheritance: publishInheritance)
    }
    if !granted {
      refreshInheritanceLocked(publishInheritance: publishInheritance)
    }
    return granted ? .downgradedWithGrants : .downgraded
  }

  /// Atomically convert write ownership into shared read ownership.
  ///
  /// The caller must be the current writer. Success never passes through an
  /// unlocked state: another writer cannot be admitted before the caller's
  /// read ownership, and the caller must eventually use `unlockRead`, not
  /// `unlockWrite`. When no writer is queued, already queued readers are
  /// activated in FIFO order up to fixed owner-slot capacity in the same
  /// edge. Their wake evidence carries inheritance recomputed after the whole
  /// batch is active. When a writer is queued, writer preference is unchanged
  /// and no reader is activated.
  ///
  /// `publishInheritance` runs inside the state gate and receives the exact
  /// post-downgrade state of every active owner, including the downgraded
  /// caller, before any wake evidence is emitted. The publisher must not
  /// re-enter this lock, sleep, fault or allocate in the kernel path. In a
  /// debug lock-order image the held class remains held continuously: this
  /// conversion is neither a release nor a new acquisition edge.
  @_semantics("tarwin.context.any")
  public borrowing func downgradeWrite(
    pause: () -> Void = {},
    thread: UInt64,
    wake: (RwWake) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in }
  ) -> RwDowngradeResult {
    gate.lock(pause: pause)
    let result = downgradeWriteCritical(
      thread: thread, wake: wake, publishInheritance: publishInheritance)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `downgradeWrite`. Ownership conversion,
  /// inheritance recomputation/publication, batched reader activation and
  /// wake evidence keep the unmasked operation's exact order inside the
  /// caller-supplied architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func downgradeWriteInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    wake: (RwWake) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwDowngradeResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = downgradeWriteCritical(
      thread: thread, wake: wake, publishInheritance: publishInheritance)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func unlockReadCritical(thread: UInt64, wake: (RwWake) -> Void) -> RwUnlockResult {
    guard let slot = readerIndex(thread) else { return .invalid }
    // A reader with a live conversion ticket cannot silently abandon the
    // shared half of that conversion. Timeout or cancellation must first
    // retract the ticket inside this same gate; if retraction fails the
    // conversion already won and the thread owns the writer side instead.
    guard state.pointee.upgradeThread != thread else { return .invalid }
    deactivateReader(slot)
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
    if state.pointee.activeReaders == 0 { return grantAfterUnlock(wake: wake) }
    // Conversion has precedence over capacity-driven reader admission here:
    // once only the converting reader remains, making it the writer is the
    // ownership edge the conversion ticket was already promised.
    if grantUpgradeIfReady(wake: wake) { return .handedOff }
    // Owner-slot capacity is not a semantic reader limit. Once a slot frees,
    // admit queued readers immediately while no writer is waiting instead of
    // holding them behind unrelated active readers.
    if !writerQueued(), grantReaders(wake: wake, publishInheritance: { _ in }) {
      return .handedOff
    }
    return .unlocked
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlockRead(
    pause: () -> Void = {}, thread: UInt64, wake: (RwWake) -> Void = { _ in }
  ) -> RwUnlockResult {
    gate.lock(pause: pause)
    let result = unlockReadCritical(thread: thread, wake: wake)
    gate.unlock()
    return result
  }

  /// Interrupt-safe reader release. Reader-index removal and any batched
  /// reader grant or writer handoff publish inside the same masked section.
  @_semantics("tarwin.context.any")
  public borrowing func unlockReadInterrupts(
    pause: () -> Void = {},
    thread: UInt64, wake: (RwWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwUnlockResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unlockReadCritical(thread: thread, wake: wake)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private func refreshInheritanceLocked(publishInheritance: (RwOwnerState) -> Void) {
    let high = highestWaiter()
    if state.pointee.writerThread != 0 {
      if let high, high.precedence > state.pointee.writerPrecedence {
        state.pointee.writerInheritedContext = high.context
        state.pointee.writerInheritedPrecedence = high.precedence
      } else {
        state.pointee.writerInheritedContext = state.pointee.writerContext
        state.pointee.writerInheritedPrecedence = state.pointee.writerPrecedence
      }
      publishInheritance(RwOwnerState(
        thread: state.pointee.writerThread, context: state.pointee.writerContext,
        basePrecedence: state.pointee.writerPrecedence,
        inheritedContext: state.pointee.writerInheritedContext,
        inheritedPrecedence: state.pointee.writerInheritedPrecedence))
    }
    var current = state.pointee.activeReaderHead
    while current != -1 {
      let next = readers[current].activeNext
      if let high, high.precedence > readers[current].precedence {
        readers[current].inheritedContext = high.context
        readers[current].inheritedPrecedence = high.precedence
      } else {
        readers[current].inheritedContext = readers[current].context
        readers[current].inheritedPrecedence = readers[current].precedence
      }
      publishInheritance(RwOwnerState(
        thread: readers[current].thread, context: readers[current].context,
        basePrecedence: readers[current].precedence,
        inheritedContext: readers[current].inheritedContext,
        inheritedPrecedence: readers[current].inheritedPrecedence))
      current = next
    }
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelLocked(
    _ ticket: RwTicket,
    wake: (RwWake) -> Void,
    publishInheritance: (RwOwnerState) -> Void
  ) -> Bool {
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    let kind = waiters[ticket.slot].kind
    let upgrading = waiters[ticket.slot].upgrading
    #if TARWIN_LOCK_ORDER
      let orderContext = waiters[ticket.slot].orderContext
    #endif
    _ = unlinkWaiter(ticket.slot)
    if upgrading {
      // The conversion request is gone, but its read ownership was never
      // withdrawn. The thread remains an active reader and may release it
      // normally once its scheduler edge resolves.
      state.pointee.upgradeThread = 0
    }
    #if TARWIN_LOCK_ORDER
      // The gate proved ownership was not handed to this waiter; remove its
      // acquisition before cancellation can make the sleeping thread run.
      // Conversion is different: the class has been continuously held since
      // read acquisition, so no separate queued acquisition entry exists.
      if !upgrading {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    // Readers behind a cancelled writer were waiting only because writer
    // preference made them queue. A successful grant refreshes and publishes
    // final inheritance before its wake edges. When owner-slot capacity or
    // the absence of queued readers prevents any grant, cancellation itself
    // still changed the waiter maximum and must refresh the owners here.
    var published = false
    if kind == .write, state.pointee.writerThread == 0, !writerQueued() {
      published = grantReaders(wake: wake, publishInheritance: publishInheritance)
    }
    if !published {
      refreshInheritanceLocked(publishInheritance: publishInheritance)
    }
    return true
  }

  /// Cancelling a waiter can lower or replace every owner's inheritance. A
  /// successful cancellation first activates any readers admitted by a
  /// cancelled writer, publishes every active owner's exact final state,
  /// and only then emits those readers' wake evidence.
  /// All of this happens before the gate is released. Granted owners also
  /// carry their final inheritance in their RwWake evidence. No publication is made for a
  /// stale or already handed-off ticket. The publisher must not re-enter
  /// this lock, sleep, fault or allocate in the kernel path.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {},
    _ ticket: RwTicket,
    wake: (RwWake) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in }
  ) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock(pause: pause)
    let cancelled = cancelLocked(
      ticket, wake: wake, publishInheritance: publishInheritance)
    gate.unlock()
    return cancelled
  }

  /// Interrupt-safe cancellation. Generation validation, waiter removal,
  /// inheritance recomputation/publication and any reader grants caused by a
  /// cancelled writer keep `cancel`'s exact ordering inside the masked gate
  /// section.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: RwTicket, wake: (RwWake) -> Void = { _ in },
    publishInheritance: (RwOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let cancelled = cancelLocked(
      ticket, wake: wake, publishInheritance: publishInheritance)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return cancelled
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func ownerStateCritical(thread: UInt64) -> RwOwnerState? {
    if state.pointee.writerThread == thread && thread != 0 {
      return RwOwnerState(
        thread: thread, context: state.pointee.writerContext,
        basePrecedence: state.pointee.writerPrecedence,
        inheritedContext: state.pointee.writerInheritedContext,
        inheritedPrecedence: state.pointee.writerInheritedPrecedence)
    }
    guard let slot = readerIndex(thread) else { return nil }
    return RwOwnerState(
      thread: thread, context: readers[slot].context,
      basePrecedence: readers[slot].precedence,
      inheritedContext: readers[slot].inheritedContext,
      inheritedPrecedence: readers[slot].inheritedPrecedence)
  }

  /// Snapshot one current owner's scheduling inheritance. Owner state can
  /// change after the snapshot; this is the cancellation/timeout handshake,
  /// not a substitute for the scheduler's ownership tracking.
  @_semantics("tarwin.context.any")
  public borrowing func ownerState(thread: UInt64) -> RwOwnerState? {
    gate.lock()
    let owner = ownerStateCritical(thread: thread)
    gate.unlock()
    return owner
  }

  /// Interrupt-safe owner-state snapshot. The treap lookup and state copy
  /// are protected by the same masked gate as every mutation they can race.
  @_semantics("tarwin.context.any")
  public borrowing func ownerStateInterrupts(
    thread: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> RwOwnerState? {
    let ticket = gate.lockInterrupts(mask: mask)
    let owner = ownerStateCritical(thread: thread)
    gate.unlockInterrupts(ticket, restore: restore)
    return owner
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func forEachOwnerCritical(_ visit: (RwOwnerState) -> Void) {
    if state.pointee.writerThread != 0 {
      visit(RwOwnerState(
        thread: state.pointee.writerThread, context: state.pointee.writerContext,
        basePrecedence: state.pointee.writerPrecedence,
        inheritedContext: state.pointee.writerInheritedContext,
        inheritedPrecedence: state.pointee.writerInheritedPrecedence))
    }
    var current = state.pointee.activeReaderHead
    while current != -1 {
      let next = readers[current].activeNext
      visit(RwOwnerState(
        thread: readers[current].thread, context: readers[current].context,
        basePrecedence: readers[current].precedence,
        inheritedContext: readers[current].inheritedContext,
        inheritedPrecedence: readers[current].inheritedPrecedence))
      current = next
    }
  }

  /// Visit every current owner while the lock gate is held. The visitor must
  /// not re-enter this lock, sleep, fault or allocate in the kernel path.
  @_semantics("tarwin.context.any")
  public borrowing func forEachOwner(_ visit: (RwOwnerState) -> Void) {
    gate.lock()
    forEachOwnerCritical(visit)
    gate.unlock()
  }

  /// Interrupt-safe owner visitation. Every visit keeps its position inside
  /// the gate, now inside the masked section, and the exact interrupt token
  /// returns only after the active-owner chain walk is complete.
  @_semantics("tarwin.context.any")
  public borrowing func forEachOwnerInterrupts(
    _ visit: (RwOwnerState) -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) {
    let ticket = gate.lockInterrupts(mask: mask)
    forEachOwnerCritical(visit)
    gate.unlockInterrupts(ticket, restore: restore)
  }
}
