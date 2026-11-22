import Builtin

/// A sequence lock for read-mostly kernel data in any context. Bit zero is
/// the writer-ownership bit; the remaining bits are the publication sequence.
/// Writers are therefore mutually exclusive without a second lock, while
/// readers never write shared state and never block a writer except by
/// retrying their own validation.
///
/// The protected data is not inside this type. The writer must make every data
/// update between `writeLock` and `writeUnlock`; readers must validate the
/// sequence after copying exactly the data they consume. A successful
/// validation is an acquire edge with the writer's release publication.
public struct KernelSeqLock: ~Copyable, Sendable {
  private let sequence = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Begin one read attempt. The returned token is valid only for the matching
  /// `readEnd` validation and carries no ownership of the lock itself.
  @_semantics("tarwin.context.any")
  public borrowing func readBegin(pause: () -> Void) -> UInt64 {
    while true {
      let token = sequence.loadAcquire()
      if token & 1 == 0 { return token }
      pause()
    }
  }

  /// Validate that no writer published or was publishing while the protected
  /// data was copied. The full seq-cst fence is the load/load half of the
  /// seqlock protocol: without it a weakly ordered CPU may complete the
  /// validation load before an older protected-data load and miss an
  /// overlapping writer. The following seq-cst atomic reload participates in
  /// the same total order as writers' publications.
  @_semantics("tarwin.context.any")
  public borrowing func readEnd(_ token: UInt64) -> Bool {
    guard token & 1 == 0 else { return false }
    Builtin.fence_seqcst()
    return sequence.loadSeqCst() == token
  }

  /// Copy `body`'s result inside one read transaction, retrying while a write
  /// overlaps it. `body` must be bounded and non-sleeping, and must copy out
  /// every protected value it uses; retaining references into the protected
  /// storage is outside the seqlock protocol.
  @_semantics("tarwin.context.any")
  public borrowing func withRead<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    while true {
      let token = readBegin(pause: pause)
      let result = body()
      if readEnd(token) { return result }
      pause()
    }
  }

  /// Try to become the sole writer. Success moves an even quiescent sequence
  /// to the next odd writer-owned sequence in one acquire transition.
  @_semantics("tarwin.context.any")
  public borrowing func tryWriteLock() -> Bool {
    let current = sequence.loadRelaxed()
    guard current & 1 == 0 else { return false }
    return sequence.compareExchangeAcquire(expected: current, desired: current &+ 1).exchanged
  }

  /// Become the sole writer, spinning in the caller's architecture-specific
  /// pause primitive. This lock never sleeps and never allocates.
  @_semantics("tarwin.context.any")
  public borrowing func writeLock(pause: () -> Void) {
    while !tryWriteLock() { pause() }
  }

  /// Publish the writer's update and release writer ownership. The release
  /// atomic increment is the edge that lets a successful reader validation see
  /// every write made inside the critical section.
  @_semantics("tarwin.context.any")
  public borrowing func writeUnlock() {
    let old = sequence.wrappingAddRelease(1).oldValue
    precondition(old & 1 == 1, "KernelSeqLock unlocked by a non-writer")
  }

  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    writeLock(pause: pause)
    defer { writeUnlock() }
    return body()
  }

  /// Diagnostic state for tests and debug assertions: odd means a writer owns
  /// the sequence, even means quiescent. The exact value otherwise has no
  /// ordering meaning to a caller.
  @_semantics("tarwin.context.any")
  public borrowing func isWriteLocked() -> Bool {
    sequence.loadRelaxed() & 1 != 0
  }
}
