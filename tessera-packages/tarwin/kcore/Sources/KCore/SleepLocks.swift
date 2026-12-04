import Builtin

/// Scheduler boundary for sleeping kernel locks. kcore owns the mutex word
/// state machine; the scheduler owns thread identity, runnability, bounded
/// processor relaxation, atomic queueing and priority propagation.
///
/// An owner token is a nonzero thread identity in bits [30:0]. The
/// implementation chooses the token and guarantees that no two live threads
/// share one. Bit 31 is reserved for the waiters flag, so token zero and
/// tokens outside that range are invalid rather than silently truncatable.
///
/// `wait32` and `wait64` are the critical atomicity boundary: they may block
/// only if the addressed word still equals `expected` at the instant the
/// current thread is queued. A 32-bit wait names the owner token encoded in
/// that word; while queued the scheduler applies the waiter's scheduling
/// priority to that owner according to its priority-inheritance rules. A
/// 64-bit wait carries no owner token because generation and condition words
/// do not encode one owner. Every waiter must wake after a matching `wake`
/// even though the woken thread then races normally for ownership or re-reads
/// its condition. Returning false means the value changed (or the wait was
/// interrupted by a scheduler-defined primitive) without sleeping through the
/// state transition.
public protocol KernelSleepLockBackend {
  @_semantics("tarwin.context.any")
  func currentOwnerToken() -> UInt32?
  @_semantics("tarwin.context.any")
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool
  @_semantics("tarwin.context.any")
  func spinPause()
  @_semantics("tarwin.context.sleepable")
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool
  @_semantics("tarwin.context.sleepable")
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool
  @_semantics("tarwin.context.any")
  func wake(wordAddress: UInt, count: UInt32) -> UInt32
}

/// Tarwin §15.1 sleeping mutex. The word layout is the §15.2 PI-capable shape:
/// low 31 bits hold the nonzero owner token and bit 31 records that a waiter
/// has committed to the scheduler queue path. Ownership transfer itself is
/// never encoded in a waiter: wakeups retry acquisition, preventing a wake or
/// owner death ordering bug from becoming an ownership leak.
///
/// The lock adaptively spins only while scheduler evidence says the owner can
/// run. It then commits the waiters bit before calling the atomic sleep
/// boundary, so an unlock cannot pass between publishing demand and queueing
/// without making the expected word stale. The separate waiter count is
/// incremented before every queue attempt and decremented when that attempt
/// returns. An acquisition that finds the demand bit set clears it only when
/// that count is zero; otherwise the bit survives ownership, so the next
/// unlock wakes one of the waiters still sleeping. This wake chain is what a
/// single bit cannot represent by itself: a woken waiter that wins the race
/// must not erase the demand of the waiters that lost it. All operations are
/// fixed-storage and allocate nothing.
public struct KernelMutex<Backend: KernelSleepLockBackend>: ~Copyable {
  @_semantics("tarwin.context.any")
  private static var waitersBit: UInt32 { 0x8000_0000 }
  @_semantics("tarwin.context.any")
  private static var ownerMask: UInt32 { 0x7fff_ffff }
  @_semantics("tarwin.context.any")
  private static var adaptiveSpinLimit: Int { 64 }

  private let backend: Backend
  private let state = KernelAtomicUInt32(0)
  private let waiterCount = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init(backend: Backend) {
    self.backend = backend
  }

  @_semantics("tarwin.context.any")
  public static func validOwnerToken(_ token: UInt32) -> Bool {
    token != 0 && token & Self.waitersBit == 0
  }

  @_semantics("tarwin.context.any")
  private func ownerToken() -> UInt32? {
    guard let token = backend.currentOwnerToken(), Self.validOwnerToken(token)
    else { return nil }
    return token
  }

  /// Demand still represented in the state word. The count is consulted only
  /// once the bit is set, keeping an uncontended acquire to the state word
  /// itself. A count of zero means every thread that published the bit is
  /// awake again; a thread incrementing it concurrently has not slept yet and
  /// will publish demand again before it can sleep.
  @_semantics("tarwin.context.any")
  private borrowing func demandBits(in observed: UInt32) -> UInt32 {
    let published = observed & Self.waitersBit
    guard published != 0 else { return 0 }
    return waiterCount.loadSeqCst() == 0 ? 0 : published
  }

  /// Try to acquire without spinning or sleeping.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    guard let token = ownerToken() else { return false }
    let observed = state.loadAcquire()
    guard observed & Self.ownerMask == 0 else { return false }
    return state.compareExchangeAcqRel(
      expected: observed, desired: token | demandBits(in: observed)).exchanged
  }

  /// Whether the calling thread owns the mutex. Ownership has one source of
  /// truth: the mutex word itself. Recursive-entry decisions must not keep a
  /// second owner record that can disagree with it.
  @_semantics("tarwin.context.any")
  public borrowing func isHeldByCurrentThread() -> Bool {
    guard let token = ownerToken() else { return false }
    return (state.loadAcquire() & Self.ownerMask) == token
  }

  /// Acquire the mutex, returning false only when the scheduler boundary cannot
  /// supply a valid current-owner token. Recursive locking is a caller bug.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lock() -> Bool {
    guard let token = ownerToken() else { return false }

    for _ in 0..<Self.adaptiveSpinLimit {
      let observed = state.loadAcquire()
      let owner = observed & Self.ownerMask
      if owner == 0 {
        if state.compareExchangeAcqRel(
          expected: observed, desired: token | demandBits(in: observed)
        ).exchanged {
          return true
        }
        continue
      }
      precondition(owner != token, "KernelMutex locked recursively")
      guard backend.ownerCanSpin(owner) else { break }
      backend.spinPause()
    }

    while true {
      let observed = state.loadSeqCst()
      let owner = observed & Self.ownerMask
      if owner == 0 {
        if state.compareExchangeAcqRel(
          expected: observed, desired: token | demandBits(in: observed)
        ).exchanged {
          return true
        }
        continue
      }
      precondition(owner != token, "KernelMutex locked recursively")

      var expected = observed
      if observed & Self.waitersBit == 0 {
        let published = state.compareExchangeSeqCst(
          expected: observed, desired: observed | Self.waitersBit)
        guard published.exchanged else { continue }
        expected = observed | Self.waitersBit
      }

      _ = waiterCount.wrappingAddSeqCst(1)
      _ = unsafe backend.wait32(
        wordAddress: state.waitQueueAddress, expected: expected, ownerToken: owner)
      _ = waiterCount.wrappingSubAcqRel(1)
    }
  }

  /// Release the mutex. Bit 31 remains set in the free word while it represents
  /// demand: it is a chain token, not ownership. A woken waiter clears it when
  /// the exact count says every waiter is awake, and preserves it while other
  /// waiters can still be asleep, so one wake is chained through each ownership
  /// transfer. No separate handoff owner exists and no waiter's identity is
  /// forged by the unlocking thread.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    guard let token = ownerToken() else {
      preconditionFailure("KernelMutex unlocked without a valid owner token")
    }
    while true {
      let observed = state.loadSeqCst()
      precondition(
        observed & Self.ownerMask == token,
        "KernelMutex unlocked by a non-owner")
      if state.compareExchangeAcqRel(
        expected: observed, desired: observed & Self.waitersBit
      ).exchanged {
        if observed & Self.waitersBit != 0 {
          _ = unsafe backend.wake(wordAddress: state.waitQueueAddress, count: 1)
        }
        return
      }
    }
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withLock<R: ~Copyable>(_ body: () -> R) -> R? {
    guard lock() else { return nil }
    defer { unlock() }
    return body()
  }
}

extension KernelAtomicUInt32 {
  /// Stable address of the backing word, for the scheduler's wait-on-address
  /// table. The containing lock object must remain pinned for the entire time
  /// a thread can queue on it; this address carries no lifetime ownership and
  /// must never be dereferenced directly outside the scheduler's atomic-word
  /// implementation.
  // Invariant: Takes the address of this atomic's own storage word and converts
  // it to an integer; nothing is dereferenced. The address is meaningful only
  // while the atomic is pinned, which the caller of this `@unsafe` property
  // vouches.
  @_semantics("tarwin.context.any")
  @unsafe public var waitQueueAddress: UInt {
    unsafe UInt(bitPattern: UnsafeMutablePointer<UInt32>(Builtin.addressOfRawLayout(self)))
  }
}

extension KernelAtomicUInt64 {
  /// Stable address of the backing word, for the scheduler's wait-on-address
  /// table. The containing object must remain pinned for the entire time a
  /// thread can queue on it; this address carries no lifetime ownership and
  /// must never be dereferenced directly outside the scheduler's atomic-word
  /// implementation.
  // Invariant: Takes the address of this atomic's own storage word and converts
  // it to an integer; nothing is dereferenced. The address is meaningful only
  // while the atomic is pinned, which the caller of this `@unsafe` property
  // vouches.
  @_semantics("tarwin.context.any")
  @unsafe public var waitQueueAddress: UInt {
    unsafe UInt(bitPattern: UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self)))
  }
}
