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

/// Architecture-neutral bounded backoff for a sequence-lock retry.
///
/// The kernel's architecture port supplies the pause primitive (a bounded
/// spin-loop hint such as aarch64 `yield`/x64 `pause`, or a no-op where no
/// hint exists); this type only chooses how many times that primitive is
/// invoked for one lost read. Delays grow exponentially from one invocation
/// up to a caller-chosen cap. A caller resets the value when starting a new
/// independent retry sequence; the convenience read forms use a fresh value.
/// No jitter is added inside the kernel primitive: the callers that need
/// jitter already own a CPU or thread ordinal from which to derive it, while
/// the retry path itself remains deterministic and analyzable.
public struct SeqLockRetryBackoff: Equatable, Sendable {
  public private(set) var invocations: UInt32
  public let maximumInvocations: UInt32

  @_semantics("tarwin.context.any")
  public init(maximumInvocations: UInt32 = 64) {
    // Zero cannot mean "never pause": the operation has already lost a sequence
    // attempt and the caller asked for a shaped retry. Clamp it to the
    // smallest bounded pause rather than trapping in a kernel primitive.
    self.maximumInvocations = maximumInvocations == 0 ? 1 : maximumInvocations
    invocations = 1
  }

  /// Run one backoff pause and grow the next one, saturating at the cap.
  /// The closure is invoked exactly once even when the cap is one; it receives
  /// the number of architecture pause iterations to execute.
  @_semantics("tarwin.context.any")
  public mutating func pause(_ pause: (UInt32) -> Void) {
    pause(invocations)
    guard invocations < maximumInvocations else { return }
    if invocations > maximumInvocations / 2 {
      invocations = maximumInvocations
    } else {
      invocations &*= 2
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func reset() {
    invocations = 1
  }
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

  /// Begin the serialized write section. The odd store is sequentially
  /// consistent because the publication edge must order both ways here: data
  /// mutation after it must not become visible to a reader that still saw the
  /// preceding even sequence, while the store itself remains ordered with the
  /// writer-gate acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func writeBegin() {
    writerGate.lock()
    let value = sequence.load(ordering: .acquiring)
    assert(value & 1 == 0)
    sequence.store(value &+ 1, ordering: .sequentiallyConsistent)
  }

  /// End the serialized write section. Publication of the even sequence is
  /// ordered after every data mutation of the section and before the gate
  /// release; a fallback reader that subsequently takes the gate cannot
  /// observe a half-published sequence.
  @_semantics("tarwin.context.any")
  public borrowing func writeEnd() {
    let value = sequence.load(ordering: .acquiring)
    assert(value & 1 == 1)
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
    assert(value & 1 == 0)
    sequence.store(value &+ 1, ordering: .sequentiallyConsistent)
    return ticket
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeEndInterrupts(
    _ ticket: SpinInterruptTicket, restore: (UInt64) -> Void
  ) {
    let value = sequence.load(ordering: .acquiring)
    assert(value & 1 == 1)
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
  ///
  /// Use this unmasked form only when no interrupt context on the same CPU can
  /// write this lock or take its reader fallback. Where one can, the fallback
  /// must use `withReaderExclusionInterrupts` just as the writer uses
  /// `writeBeginInterrupts`: entering the gate unmasked would let an interrupt
  /// spin on a lock its interrupted victim already holds.
  @_semantics("tarwin.context.any")
  public borrowing func withReaderExclusion<R: ~Copyable>(_ body: () -> R) -> R {
    writerGate.lock()
    defer { writerGate.unlock() }
    return body()
  }

  /// Interrupt-masking reader-exclusion entry. `mask` runs before the gate is
  /// taken and the matching `restore` runs after it is released, exactly as in
  /// the writer forms. The sequence fast path does not use this operation
  /// because it never takes the writer gate; only the starvation fallback does.
  @_semantics("tarwin.context.any")
  public borrowing func withReaderExclusionInterrupts<R: ~Copyable>(
    mask: () -> UInt64, restore: (UInt64) -> Void, _ body: () -> R
  ) -> R {
    let ticket = writerGate.lockInterrupts(mask: mask)
    defer { writerGate.unlockInterrupts(ticket, restore: restore) }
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

  /// Copy under the sequence protocol with an interrupt-masked starvation
  /// fallback. The fast path is identical to `read(retryLimit:copy:)` and
  /// neither masks interrupts nor touches the writer gate. Only when the retry
  /// bound is exhausted does this form mask interrupts before excluding
  /// writers, closing the same-CPU interrupt deadlock window for a lock whose
  /// writers or fallback readers can run at interrupt level.
  @_semantics("tarwin.context.any")
  public borrowing func readInterrupts<Value: Sendable>(
    retryLimit: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    copy body: () -> Value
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

    return withReaderExclusionInterrupts(mask: mask, restore: restore) {
      let begin = sequence.load(ordering: .acquiring)
      assert(begin & 1 == 0)
      let value = body()
      assert(readValidate(begin))
      return SeqLockRead(value: value, path: .locked, retries: retries)
    }
  }

  /// The interrupt-masked fallback form with architecture-supplied backoff
  /// between lost sequence attempts. Backoff is still outside the writer gate;
  /// `mask` runs only if the bounded sequence protocol loses every permitted
  /// attempt and the fallback is needed.
  @_semantics("tarwin.context.any")
  public borrowing func readInterrupts<Value: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    copy body: () -> Value
  ) -> SeqLockRead<Value> {
    var retries: UInt32 = 0
    var backoff = SeqLockRetryBackoff(maximumInvocations: maximumInvocations)
    while retries < retryLimit {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) {
          return SeqLockRead(value: value, path: .sequence, retries: retries)
        }
      }
      retries &+= 1
      if retries < retryLimit { backoff.pause(pause) }
    }

    return withReaderExclusionInterrupts(mask: mask, restore: restore) {
      let begin = sequence.load(ordering: .acquiring)
      assert(begin & 1 == 0)
      let value = body()
      assert(readValidate(begin))
      return SeqLockRead(value: value, path: .locked, retries: retries)
    }
  }

  /// The bounded read with architecture-supplied backoff between lost
  /// sequence attempts. `pause` is invoked only after a loss, never on the
  /// uncontended fast path; it must be bounded, non-sleeping and appropriate
  /// for the calling context (the architecture's spin hint or a no-op). The
  /// retry count semantics are identical to `read(retryLimit:copy:)`.
  @_semantics("tarwin.context.any")
  public borrowing func read<Value: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    copy body: () -> Value
  ) -> SeqLockRead<Value> {
    var retries: UInt32 = 0
    var backoff = SeqLockRetryBackoff(maximumInvocations: maximumInvocations)
    while retries < retryLimit {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) {
          return SeqLockRead(value: value, path: .sequence, retries: retries)
        }
      }
      retries &+= 1
      if retries < retryLimit { backoff.pause(pause) }
    }

    return withReaderExclusion {
      let begin = sequence.load(ordering: .acquiring)
      assert(begin & 1 == 0)
      let value = body()
      assert(readValidate(begin))
      return SeqLockRead(value: value, path: .locked, retries: retries)
    }
  }

  /// The backoff form of `probe` for callers that refuse the writer-excluding
  /// fallback. The retry bound and result are unchanged; only the waits
  /// between losses are shaped.
  @_semantics("tarwin.context.any")
  public borrowing func probe<Value: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    copy body: () -> Value
  ) -> SeqLockProbe<Value> {
    var retries: UInt32 = 0
    var backoff = SeqLockRetryBackoff(maximumInvocations: maximumInvocations)
    while retries < retryLimit {
      if let begin = readBegin() {
        let value = body()
        if readValidate(begin) {
          return .read(SeqLockRead(value: value, path: .sequence, retries: retries))
        }
      }
      retries &+= 1
      if retries < retryLimit { backoff.pause(pause) }
    }
    return .unstable(retries: retries)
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

