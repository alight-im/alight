// Arm ARM ID_AA64{PFR,ISAR,MMFR,ZFR,SMFR} register fields, TVISA §30.2 and
// Tarwin §5.1. Accept only recognized encodings for mandatory features. A
// single CPU's result says nothing about other cores, PSCI, firmware trust,
// GIC topology or applied security controls.
public struct ArmOptionalProcessorFeatures: OptionSet, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public static let mte2 = Self(rawValue: 1 << 0)
  public static let mte3 = Self(rawValue: 1 << 1)
  public static let gcs = Self(rawValue: 1 << 2)
  public static let fpac = Self(rawValue: 1 << 3)
  public static let epan = Self(rawValue: 1 << 4)
  public static let gicv4_1 = Self(rawValue: 1 << 5)
  public static let lpa2Stage1 = Self(rawValue: 1 << 6)
  public static let lpa2Stage2 = Self(rawValue: 1 << 7)
  public static let nv2 = Self(rawValue: 1 << 8)
  public static let rme = Self(rawValue: 1 << 9)
  public static let sve2 = Self(rawValue: 1 << 10)
  public static let sme2 = Self(rawValue: 1 << 11)

  /// FEAT_LPA2 usable by both Tarwin's stage-one tables and the hypervisor's
  /// stage-two tables. Section 5.1 makes the feature useful only as a pair.
  public var lpa2: Bool { contains(.lpa2Stage1) && contains(.lpa2Stage2) }
}

public struct ArmProcessorFeatures {
  public let baseline: Bool
  public let w0Registers: Bool

  // Mandatory Tarwin §5.1 CPU facts decodable from feature registers.
  public let el2: Bool
  public let el2Implemented: Bool
  public let vhe: Bool
  public let pan: Bool
  public let pan2: Bool
  public let translationGranule16: Bool
  public let gicv3: Bool
  public let genericTimer: Bool

  // Optional features are exact CPU-local facts. Before use, the SMP
  // composition intersects this set across every online core: Tarwin §5.1
  // counts a feature as present only when every core has it.
  public let optionalFeatures: ArmOptionalProcessorFeatures

  // Architectural facts used by memory-error handling and ASID allocation.
  public let rasVersion: UInt8
  public let asidBits: UInt8
  public let physicalAddressBits: UInt8

  public init?(_ raw: UnsafeBufferPointer<UInt64>) {
    guard raw.count >= 12 else { return nil }
    func field(_ index: Int, _ shift: Int) -> UInt64 { raw[index] >> shift & 15 }
    func optionalField(_ index: Int, _ shift: Int) -> UInt64 {
      raw.count > index ? field(index, shift) : 0
    }

    let panField = field(7, 20)
    let gicField = field(1, 24)
    let granule16Field = field(6, 20)
    let pac =
      (1...6).contains(field(4, 4)) || (1...6).contains(field(4, 8))
      || (1...6).contains(field(5, 12))

    el2 = raw[0] == 8
    el2Implemented = (1...2).contains(field(1, 8))
    vhe = field(7, 8) == 1
    pan = (1...3).contains(panField)
    pan2 = (2...3).contains(panField)
    translationGranule16 = (1...2).contains(granule16Field)
    gicv3 = field(1, 24) == 1 || field(1, 24) == 3
    genericTimer = raw[9] > 0 && raw[9] <= UInt32.max

    baseline =
      field(1, 16) == 1 && field(1, 20) == 1  // FP16 scalar and vector
      && field(3, 16) == 1 && (2...3).contains(field(3, 20))  // CRC32, LSE
      && field(8, 32) == 1 && field(3, 28) == 1 && field(3, 44) == 1  // LSE2, RDM, DP
      && (2...3).contains(field(4, 20)) && field(4, 12) == 1 && field(4, 16) == 1  // RCpc2, JSCVT, FCMA
      && field(4, 32) == 1 && field(3, 52) == 2 && field(4, 36) == 1  // FRINTTS, FLAGM2, SB
      && (1...2).contains(field(2, 4)) && field(2, 0) == 1 && pac
    w0Registers =
      baseline && el2 && el2Implemented && vhe && translationGranule16 && pan2 && gicv3
      && genericTimer

    var optional = ArmOptionalProcessorFeatures()
    let mte = field(2, 8)
    if mte == 2 || mte == 3 { optional.insert(.mte2) }
    if mte == 3 { optional.insert(.mte3) }
    if field(2, 44) == 1 { optional.insert(.gcs) }

    // FPAC is encoded independently in each pointer-authentication field.
    // FPACCOMBINE includes the architected fault-on-corruption behavior;
    // PAuth_LR is a separate later feature and is not treated as evidence.
    for (index, shift) in [(4, 4), (4, 8), (5, 12)] {
      let value = field(index, shift)
      if value == 4 || value == 5 { optional.insert(.fpac) }
    }
    if panField == 3 { optional.insert(.epan) }
    if gicField == 3 { optional.insert(.gicv4_1) }

    // For Tarwin's mandatory 16 KiB granule, FEAT_LPA2 is the 52-bit
    // encoding in the stage-one TGran16 field and the explicit 52-bit
    // encoding in the stage-two TGran16_2 field.
    if granule16Field == 2 { optional.insert(.lpa2Stage1) }
    if field(6, 32) == 3 { optional.insert(.lpa2Stage2) }

    // ID_AA64MMFR4 did not exist before FEAT_NV2; its zero reset encoding is
    // the original NV/NV2 combination. NV2_ONLY still supplies FEAT_NV2.
    let nvFraction = optionalField(16, 20)
    if field(8, 24) == 2 && nvFraction <= 1 { optional.insert(.nv2) }
    if field(1, 52) == 1 { optional.insert(.rme) }

    // SVE2 requires both the base SVE implementation bit and a nonzero
    // SVEver. SME2 has its architected encoding directly in ID_AA64PFR1.
    if field(1, 32) == 1 && optionalField(13, 0) >= 1 { optional.insert(.sve2) }
    if field(2, 24) == 2 { optional.insert(.sme2) }
    optionalFeatures = optional

    rasVersion = UInt8(field(1, 28))
    let asidEncoding = field(6, 4)
    asidBits = asidEncoding == 2 ? 16 : 8
    switch field(6, 0) {
    case 0: physicalAddressBits = 32
    case 1: physicalAddressBits = 36
    case 2: physicalAddressBits = 40
    case 3: physicalAddressBits = 42
    case 4: physicalAddressBits = 44
    case 5: physicalAddressBits = 48
    case 6: physicalAddressBits = 52
    case 7: physicalAddressBits = 56
    default: physicalAddressBits = 0
    }
  }
}
