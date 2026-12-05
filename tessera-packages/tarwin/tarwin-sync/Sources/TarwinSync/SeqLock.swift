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
    writerGate.lock()
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .releasing)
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
    let ticket = writerGate.lockInterrupts(mask: mask)
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .releasing)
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
    writeBegin()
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
    let ticket = writeBeginInterrupts(mask: mask)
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
    begin & 1 == 0 && sequence.load(ordering: .acquiring) == begin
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
