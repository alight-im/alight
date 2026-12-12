/// AVX10 instruction evidence (Tarwin §5.1: AVX10 is used when present).
/// CPUID.7.1:EDX[19] is the architectural presence bit. When present,
/// CPUID.24.0 supplies the version in EBX[7:0] and the implemented vector
/// lengths in EBX[18:16]. These are facts about one CPU; machine-wide
/// intersection and user-image admission remain composition work.
public struct X64AVX10MachineEvidence: Equatable, Sendable {
  /// CPUID.7.1:EDX[19], the AVX10 architecture enumeration.
  public let foundation: Bool
  /// CPUID.24.0:EBX[7:0], zero when the architecture bit or leaf is absent.
  public let version: UInt8
  /// CPUID.24.0:EBX[16], 128-bit vector-length instructions.
  public let vector128: Bool
  /// CPUID.24.0:EBX[17], 256-bit vector-length instructions.
  public let vector256: Bool
  /// CPUID.24.0:EBX[18], 512-bit vector-length instructions.
  public let vector512: Bool

  /// A nonzero architectural version and at least one vector length are
  /// required before user code may be admitted on the feature. A malformed
  /// leaf-24 row is absence of usable evidence, never a version-one guess.
  @_semantics("tarwin.context.any")
  public var usableInstructions: Bool {
    foundation && version != 0 && (vector128 || vector256 || vector512)
  }

  /// Whether any AVX10 instruction evidence requires the ZMM/opmask XSAVE
  /// image. Even AVX10 vector lengths below 512 use the architectural opmask
  /// registers and share the vector-state encoding; there is no smaller
  /// AVX10-only state image.
  @_semantics("tarwin.context.any")
  public var requiresEagerState: Bool { usableInstructions }

  @_semantics("tarwin.context.any")
  public init(cpuid7Subleaf1EDX: UInt64, cpuid24Subleaf0EBX: UInt64) {
    foundation = cpuid7Subleaf1EDX & (UInt64(1) << 19) != 0
    guard foundation else {
      version = 0
      vector128 = false
      vector256 = false
      vector512 = false
      return
    }
    let row = cpuid24Subleaf0EBX
    version = UInt8(row & 0xff)
    vector128 = row & (UInt64(1) << 16) != 0
    vector256 = row & (UInt64(1) << 17) != 0
    vector512 = row & (UInt64(1) << 18) != 0
  }
}

/// The optional x64 machine features whose evidence is spread over CPUID
/// leafs 7.0, 7.1, D.0, D.1 and 24.0. This value is evidence only: using a
/// feature additionally requires machine-wide intersection, the XCR0 or CR4
/// control transition of its own unit, and the user-image eligibility rules
/// of Tarwin §12.6.
public struct X64OptionalMachineFeatureEvidence: Equatable, Sendable {
  /// AVX-512 state evidence, with AVX10's state requirement folded in.
  public let avx512: X64AVX512MachineEvidence
  /// Exact AVX10 instruction-version and vector-length evidence.
  public let avx10: X64AVX10MachineEvidence
  /// AMX tile instructions, XFD control and XCR0 component evidence.
  public let amx: X64AMXFeatureEvidence
  /// APX instruction and XSAVE-component evidence.
  public let apx: X64APXMachineEvidence
  /// CPUID.7.1:EAX[6], Linear Address Space Separation.
  public let lass: Bool
  /// CPUID.7.1:EAX[17], Flexible Return and Event Delivery.
  public let fred: Bool
  /// CPUID.7.1:EAX[26], Linear Address Masking.
  public let linearAddressMasking: Bool
  /// CPUID.7.0:ECX[3], Protection Keys for User instruction evidence.
  public let userProtectionKeys: Bool
  /// CPUID.7.0:ECX[28], MOVDIR64B direct-store instruction evidence.
  public let movdir64b: Bool
  /// CPUID.D.0:EAX[9], the PKRU XSAVE component evidence. It is tracked
  /// independently because heterogeneous machines can share the state bit
  /// while disagreeing about the user instructions, or vice versa.
  public let userProtectionKeyXSAVEComponent: Bool
  /// Whether PKU instructions and their PKRU state are usable together on
  /// this CPU. Machine-wide exposure additionally requires intersection.
  @_semantics("tarwin.context.any")
  public var userProtectionKeyState: Bool {
    userProtectionKeys && userProtectionKeyXSAVEComponent
  }

  /// Whether ZMM/opmask state must become part of every machine context on
  /// this CPU before AVX-512 or AVX10 instructions are exposed.
  @_semantics("tarwin.context.any")
  public var requiresEagerZMMState: Bool { avx512.requiresEagerState }

  /// Whether the complete XSAVE component controls exist for that exposure.
  @_semantics("tarwin.context.any")
  public var usableEagerZMMState: Bool { avx512.usableEagerState }
  /// The complete hardware closure TVISA names `x64.avx10_2`: AVX10 version
  /// at least two beside every extended AVX-512 instruction subset and the
  /// wide-vector XSAVE state. Malformed or partial evidence remains false;
  /// exposing any narrower subset is a separate target decision.
  @_semantics("tarwin.context.any")
  public var tesseraAVX102PublicationClosure: Bool {
    avx10.usableInstructions && avx10.version >= 2 && avx512.tesseraAVX512PublicationClosure
  }

  /// Intersect two CPUs' evidence for a machine-wide decision. Arithmetic
  /// subsets, XSAVE controls, security controls and vector lengths survive
  /// only when both CPUs enumerate them; AVX10's versioned instruction
  /// contract survives at the lower common version. Per-CPU confinement of
  /// images that use a heterogeneous feature remains the scheduler rule of
  /// §12.6 and is not collapsed into this machine-wide value.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self {
    var leaf7EBX: UInt64 = 0
    if avx512.foundation, other.avx512.foundation { leaf7EBX |= UInt64(1) << 16 }
    if avx512.doubleQuadword, other.avx512.doubleQuadword { leaf7EBX |= UInt64(1) << 17 }
    if avx512.conflictDetection, other.avx512.conflictDetection { leaf7EBX |= UInt64(1) << 28 }
    if avx512.byteWord, other.avx512.byteWord { leaf7EBX |= UInt64(1) << 30 }
    if avx512.vectorLength, other.avx512.vectorLength { leaf7EBX |= UInt64(1) << 31 }
    if avx512.ifma, other.avx512.ifma { leaf7EBX |= UInt64(1) << 21 }

    var leaf7ECX: UInt64 = 0
    if userProtectionKeys, other.userProtectionKeys { leaf7ECX |= UInt64(1) << 3 }
    if movdir64b, other.movdir64b { leaf7ECX |= UInt64(1) << 28 }
    if avx512.vbmi, other.avx512.vbmi { leaf7ECX |= UInt64(1) << 1 }
    if avx512.vbmi2, other.avx512.vbmi2 { leaf7ECX |= UInt64(1) << 6 }
    if avx512.vnni, other.avx512.vnni { leaf7ECX |= UInt64(1) << 11 }
    if avx512.bitalg, other.avx512.bitalg { leaf7ECX |= UInt64(1) << 12 }
    if avx512.vpopcntdq, other.avx512.vpopcntdq { leaf7ECX |= UInt64(1) << 14 }

    var leaf7EDX: UInt64 = 0
    if avx512.fp16, other.avx512.fp16 { leaf7EDX |= UInt64(1) << 23 }
    if amx.tile, other.amx.tile { leaf7EDX |= UInt64(1) << 24 }
    if amx.bf16, other.amx.bf16 { leaf7EDX |= UInt64(1) << 22 }
    if amx.int8, other.amx.int8 { leaf7EDX |= UInt64(1) << 25 }

    var subleaf1EAX: UInt64 = 0
    if avx512.bf16, other.avx512.bf16 { subleaf1EAX |= UInt64(1) << 5 }
    if lass, other.lass { subleaf1EAX |= UInt64(1) << 6 }
    if fred, other.fred { subleaf1EAX |= UInt64(1) << 17 }
    if linearAddressMasking, other.linearAddressMasking { subleaf1EAX |= UInt64(1) << 26 }

    var subleaf1EDX: UInt64 = 0
    if apx.foundation, other.apx.foundation { subleaf1EDX |= UInt64(1) << 21 }

    var xsave0: UInt64 = x64XSaveOrdinaryComponentMask
    if avx512.xsaveComponents, other.avx512.xsaveComponents {
      xsave0 |= x64XSaveAVX512ComponentMask
    }
    if amx.xcr0Components, other.amx.xcr0Components { xsave0 |= x64XSaveAMXComponentMask }
    if apx.xsaveComponent, other.apx.xsaveComponent { xsave0 |= x64XSaveAPXComponentMask }
    if userProtectionKeyXSAVEComponent, other.userProtectionKeyXSAVEComponent {
      xsave0 |= X64UserProtectionKeys.xsaveComponentMask
    }

    var avx10Row: UInt64 = 0
    if avx10.foundation, other.avx10.foundation {
      subleaf1EDX |= UInt64(1) << 19
      avx10Row = UInt64(min(avx10.version, other.avx10.version))
      if avx10.vector128, other.avx10.vector128 { avx10Row |= UInt64(1) << 16 }
      if avx10.vector256, other.avx10.vector256 { avx10Row |= UInt64(1) << 17 }
      if avx10.vector512, other.avx10.vector512 { avx10Row |= UInt64(1) << 18 }
    }

    return Self(
      cpuid7EBX: leaf7EBX,
      cpuid7EDX: leaf7EDX,
      cpuid7Subleaf1EAX: subleaf1EAX,
      cpuid7Subleaf1EDX: subleaf1EDX,
      xsaveSubleaf0EAX: xsave0,
      xsaveSubleaf1EAX: (amx.xfd && other.amx.xfd) ? UInt64(1) << 4 : 0,
      avx10Subleaf0EBX: avx10Row,
      cpuid7ECX: leaf7ECX)
  }

  @_semantics("tarwin.context.any")
  public init(
    cpuid7EBX: UInt64,
    cpuid7EDX: UInt64,
    cpuid7Subleaf1EAX: UInt64,
    cpuid7Subleaf1EDX: UInt64,
    xsaveSubleaf0EAX: UInt64,
    xsaveSubleaf1EAX: UInt64,
    avx10Subleaf0EBX: UInt64,
    cpuid7ECX: UInt64 = 0
  ) {
    avx10 = X64AVX10MachineEvidence(
      cpuid7Subleaf1EDX: cpuid7Subleaf1EDX, cpuid24Subleaf0EBX: avx10Subleaf0EBX)
    avx512 = X64AVX512MachineEvidence(
      cpuid7EBX: cpuid7EBX,
      cpuid7ECX: cpuid7ECX,
      cpuid7EDX: cpuid7EDX,
      cpuid7Subleaf1EAX: cpuid7Subleaf1EAX,
      xcr0ValidLow32: xsaveSubleaf0EAX,
      avx10Foundation: avx10.requiresEagerState)
    amx = X64AMXFeatureEvidence(
      cpuid7EDX: cpuid7EDX, xsaveSubleaf1EAX: xsaveSubleaf1EAX,
      xcr0Low32: xsaveSubleaf0EAX)
    apx = X64APXMachineEvidence(
      cpuid7Subleaf1EDX: cpuid7Subleaf1EDX, xcr0ValidLow32: xsaveSubleaf0EAX)
    lass = cpuid7Subleaf1EAX & (UInt64(1) << 6) != 0
    fred = cpuid7Subleaf1EAX & (UInt64(1) << 17) != 0
    linearAddressMasking = cpuid7Subleaf1EAX & (UInt64(1) << 26) != 0
    userProtectionKeys = cpuid7ECX & (UInt64(1) << 3) != 0
    movdir64b = cpuid7ECX & (UInt64(1) << 28) != 0
    userProtectionKeyXSAVEComponent = xsaveSubleaf0EAX
      & X64UserProtectionKeys.xsaveComponentMask != 0
  }
}

/// Cross-CPU admission evidence for the optional x64 machine features above.
/// Tarwin §5.1 publishes optional acceleration only when every online CPU can
/// execute it; the enumerator owns CPU identity and membership, while this
/// fixed-storage accumulator owns the exact intersection. An empty machine has
/// no evidence, and count overflow poisons the whole set rather than letting
/// one uncounted CPU look machine-wide.
public struct X64OptionalMachineFeatureSet: Sendable {
  public private(set) var cpuCount: UInt32 = 0
  private var valid = true
  private var common = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: 0,
    cpuid7EDX: 0,
    cpuid7Subleaf1EAX: 0,
    cpuid7Subleaf1EDX: 0,
    xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask,
    xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: 0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into the machine-wide evidence. Every insertion is
  /// treated as one distinct CPU; duplicate exclusion belongs to the
  /// enumerator because this value cannot know CPU identity.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: X64OptionalMachineFeatureEvidence) {
    guard valid, cpuCount != UInt32.max else {
      valid = false
      return
    }
    if cpuCount == 0 {
      common = cpu
    } else {
      common = common.intersected(with: cpu)
    }
    cpuCount += 1
  }

  /// The exact evidence every inserted CPU agrees on, or nil for an empty or
  /// poisoned machine. Control enablement and per-CPU confinement remain
  /// composition obligations; this is hardware evidence only.
  @_semantics("tarwin.context.any")
  public var machineWideEvidence: X64OptionalMachineFeatureEvidence? {
    guard valid, cpuCount != 0 else { return nil }
    return common
  }

  @_semantics("tarwin.context.any")
  public var usableEagerZMMStateOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.usableEagerZMMState
  }

  @_semantics("tarwin.context.any")
  public var tesseraV4PublicationClosureOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.avx512.tesseraV4PublicationClosure
  }

  @_semantics("tarwin.context.any")
  public var tesseraAVX102PublicationClosureOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.tesseraAVX102PublicationClosure
  }

  @_semantics("tarwin.context.any")
  public var usableLazyAMXOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.amx.usableLazyAMX
  }

  @_semantics("tarwin.context.any")
  public var usableAPXEagerStateOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.apx.usableEagerState
  }

  @_semantics("tarwin.context.any")
  public var lassOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.lass
  }

  @_semantics("tarwin.context.any")
  public var fredOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.fred
  }

  @_semantics("tarwin.context.any")
  public var linearAddressMaskingOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.linearAddressMasking
  }

  @_semantics("tarwin.context.any")
  public var userProtectionKeyStateOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.userProtectionKeyState
  }

  @_semantics("tarwin.context.any")
  public var movdir64bOnEveryCPU: Bool {
    guard let evidence = machineWideEvidence else { return false }
    return evidence.movdir64b
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's optional-feature CPUID evidence. The read is a
  /// sequence of independent architectural leaf queries; boot composition
  /// serializes processor admission, so no feature leaf can appear or vanish
  /// while it runs. Missing leafs decode as zero rows, never as invented
  /// features.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; every x64ReadCPUID call writes exactly those four aligned words,
  // values are copied before the row is reused, and no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadOptionalMachineFeatureEvidence() -> X64OptionalMachineFeatureEvidence? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words) else { return nil }
      let maximumLeaf = unsafe words[0]
      guard maximumLeaf >= 13 else { return nil }

      guard unsafe x64ReadCPUID(leaf: 7, subleaf: 0, into: words) else { return nil }
      let subleafMaximum = unsafe words[0]
      let leaf7EBX = UInt64(unsafe words[1])
      let leaf7ECX = UInt64(unsafe words[2])
      let leaf7EDX = UInt64(unsafe words[3])

      var leaf7Subleaf1EAX: UInt64 = 0
      var leaf7Subleaf1EDX: UInt64 = 0
      if subleafMaximum >= 1 {
        guard unsafe x64ReadCPUID(leaf: 7, subleaf: 1, into: words) else { return nil }
        leaf7Subleaf1EAX = UInt64(unsafe words[0])
        leaf7Subleaf1EDX = UInt64(unsafe words[3])
      }

      guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: 0, into: words) else { return nil }
      let xsave0EAX = UInt64(unsafe words[0])
      guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: 1, into: words) else { return nil }
      let xsave1EAX = UInt64(unsafe words[0])

      var avx10EBX: UInt64 = 0
      if maximumLeaf >= 0x24, leaf7Subleaf1EDX & (UInt64(1) << 19) != 0 {
        guard unsafe x64ReadCPUID(leaf: 0x24, subleaf: 0, into: words) else { return nil }
        avx10EBX = UInt64(unsafe words[1])
      }

      return X64OptionalMachineFeatureEvidence(
        cpuid7EBX: leaf7EBX,
        cpuid7EDX: leaf7EDX,
        cpuid7Subleaf1EAX: leaf7Subleaf1EAX,
        cpuid7Subleaf1EDX: leaf7Subleaf1EDX,
        xsaveSubleaf0EAX: xsave0EAX,
        xsaveSubleaf1EAX: xsave1EAX,
        avx10Subleaf0EBX: avx10EBX,
        cpuid7ECX: leaf7ECX)
    }
  }
#endif
