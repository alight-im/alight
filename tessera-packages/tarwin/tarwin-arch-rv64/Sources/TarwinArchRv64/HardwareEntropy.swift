/// Zkr hardware-entropy CSR decoding. The `seed` CSR is a 32-bit architectural
/// value zero-extended into XLEN: OPST in bits 31...30, reserved/custom bits
/// 29...16, and sixteen entropy bits when OPST is ES16. The architecture port
/// preserves BIST/WAIT/DEAD as distinct machine evidence; none of them may be
/// collapsed into a random word or a generic failure.
public enum RvHardwareEntropyRead: Equatable, Sendable {
  case builtInSelfTest
  case waiting
  case entropy(UInt16)
  case dead
  case malformed(UInt64)
}

@_semantics("tarwin.context.any")
public func rvHardwareEntropyRead(_ raw: UInt64) -> RvHardwareEntropyRead {
  guard raw & 0xffff_ffff_0000_0000 == 0 else { return .malformed(raw) }
  let opst = (raw >> 30) & 3
  let entropy = raw & 0xffff
  guard opst == 2 || entropy == 0 else { return .malformed(raw) }
  switch opst {
  case 0: return .builtInSelfTest
  case 1: return .waiting
  case 2: return .entropy(UInt16(entropy))
  default: return .dead
  }
}

/// A source of Zkr entropy samples. A draw is one bounded operation; for the
/// architectural source it is exactly one `seed` CSR poll.
public protocol RvEntropySamples {
  @_semantics("tarwin.context.any")
  mutating func draw() -> RvHardwareEntropyRead
}

/// The continuous health test over words assembled from a source's samples:
/// the repetition-count test of NIST SP 800-90B section 4.4.1 for samples
/// claimed to carry full entropy. Two equal consecutive 64-bit words have
/// probability 2^-64 from a working source, so the cutoff is two: a repeat
/// fails the source for good. This catches a generator stuck at one value,
/// which otherwise reports ES16 on every read.
public struct RvEntropyHealth: Equatable, Sendable {
  private var last: UInt64 = 0
  private var hasLast = false
  /// Set by a repeated word or by a source's own failure; never cleared.
  public private(set) var failed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Take the source's next assembled word. False when it repeats the word
  /// before it or the source has already failed.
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

/// The outcome of filling words from a sample source.
public enum RvEntropyFill: Equatable, Sendable {
  /// Every word holds entropy.
  case filled
  /// The draws allowed ran out while the source was in BIST or WAIT. The
  /// words are zero; the caller may try again later.
  case starved
  /// The source is DEAD, answered outside the Zkr interface, or failed its
  /// health test. The words are zero and every later fill with this health
  /// state fails too.
  case failed
}

/// Fill `words` from `source` with at most `draws` seed-CSR polls, successful
/// ES16 polls included. Four sixteen-bit samples make one word; the first
/// sample is the word's low sixteen bits. BIST and WAIT are transient busy
/// states. DEAD and malformed machine evidence fail the source permanently.
/// All of the words are entropy or all are zero: a partial fill is erased,
/// so a caller that ignores the result cannot use a half-seeded buffer as a
/// seed. `health` belongs to the source and must be the same state on every
/// fill from it.
@_semantics("tarwin.context.any")
public func rv64FillEntropy<let count: Int, Source: RvEntropySamples>(
  _ words: inout InlineArray<count, UInt64>,
  from source: inout Source,
  health: inout RvEntropyHealth,
  draws: Int
) -> RvEntropyFill {
  var outcome = RvEntropyFill.filled
  var filled = 0
  var remaining = draws
  var word: UInt64 = 0
  var samples = 0
  if health.failed { outcome = .failed }
  while outcome == .filled && filled < count {
    guard remaining > 0 else {
      outcome = .starved
      break
    }
    remaining -= 1
    switch source.draw() {
    case .entropy(let sample):
      word |= UInt64(sample) << (samples * 16)
      samples += 1
      if samples == 4 {
        if health.admit(word) {
          words[filled] = word
          filled += 1
        } else {
          outcome = .failed
        }
        word = 0
        samples = 0
      }
    case .builtInSelfTest, .waiting:
      continue
    case .dead, .malformed:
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

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_seed_csr") private func readSeedCSR() -> UInt64

  /// Perform exactly one Zkr seed-CSR poll and decode its architectural
  /// status. Retrying WAIT, deciding whether BIST may complete, or treating
  /// DEAD as terminal platform evidence are caller policy; hiding a loop here
  /// could make entropy collection an unbounded interrupt-disabled section.
  /// Use requires machine-wide Zkr evidence plus the platform's supervisor
  /// access delegation.
  @_semantics("tarwin.context.any")
  public func rv64HardwareEntropySample() -> RvHardwareEntropyRead {
    rvHardwareEntropyRead(readSeedCSR())
  }

  /// The architectural Zkr entropy source: every draw is one `seed` CSR
  /// poll. Constructing it requires both machine-wide Zkr evidence and the
  /// platform's delegation of supervisor access to the CSR; without the
  /// second proof the same instruction is an illegal-instruction trap, not an
  /// entropy interface.
  public struct Rv64ProcessorEntropy: RvEntropySamples, Sendable {
    @_semantics("tarwin.context.any")
    public init?(hardwareEntropyOnEveryCPU: Bool, supervisorSeedAccessDelegated: Bool) {
      guard hardwareEntropyOnEveryCPU && supervisorSeedAccessDelegated else { return nil }
    }

    @_semantics("tarwin.context.any")
    public mutating func draw() -> RvHardwareEntropyRead {
      rv64HardwareEntropySample()
    }
  }
#endif
