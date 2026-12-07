/// CPUID and MSR evidence for AMD memory-encryption and confidential-guest
/// capabilities (Tarwin §5.1, §23.6). These values are discovery and exact
/// admission evidence only: memory-encryption key setup, RMP population,
/// guest launch, measurement and attestation remain hypervisor composition.
/// Intel TDX has no sound CPUID-only host-platform admission shortcut. The
/// separate Intel TME/TDX evidence surfaces decode firmware KeyID state and
/// the exact SEAMCALL interface, but usable host evidence still requires the
/// initialized TDX module's SEAM behavior and is deliberately not inferred
/// here or by those pre-module surfaces.

/// CPUID.8000001F:EAX feature bits for AMD memory encryption. The constants
/// are architecture bit numbers, not Tarwin admission decisions.
public enum X64AMDMemoryEncryptionFeature {
  public static let secureMemoryEncryption: UInt64 = 1 << 0
  public static let secureEncryptedVirtualization: UInt64 = 1 << 1
  public static let vmPageFlushMSR: UInt64 = 1 << 2
  public static let encryptedState: UInt64 = 1 << 3
  public static let secureNestedPaging: UInt64 = 1 << 4
  public static let secureTSC: UInt64 = 1 << 8
  public static let virtualTSCAux: UInt64 = 1 << 9
  public static let coherentEncryption: UInt64 = 1 << 10
  public static let debugSwap: UInt64 = 1 << 14
  public static let rmpRead: UInt64 = 1 << 21
  public static let segmentedRMP: UInt64 = 1 << 23
  public static let allowedSEVFeatures: UInt64 = 1 << 27
  public static let svsm: UInt64 = 1 << 28
  public static let hypervisorOwnedInUseWriteAllowed: UInt64 = 1 << 30
}

/// AMD MSRs involved in memory-encryption evidence. Reads of these MSRs are
/// machine facts; writing SYSCFG or RMP controls is a separate serialized
/// activation operation owned by composition.
public enum X64AMDMemoryEncryptionMSR {
  public static let sysConfig: UInt32 = 0xc001_0010
  public static let sevStatus: UInt32 = 0xc001_0131
  public static let rmpBase: UInt32 = 0xc001_0132
  public static let rmpEnd: UInt32 = 0xc001_0133
  public static let rmpConfig: UInt32 = 0xc001_0136
}

/// CPUID.8000001F evidence for one AMD CPU. `encryptionBitPosition` is the
/// page-table C-bit number in EBX[5:0]; `physicalAddressReduction` is the
/// EBX[11:6] reduction in system physical-address width when encryption is
/// enabled. They are machine facts even when no encryption feature is
/// admitted and must not be guessed from host width or page size.
public struct X64AMDMemoryEncryptionCPUID: Equatable, Sendable {
  public let secureMemoryEncryption: Bool
  public let secureEncryptedVirtualization: Bool
  public let vmPageFlushMSR: Bool
  public let encryptedState: Bool
  public let secureNestedPaging: Bool
  public let secureTSC: Bool
  public let virtualTSCAux: Bool
  public let coherentEncryption: Bool
  public let debugSwap: Bool
  public let rmpRead: Bool
  public let segmentedRMP: Bool
  public let allowedSEVFeatures: Bool
  public let svsm: Bool
  public let hypervisorOwnedInUseWriteAllowed: Bool
  public let encryptionBitPosition: UInt8
  public let physicalAddressReduction: UInt8

  @_semantics("tarwin.context.any")
  public init(eax: UInt64, ebx: UInt64) {
    secureMemoryEncryption = eax & X64AMDMemoryEncryptionFeature.secureMemoryEncryption != 0
    secureEncryptedVirtualization = eax & X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization != 0
    vmPageFlushMSR = eax & X64AMDMemoryEncryptionFeature.vmPageFlushMSR != 0
    encryptedState = eax & X64AMDMemoryEncryptionFeature.encryptedState != 0
    secureNestedPaging = eax & X64AMDMemoryEncryptionFeature.secureNestedPaging != 0
    secureTSC = eax & X64AMDMemoryEncryptionFeature.secureTSC != 0
    virtualTSCAux = eax & X64AMDMemoryEncryptionFeature.virtualTSCAux != 0
    coherentEncryption = eax & X64AMDMemoryEncryptionFeature.coherentEncryption != 0
    debugSwap = eax & X64AMDMemoryEncryptionFeature.debugSwap != 0
    rmpRead = eax & X64AMDMemoryEncryptionFeature.rmpRead != 0
    segmentedRMP = eax & X64AMDMemoryEncryptionFeature.segmentedRMP != 0
    allowedSEVFeatures = eax & X64AMDMemoryEncryptionFeature.allowedSEVFeatures != 0
    svsm = eax & X64AMDMemoryEncryptionFeature.svsm != 0
    hypervisorOwnedInUseWriteAllowed =
      eax & X64AMDMemoryEncryptionFeature.hypervisorOwnedInUseWriteAllowed != 0
    encryptionBitPosition = UInt8(ebx & 0x3f)
    physicalAddressReduction = UInt8((ebx >> 6) & 0x3f)
  }

  /// The single-bit page-table mask that marks memory encrypted. The CPUID
  /// field is exactly six bits, so the shift is always representable.
  @_semantics("tarwin.context.any")
  public var encryptionBitMask: UInt64 { UInt64(1) << encryptionBitPosition }

  /// The host physical width after applying this CPU's encryption reduction.
  /// The result is nil when the input width is outside Tarwin's supported x64
  /// width or the reduction would leave no representable architectural width;
  /// composition must not clamp or invent a width.
  @_semantics("tarwin.context.any")
  public func encryptedPhysicalAddressBits(hostAddressBits: UInt8) -> UInt8? {
    guard (32...52).contains(hostAddressBits), physicalAddressReduction < hostAddressBits
    else { return nil }
    let width = hostAddressBits - physicalAddressReduction
    return width >= 32 ? width : nil
  }
}

/// Read-only firmware/machine enablement state in MSR_AMD64_SEV
/// (0xC0010131). These bits are not counts of launched guests and are not
/// written by Tarwin admission; they are evidence that firmware has enabled
/// the corresponding architectural mode.
public struct X64AMDSEVStatus: Equatable, Sendable {
  public let secureEncryptedVirtualizationEnabled: Bool
  public let encryptedStateEnabled: Bool
  public let secureNestedPagingEnabled: Bool
  public let virtualizedTOM: Bool
  public let reflectVC: Bool
  public let restrictedInjection: Bool
  public let alternateInjection: Bool

  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    secureEncryptedVirtualizationEnabled = msr & 1 != 0
    encryptedStateEnabled = msr & (UInt64(1) << 1) != 0
    secureNestedPagingEnabled = msr & (UInt64(1) << 2) != 0
    virtualizedTOM = msr & (UInt64(1) << 3) != 0
    reflectVC = msr & (UInt64(1) << 4) != 0
    restrictedInjection = msr & (UInt64(1) << 5) != 0
    alternateInjection = msr & (UInt64(1) << 6) != 0
  }
}

/// The memory-encryption control bits of MSR_AMD64_SYSCFG. Tarwin exposes
/// them separately from read-only firmware status because publishing SNP or
/// VMPL controls is a serialized activation transition, not discovery.
public struct X64AMDSysConfigMemoryEncryption: Equatable, Sendable {
  public static let memoryEncryptionBit: UInt64 = 1 << 23
  public static let secureNestedPagingBit: UInt64 = 1 << 24
  public static let vmplBit: UInt64 = 1 << 25

  public let memoryEncryptionEnabled: Bool
  public let secureNestedPagingEnabled: Bool
  public let vmplEnabled: Bool

  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    memoryEncryptionEnabled = msr & Self.memoryEncryptionBit != 0
    secureNestedPagingEnabled = msr & Self.secureNestedPagingBit != 0
    vmplEnabled = msr & Self.vmplBit != 0
  }
}

/// Strongest exact AMD confidential-guest mode admitted by paired CPUID and
/// firmware-status evidence. This is host capability evidence only, not a
/// launched guest or attestation result.
public enum X64AMDConfidentialAdmission: UInt8, Equatable, Sendable {
  case unavailable = 0
  case secureEncryptedVirtualization = 1
  case encryptedState = 2
  case secureNestedPaging = 3
}

/// Paired AMD memory-encryption evidence for one CPU. CPUID, firmware status
/// and SYSCFG are kept together so a composition cannot combine a feature bit
/// from one processor with enablement evidence from another.
public struct X64AMDConfidentialEvidence: Equatable, Sendable {
  public let cpuid: X64AMDMemoryEncryptionCPUID
  public let firmwareStatus: X64AMDSEVStatus
  public let sysConfig: X64AMDSysConfigMemoryEncryption

  @_semantics("tarwin.context.any")
  public init(cpuidEAX: UInt64, cpuidEBX: UInt64, sevStatusMSR: UInt64, sysConfigMSR: UInt64) {
    cpuid = X64AMDMemoryEncryptionCPUID(eax: cpuidEAX, ebx: cpuidEBX)
    firmwareStatus = X64AMDSEVStatus(msr: sevStatusMSR)
    sysConfig = X64AMDSysConfigMemoryEncryption(msr: sysConfigMSR)
  }

  /// SEV is usable only when both CPU capability and firmware enablement are
  /// present. CPUID alone is not launch evidence; firmware status alone is
  /// not instruction/platform capability evidence.
  @_semantics("tarwin.context.any")
  public var secureEncryptedVirtualizationUsable: Bool {
    cpuid.secureEncryptedVirtualization && firmwareStatus.secureEncryptedVirtualizationEnabled
  }

  /// SEV-ES depends on the SEV machine mode as well as its own paired
  /// capability/status evidence.
  @_semantics("tarwin.context.any")
  public var encryptedStateUsable: Bool {
    secureEncryptedVirtualizationUsable && cpuid.encryptedState
      && firmwareStatus.encryptedStateEnabled
  }

  /// SEV-SNP depends on the complete SEV/SEV-ES chain. A malformed machine
  /// that enumerates or enables only the later bit is not partially admitted.
  @_semantics("tarwin.context.any")
  public var secureNestedPagingUsable: Bool {
    encryptedStateUsable && cpuid.secureNestedPaging
      && firmwareStatus.secureNestedPagingEnabled
  }

  /// Strongest confidential mode Tarwin composition may consider on this CPU.
  @_semantics("tarwin.context.any")
  public var strongestAdmission: X64AMDConfidentialAdmission {
    if secureNestedPagingUsable { return .secureNestedPaging }
    if encryptedStateUsable { return .encryptedState }
    if secureEncryptedVirtualizationUsable { return .secureEncryptedVirtualization }
    return .unavailable
  }

  /// RMPREAD is instruction evidence for SNP machine management, not generic
  /// CPU evidence: it is meaningful only when the complete SNP chain is
  /// usable.
  @_semantics("tarwin.context.any")
  public var rmpReadUsable: Bool { secureNestedPagingUsable && cpuid.rmpRead }

  /// Secure TSC evidence is tied to a usable SNP machine chain. It is not
  /// standalone timestamp-counter admission evidence.
  @_semantics("tarwin.context.any")
  public var secureTSCUsable: Bool { secureNestedPagingUsable && cpuid.secureTSC }

  /// SYSCFG's memory-encryption and SNP controls are both published. This is
  /// machine-control evidence, separate from firmware status; composition
  /// uses it to detect partial activation rather than treating either bit as
  /// confidential-guest availability by itself.
  @_semantics("tarwin.context.any")
  public var snpControlPublicationComplete: Bool {
    sysConfig.memoryEncryptionEnabled && sysConfig.secureNestedPagingEnabled
  }

  /// Intersect two CPUs for a machine-wide decision. Every architectural
  /// capability and enablement fact survives only when both sides have it.
  /// The C-bit position must be identical: no other bit number is the
  /// architectural encryption encoding on both CPUs. Reductions need only be
  /// intersected to the larger reduction because using fewer physical-address
  /// bits remains representable on both. A C-bit mismatch returns nil, exact
  /// evidence that there is no machine-wide confidential-memory encoding.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self? {
    guard cpuid.encryptionBitPosition == other.cpuid.encryptionBitPosition else { return nil }
    var eax: UInt64 = 0
    if cpuid.secureMemoryEncryption, other.cpuid.secureMemoryEncryption {
      eax |= X64AMDMemoryEncryptionFeature.secureMemoryEncryption
    }
    if cpuid.secureEncryptedVirtualization, other.cpuid.secureEncryptedVirtualization {
      eax |= X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization
    }
    if cpuid.vmPageFlushMSR, other.cpuid.vmPageFlushMSR {
      eax |= X64AMDMemoryEncryptionFeature.vmPageFlushMSR
    }
    if cpuid.encryptedState, other.cpuid.encryptedState {
      eax |= X64AMDMemoryEncryptionFeature.encryptedState
    }
    if cpuid.secureNestedPaging, other.cpuid.secureNestedPaging {
      eax |= X64AMDMemoryEncryptionFeature.secureNestedPaging
    }
    if cpuid.secureTSC, other.cpuid.secureTSC { eax |= X64AMDMemoryEncryptionFeature.secureTSC }
    if cpuid.virtualTSCAux, other.cpuid.virtualTSCAux {
      eax |= X64AMDMemoryEncryptionFeature.virtualTSCAux
    }
    if cpuid.coherentEncryption, other.cpuid.coherentEncryption {
      eax |= X64AMDMemoryEncryptionFeature.coherentEncryption
    }
    if cpuid.debugSwap, other.cpuid.debugSwap { eax |= X64AMDMemoryEncryptionFeature.debugSwap }
    if cpuid.rmpRead, other.cpuid.rmpRead { eax |= X64AMDMemoryEncryptionFeature.rmpRead }
    if cpuid.segmentedRMP, other.cpuid.segmentedRMP {
      eax |= X64AMDMemoryEncryptionFeature.segmentedRMP
    }
    if cpuid.allowedSEVFeatures, other.cpuid.allowedSEVFeatures {
      eax |= X64AMDMemoryEncryptionFeature.allowedSEVFeatures
    }
    if cpuid.svsm, other.cpuid.svsm { eax |= X64AMDMemoryEncryptionFeature.svsm }
    if cpuid.hypervisorOwnedInUseWriteAllowed, other.cpuid.hypervisorOwnedInUseWriteAllowed {
      eax |= X64AMDMemoryEncryptionFeature.hypervisorOwnedInUseWriteAllowed
    }

    let reduction = max(cpuid.physicalAddressReduction, other.cpuid.physicalAddressReduction)
    let ebx = UInt64(cpuid.encryptionBitPosition) | (UInt64(reduction) << 6)

    var status: UInt64 = 0
    if firmwareStatus.secureEncryptedVirtualizationEnabled,
      other.firmwareStatus.secureEncryptedVirtualizationEnabled { status |= 1 }
    if firmwareStatus.encryptedStateEnabled, other.firmwareStatus.encryptedStateEnabled {
      status |= UInt64(1) << 1
    }
    if firmwareStatus.secureNestedPagingEnabled, other.firmwareStatus.secureNestedPagingEnabled {
      status |= UInt64(1) << 2
    }
    if firmwareStatus.virtualizedTOM, other.firmwareStatus.virtualizedTOM {
      status |= UInt64(1) << 3
    }
    if firmwareStatus.reflectVC, other.firmwareStatus.reflectVC { status |= UInt64(1) << 4 }
    if firmwareStatus.restrictedInjection, other.firmwareStatus.restrictedInjection {
      status |= UInt64(1) << 5
    }
    if firmwareStatus.alternateInjection, other.firmwareStatus.alternateInjection {
      status |= UInt64(1) << 6
    }

    var config: UInt64 = 0
    if sysConfig.memoryEncryptionEnabled, other.sysConfig.memoryEncryptionEnabled {
      config |= X64AMDSysConfigMemoryEncryption.memoryEncryptionBit
    }
    if sysConfig.secureNestedPagingEnabled, other.sysConfig.secureNestedPagingEnabled {
      config |= X64AMDSysConfigMemoryEncryption.secureNestedPagingBit
    }
    if sysConfig.vmplEnabled, other.sysConfig.vmplEnabled {
      config |= X64AMDSysConfigMemoryEncryption.vmplBit
    }
    return Self(cpuidEAX: eax, cpuidEBX: ebx, sevStatusMSR: status, sysConfigMSR: config)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the calling AMD CPU's memory-encryption CPUID leaf. This helper is
  /// deliberately limited to CPUID because CPUID is safe discovery on every
  /// x64 CPU. The SYSCFG and SEV-status MSRs are not read speculatively here:
  /// their architectural existence depends on the machine mode, and an
  /// unconditional read can fault before discovery has proven it valid.
  /// Firmware/MSR capture therefore remains the fault-aware composition
  /// boundary that pairs those rows with this CPU's CPUID evidence.
  ///
  /// Nil means the CPU vendor leaf is unreadable, the vendor is not AMD or
  /// the extended leaf does not exist. It never invents a zero leaf: a CPU
  /// too old to enumerate memory encryption has no architectural geometry to
  /// intersect. Values are copied out of one local row before reuse; no
  /// machine state is written.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; every x64ReadCPUID call writes exactly those four aligned words,
  // values are copied before the row is reused, and no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadAMDMemoryEncryptionCPUID() -> X64AMDMemoryEncryptionCPUID? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words) else { return nil }
      let vendorEBX = unsafe words[1]
      let vendorECX = unsafe words[2]
      let vendorEDX = unsafe words[3]
      guard (vendorEBX, vendorEDX, vendorECX) == (0x6874_7541, 0x6974_6e65, 0x444d_4163)
      else { return nil }

      guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: words) else { return nil }
      let maximumExtendedLeaf = unsafe words[0]
      guard maximumExtendedLeaf >= 0x8000_001f,
        unsafe x64ReadCPUID(leaf: 0x8000_001f, subleaf: 0, into: words)
      else { return nil }
      return X64AMDMemoryEncryptionCPUID(
        eax: UInt64(unsafe words[0]), ebx: UInt64(unsafe words[1]))
    }
  }
#endif

/// Cross-CPU admission evidence for AMD memory encryption and confidential
/// guests. Tarwin may expose a machine-wide confidential-computing mechanism
/// only when every online CPU has the same architectural encoding and the
/// required capability/enablement chain. The enumerator owns CPU identity,
/// duplicate exclusion and the decision to bring a deficient processor
/// online; this fixed-storage accumulator owns the exact intersection.
///
/// An empty machine has no evidence. Insertion overflow or incompatible
/// encryption-bit positions poison the set rather than letting one uncounted
/// or heterogeneously encoded CPU share in a machine-wide admission. The
/// accumulator performs no allocation and no machine access, so it is usable
/// in the serialized processor-admission window and in later exact evidence
/// queries without scanning CPU or guest history.
public struct X64AMDConfidentialEvidenceSet: Sendable {
  /// Number of distinct-CPU evidence values accepted into the common
  /// intersection before any terminal poisoning. The saturating `UInt32`
  /// domain makes an unrepresentable further insertion overflow evidence,
  /// never a silent machine-wide omission.
  public private(set) var cpuCount: UInt32 = 0
  private var valid = true
  private var common: X64AMDConfidentialEvidence?

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into machine-wide evidence. Every insertion is
  /// treated as one distinct CPU; identity and duplicate exclusion belong to
  /// the enumerator because this value cannot know which CPU supplied the
  /// evidence. A CPU whose encryption C-bit position differs from the common
  /// position ends machine-wide evidence: the page-table encryption encoding
  /// is not representable uniformly across that machine.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: X64AMDConfidentialEvidence) {
    guard valid, cpuCount != UInt32.max else {
      valid = false
      common = nil
      return
    }
    if let existing = common {
      guard let intersection = existing.intersected(with: cpu) else {
        valid = false
        common = nil
        return
      }
      common = intersection
    } else {
      common = cpu
    }
    cpuCount += 1
  }

  /// The exact evidence every inserted CPU agrees on, or nil for an empty
  /// or poisoned machine. This is hardware and firmware evidence only:
  /// activation serialization, RMP population, ASID policy, launch,
  /// measurement and attestation remain composition obligations.
  @_semantics("tarwin.context.any")
  public var machineWideEvidence: X64AMDConfidentialEvidence? {
    guard valid, cpuCount != 0 else { return nil }
    return common
  }

  /// The strongest confidential-guest mode uniformly admitted across the
  /// machine. `.unavailable` is the answer both for a machine with no common
  /// mode and for absent or poisoned evidence, so callers cannot confuse the
  /// absence of a feature with a partially usable heterogeneous machine.
  @_semantics("tarwin.context.any")
  public var strongestAdmissionOnEveryCPU: X64AMDConfidentialAdmission {
    machineWideEvidence?.strongestAdmission ?? .unavailable
  }

  /// Whether RMPREAD is uniformly usable with the complete machine-wide SNP
  /// chain. This is never standalone instruction evidence.
  @_semantics("tarwin.context.any")
  public var rmpReadUsableOnEveryCPU: Bool {
    machineWideEvidence?.rmpReadUsable ?? false
  }

  /// Whether Secure TSC evidence is uniformly usable with the complete
  /// machine-wide SNP chain. Frequency, synchronization and guest-time
  /// composition remain separate proofs.
  @_semantics("tarwin.context.any")
  public var secureTSCUsableOnEveryCPU: Bool {
    machineWideEvidence?.secureTSCUsable ?? false
  }

  /// Whether both machine-encryption and SNP control publication bits are
  /// set uniformly. Firmware admission and Tarwin control publication are
  /// deliberately separate facts and are not collapsed here.
  @_semantics("tarwin.context.any")
  public var snpControlPublicationCompleteOnEveryCPU: Bool {
    machineWideEvidence?.snpControlPublicationComplete ?? false
  }

  /// The physical width representable on every inserted CPU after memory
  /// encryption's reduction. Nil means the input width is outside Tarwin's
  /// supported x64 width, the common reduction leaves no representable
  /// architectural width, or the machine has no valid common evidence.
  @_semantics("tarwin.context.any")
  public func encryptedPhysicalAddressBitsOnEveryCPU(hostAddressBits: UInt8) -> UInt8? {
    machineWideEvidence?.cpuid.encryptedPhysicalAddressBits(hostAddressBits: hostAddressBits)
  }
}
