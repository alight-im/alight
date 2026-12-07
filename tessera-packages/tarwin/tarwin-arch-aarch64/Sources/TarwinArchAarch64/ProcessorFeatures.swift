// Arm ARM ID_AA64{PFR,ISAR,MMFR,ZFR,SMFR} register fields, TVISA §30.2 and
// Tarwin §5.1. Accept only recognized encodings for mandatory features. A
// single CPU's result says nothing about other cores, PSCI, firmware trust,
// GIC topology or applied security controls.
public struct ArmOptionalProcessorFeatures: OptionSet, Sendable {
  public let rawValue: UInt32
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt32) { self.rawValue = rawValue }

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
  public static let translationControl2 = Self(rawValue: 1 << 12)
  public static let stage1PermissionIndirection = Self(rawValue: 1 << 13)
  public static let tlbiRange = Self(rawValue: 1 << 14)
  public static let stage1PermissionOverlay = Self(rawValue: 1 << 15)
  /// FEAT_HAFDBS hardware update of the descriptor access flag.
  public static let hardwareAccessFlag = Self(rawValue: 1 << 16)
  /// FEAT_HAFDBS hardware update of dirty bit state. Every implementation
  /// with this capability also has the access-flag update.
  public static let hardwareDirtyState = Self(rawValue: 1 << 17)
  /// FEAT_VMID16 sixteen-bit virtual-machine identifiers.
  public static let vmid16 = Self(rawValue: 1 << 18)
  /// FEAT_HAFT hardware update of table-descriptor access flags.
  public static let hardwareTableAccessFlag = Self(rawValue: 1 << 19)
  /// FEAT_HDBSS hardware dirty-state tracking-structure support.
  public static let hardwareDirtyBitmap = Self(rawValue: 1 << 20)
  /// FEAT_S2PIE stage-two permission indirection.
  public static let stage2PermissionIndirection = Self(rawValue: 1 << 21)
  /// FEAT_S2POE stage-two permission overlay.
  public static let stage2PermissionOverlay = Self(rawValue: 1 << 22)
  /// FEAT_AMUv1 activity-monitor counters. FEAT_AMUv1p1 supplies the same
  /// architected group-zero evidence Tarwin uses and is admitted as the same
  /// capability; the later extension's additional behavior is not required.
  public static let activityMonitors = Self(rawValue: 1 << 23)

  /// FEAT_LPA2 usable by both Tarwin's stage-one tables and the hypervisor's
  /// stage-two tables. Section 5.1 makes the feature useful only as a pair.
  @_semantics("tarwin.context.any")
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

  // Architectural facts used by entropy admission, memory-error handling and
  // ASID allocation. FEAT_RNG is one of the entropy sources accepted by
  // Tarwin §5.2; platform admission still needs firmware/TPM evidence when
  // the CPU source is absent.
  public let randomNumberGenerator: Bool
  public let rasVersion: UInt8
  public let asidBits: UInt8
  /// Implemented stage-two VMID width: exactly eight or sixteen bits. Zero
  /// records a reserved VMIDBits encoding, which is fail-closed evidence.
  public let vmidBits: UInt8
  public let physicalAddressBits: UInt8

  // Invariant: `raw.count >= 12` is checked first; `field` is called with
  // indices below 12, and `optionalField` checks its index against `raw.count`
  // before calling `field`.
  @_semantics("tarwin.context.any")
  public init?(_ raw: UnsafeBufferPointer<UInt64>) {
    guard raw.count >= 12 else { return nil }
    @_semantics("tarwin.context.any")
    func field(_ index: Int, _ shift: Int) -> UInt64 { unsafe raw[index] >> shift & 15 }
    @_semantics("tarwin.context.any")
    func optionalField(_ index: Int, _ shift: Int) -> UInt64 {
      raw.count > index ? field(index, shift) : 0
    }

    let panField = field(7, 20)
    let gicField = field(1, 24)
    let granule16Field = field(6, 20)
    let pac =
      (1...6).contains(field(4, 4)) || (1...6).contains(field(4, 8))
      || (1...6).contains(field(5, 12))

    el2 = unsafe raw[0] == 8
    el2Implemented = (1...2).contains(field(1, 8))
    vhe = field(7, 8) == 1
    pan = (1...3).contains(panField)
    pan2 = (2...3).contains(panField)
    translationGranule16 = (1...2).contains(granule16Field)
    gicv3 = field(1, 24) == 1 || field(1, 24) == 3
    genericTimer = unsafe raw[9] > 0 && raw[9] <= UInt32.max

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
    @_semantics("tarwin.context.any")
    func fpacFieldHasFaulting(_ index: Int, _ shift: Int) -> Bool {
      let value = field(index, shift)
      return value == 4 || value == 5
    }
    if fpacFieldHasFaulting(4, 4) || fpacFieldHasFaulting(4, 8)
      || fpacFieldHasFaulting(5, 12)
    {
      optional.insert(.fpac)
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
    // FEAT_TCR2 makes TCR2_EL2 architected; FEAT_S1PIE makes its PIE
    // control meaningful. Both machine-wide facts are required before a
    // guarded permission-indirection layout can be published. FEAT_S1POE
    // independently makes POR_EL2 and the leaf permission-overlay indices
    // architected. Each MMFR3 field has encoding one for implementation;
    // reserved encodings are not evidence the mechanism exists.
    if optionalField(15, 0) == 1 { optional.insert(.translationControl2) }
    if optionalField(15, 8) == 1 { optional.insert(.stage1PermissionIndirection) }
    if optionalField(15, 16) == 1 { optional.insert(.stage1PermissionOverlay) }
    // ID_AA64MMFR3.S2PIE is bits [15:12] and S2POE bits [23:20]. Encoding
    // one is implementation; other encodings are reserved evidence, never a
    // reason to assume the mechanism exists.
    if optionalField(15, 12) == 1 { optional.insert(.stage2PermissionIndirection) }
    if optionalField(15, 20) == 1 { optional.insert(.stage2PermissionOverlay) }
    // ID_AA64PFR0.AMU is bits [47:44]: encoding one is FEAT_AMUv1 and
    // encoding two is FEAT_AMUv1p1, which preserves the architected
    // group-zero counters. Other encodings are reserved evidence, never a
    // reason to assume any counter exists.
    if (1...2).contains(field(1, 44)) { optional.insert(.activityMonitors) }
    // ID_AA64MMFR1.HAFDBS is a threshold scale: nonzero supplies hardware
    // access-flag update, two and above supply dirty-bit update, three and
    // above supply table access-flag update, and four and above supply the
    // HDBSS tracking structure. The later mechanisms architecturally imply
    // the earlier update machinery, so treating them as mutually exclusive
    // would incorrectly withhold VTCR.HD or VTCR.HAFT capability.
    let hardwareUpdate = field(7, 0)
    if hardwareUpdate != 0 { optional.insert(.hardwareAccessFlag) }
    if hardwareUpdate >= 2 { optional.insert(.hardwareDirtyState) }
    if hardwareUpdate >= 3 { optional.insert(.hardwareTableAccessFlag) }
    if hardwareUpdate >= 4 { optional.insert(.hardwareDirtyBitmap) }
    // VMIDBits has exactly the same recognized shape as ASIDBits: zero for
    // eight bits and two for sixteen. Other values are reserved, never a
    // reason to assume the narrower architecture.
    let vmidEncoding = field(7, 4)
    vmidBits = switch vmidEncoding {
    case 0: 8
    case 2: 16
    default: 0
    }
    if vmidEncoding == 2 { optional.insert(.vmid16) }
    // ID_AA64ISAR0.TLB encoding 2 is FEAT_TLBIRANGE. Encoding 1 is only
    // FEAT_TLBIOS and does not make the range instructions architected.
    if field(3, 56) == 2 { optional.insert(.tlbiRange) }
    optionalFeatures = optional

    randomNumberGenerator = field(3, 60) == 1
    let rasField = field(1, 28)
    // FEAT_RASv1p1 has two architectural encodings: the direct RAS field
    // value, and the original RAS implementation value qualified by
    // RAS_frac. Normalize them before cross-core comparison: implementers may
    // report the same error-record architecture through different encodings
    // on a heterogeneous machine.
    rasVersion = UInt8(rasField == 1 && field(2, 12) == 1 ? 2 : rasField)
    let asidEncoding = field(6, 4)
    // ASIDBits has exactly two architected values: 0 for eight-bit ASIDs and
    // 2 for sixteen-bit ASIDs. Reserved encodings must not silently degrade
    // to eight bits: doing so could publish translations under a width the
    // implementation does not actually have.
    asidBits = switch asidEncoding {
    case 0: 8
    case 2: 16
    default: 0
    }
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

/// Cross-core admission evidence for a symmetric Tarwin CPU set. Tarwin §5.1
/// makes a machine unsupported when any CPU misses the mandatory feature set,
/// and allows an optional feature to be used only when every online core has
/// it. The composition therefore must not treat one boot-CPU snapshot as a
/// machine-wide answer.
///
/// The accumulator has fixed storage and no implicit allocation: the CPU
/// enumerator folds every core's `ArmProcessorFeatures` into it before the
/// first use of optional hardware behavior. ASID and physical-address widths
/// are exposed as minima because using the width of a different core can
/// create stale translations or truncate a physical frame number.
public struct ArmProcessorSetFeatures: Sendable {
  public private(set) var cpuCount: UInt32 = 0
  public private(set) var mandatoryOnEveryCPU = true
  public private(set) var commonOptionalFeatures = ArmOptionalProcessorFeatures()
  public private(set) var randomNumberGeneratorOnEveryCPU = true
  public private(set) var minimumASIDBits: UInt8 = 0
  public private(set) var minimumVMIDBits: UInt8 = 0
  public private(set) var minimumPhysicalAddressBits: UInt8 = 0
  public private(set) var uniformRASVersion: UInt8? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into the machine-wide evidence. Re-adding the same
  /// CPU is harmless to correctness but remains a composition error; CPU
  /// identity membership is owned by the enumerator, not this value.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: ArmProcessorFeatures) {
    if cpuCount == UInt32.max {
      mandatoryOnEveryCPU = false
      return
    }
    let first = cpuCount == 0
    cpuCount += 1
    mandatoryOnEveryCPU = mandatoryOnEveryCPU && cpu.w0Registers
    randomNumberGeneratorOnEveryCPU = randomNumberGeneratorOnEveryCPU && cpu.randomNumberGenerator

    if first {
      commonOptionalFeatures = cpu.optionalFeatures
      minimumASIDBits = cpu.asidBits
      minimumVMIDBits = cpu.vmidBits
      minimumPhysicalAddressBits = cpu.physicalAddressBits
      uniformRASVersion = cpu.rasVersion
    } else {
      commonOptionalFeatures.formIntersection(cpu.optionalFeatures)
      minimumASIDBits = min(minimumASIDBits, cpu.asidBits)
      minimumVMIDBits = min(minimumVMIDBits, cpu.vmidBits)
      minimumPhysicalAddressBits = min(minimumPhysicalAddressBits, cpu.physicalAddressBits)
      if uniformRASVersion != cpu.rasVersion { uniformRASVersion = nil }
    }
  }

  /// No empty set is a supported machine. An invalid intermediate state can
  /// arise only after CPU-count overflow, which is also fail-closed.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool {
    cpuCount != 0 && mandatoryOnEveryCPU && armASIDWidthValid(minimumASIDBits)
      && (minimumVMIDBits == 8 || minimumVMIDBits == 16)
      && minimumPhysicalAddressBits != 0
  }

  /// Machine-wide optional-feature evidence. Feature use additionally needs
  /// the controlling composition to enable and validate that feature.
  @_semantics("tarwin.context.any")
  public func featureIsMachineWide(_ feature: ArmOptionalProcessorFeatures) -> Bool {
    supportsTarwin && !feature.isEmpty && commonOptionalFeatures.isSuperset(of: feature)
  }
}
