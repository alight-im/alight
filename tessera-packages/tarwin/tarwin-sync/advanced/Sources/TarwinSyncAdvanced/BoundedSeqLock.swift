import Synchronization
import TarwinSync

/// How a bounded sequence-lock read obtained a consistent snapshot.
public enum SeqLockReadPath: Equatable, Sendable {
  /// The even/odd sequence protocol alone proved the copied data consistent.
  case sequence
  /// The retry bound was exhausted, so the reader excluded writers for one
  /// short copy. This is the liveness fallback, not the fast path.
  case locked
}

/// A completed sequence-lock read. `retries` counts complete read attempts
/// that lost to a writer before the successful attempt; an odd first sequence
/// sample is an attempt too, because the reader observed publication in
/// progress and had to turn around.
public struct SeqLockRead<Value>: Sendable where Value: Sendable {
  public let value: Value
  public let path: SeqLockReadPath
  public let retries: UInt32

  @_semantics("tarwin.context.any")
  public init(value: Value, path: SeqLockReadPath, retries: UInt32) {
    self.value = value
    self.path = path
    self.retries = retries
  }
}

public enum SeqLockProbe<Value>: Sendable where Value: Sendable {
  case read(SeqLockRead<Value>)
  /// `retryLimit` attempts lost to writers and no fallback was requested.
  case unstable(retries: UInt32)
}

/// Read-mostly sequence lock with a bounded-reader completion rule.
///
/// `KernelSeqLock` states the seqlock primitive: writers serialize, publish an
/// odd sequence before mutation and the next even sequence after it, while
/// readers copy without writing and validate their sequence. This advanced
/// form keeps exactly that synchronization protocol and adds the missing
/// retry edge: after a caller-chosen number of losses the reader may take the
/// writer gate for its copy. A stream of writers cannot keep such a reader in
/// the sequence-retry loop forever, while an uncontended or rarely contended
/// read is still lock-free and writes no shared state. Acquisition of the
/// gate itself follows `KernelSpinLock`'s short-section spinning rules; this
/// type does not turn the fallback into a fair sleeping lock.
///
/// The fallback is serialized with writers rather than being a second copy
/// race. Once the gate is held no writer can be between `writeBegin` and
/// `writeEnd`, so the sequence is even and stable for the copy. The body runs
/// inside a spin critical section and therefore has the same obligations as
/// any seqlock reader body plus the spinlock's bounded-work rule: copy out the
/// data, do not retain references into it, never sleep and never acquire this
/// lock recursively.
///
/// Writers are not reentrant. A reader fallback must not be requested by a
/// context already writing this lock.
public struct KernelBoundedSeqLock: ~Copyable, Sendable {
  private let sequence = Atomic<UInt64>(0)
  private let writerGate = KernelSpinLock(class: .seqLockWriter)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Begin the serialized write section. The odd store is release-ordered so
  /// a reader that observes it cannot use data from before the writer entry as
  /// a snapshot of the write section.
  @_semantics("tarwin.context.any")
  public borrowing func writeBegin() {
    writerGate.lock()
    let value = sequence.load(ordering: .acquiring)
    sequence.store(value &+ 1, ordering: .releasing)
  }

  /// End the serialized write section. Publication of the even sequence is
  /// ordered before the gate release; a fallback reader that subsequently
  /// takes the gate cannot observe a half-published sequence.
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

  /// Interrupt-masking writer entry for a writer whose data can be touched by
  /// interrupt-level readers. The caller owns the architecture mask operation
  /// and supplies the matching restore to `writeEndInterrupts`.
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

  /// A stable sequence value to copy against, or nil while a writer is in its
  /// publication section.
  @_semantics("tarwin.context.any")
  public borrowing func readBegin() -> UInt64? {
    let value = sequence.load(ordering: .acquiring)
    return value & 1 == 0 ? value : nil
  }

  @_semantics("tarwin.context.any")
  public borrowing func readValidate(_ begin: UInt64) -> Bool {
    begin & 1 == 0 && sequence.load(ordering: .acquiring) == begin
  }

  /// The current raw sequence. This is diagnostic-only; synchronization uses
  /// `readBegin` and `readValidate` so both samples have acquire ordering.
  @_semantics("tarwin.context.any")
  public borrowing func rawSequence() -> UInt64 {
    sequence.load(ordering: .acquiring)
  }

  /// Exclude writers for one bounded copy without publishing either side of a
  /// write sequence. This is the seqlock reader's starvation fallback. It is
  /// not a reader-writer lock fast path: callers use it only after the retry
  /// bound or inside an implementation of that bound, and the body remains a
  /// short non-sleeping copy.
  @_semantics("tarwin.context.any")
  public borrowing func withReaderExclusion<R: ~Copyable>(_ body: () -> R) -> R {
    writerGate.lock()
    defer { writerGate.unlock() }
    return body()
  }

  /// Copy under the sequence protocol, falling back after `retryLimit` losses.
  /// A limit of zero chooses the locked copy immediately, which is the correct
  /// form for a rare reader that must not write shared state but whose copy is
  /// already known to be behind a writer stream.
  @_semantics("tarwin.context.any")
  public borrowing func read<Value: Sendable>(
    retryLimit: UInt32, copy body: () -> Value
  ) -> SeqLockRead<Value> {
    var retries: UInt32 = 0
    while retries < retryLimit {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) {
          return SeqLockRead(value: value, path: .sequence, retries: retries)
        }
      }
      retries &+= 1
    }

    return withReaderExclusion {
      let begin = sequence.load(ordering: .acquiring)
      // The gate serializes every writer. writeEnd publishes even before it
      // releases the gate, so an odd sequence here would violate the writer
      // protocol rather than describe a race this copy must tolerate.
      assert(begin & 1 == 0)
      let value = body()
      // Same invariant: no writer can enter while this fallback holds the gate.
      assert(readValidate(begin))
      return SeqLockRead(value: value, path: .locked, retries: retries)
    }
  }

  /// The bounded read without its liveness fallback. This is for an operation
  /// that would rather fail and let its caller choose another algorithm than
  /// exclude writers; it is not the ordinary blocking read.
  @_semantics("tarwin.context.any")
  public borrowing func probe<Value: Sendable>(
    retryLimit: UInt32, copy body: () -> Value
  ) -> SeqLockProbe<Value> {
    var retries: UInt32 = 0
    while retries < retryLimit {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) {
          return .read(SeqLockRead(value: value, path: .sequence, retries: retries))
        }
      }
      retries &+= 1
    }
    return .unstable(retries: retries)
  }
}

