// The platform entropy source on x64 (Tarwin section 5.2, row "Random";
// decision AX-068).
//
// Every machine admitted to the x64.v3 mandatory column has RDSEED on every
// processor. RDSEED is seed-grade architectural entropy; RDRAND is only a
// conditioned hardware DRBG output and is never substituted for it here. This
// file turns the one-attempt instruction primitive into the bounded fill a
// kernel uses after boot (section 7.6: the next kernel's placement at a soft
// reboot; section 13.9: the positions of mappings), with a continuous health
// test so a processor stuck at one value is never mistaken for entropy.

/// One draw from an x64 entropy source.
public enum X64EntropyWord: Equatable, Sendable {
  /// Sixty-four bits of entropy.
  case word(UInt64)
  /// The source has nothing now and may have later (RDSEED's transient
  /// underflow indication).
  case busy
  /// The source is not there, answered outside its interface, or failed its
  /// health test. It is not asked again.
  case failed
}

/// A source of entropy words. A draw is one bounded operation; for RDSEED it
/// is exactly one architectural attempt.
public protocol X64EntropyWords {
  @_semantics("tarwin.context.any")
  mutating func draw() -> X64EntropyWord
}

/// The continuous health test over a source's words: the repetition count
/// test of NIST SP 800-90B section 4.4.1 for samples claimed to carry full
/// entropy. Two equal consecutive 64-bit words have probability 2^-64 from a
/// working source, so the cutoff is two: a repeat fails the source for good.
/// This catches a generator stuck at one value, which otherwise reports
/// success on every read.
public struct X64EntropyHealth: Equatable, Sendable {
  private var last: UInt64 = 0
  private var hasLast = false
  /// Set by a repeated word or by a source's own failure; never cleared.
  public private(set) var failed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Take the source's next word. False when it repeats the word before it
  /// or the source has already failed.
  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  public mutating func fail() {
    failed = true
    last = 0
  }
}

/// The outcome of filling words from a source.
public enum X64EntropyFill: Equatable, Sendable {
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
/// included. All of the words are entropy or all are zero: a partial fill is
/// erased, so a caller that ignores the result cannot use a half-seeded
/// buffer as a seed. `health` belongs to the source and must be the same
/// state on every fill from it.
@_semantics("tarwin.context.any")
public func x64FillEntropy<let count: Int, Source: X64EntropyWords>(
  _ words: inout InlineArray<count, UInt64>,
  from source: inout Source,
  health: inout X64EntropyHealth,
  draws: Int
) -> X64EntropyFill {
  var outcome = X64EntropyFill.filled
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

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// RDSEED as the entropy source: every draw is one architectural attempt.
  /// RDRAND is deliberately not a fallback here because seeding another
  /// generator needs seed-grade output. Constructing the source requires the
  /// machine-wide evidence of section 5.1: x64.v3 on every processor.
  public struct X64ProcessorEntropy: X64EntropyWords, Sendable {
    @_semantics("tarwin.context.any")
    public init?(randomSeedOnEveryCPU: Bool) {
      guard randomSeedOnEveryCPU else { return nil }
    }

    @_semantics("tarwin.context.any")
    public mutating func draw() -> X64EntropyWord {
      var word: UInt64 = 0
      // Invariant: `word` is an aligned local that outlives the call, and the
      // initializer has the proof that RDSEED exists on this processor.
      let read = withUnsafeMutablePointer(to: &word) { pointer in
        unsafe x64HardwareRandomSeedWord(into: pointer)
      }
      return read ? .word(word) : .busy
    }
  }
#endif
