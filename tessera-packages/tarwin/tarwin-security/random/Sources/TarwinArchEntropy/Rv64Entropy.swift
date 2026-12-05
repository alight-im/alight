import TarwinArchRv64
import TarwinRandomCore

/// Zkr entropy in the canonical word-source shape. The architectural `seed`
/// CSR supplies sixteen bits at a time; one canonical word is exactly four
/// samples, first sample in the word's low sixteen bits. BIST and WAIT are
/// transient busy answers. DEAD or malformed evidence closes this source for
/// its life, independently of the collector's health state.
///
/// Samples already drawn toward an incomplete word remain inside the one
/// source across a busy answer: discarding them would waste entropy the
/// hardware will not return again, while emitting them piecemeal would break
/// the collector's word contract. They are volatile-erased when the source
/// fails. Every `draw` is still bounded, at four CSR polls.
public struct Rv64EntropyAdapter<Source: RvEntropySamples>: HardwareEntropyWords {
  private var source: Source
  private var partialWord: UInt64 = 0
  private var sampleCount = 0
  private var failed = false

  public init(source: Source) {
    self.source = source
  }

  private mutating func erasePartial() {
    withUnsafeMutableBytes(of: &partialWord) { volatileZeroBytes($0) }
    sampleCount = 0
  }

  public mutating func draw() -> HardwareEntropyWord {
    guard !failed else { return .failed }
    while sampleCount < 4 {
      switch source.draw() {
      case .entropy(let sample):
        partialWord |= UInt64(sample) << UInt64(sampleCount * 16)
        sampleCount += 1
      case .builtInSelfTest, .waiting:
        return .busy
      case .dead, .malformed(_):
        failed = true
        erasePartial()
        return .failed
      }
    }
    let word = partialWord
    erasePartial()
    return .word(word)
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  extension Rv64EntropyAdapter where Source == Rv64ProcessorEntropy {
    /// The architectural Zkr source. Construction requires both machine-wide
    /// Zkr evidence and the platform's supervisor delegation; without either
    /// the CSR is not an entropy interface and no poll is attempted.
    public init?(hardwareEntropyOnEveryCPU: Bool, supervisorSeedAccessDelegated: Bool) {
      guard let source = Rv64ProcessorEntropy(
        hardwareEntropyOnEveryCPU: hardwareEntropyOnEveryCPU,
        supervisorSeedAccessDelegated: supervisorSeedAccessDelegated)
      else { return nil }
      self.init(source: source)
    }
  }
#endif
