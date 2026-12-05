import TarwinArchAarch64
import TarwinRandomCore

/// An aarch64 entropy word source in the canonical hardware-entropy shape.
/// The architecture package owns the architectural or firmware attempt;
/// this adapter only renames its three exact outcomes so one collector owns
/// retry bounds, continuous health, byte order and erasure.
///
/// The machine composition keeps one value exclusively and serializes it
/// with the collector. Copying a live source is outside the contract: a
/// firmware source can hold not-yet-delivered words from one hardware reply.
public struct Aarch64EntropyAdapter<Source: ArmEntropyWords>: HardwareEntropyWords {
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

extension Aarch64EntropyAdapter {
  /// The SoC TRNG firmware interface as a canonical entropy source. Nil
  /// when firmware does not implement the required interface; no entropy is
  /// drawn during probing beyond the interface's own version/feature calls.
  public init?<Firmware: ArmEntropyFirmware>(
    firmware: Firmware
  ) where Source == ArmFirmwareEntropy<Firmware> {
    guard let source = ArmFirmwareEntropy(firmware: firmware) else { return nil }
    self.init(source: source)
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  extension Aarch64EntropyAdapter where Source == ArmProcessorEntropy {
    /// FEAT_RNG as a canonical entropy source. Construction requires proof
    /// that every processor has the feature; without it the register does
    /// not exist machine-wide and no draw is attempted.
    public init?(processorRandomOnEveryCPU: Bool) {
      guard let source = ArmProcessorEntropy(
        processorRandomOnEveryCPU: processorRandomOnEveryCPU)
      else { return nil }
      self.init(source: source)
    }
  }

  extension Aarch64EntropyAdapter where Source == ArmFirmwareEntropy<ArmSecureMonitorEntropyCalls> {
    /// The secure monitor's TRNG firmware interface as a canonical entropy
    /// source on hardware where the processor source is absent.
    public static func secureMonitor() -> Self? {
      guard let source = ArmFirmwareEntropy(firmware: ArmSecureMonitorEntropyCalls())
      else { return nil }
      return Self(source: source)
    }
  }
#endif
