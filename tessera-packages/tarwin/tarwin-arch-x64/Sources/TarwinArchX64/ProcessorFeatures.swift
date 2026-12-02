/// Decomposed virtualization evidence for Tarwin §5.1. CPUID proves only the
/// VMX/SVM instruction family; the VMX control MSRs prove whether the exact
/// EPT, unrestricted-guest and posted-interrupt controls may be enabled. The
/// control MSR format is architectural: bits 31...0 are the allowed-zero
/// settings and bits 63...32 the allowed-one settings.
public struct X64HypervisorEvidence {
  public let vmxMandatory: Bool
  public let svmMandatory: Bool
  public var mandatoryComplete: Bool { vmxMandatory || svmMandatory }

  public init(
    vmxCPUID: Bool,
    pinBasedControls: UInt64,
    primaryControls: UInt64,
    secondaryControls: UInt64,
    eptVpidCapability: UInt64,
    svmCPUID: Bool,
    svmFeaturesEDX: UInt64
  ) {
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

// Actual CPUID results, four zero-extended registers per row, in the stage-0
// snapshot order: 0, 80000000, 1, 7:0, 80000001, 80000007, D:0, 80000008.
// A leaf unavailable on the machine is a zero row; the extended-maximum leaf
// remains machine evidence and does not fabricate availability.
// These are CPU capabilities, not enabled OS state or a launch decision.
public struct X64TargetFeatures {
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
  public let hasX2APICAndTSC: Bool
  /// IA32_PRED_CMD.IBPB availability from the Intel architectural leaf or
  /// the AMD extended feature leaf. This is mechanism availability, not a
  /// CPU-vulnerability model decision.
  public let indirectBranchPredictionBarrier: Bool

  /// Every non-virtualization CPU fact §5.1 makes mandatory for x64.
  public var nonVirtualizationMandatoryComplete: Bool {
    namedBaseline && invariantCounter && deadlineTimer && hasX2APICAndTSC
  }

  /// The complete §5.1 x64 admission decision. Virtualization evidence is
  /// separate because VMX capability lives in MSRs and SVM capability in leaf
  /// 0x8000000A rather than in this fixed CPUID snapshot.
  public func mandatoryComplete(hypervisor: X64HypervisorEvidence) -> Bool {
    nonVirtualizationMandatoryComplete && hypervisor.mandatoryComplete
  }

  public init?(_ v: UnsafeBufferPointer<UInt64>) {
    guard v.count >= 32, v[0] >= 13, v[4] >= 0x80000007 else { return nil }
    func has(_ i: Int, _ mask: UInt64) -> Bool { v[i] & mask == mask }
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
    hasX2APICAndTSC = has(10, 1 << 21) && has(11, (1 << 4) | (1 << 5) | (1 << 9))
    // CPUID.7.0:EDX[26] is the Intel IBRS/IBPB enumeration; AMD's original
    // enumeration is CPUID.80000008:EBX[12]. Either proves the same command.
    indirectBranchPredictionBarrier = has(15, 1 << 26) || has(29, 1 << 12)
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
