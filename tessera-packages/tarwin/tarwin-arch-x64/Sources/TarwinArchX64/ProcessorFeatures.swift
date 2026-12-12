/// Optional x64 capabilities representable in the architecture port's fixed
/// discovery snapshot. The raw bits are Tarwin evidence, never CPUID bit
/// numbers; optional units with separate machine-state evidence (AVX-512 and
/// AMX) keep their exact decomposed evidence types rather than collapsing to
/// one bit here.
public struct X64OptionalProcessorFeatures: OptionSet, Sendable {
  public let rawValue: UInt16
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public static let la57 = Self(rawValue: 1 << 0)
  public static let supervisorProtectionKeys = Self(rawValue: 1 << 1)
  public static let indirectBranchPredictionBarrier = Self(rawValue: 1 << 2)
  public static let userProtectionKeys = Self(rawValue: 1 << 3)
  /// Exact CLFLUSH/optimized cache-line maintenance evidence, including the
  /// CPU-reported line width held beside this bit in `cacheLineMaintenance`.
  public static let cacheLineMaintenance = Self(rawValue: 1 << 4)
  /// CPUID.7.1:EAX[6], Linear Address Space Separation. This is a simple
  /// machine-control capability; unlike APX, AMX and AVX10 it has no XSAVE
  /// state closure that must be represented in the optional machine evidence.
  public static let linearAddressSpaceSeparation = Self(rawValue: 1 << 5)
  /// CPUID.7.1:EAX[17], Flexible Return and Event Delivery. Use still
  /// requires the architecture's FRED control publication and entry-path
  /// transition; this bit is machine-wide hardware evidence only.
  public static let flexibleReturnAndEventDelivery = Self(rawValue: 1 << 6)
  /// CPUID.7.0:ECX[13], Intel Total Memory Encryption architecture presence.
  /// This is processor evidence only: usable TME/TDX memory encryption still
  /// requires locked firmware activation and exact KeyID partition evidence.
  public static let totalMemoryEncryption = Self(rawValue: 1 << 7)
  /// CPUID.7.1:EAX[26], Linear Address Masking. The machine-wide bit is
  /// hardware evidence only; the mode itself is per-address-space CR3 state
  /// and must not become a baseline CR4 or context-switch invariant.
  public static let linearAddressMasking = Self(rawValue: 1 << 8)
}


/// Architectural address-width evidence of one x64 processor. CPUID leaf
/// 0x80000008 EAX bits 7...0 report the implemented physical-address width
/// and bits 15...8 the implemented linear-address width. These widths are
/// machine evidence rather than optional features: translation construction,
/// pinned-frame validation, VMX/SVM regions and confidential-computing page
/// state all depend on them, so a malformed or missing row can never be
/// treated as a wide machine.
public struct X64ProcessorAddressWidths: Equatable, Sendable {
  /// Implemented physical-address bits. Tarwin's x64 translation formats
  /// support the architectural 32...52-bit range.
  public let physicalAddressBits: UInt8
  /// Implemented linear-address bits. Long-mode x64 paging has exactly the
  /// 48-bit four-level form and the 57-bit five-level form; intermediate
  /// values are not a canonicalization regime Tarwin can select.
  public let linearAddressBits: UInt8

  /// Validate a decomposed report. Nil is malformed machine evidence, not a
  /// conservative guess at either architectural default.
  @_semantics("tarwin.context.any")
  public init?(physicalAddressBits: UInt8, linearAddressBits: UInt8) {
    guard (32...52).contains(physicalAddressBits),
      linearAddressBits == 48 || linearAddressBits == 57
    else { return nil }
    self.physicalAddressBits = physicalAddressBits
    self.linearAddressBits = linearAddressBits
  }

  /// Decode CPUID.80000008:EAX. The fixed snapshot stores the register
  /// zero-extended, so a value with bits above 31 set is corrupt evidence.
  /// Bits 31...16 are architecturally reserved zero; setting one is malformed
  /// evidence rather than a newer width encoding Tarwin may guess at.
  @_semantics("tarwin.context.any")
  public init?(cpuid80000008EAX: UInt64) {
    guard cpuid80000008EAX <= UInt64(UInt32.max), cpuid80000008EAX & 0xffff_0000 == 0
    else { return nil }
    self.init(
      physicalAddressBits: UInt8(cpuid80000008EAX & 0xff),
      linearAddressBits: UInt8((cpuid80000008EAX >> 8) & 0xff))
  }

  /// Whether the linear width admits the selected paging mode. This is only
  /// width evidence: five-level paging additionally needs machine-wide LA57
  /// feature evidence and the architecture's transition-root publication.
  @_semantics("tarwin.context.any")
  public func admitsLinearMode(la57: Bool) -> Bool {
    la57 ? linearAddressBits == 57 : true
  }
}

/// Exact state of the optional CPUID address-width row in a snapshot. The
/// distinction matters diagnostically: absence means the producer or CPU did
/// not supply the leaf, while malformed means the leaf was present but did
/// not describe an x64 long-mode machine Tarwin can translate for. Neither
/// case is width evidence.
public enum X64ProcessorAddressWidthEvidence: Equatable, Sendable {
  /// The extended snapshot or CPU does not cover leaf 0x80000008.
  case absent
  /// The row was covered but its widths are outside the architectural forms
  /// Tarwin can use. The payloads are the raw width fields that failed
  /// validation, preserved for diagnosis without treating them as valid.
  case malformed(physicalAddressBits: UInt8, linearAddressBits: UInt8)
  /// A validated width pair.
  case measured(X64ProcessorAddressWidths)

  /// The validated widths, or nil for absent or malformed evidence.
  @_semantics("tarwin.context.any")
  public var widths: X64ProcessorAddressWidths? {
    switch self {
    case .measured(let widths): widths
    case .absent, .malformed(_, _): nil
    }
  }
}

/// Decomposed virtualization evidence for Tarwin §5.1. CPUID proves only the
/// VMX/SVM instruction family; the VMX control MSRs prove whether the exact
/// EPT, unrestricted-guest and posted-interrupt controls may be enabled. The
/// control MSR format is architectural: bits 31...0 are the allowed-zero
/// settings and bits 63...32 the allowed-one settings.
public struct X64HypervisorEvidence: Sendable {
  public let vmxMandatory: Bool
  public let svmMandatory: Bool
  /// INVEPT extent evidence decoded from the same MSR used for admission.
  public let eptInvalidation: X64EPTInvalidationCapabilities
  /// INVVPID extent evidence decoded from the same MSR used for admission.
  public let vpidInvalidation: X64VPIDInvalidationCapabilities
  /// SVM TLB_CONTROL selective-flush evidence decoded from the same CPUID
  /// feature word used for admission.
  public let svmTLBFlush: X64SVMTLBFlushCapabilities
  /// CPUID.8000000A:EBX, the count of implemented guest ASIDs. Zero is
  /// reserved by Tarwin's identifier pools, so at least two implemented IDs
  /// are required before the SVM interface is usable for guests.
  public let svmASIDCount: UInt32
  @_semantics("tarwin.context.any")
  public var mandatoryComplete: Bool { vmxMandatory || svmMandatory }

  @_semantics("tarwin.context.any")
  public init(
    vmxCPUID: Bool,
    pinBasedControls: UInt64,
    primaryControls: UInt64,
    secondaryControls: UInt64,
    eptVpidCapability: UInt64,
    svmCPUID: Bool,
    svmFeaturesEDX: UInt64,
    svmASIDCount: UInt32
  ) {
    @_semantics("tarwin.context.any")
    func allowedOne(_ msr: UInt64, _ bit: UInt64) -> Bool {
      msr & (UInt64(1) << (32 + bit)) != 0
    }
    eptInvalidation = X64EPTInvalidationCapabilities(rawValue: eptVpidCapability)
    vpidInvalidation = X64VPIDInvalidationCapabilities(rawValue: eptVpidCapability)
    svmTLBFlush = X64SVMTLBFlushCapabilities(featuresEDX: svmFeaturesEDX)
    self.svmASIDCount = svmCPUID ? svmASIDCount : 0
    vmxMandatory = vmxCPUID
      && allowedOne(pinBasedControls, 7)  // posted interrupts
      && allowedOne(primaryControls, 31)  // secondary controls activate
      && allowedOne(secondaryControls, 1)  // EPT
      && allowedOne(secondaryControls, 7)  // unrestricted guest
      && eptVpidCapability & (UInt64(1) << 6) != 0  // four-level EPT walk
      && eptVpidCapability & (UInt64(1) << 14) != 0  // write-back EPT memory type
    svmMandatory = svmCPUID
      && self.svmASIDCount >= 2
      && svmFeaturesEDX & 1 != 0  // nested paging
      && svmFeaturesEDX & (UInt64(1) << 13) != 0  // AVIC
  }
}

// Actual CPUID results, four zero-extended registers per leaf. Three snapshot
// layouts exist for compatibility:
//
// - the original 32/36/40-word stage-0 order: leaves 0, 80000000, 1, 7:0,
//   80000001, 80000007, D:0 and 8000000A in words 0...31, VMX capability words
//   at 32/33, zero at 34/35, and optionally CPUID.80000008 at 36...39;
// - tarboot's 44-word BO-100 order: the same first eight leaves, then leaf 7:1
//   at 32...35, leaf 24:0 at 36...39, IA32_VMX_PINBASED_CTLS and
//   IA32_VMX_PROCBASED_CTLS2 at 40/41 and zero at 42/43;
// - the architecture runtime extension: exactly the 44-word order, then
//   CPUID.80000008 at 44...47 and CPUID.D:1 at 48...51.
//
// A 44-, 48- or 52-word input is therefore never mistaken for the original
// layout. Rows are interpreted only when the CPU-reported leaf coverage in the
// snapshot itself covers them. These are CPU capabilities, not enabled OS
// state or a launch decision.
public struct X64TargetFeatures: Sendable {
  public let namedBaseline: Bool
  public let shadowStack: Bool
  public let indirectBranchTracking: Bool
  public let vectorCarrylessMultiply: Bool
  public let smep: Bool
  public let smap: Bool
  public let umip: Bool
  public let vmx: Bool
  public let svm: Bool
  public let invariantCounter: Bool
  public let deadlineTimer: Bool
  /// CPUID.1:EDX[4], the architectural timestamp-counter instructions. This
  /// is instruction presence only: frequency, synchronization and conversion
  /// evidence remain time-composition facts.
  public let timestampCounter: Bool
  /// CPUID.1:ECX[26], the architectural XSAVE/XRSTOR instruction evidence.
  /// OS enablement through XCR0 remains a separate control transition.
  public let xsave: Bool
  /// CPUID.1:EDX[27], the processor self-snoop cache-coherence evidence
  /// required by Intel TDX host execution.
  public let selfSnoop: Bool
  /// CPUID.1:EDX[16], the page attribute table. Tarwin's user, kernel and
  /// device leaf encodings rely on exact PAT memory types, so a processor
  /// without the mechanism cannot be admitted as a Tarwin x64 CPU.
  public let pageAttributeTable: Bool
  public let hasX2APICAndTSC: Bool
  /// IA32_PRED_CMD.IBPB availability from the Intel architectural leaf or
  /// the AMD extended feature leaf. This is mechanism availability, not a
  /// CPU-vulnerability model decision.
  public let indirectBranchPredictionBarrier: Bool
  /// CPUID.7.0:ECX[31], Protection Keys for Supervisor. This optional fact
  /// becomes usable only after machine-wide intersection and CR4.PKS
  /// activation; it is never part of the mandatory admission closure.
  public let supervisorProtectionKeys: Bool
  /// CPUID.7.0:ECX[3], Protection Keys for User. This is instruction
  /// evidence only; correct user exposure also needs the PKRU XSAVE component.
  public let userProtectionKeys: Bool
  /// PKU instruction evidence together with CPUID.D.0:EAX[9], the PKRU
  /// XSAVE component needed to expose that per-thread user state correctly.
  public let userProtectionKeyState: Bool
  /// CPUID.7.0:ECX[16], the optional five-level paging mode.
  public let la57: Bool
  /// CPUID.7.0:ECX[13], Intel Total Memory Encryption architecture presence.
  /// Firmware lock/enablement, KeyID width and partition evidence are decoded
  /// separately in `IntelTotalMemoryEncryption.swift`; this bit alone never
  /// admits encrypted memory or TDX.
  public let totalMemoryEncryption: Bool
  /// Paired CLFLUSH line-width and optimized cache-maintenance instruction
  /// evidence. CPUID leaf bits alone are insufficient without the width, so
  /// the exact evidence stays as one value rather than as independent bits.
  public let cacheLineMaintenance: X64CacheMaintenanceFeatures?
  /// Exact optional stateful-machine-feature evidence decoded from the same
  /// snapshot. Rows the snapshot format or CPU leaf coverage does not supply
  /// decode as zero evidence: they can refuse a feature but can never invent
  /// one. APX, AMX and AVX-512/AVX10 must be consumed through this exact
  /// value rather than through one summary bit because their instruction and
  /// XSAVE-state closures are independent architectural facts.
  public let optionalMachineFeatures: X64OptionalMachineFeatureEvidence
  /// Exact CPUID.80000008 address-width evidence. The row is optional in the
  /// fixed snapshot so older producers remain decodable for feature
  /// diagnostics, but machine-wide admission fails closed until every CPU
  /// carries a measured width pair.
  public let addressWidthEvidence: X64ProcessorAddressWidthEvidence
  /// Validated physical-address width, or zero for absent/malformed evidence.
  @_semantics("tarwin.context.any")
  public var physicalAddressBits: UInt8 {
    addressWidthEvidence.widths?.physicalAddressBits ?? 0
  }
  /// Validated linear-address width, or zero for absent/malformed evidence.
  @_semantics("tarwin.context.any")
  public var linearAddressBits: UInt8 {
    addressWidthEvidence.widths?.linearAddressBits ?? 0
  }
  /// Optional snapshot facts whose use requires machine-wide intersection.
  public let optionalFeatures: X64OptionalProcessorFeatures

  /// Every non-virtualization CPU fact §5.1 makes mandatory for x64.
  @_semantics("tarwin.context.any")
  public var nonVirtualizationMandatoryComplete: Bool {
    namedBaseline && invariantCounter && deadlineTimer && pageAttributeTable && hasX2APICAndTSC
  }

  /// The complete §5.1 x64 admission decision. Virtualization evidence is
  /// separate because VMX capability lives in MSRs and SVM capability in leaf
  /// 0x8000000A rather than in this fixed CPUID snapshot.
  @_semantics("tarwin.context.any")
  public func mandatoryComplete(hypervisor: X64HypervisorEvidence) -> Bool {
    nonVirtualizationMandatoryComplete && hypervisor.mandatoryComplete
  }

  // Invariant: the count and layout guards below are the complete bounds
  // proof. Every base-row index read through `has` is below 32; modern rows
  // at 32...39 are read only for the 44/48/52-word layout; the address-width
  // row index is chosen from that same layout before one row is read; and
  // the D:1 row is read only in the 52-word runtime extension.
  @_semantics("tarwin.context.any")
  public init?(_ v: UnsafeBufferPointer<UInt64>) {
    guard v.count >= 32, unsafe v[0] >= 13, unsafe v[4] >= 0x80000007 else { return nil }
    let modern = v.count == 44 || v.count == 48 || v.count == 52
    // A count past the original 40-word form but outside the exact modern
    // layouts is ambiguous evidence. Refuse it rather than guessing which
    // rows its producer moved.
    guard v.count <= 40 || modern else { return nil }
    if modern {
      // Words 42/43 are reserved zero in BO-100 and remain reserved in the
      // runtime extension. Nonzero bytes are malformed snapshot evidence, not
      // a newer feature encoding this decoder may guess at.
      let reserved42 = unsafe v[42]
      let reserved43 = unsafe v[43]
      guard reserved42 == 0, reserved43 == 0 else { return nil }
    }
    @_semantics("tarwin.context.any")
    func has(_ i: Int, _ mask: UInt64) -> Bool { unsafe v[i] & mask == mask }
    shadowStack = has(14, 1 << 7)
    indirectBranchTracking = has(15, 1 << 20)
    vectorCarrylessMultiply = has(14, 1 << 10)
    smep = has(13, 1 << 7)
    smap = has(13, 1 << 20)
    umip = has(14, 1 << 2)
    vmx = has(10, 1 << 5)
    svm = has(18, 1 << 2)
    invariantCounter = has(23, 1 << 8)
    deadlineTimer = has(10, 1 << 24)
    timestampCounter = has(11, 1 << 4)
    xsave = has(10, UInt64(1) << 26)
    selfSnoop = has(11, UInt64(1) << 27)
    pageAttributeTable = has(11, UInt64(1) << 16)
    hasX2APICAndTSC = has(10, 1 << 21) && has(11, (1 << 4) | (1 << 5) | (1 << 9))

    // Leaf coverage is evidence inside the snapshot. In the modern layout
    // word 12 is CPUID.7:0 EAX, the maximum supported leaf-7 subleaf, and
    // word 0 is the maximum basic leaf. A row outside that coverage is zero
    // evidence even if its bytes happen to be nonzero.
    let snapshotMaximumBasicLeaf = unsafe v[0]
    let snapshotMaximumExtendedLeaf = unsafe v[4]
    let leaf7SubleafMaximum = unsafe v[12]
    let leaf7Subleaf1Covered = modern && leaf7SubleafMaximum >= 1
    let leaf24Covered = modern && snapshotMaximumBasicLeaf >= 0x24
    let subleaf1EAX = leaf7Subleaf1Covered ? unsafe v[32] : 0
    let subleaf1EDX = leaf7Subleaf1Covered ? unsafe v[35] : 0
    let avx10EBX = leaf24Covered && (subleaf1EDX & (UInt64(1) << 19)) != 0 ? unsafe v[37] : 0
    let xsaveSubleaf1EAX = modern && v.count == 52 ? unsafe v[48] : 0

    optionalMachineFeatures = X64OptionalMachineFeatureEvidence(
      cpuid7EBX: unsafe v[13],
      cpuid7EDX: unsafe v[15],
      cpuid7Subleaf1EAX: subleaf1EAX,
      cpuid7Subleaf1EDX: subleaf1EDX,
      xsaveSubleaf0EAX: unsafe v[24],
      xsaveSubleaf1EAX: xsaveSubleaf1EAX,
      avx10Subleaf0EBX: avx10EBX,
      cpuid7ECX: unsafe v[14])

    // CPUID.7.0:EDX[26] is the Intel IBRS/IBPB enumeration; AMD's original
    // enumeration is CPUID.80000008:EBX[12]. In the original layout that row
    // is words 36...39; in the runtime extension it is words 44...47. A format
    // without the row is absence of evidence, never a substitute row.
    let widthRowIndex = modern ? 44 : 36
    let widthRowPresent = modern ? v.count >= 48 : v.count >= 40
    let widthRowCovered = widthRowPresent && snapshotMaximumExtendedLeaf >= 0x8000_0008
    let widthRow = widthRowCovered ? unsafe v[widthRowIndex] : 0
    let widthEBX = widthRowCovered ? unsafe v[widthRowIndex + 1] : 0
    indirectBranchPredictionBarrier = has(15, 1 << 26)
      || widthEBX & (UInt64(1) << 12) != 0
    supervisorProtectionKeys = has(14, UInt64(1) << 31)
    userProtectionKeys = has(14, UInt64(1) << 3)
    userProtectionKeyState = userProtectionKeys && has(24, UInt64(1) << 9)
    la57 = has(14, UInt64(1) << 16)
    totalMemoryEncryption = has(14, X64IntelTMEProcessorFeature.cpuid7ECXBit)
    cacheLineMaintenance = X64CacheMaintenanceFeatures(
      cpuid1EBX: unsafe v[9], cpuid1EDX: unsafe v[11],
      cpuid7EBX: unsafe v[13], cpuid7ECX: unsafe v[14])
    if widthRowCovered {
      if let widths = X64ProcessorAddressWidths(cpuid80000008EAX: widthRow) {
        addressWidthEvidence = .measured(widths)
      } else {
        addressWidthEvidence = .malformed(
          physicalAddressBits: UInt8(widthRow & 0xff),
          linearAddressBits: UInt8((widthRow >> 8) & 0xff))
      }
    } else {
      addressWidthEvidence = .absent
    }
    var optional = X64OptionalProcessorFeatures()
    if la57 { optional.insert(.la57) }
    if supervisorProtectionKeys { optional.insert(.supervisorProtectionKeys) }
    if indirectBranchPredictionBarrier { optional.insert(.indirectBranchPredictionBarrier) }
    if userProtectionKeyState { optional.insert(.userProtectionKeys) }
    if cacheLineMaintenance != nil { optional.insert(.cacheLineMaintenance) }
    if optionalMachineFeatures.lass { optional.insert(.linearAddressSpaceSeparation) }
    if optionalMachineFeatures.fred { optional.insert(.flexibleReturnAndEventDelivery) }
    if optionalMachineFeatures.linearAddressMasking { optional.insert(.linearAddressMasking) }
    if totalMemoryEncryption { optional.insert(.totalMemoryEncryption) }
    optionalFeatures = optional
    // CPUID.1:ECX (SSE3,PCLMUL,SSSE3,FMA,CX16,SSE4.1/2,MOVBE,POPCNT,
    // AES,XSAVE,AVX,F16C,RDRAND). 7:EBX (BMI1/2,AVX2,ERMS,RDSEED).
    // SMEP, SMAP, UMIP, supervisor shadow stacks and IBT are Tarwin-mandatory
    // controls rather than optional performance features.
    namedBaseline = has(10, 0x76d8_3203) && has(13, 0x0004_0328)
      && has(14, 1 << 9) && vectorCarrylessMultiply && shadowStack && indirectBranchTracking
      && smep && smap && umip
      && has(18, 0x21) // LAHF/SAHF and LZCNT
      && has(24, 7) // XSAVE x87/SSE/YMM state components
  }
}

/// Exact CPUID evidence needed before Tarwin may enable AMX lazy state. The
/// caller supplies zero for an unavailable leaf row; the bits here are only
/// machine capabilities, never permission to write XCR0 or IA32_XFD before
/// machine-wide intersection and serialization.
public struct X64AMXFeatureEvidence: Equatable, Sendable {
  /// CPUID.7.0:EDX[24], the architectural tile-control instructions/state.
  public let tile: Bool
  /// CPUID.7.0:EDX[22], the bf16 arithmetic instruction subset.
  public let bf16: Bool
  /// CPUID.7.0:EDX[25], the int8 arithmetic instruction subset.
  public let int8: Bool
  /// CPUID.D.1:EAX[4], extended feature disable support.
  public let xfd: Bool
  /// CPUID.D.0:EAX[18:17], both XCR0 tile components implemented together.
  public let xcr0Components: Bool

  /// Tarwin's lazy AMX unit is present when the tile state/instructions, XFD
  /// first-use control and the complete XCR0 pair are present. Arithmetic
  /// subsets remain separate user-visible instruction evidence; they do not
  /// change which machine state the kernel must preserve.
  @_semantics("tarwin.context.any")
  public var usableLazyAMX: Bool {
    tile && xfd && xcr0Components
  }

  @_semantics("tarwin.context.any")
  public init(cpuid7EDX: UInt64, xsaveSubleaf1EAX: UInt64, xcr0Low32: UInt64) {
    tile = cpuid7EDX & (UInt64(1) << 24) != 0
    bf16 = cpuid7EDX & (UInt64(1) << 22) != 0
    int8 = cpuid7EDX & (UInt64(1) << 25) != 0
    xfd = xsaveSubleaf1EAX & (UInt64(1) << 4) != 0
    xcr0Components = xcr0Low32 & x64XSaveAMXComponentMask == x64XSaveAMXComponentMask
  }
}

/// One CPU's paired admission evidence. CPUID and virtualization controls are
/// folded together so a composition cannot accidentally combine facts read on
/// different processors.
public struct X64CPUFeatureEvidence: Sendable {
  public let target: X64TargetFeatures
  public let hypervisor: X64HypervisorEvidence

  @_semantics("tarwin.context.any")
  public init(target: X64TargetFeatures, hypervisor: X64HypervisorEvidence) {
    self.target = target
    self.hypervisor = hypervisor
  }

  @_semantics("tarwin.context.any")
  public var mandatoryComplete: Bool {
    target.mandatoryComplete(hypervisor: hypervisor)
  }
}

/// Cross-core admission evidence for one x64 SMP machine. Tarwin §5.1 makes a
/// machine unsupported when any CPU misses the mandatory closure and makes an
/// optional capability usable only when every online CPU has it. The
/// accumulator has fixed storage and performs no allocation; CPU enumeration
/// and the decision to bring a deficient CPU online remain composition work.
///
/// VMX and SVM are tracked both as the architectural per-CPU alternatives and
/// as machine-wide intersections. A heterogeneous machine can satisfy the
/// hardware-admission sentence while having no single machine-wide hypervisor
/// interface; `supportsTarwin` reports only hardware admission, and the
/// hypervisor composition must separately require one of the two machine-wide
/// interface bits.
public struct X64ProcessorSetFeatures: Sendable {
  public private(set) var cpuCount: UInt32 = 0
  public private(set) var nonVirtualizationMandatoryOnEveryCPU = true
  public private(set) var virtualizationMandatoryOnEveryCPU = true
  public private(set) var vmxMandatoryOnEveryCPU = true
  public private(set) var svmMandatoryOnEveryCPU = true
  public private(set) var commonOptionalFeatures = X64OptionalProcessorFeatures()
  /// Whether every inserted CPU carries Intel TME architecture evidence. The
  /// raw accumulator is fail-closed through the publication below because an
  /// empty machine must never publish TDX prerequisites.
  public private(set) var totalMemoryEncryptionOnEveryCPU = false
  /// Whether every inserted CPU carries CPUID.1:EDX[27] self-snoop evidence,
  /// the cache-coherence evidence required for TDX host execution.
  public private(set) var selfSnoopOnEveryCPU = false
  /// Whether every inserted CPU carries CPUID.1:ECX[5] VMX instruction
  /// evidence. This is intentionally weaker than Tarwin's full VMX guest
  /// admission closure: TDX uses VMX root operation, while EPT, posted-
  /// interrupt and unrestricted-guest controls belong to VMX guest admission,
  /// not to TDX module-host admission.
  public private(set) var vmxInstructionOnEveryCPU = false
  /// Exact cache-maintenance evidence usable on every inserted CPU, with the
  /// conservative common line interval. Nil means at least one CPU lacks the
  /// architectural baseline or no CPU has been inserted.
  public private(set) var commonCacheLineMaintenance: X64CacheMaintenanceFeatures?
  /// Narrowest validated physical-address width reported by any inserted CPU.
  /// Zero means no usable machine-wide width has been established.
  public private(set) var minimumPhysicalAddressBits: UInt8 = 0
  /// Narrowest validated linear-address width reported by any inserted CPU.
  /// Zero means no usable machine-wide width has been established.
  public private(set) var minimumLinearAddressBits: UInt8 = 0
  /// Whether every inserted CPU carried validated address-width evidence.
  public private(set) var addressWidthsOnEveryCPU = true
  /// IA32_VMX_EPT_VPID_CAP bits present on every inserted CPU. As with the
  /// VMX interface bit, publication is closed unless VMX itself is usable on
  /// every CPU; intersecting zero evidence from an SVM-only CPU never makes
  /// that machine look like a VMX machine.
  private var intersectedVMXInvalidationCapability: UInt64 = 0
  /// CPUID.8000000A:EDX bits relevant to SVM selective TLB flushes,
  /// intersected across inserted CPUs and published only for a machine-wide
  /// SVM interface.
  private var intersectedSVMTLBFlushFeatures: UInt64 = 0
  /// Smallest implemented guest-ASID count across inserted CPUs. Publication
  /// remains closed unless the SVM interface itself is usable machine-wide.
  private var minimumSVMASIDCount: UInt32 = 0
  // Exact stateful optional-feature evidence intersected across insertions.
  // It is private because raw intersection without the support closure is an
  // implementation detail; callers consume the fail-closed publication below.
  private var intersectedOptionalMachineFeatures: X64OptionalMachineFeatureEvidence?

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into the machine-wide evidence. CPU identity and
  /// duplicate exclusion belong to the enumerator; this value treats every
  /// insertion as one distinct CPU and fails closed on count overflow.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: X64CPUFeatureEvidence) {
    if cpuCount == UInt32.max {
      nonVirtualizationMandatoryOnEveryCPU = false
      virtualizationMandatoryOnEveryCPU = false
      return
    }
    let first = cpuCount == 0
    cpuCount += 1
    nonVirtualizationMandatoryOnEveryCPU = nonVirtualizationMandatoryOnEveryCPU
      && cpu.target.nonVirtualizationMandatoryComplete
    virtualizationMandatoryOnEveryCPU = virtualizationMandatoryOnEveryCPU
      && cpu.hypervisor.mandatoryComplete
    vmxMandatoryOnEveryCPU = vmxMandatoryOnEveryCPU && cpu.hypervisor.vmxMandatory
    svmMandatoryOnEveryCPU = svmMandatoryOnEveryCPU && cpu.hypervisor.svmMandatory
    if first {
      totalMemoryEncryptionOnEveryCPU = cpu.target.totalMemoryEncryption
      selfSnoopOnEveryCPU = cpu.target.selfSnoop
      vmxInstructionOnEveryCPU = cpu.target.vmx
    } else {
      totalMemoryEncryptionOnEveryCPU = totalMemoryEncryptionOnEveryCPU
        && cpu.target.totalMemoryEncryption
      selfSnoopOnEveryCPU = selfSnoopOnEveryCPU && cpu.target.selfSnoop
      vmxInstructionOnEveryCPU = vmxInstructionOnEveryCPU && cpu.target.vmx
    }

    if let widths = cpu.target.addressWidthEvidence.widths {
      if first {
        minimumPhysicalAddressBits = widths.physicalAddressBits
        minimumLinearAddressBits = widths.linearAddressBits
      } else {
        minimumPhysicalAddressBits = min(minimumPhysicalAddressBits, widths.physicalAddressBits)
        minimumLinearAddressBits = min(minimumLinearAddressBits, widths.linearAddressBits)
      }
    } else {
      addressWidthsOnEveryCPU = false
      if first {
        minimumPhysicalAddressBits = 0
        minimumLinearAddressBits = 0
      }
    }

    if first {
      commonOptionalFeatures = cpu.target.optionalFeatures
      commonCacheLineMaintenance = cpu.target.cacheLineMaintenance
      intersectedVMXInvalidationCapability = cpu.hypervisor.eptInvalidation.rawValue
      intersectedSVMTLBFlushFeatures = cpu.hypervisor.svmTLBFlush.featuresEDX
      minimumSVMASIDCount = cpu.hypervisor.svmASIDCount
      intersectedOptionalMachineFeatures = cpu.target.optionalMachineFeatures
    } else {
      commonOptionalFeatures.formIntersection(cpu.target.optionalFeatures)
      if let current = commonCacheLineMaintenance, let next = cpu.target.cacheLineMaintenance {
        commonCacheLineMaintenance = current.intersected(with: next)
      } else {
        commonCacheLineMaintenance = nil
      }
      intersectedVMXInvalidationCapability &= cpu.hypervisor.eptInvalidation.rawValue
      intersectedSVMTLBFlushFeatures &= cpu.hypervisor.svmTLBFlush.featuresEDX
      minimumSVMASIDCount = min(minimumSVMASIDCount, cpu.hypervisor.svmASIDCount)
      if let current = intersectedOptionalMachineFeatures {
        intersectedOptionalMachineFeatures = current.intersected(with: cpu.target.optionalMachineFeatures)
      }
    }
  }

  /// Whether the folded machine satisfies §5.1's x64 hardware admission
  /// closure. This is deliberately independent of whether the hypervisor can
  /// use one uniform VMX or SVM implementation on every CPU.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool {
    cpuCount != 0 && nonVirtualizationMandatoryOnEveryCPU && virtualizationMandatoryOnEveryCPU
      && addressWidthsOnEveryCPU && minimumPhysicalAddressBits != 0 && minimumLinearAddressBits != 0
  }

  /// Machine-wide address-width evidence after the support closure. Nil for
  /// an empty, deficient or widthless machine rather than a partial answer.
  @_semantics("tarwin.context.any")
  public var machineWideAddressWidths: X64ProcessorAddressWidths? {
    guard supportsTarwin else { return nil }
    return X64ProcessorAddressWidths(
      physicalAddressBits: minimumPhysicalAddressBits,
      linearAddressBits: minimumLinearAddressBits)
  }

  /// Whether the machine's intersected evidence admits the selected paging
  /// mode. Five-level paging requires both LA57 on every CPU and the 57-bit
  /// linear form on every CPU; four-level paging requires only the support
  /// closure because every validated long-mode width includes its 48-bit
  /// canonical regime.
  @_semantics("tarwin.context.any")
  public func admitsMachineWidePagingMode(la57: Bool) -> Bool {
    guard let widths = machineWideAddressWidths else { return false }
    if la57, !featureIsMachineWide(.la57) { return false }
    return widths.admitsLinearMode(la57: la57)
  }

  /// A single virtualization interface usable across the machine. Absence on
  /// a supported heterogeneous machine is not license to mix VMX and SVM
  /// execution state in one virtual machine; it is a composition refusal.
  @_semantics("tarwin.context.any")
  public var machineWideHypervisorInterface: Bool {
    supportsTarwin && (vmxMandatoryOnEveryCPU || svmMandatoryOnEveryCPU)
  }

  /// INVEPT extent evidence usable on every CPU of a machine-wide VMX
  /// interface. Nil for no uniform VMX interface; the returned value may still
  /// report no INVEPT forms, in which case retirement through this mechanism
  /// is impossible and composition must fail closed.
  @_semantics("tarwin.context.any")
  public var machineWideEPTInvalidationCapabilities: X64EPTInvalidationCapabilities? {
    guard supportsTarwin, vmxMandatoryOnEveryCPU else { return nil }
    return X64EPTInvalidationCapabilities(rawValue: intersectedVMXInvalidationCapability)
  }

  /// INVVPID extent evidence usable on every CPU of a machine-wide VMX
  /// interface, with the same publication rule as INVEPT.
  @_semantics("tarwin.context.any")
  public var machineWideVPIDInvalidationCapabilities: X64VPIDInvalidationCapabilities? {
    guard supportsTarwin, vmxMandatoryOnEveryCPU else { return nil }
    return X64VPIDInvalidationCapabilities(rawValue: intersectedVMXInvalidationCapability)
  }

  /// SVM selective TLB flush evidence usable on every CPU of a machine-wide
  /// SVM interface. The all-ASIDs TLB_CONTROL operation remains available as
  /// the architectural broad baseline even when this reports no selective
  /// flush support.
  @_semantics("tarwin.context.any")
  public var machineWideSVMTLBFlushCapabilities: X64SVMTLBFlushCapabilities? {
    guard supportsTarwin, svmMandatoryOnEveryCPU else { return nil }
    return X64SVMTLBFlushCapabilities(featuresEDX: intersectedSVMTLBFlushFeatures)
  }

  /// The machine-wide implemented guest-ASID count for a uniform SVM
  /// interface. Identifier pools use this as their exclusive upper bound; nil
  /// means no machine-wide SVM interface and therefore no machine-wide pool
  /// capacity answer.
  @_semantics("tarwin.context.any")
  public var machineWideSVMASIDCount: UInt32? {
    guard supportsTarwin, svmMandatoryOnEveryCPU else { return nil }
    return minimumSVMASIDCount
  }

  /// Exact optional stateful-machine-feature evidence usable on every inserted
  /// CPU after the §5.1 support closure. Nil means an empty or unsupported
  /// machine, never that every CPU merely failed to enumerate one feature.
  /// Control publication (XCR0, CR4, FRED/LASS controls and user admission)
  /// remains the composition's responsibility.
  @_semantics("tarwin.context.any")
  public var machineWideOptionalMachineFeatures: X64OptionalMachineFeatureEvidence? {
    guard supportsTarwin else { return nil }
    return intersectedOptionalMachineFeatures
  }

  /// Processor evidence required before a uniform Intel TDX host can execute
  /// module SEAMCALLs on every online CPU. `supportsTarwin` already proves the
  /// baseline x64 closure, including XSAVE instructions and validated address
  /// widths; this adds the TDX-specific uniform-VMX, TME, self-snoop and
  /// machine-wide MOVDIR64B requirements. Firmware KeyID evidence and module
  /// metadata remain separate host evidence.
  @_semantics("tarwin.context.any")
  public var tdxHostProcessorPrerequisitesOnEveryCPU: Bool {
    supportsTarwin && vmxInstructionOnEveryCPU && totalMemoryEncryptionOnEveryCPU
      && selfSnoopOnEveryCPU
      && (machineWideOptionalMachineFeatures?.movdir64b ?? false)
  }

  /// Complete machine-wide APX eager-state hardware closure.
  @_semantics("tarwin.context.any")
  public var usableAPXEagerStateOnEveryCPU: Bool {
    machineWideOptionalMachineFeatures?.apx.usableEagerState ?? false
  }

  /// Complete machine-wide lazy AMX hardware closure, including XFD evidence.
  @_semantics("tarwin.context.any")
  public var usableLazyAMXOnEveryCPU: Bool {
    machineWideOptionalMachineFeatures?.amx.usableLazyAMX ?? false
  }

  /// Complete machine-wide AVX10.2 publication closure.
  @_semantics("tarwin.context.any")
  public var tesseraAVX102PublicationClosureOnEveryCPU: Bool {
    machineWideOptionalMachineFeatures?.tesseraAVX102PublicationClosure ?? false
  }

  /// Machine-wide optional-feature evidence. Feature use additionally needs
  /// the controlling composition to enable and validate that feature.
  @_semantics("tarwin.context.any")
  public func featureIsMachineWide(_ feature: X64OptionalProcessorFeatures) -> Bool {
    supportsTarwin && !feature.isEmpty && commonOptionalFeatures.isSuperset(of: feature)
  }
}


/// Number of 64-bit words in tarboot's BO-100 x64 processor evidence snapshot.
/// The first 44 words of the runtime extension use this exact order so one
/// boot producer can serve boot admission and runtime feature composition.
public let x64BootProcessorFeatureSnapshotWordCount = 44

/// Number of 64-bit words in the x64 runtime feature snapshot. It is the
/// 44-word boot snapshot followed by CPUID.80000008 (address width and AMD
/// IBPB evidence) in words 44...47 and CPUID.D:1 (XSAVE supervisor/XFD
/// evidence) in words 48...51. The extension carries rows the boot contract
/// deliberately omits; it does not reinterpret the stable boot rows.
public let x64RuntimeFeatureSnapshotWordCount = 52

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Fill the exact 52-word runtime feature snapshot for the executing CPU.
  /// Words 0...43 are bit-for-bit the tarboot BO-100 evidence rows: CPUID
  /// leaves 0, 0x80000000, 1, 7:0, 0x80000001, 0x80000007, D:0, 0x8000000A,
  /// 7:1 and 0x24:0, then the two boot-contract VMX capability words and two
  /// zero words. Words 44...47 add CPUID.80000008 and words 48...51 add
  /// CPUID.D:1. Rows are copied exactly as the architectural CPUID instruction
  /// reports them; leaf-coverage evidence in rows 0, 4 and 12 decides whether
  /// they exist, and no feature is synthesized.
  ///
  /// The caller supplies fixed writable memory for exactly
  /// `x64RuntimeFeatureSnapshotWordCount` words, runs on the processor being
  /// described and serializes the probe with processor admission. CPU feature
  /// leaves are architectural constants, so the sequence cannot observe a
  /// changing feature set; the buffer itself remains caller-owned memory.
  /// False means the storage contract or a required privileged CPUID access
  /// failed, not that the CPU is deficient.
  // Invariant: the exact-count guard bounds every output row. `row` is one
  // local four-word InlineArray alive for the whole closure; each CPUID write
  // touches exactly those four aligned words, they are copied into the bounded
  // output row before reuse and neither pointer escapes the probe.
  @_semantics("tarwin.context.any")
  @unsafe public func x64WriteRuntimeFeatureSnapshot(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard output.count == x64RuntimeFeatureSnapshotWordCount,
      let outputBase = output.baseAddress,
      UInt(bitPattern: outputBase) & 7 == 0
    else { return false }
    var clear = 0
    while clear < output.count {
      unsafe output[clear] = 0
      clear += 1
    }

    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let cpuidWords = unsafe rawBytes.bindMemory(to: UInt32.self)

      func putRow(_ rowIndex: Int, leaf: UInt32, subleaf: UInt32 = 0) -> Bool {
        guard unsafe x64ReadCPUID(leaf: leaf, subleaf: subleaf, into: cpuidWords) else {
          return false
        }
        var register = 0
        while register < 4 {
          let value = unsafe cpuidWords[register]
          unsafe output[rowIndex * 4 + register] = UInt64(value)
          register += 1
        }
        return true
      }

      // CPUID is non-faulting for leaves outside the processor's coverage;
      // like the boot probe, copy the fixed rows unconditionally and let the
      // decoder's leaf-coverage evidence decide whether each row exists.
      guard putRow(0, leaf: 0),
        putRow(1, leaf: 0x8000_0000),
        putRow(2, leaf: 1),
        putRow(3, leaf: 7),
        putRow(4, leaf: 0x8000_0001),
        putRow(5, leaf: 0x8000_0007),
        putRow(6, leaf: 0xd),
        putRow(7, leaf: 0x8000_000a),
        putRow(8, leaf: 7, subleaf: 1),
        putRow(9, leaf: 0x24),
        putRow(11, leaf: 0x8000_0008),
        putRow(12, leaf: 0xd, subleaf: 1)
      else { return false }
      let maximumBasic = unsafe output[0]

      // Match the boot contract exactly: legacy IA32_VMX_PINBASED_CTLS is
      // stored at word 40 and IA32_VMX_PROCBASED_CTLS2 at word 41 only when
      // legacy primary controls may activate secondary controls. Runtime
      // hypervisor admission separately uses the TRUE capability forms when
      // IA32_VMX_BASIC enumerates them.
      if maximumBasic >= 1, (unsafe output[10]) & (UInt64(1) << 5) != 0 {
        unsafe output[40] = x64MSR(X64VirtualizationMSR.vmxPinBasedControls)
        let primary = x64MSR(X64VirtualizationMSR.vmxPrimaryControls)
        if primary & (UInt64(1) << 63) != 0 {
          unsafe output[41] = x64MSR(X64VirtualizationMSR.vmxSecondaryControls)
        }
      }
      return true
    }
  }

  /// Read the executing CPU's paired runtime target/hypervisor evidence using
  /// caller-owned exact snapshot storage. VMX capability evidence uses the
  /// TRUE pin/primary control MSRs when IA32_VMX_BASIC bit 55 enumerates them,
  /// falling back to the legacy forms otherwise; secondary and EPT/VPID MSRs
  /// are read only when the capability chain that implements them is present.
  /// SVM evidence comes from the CPUID.8000000A row in the same snapshot, so
  /// the returned pair cannot accidentally mix processors.
  // Invariant: `snapshot` is the exact bounded buffer already validated and
  // filled by x64WriteRuntimeFeatureSnapshot. It is only rewrapped as an
  // immutable buffer for decode inside this call and does not escape.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ReadCPUFeatureEvidence(
    snapshot: UnsafeMutableBufferPointer<UInt64>
  ) -> X64CPUFeatureEvidence? {
    guard unsafe x64WriteRuntimeFeatureSnapshot(into: snapshot),
      let base = snapshot.baseAddress
    else { return nil }
    let immutable = unsafe UnsafeBufferPointer(start: base, count: snapshot.count)
    guard let target = X64TargetFeatures(immutable) else { return nil }

    var pinBasedControls: UInt64 = 0
    var primaryControls: UInt64 = 0
    var secondaryControls: UInt64 = 0
    var eptVpidCapability: UInt64 = 0
    if target.vmx {
      let basic = x64MSR(X64VirtualizationMSR.vmxBasic)
      let trueControls = basic & X64VMXBasicCapability.trueControlMSRs != 0
      pinBasedControls = x64MSR(
        trueControls
          ? X64VirtualizationMSR.vmxTruePinBasedControls
          : X64VirtualizationMSR.vmxPinBasedControls)
      primaryControls = x64MSR(
        trueControls
          ? X64VirtualizationMSR.vmxTruePrimaryControls
          : X64VirtualizationMSR.vmxPrimaryControls)
      // Bit 31 of the primary-control allowed-one half is bit 63 of the MSR.
      if primaryControls & (UInt64(1) << 63) != 0 {
        secondaryControls = x64MSR(X64VirtualizationMSR.vmxSecondaryControls)
        // VPID is secondary-control bit 0 and EPT bit 1; their allowed-one
        // bits are therefore bits 32 and 33 of the capability-control image.
        if secondaryControls & (UInt64(1) << 32 | UInt64(1) << 33) != 0 {
          eptVpidCapability = x64MSR(X64VirtualizationMSR.vmxEPTVPIDCapability)
        }
      }
    }

    let extendedMaximum = unsafe snapshot[4]
    let svmFeatureRow = unsafe snapshot[31]
    let hypervisor = X64HypervisorEvidence(
      vmxCPUID: target.vmx,
      pinBasedControls: pinBasedControls,
      primaryControls: primaryControls,
      secondaryControls: secondaryControls,
      eptVpidCapability: eptVpidCapability,
      svmCPUID: target.svm,
      svmFeaturesEDX: extendedMaximum >= 0x8000_000a ? svmFeatureRow : 0,
      svmASIDCount: extendedMaximum >= 0x8000_000a
        ? UInt32(truncatingIfNeeded: unsafe snapshot[29]) : 0)
    return X64CPUFeatureEvidence(target: target, hypervisor: hypervisor)
  }

  /// Read the executing CPU's architectural address-width evidence. Nil means
  /// the privileged CPUID sequence itself failed; `.absent` and `.malformed`
  /// remain distinct machine-evidence outcomes. Boot composition serializes
  /// processor admission, so the two leaf reads cannot race a width change.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; each CPUID primitive writes exactly those four aligned words and
  // no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadProcessorAddressWidthEvidence() -> X64ProcessorAddressWidthEvidence? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: words) else { return nil }
      guard unsafe words[0] >= 0x8000_0008 else { return .absent }
      guard unsafe x64ReadCPUID(leaf: 0x8000_0008, subleaf: 0, into: words) else { return nil }
      let eax = UInt64(unsafe words[0])
      if let widths = X64ProcessorAddressWidths(cpuid80000008EAX: eax) {
        return .measured(widths)
      }
      return .malformed(
        physicalAddressBits: UInt8(eax & 0xff),
        linearAddressBits: UInt8((eax >> 8) & 0xff))
    }
  }
#endif
