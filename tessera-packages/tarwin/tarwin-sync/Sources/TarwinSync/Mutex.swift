import Synchronization

public struct MutexWaiter {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var next = -1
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
  private let gate = KernelSpinLock()
  private let waiters: UnsafeMutableBufferPointer<MutexWaiter>
  private let head: UnsafeMutablePointer<Int>
  private let tail: UnsafeMutablePointer<Int>

  public init?(
    waiters: UnsafeMutableBufferPointer<MutexWaiter>,
    head: UnsafeMutablePointer<Int>,
    tail: UnsafeMutablePointer<Int>
  ) {
    guard !waiters.isEmpty else { return nil }
    head.pointee = -1
    tail.pointee = -1
    for i in waiters.indices {
      waiters[i].thread = 0
      waiters[i].context = 0
      waiters[i].precedence = 0
      waiters[i].serial = 0
      waiters[i].queued = false
      waiters[i].next = -1
    }
    self.waiters = waiters
    self.head = head
    self.tail = tail
  }

  public static func adaptiveSpinLimit(ownerRunning: Bool) -> Int {
    ownerRunning ? 64 : 0
  }

  /// Bit one marks an ownership transition whose base and inherited
  /// scheduling state is not yet complete. Bit zero is the existing owned
  /// bit; thread identifiers live above bit 31, so no flag aliases one.
  private static let publishing: UInt64 = 2

  private static func word(_ thread: UInt64, publishing: Bool = false) -> UInt64 {
    1 | (thread << 32) | (publishing ? Self.publishing : 0)
  }

  private func owner() -> UInt64 {
    ownerWord.load(ordering: .acquiring) >> 32
  }

  /// Ownership transitions are tiny and never wait on this queue's gate:
  /// acquisition completes before `lock` returns, while unlock holds the gate.
  /// A slow-path waiter or scheduler snapshot therefore finishes the short
  /// bounded spin rather than reading a half-published owner.
  private func waitForPublication() {
    while ownerWord.load(ordering: .acquiring) & Self.publishing != 0 {}
  }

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

  public borrowing func lock(
    thread: UInt64, context: UInt64, precedence: UInt32, spinLimit: Int
  ) -> MutexAcquireResult {
    guard thread != 0, thread <= UInt64(UInt32.max), context != 0 else { return .invalid }
    if owner() == thread { return .invalid }
    // Ownership and inherited scheduling state are one linearizable state.
    // Spin while the lock is occupied, but serialize the acquisition attempt
    // with unlock, handoff and cancellation: a lock-word CAS alone cannot
    // carry the owner's context pair, and a half-published inheritance state
    // is a correctness bug rather than a performance optimization.
    var spins = max(0, spinLimit)
    while ownerWord.load(ordering: .acquiring) != 0, spins != 0 {
      spins -= 1
    }

    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    if owner() == thread { return .invalid }
    if tryAcquire(thread: thread, context: context, precedence: precedence) { return .acquired }
    for i in waiters.indices where waiters[i].queued && waiters[i].thread == thread {
      return .invalid
    }
    var slot = -1
    for i in waiters.indices where slot == -1 && !waiters[i].queued { slot = i }
    guard slot != -1, waiters[slot].serial != .max else { return .full }

    waiters[slot].serial += 1
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].queued = true
    waiters[slot].next = -1
    if tail.pointee == -1 {
      head.pointee = slot
    } else {
      waiters[tail.pointee].next = slot
    }
    tail.pointee = slot

    var donation: MutexDonation?
    if precedence > inheritedPrecedence.load(ordering: .acquiring) {
      inheritedPrecedence.store(precedence, ordering: .releasing)
      inheritedContext.store(context, ordering: .releasing)
      donation = MutexDonation(owner: owner(), context: context, precedence: precedence)
    }
    return .queued(MutexTicket(slot: slot, serial: waiters[slot].serial), donation: donation)
  }

  private func unlink(_ slot: Int) -> (thread: UInt64, context: UInt64, precedence: UInt32, serial: UInt64)? {
    var previous = -1
    var current = head.pointee
    while current != -1 {
      if current == slot {
        let next = sleepNext(current)
        if previous == -1 { head.pointee = next } else { waiters[previous].next = next }
        if tail.pointee == current { tail.pointee = previous }
        let found = (
          waiters[current].thread, waiters[current].context, waiters[current].precedence,
          waiters[current].serial
        )
        waiters[current].thread = 0
        waiters[current].context = 0
        waiters[current].precedence = 0
        waiters[current].queued = false
        waiters[current].next = -1
        return found
      }
      previous = current
      current = sleepNext(current)
    }
    return nil
  }

  private func sleepNext(_ slot: Int) -> Int {
    waiters[slot].next
  }

  private func recomputeInheritedLocked() {
    var precedence = ownerBasePrecedence.load(ordering: .acquiring)
    var context = ownerBaseContext.load(ordering: .acquiring)
    var current = head.pointee
    while current != -1 {
      if waiters[current].precedence > precedence {
        precedence = waiters[current].precedence
        context = waiters[current].context
      }
      current = waiters[current].next
    }
    inheritedPrecedence.store(precedence, ordering: .releasing)
    inheritedContext.store(context, ordering: .releasing)
  }

  /// Stale tickets fail without disturbing a later use of the same slot.
  public borrowing func cancel(_ ticket: MutexTicket) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    guard unlink(ticket.slot) != nil else { return false }
    recomputeInheritedLocked()
    return true
  }

  public borrowing func unlock(thread: UInt64) -> MutexUnlockResult {
    gate.lock()
    defer { gate.unlock() }
    guard ownerWord.load(ordering: .acquiring) == Self.word(thread) else { return .invalid }
    if head.pointee == -1 {
      ownerWord.store(Self.word(thread, publishing: true), ordering: .releasing)
      ownerBaseContext.store(0, ordering: .releasing)
      ownerBasePrecedence.store(0, ordering: .releasing)
      inheritedContext.store(0, ordering: .releasing)
      inheritedPrecedence.store(0, ordering: .releasing)
      ownerWord.store(0, ordering: .releasing)
      return .unlocked
    }
    let slot = head.pointee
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
    return .handedOff(handoff)
  }

  public borrowing func currentOwner() -> UInt64 {
    owner()
  }

  public borrowing func currentInheritedContext() -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedContext.load(ordering: .acquiring)
  }

  /// Snapshot of the precedence currently inherited by the owner. Waiter
  /// cancellation recomputes this value before the scheduler applies it.
  public borrowing func currentInheritedPrecedence() -> UInt32 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedPrecedence.load(ordering: .acquiring)
  }
}
