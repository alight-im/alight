import TarwinSync
import TarwinSyncAdvanced

/// Hosted fixed-storage owner of one read-mostly payload protected by a
/// `KernelSeqLock`.
///
/// The kernel sequence lock deliberately has no allocation or payload storage
/// of its own: a composition places the odd/even publication protocol around
/// memory it already owns. This hosted owner is that composition for one
/// value. The value cell is initialized before publication use, stays pinned
/// for the owner's lifetime and is deinitialized only when the owner is
/// released. Every mutation convenience enters the lock's serialized writer
/// section; every read convenience copies or projects the cell inside the
/// sequence validation window.
///
/// The primitive remains exposed for a composition that needs manual
/// begin/end evidence or that uses the same lock to protect additional
/// storage. Doing so carries the upstream contract exactly: writers are not
/// reentrant, reader bodies copy rather than retain references, a writer gate
/// shared with interrupt context uses the interrupt forms, and no operation
/// may still be in flight when the owner is released.
public final class HostedSeqLock<Value: Sendable>: @unchecked Sendable {
  private let payload: HostedStorageCell<Value>
  public let lock: KernelSeqLock

  public init(_ initialValue: Value) {
    payload = HostedStorageCell(initialValue)
    lock = KernelSeqLock()
  }

  /// Copy or project the payload through the primitive's lock-free read
  /// retry loop. `body` runs zero or more times until one invocation is
  /// validated, so it must be pure with respect to the payload snapshot it
  /// receives and must copy out every value it returns.
  public func read<Snapshot: Sendable>(
    copy body: (borrowing Value) -> Snapshot
  ) -> Snapshot {
    lock.read { body(payload.pointer.pointee) }
  }

  /// Copy the complete payload through the lock-free read retry loop.
  public func read() -> Value {
    read { $0 }
  }

  /// Mutate the pinned payload inside the serialized writer section. The
  /// body is the complete writer critical section: it must be short,
  /// non-sleeping and must not re-enter this lock.
  public func write<R: ~Copyable>(
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWrite {
      try body(&payload.pointer.pointee)
    }
  }

  /// Mutate with the caller's architecture relaxation hint in a contended
  /// writer-gate wait. The hint never shapes the payload mutation itself and
  /// is silent when writer admission is immediate.
  public func write<R: ~Copyable>(
    pause: () -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWrite(pause: pause) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Replace the complete payload in one writer publication.
  public func replace(with value: Value) {
    write { $0 = value }
  }

  /// Replace the complete payload with caller-shaped writer-gate waiting.
  public func replace(with value: Value, pause: () -> Void) {
    write(pause: pause) { $0 = value }
  }

  /// Interrupt-safe payload mutation. Masking precedes writer-gate
  /// admission, both sequence publications and the mutation are inside the
  /// masked section, and the exact token is restored after gate release even
  /// when the body throws.
  public func writeInterrupts<R: ~Copyable>(
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWriteInterrupts(mask: mask, restore: restore) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Interrupt-safe mutation with the architecture relaxation hint inside a
  /// contended masked writer-gate wait.
  public func writeInterrupts<R: ~Copyable>(
    mask: () -> UInt64,
    pause: () -> Void,
    restore: (UInt64) -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWriteInterrupts(mask: mask, pause: pause, restore: restore) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Interrupt-safe replacement of the complete payload.
  public func replaceInterrupts(
    with value: Value,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) {
    writeInterrupts(mask: mask, restore: restore) { $0 = value }
  }
}

/// Hosted fixed-storage owner of one read-mostly payload protected by a
/// starvation-bounded `KernelBoundedSeqLock`.
///
/// The owner pins one payload cell for exactly the object lifetime and makes
/// the advanced lock's complete retry policy available at that payload
/// boundary. Ordinary reads first use the sequence protocol without writing
/// shared state; after the caller's retry bound they may take the writer gate
/// for one short copy, so a stream of writers cannot starve the operation.
/// Probe forms deliberately omit that fallback and report instability to the
/// caller instead.
///
/// As with `HostedSeqLock`, the primitive remains exposed for manual
/// composition evidence. The upstream writer, interruption, destruction and
/// bounded-copy contracts are unchanged.
public final class HostedBoundedSeqLock<Value: Sendable>: @unchecked Sendable {
  private let payload: HostedStorageCell<Value>
  public let lock: KernelBoundedSeqLock

  public init(_ initialValue: Value) {
    payload = HostedStorageCell(initialValue)
    lock = KernelBoundedSeqLock()
  }

  /// Copy or project the payload with the sequence fast path and the
  /// writer-excluding starvation fallback after `retryLimit` losses.
  public func read<Snapshot: Sendable>(
    retryLimit: UInt32,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.read(retryLimit: retryLimit) {
      body(payload.pointer.pointee)
    }
  }

  /// Bounded payload read whose terminal writer-excluding fallback uses the
  /// caller's architecture relaxation hint if the gate is contended.
  public func read<Snapshot: Sendable>(
    retryLimit: UInt32,
    gatePause: () -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.read(retryLimit: retryLimit, gatePause: gatePause) {
      body(payload.pointer.pointee)
    }
  }

  /// Bounded payload read with caller-shaped backoff between lost sequence
  /// attempts. Backoff never runs on the uncontended fast path or after the
  /// final permitted loss.
  public func read<Snapshot: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.read(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Bounded payload read with separate shaping for sequence-loss backoff
  /// and terminal writer-gate admission.
  public func read<Snapshot: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    gatePause: () -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.read(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause,
      gatePause: gatePause
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Copy the complete payload through the bounded sequence read.
  public func read(retryLimit: UInt32) -> SeqLockRead<Value> {
    read(retryLimit: retryLimit) { $0 }
  }

  /// Interrupt-safe bounded copy or projection. The sequence fast path is
  /// unchanged and never masks; only the terminal writer-excluding fallback
  /// enters the exact mask/restore interval.
  public func readInterrupts<Snapshot: Sendable>(
    retryLimit: UInt32,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.readInterrupts(
      retryLimit: retryLimit,
      mask: mask,
      restore: restore
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Interrupt-safe bounded read with caller-shaped writer-gate admission in
  /// the terminal fallback.
  public func readInterrupts<Snapshot: Sendable>(
    retryLimit: UInt32,
    gatePause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.readInterrupts(
      retryLimit: retryLimit,
      gatePause: gatePause,
      mask: mask,
      restore: restore
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Interrupt-safe bounded read with caller-shaped backoff between lost
  /// sequence attempts and masking only in the terminal fallback.
  public func readInterrupts<Snapshot: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.readInterrupts(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause,
      mask: mask,
      restore: restore
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Interrupt-safe bounded read with independent sequence-loss backoff and
  /// writer-gate relaxation policies.
  public func readInterrupts<Snapshot: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    gatePause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockRead<Snapshot> {
    lock.readInterrupts(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause,
      gatePause: gatePause,
      mask: mask,
      restore: restore
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Copy or project without the writer-excluding liveness fallback. A
  /// caller that exhausts the sequence retry budget receives `.unstable` and
  /// chooses its own recovery rather than excluding writers.
  public func probe<Snapshot: Sendable>(
    retryLimit: UInt32,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockProbe<Snapshot> {
    lock.probe(retryLimit: retryLimit) {
      body(payload.pointer.pointee)
    }
  }

  /// Backoff form of the fallback-free probe. Pauses occur only between lost
  /// sequence attempts, never after the final permitted loss.
  public func probe<Snapshot: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    copy body: (borrowing Value) -> Snapshot
  ) -> SeqLockProbe<Snapshot> {
    lock.probe(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause
    ) {
      body(payload.pointer.pointee)
    }
  }

  /// Copy the complete payload without the writer-excluding fallback.
  public func probe(retryLimit: UInt32) -> SeqLockProbe<Value> {
    probe(retryLimit: retryLimit) { $0 }
  }

  /// Copy the complete payload through the backoff form of the
  /// fallback-free probe.
  public func probe(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void
  ) -> SeqLockProbe<Value> {
    probe(
      retryLimit: retryLimit,
      backoff: maximumInvocations,
      pause: pause
    ) { $0 }
  }

  /// Mutate the pinned payload inside the serialized writer section. The
  /// body is the complete short non-sleeping writer critical section.
  public func write<R: ~Copyable>(
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWrite {
      try body(&payload.pointer.pointee)
    }
  }

  /// Mutate with the caller's architecture relaxation hint in a contended
  /// writer-gate wait.
  public func write<R: ~Copyable>(
    pause: () -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWrite(pause: pause) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Replace the complete bounded-seqlock payload in one publication.
  public func replace(with value: Value) {
    write { $0 = value }
  }

  /// Replace the complete payload with caller-shaped writer-gate waiting.
  public func replace(with value: Value, pause: () -> Void) {
    write(pause: pause) { $0 = value }
  }

  /// Interrupt-safe bounded-seqlock payload mutation with exact token
  /// restoration across throwing execution.
  public func writeInterrupts<R: ~Copyable>(
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWriteInterrupts(mask: mask, restore: restore) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Interrupt-safe mutation with the architecture relaxation hint inside a
  /// contended masked writer-gate wait.
  public func writeInterrupts<R: ~Copyable>(
    mask: () -> UInt64,
    pause: () -> Void,
    restore: (UInt64) -> Void,
    _ body: (inout Value) throws -> R
  ) rethrows -> R {
    try lock.withWriteInterrupts(mask: mask, pause: pause, restore: restore) {
      try body(&payload.pointer.pointee)
    }
  }

  /// Interrupt-safe replacement of the complete payload.
  public func replaceInterrupts(
    with value: Value,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) {
    writeInterrupts(mask: mask, restore: restore) { $0 = value }
  }
}
