/// Boot-time decoding of the x64 CPUID and virtualization-capability
/// evidence required by section 5.1. The kernel's architecture package owns
/// runtime use of related CPU facts; tarboot carries this no-allocation
/// admission decoder so its boot-half boundary does not depend on runtime
/// kernel code.
///
/// The input is the exact little-endian stage snapshot order: four
/// zero-extended register words for CPUID leaves 0, 0x80000000, 1, 7:0,
/// 0x80000001, 0x80000007, 0xd:0, 0x8000000a, 7:1 and 0x24:0 (words
/// 0–39), followed by IA32_VMX_PINBASED_CTLS and IA32_VMX_PROCBASED_CTLS2
/// when CPUID reports VMX, or zero in those two words when it does not;
/// words 42–43 are zero.
/// The caller must have obtained the words on the CPU being admitted; this function establishes
/// no SMP-wide uniformity by itself.
public struct X64ProcessorAdmission: Equatable, Sendable {
  /// Whether this one CPU satisfies every mandatory section 5.1 requirement
  /// for the x64 target.
  public let mandatory: Bool

  /// Optional feature evidence. Bit 0 is the complete AVX-512 closure the
  /// `x64.v4` publication target adds to `x64.v3` (decision BO-088); bit 1
  /// is the complete AMX closure of the `amx` modifier (decision BO-089);
  /// bit 2 is the complete AVX10.2 closure of `x64.avx10_2` and bit 3 the
  /// complete APX feature closure (decision BO-100). Bits 4, 5 and 6 are
  /// the AVX10 128-bit, 256-bit and 512-bit vector-length evidence rows.
  /// They are machine evidence rather than TVISA feature names: intersecting
  /// them is what keeps a machine whose CPUs share no vector length from
  /// retaining the closure bit. LA57, confidential-computing and other
  /// optional machine-control acceleration require separate
  /// architecture-owned proof before use; they are never inferred from
  /// target-admission evidence.
  public let optionalFeatures: UInt64

  // Individual mandatory evidence, retained for diagnostics and for the
  // platform inventory without requiring callers to duplicate the decode.
  public let namedBaseline: Bool
  public let shadowStack: Bool
  public let indirectBranchTracking: Bool
  public let vectorCarrylessMultiply: Bool
  public let invariantCounter: Bool
  public let deadlineTimer: Bool
  /// CPUID leaf 1 reports the local APIC itself.
  public let localAPIC: Bool
  /// CPUID leaf 1 reports the timestamp counter.
  public let timestampCounter: Bool
  /// CPUID leaf 1 reports model-specific-register access.
  public let modelSpecificRegisters: Bool
  /// CPUID leaf 1 reports x2APIC operation.
  public let x2APIC: Bool
  public let supervisorMemoryProtections: Bool
  public let virtualization: Bool

  public init(
    mandatory: Bool, optionalFeatures: UInt64,
    namedBaseline: Bool, shadowStack: Bool, indirectBranchTracking: Bool,
    vectorCarrylessMultiply: Bool, invariantCounter: Bool, deadlineTimer: Bool,
    localAPIC: Bool, timestampCounter: Bool, modelSpecificRegisters: Bool, x2APIC: Bool,
    supervisorMemoryProtections: Bool, virtualization: Bool
  ) {
    self.mandatory = mandatory
    self.optionalFeatures = optionalFeatures
    self.namedBaseline = namedBaseline
    self.shadowStack = shadowStack
    self.indirectBranchTracking = indirectBranchTracking
    self.vectorCarrylessMultiply = vectorCarrylessMultiply
    self.invariantCounter = invariantCounter
    self.deadlineTimer = deadlineTimer
    self.localAPIC = localAPIC
    self.timestampCounter = timestampCounter
    self.modelSpecificRegisters = modelSpecificRegisters
    self.x2APIC = x2APIC
    self.supervisorMemoryProtections = supervisorMemoryProtections
    self.virtualization = virtualization
  }
}

/// The first section 5.1 requirement one admitted-evidence processor misses,
/// in stable diagnostic order.
///
/// This is operator evidence for the TARWIN-B0004 line, not an admission
/// rule: `admitX64ProcessorEvidence` remains the only decoder. Individual
/// rows are ordered before the broad x64.v3 closure because that closure
/// includes some of them; the aggregate answer must not make the precise
/// evidence unreachable. A processor for which the decoder returned nil has
/// malformed evidence, not a feature shortfall this function can name.
public func x64ProcessorShortfall(_ processor: X64ProcessorAdmission) -> StaticString {
  if !processor.shadowStack { return "a CPU lacks CET shadow stacks" }
  if !processor.indirectBranchTracking { return "a CPU lacks CET indirect branch tracking" }
  if !processor.vectorCarrylessMultiply { return "a CPU lacks vector carryless multiply" }
  if !processor.namedBaseline { return "a CPU is below x64.v3" }
  if !processor.supervisorMemoryProtections { return "a CPU lacks SMEP, SMAP or UMIP" }
  if !processor.localAPIC { return "a CPU lacks a local APIC" }
  if !processor.timestampCounter { return "a CPU lacks a timestamp counter" }
  if !processor.modelSpecificRegisters { return "a CPU lacks model-specific registers" }
  if !processor.x2APIC { return "a CPU lacks x2APIC" }
  if !processor.invariantCounter { return "a CPU lacks an invariant TSC" }
  if !processor.deadlineTimer { return "a CPU lacks the TSC-deadline timer" }
  return "a CPU lacks VMX with EPT, unrestricted guest and posted interrupts, or SVM with NPT and AVIC"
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
  guard raw.count == 44, raw[42] == 0, raw[43] == 0 else { return nil }
  // Words 0...39 are zero-extended CPUID register results. Upper bits are
  // malformed capture evidence, never implementation-defined feature space;
  // words 40 and 41 are deliberately whole VMX capability MSR values.
  for index in 0..<40 where raw[index] > UInt64(UInt32.max) { return nil }

  let standardMaximum = raw[0]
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
  let localAPIC = standardMaximum >= 1 && has(raw, 11, 1 << 9)
  let timestampCounter = standardMaximum >= 1 && has(raw, 11, 1 << 4)
  let modelSpecificRegisters = standardMaximum >= 1 && has(raw, 11, 1 << 5)
  let x2APIC = standardMaximum >= 1 && has(raw, 10, 1 << 21)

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
    && has(raw, 40, 1 << (32 + 7))
    && has(raw, 41, (1 << (32 + 1)) | (1 << (32 + 7)))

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
  // instructions.
  let amxClosure = haveLeaf7 && haveLeafD
    && has(raw, 15, (1 << 22) | (1 << 24) | (1 << 25))
    && has(raw, 24, (1 << 17) | (1 << 18))

  // TVISA `x64.avx10_2` adds every AVX-512 subset of its closure beside
  // the two AVX10 version names. Leaf 7:0 EAX is the maximum supported
  // subleaf of leaf 7, so a row for subleaf 1 is evidence only when that
  // maximum covers it. Leaf 0x24:0 EBX bits 7...0 report the AVX10 version
  // and bits 18...16 its implemented vector lengths; version 2 includes
  // version 1. A presence bit without a nonzero version and at least one
  // vector length is malformed evidence, never a partial grant. The
  // instruction bits are leaf 7:0 EBX
  // bit 21 (IFMA), ECX bits 1, 6, 11, 12 and 14 (VBMI, VBMI2, VNNI,
  // BITALG and VPOPCNTDQ), EDX bit 23 (FP16), and leaf 7:1 EAX bit 5
  // (BF16), beside the x64.v4 closure and its wide-vector XSAVE state.
  let haveLeaf7Subleaf1 = haveLeaf7 && raw[12] >= 1
  let haveLeaf24 = standardMaximum >= 0x24

  // When both AVX10 rows are architecturally visible, their independent
  // encodings must agree. A hypervisor or capture path that reports a
  // version without a vector length, vector lengths without a version, or
  // either leaf-0x24 fact without the leaf-7 architecture bit has produced
  // contradictory machine evidence. Refusing the CPU is fail-closed
  // admission: it is never correct to launder that corruption into a
  // narrower optional feature grant.
  let avx10ArchitectureBit = haveLeaf7Subleaf1 && has(raw, 35, 1 << 19)
  if haveLeaf7Subleaf1 && haveLeaf24 {
    let avx10Version = raw[37] & 0xff
    let avx10WidthEvidence = raw[37] & ((1 << 16) | (1 << 17) | (1 << 18))
    let anyAVX10Evidence = avx10ArchitectureBit || avx10Version != 0 || avx10WidthEvidence != 0
    guard !anyAVX10Evidence
      || (avx10ArchitectureBit && avx10Version != 0 && avx10WidthEvidence != 0)
    else { return nil }
  }

  let avx512PublicationClosure = avx512Closure
    && has(raw, 13, 1 << 21)
    && has(raw, 14, (1 << 1) | (1 << 6) | (1 << 11) | (1 << 12) | (1 << 14))
    && has(raw, 15, 1 << 23)
    && has(raw, 32, 1 << 5)
  let avx10Foundation = haveLeaf7Subleaf1 && haveLeaf24 && has(raw, 35, 1 << 19)
  let avx10Vector128 = avx10Foundation && raw[37] & (1 << 16) != 0
  let avx10Vector256 = avx10Foundation && raw[37] & (1 << 17) != 0
  let avx10Vector512 = avx10Foundation && raw[37] & (1 << 18) != 0
  let avx10Usable = avx10Foundation && raw[37] & 0xff != 0
    && (avx10Vector128 || avx10Vector256 || avx10Vector512)
  let avx10Closure = avx10Usable
    && avx512PublicationClosure
    && raw[37] & 0xff >= 2

  // APX's feature bit is leaf 7:1 EDX bit 21. Its extended general-purpose
  // register state is part of the hardware feature only where XSAVE has
  // the component, leaf 0xd:0 EAX bit 19.
  let apxClosure = haveLeaf7Subleaf1 && haveLeafD
    && has(raw, 35, 1 << 21)
    && has(raw, 24, 1 << 19)

  var optionalFeatures: UInt64 = 0
  if avx512Closure { optionalFeatures |= 1 << 0 }
  if amxClosure { optionalFeatures |= 1 << 1 }
  if avx10Closure { optionalFeatures |= 1 << 2 }
  if apxClosure { optionalFeatures |= 1 << 3 }
  if avx10Vector128 { optionalFeatures |= 1 << 4 }
  if avx10Vector256 { optionalFeatures |= 1 << 5 }
  if avx10Vector512 { optionalFeatures |= 1 << 6 }

  let mandatory = namedBaseline && invariantCounter && deadlineTimer && localAPIC
    && timestampCounter && modelSpecificRegisters && x2APIC && supervisorMemoryProtections
    && virtualization

  return X64ProcessorAdmission(
    mandatory: mandatory, optionalFeatures: optionalFeatures,
    namedBaseline: namedBaseline, shadowStack: shadowStack,
    indirectBranchTracking: indirectBranchTracking,
    vectorCarrylessMultiply: vectorCarrylessMultiply,
    invariantCounter: invariantCounter, deadlineTimer: deadlineTimer,
    localAPIC: localAPIC, timestampCounter: timestampCounter,
    modelSpecificRegisters: modelSpecificRegisters, x2APIC: x2APIC,
    supervisorMemoryProtections: supervisorMemoryProtections,
    virtualization: virtualization)
}
