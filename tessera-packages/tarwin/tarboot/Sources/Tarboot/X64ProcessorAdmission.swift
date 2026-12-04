/// Boot-time decoding of the x64 CPUID and virtualization-capability
/// evidence required by section 5.1. The kernel's architecture package owns
/// runtime use of related CPU facts; tarboot carries this no-allocation
/// admission decoder so its boot-half boundary does not depend on runtime
/// kernel code.
///
/// The input is the exact little-endian stage snapshot order: four
/// zero-extended register words for CPUID leaves 0, 0x80000000, 1, 7:0,
/// 0x80000001, 0x80000007, 0xd:0 and 0x8000000a (words 0–31), followed by
/// IA32_VMX_PINBASED_CTLS and IA32_VMX_PROCBASED_CTLS2 when CPUID reports
/// VMX, or zero in those two words when it does not; words 34–35 are zero.
/// The caller must have obtained the words on the CPU being admitted; this function establishes
/// no SMP-wide uniformity by itself.
public struct X64ProcessorAdmission: Equatable, Sendable {
  /// Whether this one CPU satisfies every mandatory section 5.1 requirement
  /// for the x64 target.
  public let mandatory: Bool

  /// Optional feature evidence. Bit 0 is the complete AVX-512 closure the
  /// `x64.v4` publication target adds to `x64.v3` (decision BO-088); bit 1
  /// is the complete AMX closure of the `amx` modifier (decision BO-089).
  /// LA57, AVX10, APX, confidential-computing and other optional
  /// acceleration require separate architecture-owned proof before use;
  /// they are never inferred from the smaller mandatory CPUID/MSR evidence
  /// fixed by BO-021.
  public let optionalFeatures: UInt64

  // Individual mandatory evidence, retained for diagnostics and for the
  // platform inventory without requiring callers to duplicate the decode.
  public let namedBaseline: Bool
  public let shadowStack: Bool
  public let indirectBranchTracking: Bool
  public let vectorCarrylessMultiply: Bool
  public let invariantCounter: Bool
  public let deadlineTimer: Bool
  public let x2APICAndTSC: Bool
  public let supervisorMemoryProtections: Bool
  public let virtualization: Bool

  public init(
    mandatory: Bool, optionalFeatures: UInt64,
    namedBaseline: Bool, shadowStack: Bool, indirectBranchTracking: Bool,
    vectorCarrylessMultiply: Bool, invariantCounter: Bool, deadlineTimer: Bool,
    x2APICAndTSC: Bool, supervisorMemoryProtections: Bool, virtualization: Bool
  ) {
    self.mandatory = mandatory
    self.optionalFeatures = optionalFeatures
    self.namedBaseline = namedBaseline
    self.shadowStack = shadowStack
    self.indirectBranchTracking = indirectBranchTracking
    self.vectorCarrylessMultiply = vectorCarrylessMultiply
    self.invariantCounter = invariantCounter
    self.deadlineTimer = deadlineTimer
    self.x2APICAndTSC = x2APICAndTSC
    self.supervisorMemoryProtections = supervisorMemoryProtections
    self.virtualization = virtualization
  }
}

@inline(__always) private func has(_ raw: UnsafeBufferPointer<UInt64>, _ index: Int, _ mask: UInt64)
  -> Bool
{
  raw[index] & mask == mask
}

/// Admit one CPU's fixed x64 snapshot. Snapshot rows whose leaf is outside
/// the CPU-reported maximum are never interpreted as feature evidence.
public func admitX64ProcessorEvidence(
  _ raw: UnsafeBufferPointer<UInt64>
) -> X64ProcessorAdmission? {
  guard raw.count == 36, raw[34] == 0, raw[35] == 0 else { return nil }

  let standardMaximum = raw[0] <= UInt64(UInt32.max) ? raw[0] : 0
  let extendedMaximum = raw[4] <= UInt64(UInt32.max) ? raw[4] : 0
  let haveLeaf7 = standardMaximum >= 7
  let haveLeafD = standardMaximum >= 0xd
  let haveExtended1 = extendedMaximum >= 0x8000_0001
  let haveExtended7 = extendedMaximum >= 0x8000_0007
  let haveExtendedA = extendedMaximum >= 0x8000_000a

  let shadowStack = haveLeaf7 && has(raw, 14, 1 << 7)
  let indirectBranchTracking = haveLeaf7 && has(raw, 15, 1 << 20)
  let vectorCarrylessMultiply = haveLeaf7 && has(raw, 14, 1 << 10)
  let invariantCounter = haveExtended7 && has(raw, 23, 1 << 8)
  let deadlineTimer = standardMaximum >= 1 && has(raw, 10, 1 << 24)
  let x2APICAndTSC = standardMaximum >= 1 && has(raw, 10, 1 << 21)
    && has(raw, 11, (1 << 4) | (1 << 5) | (1 << 9))

  // TVISA x64.v3. The first two masks are the same baseline masks used by
  // the architecture package: CPUID.1:ECX (SSE3, PCLMUL, SSSE3, FMA, CX16,
  // SSE4.1/2, MOVBE, POPCNT, AES, XSAVE, AVX, F16C and RDRAND), then
  // CPUID.7:EBX (BMI1/2, AVX2, ERMS and RDSEED). CET is explicit because
  // Tarwin makes shadow stacks and IBT mandatory in both user and supervisor
  // mode; x87/SSE/YMM XSAVE components must all be present.
  let namedBaseline = standardMaximum >= 1 && haveLeaf7 && haveLeafD && haveExtended1
    && has(raw, 10, 0x76d8_3203) && has(raw, 13, 0x0004_0328)
    && has(raw, 14, 1 << 9)  // VAES
    && vectorCarrylessMultiply && shadowStack && indirectBranchTracking
    && has(raw, 18, 0x21)  // LAHF/SAHF and LZCNT
    && has(raw, 24, 7)

  let supervisorMemoryProtections = haveLeaf7 && has(raw, 13, (1 << 7) | (1 << 20))
    && has(raw, 14, 1 << 2)

  // VMX: the VMX CPUID bit alone does not imply the required controls. In
  // the capability MSRs the high 32 bits are the allowed-1 controls. EPT and
  // unrestricted guest are secondary controls 1 and 7; posted-interrupt
  // processing is pin-based control 7.
  let vmx = standardMaximum >= 1 && has(raw, 10, 1 << 5)
  let vmxRequired = vmx
    && has(raw, 32, 1 << (32 + 7))
    && has(raw, 33, (1 << (32 + 1)) | (1 << (32 + 7)))

  // SVM: nested paging is leaf 0x8000000a:EDX bit 0 and AVIC bit 13. Rows
  // above the maximum extended leaf are not evidence.
  let svm = haveExtended1 && has(raw, 18, 1 << 2)
  let svmRequired = svm && haveExtendedA && has(raw, 31, (1 << 0) | (1 << 13))
  let virtualization = vmxRequired || svmRequired

  // TVISA x64.v4 (section 30.2) adds the AVX-512 foundation, byte and word,
  // conflict, doubleword and quadword, and vector-length subsets to x64.v3.
  // User code can run it only where the XSAVE state components of the wide
  // vectors exist beside the instructions: leaf 0xd:0 EAX bits 5, 6 and 7
  // (opmask, ZMM_Hi256 and Hi16_ZMM). Bit 0 of the optional word is this
  // complete closure and nothing less.
  let avx512Closure = haveLeaf7 && haveLeafD
    && has(raw, 13, (1 << 16) | (1 << 17) | (1 << 28) | (1 << 30) | (1 << 31))
    && has(raw, 24, 7 << 5)

  // The `amx` target modifier adds the tile, int8 and bf16 instruction
  // subsets (leaf 7:0 EDX bits 24, 25 and 22). As with the wide vectors,
  // user code has the feature only when the XSAVE tile-configuration and
  // tile-data components (leaf 0xd:0 EAX bits 17 and 18) exist beside the
  // instructions. AVX10 and APX remain undecoded because their evidence
  // lives in leaves the fixed snapshot does not capture (7:1 and 0x24).
  let amxClosure = haveLeaf7 && haveLeafD
    && has(raw, 15, (1 << 22) | (1 << 24) | (1 << 25))
    && has(raw, 24, (1 << 17) | (1 << 18))

  var optionalFeatures: UInt64 = 0
  if avx512Closure { optionalFeatures |= 1 << 0 }
  if amxClosure { optionalFeatures |= 1 << 1 }

  let mandatory = namedBaseline && invariantCounter && deadlineTimer && x2APICAndTSC
    && supervisorMemoryProtections && virtualization
  return X64ProcessorAdmission(
    mandatory: mandatory, optionalFeatures: optionalFeatures,
    namedBaseline: namedBaseline, shadowStack: shadowStack,
    indirectBranchTracking: indirectBranchTracking,
    vectorCarrylessMultiply: vectorCarrylessMultiply,
    invariantCounter: invariantCounter, deadlineTimer: deadlineTimer,
    x2APICAndTSC: x2APICAndTSC,
    supervisorMemoryProtections: supervisorMemoryProtections,
    virtualization: virtualization)
}
