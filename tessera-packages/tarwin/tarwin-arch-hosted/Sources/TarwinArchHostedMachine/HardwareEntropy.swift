import KCore

// The CPU's entropy instruction (Tarwin.md section 5.2, "Random": FEAT_RNG,
// RDSEED, Zkr). The hardware ports expose it as one attempt that either
// stores a word or reports the architecture's transient failure, leaving
// retry and fallback to the kernel's composition; this is that instruction
// on the hosted machine, with the two ways it fails on hardware: a
// conditioner that has run dry, and a source its health test has taken out.

/// The entropy source behind the instruction: a conditioner that holds up
/// to `capacityWords` seed words and makes one more every
/// `refillTicksPerWord` counter ticks. A refill time of zero is a source
/// that never runs dry.
public struct HostedEntropySource: Equatable, Sendable {
  public var capacityWords: Int
  public var refillTicksPerWord: UInt64

  public init(capacityWords: Int, refillTicksPerWord: UInt64) {
    self.capacityWords = capacityWords
    self.refillTicksPerWord = refillTicksPerWord
  }

  /// A source no kernel loop can exhaust.
  public static let unlimited = HostedEntropySource(capacityWords: 1, refillTicksPerWord: 0)
}

/// One draw from an entropy source, in the shape the aarch64 port uses
/// (`ArmEntropyWord`): a word, a transient lack of entropy, or a source
/// that is absent or broken.
public enum HostedEntropyWord: Equatable, Sendable {
  /// Sixty-four bits of entropy.
  case word(UInt64)
  /// The source has nothing now and may have later. A bounded caller may
  /// try again; it must not wait inside the draw.
  case busy
  /// The source is not there, has failed its health test, or cannot be
  /// drawn from in this context. It is not asked again.
  case failed
}

/// A source of entropy words. A draw is one bounded operation: on the
/// hosted machine, one attempt at the CPU's entropy instruction.
public protocol HostedEntropyWords {
  mutating func draw() -> HostedEntropyWord
}

/// The continuous health test over a source's words: the repetition-count
/// test of NIST SP 800-90B section 4.4.1 for samples claimed to carry full
/// entropy. Two equal consecutive 64-bit words have probability 2^-64 from
/// a working source, so the cutoff is two: a repeat fails the source for
/// good. This is what catches a generator stuck at one value, which
/// otherwise reports success on every read.
public struct HostedEntropyHealth: Equatable, Sendable {
  private var last: UInt64 = 0
  private var hasLast = false
  /// Set by a repeated word or by a source's own failure; never cleared.
  public private(set) var failed = false

  public init() {}

  /// Take the source's next word. False when it repeats the word before it
  /// or the source has already failed.
  public mutating func admit(_ word: UInt64) -> Bool {
    if failed { return false }
    if hasLast && word == last {
      failed = true
      last = 0
      return false
    }
    last = word
    hasLast = true
    return true
  }

  /// Record that the source itself reported failure.
  public mutating func fail() {
    failed = true
    last = 0
  }
}

/// The outcome of filling words from a source.
public enum HostedEntropyFill: Equatable, Sendable {
  /// Every word holds entropy.
  case filled
  /// The draws allowed ran out while the source was busy. The words are
  /// zero; the caller may try again later.
  case starved
  /// The source failed or failed its health test. The words are zero and
  /// every later fill with this health state fails too.
  case failed
}

/// Fill `words` from `source` with at most `draws` draws, successful ones
/// included. All of the words are entropy or all are zero: a partial fill
/// is erased, so a caller that ignores the result cannot use a half-seeded
/// buffer as a seed. `health` belongs to the source and must be the same
/// state on every fill from it. The bound counts failed attempts as well
/// as stored words, so the operation is bounded before it is asked to run
/// with interrupts masked.
public func hostedFillEntropyWords<let count: Int, Source: HostedEntropyWords>(
  _ words: inout InlineArray<count, UInt64>,
  from source: inout Source,
  health: inout HostedEntropyHealth,
  draws: Int
) -> HostedEntropyFill {
  var outcome = HostedEntropyFill.filled
  var filled = 0
  var remaining = draws
  if health.failed { outcome = .failed }
  while outcome == .filled && filled < count {
    guard remaining > 0 else {
      outcome = .starved
      break
    }
    remaining -= 1
    switch source.draw() {
    case .word(let word):
      if health.admit(word) {
        words[filled] = word
        filled += 1
      } else {
        outcome = .failed
      }
    case .busy:
      continue
    case .failed:
      health.fail()
      outcome = .failed
    }
  }
  if outcome != .filled {
    var index = 0
    while index < count {
      words[index] = 0
      index += 1
    }
  }
  return outcome
}

/// The machine's one source, which every CPU's instruction draws from.
final class HostedEntropyState: @unchecked Sendable {
  let monitor = HostMonitor()
  var source: HostedEntropySource? = .unlimited
  var failed = false
  /// Words ready at `since`.
  var ready = 1
  /// The counter value from which the next word is being made.
  var since: UInt64 = 0
  let underflows = KernelAtomicUInt64(0)
  let delivered = KernelAtomicUInt64(0)
}

extension HostedMachine {
  /// Says what entropy source the processors have: nil for a machine
  /// whose CPUs lack the instruction, which then always fails. The
  /// conditioner starts full. A test says this as the hardware; false,
  /// changing nothing, for a capacity below one word.
  @discardableResult
  public func installEntropySource(_ source: HostedEntropySource?) -> Bool {
    if let source, source.capacityWords < 1 { return false }
    let now = counter()
    entropy.monitor.lock()
    defer { entropy.monitor.unlock() }
    entropy.source = source
    entropy.ready = source?.capacityWords ?? 0
    entropy.since = now
    return true
  }

  /// The source the processors report, nil when they have none. It is
  /// what the feature registers say, so a failed source is still reported.
  public var entropySource: HostedEntropySource? {
    entropy.monitor.withLock { entropy.source }
  }

  /// The source's health test failing: from now on every attempt fails,
  /// for the rest of this machine's life. A test calls this as the
  /// hardware.
  public func failEntropySource() {
    entropy.monitor.withLock { entropy.failed = true }
  }

  /// One attempt at the entropy instruction on the calling CPU, in the
  /// shape of the hardware ports' seed-word primitives: true with one
  /// seed word stored, false with the word unchanged when the conditioner
  /// has none ready (the architecture's transient failure, which a later
  /// attempt may not meet), when the source has failed or the processors
  /// have none, when the pointer is not aligned for a word, and off the
  /// machine. It never waits and never retries.
  public func hardwareRandomSeedWord(into word: UnsafeMutablePointer<UInt64>) -> Bool {
    guard UInt(bitPattern: word) & 7 == 0, current() != nil else { return false }
    let now = counter()
    entropy.monitor.lock()
    guard let source = entropy.source, !entropy.failed else {
      entropy.monitor.unlock()
      return false
    }
    if source.refillTicksPerWord != 0 {
      // What the conditioner made since it was last looked at; time spent
      // full makes nothing.
      let made = (now &- entropy.since) / source.refillTicksPerWord
      if made >= UInt64(source.capacityWords - entropy.ready) {
        entropy.ready = source.capacityWords
        entropy.since = now
      } else {
        entropy.ready += Int(made)
        entropy.since &+= made * source.refillTicksPerWord
      }
      guard entropy.ready > 0 else {
        entropy.monitor.unlock()
        _ = entropy.underflows.wrappingAddSeqCst(1)
        return false
      }
      // A full conditioner starts on the next word when one is taken.
      if entropy.ready == source.capacityWords { entropy.since = now }
      entropy.ready -= 1
    }
    entropy.monitor.unlock()
    var value: UInt64 = 0
    guard withUnsafeMutableBytes(of: &value, { hostedFillEntropy($0) }) else {
      // The host had nothing: the word was not made after all.
      _ = entropy.underflows.wrappingAddSeqCst(1)
      return false
    }
    word.pointee = value
    _ = entropy.delivered.wrappingAddSeqCst(1)
    return true
  }

  /// Attempts that found the conditioner dry, machine-wide.
  public var entropyUnderflowCount: UInt64 { entropy.underflows.loadSeqCst() }

  /// Seed words the instruction has delivered, machine-wide.
  public var entropyWordCount: UInt64 { entropy.delivered.loadSeqCst() }
}

/// The hosted machine's entropy instruction as a bounded word source. The
/// value is cheap to copy; the machine owns the conditioner. A draw made
/// off a CPU is a failure of the composition, not a transient lack of
/// entropy, so it is `.failed` rather than `.busy`.
public struct HostedMachineEntropy: HostedEntropyWords, Sendable {
  public let machine: HostedMachine

  /// The instruction source of a machine whose processors have one; nil
  /// when `installEntropySource(nil)` says they do not. Construction draws
  /// nothing. A source later failed by its health test is reported by the
  /// draw, as the hardware ports report it.
  public init?(machine: HostedMachine) {
    guard machine.entropySource != nil else { return nil }
    self.machine = machine
  }

  public mutating func draw() -> HostedEntropyWord {
    let machine = self.machine
    let available = machine.entropy.monitor.withLock {
      machine.entropy.source != nil && !machine.entropy.failed
    }
    guard available, machine.current() != nil else { return .failed }
    var word: UInt64 = 0
    if machine.hardwareRandomSeedWord(into: &word) { return .word(word) }
    let stillAvailable = machine.entropy.monitor.withLock {
      machine.entropy.source != nil && !machine.entropy.failed
    }
    return stillAvailable ? .busy : .failed
  }
}
