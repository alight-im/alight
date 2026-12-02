import TarwinArchX64
import TarwinRandomCore

/// An x64 entropy word source in the canonical hardware-entropy shape. The
/// architecture package owns the RDSEED attempt; this adapter only renames
/// its three exact outcomes so one collector owns retry bounds, continuous
/// health, byte order and erasure. RDSEED's transient underflow remains busy,
/// never a weak zero word.
public struct X64EntropyAdapter<Source: X64EntropyWords>: HardwareEntropyWords {
  private var source: Source

  public init(source: Source) {
    self.source = source
  }

  public mutating func draw() -> HardwareEntropyWord {
    switch source.draw() {
    case .word(let word): return .word(word)
    case .busy: return .busy
    case .failed: return .failed
    }
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  extension X64EntropyAdapter where Source == X64ProcessorEntropy {
    /// The architectural RDSEED source. Construction requires machine-wide
    /// feature evidence; without it the instruction is not part of the
    /// admitted machine and no attempt is made.
    public init?(randomSeedOnEveryCPU: Bool) {
      guard let source = X64ProcessorEntropy(randomSeedOnEveryCPU: randomSeedOnEveryCPU)
      else { return nil }
      self.init(source: source)
    }
  }
#endif
