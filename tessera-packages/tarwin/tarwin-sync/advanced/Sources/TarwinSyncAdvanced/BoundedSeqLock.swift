import Builtin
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
/// context already writing this lock. Nonblocking writer forms refuse exact
/// gate contention from either another writer or that fallback without
/// consuming a ticket or publishing an odd sequence.
public struct KernelBoundedSeqLock: ~Copyable, Sendable {
  private let sequence = Atomic<UInt64>(0)
  private let writerGate = KernelSpinLock(class: .seqLockWriter)

  @_semantics("tarwin.context.any")
  public init() {}

  // Caller holds the writer gate. As in `KernelSeqLock`, the acquire-release
  // fence behind the odd publication is the two-way edge that keeps the
  // publication ahead of every payload write of the section.
  @_semantics("tarwin.context.any")
  private borrowing func publishWriteBeginLocked() {
    let value = sequence.load(ordering: .acquiring)
    assert(value & 1 == 0)
    sequence.store(value &+ 1, ordering: .sequentiallyConsistent)
    Builtin.fence_acqrel()
  }

  /// Begin the serialized write section. The odd store is sequentially
  /// consistent because the publication edge must order both ways here: data
  /// mutation after it must not become visible to a reader that still saw the
  /// preceding even sequence, while the store itself remains ordered with the
  /// writer-gate acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func writeBegin() {
    writeBegin(pause: {})
  }

  /// Begin the serialized write with the caller's architecture relaxation
  /// hint in a contended writer-gate wait. The hint never changes FIFO writer
  /// order or the odd/even publication protocol, and it is not invoked when
  /// the gate is immediately free.
  @_semantics("tarwin.context.any")
  public borrowing func writeBegin(pause: () -> Void) {
    writerGate.lock(pause: pause)
    publishWriteBeginLocked()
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

  /// Begin a serialized write only when the writer ticket queue is empty.
  /// False is exact contention evidence whether the gate is held by a writer
  /// or a bounded reader's starvation fallback: no ticket was consumed, no
  /// odd publication happened and no queued admission can be overtaken.
  /// Success must be paired with `writeEnd`; throwing payload compositions
  /// should use `withTryWrite`, which makes that pairing structural.
  @_semantics("tarwin.context.any")
  public borrowing func tryWriteBegin(pause: () -> Void = {}) -> Bool {
    guard writerGate.tryLock(pause: pause) else { return false }
    publishWriteBeginLocked()
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(_ body: () throws -> R) rethrows -> R {
    try withWrite(pause: {}, body)
  }

  /// Scoped write using the architecture relaxation hint only while writer
  /// admission waits behind an earlier writer. The protected body itself is
  /// unchanged and remains paired across throwing execution.
  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable>(
    pause: () -> Void, _ body: () throws -> R
  ) rethrows -> R {
    writeBegin(pause: pause)
    defer { writeEnd() }
    return try body()
  }

  /// Run `body` inside one successful nonblocking writer admission and
  /// release exactly that ownership even when the body throws. Contention
  /// consumes no ticket, publishes no odd sequence and runs no body. Success
  /// performs the complete odd/even publication protocol around the body,
  /// exactly as `KernelSeqLock.withTryWrite` does for the base primitive.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWrite<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelSeqScopedTryWriteResult<R> {
    guard tryWriteBegin(pause: pause) else { return .contended }
    defer { writeEnd() }
    return .completed(try body())
  }

  /// Interrupt-safe scoped write. Both sequence publications and the payload
  /// body are inside the masked writer-gate section; the exact interrupt state
  /// is restored after gate release even when the body throws.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteInterrupts<R: ~Copyable>(
    mask: () -> UInt64, restore: (UInt64) -> Void, _ body: () throws -> R
  ) rethrows -> R {
    try withWriteInterrupts(mask: mask, pause: {}, restore: restore, body)
  }

  /// Interrupt-safe scoped write with the caller's architecture relaxation
  /// hint in a contended masked writer-gate wait. The hint runs only while
  /// admission waits behind an earlier writer and never shapes the body or
  /// changes odd/even publication order.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteInterrupts<R: ~Copyable>(
    mask: () -> UInt64, pause: () -> Void, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> R {
    let ticket = writeBeginInterrupts(mask: mask, pause: pause)
    defer { writeEndInterrupts(ticket, restore: restore) }
    return try body()
  }

  /// Interrupt-safe scoped nonblocking write. Contention restores the exact
  /// architecture token inside admission and runs no body. Success keeps the
  /// complete body, even publication, writer-gate release and exact token
  /// restoration inside the same masked writer section across normal or
  /// throwing return, exactly as blocking interrupt-safe bounded writes do.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWriteInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelSeqScopedTryWriteResult<R> {
    guard let ticket = tryWriteBeginInterrupts(
      pause: pause, mask: mask, restore: restore)
    else { return .contended }
    defer { writeEndInterrupts(ticket, restore: restore) }
    return .completed(try body())
  }

  /// Interrupt-masking writer entry for a writer whose data can be touched by
  /// interrupt-level readers. The caller owns the architecture mask operation
  /// and supplies the matching restore to `writeEndInterrupts`.
  @_semantics("tarwin.context.any")
  public borrowing func writeBeginInterrupts(mask: () -> UInt64) -> SpinInterruptTicket {
    writeBeginInterrupts(mask: mask, pause: {})
  }

  /// Interrupt-masking writer entry with the architecture relaxation hint in
  /// the masked writer-gate wait. The hint must follow the same bounded
  /// non-sleeping masked-context contract as `KernelSpinLock`.
  @_semantics("tarwin.context.any")
  public borrowing func writeBeginInterrupts(
    mask: () -> UInt64, pause: () -> Void
  ) -> SpinInterruptTicket {
    let ticket = writerGate.lockInterrupts(mask: mask, pause: pause)
    publishWriteBeginLocked()
    return ticket
  }

  /// Interrupt-safe nonblocking writer entry. Contention restores the exact
  /// architecture token inside the try edge, consumes no ticket and leaves
  /// the sequence word unchanged. Success returns the token belonging to
  /// `writeEndInterrupts` after publishing the odd sequence inside the same
  /// masked writer ownership.
  @_semantics("tarwin.context.any")
  public borrowing func tryWriteBeginInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> SpinInterruptTicket? {
    guard let ticket = writerGate.tryLockInterrupts(
      pause: pause, mask: mask, restore: restore)
    else { return nil }
    publishWriteBeginLocked()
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
    // Same validation edge as `KernelSeqLock.readValidate`: the payload
    // copies must stay ahead of this load, which no load ordering alone can
    // promise. The fence is the two-way edge.
    Builtin.fence_seqcst()
    return begin & 1 == 0 && sequence.load(ordering: .acquiring) == begin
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
    withReaderExclusion(pause: {}, body)
  }

  /// Writer-excluding reader fallback with the architecture relaxation hint
  /// in a contended gate wait. The hint never changes the fallback's writer
  /// serialization or turns it into a fair sleeping lock.
  @_semantics("tarwin.context.any")
  public borrowing func withReaderExclusion<R: ~Copyable>(
    pause: () -> Void, _ body: () -> R
  ) -> R {
    writerGate.lock(pause: pause)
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
    withReaderExclusionInterrupts(mask: mask, pause: {}, restore: restore, body)
  }

  /// Interrupt-masking reader exclusion with the architecture relaxation hint
  /// in the masked gate wait. The fast sequence path remains entirely outside
  /// this operation and keeps its lock-free no-mask shape.
  @_semantics("tarwin.context.any")
  public borrowing func withReaderExclusionInterrupts<R: ~Copyable>(
    mask: () -> UInt64, pause: () -> Void, restore: (UInt64) -> Void,
    _ body: () -> R
  ) -> R {
    let ticket = writerGate.lockInterrupts(mask: mask, pause: pause)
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
    read(retryLimit: retryLimit, gatePause: {}, copy: body)
  }

  /// Bounded read whose terminal writer-excluding fallback uses the caller's
  /// architecture relaxation hint if the gate is contended. The hint is
  /// independent of retry-loss backoff, never runs in the sequence fast path
  /// and never changes the retry count or fallback ordering.
  @_semantics("tarwin.context.any")
  public borrowing func read<Value: Sendable>(
    retryLimit: UInt32, gatePause: () -> Void, copy body: () -> Value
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

    return withReaderExclusion(pause: gatePause) {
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
    readInterrupts(
      retryLimit: retryLimit, gatePause: {}, mask: mask, restore: restore,
      copy: body)
  }

  /// Interrupt-safe bounded read whose terminal writer-excluding fallback
  /// carries the architecture relaxation hint inside the exact mask lifetime.
  /// Interrupt masking remains terminal-only; the sequence fast path neither
  /// masks nor invokes the gate hint.
  @_semantics("tarwin.context.any")
  public borrowing func readInterrupts<Value: Sendable>(
    retryLimit: UInt32, gatePause: () -> Void,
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

    return withReaderExclusionInterrupts(
      mask: mask, pause: gatePause, restore: restore
    ) {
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
    readInterrupts(
      retryLimit: retryLimit, backoff: maximumInvocations, pause: pause,
      gatePause: {}, mask: mask, restore: restore, copy: body)
  }

  /// Interrupt-masked bounded read with separate shaping for its two distinct
  /// waits: `pause` shapes losses of the lock-free sequence retry loop, while
  /// `gatePause` shapes only the terminal writer-gate exclusion wait. Keeping
  /// the ports separate prevents retry policy from becoming lock-admission
  /// policy or vice versa.
  @_semantics("tarwin.context.any")
  public borrowing func readInterrupts<Value: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    gatePause: () -> Void,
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

    return withReaderExclusionInterrupts(
      mask: mask, pause: gatePause, restore: restore
    ) {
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
    read(
      retryLimit: retryLimit, backoff: maximumInvocations, pause: pause,
      gatePause: {}, copy: body)
  }

  /// Bounded read with separate shaping for sequence-loss backoff and the
  /// terminal writer-gate fallback. `pause` is invoked only between lost
  /// sequence attempts; `gatePause` is invoked only while admission to the
  /// fallback gate waits behind a writer. Neither port runs on the fast path.
  @_semantics("tarwin.context.any")
  public borrowing func read<Value: Sendable>(
    retryLimit: UInt32,
    backoff maximumInvocations: UInt32,
    pause: (UInt32) -> Void,
    gatePause: () -> Void,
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

    return withReaderExclusion(pause: gatePause) {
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

