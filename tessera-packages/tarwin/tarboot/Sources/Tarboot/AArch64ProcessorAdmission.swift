/// Boot-time decoding of the AArch64 ID-register evidence required by
/// section 5.1. The kernel's architecture package owns runtime use of the
/// same architectural facts; tarboot carries this small no-allocation
/// admission decoder so its boot-half boundary does not depend on runtime
/// kernel code.
///
/// The input layout is the boot snapshot's exact little-endian word order:
/// 0 CurrentEL, 1 ID_AA64PFR0, 2 ID_AA64PFR1, 3 ID_AA64ISAR0,
/// 4 ID_AA64ISAR1, 5 ID_AA64ISAR2, 6 ID_AA64MMFR0, 7 ID_AA64MMFR1,
/// 8 ID_AA64MMFR2, 9 the 32-bit CNTFRQ zero-extended, 10 MIDR and 11 MPIDR.
/// Words 12–16 may extend it with PFR2, ZFR0, SMFR0, MMFR3 and MMFR4; absent
/// extension words have the architectural zero reset meaning for the optional
/// features decoded here.
/// The caller must have obtained the words on the CPU being admitted; this
/// function establishes no SMP-wide uniformity by itself.
public struct AArch64ProcessorAdmission: Equatable, Sendable {
  /// Whether this one CPU satisfies every mandatory section 5.1 register
  /// requirement for a W0-capable AArch64 target.
  public let mandatory: Bool
  /// Optional feature bits use the same first twelve positions as the
  /// kernel architecture package: MTE2, MTE3, GCS, FPAC, EPAN, GICv4.1,
  /// stage-1 LPA2, stage-2 LPA2, NV2, RME, SVE2 and SME2. Bits 16...25 are
  /// tarboot's TVISA user-feature evidence: RNG, AES, PMULL, SHA1, SHA2,
  /// SHA3, SHA512, FHM, BF16 and I8MM. The kernel architecture package does
  /// not use those bits; they exist so the boot loader can admit the CPU
  /// targets publication builds (TVISA section 30.2) when every core has
  /// them.
  public let optionalFeatures: UInt64

  // Individual mandatory evidence, retained so both loader forms can report
  // the same first shortfall without redecoding the architectural snapshot.
  /// The complete fixed `aarch64.base` instruction and system-feature
  /// closure decoded from the ID registers.
  public let architectureClosure: Bool
  /// CurrentEL is EL2 in the evidence captured on this CPU.
  public let runningAtEL2: Bool
  /// The CPU implements EL2 at all.
  public let el2Implemented: Bool
  /// The CPU implements FEAT_VHE.
  public let virtualHostExtensions: Bool
  /// The CPU implements FEAT_PAN2.
  public let pan2: Bool
  /// The CPU implements the 16 KiB translation granule.
  public let translationGranule16: Bool
  /// The CPU implements the GICv3 system-register interface.
  public let gicv3SystemRegisters: Bool
  /// The generic timer reports a nonzero architectural frequency.
  public let genericTimer: Bool

  public init(
    mandatory: Bool, optionalFeatures: UInt64, architectureClosure: Bool,
    runningAtEL2: Bool, el2Implemented: Bool, virtualHostExtensions: Bool,
    pan2: Bool, translationGranule16: Bool, gicv3SystemRegisters: Bool,
    genericTimer: Bool
  ) {
    self.mandatory = mandatory
    self.optionalFeatures = optionalFeatures
    self.architectureClosure = architectureClosure
    self.runningAtEL2 = runningAtEL2
    self.el2Implemented = el2Implemented
    self.virtualHostExtensions = virtualHostExtensions
    self.pan2 = pan2
    self.translationGranule16 = translationGranule16
    self.gicv3SystemRegisters = gicv3SystemRegisters
    self.genericTimer = genericTimer
  }
}

@inline(__always) private func field(_ raw: UnsafeBufferPointer<UInt64>, _ index: Int, _ shift: Int)
  -> UInt64
{
  raw[index] >> shift & 15
}

public func admitAArch64ProcessorEvidence(
  _ raw: UnsafeBufferPointer<UInt64>
) -> AArch64ProcessorAdmission? {
  // CurrentEL has architectural meaning only in bits 3...2; every other bit
  // is reserved zero. CNTFRQ is a 32-bit frequency register zero-extended in
  // this snapshot. Reserved capture bits are malformed evidence, not a CPU
  // that merely lacks a mandatory feature. A tail past MMFR4 is likewise not
  // ignorable: this snapshot has no version word that could define it.
  guard raw.count >= 12, raw.count <= 17, raw[0] & ~UInt64(0xc) == 0,
    raw[9] <= UInt64(UInt32.max)
  else { return nil }

  let panField = field(raw, 7, 20)
  let gicField = field(raw, 1, 24)
  let granule16Field = field(raw, 6, 20)
  let pac =
    (1...6).contains(field(raw, 4, 4)) || (1...6).contains(field(raw, 4, 8))
    || (1...6).contains(field(raw, 5, 12))

  let el2 = raw[0] == 8
  let el2Implemented = (1...2).contains(field(raw, 1, 8))
  let vhe = field(raw, 7, 8) == 1
  let pan2 = (2...3).contains(panField)
  let translationGranule16 = (1...2).contains(granule16Field)
  let gicv3 = gicField == 1 || gicField == 3
  let genericTimer = raw[9] > 0 && raw[9] <= UInt64(UInt32.max)

  let baseline =
    field(raw, 1, 16) == 1 && field(raw, 1, 20) == 1
    && field(raw, 3, 16) == 1 && (2...3).contains(field(raw, 3, 20))
    && field(raw, 8, 32) == 1 && field(raw, 3, 28) == 1 && field(raw, 3, 44) == 1
    && (2...3).contains(field(raw, 4, 20)) && field(raw, 4, 12) == 1
    && field(raw, 4, 16) == 1 && field(raw, 4, 32) == 1
    && field(raw, 3, 52) == 2 && field(raw, 4, 36) == 1
    && (1...2).contains(field(raw, 2, 4)) && field(raw, 2, 0) == 1 && pac

  var optional: UInt64 = 0
  let mte = field(raw, 2, 8)
  if mte == 2 || mte == 3 { optional |= 1 << 0 }
  if mte == 3 { optional |= 1 << 1 }
  if field(raw, 2, 44) == 1 { optional |= 1 << 2 }

  // FPAC is encoded independently in each pointer-authentication field.
  let fpac0 = field(raw, 4, 4)
  let fpac1 = field(raw, 4, 8)
  let fpac2 = field(raw, 5, 12)
  if fpac0 == 4 || fpac0 == 5 || fpac1 == 4 || fpac1 == 5 || fpac2 == 4 || fpac2 == 5 {
    optional |= 1 << 3
  }
  if panField == 3 { optional |= 1 << 4 }
  if gicField == 3 { optional |= 1 << 5 }
  if granule16Field == 2 { optional |= 1 << 6 }
  if field(raw, 6, 32) == 3 { optional |= 1 << 7 }

  let nvFraction = raw.count > 16 ? field(raw, 16, 20) : 0
  if field(raw, 8, 24) == 2 && nvFraction <= 1 { optional |= 1 << 8 }
  if field(raw, 1, 52) == 1 { optional |= 1 << 9 }
  let sveVersion = raw.count > 13 ? field(raw, 13, 0) : 0
  if field(raw, 1, 32) == 1 && sveVersion >= 1 { optional |= 1 << 10 }
  if field(raw, 2, 24) == 2 { optional |= 1 << 11 }

  // TVISA user features of the publication targets. These are exact CPU-local
  // facts; `CpuIntersection` decides whether the machine may use them. The
  // feature-register encodings are architecturally additive, so only the
  // encodings Arm assigns to the feature are evidence.
  if field(raw, 3, 60) == 1 { optional |= 1 << 16 }  // FEAT_RNG
  let aes = field(raw, 3, 4)
  if aes == 1 || aes == 2 { optional |= 1 << 17 }  // FEAT_AES
  if aes == 2 { optional |= 1 << 18 }  // FEAT_PMULL
  if field(raw, 3, 8) == 1 { optional |= 1 << 19 }  // FEAT_SHA1
  let sha2 = field(raw, 3, 12)
  if sha2 == 1 || sha2 == 2 { optional |= 1 << 20 }  // FEAT_SHA256
  if field(raw, 3, 32) == 1 { optional |= 1 << 21 }  // FEAT_SHA3
  if sha2 == 2 { optional |= 1 << 22 }  // FEAT_SHA512
  if field(raw, 3, 48) == 1 { optional |= 1 << 23 }  // FEAT_FHM
  if field(raw, 4, 44) == 1 { optional |= 1 << 24 }  // FEAT_BF16
  if field(raw, 4, 52) == 1 { optional |= 1 << 25 }  // FEAT_I8MM

  return AArch64ProcessorAdmission(
    mandatory:
      baseline && el2 && el2Implemented && vhe && translationGranule16 && pan2 && gicv3
      && genericTimer,
    optionalFeatures: optional,
    architectureClosure: baseline,
    runningAtEL2: el2,
    el2Implemented: el2Implemented,
    virtualHostExtensions: vhe,
    pan2: pan2,
    translationGranule16: translationGranule16,
    gicv3SystemRegisters: gicv3,
    genericTimer: genericTimer)
}

/// The first section 5.1 requirement one admitted-evidence CPU misses, in
/// stable diagnostic order.
///
/// This is operator evidence for the TARWIN-B0004 line, not an admission
/// rule: `admitAArch64ProcessorEvidence` remains the only decoder. Keeping
/// the mapping beside that decoder lets the UEFI application and raw payload
/// report the same shortfall instead of collapsing unlike failures into one
/// generic feature message. A CPU for which the decoder returned nil has
/// malformed evidence, not a feature shortfall this function can name.
public func aarch64ProcessorShortfall(_ processor: AArch64ProcessorAdmission) -> StaticString {
  if !processor.runningAtEL2 { return "tarboot was not entered at EL2" }
  if !processor.el2Implemented { return "a CPU does not implement EL2" }
  if !processor.virtualHostExtensions { return "a CPU lacks VHE" }
  if !processor.translationGranule16 { return "a CPU lacks the 16 KiB translation granule" }
  if !processor.pan2 { return "a CPU lacks PAN2" }
  if !processor.gicv3SystemRegisters { return "a CPU lacks the GICv3 system-register interface" }
  if !processor.genericTimer { return "a CPU has no usable generic timer frequency" }
  return "a CPU is below aarch64.base"
}
