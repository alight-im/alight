/// Tarwin §18.3 remote-function-call fanout: one CPU asks an exact set of
/// CPUs to each run one routine once, and knows exactly when every one of
/// them has. Cross-processor shootdown delivery, rendezvous and diagnostic
/// capture all have this shape: the same operation must reach several CPUs,
/// each target's completion is evidence rather than a guess, and the
/// machine-independent half of the machinery — one dedicated request slot
/// per target, exact acceptance and completion counting, refusal that
/// mutates nothing — does not belong to any architecture package.
///
/// The fanout owns one pinned `KernelRemoteCall` slot per CPU. Because the
/// slots are the fanout's own, a post can never collide with an unrelated
/// remote-call user, and because one control word admits exactly one
/// operation at a time, a post can never collide with a concurrent operation
/// of the same fanout either: the only way a post meets a busy slot is a
/// composition that reused the fanout without finishing the previous
/// operation, which the per-target counts expose exactly instead of hiding.
///
/// One operation has one initiator: the CPU whose `begin` was accepted
/// drives the completion queries and the finish, so the evidence bitmaps it
/// wrote are read in its own program order while no other operation can
/// mutate them. The control word's compare-exchange and release publication
/// pass the fanout cleanly from one initiator to the next even when they
/// are different CPUs. What the fanout deliberately does not do: send
/// interrupt signals, spin for completion, or decide policy for a target
/// that never drains. Signal delivery is an architecture operation with its
/// own failure rules, a waiting initiator must keep answering calls made to
/// its own CPU (which only the composition can arrange), and a composition
/// targeting offline or stopped CPUs is a contract violation the fanout
/// cannot repair. The fanout records which targets need a signal; the
/// composition reads that evidence and drives its architecture's doorbell.

/// The result of trying to begin one fanout operation.
public enum KernelFanoutBeginOutcome: Equatable, Sendable {
  /// The control word is held by an operation that has not finished;
  /// nothing was validated, posted or mutated.
  case busy
  /// The target bitmap is not exactly the machine's width, names a CPU
  /// outside the machine in its tail bits or names no target at all.
  /// Nothing was posted or mutated.
  case malformed
  /// The operation owns the fanout. `targets` is the number of CPUs the
  /// bitmap named, `posted` the number of those posts the queues accepted
  /// and `signalsRequired` the number of accepted posts that landed on an
  /// empty queue, whose target therefore needs the remote-call signal.
  /// `posted` below `targets` means a slot was still busy from an earlier
  /// unfinished operation: the composition violated the completion
  /// contract, and the missing targets will not run the routine for this
  /// operation.
  case begun(targets: Int, posted: Int, signalsRequired: Int)
}

/// One machine's remote-call fanout over caller-pinned storage.
///
/// Storage: one initialized `KernelRemoteCall` per CPU in `slots`, and two
/// zeroed bitmaps of `bitmapWordCount(cpuCount:)` words each in `evidence`
/// (posted targets first, signal-required targets second). All of it is
/// pinned and owned by the fanout for its lifetime.
@safe
public struct KernelRemoteCallFanout: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KernelRemoteCall>
  private let evidence: UnsafeMutableBufferPointer<UInt64>
  private let evidenceWords: Int
  public let cpuCount: Int
  /// Zero while the fanout is idle; nonzero while one operation owns it.
  /// The owner is the one operation's initiator; ownership passes to the
  /// next initiator through this word's release store and compare-exchange.
  private let control = KernelAtomicUInt64(0)

  /// Words in one fanout evidence bitmap, or zero when the CPU count is
  /// outside the machine limit of Tarwin §32.
  @_semantics("tarwin.context.any")
  public static func bitmapWordCount(cpuCount: Int) -> Int {
    guard cpuCount > 0, cpuCount <= 4096 else { return 0 }
    return (cpuCount - 1) / 64 + 1
  }

  /// Words of evidence storage one fanout needs: the posted-target bitmap
  /// and the signal-required bitmap one after the other.
  @_semantics("tarwin.context.any")
  public static func evidenceWordCount(cpuCount: Int) -> Int {
    2 * bitmapWordCount(cpuCount: cpuCount)
  }

  // Invariant: The caller of this `@unsafe` initializer vouches that every
  // element of `slots` is an initialized `KernelRemoteCall`, that both
  // storage views are pinned and given to this fanout alone for its
  // lifetime, and that nothing else ever posts the slots to any queue.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    slots: UnsafeMutableBufferPointer<KernelRemoteCall>,
    evidence: UnsafeMutableBufferPointer<UInt64>,
    cpuCount: Int
  ) {
    let words = Self.bitmapWordCount(cpuCount: cpuCount)
    guard words != 0, cpuCount <= slots.count, evidence.count >= 2 * words else { return nil }
    for index in 0..<(2 * words) { unsafe evidence[index] = 0 }
    unsafe self.slots = unsafe slots
    unsafe self.evidence = unsafe evidence
    self.evidenceWords = words
    self.cpuCount = cpuCount
  }

  /// True while no operation owns the fanout.
  @_semantics("tarwin.context.any")
  public borrowing func isIdle() -> Bool {
    control.loadAcquire() == 0
  }

  /// Begin one operation: run `routine` with `argument` on every CPU named
  /// by `targets`. `targets` must hold exactly `bitmapWordCount(cpuCount:)`
  /// words, name at least one CPU and name no CPU beyond the machine in its
  /// tail bits. `queue` resolves the target CPU index to the remote-call
  /// queue that CPU drains; it is invoked once per target inside the begin.
  ///
  /// Refusal is exact: `.malformed` and `.busy` post nothing and mutate
  /// nothing. On `.begun` the evidence bitmaps record exactly which targets
  /// accepted the post (`postedWord`) and which of those need the signal
  /// (`signalWord`); completion of each accepted post is the slot going
  /// idle, after which everything the routine wrote on that CPU is visible
  /// to the initiator.
  // Invariant: The caller of this `@unsafe` function vouches that `queue`
  // answers the queue of the CPU it is given and that every target CPU will
  // drain its queue. Each slot posted is pinned by the fanout itself, which
  // keeps it immutable until it is idle again.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func begin(
    routine: UInt64, argument: UInt64,
    targets: UnsafeBufferPointer<UInt64>,
    queue: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue>
  ) -> KernelFanoutBeginOutcome {
    let words = evidenceWords
    guard targets.count == words else { return .malformed }
    var targetCount = 0
    for wordIndex in 0..<words {
      var word = unsafe targets[wordIndex]
      if wordIndex == words - 1, cpuCount % 64 != 0 {
        let tail = UInt64(cpuCount % 64)
        if word >> tail != 0 { return .malformed }
      }
      while word != 0 {
        targetCount += 1
        word &= word - 1
      }
    }
    guard targetCount != 0 else { return .malformed }
    guard control.compareExchangeAcqRel(expected: 0, desired: 1).exchanged else { return .busy }
    var posted = 0
    var signals = 0
    for wordIndex in 0..<words {
      var postedBits: UInt64 = 0
      var signalBits: UInt64 = 0
      var word = unsafe targets[wordIndex]
      while word != 0 {
        let bit = word.trailingZeroBitCount
        word &= word - 1
        let cpu = wordIndex * 64 + bit
        let slot = unsafe slots.baseAddress.unsafelyUnwrapped.advanced(by: cpu)
        let target = unsafe queue(cpu)
        switch unsafe target.pointee.post(slot, routine: routine, argument: argument) {
        case .busy:
          break
        case .queued(let interruptTarget):
          posted += 1
          postedBits |= UInt64(1) << bit
          if interruptTarget {
            signals += 1
            signalBits |= UInt64(1) << bit
          }
        }
      }
      unsafe evidence[wordIndex] = postedBits
      unsafe evidence[words + wordIndex] = signalBits
    }
    return .begun(targets: targetCount, posted: posted, signalsRequired: signals)
  }

  /// The posted-target bitmap word `index` of the active operation, or zero
  /// when the fanout is idle or `index` is out of range. A set bit names a
  /// CPU whose queue accepted this operation's post.
  // Invariant: the evidence storage is pinned for the fanout's lifetime and
  // `index` is bounds-checked, so the word read is inside the caller-pinned
  // bitmap; only the control word's owner writes it.
  @_semantics("tarwin.context.any")
  public borrowing func postedWord(_ index: Int) -> UInt64 {
    guard control.loadAcquire() != 0, index >= 0, index < evidenceWords else { return 0 }
    return unsafe evidence[index]
  }

  /// The signal-required bitmap word `index` of the active operation, or
  /// zero when the fanout is idle or `index` is out of range. A set bit
  /// names a CPU whose post landed on an empty queue: the composition must
  /// reach that CPU with its remote-call signal, because no earlier sender's
  /// signal covers it.
  // Invariant: the signal bitmap follows the posted bitmap inside the same
  // pinned storage, and `index` is bounds-checked before the offset word is
  // read; only the control word's owner writes it.
  @_semantics("tarwin.context.any")
  public borrowing func signalWord(_ index: Int) -> UInt64 {
    guard control.loadAcquire() != 0, index >= 0, index < evidenceWords else { return 0 }
    return unsafe evidence[evidenceWords + index]
  }

  /// Completion evidence of the active operation: how many of the posted
  /// targets have finished the routine (their slots are idle again) out of
  /// how many posts were accepted, or nil when no operation is active. The
  /// scan reads only the slots of posted targets, so its cost follows the
  /// evidence bitmap width plus the posted population, never the machine's
  /// other remote-call traffic. Because a slot goes idle only after its
  /// routine returns, `completed == posted` is exact whole-operation
  /// completion with the memory ordering each slot's release store carries.
  // Invariant: the evidence and slot storage is pinned for the fanout's
  // lifetime; every bit set in the posted bitmap names a CPU below
  // `cpuCount`, because `begin` wrote it only for validated targets, so the
  // slot pointer arithmetic stays inside the caller-pinned slots.
  @_semantics("tarwin.context.any")
  public borrowing func completion() -> (completed: Int, posted: Int)? {
    guard control.loadAcquire() != 0 else { return nil }
    var completed = 0
    var posted = 0
    for wordIndex in 0..<evidenceWords {
      var word = unsafe evidence[wordIndex]
      while word != 0 {
        let bit = word.trailingZeroBitCount
        word &= word - 1
        posted += 1
        let cpu = wordIndex * 64 + bit
        let slot = unsafe slots.baseAddress.unsafelyUnwrapped.advanced(by: cpu)
        if unsafe slot.pointee.isIdle() { completed += 1 }
      }
    }
    return (completed, posted)
  }

  /// Finish the active operation. Succeeds only when every posted target's
  /// slot is idle — exact whole-operation completion — and then clears the
  /// evidence bitmaps and releases the control word for the next operation.
  /// While any posted target still owes the routine nothing changes: the
  /// fanout stays owned, its evidence intact, and no other operation can
  /// begin. The fanout never spins, because the waiting composition must
  /// keep answering remote calls made to its own CPU and only the
  /// composition knows how.
  // Invariant: the evidence storage is pinned for the fanout's lifetime and
  // the write index runs over exactly the two bitmaps inside it; only the
  // control word's owner reaches this write.
  @_semantics("tarwin.context.any")
  public borrowing func finish() -> Bool {
    guard control.loadAcquire() != 0 else { return false }
    guard let progress = completion(), progress.completed == progress.posted else { return false }
    for wordIndex in 0..<(2 * evidenceWords) {
      unsafe evidence[wordIndex] = 0
    }
    control.storeRelease(0)
    return true
  }
}
