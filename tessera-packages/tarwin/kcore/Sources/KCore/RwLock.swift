/// Scheduler boundary for a sleeping reader-writer lock. The generic
/// wait-on-address backend cannot know which threads own a shared lock: a
/// mutex has one owner encoded in its word, while an RwLock can have many
/// concurrent shared owners. The scheduler therefore owns the lock-addressed
/// ownership registration needed for priority inheritance. kcore publishes
/// exact paired acquire/release events; the backend must make registration
/// of a new owner apply retroactively to waiters already queued on that lock
/// and must propagate a queued waiter's scheduling priority to every owner
/// registered for `lockAddress` at the instant it queues, according to the
/// scheduler's inheritance rules.
///
/// These callbacks are deliberately conservative scheduler metadata, not the
/// mutual-exclusion interval itself. A release is reported only after the
/// atomic ownership transition so inheritance cannot end before the ownership
/// it depends on; a new owner can therefore register before the previous
/// owner's release callback runs. The lock's state word alone is the exact
/// mutual-exclusion boundary.
///
/// Registration is scheduler metadata only. It is fixed per thread in the
/// scheduler, allocates nothing here, and does not weaken the caller's
/// ownership discipline: recursive locking and releasing a lock not owned by
/// the current thread are kernel programming errors. A backend whose
/// registration detects such misuse is expected to panic rather than repair
/// it.
public protocol KernelRwLockBackend: KernelSleepLockBackend {
  @_semantics("tarwin.context.any")
  func rwLockDidAcquire(lockAddress: UInt, ownerToken: UInt32, shared: Bool)
  @_semantics("tarwin.context.any")
  func rwLockDidRelease(lockAddress: UInt, ownerToken: UInt32, shared: Bool)

  /// Atomically queue on the 64-bit generation word at `wordAddress` while it
  /// equals `expected`, as in `wait64`, and inherit priority to the owners
  /// registered for `lockAddress`. Returning false has the same value-changed
  /// or scheduler-interruption meaning as the underlying wait primitive; the
  /// RwLock itself is uninterruptible and retries both outcomes.
  @_semantics("tarwin.context.sleepable")
  func waitRW(lockAddress: UInt, wordAddress: UInt, expected: UInt64) -> Bool
}

/// Tarwin §15.1 sleeping reader-writer lock with writer preference.
///
/// The state word is fixed storage: bits 0...31 are the active shared-owner
/// count, bits 32...62 the number of writers that have joined the waiting
/// writer set, and bit 63 the exclusive-owner flag. A writer joins that set
/// before sleeping, so the first waiting writer immediately closes the lock
/// to new shared owners. Waiting writers do not use a FIFO ticket; section
/// 15.1 requires writer preference, not writer FIFO ordering. Uninterruptible
/// acquisition keeps the writer count exact: it is decremented only by the
/// writer that successfully becomes exclusive owner.
///
/// Readers and writers sleep on separate generation words. Every state
/// transition that can open a side advances that side's generation before a
/// wake, so a wake lost because the waiter had not yet reached the scheduler
/// queue is closed by the backend's exact-generation comparison. The shared
/// side has no semantic waiter count; its separate seq-cst count is only a
/// wake-avoidance hint with the same multiword ordering proof as
/// `KernelWaitQueue`. Writers already have an exact semantic count in the
/// state word, and an occasional wake before such a writer reaches its queue
/// is made harmless by the generation check.
///
/// The ownership registration boundary supplies priority inheritance without
/// fixed per-lock reader tables in kcore. Such a table would either impose an
/// artificial maximum reader count or allocate implicitly, both of which the
/// kernel profile forbids.
public struct KernelRwLock<Backend: KernelRwLockBackend>: ~Copyable {
  @_semantics("tarwin.context.any")
  private static var readerCountMask: UInt64 { 0xffff_ffff }
  @_semantics("tarwin.context.any")
  private static var writerWaitingUnit: UInt64 { UInt64(1) << 32 }
  @_semantics("tarwin.context.any")
  private static var writerWaitingMask: UInt64 { UInt64(0x7fff_ffff) << 32 }
  @_semantics("tarwin.context.any")
  private static var writerActiveBit: UInt64 { UInt64(1) << 63 }
  @_semantics("tarwin.context.any")
  private static var maximumWriterWaiters: UInt64 { 0x7fff_ffff }

  private let backend: Backend
  private let state = KernelAtomicUInt64(0)
  private let writerOwner = KernelAtomicUInt32(0)
  private let readerGeneration = KernelAtomicUInt64(0)
  private let writerGeneration = KernelAtomicUInt64(0)
  private let readerWaiters = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init(backend: Backend) {
    self.backend = backend
  }

  @_semantics("tarwin.context.any")
  private static func readers(in state: UInt64) -> UInt64 {
    state & readerCountMask
  }

  @_semantics("tarwin.context.any")
  private static func waitingWriters(in state: UInt64) -> UInt64 {
    (state & writerWaitingMask) >> 32
  }

  // Invariant: takes the address of this lock's own state word, which lives
  // as long as the borrow of `self`; nothing is dereferenced and the value is
  // used only as an identity for the backend.
  @_semantics("tarwin.context.any")
  private borrowing func lockAddress() -> UInt {
    unsafe state.waitQueueAddress
  }

  @_semantics("tarwin.context.any")
  private borrowing func ownerToken() -> UInt32? {
    guard let token = backend.currentOwnerToken(),
      KernelMutex<Backend>.validOwnerToken(token)
    else { return nil }
    return token
  }

  /// Publish ownership evidence after winning the exclusive state bit. The
  /// preceding owner must already have retired its token while the bit still
  /// excluded this acquisition; overwriting a nonzero token would hide a
  /// handoff ordering bug rather than failing closed.
  @_semantics("tarwin.context.any")
  private borrowing func publishExclusiveOwner(_ token: UInt32) {
    let published = writerOwner.compareExchangeAcqRel(expected: 0, desired: token)
    precondition(
      published.exchanged,
      "KernelRwLock exclusive owner token was not retired before handoff")
  }

  /// Try to acquire shared ownership without sleeping. New shared ownership
  /// is refused while any writer is active or has joined the waiting writer
  /// set; that is the lock's writer-preference rule.
  @_semantics("tarwin.context.any")
  public borrowing func tryLockShared() -> Bool {
    guard let token = ownerToken() else { return false }
    while true {
      let observed = state.loadSeqCst()
      guard observed & Self.writerActiveBit == 0,
        Self.waitingWriters(in: observed) == 0,
        Self.readers(in: observed) < Self.readerCountMask
      else { return false }
      if state.compareExchangeAcqRel(expected: observed, desired: observed + 1).exchanged {
        backend.rwLockDidAcquire(
          lockAddress: lockAddress(), ownerToken: token, shared: true)
        return true
      }
    }
  }

  /// Acquire shared ownership. False means only that the scheduler boundary
  /// cannot supply a valid current-owner token; capacity exhaustion waits for
  /// an owner to leave rather than manufacturing a spurious error.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lockShared() -> Bool {
    guard let token = ownerToken() else { return false }
    var epoch = readerGeneration.loadSeqCst()
    while true {
      let observed = state.loadSeqCst()
      let open =
        observed & Self.writerActiveBit == 0
        && Self.waitingWriters(in: observed) == 0
      if open, Self.readers(in: observed) < Self.readerCountMask {
        if state.compareExchangeAcqRel(expected: observed, desired: observed + 1).exchanged {
          backend.rwLockDidAcquire(
            lockAddress: lockAddress(), ownerToken: token, shared: true)
          return true
        }
        continue
      }

      sleepReader(expectedGeneration: epoch)
      epoch = readerGeneration.loadSeqCst()
    }
  }

  /// Release one shared ownership. The scheduler registration is removed
  /// after the atomic release, so inheritance never ends before the ownership
  /// it depends on has logically ended. Caller-owned shared recursion is not
  /// a supported nested-writer upgrade path.
  @_semantics("tarwin.context.any")
  public borrowing func unlockShared() {
    guard let token = ownerToken() else {
      preconditionFailure("KernelRwLock shared unlock without a valid owner token")
    }
    while true {
      let observed = state.loadSeqCst()
      let readers = Self.readers(in: observed)
      precondition(readers != 0, "KernelRwLock shared unlock with no shared owners")
      if state.compareExchangeAcqRel(expected: observed, desired: observed - 1).exchanged {
        backend.rwLockDidRelease(
          lockAddress: lockAddress(), ownerToken: token, shared: true)
        let writers = Self.waitingWriters(in: observed)
        if readers == 1, writers != 0 {
          signalWriter()
        } else if readers == Self.readerCountMask, writers == 0 {
          // The only shared-side opening transition while other readers may
          // remain active is leaving the representable-count ceiling.
          signalReaders()
        }
        return
      }
    }
  }

  /// Try to acquire exclusive ownership without joining the waiting writer
  /// set or sleeping. A nonzero waiting-writer set makes this fail even when
  /// the lock is momentarily empty, keeping a try lock from bypassing writers that have
  /// already joined the waiting set.
  @_semantics("tarwin.context.any")
  public borrowing func tryLockExclusive() -> Bool {
    guard let token = ownerToken() else { return false }
    while true {
      let observed = state.loadSeqCst()
      guard observed == 0 else { return false }
      if state.compareExchangeAcqRel(
        expected: observed, desired: Self.writerActiveBit
      ).exchanged {
        publishExclusiveOwner(token)
        backend.rwLockDidAcquire(
          lockAddress: lockAddress(), ownerToken: token, shared: false)
        return true
      }
    }
  }

  /// Acquire exclusive ownership. A writer that cannot acquire immediately
  /// first joins the state word's exact waiting-writer set; new shared owners
  /// are excluded from that point on. False means an invalid owner token or
  /// exhaustion of the 31-bit waiting-writer encoding.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lockExclusive() -> Bool {
    guard let token = ownerToken() else { return false }
    var registered = false
    var epoch = writerGeneration.loadSeqCst()

    while true {
      let observed = state.loadSeqCst()
      let writers = Self.waitingWriters(in: observed)
      let inactive = observed & Self.writerActiveBit == 0
      let emptyOfReaders = Self.readers(in: observed) == 0
      let mayUseEmptyLock = writers == 0 || registered

      if inactive, emptyOfReaders, mayUseEmptyLock {
        var desired = observed | Self.writerActiveBit
        if registered {
          precondition(writers != 0, "KernelRwLock writer registration lost")
          desired -= Self.writerWaitingUnit
        }
        if state.compareExchangeAcqRel(expected: observed, desired: desired).exchanged {
          publishExclusiveOwner(token)
          backend.rwLockDidAcquire(
            lockAddress: lockAddress(), ownerToken: token, shared: false)
          return true
        }
        continue
      }

      if !registered {
        guard writers < Self.maximumWriterWaiters else { return false }
        if state.compareExchangeAcqRel(
          expected: observed, desired: observed + Self.writerWaitingUnit
        ).exchanged {
          registered = true
        }
        continue
      }

      sleepWriter(expectedGeneration: epoch)
      epoch = writerGeneration.loadSeqCst()
    }
  }

  /// Acquire exclusive ownership using the conventional unqualified name.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lock() -> Bool { lockExclusive() }

  /// Release exclusive ownership. The owner token is validated and retired
  /// while the exclusive-active bit still excludes every successor. Clearing
  /// it only after that bit would open a handoff race: a successor could
  /// acquire the state word and publish its token before the predecessor's
  /// trailing compare-exchange, which would then either erase the successor's
  /// ownership evidence or panic on a correct handoff. The state word remains
  /// the only mutual-exclusion transition; scheduler release metadata is still
  /// reported only after that transition.
  @_semantics("tarwin.context.any")
  public borrowing func unlockExclusive() {
    guard let token = ownerToken() else {
      preconditionFailure("KernelRwLock exclusive unlock without a valid owner token")
    }
    let retired = writerOwner.compareExchangeAcqRel(expected: token, desired: 0)
    precondition(retired.exchanged, "KernelRwLock exclusive unlock by a non-owner")

    while true {
      let observed = state.loadSeqCst()
      precondition(
        observed & Self.writerActiveBit != 0,
        "KernelRwLock exclusive unlock while no writer is active")
      if state.compareExchangeAcqRel(
        expected: observed, desired: observed & ~Self.writerActiveBit
      ).exchanged {
        backend.rwLockDidRelease(
          lockAddress: lockAddress(), ownerToken: token, shared: false)
        if Self.waitingWriters(in: observed) != 0 {
          signalWriter()
        } else {
          signalReaders()
        }
        return
      }
    }
  }

  /// Release exclusive ownership using the conventional unqualified name.
  @_semantics("tarwin.context.any")
  public borrowing func unlock() { unlockExclusive() }

  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.sleepable")
  private borrowing func sleepReader(expectedGeneration: UInt64) {
    _ = readerWaiters.wrappingAddSeqCst(1)
    if readerGeneration.loadSeqCst() == expectedGeneration {
      _ = unsafe backend.waitRW(
        lockAddress: lockAddress(),
        wordAddress: readerGeneration.waitQueueAddress,
        expected: expectedGeneration)
    }
    _ = readerWaiters.wrappingSubAcqRel(1)
  }

  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.sleepable")
  private borrowing func sleepWriter(expectedGeneration: UInt64) {
    if writerGeneration.loadSeqCst() == expectedGeneration {
      _ = unsafe backend.waitRW(
        lockAddress: lockAddress(),
        wordAddress: writerGeneration.waitQueueAddress,
        expected: expectedGeneration)
    }
  }

  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  private borrowing func signalWriter() {
    _ = writerGeneration.wrappingAddSeqCst(1)
    _ = unsafe backend.wake(wordAddress: writerGeneration.waitQueueAddress, count: 1)
  }

  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  private borrowing func signalReaders() {
    _ = readerGeneration.wrappingAddSeqCst(1)
    guard readerWaiters.loadSeqCst() != 0 else { return }
    _ = unsafe backend.wake(wordAddress: readerGeneration.waitQueueAddress, count: UInt32.max)
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withSharedLock<R: ~Copyable>(_ body: () -> R) -> R? {
    guard lockShared() else { return nil }
    defer { unlockShared() }
    return body()
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withExclusiveLock<R: ~Copyable>(_ body: () -> R) -> R? {
    guard lockExclusive() else { return nil }
    defer { unlockExclusive() }
    return body()
  }
}
