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
  public init() {}
}

public struct RwLockState {
  fileprivate var writerThread: UInt64 = 0
  fileprivate var writerContext: UInt64 = 0
  fileprivate var writerPrecedence: UInt32 = 0
  fileprivate var writerInheritedContext: UInt64 = 0
  fileprivate var writerInheritedPrecedence: UInt32 = 0
  fileprivate var activeReaders = 0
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
    for i in readers.indices { readers[i] = RwReader() }
    for i in waiters.indices { waiters[i] = RwWaiter() }
    self.state = state
    self.readers = readers
    self.waiters = waiters
  }

  private func valid(thread: UInt64, context: UInt64) -> Bool {
    thread != 0 && context != 0
  }

  private func readerIndex(_ thread: UInt64) -> Int? {
    readers.indices.first { readers[$0].active && readers[$0].thread == thread }
  }

  private func writerQueued() -> Bool {
    waiters.indices.contains { waiters[$0].queued && waiters[$0].kind == .write }
  }

  private func enqueue(
    _ kind: RwWaitKind, thread: UInt64, context: UInt64, precedence: UInt32
  ) -> RwAcquireResult {
    for i in waiters.indices where waiters[i].queued && waiters[i].thread == thread {
      return .invalid
    }
    guard let slot = waiters.indices.first(where: { !waiters[$0].queued }),
      waiters[slot].serial != .max
    else { return .full }
    waiters[slot].serial += 1
    waiters[slot].kind = kind
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].inheritedPrecedence = precedence
    waiters[slot].queued = true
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
    if state.pointee.writerThread == 0 && !writerQueued(),
      let slot = readers.indices.first(where: { !readers[$0].active })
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
    guard let slot = waiters.indices.first(where: {
      waiters[$0].queued && waiters[$0].kind == .write
    }) else { return nil }
    let result = (waiters[slot].thread, waiters[slot].context, waiters[slot].precedence)
    let serial = waiters[slot].serial
    waiters[slot] = RwWaiter()
    waiters[slot].serial = serial
    return result
  }

  private func takeReader() -> (thread: UInt64, context: UInt64, precedence: UInt32)? {
    guard let slot = waiters.indices.first(where: {
      waiters[$0].queued && waiters[$0].kind == .read
    }) else { return nil }
    let result = (waiters[slot].thread, waiters[slot].context, waiters[slot].precedence)
    let serial = waiters[slot].serial
    waiters[slot] = RwWaiter()
    waiters[slot].serial = serial
    return result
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
    var granted = false
    while readers.indices.contains(where: { !readers[$0].active }),
      let reader = takeReader(),
      let slot = readers.indices.first(where: { !readers[$0].active })
    {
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
    return granted ? .handedOff : .unlocked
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
    state.pointee.activeReaders -= 1
    guard state.pointee.activeReaders == 0 else { return .unlocked }
    return grantAfterUnlock(wake: wake)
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
  public borrowing func cancel(_ ticket: RwTicket) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock()
    defer { gate.unlock() }
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    let serial = waiters[ticket.slot].serial
    waiters[ticket.slot] = RwWaiter()
    waiters[ticket.slot].serial = serial
    refreshInheritanceLocked()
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
