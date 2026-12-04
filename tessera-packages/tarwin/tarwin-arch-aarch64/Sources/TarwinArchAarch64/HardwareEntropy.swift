// The platform entropy source on aarch64 (Tarwin section 5.2, row "Random";
// decision AA-065).
//
// Section 5.2 requires a hardware entropy source and names two a processor
// package can reach: FEAT_RNG and a SoC's generator. The first is the
// RNDRRS register, one reseeded word a read. The second is reached through
// firmware: the Arm True Random Number Generator Firmware Interface
// (DEN0098), three calls of the SMC calling convention that hand out up to
// 192 bits of conditioned entropy each. This file selects between them,
// decodes the firmware's answers, and fills a caller's words from either
// under a bound on the number of draws and a continuous health test, so
// that a source that is busy, absent or stuck is never mistaken for
// entropy. The kernel draws from it where the specification asks for fresh
// entropy after boot (section 7.6: the next kernel's placement at a soft
// reboot; section 13.9: the positions of mappings).

/// One draw from an entropy source.
public enum ArmEntropyWord: Equatable, Sendable {
  /// Sixty-four bits of entropy.
  case word(UInt64)
  /// The source has nothing now and may have later (RNDRRS's failure
  /// indication, the firmware's NO_ENTROPY).
  case busy
  /// The source is not there or answers outside its interface. It is not
  /// asked again.
  case failed
}

/// A source of entropy words. A draw is one bounded operation: one register
/// read or at most one firmware call.
public protocol ArmEntropyWords {
  @_semantics("tarwin.context.any")
  mutating func draw() -> ArmEntropyWord
}

/// The continuous health test over a source's words: the repetition count
/// test of NIST SP 800-90B section 4.4.1 for samples claimed to carry full
/// entropy. Two equal consecutive 64-bit words have probability 2^-64 from
/// a working source, so the cutoff is two: a repeat fails the source for
/// good. This is what catches a generator stuck at one value, which
/// otherwise reports success on every read.
public struct ArmEntropyHealth: Equatable, Sendable {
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
public enum ArmEntropyFill: Equatable, Sendable {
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
/// state on every fill from it.
@_semantics("tarwin.context.any")
public func armFillEntropy<let count: Int, Source: ArmEntropyWords>(
  _ words: inout InlineArray<count, UInt64>,
  from source: inout Source,
  health: inout ArmEntropyHealth,
  draws: Int
) -> ArmEntropyFill {
  var outcome = ArmEntropyFill.filled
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

// MARK: - The firmware interface

/// The function identifiers of the Arm TRNG firmware interface (DEN0098
/// section 2). All are fast calls of the standard secure service range;
/// `random64` is the SMC64 form, the one an AArch64 caller uses.
public enum ArmTRNGFunctionID: UInt32, Equatable, Sendable {
  case version = 0x8400_0050
  case features = 0x8400_0051
  case uuid = 0x8400_0052
  case random64 = 0xc400_0053
}

/// The four result registers of an SMC calling convention call.
public struct ArmSMCCCResults: Equatable, Sendable {
  public var x0: UInt64
  public var x1: UInt64
  public var x2: UInt64
  public var x3: UInt64

  @_semantics("tarwin.context.any")
  public init(x0: UInt64, x1: UInt64, x2: UInt64, x3: UInt64) {
    self.x0 = x0
    self.x1 = x1
    self.x2 = x2
    self.x3 = x3
  }
}

/// The firmware an entropy source calls: one call with one argument, the
/// four result registers back. On a machine it is the secure monitor
/// (`ArmSecureMonitorEntropyCalls`).
public protocol ArmEntropyFirmware {
  @_semantics("tarwin.context.any")
  mutating func call(_ function: ArmTRNGFunctionID, _ argument: UInt64) -> ArmSMCCCResults
}

/// A version of the TRNG firmware interface.
public struct ArmTRNGVersion: Equatable, Sendable {
  public let major: UInt16
  public let minor: UInt16

  @_semantics("tarwin.context.any")
  public init(major: UInt16, minor: UInt16) {
    self.major = major
    self.minor = minor
  }

  /// Decode the result of TRNG_VERSION: a 32-bit word in W0 with bit 31
  /// clear, the major version in bits 30:16 and the minor in bits 15:0. A
  /// negative word (NOT_SUPPORTED from firmware without the interface) or
  /// anything in the upper half of X0 is no version.
  @_semantics("tarwin.context.any")
  public init?(returnWord: UInt64) {
    guard returnWord >> 31 == 0 else { return nil }
    major = UInt16(truncatingIfNeeded: returnWord >> 16)
    minor = UInt16(truncatingIfNeeded: returnWord)
  }

  /// The interface this package speaks is major version 1. A later major
  /// version may change the calls, so it is not used.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool { major == 1 }
}

/// Decode TRNG_FEATURES for one function: a 32-bit word, negative when the
/// function is not implemented.
@_semantics("tarwin.context.any")
public func armTRNGFunctionIsImplemented(featuresResult: UInt64) -> Bool {
  featuresResult >> 31 == 0
}

/// What TRNG_RND64 answered.
public enum ArmTRNGRead: Equatable, Sendable {
  /// The entropy asked for: bits 63:0, 127:64 and 191:128 of it.
  case entropy(low: UInt64, middle: UInt64, high: UInt64)
  /// NO_ENTROPY: nothing now, ask again later.
  case noEntropy
  /// NOT_SUPPORTED, INVALID_PARAMETERS, an undefined status, or entropy
  /// with bits set above the number asked for, which the interface says
  /// are zero. Firmware that answers so is not an entropy source.
  case refused
}

/// The most TRNG_RND64 hands out in one call.
public let armTRNGMaximumBits: UInt64 = 192

/// Decode the result registers of TRNG_RND64 called for `bits` bits
/// (1...192). X0 is the status, a signed 64-bit word; X3 holds bits 63:0
/// of the entropy, X2 bits 127:64 and X1 bits 191:128.
@_semantics("tarwin.context.any")
public func armTRNGDecodeRandom64(_ results: ArmSMCCCResults, bits: UInt64) -> ArmTRNGRead {
  guard bits >= 1, bits <= armTRNGMaximumBits else { return .refused }
  switch Int64(bitPattern: results.x0) {
  case 0:
    break
  case -3:
    return .noEntropy
  default:
    return .refused
  }
  // The words in order of significance, and how many bits of each were
  // asked for; what lies above must be zero.
  var remaining = bits
  var index = 0
  while index < 3 {
    let word = index == 0 ? results.x3 : index == 1 ? results.x2 : results.x1
    if remaining >= 64 {
      remaining -= 64
    } else {
      guard word >> remaining == 0 else { return .refused }
      remaining = 0
    }
    index += 1
  }
  return .entropy(low: results.x3, middle: results.x2, high: results.x1)
}

/// The entropy source behind the TRNG firmware interface. One firmware call
/// yields three words; the two not handed out are kept for the next draws
/// and erased as they leave.
public struct ArmFirmwareEntropy<Firmware: ArmEntropyFirmware>: ArmEntropyWords {
  public private(set) var firmware: Firmware
  public let version: ArmTRNGVersion
  private var spare: (UInt64, UInt64) = (0, 0)
  private var spareCount: UInt8 = 0
  private var refused = false

  /// Find the interface: TRNG_VERSION must name major version 1 and
  /// TRNG_FEATURES must report TRNG_RND64. Nil when firmware has no such
  /// source; no entropy is drawn.
  @_semantics("tarwin.context.any")
  public init?(firmware: Firmware) {
    var firmware = firmware
    guard let version = ArmTRNGVersion(returnWord: firmware.call(.version, 0).x0),
      version.supportsTarwin,
      armTRNGFunctionIsImplemented(
        featuresResult: firmware.call(.features, UInt64(ArmTRNGFunctionID.random64.rawValue)).x0)
    else { return nil }
    self.firmware = firmware
    self.version = version
  }

  @_semantics("tarwin.context.any")
  public mutating func draw() -> ArmEntropyWord {
    if refused { return .failed }
    if spareCount == 2 {
      let word = spare.0
      spare.0 = 0
      spareCount = 1
      return .word(word)
    }
    if spareCount == 1 {
      let word = spare.1
      spare.1 = 0
      spareCount = 0
      return .word(word)
    }
    let results = firmware.call(.random64, armTRNGMaximumBits)
    switch armTRNGDecodeRandom64(results, bits: armTRNGMaximumBits) {
    case .entropy(let low, let middle, let high):
      spare = (middle, high)
      spareCount = 2
      return .word(low)
    case .noEntropy:
      return .busy
    case .refused:
      refused = true
      return .failed
    }
  }
}

// MARK: - Selection

/// The entropy sources of section 5.2 this package reaches.
public enum ArmEntropySourceKind: UInt8, Equatable, Sendable {
  /// FEAT_RNG on every processor: RNDRRS.
  case processor = 1
  /// The SoC's generator behind the TRNG firmware interface.
  case firmware = 2
}

/// Which source the machine has. The processor's is taken when every
/// processor has it (section 5.1: a feature counts as present only then),
/// because a read costs no entry into firmware and a thread may draw on
/// whichever processor it runs; otherwise firmware's, when it implements
/// the interface. Nil means neither: the machine's entropy source of
/// section 5.2 must then be its root of trust, which is not this
/// package's.
@_semantics("tarwin.context.any")
public func armEntropySourceKind(
  processorRandomOnEveryCPU: Bool, firmwareInterface: Bool
) -> ArmEntropySourceKind? {
  if processorRandomOnEveryCPU { return .processor }
  if firmwareInterface { return .firmware }
  return nil
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_smccc_call")
  @_semantics("tarwin.context.any")
  private func secureMonitorCall(
    _ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64,
    _ results: UnsafeMutablePointer<UInt64>)

  /// The secure monitor as the entropy firmware: Tarwin runs at EL2, so
  /// the conduit is SMC, as for PSCI (`ArmPSCIClient`). Firmware without
  /// the interface answers NOT_SUPPORTED to an unknown function, which
  /// `ArmFirmwareEntropy.init` reads as no source. Section 5.1 requires
  /// PSCI 1.1, whose firmware implements the calling convention the
  /// interface needs.
  public struct ArmSecureMonitorEntropyCalls: ArmEntropyFirmware, Sendable {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public mutating func call(
      _ function: ArmTRNGFunctionID, _ argument: UInt64
    ) -> ArmSMCCCResults {
      var words = InlineArray<4, UInt64>(repeating: 0)
      var span = words.mutableSpan
      // Invariant: the span covers the four words of `words`, which live
      // for the whole call; the routine writes exactly four words there.
      span.withUnsafeMutableBufferPointer { buffer in
        // Invariant: an InlineArray of four words has a base address.
        unsafe secureMonitorCall(
          UInt64(function.rawValue), argument, 0, 0, buffer.baseAddress!)
      }
      return ArmSMCCCResults(x0: words[0], x1: words[1], x2: words[2], x3: words[3])
    }
  }

  /// FEAT_RNG as the entropy source: every draw is one read of RNDRRS, a
  /// word from a freshly reseeded generator. RNDR is not used: its words
  /// come from a deterministic generator between reseeds and are not seed
  /// material (`armHardwareRandomReseededWord`).
  public struct ArmProcessorEntropy: ArmEntropyWords, Sendable {
    /// For a machine whose every processor has FEAT_RNG
    /// (`ArmProcessorSetFeatures.randomNumberGeneratorOnEveryCPU`): the
    /// register does not exist without it.
    @_semantics("tarwin.context.any")
    public init?(processorRandomOnEveryCPU: Bool) {
      guard processorRandomOnEveryCPU else { return nil }
    }

    @_semantics("tarwin.context.any")
    public mutating func draw() -> ArmEntropyWord {
      var word: UInt64 = 0
      // Invariant: `word` is an aligned local that outlives the call, and
      // the initializer has the proof that RNDRRS exists on this processor.
      let read = withUnsafeMutablePointer(to: &word) { pointer in
        unsafe armHardwareRandomReseededWord(into: pointer)
      }
      return read ? .word(word) : .busy
    }
  }
#endif
