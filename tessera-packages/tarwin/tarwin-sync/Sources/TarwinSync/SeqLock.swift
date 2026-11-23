import Synchronization

/// Read-mostly sequence lock. Writers serialize with an integral spinlock and
/// publish odd/even sequence numbers; readers never write or block and retry
/// when the sequence changed or was odd.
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

  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(_ body: () throws -> R) rethrows -> R {
    writeBegin()
    defer { writeEnd() }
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
