// Checked hardware entropy collection for the kernel random generator
// (Tarwin.md sections 5.2 and 31). Architecture ports expose one bounded
// entropy-instruction attempt; this is the portable composition that retries
// transiently empty sources, applies the continuous health test and returns
// either a complete sample or zeroed storage.

/// One bounded draw from a hardware entropy source.
public enum HardwareEntropyWord: Equatable, Sendable {
  /// Sixty-four bits of entropy.
  case word(UInt64)
  /// The source has nothing now and may have later. A bounded caller may
  /// try again; the draw itself never waits.
  case busy
  /// The source is absent, broken or unusable in this context. It is not
  /// asked again as if the failure were transient.
  case failed
}

/// A hardware entropy source as the kernel composition uses it. The caller
/// owns serialization and the architectural context in which drawing is
/// valid; one `draw` remains bounded and nonblocking.
public protocol HardwareEntropyWords {
  mutating func draw() -> HardwareEntropyWord
}

/// The continuous health test over one source's words: the repetition-count
/// test of NIST SP 800-90B section 4.4.1 for samples claimed to carry full
/// entropy. Two equal consecutive 64-bit words have probability 2^-64 from a
/// working source, so the cutoff is two. A repeat, or a failure reported by
/// the source itself, closes the source for good.
public struct HardwareEntropyHealth: Equatable, Sendable {
  private var last: UInt64 = 0
  private var hasLast = false
  /// Set by a repeated word or by a source failure; never cleared.
  public private(set) var failed = false

  public init() {}

  /// Take the source's next word. False when it repeats the word before it
  /// or the source has already failed.
  public mutating func admit(_ word: UInt64) -> Bool {
    guard !failed else { return false }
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

/// The outcome of filling words from a hardware entropy source.
public enum HardwareEntropyFill: Equatable, Sendable {
  /// Every word holds entropy.
  case filled
  /// The bounded draw budget ran out while the source was busy. The words
  /// are zero; the caller may try again later.
  case starved
  /// The source failed or failed its health test. The words are zero and
  /// every later fill with this health state fails too.
  case failed
}

/// Fill `words` from `source` with at most `draws` attempts, successful ones
/// included. All words are entropy or all are zero: a partial fill is erased
/// with volatile stores, so storage a caller inspects after failure cannot
/// be mistaken for a partial seed. `health` belongs to the source and must
/// be the same state on every fill from it. The budget counts failed and
/// transient attempts as well as stored words, keeping the operation bounded
/// where interrupts are masked.
public func fillHardwareEntropyWords<let count: Int, Source: HardwareEntropyWords>(
  _ words: inout InlineArray<count, UInt64>,
  from source: inout Source,
  health: inout HardwareEntropyHealth,
  draws: Int
) -> HardwareEntropyFill {
  var outcome = HardwareEntropyFill.filled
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
    withUnsafeMutableBytes(of: &words) { volatileZeroBytes($0) }
  }
  return outcome
}

/// Fill exactly 32 bytes of seed material from the hardware source, encoded
/// as four little-endian 64-bit words. Nil means the caller supplied storage
/// of the wrong size and no draw was attempted. Otherwise the output is the
/// complete sample on `.filled` and zero on `.starved` or `.failed`; the
/// temporary word storage is erased on every path.
public func fillHardwareEntropySample32<Source: HardwareEntropyWords>(
  into output: UnsafeMutableRawBufferPointer,
  from source: inout Source,
  health: inout HardwareEntropyHealth,
  draws: Int
) -> HardwareEntropyFill? {
  guard output.count == 32 else { return nil }
  var words = InlineArray<4, UInt64>(repeating: 0)
  let outcome = fillHardwareEntropyWords(&words, from: &source, health: &health, draws: draws)
  if outcome == .filled {
    for word in 0..<4 {
      for byte in 0..<8 {
        output[word * 8 + byte] = UInt8(truncatingIfNeeded: words[word] >> UInt64(byte * 8))
      }
    }
  } else {
    volatileZeroBytes(output)
  }
  withUnsafeMutableBytes(of: &words) { volatileZeroBytes($0) }
  return outcome
}
