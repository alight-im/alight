/// Optional x64 capabilities representable in the architecture port's fixed
/// discovery snapshot. The raw bits are Tarwin evidence, never CPUID bit
/// numbers; optional units with separate machine-state evidence (AVX-512 and
/// AMX) keep their exact decomposed evidence types rather than collapsing to
/// one bit here.
public struct X64OptionalProcessorFeatures: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let la57 = Self(rawValue: 1 << 0)
  public static let supervisorProtectionKeys = Self(rawValue: 1 << 1)
  public static let indirectBranchPredictionBarrier = Self(rawValue: 1 << 2)
  public static let userProtectionKeys = Self(rawValue: 1 << 3)
  /// Exact CLFLUSH/optimized cache-line maintenance evidence, including the
  /// CPU-reported line width held beside this bit in `cacheLineMaintenance`.
  public static let cacheLineMaintenance = Self(rawValue: 1 << 4)
}

/// Decomposed virtualization evidence for Tarwin §5.1. CPUID proves only the
/// VMX/SVM instruction family; the VMX control MSRs prove whether the exact
/// EPT, unrestricted-guest and posted-interrupt controls may be enabled. The
/// control MSR format is architectural: bits 31...0 are the allowed-zero
/// settings and bits 63...32 the allowed-one settings.
public struct X64HypervisorEvidence: Sendable {
  public let vmxMandatory: Bool
  public let svmMandatory: Bool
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
    svmFeaturesEDX: UInt64
  ) {
    @_semantics("tarwin.context.any")
    func allowedOne(_ msr: UInt64, _ bit: UInt64) -> Bool {
      msr & (UInt64(1) << (32 + bit)) != 0
    }
    vmxMandatory = vmxCPUID
      && allowedOne(pinBasedControls, 7)  // posted interrupts
      && allowedOne(primaryControls, 31)  // secondary controls activate
      && allowedOne(secondaryControls, 1)  // EPT
      && allowedOne(secondaryControls, 7)  // unrestricted guest
      && eptVpidCapability & (UInt64(1) << 6) != 0  // four-level EPT walk
      && eptVpidCapability & (UInt64(1) << 14) != 0  // write-back EPT memory type
    svmMandatory = svmCPUID
      && svmFeaturesEDX & 1 != 0  // nested paging
      && svmFeaturesEDX & (UInt64(1) << 13) != 0  // AVIC
  }
}

// Actual CPUID results, four zero-extended registers per leaf, in the stage-0
// snapshot order: 0, 80000000, 1, 7:0, 80000001, 80000007, D:0, 8000000A.
// Words 32 and 33 are the two stage-0 VMX capability MSRs and words 34/35
// are zero. When the producer supplies the architecture's extended runtime
// snapshot, words 36...39 are CPUID.80000008 EAX/EBX/ECX/EDX; older 36-word
// snapshots simply lack AMD's extended IBPB evidence and never use unrelated
// leaf-8000000A words as a substitute.
// These are CPU capabilities, not enabled OS state or a launch decision.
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
  /// Paired CLFLUSH line-width and optimized cache-maintenance instruction
  /// evidence. CPUID leaf bits alone are insufficient without the width, so
  /// the exact evidence stays as one value rather than as independent bits.
  public let cacheLineMaintenance: X64CacheMaintenanceFeatures?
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

  // Invariant: `v.count >= 32` is checked before the first read, and every
  // index read through `has` is below 32. Word 37 is read only after `v.count
  // >= 40` in the same short-circuit expression.
  @_semantics("tarwin.context.any")
  public init?(_ v: UnsafeBufferPointer<UInt64>) {
    guard v.count >= 32, unsafe v[0] >= 13, unsafe v[4] >= 0x80000007 else { return nil }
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
    pageAttributeTable = has(11, UInt64(1) << 16)
    hasX2APICAndTSC = has(10, 1 << 21) && has(11, (1 << 4) | (1 << 5) | (1 << 9))
    // CPUID.7.0:EDX[26] is the Intel IBRS/IBPB enumeration; AMD's original
    // enumeration is CPUID.80000008:EBX[12]. The fixed mandatory snapshot's
    // words 28...31 are leaf 8000000A (SVM capabilities), so only the optional
    // extended rows 36...39 may supply the AMD form. A shorter snapshot is
    // absence of evidence, never a substitute row.
    let amdIBPB = unsafe v.count >= 40 && v[4] >= 0x8000_0008 && v[37] & (UInt64(1) << 12) != 0
    indirectBranchPredictionBarrier = has(15, 1 << 26) || amdIBPB
    supervisorProtectionKeys = has(14, UInt64(1) << 31)
    userProtectionKeys = has(14, UInt64(1) << 3)
    userProtectionKeyState = userProtectionKeys && has(24, UInt64(1) << 9)
    la57 = has(14, UInt64(1) << 16)
    cacheLineMaintenance = X64CacheMaintenanceFeatures(
      cpuid1EBX: unsafe v[9], cpuid1EDX: unsafe v[11],
      cpuid7EBX: unsafe v[13], cpuid7ECX: unsafe v[14])
    var optional = X64OptionalProcessorFeatures()
    if la57 { optional.insert(.la57) }
    if supervisorProtectionKeys { optional.insert(.supervisorProtectionKeys) }
    if indirectBranchPredictionBarrier { optional.insert(.indirectBranchPredictionBarrier) }
    if userProtectionKeyState { optional.insert(.userProtectionKeys) }
    if cacheLineMaintenance != nil { optional.insert(.cacheLineMaintenance) }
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
  /// Exact cache-maintenance evidence usable on every inserted CPU, with the
  /// conservative common line interval. Nil means at least one CPU lacks the
  /// architectural baseline or no CPU has been inserted.
  public private(set) var commonCacheLineMaintenance: X64CacheMaintenanceFeatures?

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
      commonOptionalFeatures = cpu.target.optionalFeatures
      commonCacheLineMaintenance = cpu.target.cacheLineMaintenance
    } else {
      commonOptionalFeatures.formIntersection(cpu.target.optionalFeatures)
      if let current = commonCacheLineMaintenance, let next = cpu.target.cacheLineMaintenance {
        commonCacheLineMaintenance = current.intersected(with: next)
      } else {
        commonCacheLineMaintenance = nil
      }
    }
  }

  /// Whether the folded machine satisfies §5.1's x64 hardware admission
  /// closure. This is deliberately independent of whether the hypervisor can
  /// use one uniform VMX or SVM implementation on every CPU.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool {
    cpuCount != 0 && nonVirtualizationMandatoryOnEveryCPU && virtualizationMandatoryOnEveryCPU
  }

  /// A single virtualization interface usable across the machine. Absence on
  /// a supported heterogeneous machine is not license to mix VMX and SVM
  /// execution state in one virtual machine; it is a composition refusal.
  @_semantics("tarwin.context.any")
  public var machineWideHypervisorInterface: Bool {
    supportsTarwin && (vmxMandatoryOnEveryCPU || svmMandatoryOnEveryCPU)
  }

  /// Machine-wide optional-feature evidence. Feature use additionally needs
  /// the controlling composition to enable and validate that feature.
  @_semantics("tarwin.context.any")
  public func featureIsMachineWide(_ feature: X64OptionalProcessorFeatures) -> Bool {
    supportsTarwin && !feature.isEmpty && commonOptionalFeatures.isSuperset(of: feature)
  }
}
