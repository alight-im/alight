import TarwinHVNested

// §23.6 architecture integration. A kernel composition discovers each
// processor's virtualization facts through its architecture port and one
// machine-wide capability set is composed here; nothing a VMM or a single
// CPU's evidence says is trusted beyond what every processor proves.
//
// The intersection is machine-wide because a vCPU is a thread the scheduler
// shares all processors among (HV-029): a guest may run on any processor of
// the machine, so a capability exists only where every processor offers it.

/// One processor's decoded virtualization evidence. The architecture ports
/// decode the raw discovery words (x64 VMX capability MSRs and the SVM
/// feature leaf, aarch64 feature registers, the rv64 H-extension state) into these
/// architecture-neutral facts; this package owns what they mean for guests.
///
/// `nested` is the §23.6 nested hardware fact of this processor: FEAT_NV2,
/// VMCS shadowing or nested SVM, or the RISC-V nested H facilities.
/// `nestedArchitecture` classifies that fact into the control architecture
/// the nested engine implements for the processor. It is present exactly
/// when `nested` is true; unclassified evidence cannot compose a machine-
/// wide nested capability because a vCPU may migrate to any processor.
/// `confidential` is the confidential-hardware fact: an Arm CCA realm,
/// AMD SEV-SNP or Intel TDX capable processor. `nestedConfidentialIsolation`
/// is the independent evidence HV-002 requires for the combination of nested
/// and confidential: each mode alone never implies it.
public struct ProcessorVirtualizationEvidence: Sendable, Equatable {
  public let stageTwo: Bool
  public let interruptController: Bool
  public let architecturalTimer: Bool
  public let nested: Bool
  public let nestedArchitecture: NestedArchitecture?
  public let confidential: Bool
  public let nestedConfidentialIsolation: Bool
  /// The guest physical address width this processor's stage-two translation
  /// carries. Zero is nonsense evidence and fails closed through the minimum.
  public let addressBits: UInt64
  /// The host-supported guest CPU-feature word in the architecture's
  /// encoding (HV-005; x64's feature groups are HV-030). Words intersect by
  /// conjunction because every group is a closed unit: the conjunction of
  /// consistent words never exposes a feature its required state lacks.
  public let cpuFeatures: UInt64
  /// rv64 vector-unit machine evidence decoded by the architecture port:
  /// the implementation's VLEN/8 and maximum element width. It is nil on
  /// other architectures and where a processor's evidence is absent or
  /// malformed. Unlike the independent boolean groups in `cpuFeatures`,
  /// these facts cannot be intersected: vector-register width is architectural
  /// state width, not an optional operation a narrower machine-wide claim can
  /// emulate.
  public let rv64VectorUnit: RVVectorUnitConfiguration?
  /// Implemented low bits of this rv64 processor's architectural ASID field.
  /// Zero means no ASID field is implemented. Values above sixteen are
  /// malformed discovery evidence and compose as no field rather than
  /// widening architectural state beyond `vsatp`'s sixteen-bit encoding.
  public let rv64ASIDBits: UInt8
  /// Exact readback evidence that this rv64 processor accepts the optional
  /// PMLEN=16 guest pointer-mask mode. False is the safe absence of evidence;
  /// unlike the fixed vector width, refusing the wider mode is a complete
  /// machine-wide answer because the RVA23 baseline still exposes disabled
  /// and PMLEN=7 exactly.
  public let rv64PointerMask16: Bool
  /// Maximum implemented non-streaming aarch64 SVE vector length in bits,
  /// or zero when the processor has no coherent SVE length evidence. The
  /// value is a maximum rather than fixed-width evidence: every architectural
  /// 128-bit-granular length up to it is exact after a write/read witness.
  public let arm64SVEVectorLengthBits: UInt16
  /// Maximum implemented aarch64 SME streaming vector length in bits, or
  /// zero when SME2 or coherent length evidence is absent.
  public let arm64SMEStreamingVectorLengthBits: UInt16

  public init(
    stageTwo: Bool, interruptController: Bool, architecturalTimer: Bool,
    nested: Bool, confidential: Bool, nestedConfidentialIsolation: Bool,
    addressBits: UInt64, cpuFeatures: UInt64,
    nestedArchitecture: NestedArchitecture? = nil,
    rv64VectorUnit: RVVectorUnitConfiguration? = nil, rv64ASIDBits: UInt8 = 0,
    rv64PointerMask16: Bool = false,
    arm64SVEVectorLengthBits: UInt16 = 0, arm64SMEStreamingVectorLengthBits: UInt16 = 0
  ) {
    self.stageTwo = stageTwo
    self.interruptController = interruptController
    self.architecturalTimer = architecturalTimer
    self.nested = nested
    self.nestedArchitecture = nestedArchitecture
    self.confidential = confidential
    self.nestedConfidentialIsolation = nestedConfidentialIsolation
    self.addressBits = addressBits
    self.cpuFeatures = cpuFeatures
    self.rv64VectorUnit = rv64VectorUnit
    self.rv64ASIDBits = rv64ASIDBits
    self.rv64PointerMask16 = rv64PointerMask16
    self.arm64SVEVectorLengthBits = arm64SVEVectorLengthBits
    self.arm64SMEStreamingVectorLengthBits = arm64SMEStreamingVectorLengthBits
  }
}

/// Composes the one capability set a machine reports, from the evidence of
/// every processor a vCPU may be scheduled on and the platform's attestation
/// root. The rules are exact:
///
/// - Boolean facts are the conjunction over all processors. A guest must
///   never observe a feature on one processor that another lacks.
/// - Nested virtualization additionally requires one classified control
///   architecture on every processor, and the same one on all of them. A
///   mixed VMX/SVM (or otherwise heterogeneous) machine has no machine-wide
///   nested capability even when every processor claims some nesting.
/// - `addressBits` is the minimum over all processors: the widest guest
///   address every processor's stage two translates.
/// - `cpuFeatures` is the bitwise conjunction over all processors.
/// - `rv64VectorUnit` survives only as one identical non-nil configuration
///   on every processor. Its width is the width of architectural state that
///   migrates with the vCPU, so heterogeneous evidence has no weaker safe
///   machine-wide value to expose.
/// - `rv64ASIDBits` is the minimum implemented width over all processors,
///   with malformed over-wide evidence treated as zero. ASID width is a
///   readback-width contract, not a change in state meaning: every low-width
///   value is exact on a wider hart, while wider state is not restorable on
///   a narrower one. Zero means no machine-wide architectural ASID field.
/// - `rv64PointerMask16` is conjunction evidence. PMLEN=16 is optional
///   architectural behavior rather than state width, so a machine that cannot
///   prove it everywhere simply does not expose that mode; the mandatory
///   disabled and PMLEN=7 modes remain exact.
/// - aarch64 SVE and SME streaming lengths are minima of exact maximum
///   implemented lengths. Unlike rv64's fixed machine width, the architecture
///   makes every 128-bit-granular length up to that maximum selectable, so a
///   narrower machine-wide maximum remains exact on wider processors. Zero
///   or malformed evidence means the corresponding feature cannot be admitted
///   even if its independent CPU-feature bit survived the conjunction.
/// - `nestedConfidential` is the combination's isolation evidence, itself
///   conjuncted, and only when both modes survive their own intersections;
///   independent support for an unusable combination is not a capability.
/// - `attestation` is the platform fact alone. It is not conjuncted into
///   `confidential` because admission (HV-002) already refuses a confidential
///   guest without it, and the capability stays an honest hardware fact.
/// - Empty evidence fails closed: no processor, no capabilities.
public func composeGuestCapabilities(
  processors: UnsafeBufferPointer<ProcessorVirtualizationEvidence>,
  platformAttestation: Bool
) -> GuestCapabilities {
  guard let first = processors.first else {
    return GuestCapabilities(
      stageTwo: false, interruptController: false, architecturalTimer: false,
      nested: false, confidential: false, attestation: false,
      nestedConfidential: false, addressBits: 0, cpuFeatures: 0)
  }
  var stageTwo = first.stageTwo
  var interruptController = first.interruptController
  var architecturalTimer = first.architecturalTimer
  var nested = first.nested
  let firstArchitecture = first.nestedArchitecture
  var nestedArchitectureConsistent = first.nested == (firstArchitecture != nil)
  var nestedArchitectureUniform = true
  var confidential = first.confidential
  var isolation = first.nestedConfidentialIsolation
  var addressBits = first.addressBits
  var cpuFeatures = first.cpuFeatures
  let vectorUnit = first.rv64VectorUnit
  var vectorUnitUniform = true
  var asidBits = first.rv64ASIDBits <= 16 ? first.rv64ASIDBits : 0
  var pointerMask16 = first.rv64PointerMask16
  var sveLengthBits =
    ArmScalableVectorConfiguration.validVectorLengthBits(first.arm64SVEVectorLengthBits)
    ? first.arm64SVEVectorLengthBits : 0
  var smeLengthBits =
    ArmScalableVectorConfiguration.validVectorLengthBits(first.arm64SMEStreamingVectorLengthBits)
    ? first.arm64SMEStreamingVectorLengthBits : 0
  var index = 1
  while index < processors.count {
    let processor = processors[index]
    stageTwo = stageTwo && processor.stageTwo
    interruptController = interruptController && processor.interruptController
    architecturalTimer = architecturalTimer && processor.architecturalTimer
    nested = nested && processor.nested
    nestedArchitectureConsistent = nestedArchitectureConsistent
      && processor.nested == (processor.nestedArchitecture != nil)
    nestedArchitectureUniform = nestedArchitectureUniform
      && processor.nestedArchitecture == firstArchitecture
    confidential = confidential && processor.confidential
    isolation = isolation && processor.nestedConfidentialIsolation
    addressBits = processor.addressBits < addressBits ? processor.addressBits : addressBits
    cpuFeatures &= processor.cpuFeatures
    vectorUnitUniform = vectorUnitUniform && processor.rv64VectorUnit == vectorUnit
    let processorASIDBits = processor.rv64ASIDBits <= 16 ? processor.rv64ASIDBits : 0
    asidBits = processorASIDBits < asidBits ? processorASIDBits : asidBits
    pointerMask16 = pointerMask16 && processor.rv64PointerMask16
    let processorSVE =
      ArmScalableVectorConfiguration.validVectorLengthBits(processor.arm64SVEVectorLengthBits)
      ? processor.arm64SVEVectorLengthBits : 0
    let processorSME =
      ArmScalableVectorConfiguration.validVectorLengthBits(processor.arm64SMEStreamingVectorLengthBits)
      ? processor.arm64SMEStreamingVectorLengthBits : 0
    sveLengthBits = processorSVE < sveLengthBits ? processorSVE : sveLengthBits
    smeLengthBits = processorSME < smeLengthBits ? processorSME : smeLengthBits
    index += 1
  }
  let machineNestedArchitecture = nested && nestedArchitectureConsistent
    && nestedArchitectureUniform ? firstArchitecture : nil
  nested = machineNestedArchitecture != nil
  return GuestCapabilities(
    stageTwo: stageTwo, interruptController: interruptController,
    architecturalTimer: architecturalTimer, nested: nested, confidential: confidential,
    attestation: platformAttestation,
    nestedConfidential: isolation && nested && confidential,
    addressBits: addressBits, cpuFeatures: cpuFeatures,
    nestedArchitecture: machineNestedArchitecture,
    rv64VectorUnit: vectorUnitUniform ? vectorUnit : nil,
    rv64ASIDBits: asidBits, rv64PointerMask16: pointerMask16,
    arm64SVEVectorLengthBits: sveLengthBits,
    arm64SMEStreamingVectorLengthBits: smeLengthBits)
}
