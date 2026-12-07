import Builtin
import Synchronization

/// Read-mostly sequence lock. Writers serialize with an integral spinlock and
/// publish odd/even sequence numbers; readers never write or block and retry
/// when the sequence changed or was odd.
///
/// A writer gate shared with interrupt context must use `writeBeginInterrupts`
/// and `writeEndInterrupts` or `withWriteInterrupts`; the unmasked writer forms
/// are for callers that already hold outer interrupt exclusion. Readers take
/// no gate and need no mask.
public struct KernelSeqLock: ~Copyable, Sendable {
  private let sequence = Atomic<UInt64>(0)
  private let writerGate = KernelSpinLock(class: .seqLockWriter)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public borrowing func writeBegin() {
    writeBegin(pause: {})
  }

  /// Begin a serialized write with the caller's architecture relaxation hint
  /// in the writer-gate FIFO wait. The hint never changes writer order and is
  /// not invoked when the gate is immediately acquired; it must be bounded,
  /// non-sleeping and unable to enter synchronization.
  @_semantics("tarwin.context.any")
  public borrowing func writeBegin(pause: () -> Void) {
    writerGate.lock(pause: pause)
    let value = sequence.load(ordering: .acquiring)
    // A store alone — even a sequentially consistent one — does not stop a
    // payload write inside the section from being reordered ahead of the odd
    // publication, because store orderings constrain only the accesses that
    // precede them. The acquire-release fence behind the store orders both
    // ways: the odd publication stays ahead of every payload write of the
    // section, so no reader can validate a torn payload against the still
    // even sequence.
    sequence.store(value &+ 1, ordering: .sequentiallyConsistent)
    Builtin.fence_acqrel()
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeEnd() {
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .releasing)
    writerGate.unlock()
  }

  /// Interrupt-safe writer entry for a writer gate shared with interrupt
  /// context. The caller's architecture mask runs before the gate is taken;
  /// the returned token belongs to `writeEndInterrupts`, whose restore runs
  /// only after the even sequence publication and gate release. Readers keep
  /// their lock-free fast path and need no mask.
  @_semantics("tarwin.context.any")
  public borrowing func writeBeginInterrupts(mask: () -> UInt64) -> SpinInterruptTicket {
    writeBeginInterrupts(mask: mask, pause: {})
  }

  /// Interrupt-safe writer entry with the architecture relaxation hint inside
  /// the masked writer-gate wait. The hint follows `KernelSpinLock`'s masked
  /// pause contract and never changes sequence or FIFO writer order.
  @_semantics("tarwin.context.any")
  public borrowing func writeBeginInterrupts(
    mask: () -> UInt64, pause: () -> Void
  ) -> SpinInterruptTicket {
    let ticket = writerGate.lockInterrupts(mask: mask, pause: pause)
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .sequentiallyConsistent)
    Builtin.fence_acqrel()
    return ticket
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeEndInterrupts(
    _ ticket: SpinInterruptTicket, restore: (UInt64) -> Void
  ) {
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .releasing)
    writerGate.unlockInterrupts(ticket, restore: restore)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(_ body: () throws -> R) rethrows -> R {
    try withWrite(pause: {}, body)
  }

  /// Scoped write using the caller's architecture relaxation hint if writer
  /// admission has to wait. The hint is outside the protected body and never
  /// becomes part of the payload publication protocol.
  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(
    pause: () -> Void, _ body: () throws -> R
  ) rethrows -> R {
    writeBegin(pause: pause)
    defer { writeEnd() }
    return try body()
  }

  /// Interrupt-safe scoped write. The body and both sequence publications
  /// are inside the masked writer-gate section; the exact interrupt state is
  /// restored even when the body throws.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteInterrupts<R: ~Copyable>(
    mask: () -> UInt64, restore: (UInt64) -> Void, _ body: () throws -> R
  ) rethrows -> R {
    try withWriteInterrupts(mask: mask, pause: {}, restore: restore, body)
  }

  /// Interrupt-safe scoped write with the architecture relaxation hint in a
  /// contended writer-gate wait. The hint runs before ownership, with
  /// interrupts masked, and never shapes or delays the body itself.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteInterrupts<R: ~Copyable>(
    mask: () -> UInt64, pause: () -> Void, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> R {
    let ticket = writeBeginInterrupts(mask: mask, pause: pause)
    defer { writeEndInterrupts(ticket, restore: restore) }
    return try body()
  }

  /// Returns nil while a writer is publishing.
  @_semantics("tarwin.context.any")
  public borrowing func readBegin() -> UInt64? {
    let value = sequence.load(ordering: .acquiring)
    return value & 1 == 0 ? value : nil
  }

  @_semantics("tarwin.context.any")
  public borrowing func readValidate(_ begin: UInt64) -> Bool {
    // The validation load must stay behind the payload copies it validates.
    // An acquire load alone cannot promise that: it constrains only the
    // accesses after it, so a slow payload copy could sink below the
    // validation and read outside the writer-free window the comparison
    // proves. The sequentially consistent fence is the two-way edge (the
    // canonical use named in kcore's memory-ordering documentation).
    Builtin.fence_seqcst()
    return begin & 1 == 0 && sequence.load(ordering: .acquiring) == begin
  }

  /// Execute a read retry loop. The body must copy out every field it uses;
  /// it must not retain references into the protected data.
  @_semantics("tarwin.context.any")
  public borrowing func read<R: Equatable>(_ body: () -> R) -> R {
    while true {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) { return value }
      }
    }
  }
}
