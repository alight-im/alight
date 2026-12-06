/// The exact aarch64 processor identity consumed by CPU admission and by the
/// train-versioned mitigation-table lookup of Tarwin §25.8. MIDR_EL1 is
/// machine evidence: its implementer, variant, architecture, primary part
/// number and revision are all representable here. Whether a row exists for
/// the identity, whether an architecture encoding is valid for Tarwin and
/// whether heterogeneous CPUs may form one machine are admission decisions
/// owned above this primitive.
public struct ArmProcessorIdentity: Equatable, Sendable {
  /// Complete MIDR_EL1 evidence. It is retained because implementer-defined
  /// or future bits are still machine evidence even when Tarwin does not
  /// interpret them.
  public let rawMIDR: UInt64
  /// Implementer code, MIDR bits 31...24.
  public let implementer: UInt8
  /// Implementer-defined variant, MIDR bits 23...20.
  public let variant: UInt8
  /// Architecture encoding, MIDR bits 19...16. The value `0xf` means the
  /// architectural feature registers define the architecture; other encodings
  /// are historical or reserved evidence, not silently rejected here.
  public let architecture: UInt8
  /// Primary part number, MIDR bits 15...4.
  public let part: UInt16
  /// Revision, MIDR bits 3...0.
  public let revision: UInt8

  /// Decode raw MIDR_EL1. Every 64-bit input is representable because reads
  /// at the implemented width may contain implementation-defined upper bits
  /// on a future architecture; dropping them here would make cross-core and
  /// diagnostic comparison lossy.
  @_semantics("tarwin.context.any")
  public init(rawMIDR: UInt64) {
    self.rawMIDR = rawMIDR
    implementer = UInt8(truncatingIfNeeded: rawMIDR >> 24)
    variant = UInt8(truncatingIfNeeded: rawMIDR >> 20) & 0xf
    architecture = UInt8(truncatingIfNeeded: rawMIDR >> 16) & 0xf
    part = UInt16(truncatingIfNeeded: rawMIDR >> 4) & 0xfff
    revision = UInt8(truncatingIfNeeded: rawMIDR) & 0xf
  }

  /// Decode MIDR_EL1 from the fixed processor-register snapshot used by
  /// `ArmProcessorFeatures`: word 10 is MIDR_EL1. Truncated evidence is no
  /// identity rather than a partially zero processor. Other snapshot words
  /// are not used because MPIDR_EL1 is topology and feature evidence rather
  /// than the CPU model identity consumed by the mitigation table.
  // Invariant: `words.count >= 11` is checked first, and only word 10 is read.
  @_semantics("tarwin.context.any")
  public init?(snapshot words: UnsafeBufferPointer<UInt64>) {
    guard words.count >= 11 else { return nil }
    unsafe self.init(rawMIDR: words[10])
  }

  /// Whether this identity is the implementer/part pair named by a CPU-model
  /// mitigation row. Variant and revision remain exact evidence but do not
  /// select a row: Tarwin's table deliberately carries implementer and part
  /// so a firmware update or stepping cannot silently leave the machine
  /// without the row's architectural controls.
  @_semantics("tarwin.context.any")
  public func matchesMitigationRow(implementer: UInt8, part: UInt16) -> Bool {
    self.implementer == implementer && self.part == part
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's identity through the production ID-register
  /// snapshot primitive. CPU admission composition serializes this read while
  /// the CPU is being admitted; a nil result means the snapshot storage or
  /// shape was not accepted, never that unknown implementer bits make the CPU
  /// invalid. Unknown identities are exactly what the mitigation table must
  /// reject rather than a decode failure.
  // Invariant: `values` is a local seventeen-word `InlineArray` that lives
  // for the whole closure; `armReadProcessorIDRegisters` writes exactly the
  // architectural snapshot into it and only word 10 is read here.
  @_semantics("tarwin.context.any")
  @unsafe public func armReadProcessorIdentity() -> ArmProcessorIdentity? {
    var values = InlineArray<17, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &values) { raw in
      let words = unsafe raw.bindMemory(to: UInt64.self)
      guard unsafe armReadProcessorIDRegisters(into: words) else { return nil }
      return unsafe ArmProcessorIdentity(rawMIDR: words[10])
    }
  }
#endif
