/// Result of leaving a scheduler wait. `signalled` means the watched word
/// changed or the scheduler wake path ran; it never means the caller's
/// higher-level condition is true. `interrupted` means the backend's
/// scheduler-defined interruption primitive ended the wait before such a
/// transition. Callers always revalidate their condition under the lock or
/// ordering discipline that protects it.
public enum KernelWaitOutcome: UInt8, Equatable, Sendable {
  case signalled = 0
  case interrupted = 1
}

/// Tarwin §15.1 one-shot completion. The completion is fixed storage and
/// allocate-free; the only transition is incomplete to complete. Completion
/// is release-published before wakeups so a woken thread observes every write
/// the completer ordered before `complete`.
///
/// There is deliberately no reset operation: resetting a completion creates
/// an ABA ambiguity for threads that were already committed to the scheduler
/// queue. A composition that needs another epoch uses another fixed
/// completion object. A seq-cst waiter count uses the same race proof as
/// `KernelWaitQueue` to avoid wake-table work when no thread can be asleep.
public struct KernelCompletion<Backend: KernelSleepLockBackend>: ~Copyable {
  private let backend: Backend
  private let state = KernelAtomicUInt64(0)
  private let waiterCount = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init(backend: Backend) {
    self.backend = backend
  }

  @_semantics("tarwin.context.any")
  public borrowing func isComplete() -> Bool {
    state.loadAcquire() != 0
  }

  /// Complete the object and wake every waiter. The Boolean is true exactly
  /// for the first completion; later calls are harmless no-ops so a racing
  /// teardown path cannot complete one logical event twice.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  public borrowing func complete() -> Bool {
    guard state.compareExchangeSeqCst(expected: 0, desired: 1).exchanged else {
      return false
    }
    if waiterCount.loadSeqCst() != 0 {
      _ = unsafe backend.wake(wordAddress: state.waitQueueAddress, count: UInt32.max)
    }
    return true
  }

  /// Sleep until completion or scheduler interruption. The atomic wait
  /// boundary compares the still-incomplete word at queue time, closing the
  /// race with a completion and wake that occur between the first load and
  /// queueing.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.sleepable")
  public borrowing func wait() -> KernelWaitOutcome {
    _ = waiterCount.wrappingAddSeqCst(1)
    var outcome = KernelWaitOutcome.interrupted
    while true {
      if state.loadSeqCst() != 0 {
        outcome = .signalled
        break
      }
      let slept = unsafe backend.wait64(wordAddress: state.waitQueueAddress, expected: 0)
      if state.loadSeqCst() != 0 {
        outcome = .signalled
        break
      }
      guard slept else { break }
      // A compliant backend reports true only after a matching wake. Wake is
      // issued only after completion, so the load above normally returns now;
      // looping keeps the state machine exact even across scheduler-defined
      // spurious wakeups.
    }
    _ = waiterCount.wrappingSubAcqRel(1)
    return outcome
  }
}

/// Tarwin §15.1 wait queue: a fixed-storage condition-notification primitive
/// over a monotonically advancing 64-bit generation word. kcore intentionally
/// does not interpret the condition. The caller checks the condition under
/// its own synchronization, samples `generation` in that same serialization,
/// releases that synchronization, and waits on the sample. The signaler
/// changes the condition first and then advances the generation. Because the
/// scheduler waits only while the word still equals the sample, a signal in
/// either race direction is observed instead of slept through.
///
/// A separate seq-cst waiter count is only a wake avoidance hint. Waiters
/// increment it before loading the generation and decrement it after leaving
/// the backend; signalers increment the generation before loading it. The
/// seq-cst total order makes the race exact: either the waiter observes the
/// new generation and never sleeps, or the signaler observes the waiter and
/// issues a wake. An overestimate is transient and costs only an extra wake.
///
/// The generation wraps only after 2^64 signals; it is not a reusable small
/// sequence number. Wakeups are not completion evidence: `signalled` means
/// only that the caller must re-evaluate the condition.
public struct KernelWaitQueue<Backend: KernelSleepLockBackend>: ~Copyable {
  private let backend: Backend
  private let state = KernelAtomicUInt64(0)
  private let waiterCount = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init(backend: Backend) {
    self.backend = backend
  }

  /// The current condition epoch. Sample this while holding the serialization
  /// under which the protected condition was found false.
  @_semantics("tarwin.context.any")
  public borrowing func generation() -> UInt64 {
    state.loadAcquire()
  }

  /// Advance the condition epoch and wake at most one waiter. The generation
  /// advances even when no thread is currently asleep; this is what makes a
  /// signal between condition evaluation and queueing visible without a
  /// waiters bit or allocation. Returns the scheduler's wake count.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  public borrowing func wakeOne() -> UInt32 {
    _ = state.wrappingAddSeqCst(1)
    guard waiterCount.loadSeqCst() != 0 else { return 0 }
    return unsafe backend.wake(wordAddress: state.waitQueueAddress, count: 1)
  }

  /// Advance the condition epoch and wake every currently queued waiter.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.any")
  public borrowing func wakeAll() -> UInt32 {
    _ = state.wrappingAddSeqCst(1)
    guard waiterCount.loadSeqCst() != 0 else { return 0 }
    return unsafe backend.wake(wordAddress: state.waitQueueAddress, count: UInt32.max)
  }

  /// Sleep while the queue remains in `expectedGeneration`. A different
  /// generation is already a signal and never sleeps. A false return from the
  /// backend with an unchanged generation is scheduler interruption; any
  /// other exit requires re-evaluation and is reported as signalled.
  // Invariant: The word address handed to the backend is that of this lock's
  // own atomic word, which lives as long as the borrow of `self` this call
  // holds; the backend uses it only as a wait-queue key and for the compare it
  // documents.
  @_semantics("tarwin.context.sleepable")
  public borrowing func wait(expectedGeneration: UInt64) -> KernelWaitOutcome {
    _ = waiterCount.wrappingAddSeqCst(1)
    let observed = state.loadSeqCst()
    var outcome = KernelWaitOutcome.signalled
    if observed == expectedGeneration {
      let slept = unsafe backend.wait64(wordAddress: state.waitQueueAddress, expected: observed)
      if state.loadSeqCst() == expectedGeneration, !slept {
        outcome = .interrupted
      }
    }
    _ = waiterCount.wrappingSubAcqRel(1)
    return outcome
  }
}
