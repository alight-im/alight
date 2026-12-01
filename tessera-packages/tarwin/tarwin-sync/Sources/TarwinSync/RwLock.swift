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
  // A waiter belongs to either the reader chain or the writer chain, never
  // both, so one intrusive link pair can serve the two kind-specific FIFOs.
  fileprivate var next = -1
  fileprivate var previous = -1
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
  public init() {}
}

public struct RwLockState {
  fileprivate var writerThread: UInt64 = 0
  fileprivate var writerContext: UInt64 = 0
  fileprivate var writerPrecedence: UInt32 = 0
  fileprivate var writerInheritedContext: UInt64 = 0
  fileprivate var writerInheritedPrecedence: UInt32 = 0
  fileprivate var activeReaders = 0
  fileprivate var readerFreeHead = -1
  fileprivate var waiterFreeHead = -1
  fileprivate var readHead = -1
  fileprivate var readTail = -1
  fileprivate var writeHead = -1
  fileprivate var writeTail = -1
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

public struct RwWake: Equatable, Sendable {
  public let kind: RwWaitKind
  public let thread: UInt64
  public let context: UInt64
}

public enum RwUnlockResult: Equatable {
  case unlocked
  case handedOff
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
/// by the owners that block it.
public struct KernelRwLock: ~Copyable {
  private let gate = KernelSpinLock()
  private let state: UnsafeMutablePointer<RwLockState>
  private let readers: UnsafeMutableBufferPointer<RwReader>
  private let waiters: UnsafeMutableBufferPointer<RwWaiter>

  public init?(
    state: UnsafeMutablePointer<RwLockState>,
    readers: UnsafeMutableBufferPointer<RwReader>,
    waiters: UnsafeMutableBufferPointer<RwWaiter>
  ) {
    guard !readers.isEmpty, !waiters.isEmpty else { return nil }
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
  }

  private func valid(thread: UInt64, context: UInt64) -> Bool {
    thread != 0 && context != 0
  }

  private func readerIndex(_ thread: UInt64) -> Int? {
    // Explicit loops are part of the kernel contract: the standard library's
    // higher-order collection search can instantiate contiguous-array support
    // in Embedded Swift, which is forbidden in the no-allocation kernel image.
    for i in readers.indices {
      if readers[i].active && readers[i].thread == thread { return i }
    }
    return nil
  }

  private func writerQueued() -> Bool {
    state.pointee.writeHead != -1
  }

  private func takeFreeWaiterSlot() -> Int? {
    let slot = state.pointee.waiterFreeHead
    guard slot != -1 else { return nil }
    state.pointee.waiterFreeHead = waiters[slot].next
    waiters[slot].next = -1
    return slot
  }

  private func retireWaiterSlot(_ slot: Int) {
    let serial = waiters[slot].serial
    waiters[slot] = RwWaiter()
    waiters[slot].serial = serial
    guard serial != .max else { return }
    waiters[slot].next = state.pointee.waiterFreeHead
    state.pointee.waiterFreeHead = slot
  }

  private func takeFreeReaderSlot() -> Int? {
    let slot = state.pointee.readerFreeHead
    guard slot != -1 else { return nil }
    state.pointee.readerFreeHead = readers[slot].nextFree
    readers[slot].nextFree = -1
    return slot
  }

  private func retireReaderSlot(_ slot: Int) {
    readers[slot].nextFree = state.pointee.readerFreeHead
    state.pointee.readerFreeHead = slot
  }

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

  private func unlinkWaiter(_ slot: Int) -> (thread: UInt64, context: UInt64, precedence: UInt32)? {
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
    let result = (waiters[slot].thread, waiters[slot].context, waiters[slot].precedence)
    retireWaiterSlot(slot)
    return result
  }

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
    return .queued(RwTicket(slot: slot, serial: waiters[slot].serial))
  }

  private func donateToOwners(
    precedence: UInt32, context: UInt64, donate: (RwDonation) -> Void
  ) {
    if state.pointee.writerThread != 0 {
      if precedence > state.pointee.writerInheritedPrecedence {
        state.pointee.writerInheritedContext = context
        state.pointee.writerInheritedPrecedence = precedence
        donate(RwDonation(owner: state.pointee.writerThread, context: context, precedence: precedence))
      }
      return
    }
    for i in readers.indices where readers[i].active {
      if precedence > readers[i].inheritedPrecedence {
        readers[i].inheritedContext = context
        readers[i].inheritedPrecedence = precedence
        donate(RwDonation(owner: readers[i].thread, context: context, precedence: precedence))
      }
    }
  }

  public borrowing func readLock(
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in }
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    gate.lock()
    defer { gate.unlock() }
    if state.pointee.writerThread == thread || readerIndex(thread) != nil { return .invalid }
    if state.pointee.writerThread == 0 && !writerQueued() && state.pointee.readHead == -1,
      let slot = takeFreeReaderSlot()
    {
      readers[slot].thread = thread
      readers[slot].context = context
      readers[slot].precedence = precedence
      readers[slot].inheritedContext = context
      readers[slot].inheritedPrecedence = precedence
      readers[slot].active = true
      state.pointee.activeReaders += 1
      return .acquired
    }
    let result = enqueue(.read, thread: thread, context: context, precedence: precedence)
    if case .queued = result { donateToOwners(precedence: precedence, context: context, donate: donate) }
    return result
  }

  public borrowing func writeLock(
    thread: UInt64, context: UInt64, precedence: UInt32,
    donate: (RwDonation) -> Void = { _ in }
  ) -> RwAcquireResult {
    guard valid(thread: thread, context: context) else { return .invalid }
    gate.lock()
    defer { gate.unlock() }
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
    if case .queued = result { donateToOwners(precedence: precedence, context: context, donate: donate) }
    return result
  }

  private func takeWriter() -> (thread: UInt64, context: UInt64, precedence: UInt32)? {
    guard state.pointee.writeHead != -1 else { return nil }
    return unlinkWaiter(state.pointee.writeHead)
  }

  private func takeReader() -> (thread: UInt64, context: UInt64, precedence: UInt32)? {
    guard state.pointee.readHead != -1 else { return nil }
    return unlinkWaiter(state.pointee.readHead)
  }

  private func highestWaiter() -> (context: UInt64, precedence: UInt32)? {
    var best: (context: UInt64, precedence: UInt32)?
    for i in waiters.indices where waiters[i].queued {
      if best == nil || waiters[i].precedence > best!.precedence {
        best = (waiters[i].context, waiters[i].precedence)
      }
    }
    return best
  }

  private func inherited(baseContext: UInt64, basePrecedence: UInt32) -> (context: UInt64, precedence: UInt32) {
    guard let high = highestWaiter(), high.precedence > basePrecedence else {
      return (baseContext, basePrecedence)
    }
    return high
  }

  private func grantReaders(wake: (RwWake) -> Void) -> Bool {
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
      readers[slot].thread = reader.thread
      readers[slot].context = reader.context
      readers[slot].precedence = reader.precedence
      let inheritedState = inherited(baseContext: reader.context, basePrecedence: reader.precedence)
      readers[slot].inheritedContext = inheritedState.context
      readers[slot].inheritedPrecedence = inheritedState.precedence
      readers[slot].active = true
      state.pointee.activeReaders += 1
      wake(RwWake(kind: .read, thread: reader.thread, context: reader.context))
      granted = true
    }
    return granted
  }

  private func grantAfterUnlock(wake: (RwWake) -> Void) -> RwUnlockResult {
    if let writer = takeWriter() {
      let inherited = inherited(baseContext: writer.context, basePrecedence: writer.precedence)
      state.pointee.writerThread = writer.thread
      state.pointee.writerContext = writer.context
      state.pointee.writerPrecedence = writer.precedence
      state.pointee.writerInheritedContext = inherited.context
      state.pointee.writerInheritedPrecedence = inherited.precedence
      wake(RwWake(kind: .write, thread: writer.thread, context: writer.context))
      return .handedOff
    }
    return grantReaders(wake: wake) ? .handedOff : .unlocked
  }

  public borrowing func unlockWrite(thread: UInt64, wake: (RwWake) -> Void = { _ in }) -> RwUnlockResult {
    gate.lock()
    defer { gate.unlock() }
    guard state.pointee.writerThread == thread, thread != 0 else { return .invalid }
    state.pointee.writerThread = 0
    state.pointee.writerContext = 0
    state.pointee.writerPrecedence = 0
    state.pointee.writerInheritedContext = 0
    state.pointee.writerInheritedPrecedence = 0
    return grantAfterUnlock(wake: wake)
  }

  public borrowing func unlockRead(thread: UInt64, wake: (RwWake) -> Void = { _ in }) -> RwUnlockResult {
    gate.lock()
    defer { gate.unlock() }
    guard let slot = readerIndex(thread) else { return .invalid }
    readers[slot] = RwReader()
    retireReaderSlot(slot)
    state.pointee.activeReaders -= 1
    if state.pointee.activeReaders == 0 { return grantAfterUnlock(wake: wake) }
    // Owner-slot capacity is not a semantic reader limit. Once a slot frees,
    // admit queued readers immediately while no writer is waiting instead of
    // holding them behind unrelated active readers.
    if !writerQueued(), grantReaders(wake: wake) { return .handedOff }
    return .unlocked
  }

  private func refreshInheritanceLocked() {
    let high = highestWaiter()
    if state.pointee.writerThread != 0 {
      if let high, high.precedence > state.pointee.writerPrecedence {
        state.pointee.writerInheritedContext = high.context
        state.pointee.writerInheritedPrecedence = high.precedence
      } else {
        state.pointee.writerInheritedContext = state.pointee.writerContext
        state.pointee.writerInheritedPrecedence = state.pointee.writerPrecedence
      }
    }
    for i in readers.indices where readers[i].active {
      if let high, high.precedence > readers[i].precedence {
        readers[i].inheritedContext = high.context
        readers[i].inheritedPrecedence = high.precedence
      } else {
        readers[i].inheritedContext = readers[i].context
        readers[i].inheritedPrecedence = readers[i].precedence
      }
    }
  }

  /// Cancelling a waiter can lower or replace every owner's inheritance.
  /// After a successful cancellation the scheduler should snapshot the owners
  /// it manages with `ownerState` or `forEachOwner` and apply the result.
  public borrowing func cancel(_ ticket: RwTicket, wake: (RwWake) -> Void = { _ in }) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock()
    defer { gate.unlock() }
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    let kind = waiters[ticket.slot].kind
    _ = unlinkWaiter(ticket.slot)
    refreshInheritanceLocked()
    // Readers behind a cancelled writer were waiting only because writer
    // preference made them queue. With no writer left they are ordinary shared
    // readers again and must not remain asleep behind unrelated active readers.
    if kind == .write, state.pointee.writerThread == 0, !writerQueued() {
      _ = grantReaders(wake: wake)
    }
    return true
  }

  /// Snapshot one current owner's scheduling inheritance. Owner state can
  /// change after the snapshot; this is the cancellation/timeout handshake,
  /// not a substitute for the scheduler's ownership tracking.
  public borrowing func ownerState(thread: UInt64) -> RwOwnerState? {
    gate.lock()
    defer { gate.unlock() }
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

  /// Visit every current owner while the lock gate is held. The visitor must
  /// not re-enter this lock, sleep, fault or allocate in the kernel path.
  public borrowing func forEachOwner(_ visit: (RwOwnerState) -> Void) {
    gate.lock()
    defer { gate.unlock() }
    if state.pointee.writerThread != 0 {
      visit(RwOwnerState(
        thread: state.pointee.writerThread, context: state.pointee.writerContext,
        basePrecedence: state.pointee.writerPrecedence,
        inheritedContext: state.pointee.writerInheritedContext,
        inheritedPrecedence: state.pointee.writerInheritedPrecedence))
    }
    for i in readers.indices where readers[i].active {
      visit(RwOwnerState(
        thread: readers[i].thread, context: readers[i].context,
        basePrecedence: readers[i].precedence,
        inheritedContext: readers[i].inheritedContext,
        inheritedPrecedence: readers[i].inheritedPrecedence))
    }
  }
}
