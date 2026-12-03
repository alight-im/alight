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
