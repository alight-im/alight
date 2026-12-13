// Raw page-table-entry validation for the gated writer (Tarwin.md section
// 25.2.1). The gated writer "validates every write against the invariants of
// the data it protects": for page tables that means the 64-bit word about to
// be stored, not a caller's description of it. This file decodes the exact
// hardware encoding of one entry on each kernel architecture, and decides
// the write from the decoded hardware meaning plus the protected role of the
// physical memory the entry names. A caller therefore cannot describe a
// mapping as read-only data and store a writable, executable word.
//
// Decoding is fail-closed: an encoding the architecture reserves, or one
// this kernel never produces, is refused rather than interpreted. Formats
// and optional architectural encodings are admitted only when the caller
// supplies exact machine-wide evidence for them.

/// Which half of the address space the table being edited translates.
public enum PageTableSpace: Equatable, Sendable {
  /// The lower half: a process's own address space.
  case user
  /// The upper half: the kernel's address space, shared by every process.
  case kernel
}

/// Which vendor encoding `X64PageTableAddressing.encryptionMetadataMask`
/// carries. The mask shape alone is not sufficient evidence: a one-bit Intel
/// KeyID field and AMD's one C-bit have different ownership meanings.
public enum X64MemoryEncryptionEncodingKind: Equatable, Sendable {
  case none
  case amd
  case intel
}

/// The exact encryption domain of protected kernel memory, exposed by the
/// protected-memory port's writable alias. This is composition ownership
/// evidence, not a preference: on an encrypted machine the unencrypted alias
/// and an encrypted alias are different memory contexts, and on Intel every
/// nonzero KeyID is a different context. User memory objects and guests can
/// have independent domains; this evidence belongs only to protected kernel
/// memory and therefore to every leaf or branch that names it.
public enum X64ProtectedMemoryEncryptionEvidence: Equatable, Sendable {
  /// Protected memory uses the architectural unencrypted alias.
  case unencrypted
  /// Protected memory uses AMD's encrypted memory alias (C-bit set) under
  /// the exact geometry carried by the format's addressing evidence.
  case amdEncrypted
  /// Protected memory uses exactly this Intel KeyID under the
  /// activated KeyID geometry carried by the format's addressing evidence.
  /// KeyID zero is the architectural unencrypted alias and remains useful as
  /// exact evidence on a machine whose KeyID reduction still narrows the data
  /// physical-address width.
  case intelKeyID(UInt32)
}

/// x64 physical-address geometry for page-table entries.
///
/// Tarwin's x64 constructors support host widths from 32 through 52 bits.
/// Memory encryption can reduce the width available to a data physical
/// address and use high field bits as encryption metadata: one architectural
/// C-bit in AMD's form, or contiguous KeyID bits beginning exactly at the
/// reduced data width in Intel's form. These facts are machine evidence:
/// without them a validator cannot know whether a high address bit is a
/// representable data bit, encryption metadata or reserved corruption. The
/// reduced data width is used for the target-role lookup; encryption metadata
/// is not part of the physical frame number.
public struct X64PageTableAddressing: Equatable, Sendable {
  /// The host physical width before encryption's reduction.
  public let hostAddressBits: UInt8
  /// The width available to data physical addresses. This equals
  /// `hostAddressBits` when memory encryption is absent.
  public let dataAddressBits: UInt8
  /// Encryption-metadata bits admitted inside the physical-address field.
  /// AMD geometry has exactly one bit here; Intel geometry has the contiguous
  /// activated KeyID field; zero means no encryption encoding.
  public let encryptionMetadataMask: UInt64
  /// The vendor encoding that gave `encryptionMetadataMask` its meaning.
  public let encryptionEncodingKind: X64MemoryEncryptionEncodingKind

  private init(
    uncheckedHostAddressBits hostAddressBits: UInt8, dataAddressBits: UInt8,
    encryptionMetadataMask: UInt64, encryptionEncodingKind: X64MemoryEncryptionEncodingKind
  ) {
    self.hostAddressBits = hostAddressBits
    self.dataAddressBits = dataAddressBits
    self.encryptionMetadataMask = encryptionMetadataMask
    self.encryptionEncodingKind = encryptionEncodingKind
  }

  /// The narrowest unencrypted profile. With no machine width evidence this
  /// is the fail-closed geometry: addresses at or above 4 GiB are refused
  /// rather than assumed representable.
  public static let minimumUnencrypted = Self(
    uncheckedHostAddressBits: 32, dataAddressBits: 32, encryptionMetadataMask: 0,
    encryptionEncodingKind: .none)

  /// The architectural maximum unencrypted width. This constant only names a
  /// geometry; it is valid evidence only when the machine really has a
  /// 52-bit unencrypted physical-address implementation.
  public static let architecturalMaximumUnencrypted = Self(
    uncheckedHostAddressBits: 52, dataAddressBits: 52, encryptionMetadataMask: 0,
    encryptionEncodingKind: .none)

  /// Unencrypted x64 physical addressing of exactly `hostAddressBits` bits.
  public init?(hostAddressBits: UInt8) {
    guard hostAddressBits >= 32, hostAddressBits <= 52 else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = hostAddressBits
    encryptionMetadataMask = 0
    encryptionEncodingKind = .none
  }

  /// AMD encrypted x64 physical addressing. The geometry is exact CPUID
  /// evidence: the encryption bit must be inside the host width, inside the
  /// architected descriptor address field, and outside the reduced
  /// data-address width. Anything looser would make a data bit
  /// indistinguishable from the encryption control or treat a reserved bit as
  /// address space.
  public init?(
    hostAddressBits: UInt8, amdEncryptedDataAddressBits: UInt8, amdEncryptionBitPosition: UInt8
  ) {
    guard hostAddressBits >= 32, hostAddressBits <= 52,
      amdEncryptedDataAddressBits >= 32, amdEncryptedDataAddressBits <= 52,
      amdEncryptionBitPosition >= 12, amdEncryptionBitPosition < 52,
      amdEncryptionBitPosition < hostAddressBits,
      amdEncryptionBitPosition >= amdEncryptedDataAddressBits
    else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = amdEncryptedDataAddressBits
    encryptionMetadataMask = UInt64(1) << UInt64(amdEncryptionBitPosition)
    encryptionEncodingKind = .amd
  }

  /// Intel encrypted x64 physical addressing with `keyIDBits` activated high
  /// KeyID bits. KeyID bits begin exactly at the reduced data width and occupy
  /// contiguous bits through the top of the host width. A zero width is exact
  /// no-encryption geometry, matching the architecture surface; a nonzero
  /// width must leave at least a 32-bit data-address space.
  public init?(hostAddressBits: UInt8, intelKeyIDBits: UInt8) {
    guard hostAddressBits >= 32, hostAddressBits <= 52,
      intelKeyIDBits <= 15, intelKeyIDBits < hostAddressBits
    else { return nil }
    let dataBits = hostAddressBits - intelKeyIDBits
    guard dataBits >= 32 else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = dataBits
    encryptionMetadataMask = intelKeyIDBits == 0
      ? 0
      : ((UInt64(1) << UInt64(intelKeyIDBits)) - 1) << UInt64(dataBits)
    encryptionEncodingKind = .intel
  }
}

/// aarch64 physical-output geometry for stage-one page-table entries.
///
/// The 48-bit and 52-bit descriptor formats are containers for up to 48 or
/// 52 output bits, but a machine may implement less physical-address space.
/// Bits above the implemented width are reserved rather than spare address
/// space. The width is composition-proved machine evidence: it is normally
/// the narrowest implemented PARange width of the machine's cores, may be
/// narrower as a deliberate fail-closed physical-memory profile, and must
/// never be wider than the implementation. Tarwin's aarch64 machine profile
/// admits exactly the PARange widths its translation-control constructor can
/// program.
public struct Aarch64PageTableAddressing: Equatable, Sendable {
  /// Proved physical-output bits, machine-wide. The admitted values are the
  /// PARange encodings Tarwin programs: 32, 36, 40, 42, 44, 48 and 52 bits.
  public let physicalAddressBits: UInt8

  private init(uncheckedPhysicalAddressBits physicalAddressBits: UInt8) {
    self.physicalAddressBits = physicalAddressBits
  }

  /// The narrowest profile. With no machine width evidence this is the
  /// fail-closed geometry: translations at or above 4 GiB are refused rather
  /// than assumed representable.
  public static let minimum = Self(uncheckedPhysicalAddressBits: 32)

  /// The architectural maximum output width of the 52-bit descriptor format.
  /// This constant only names a geometry; it is valid evidence only when the
  /// machine really implements all 52 physical-output bits.
  public static let architecturalMaximum = Self(uncheckedPhysicalAddressBits: 52)

  /// Exact machine evidence for an admitted aarch64 physical-output width.
  /// Nil unless the width is one of the PARange values Tarwin's EL2
  /// translation-control construction can encode exactly.
  public init?(physicalAddressBits: UInt8) {
    switch physicalAddressBits {
    case 32, 36, 40, 42, 44, 48, 52:
      self.physicalAddressBits = physicalAddressBits
    default:
      return nil
    }
  }

  /// Whether the whole physically contiguous extent is inside the evidenced
  /// output space. A naturally aligned block may not cross the top of the
  /// admitted width: missing upper output bits are reserved, and even
  /// representable bits outside a deliberately narrower composition profile
  /// are not memory the owner described.
  func extentRepresentable(physicalAddress: UInt64, byteCount: UInt64) -> Bool {
    let limit = UInt64(1) << UInt64(physicalAddressBits)
    return byteCount != 0 && physicalAddress < limit
      && byteCount <= limit - physicalAddress
  }
}

/// rv64 physical-address geometry for page-table entries.
///
/// Sv48 and Sv57 use the same architectural 44-bit PPN field, but a hart may
/// implement fewer than the field's 56 bits of physical address space. Bits
/// above the implemented width are reserved rather than spare address space.
/// The width is composition-proved machine evidence: it is normally the
/// narrowest implemented width of the machine's harts, may be narrower as a
/// deliberate fail-closed physical-memory profile, and must never be wider
/// than the implementation. Without that evidence validation cannot
/// distinguish a representable high frame from a word whose upper PPN bits
/// the walker will fault on or interpret as malformed state.
public struct Rv64PageTableAddressing: Equatable, Sendable {
  /// Proved physical-address bits, machine-wide. Heterogeneous harts use the
  /// narrowest implemented width rather than the widest discovered anywhere,
  /// and a composition may deliberately admit a narrower memory profile.
  /// Tarwin's rv64 machine profile admits widths from 32 through the
  /// architectural 56-bit PPN range.
  public let physicalAddressBits: UInt8

  private init(uncheckedPhysicalAddressBits physicalAddressBits: UInt8) {
    self.physicalAddressBits = physicalAddressBits
  }

  /// The narrowest profile. With no machine width evidence this is the
  /// fail-closed geometry: translations at or above 4 GiB are refused rather
  /// than assumed representable.
  public static let minimum = Self(uncheckedPhysicalAddressBits: 32)

  /// The architectural maximum width of the Sv48/Sv57 PPN field. This
  /// constant only names a geometry; it is valid evidence only when the
  /// machine really implements all 56 physical-address bits.
  public static let architecturalMaximum = Self(uncheckedPhysicalAddressBits: 56)

  /// Exact machine evidence for an admitted rv64 physical-address width.
  public init?(physicalAddressBits: UInt8) {
    guard physicalAddressBits >= 32, physicalAddressBits <= 56 else { return nil }
    self.physicalAddressBits = physicalAddressBits
  }

  /// Whether the whole physically contiguous extent is inside the evidenced
  /// address space. A naturally aligned large or NAPOT leaf may not cross the
  /// top of the admitted width: missing upper PPN bits are reserved, and even
  /// representable bits outside a deliberately narrower composition profile
  /// are not memory the owner described.
  func extentRepresentable(physicalAddress: UInt64, byteCount: UInt64) -> Bool {
    let limit = UInt64(1) << UInt64(physicalAddressBits)
    return byteCount != 0 && physicalAddress < limit
      && byteCount <= limit - physicalAddress
  }
}

/// The active translation format for whose entries a write is being checked.
///
/// The format is machine evidence, not a caller preference. A table built for
/// one format is not a table of another: aarch64's 52-bit FEAT_LPA2 format
/// moves output-address and shareability bits, x64 LA57 changes the number of
/// walk levels, and rv64 Sv57 adds one walk level. Optional encodings are
/// likewise evidence: x64 1 GiB leaves exist only where the processor has
/// them, aarch64 leaf bits [62:60] are a POIndex only with FEAT_S1POE,
/// aarch64 guarded-control-stack permission indices exist only with
/// machine-wide FEAT_GCS evidence, and rv64 PTE bits 60:59 are
/// nonzero-reserved unless the machine has Svrsw60t59b.
///
/// The constructors fix every fact for their architecture. Callers that do
/// not pass a format receive the unconditional base profile: aarch64 48-bit
/// descriptors with direct permissions, no guarded-control-stack mechanism
/// and only 32-bit physical output addressing, x64 four-level paging without
/// 1 GiB leaves and with only 32-bit unencrypted physical addressing, and
/// Sv48 without extended software bits and with only 32-bit physical
/// addressing.
/// Omitting evidence therefore fails closed for a format or feature that has
/// not been proved, never open.
public struct ProtectedPageTableFormat: Equatable, Sendable {
  public let architecture: CpuArchitecture
  let aarch64LPA2: Bool
  let aarch64PermissionIndirection: Bool
  let aarch64KernelPermissionOverlay: Bool
  let aarch64UserPermissionOverlay: Bool
  let aarch64TableAccessFlag: Bool
  let aarch64TaggedMemory: Bool
  let aarch64DirtyTracking: Bool
  let aarch64GuardedControlStack: Bool
  let aarch64ProtectedOverlayIndex: UInt8
  let aarch64Addressing: Aarch64PageTableAddressing
  let x64LA57: Bool
  let x64Page1GiB: Bool
  let x64Addressing: X64PageTableAddressing
  let x64ProtectedMemoryEncryption: X64ProtectedMemoryEncryptionEvidence
  let x64UserProtectionKeys: Bool
  let x64SupervisorProtectionKeys: Bool
  let x64ProtectedSupervisorKey: UInt8
  let x64DirtyTracking: Bool
  let rv64Sv57: Bool
  let rv64ExtendedSoftwareBits: Bool
  let rv64DirtyTracking: Bool
  let rv64Addressing: Rv64PageTableAddressing

  private init(
    architecture: CpuArchitecture, aarch64LPA2: Bool = false,
    aarch64PermissionIndirection: Bool = false,
    aarch64KernelPermissionOverlay: Bool = false,
    aarch64UserPermissionOverlay: Bool = false,
    aarch64TableAccessFlag: Bool = false, aarch64TaggedMemory: Bool = false,
    aarch64DirtyTracking: Bool = false,
    aarch64GuardedControlStack: Bool = false,
    aarch64ProtectedOverlayIndex: UInt8 = 0,
    aarch64Addressing: Aarch64PageTableAddressing = .minimum,
    x64LA57: Bool = false, x64Page1GiB: Bool = false,
    x64Addressing: X64PageTableAddressing = .minimumUnencrypted,
    x64ProtectedMemoryEncryption: X64ProtectedMemoryEncryptionEvidence = .unencrypted,
    x64UserProtectionKeys: Bool = false, x64SupervisorProtectionKeys: Bool = false,
    x64ProtectedSupervisorKey: UInt8 = 0, x64DirtyTracking: Bool = false,
    rv64Sv57: Bool = false, rv64ExtendedSoftwareBits: Bool = false,
    rv64DirtyTracking: Bool = false,
    rv64Addressing: Rv64PageTableAddressing = .minimum
  ) {
    self.architecture = architecture
    self.aarch64LPA2 = aarch64LPA2
    self.aarch64PermissionIndirection = aarch64PermissionIndirection
    self.aarch64KernelPermissionOverlay = aarch64KernelPermissionOverlay
    self.aarch64UserPermissionOverlay = aarch64UserPermissionOverlay
    self.aarch64TableAccessFlag = aarch64TableAccessFlag
    self.aarch64TaggedMemory = aarch64TaggedMemory
    self.aarch64DirtyTracking = aarch64DirtyTracking
    self.aarch64GuardedControlStack = aarch64GuardedControlStack
    self.aarch64ProtectedOverlayIndex = aarch64ProtectedOverlayIndex
    self.aarch64Addressing = aarch64Addressing
    self.x64LA57 = x64LA57
    self.x64Page1GiB = x64Page1GiB
    self.x64Addressing = x64Addressing
    self.x64ProtectedMemoryEncryption = x64ProtectedMemoryEncryption
    self.x64UserProtectionKeys = x64UserProtectionKeys
    self.x64SupervisorProtectionKeys = x64SupervisorProtectionKeys
    self.x64ProtectedSupervisorKey = x64ProtectedSupervisorKey
    self.x64DirtyTracking = x64DirtyTracking
    self.rv64Sv57 = rv64Sv57
    self.rv64ExtendedSoftwareBits = rv64ExtendedSoftwareBits
    self.rv64DirtyTracking = rv64DirtyTracking
    self.rv64Addressing = rv64Addressing
  }

  /// AArch64 stage-one 16 KiB-granule descriptors. `lpa2` is exact
  /// machine-wide evidence for FEAT_LPA2 and the TCR_ELx.DS regime, not merely
  /// a request for wider addresses. `permissionIndirection` is exact evidence
  /// that both roots use Tarwin's fixed guarded permission-indirection layout;
  /// without it the descriptor permission bits have their direct meanings.
  /// `kernelPermissionOverlay` and `userPermissionOverlay` are machine-wide
  /// FEAT_S1POE evidence plus exact evidence that TCR2_EL2.POE or E0POE
  /// respectively is enabled for the half being edited. Without the half's
  /// evidence leaf bits [62:60] remain reserved there. `hardwareTableAccessFlag`
  /// is machine-wide FEAT_HAFT evidence for the table-descriptor aging bit;
  /// without it a set bit remains reserved. `taggedMemory` is machine-wide
  /// FEAT_MTE2 evidence plus exact evidence that MAIR index 4 is programmed
  /// as tagged normal write-back memory in the active translation regime;
  /// without it that memory-type selector is not a Tarwin encoding.
  /// `dirtyTracking` is exact composition evidence that the memory manager
  /// uses the direct layout's DBM user dirty-tracking lifecycle; without it
  /// a set DBM bit is foreign state rather than a harmless stronger marker.
  /// With it every writable memory-object user leaf outside the device cache
  /// policy carries DBM; guest RAM and device-policy memory remain outside
  /// that lifecycle. Under permission indirection DBM is part of the
  /// architectural permission index instead, so this evidence applies only to
  /// the direct layout. `guardedControlStack` is machine-wide FEAT_GCS
  /// evidence; Tarwin activates that mechanism exactly when the machine has
  /// it. Without the evidence the permission-indirection user and kernel
  /// control-flow indices are foreign encodings, because no Tarwin
  /// constructor publishes mutable return state the machine cannot enforce.
  /// `protectedOverlayIndex` is exact composition evidence for the nonzero
  /// kernel-half POIndex whose closed/open write state protects protected
  /// records and page-table memory. Zero is ordinary memory's index, not a
  /// protected key; leaving it zero therefore gives no nonzero kernel index
  /// ownership evidence even when the overlay mechanism itself is enabled.
  /// `addressing` is exact machine-wide evidence for the admitted physical
  /// output width; its conservative default is the 32-bit minimum rather
  /// than the descriptor format's full container width.
  public static func aarch64(
    lpa2: Bool, permissionIndirection: Bool, hardwareTableAccessFlag: Bool = false,
    kernelPermissionOverlay: Bool = false, userPermissionOverlay: Bool = false,
    taggedMemory: Bool = false, dirtyTracking: Bool = false,
    guardedControlStack: Bool = false,
    protectedOverlayIndex: UInt8 = 0,
    addressing: Aarch64PageTableAddressing = .minimum
  ) -> Self {
    Self(
      architecture: .aarch64, aarch64LPA2: lpa2,
      aarch64PermissionIndirection: permissionIndirection,
      aarch64KernelPermissionOverlay: kernelPermissionOverlay,
      aarch64UserPermissionOverlay: userPermissionOverlay,
      aarch64TableAccessFlag: hardwareTableAccessFlag,
      aarch64TaggedMemory: taggedMemory,
      aarch64DirtyTracking: dirtyTracking,
      aarch64GuardedControlStack: guardedControlStack,
      aarch64ProtectedOverlayIndex: protectedOverlayIndex,
      aarch64Addressing: addressing)
  }

  /// x64 paging. `la57` is exact machine-wide evidence for the active
  /// five-level regime; `page1GiB` is exact processor evidence for 1 GiB
  /// leaves. `addressing` is exact host-width and memory-encryption geometry;
  /// its conservative default is 32-bit unencrypted addressing rather than an
  /// assumption that every architected address bit exists on this machine.
  /// The protection-key booleans are exact machine-wide PKU/PKS admission
  /// evidence; a nonzero key of the corresponding privilege class is reserved
  /// without it. `protectedSupervisorKey` is exact composition evidence for
  /// the nonzero supervisor key whose closed/open write state protects
  /// protected records and page-table memory. Key zero is ordinary kernel
  /// memory's unrestricted key, never protected ownership evidence.
  /// `dirtyTracking` is exact composition evidence that the memory manager
  /// uses bit 11 as its ordinary-user-data dirty-tracking ownership marker;
  /// without it the bit is foreign state rather than a harmless annotation.
  /// With it every writable memory-object user leaf outside the device cache
  /// policy carries the marker; guest RAM and device-policy memory remain
  /// outside that lifecycle. x64's uncached and device policies share the UC
  /// encoding, so that one leaf memory type cannot positively separate them.
  /// `protectedMemoryEncryption` is exact composition evidence for the
  /// encryption domain of protected records and page-table memory, exposed by
  /// the protected-memory port's writable alias. It is deliberately scoped to
  /// that protected memory: user objects, guests and device-shared memory have
  /// independent encryption ownership. Its conservative default is the
  /// unencrypted context, so encrypted protected memory fails closed until its
  /// exact AMD or Intel ownership evidence is supplied.
  public static func x64(
    la57: Bool, page1GiB: Bool,
    addressing: X64PageTableAddressing = .minimumUnencrypted,
    protectedMemoryEncryption: X64ProtectedMemoryEncryptionEvidence = .unencrypted,
    userProtectionKeys: Bool = false, supervisorProtectionKeys: Bool = false,
    protectedSupervisorKey: UInt8 = 0, dirtyTracking: Bool = false
  ) -> Self {
    Self(
      architecture: .x64, x64LA57: la57, x64Page1GiB: page1GiB,
      x64Addressing: addressing, x64ProtectedMemoryEncryption: protectedMemoryEncryption,
      x64UserProtectionKeys: userProtectionKeys,
      x64SupervisorProtectionKeys: supervisorProtectionKeys,
      x64ProtectedSupervisorKey: protectedSupervisorKey,
      x64DirtyTracking: dirtyTracking)
  }

  /// RISC-V first-stage paging. `sv57` is exact evidence that the active SATP
  /// mode is Sv57 rather than Sv48. `extendedSoftwareBits` is machine-wide
  /// Svrsw60t59b evidence; without it PTE bits 60:59 remain nonzero-reserved.
  /// `dirtyTracking` is exact composition evidence that the memory manager
  /// uses the low reserved-for-software bit as its ordinary-user-data
  /// dirty-tracking ownership marker; without it the bit is foreign state
  /// rather than a harmless annotation. With it every writable memory-object
  /// user leaf outside the device cache policy carries the marker; guest RAM
  /// and device-policy memory remain outside that lifecycle. `addressing` is
  /// exact machine-wide evidence for the admitted physical-address width; its
  /// conservative default is the 32-bit minimum rather than the architectural
  /// PPN field's full 56-bit span. Svpbmt, Svnapot and Zicfiss are mandatory
  /// Tarwin rv64 features and are therefore part of both profiles rather than
  /// optional inputs.
  public static func rv64(
    sv57: Bool, extendedSoftwareBits: Bool, dirtyTracking: Bool = false,
    addressing: Rv64PageTableAddressing = .minimum
  ) -> Self {
    Self(
      architecture: .rv64, rv64Sv57: sv57,
      rv64ExtendedSoftwareBits: extendedSoftwareBits,
      rv64DirtyTracking: dirtyTracking, rv64Addressing: addressing)
  }

  /// The unconditional fail-closed profile used when no machine format
  /// evidence is supplied for an architecture.
  public static func base(for architecture: CpuArchitecture) -> Self {
    switch architecture {
    case .aarch64: return .aarch64(lpa2: false, permissionIndirection: false)
    case .x64: return .x64(la57: false, page1GiB: false)
    case .rv64: return .rv64(sv57: false, extendedSoftwareBits: false)
    }
  }

  func matches(_ architecture: CpuArchitecture) -> Bool {
    self.architecture == architecture
  }

  /// Whether the format's optional control-flow-machine evidence is exactly
  /// the machine-wide processor evidence. Only aarch64 carries such an
  /// optional translation input: FEAT_GCS is machine-wide exactly when every
  /// core has it, and Tarwin activates the mechanism exactly on that machine.
  /// x64 CET and rv64 Zicfiss are mandatory admission features, so those
  /// formats have no independent optional input to compare and the relation
  /// is vacuously true.
  public func guardedControlStackEvidenceMatches(
    machineWideFeatures: CpuFeatures
  ) -> Bool {
    guard architecture == .aarch64 else { return true }
    return aarch64GuardedControlStack == machineWideFeatures.contains(.gcs)
  }
}

/// The hardware meaning of one leaf entry. Permissions are those the entry
/// itself grants; enclosing table entries can only restrict them, so a
/// decision made from the leaf alone is sound for every table path.
public struct PageTableLeaf: Equatable, Sendable {
  public let physicalAddress: UInt64
  public let byteCount: UInt64
  /// Some mode can store through this mapping. This includes the special
  /// control-flow stores a shadow-stack encoding permits; such memory must
  /// still never be backed by immutable code, even though ordinary stores
  /// cannot use the mapping.
  public let writable: Bool
  /// The write authority is the architecture's control-flow-only store
  /// rather than an ordinary data store: aarch64 GCS permissions, x64 CET's
  /// W-clear/D-set leaf, or rv64 Zicfiss W-without-R. Such a leaf is not a
  /// writable spelling of ordinary memory even though `writable` counts its
  /// mutation authority for backing-page policy.
  public let controlFlowWritable: Bool
  /// User mode has translated data access through this mapping. Architectures
  /// with a write-only shadow-stack encoding can make that access control-flow
  /// stores rather than ordinary loads and stores.
  public let userAccessible: Bool
  /// User mode can execute from this mapping.
  public let userExecutable: Bool
  /// Kernel mode can execute from this mapping.
  public let kernelExecutable: Bool
  /// The leaf uses the machine's encrypted-memory alias or encryption control.
  /// This is encoding evidence only; which roles may use that form remains a
  /// policy decision of `pageTableEntryWriteAllowed`.
  public let memoryEncrypted: Bool
  /// The architecture's exact memory-attribute selector in the leaf: the
  /// MAIR AttrIndx on aarch64, PAT index on x64 and Svpbmt value on rv64.
  /// It is the selector hardware uses, not a caller's cache-policy claim;
  /// whether one selector names device, cacheable, write-combining or tagged
  /// memory is fixed by the architecture profile documented in the decoder.
  public let memoryAttribute: UInt8
  /// The translation is global rather than tagged by the machine's
  /// address-space identifier. On aarch64 this is the inverse of the leaf's
  /// nG bit; on x64 and rv64 it is the architectural G bit. Global user
  /// translations are never valid because they can outlive the root whose
  /// address space authorized them.
  public let global: Bool
  /// The leaf carries the architecture's branch-target guard for executable
  /// memory. Only aarch64 has such a leaf bit in Tarwin's machine profile;
  /// x64 and rv64 report false because their control-flow mechanisms do not
  /// use a translation-entry landing-pad guard.
  public let branchTargetGuarded: Bool

  public init(
    physicalAddress: UInt64, byteCount: UInt64, writable: Bool,
    userAccessible: Bool, userExecutable: Bool, kernelExecutable: Bool,
    memoryEncrypted: Bool = false, memoryAttribute: UInt8 = 0,
    global: Bool = false, branchTargetGuarded: Bool = false,
    controlFlowWritable: Bool = false
  ) {
    self.physicalAddress = physicalAddress
    self.byteCount = byteCount
    self.writable = writable
    self.controlFlowWritable = controlFlowWritable
    self.userAccessible = userAccessible
    self.userExecutable = userExecutable
    self.kernelExecutable = kernelExecutable
    self.memoryEncrypted = memoryEncrypted
    self.memoryAttribute = memoryAttribute
    self.global = global
    self.branchTargetGuarded = branchTargetGuarded
  }
}

public enum DecodedPageTableEntry: Equatable, Sendable {
  /// The canonical empty entry, word zero. Storing it only removes
  /// authority. Nonzero bits beside a clear present/valid bit are not
  /// alternate not-present encodings in Tarwin: every constructor and
  /// break-before-make removal publishes zero, while backing ownership such
  /// as demand-zero, compressed, swapped or pager state lives in memory
  /// metadata outside the hardware word.
  case notPresent
  /// The entry names the next-level table at this physical address.
  case table(physicalAddress: UInt64)
  case leaf(PageTableLeaf)
}

/// Bytes of one translation table (and of the smallest page) on an
/// architecture: 16 KiB on aarch64, 4 KiB on x64 and rv64 (section 7.1).
public func pageTableByteCount(_ architecture: CpuArchitecture) -> UInt64 {
  switch architecture {
  case .aarch64: return 16_384
  case .x64, .rv64: return 4_096
  }
}

private func bit(_ word: UInt64, _ index: UInt64) -> Bool {
  (word >> index) & 1 != 0
}

/// The output address in one aarch64 stage-one descriptor, to the 16 KiB
/// frame. In the 48-bit format bits [9:8] are shareability and the output is
/// bits [47:14]. In the FEAT_LPA2 format bits [9:8] instead carry output bits
/// [51:50] and the leaf's shareability comes from translation-control state.
@_semantics("tarwin.context.any")
private func aarch64OutputAddress(_ word: UInt64, lpa2: Bool) -> UInt64 {
  if !lpa2 { return word & 0x0000_FFFF_FFFF_C000 }
  return (word & 0x0003_FFFF_FFFF_C000) | (((word >> 8) & 3) << 50)
}

/// The in-place output-address bits of one exact aarch64 descriptor. This is
/// the inverse of `aarch64OutputAddress` for a proven-aligned address: bits
/// [49:14] remain in place in both formats, while the 52-bit format stores
/// output bits [51:50] in descriptor bits [9:8]. Reconstructing through this
/// encoding rather than the extracted output is essential: in that format the
/// extracted bits have moved away from the positions the hardware word must
/// carry.
@_semantics("tarwin.context.any")
private func aarch64EncodedOutputBits(_ output: UInt64, lpa2: Bool) -> UInt64 {
  if !lpa2 { return output }
  return (output & ((UInt64(1) << 50) - 1)) | ((output >> 50) << 8)
}

/// AArch64 stage-1 descriptor, 16 KiB granule, in the two-privilege-level
/// regime the kernel runs in. Depth 0 is level 3. `lpa2` admits the 52-bit
/// output-address encoding and the level-one 64 GiB block; without that
/// machine evidence both remain malformed.
private func decodeAArch64(
  _ word: UInt64, _ depth: UInt8, space: PageTableSpace?,
  format: ProtectedPageTableFormat, entryIndex: UInt16?
) -> DecodedPageTableEntry? {
  guard depth <= 3 else { return nil }
  guard bit(word, 0) else { return word == 0 ? .notPresent : nil }
  // With the mandatory 16 KiB granule every output frame is 16 KiB aligned,
  // so descriptor bits [13:12] are part of the output field only in the sense
  // that they must be zero. They are not spare software bits: accepting and
  // masking them would validate authority for a frame other than the one the
  // bits of the entry actually encode. In the 48-bit format output bits
  // [49:48] are likewise reserved; only the LPA2 format widens the in-place
  // output field.
  guard word & 0x3000 == 0 else { return nil }
  // Tarwin's stage-one regime never uses descriptor bits [63:55] except the
  // FEAT_S1POE leaf POIndex in bits [62:60]; no PBHA, software or future
  // extension bit is silently admitted as benign there. Admitting the index
  // requires machine evidence because the same bits are reserved without the
  // feature. A nonzero supervisor index is later bound to protected-storage
  // ownership rather than treated as a benign restriction hint; user indices
  // remain architectural user state. Bit 5 is the output
  // security-space selector where that state exists and is clear in every
  // descriptor Tarwin constructs. Treating it as noise would validate one
  // ownership role while hardware used another physical security space.
  let overlayIndexMask = UInt64(7) << 60
  let overlayEvidence: Bool
  if space == .user {
    overlayEvidence = format.aarch64UserPermissionOverlay
  } else if space == .kernel {
    overlayEvidence = format.aarch64KernelPermissionOverlay
  } else {
    // A spaceless decode is the union of the two encoding regimes. The
    // writer always passes its exact space; this form exists only for
    // callers inspecting a word outside a write decision.
    overlayEvidence =
      format.aarch64KernelPermissionOverlay || format.aarch64UserPermissionOverlay
  }
  let admittedHighBits = overlayEvidence ? overlayIndexMask : 0
  guard word & (0xFF80_0000_0000_0020 & ~admittedHighBits) == 0 else { return nil }
  if !format.aarch64LPA2 {
    guard word & (UInt64(3) << 48) == 0 else { return nil }
  }
  let isTableOrPage = bit(word, 1)
  let output = aarch64OutputAddress(word, lpa2: format.aarch64LPA2)
  if depth > 0 && isTableOrPage {
    // Tarwin's table descriptors carry no hierarchical permission or
    // attribute bits. Bit 10 is the FEAT_HAFT table access flag and is the
    // only non-address bit software or hardware may legitimately add, and it
    // is admissible only with machine-wide evidence for that feature.
    // Reconstructing the exact encoding refuses foreign table controls
    // instead of silently treating them as benign.
    guard !bit(word, 10) || format.aarch64TableAccessFlag else { return nil }
    if depth == 3, let entryIndex {
      // The root page is architecturally sparse. Its 16 KiB page has 2,048
      // cells, but a 48-bit input half has only two root indices and a
      // 52-bit input half only thirty-two; all other cells are never walked.
      // Tarwin additionally uses only part of those input halves: the user
      // range is below 2^47 and therefore uses root slot 0 alone, the
      // 48-bit kernel range is the upper 2^47 bytes of its input half and
      // therefore uses slot 1 alone, and the 52-bit kernel range is its
      // whole upper half and uses slots 0...31. A branch in any other slot
      // cannot come from a Tarwin constructor even if hardware would never
      // reach it. Without positional evidence root decoding keeps the union
      // needed by inspection; production writes pass the exact slot.
      let validRootSlot: Bool
      switch space {
      case .user:
        validRootSlot = entryIndex == 0
      case .kernel:
        validRootSlot = format.aarch64LPA2 ? entryIndex < 32 : entryIndex == 1
      case nil:
        validRootSlot = format.aarch64LPA2 ? entryIndex < 32 : entryIndex <= 1
      }
      guard validRootSlot else { return nil }
    }
    let accessFlag = bit(word, 10) ? UInt64(1) << 10 : 0
    let encodedOutput = aarch64EncodedOutputBits(output, lpa2: format.aarch64LPA2)
    guard (encodedOutput | 3 | accessFlag) == word else { return nil }
    guard format.aarch64Addressing.extentRepresentable(
      physicalAddress: output, byteCount: pageTableByteCount(.aarch64))
    else { return nil }
    return .table(physicalAddress: output)
  }
  let byteCount: UInt64
  switch depth {
  case 0:
    // Level 3 with bit 1 clear is a reserved encoding.
    guard isTableOrPage else { return nil }
    byteCount = 16_384
  case 1:
    // A level-2 block spans 32 MiB in both descriptor formats. Every output
    // bit below the block size is reserved; this also rejects FEAT_BBM's
    // translation hint because this validator has no evidence that Tarwin's
    // composition uses that bit.
    byteCount = 32 << 20
    guard output & (byteCount - 1) == 0 else { return nil }
  case 2:
    // The level-one 64 GiB block exists only in the FEAT_LPA2 descriptor
    // format. In the 48-bit format a level-one block encoding is reserved.
    guard format.aarch64LPA2 else { return nil }
    // Tarwin section 13.2 reserves the 64 GiB block form for the kernel
    // direct map. User and file-cache translations promote only to the
    // contiguous 2 MiB and level-two 32 MiB forms — the user block insertion
    // primitive exists only at level two and its level-one counterpart is
    // the direct map's — so a level-one block leaf in a user table is
    // foreign translation-grain state whatever its permission bits.
    guard space != .user else { return nil }
    byteCount = 64 << 30
    guard output & (byteCount - 1) == 0 else { return nil }
  default:
    // The root level has no leaf block in either format.
    return nil
  }
  // AttrIndx is the exact memory-type selector of the active MAIR image.
  // Indices 0...3 are Tarwin's ordinary/device/write-combining/uncached
  // object-policy selectors. Index 4 is tagged normal memory only after
  // machine-wide FEAT_MTE2 evidence and exact tagged-MAIR activation; without
  // that evidence its encoding is not one this machine can produce. Indices
  // 5...7 are never Tarwin stage-one leaf encodings: Tarwin programs no other
  // memory type there, so admitting them would silently accept a foreign
  // memory-ordering or cacheability contract for the backing page.
  let memoryAttribute = UInt8((word >> 2) & 7)
  switch memoryAttribute {
  case 0...3:
    break
  case 4:
    guard format.aarch64TaggedMemory else { return nil }
  default:
    return nil
  }
  let writable: Bool
  var controlFlowWritable = false
  let userAccessible: Bool
  let userExecutable: Bool
  let kernelExecutable: Bool
  if format.aarch64PermissionIndirection {
    // Tarwin's fixed permission-indirection layout uses the scattered index
    // {UXN, PXN, DBM, AP[1]} in that order. Its canonical PIR/PIRE0 pair
    // gives user and kernel permissions to separate indices; every other
    // index denies the access. GCS entries have control-flow write authority
    // rather than ordinary writable-data authority, but that mutability still
    // counts as write authority for backing-page policy.
    let index = (bit(word, 54) ? 8 : 0) | (bit(word, 53) ? 4 : 0)
      | (bit(word, 51) ? 2 : 0) | (bit(word, 6) ? 1 : 0)
    switch index {
    case 5:  // user read-execute
      writable = false
      userAccessible = true
      userExecutable = true
      kernelExecutable = false
    case 13:  // user read-write
      writable = true
      userAccessible = true
      userExecutable = false
      kernelExecutable = false
    case 14:  // user guarded control stack
      writable = true
      controlFlowWritable = true
      userAccessible = true
      userExecutable = false
      kernelExecutable = false
    case 15:  // user read-only
      writable = false
      userAccessible = true
      userExecutable = false
      kernelExecutable = false
    case 8:  // kernel read-execute
      writable = false
      userAccessible = false
      userExecutable = false
      kernelExecutable = true
    case 9:  // kernel guarded control stack
      writable = true
      controlFlowWritable = true
      userAccessible = false
      userExecutable = false
      kernelExecutable = false
    case 10:  // kernel read-only
      writable = false
      userAccessible = false
      userExecutable = false
      kernelExecutable = false
    case 12:  // kernel read-write
      writable = true
      userAccessible = false
      userExecutable = false
      kernelExecutable = false
    default:
      return nil
    }
    // FEAT_GCS is optional hardware. The guarded permission layout can be
    // active without it for ordinary memory, but then neither control-flow
    // index has a producer: a word claiming mutable return-state authority
    // would describe a mechanism the machine does not enforce. This is
    // machine evidence in the format, not a backing-role policy choice.
    guard !controlFlowWritable || format.aarch64GuardedControlStack else { return nil }
    // AP[2] is outside the architectural permission index under FEAT_S1PIE,
    // but it is not noise in a protected write. Tarwin's constructors and the
    // dirty-sealing edit preserve the direct-layout read-only marker as exact
    // software ownership: read-only and read-execute indices carry it, while
    // ordinary-writable and control-flow indices do not. The bit therefore
    // distinguishes a sealed index-15 leaf from the same index reached through
    // foreign bit manipulation and gives index 13 no hidden read-only marker.
    let readOnlyMarker = index == 5 || index == 15 || index == 8 || index == 10
    guard bit(word, 7) == readOnlyMarker else { return nil }
  } else {
    let userAccess = bit(word, 6)
    let readOnly = bit(word, 7)
    // In the direct layout DBM with AP[2] set is the writable-clean dirty
    // tracking encoding, not immutable read-only data: the first write faults
    // or is atomically updated into the writable-dirty encoding. That future
    // write authority must constrain the backing role now.
    writable = !readOnly || (readOnly && bit(word, 51))
    userAccessible = userAccess
    userExecutable = userAccess && !bit(word, 54)
    kernelExecutable = !bit(word, 53)
    // UXN is part of the exact kernel-leaf permission encoding even though
    // it cannot widen an already user-inaccessible leaf. Tarwin's kernel
    // constructors set it on every kernel-half leaf — data, read-only, code
    // and device alike — hardware never rewrites it, and no protection edit
    // has a form that clears it. A clear UXN beside clear AP user access is
    // therefore foreign permission-word state, not an ignored spelling of
    // the same kernel-only mapping. In the guarded layout UXN is already an
    // exact bit of the admitted permission index, so this constructor split
    // belongs only to the direct layout.
    guard userAccess || bit(word, 54) else { return nil }
  }
  // In the direct permission layout DBM is not an independent attribute:
  // setting it places the leaf in Tarwin's user dirty-tracking lifecycle,
  // which exists only after exact machine composition evidence. Device
  // memory is outside ordinary dirty-data ownership, and no kernel
  // constructor publishes a dirty-tracked kernel leaf. Writability is not
  // tested here because the writable-clean encoding carries AP[2] exactly so
  // its first write can be observed; the decoder has already accounted that
  // future write authority in `writable`.
  if !format.aarch64PermissionIndirection && bit(word, 51) {
    guard format.aarch64DirtyTracking, userAccessible, memoryAttribute != 1
    else { return nil }
  }
  // Kernel device registers are mapped one final-level page at a time. The
  // kernel device constructor has no block form and no executable form:
  // registers are mapped exactly the frames a device owns, so a block would
  // span frames outside that exact ownership. A privileged device-memory
  // leaf at a block depth is therefore foreign state rather than a
  // constructor product, in either permission layout. User device-object
  // memory is ordinary memory-object cache-policy vocabulary and keeps its
  // page and 32 MiB block forms; the user/kernel backing split and the exact
  // device memory type are enforced as backing evidence below.
  if memoryAttribute == 1 && !userAccessible {
    guard depth == 0 else { return nil }
  }
  if controlFlowWritable {
    // Tarwin's user and kernel GCS constructors publish control-flow memory
    // only as one final-level 16 KiB normal-write-back leaf. Neither has a
    // large-block, cache-policy or contiguous-hint variant. The user leaf is
    // ASID-tagged like every process-private translation; the kernel leaf is
    // global like the rest of the shared kernel half. AF remains live access
    // evidence below, but these shape facts are fixed publication ownership:
    // accepting another form would treat foreign memory ordering, extent or
    // lifetime state as the dedicated control-flow mechanism.
    guard depth == 0, memoryAttribute == 0, !bit(word, 52) else { return nil }
    if userAccessible {
      guard bit(word, 11) else { return nil }
    } else {
      guard !bit(word, 11) else { return nil }
    }
  }
  // AF is deliberately not constrained to its constructor value. Initial
  // publication sets it, access-aging scans write the clear form at epoch
  // boundaries, and the accounting fault path republishes the set form after
  // validating the access. Both values are therefore exact live leaf state.
  // The contiguous bit is Tarwin's 128-entry user small-page TLB hint. It is
  // not a block attribute and is never part of a kernel translation; either
  // use would make one isolated store claim membership in a group shape no
  // Tarwin constructor publishes. Exact slot evidence also binds the leaf's
  // position inside that hint group: insertion walks a 2 MiB-aligned virtual
  // base and a 2 MiB-aligned physical base together, so the leaf's 16 KiB
  // frame number and its final-table slot have the same value modulo 128.
  // Uniform membership of the whole extent remains the translation
  // composition's responsibility; without slot evidence this word-local gate
  // keeps the bit's prior leaf placement and owner checks.
  if bit(word, 52) {
    guard depth == 0, userAccessible else { return nil }
    if let entryIndex {
      guard (output >> 14) & 0x7F == UInt64(entryIndex % 128) else { return nil }
    }
  }
  // In the 48-bit descriptor format bits [9:8] are the leaf's shareability,
  // not benign attributes. Tarwin's constructors use inner-shareable normal
  // memory; device memory uses the outer-shareable encoding in the kernel
  // device constructor and the user device-object constructor's fixed inner
  // encoding. A different value is a different hardware ordering domain or
  // an encoding no Tarwin constructor emits. In the LPA2 format these bit
  // positions are output-address bits instead and leaf shareability comes
  // from translation-control state, so there is no leaf field to validate.
  if !format.aarch64LPA2 {
    let shareability = (word >> 8) & 3
    let expected: UInt64 = memoryAttribute == 1 && !userAccessible ? 2 : 3
    guard shareability == expected else { return nil }
  }
  // BTI is mandatory in Tarwin's aarch64 machine profile. Every executable
  // leaf carries the guarded-page bit so an indirect branch must land on a
  // BTI, and no non-executable leaf carries a foreign control-flow marker.
  // The rule is identical under direct and permission-indirect permissions:
  // bit 50 is outside the PIIndex in both layouts.
  guard bit(word, 50) == (userExecutable || kernelExecutable) else { return nil }
  // The descriptor format is an architectural container, not proof of the
  // machine's implemented output width. The complete leaf extent must lie
  // inside the composition-proved width; otherwise publishing the word either
  // carries reserved high output evidence on a narrower machine or names a
  // tail outside the memory owner's physical vocabulary.
  guard format.aarch64Addressing.extentRepresentable(
    physicalAddress: output, byteCount: byteCount)
  else { return nil }
  return .leaf(
    PageTableLeaf(
      physicalAddress: output, byteCount: byteCount,
      writable: writable, userAccessible: userAccessible,
      userExecutable: userExecutable, kernelExecutable: kernelExecutable,
      memoryAttribute: memoryAttribute, global: !bit(word, 11),
      branchTargetGuarded: bit(word, 50), controlFlowWritable: controlFlowWritable))
}

/// Whether one protected-storage leaf or branch carries exactly the
/// encryption metadata of the composition's protected-memory context. The
/// reduced data frame number remains the role lookup key; the metadata is the
/// encryption context. A mismatch is never a weaker spelling of the same
/// memory: it is a plaintext/ciphertext confusion or another key's memory.
@_semantics("tarwin.context.any")
private func x64ProtectedMemoryEncryptionMatches(
  _ word: UInt64, format: ProtectedPageTableFormat
) -> Bool {
  let addressing = format.x64Addressing
  let metadata = word & addressing.encryptionMetadataMask
  switch format.x64ProtectedMemoryEncryption {
  case .unencrypted:
    return metadata == 0
  case .amdEncrypted:
    return addressing.encryptionEncodingKind == .amd
      && addressing.encryptionMetadataMask != 0
      && metadata == addressing.encryptionMetadataMask
  case .intelKeyID(let keyID):
    guard addressing.encryptionEncodingKind == .intel else { return false }
    let maximumKeyID = addressing.encryptionMetadataMask >> UInt64(addressing.dataAddressBits)
    guard UInt64(keyID) <= maximumKeyID else { return false }
    return metadata == UInt64(keyID) << UInt64(addressing.dataAddressBits)
  }
}

/// x64 table-pointer publication state. Tarwin's root constructors publish a
/// branch with exactly RW set for kernel/transition tables and exactly
/// RW+User for user tables. They never publish hierarchical NX, cache-control,
/// dirty, global or ignored software bits in the word being written. The
/// accessed bit is different: the walker sets it in entries it uses, and a
/// frozen-half copy or live-table edit may therefore carry either value even
/// though constructors publish it clear. Imported kernel-half branches keep
/// their kernel flags even when physically copied into a user root. Only the
/// root can contain those imported branches: lower-level user tables are
/// built entirely with the user-table flags. At the root the exact slot
/// decides the vocabulary: indices 0...255 are lower-half user branches and
/// indices 256...511 are imported upper-half kernel branches. When slot
/// evidence is absent, root write validation admits only the union of those
/// two produced vocabularies; below the root it admits exactly the user
/// vocabulary. `.kernel` is the
/// kernel template/transition vocabulary alone.
@_semantics("tarwin.context.any")
private func x64PublishedTable(
  _ word: UInt64, physicalAddress: UInt64, space: PageTableSpace?,
  root: Bool, entryIndex: UInt16?
) -> DecodedPageTableEntry? {
  let flags = word & 0xFFF
  // Hierarchical NX is a real permission control and bits 52:58 are
  // architecturally ignored software space with no Tarwin owner. Neither is
  // part of a produced branch word.
  guard word & (UInt64(1) << 63) == 0, word & 0x07F0_0000_0000_0000 == 0
  else { return nil }
  let constructorFlags = flags & ~UInt64(0x20)
  if space == .kernel {
    guard constructorFlags == 3 else { return nil }
  } else if space == .user, root, let entryIndex {
    // Both paging widths use nine root index bits and give each half exactly
    // 256 root slots. The slot is therefore exact half evidence independent
    // of LA57: lower slots hold only the user-constructed vocabulary, while
    // upper slots hold only kernel-half branches imported into the root.
    guard entryIndex < 512 else { return nil }
    let importedKernelBranch = entryIndex >= 256
    guard constructorFlags == (importedKernelBranch ? 3 : 7) else { return nil }
  } else if root || space == nil {
    // Inspection, or a legacy write call without slot evidence, cannot tell
    // a lower-half root slot from an imported upper-half one. It decodes the
    // union of the two produced root vocabularies. Exact production writes
    // pass the slot and never use this weaker edge.
    guard constructorFlags == 3 || constructorFlags == 7 else { return nil }
  } else {
    // No user-table constructor or upper-half import publishes kernel-only
    // flags below the root. Accepting them there would launder a branch that
    // makes user translation leaves unreachable through foreign hierarchy
    // state.
    guard constructorFlags == 7 else { return nil }
  }
  return .table(physicalAddress: physicalAddress)
}

/// x64 paging entry. Depth 0 is the page table, 1 the page directory, 2 the
/// directory-pointer table, 3 and (only in LA57) 4 the upper levels.
private func decodeX64(
  _ word: UInt64, _ depth: UInt8, space: PageTableSpace?, format: ProtectedPageTableFormat,
  entryIndex: UInt16?
) -> DecodedPageTableEntry? {
  guard depth <= (format.x64LA57 ? 4 : 3) else { return nil }
  guard bit(word, 0) else { return word == 0 ? .notPresent : nil }
  let architecturalAddressMask: UInt64 = 0x000F_FFFF_FFFF_F000
  let addressing = format.x64Addressing
  let dataAddressMask = ((UInt64(1) << UInt64(addressing.dataAddressBits)) - 1) & ~UInt64(0xFFF)
  let representableAddressMask = dataAddressMask | addressing.encryptionMetadataMask
  // Every bit of the architectural physical-address field outside the exact
  // machine geometry is reserved. Encryption metadata is not data-address
  // space, so it is representable but is not copied into the frame number
  // used for the role decision.
  guard word & architecturalAddressMask & ~representableAddressMask == 0 else { return nil }
  let output = word & dataAddressMask
  let large = bit(word, 7)
  let protectionKeyBits = word & 0x7800_0000_0000_0000
  let byteCount: UInt64
  switch depth {
  case 0:
    byteCount = 4_096
  case 1, 2:
    guard large else {
      // Protection keys exist only on leaves; a nonzero key field on a table
      // pointer is not one of Tarwin's encodings.
      guard protectionKeyBits == 0 else { return nil }
      return x64PublishedTable(
        word, physicalAddress: output, space: space,
        root: false, entryIndex: entryIndex)
    }
    guard depth == 1 || format.x64Page1GiB else { return nil }
    byteCount = depth == 1 ? 2 << 20 : 1 << 30
    // Bit 12 of a large entry is its memory-type bit; the output-address
    // bits below the page size are reserved and must be zero.
    guard output & (byteCount - 1) & ~UInt64(0x1000) == 0 else { return nil }
  default:
    // The page-size bit is reserved in the upper levels.
    guard !large, protectionKeyBits == 0 else { return nil }
    let root = depth == (format.x64LA57 ? 4 : 3)
    return x64PublishedTable(
      word, physicalAddress: output, space: space,
      root: root, entryIndex: entryIndex)
  }
  let user = bit(word, 2)
  if protectionKeyBits != 0 {
    // PKU and PKS are independently optional. A nonzero key in a leaf of the
    // other privilege class is never admitted by that class's evidence, and
    // either nonzero key is reserved when the machine has not admitted its
    // mechanism.
    guard (user ? format.x64UserProtectionKeys : format.x64SupervisorProtectionKeys)
    else { return nil }
  }
  // Tarwin publishes one exact PAT image before composition. Leaf memory
  // selectors are therefore not arbitrary encodings: index 0 is write-back,
  // index 3 is the architected uncacheable type shared by uncached and
  // device object policies, and index 6 is the write-combining entry
  // reprogrammed from UC-. The reset/legacy indices 1, 2, 4, 5 and 7 are not
  // produced by any Tarwin constructor and are refused rather than silently
  // giving the target frame a foreign memory type. In a 4 KiB leaf the high
  // PAT-index bit is bit 7; in a large leaf bit 7 is the page-size bit and
  // the high PAT-index bit moves to bit 12.
  let memoryAttribute = UInt8(
    (bit(word, depth == 0 ? 7 : 12) ? 4 : 0)
      | (bit(word, 4) ? 2 : 0) | (bit(word, 3) ? 1 : 0))
  guard memoryAttribute == 0 || memoryAttribute == 3 || memoryAttribute == 6 else { return nil }
  let executable = !bit(word, 63)
  // CET is mandatory in Tarwin's x64 machine profile. With CET active a leaf
  // with Write clear and Dirty set is a shadow-stack page: ordinary writes
  // fault, but shadow-stack instructions can store return state through it.
  // Treating that control-flow write authority as absent would let immutable
  // or read-only backing be used for mutable return state.
  let controlFlowWritable = !bit(word, 1) && bit(word, 6)
  if controlFlowWritable {
    // Tarwin publishes shadow-stack memory only as one final-level 4 KiB
    // write-back leaf with no protection key or global translation lifetime.
    // The user and supervisor constructors have that exact shape: thread
    // shadow storage is ordinary memory whose control-flow writes are the
    // only mutation authority, not a large-page, cache-policy or protection-
    // key object. A W-clear/D-set word outside that shape is a foreign use
    // of the control-flow encoding rather than a spelling of the same leaf.
    guard depth == 0, memoryAttribute == 0, protectionKeyBits == 0, !bit(word, 8)
    else { return nil }
  }
  // Architecturally ignored software bits are not noise in a protected write.
  // Bits 9:10 and 52:58 have no Tarwin owner. Bit 11 is the memory manager's
  // sole x64 dirty-tracking ownership mark, admitted only after exact machine
  // composition evidence: ordinary user data only, never an executable or
  // shadow-stack leaf. Writability itself is not required
  // because dirty sealing removes W and D together while preserving the
  // ownership mark until writeback ownership is released.
  guard word & 0x600 == 0, word & 0x07F0_0000_0000_0000 == 0 else { return nil }
  if bit(word, 11) {
    guard format.x64DirtyTracking, user, !executable, !controlFlowWritable
    else { return nil }
  }
  let memoryEncrypted = word & addressing.encryptionMetadataMask != 0
  // With SMEP mandatory (section 5.1) the kernel never executes a
  // user-accessible page, and user mode never reaches a supervisor page.
  return .leaf(
    PageTableLeaf(
      physicalAddress: output & ~(byteCount - 1), byteCount: byteCount,
      writable: bit(word, 1) || controlFlowWritable, userAccessible: user,
      userExecutable: user && executable, kernelExecutable: !user && executable,
      memoryEncrypted: memoryEncrypted, memoryAttribute: memoryAttribute,
      global: bit(word, 8), controlFlowWritable: controlFlowWritable))
}

/// RISC-V Sv48/Sv57 entry with mandatory Svpbmt, Svnapot and Zicfiss. Depth
/// 0 is the 4 KiB level. Sv57 alone has depth 4. Leaves exist only through
/// depth 2: Tarwin's rv64 publication vocabulary ends at the 1 GiB grain, so
/// the architecturally encodable root-level forms are foreign state rather
/// than large mappings. Bits 58:54 are always
/// reserved; bits 60:59 are nonzero-reserved without machine-wide
/// Svrsw60t59b evidence and exact leaf-local software metadata with it.
private func decodeRV64(
  _ word: UInt64, _ depth: UInt8, format: ProtectedPageTableFormat
) -> DecodedPageTableEntry? {
  guard depth <= (format.rv64Sv57 ? 4 : 3) else { return nil }
  guard bit(word, 0) else { return word == 0 ? .notPresent : nil }
  // Bits 58:54 are reserved in every profile. Bits 60:59 are reserved zero
  // unless Svrsw60t59b is implemented machine-wide.
  guard word & 0x07C0_0000_0000_0000 == 0 else { return nil }
  let extendedMetadata = word & 0x1800_0000_0000_0000
  guard extendedMetadata == 0 || format.rv64ExtendedSoftwareBits else { return nil }
  let memoryType = (word >> 61) & 3
  guard memoryType != 3 else { return nil }
  let contiguous = bit(word, 63)
  let readable = bit(word, 1)
  let writable = bit(word, 2)
  let controlFlowWritable = writable && !readable
  let executable = bit(word, 3)
  let user = bit(word, 4)
  let frame = (word >> 10) & 0x0000_0FFF_FFFF_FFFF
  if !readable && !writable && !executable {
    // A pointer to the next level: the last level cannot hold one, and the
    // user, global, accessed, dirty, memory-type, metadata, software and
    // contiguous bits are reserved or have no owner in a branch entry. Tarwin's RSW
    // dirty-tracking marker is leaf ownership evidence only.
    guard depth > 0, !user, !bit(word, 5), !bit(word, 6), !bit(word, 7),
      memoryType == 0, extendedMetadata == 0, !contiguous, word & 0x300 == 0
    else { return nil }
    let tableAddress = frame << 12
    guard format.rv64Addressing.extentRepresentable(
      physicalAddress: tableAddress, byteCount: pageTableByteCount(.rv64))
    else { return nil }
    return .table(physicalAddress: tableAddress)
  }
  // Tarwin's rv64 host publication vocabulary ends at the 1 GiB grain.
  // Transparent user and file-cache promotion has only the 2 MiB and 1 GiB
  // kinds (`tarwin-mm`'s `LargePageKind` names no larger rv64 form), the
  // kernel direct map publishes 1 GiB leaves at most even where alignment
  // and extent would fill a larger grain, and no constructor, promotion
  // path or protection edit publishes a leaf at depth three or four. The
  // grains are architecturally encodable — a root-level leaf is valid in
  // both translation modes — so this is not a claim that the encoding is
  // malformed: it is foreign translation-grain state whatever its
  // permission bits, in either half. Table pointers at those depths remain
  // the branch publication of the walk above and are unaffected.
  guard depth <= 2 else { return nil }
  if writable && !readable {
    // Zicfiss gives the W-without-R final-level encoding to shadow-stack
    // memory. The W+X-without-R encoding remains reserved, and the
    // shadow-stack encoding is not defined for a large or NAPOT leaf level.
    // Tarwin's dedicated user and supervisor constructors have no cache,
    // global or metadata variant: the memory must be PBMT=PMA because only
    // ordinary memory has shadow-stack store semantics, the dedicated kernel
    // insertion is explicitly non-global, and the extended-metadata insertion
    // operations construct ordinary readable leaves rather than control-flow
    // state. Supervisor publication is complete, so D is set exactly as in
    // the constructor; dirty tracking never consumes or re-arms a shadow
    // leaf. A remains mutable access evidence and may be aged clear while D
    // is preserved.
    guard depth == 0, !executable, !contiguous, memoryType == 0, !bit(word, 5),
      extendedMetadata == 0
    else { return nil }
    if !user {
      guard bit(word, 7) else { return nil }
    }
  } else {
    // No other write-without-read encoding exists. An execute-only leaf is
    // architecturally encodable, but Tarwin's stage-one mapping contract is
    // read-capable: user mappings require read permission and the rv64 user
    // and supervisor constructors set R in every ordinary leaf, including
    // read-execute code. Execute-only remains a guest second-stage
    // permission contract, not a host stage-one publication form.
    guard readable else { return nil }
  }
  var byteCount = UInt64(4_096) << (9 * UInt64(depth))
  var base = frame
  if contiguous {
    // The only defined contiguous range is 64 KiB at the last level. Tarwin
    // uses Svnapot only in user translations; kernel mappings are explicitly
    // non-NAPOT even when the same frame size would be representable.
    guard depth == 0, user, frame & 0xF == 0x8 else { return nil }
    byteCount = 65_536
    base = frame & ~UInt64(0xF)
  } else {
    guard frame & ((UInt64(1) << (9 * UInt64(depth))) - 1) == 0 else { return nil }
  }
  // Svrsw60t59b metadata is an ownership payload, not a decoration hardware
  // may ignore anywhere. Tarwin's metadata publication operations construct
  // ordinary readable user leaves one final-level 4 KiB page at a time; the
  // dirty-tracked form of the same operation is a readable non-executable
  // user leaf. Neither operation has a kernel, large-leaf, NAPOT,
  // execute-only or shadow-stack form. Hardware's indifference to the bits
  // does not make those other uses produced state: accepting them would let
  // one word claim metadata ownership over an extent, privilege class or
  // control-flow encoding outside the contract that owns the payload.
  if extendedMetadata != 0 {
    guard depth == 0, user, readable, !contiguous else { return nil }
  }
  // Tarwin uses only the low architecturally ignored RSW bit, and only as
  // dirty-tracking ownership of ordinary user data after exact machine
  // composition evidence establishes that lifecycle. Bit 9 has no Tarwin
  // owner. The marker must never appear on kernel, global, executable,
  // device or shadow-stack memory: those leaves are outside the memory
  // manager's ordinary dirty-data lifecycle, so a marker there is foreign
  // ownership evidence rather than a harmless software annotation. Writability
  // itself is not required here because sealing a tracked page read-only
  // preserves the marker and its historical dirty evidence until writeback
  // ownership is released.
  guard !bit(word, 9) else { return nil }
  if bit(word, 8) {
    guard format.rv64DirtyTracking, user, readable, !executable, !bit(word, 5),
      memoryType != 2
    else { return nil }
  }
  // D is write evidence, not a free software or lifetime bit. An ordinary
  // writable user leaf may carry it because hardware set it; the W-without-R
  // shadow leaf is likewise write authority. A leaf without write authority
  // can retain D only when the memory manager's explicit dirty-tracking
  // marker ties it to former writable anonymous data whose writeback evidence
  // has not been consumed. Every non-writable constructor form publishes D
  // clear, and Tarwin's dirty-sealing edit is defined only for a marked
  // trackable leaf, so an unmarked W-clear/D-set word is foreign evidence
  // rather than historical dirt. In particular it is not a read-only
  // spelling of immutable code, kernel memory, device memory or an untracked
  // user page.
  if !writable && bit(word, 7) {
    guard bit(word, 8) else { return nil }
  }
  // Supervisor publication is complete rather than demand-accounted: the
  // kernel constructors set D exactly when the leaf carries write authority,
  // including the control-flow write authority of a supervisor shadow stack.
  // Hardware never clears the bit, dirty tracking is user-memory ownership,
  // and access aging preserves D while it clears A. A supervisor leaf whose
  // D bit disagrees with its write authority is therefore foreign evidence,
  // not a clean or historical kernel-memory state.
  if !user {
    guard bit(word, 7) == writable else { return nil }
  }
  let physicalAddress = base << 12
  // The PPN field is an architectural container, not proof of implemented
  // physical space. Both small and naturally aligned large/NAPOT extents must
  // fit completely inside the evidenced admitted width; otherwise publishing
  // the word would make the walker fault on reserved high PPN evidence or
  // give the extent a tail outside the memory owner's physical vocabulary.
  guard format.rv64Addressing.extentRepresentable(
    physicalAddress: physicalAddress, byteCount: byteCount)
  else { return nil }
  // Supervisor mode never executes a user page; user mode reaches only
  // user pages.
  return .leaf(
    PageTableLeaf(
      physicalAddress: physicalAddress, byteCount: byteCount, writable: writable,
      userAccessible: user, userExecutable: user && executable,
      kernelExecutable: !user && executable, memoryAttribute: UInt8(memoryType),
      global: bit(word, 5), controlFlowWritable: controlFlowWritable))
}

/// Decode the word about to be stored into a translation table.
/// `depthFromLeaf` is 0 for the last-level table and grows toward the root.
/// Nil means the encoding is reserved or is one Tarwin never produces in the
/// evidenced machine format. Word zero is the one `.notPresent` encoding;
/// other bits beside a clear present/valid bit are foreign publication state,
/// not removable authority. `space` is the half whose table the word belongs
/// to when feature evidence is half-specific; omitting it decodes the union
/// of the two halves and is for inspection, not a write decision.
///
/// `format` must describe the same architecture as `architecture`; a mismatch
/// is malformed evidence and refuses the write. Omitting it selects the
/// unconditional base profile documented on `ProtectedPageTableFormat`.
/// `entryIndex` is the exact slot of the entry inside its table page when the
/// caller knows it. It is positional write evidence, most importantly in an
/// x64 user root whose lower and imported upper halves produce different
/// branch vocabularies, in an aarch64 root whose 16 KiB page has many cells
/// outside the input-width and address-range positions a constructor uses,
/// and in an aarch64 final table whose contiguous hint agrees with the
/// physical frame number modulo its 128-entry group. Omitting it retains the
/// union form needed by inspection. An out-of-range index is malformed
/// positional evidence.
public func decodePageTableEntry(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
  space: PageTableSpace? = nil,
  format: ProtectedPageTableFormat? = nil,
  entryIndex: UInt16? = nil
) -> DecodedPageTableEntry? {
  let activeFormat = format ?? .base(for: architecture)
  guard activeFormat.matches(architecture) else { return nil }
  if let entryIndex {
    guard UInt64(entryIndex) < pageTableByteCount(architecture) / 8 else { return nil }
  }
  switch architecture {
  case .aarch64:
    return decodeAArch64(
      word, depthFromLeaf, space: space, format: activeFormat, entryIndex: entryIndex)
  case .x64:
    return decodeX64(
      word, depthFromLeaf, space: space, format: activeFormat, entryIndex: entryIndex)
  case .rv64: return decodeRV64(word, depthFromLeaf, format: activeFormat)
  }
}

/// The gated writer's decision for one page-table store.
///
/// `targetRole` reads the protected physical-page metadata for the exact
/// extent the entry names and returns its single role, or nil when the extent
/// is unknown, outside managed memory or not of one role. It is never derived
/// from the entry or from the requester.
///
/// The decision enforces section 25.2.1's invariants on the decoded hardware
/// meaning: no mapping is writable and executable in any combination of
/// modes; a code page is never writable; kernel memory is never reachable
/// from user mode; the kernel executes only kernel code and never a page user
/// mode can reach (section 25.2); a next-level pointer names only a
/// page-table page; and each half of the address space holds only its own
/// kind of mapping. Shadow-stack control-flow write authority counts as write
/// authority for the backing-page role even though ordinary stores cannot use
/// the mapping. Such control-flow memory also has an exact owner: user control
/// stacks only ordinary anonymous backing and kernel control stacks only
/// kernel-data backing. AArch64 control-flow permission indices additionally
/// require exact machine-wide FEAT_GCS evidence. AArch64 tagged normal memory
/// likewise has exact
/// backing ownership: user translations carry the tagged-memory contract of
/// ordinary anonymous backing, while kernel translations carry it for kernel
/// data only. Supervisor device memory on x64 and rv64 is also bound to the
/// constructors' non-global hot-plug lifetime. Every x64 leaf or branch that
/// names protected record or translation-table memory carries the exact
/// memory-encryption context of that protected memory; the metadata is part
/// of the memory's identity, not an optional access attribute. `entryIndex`
/// is the exact slot inside the table page when the writing composition knows
/// it; protected-data production writes always supply it. In particular an
/// x64 user root's lower slots and imported kernel-half slots have different
/// exact branch vocabularies, an aarch64 root's used cells are sparse exact
/// positions of the user range, input width and kernel range, and an
/// aarch64 contiguous hint's frame number has exact positional agreement
/// with its final-table slot. Omitting the evidence keeps the weaker union
/// only for legacy or inspection-shaped callers.
public func pageTableEntryWriteAllowed(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
  space: PageTableSpace,
  targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
  format: ProtectedPageTableFormat? = nil,
  entryIndex: UInt16? = nil
) -> Bool {
  guard
    let decoded = decodePageTableEntry(
      word, architecture: architecture, depthFromLeaf: depthFromLeaf,
      space: space, format: format, entryIndex: entryIndex)
  else { return false }
  let activeFormat = format ?? .base(for: architecture)
  switch decoded {
  case .notPresent:
    return true
  case .table(let physicalAddress):
    guard targetRole(physicalAddress, pageTableByteCount(architecture)) == .pageTable
    else { return false }
    // A page-table branch names protected translation-table memory in the
    // same encryption context as every other access to that memory. On x64
    // the branch's C-bit or KeyID selects the context hardware uses for the
    // child table walk itself; without an exact match the walker reads
    // plaintext as ciphertext, ciphertext as plaintext or another key's
    // memory even though the reduced frame number is correct.
    if architecture == .x64 {
      return x64ProtectedMemoryEncryptionMatches(word, format: activeFormat)
    }
    return true
  case .leaf(let leaf):
    let user = leaf.userAccessible || leaf.userExecutable
    guard user == (space == .user) else { return false }
    // A user translation belongs to one address-space identifier. If it is
    // global it can survive the root switch into another process and continue
    // to authorize the old process's frame at the same virtual address. The
    // inversion is exact on aarch64: its user constructors set nG and its
    // shared kernel-half constructors leave nG clear, so a kernel leaf that
    // is ASID-tagged is also outside Tarwin's encoding vocabulary. x64 and
    // rv64 have an explicit kernel-global composition choice, but it remains
    // forbidden for every user leaf.
    switch architecture {
    case .aarch64:
      guard leaf.global != user else { return false }
    case .x64, .rv64:
      guard !(user && leaf.global) else { return false }
    }
    guard !(leaf.writable && (leaf.userExecutable || leaf.kernelExecutable)) else { return false }
    guard let role = targetRole(leaf.physicalAddress, leaf.byteCount) else { return false }
    // Control-flow memory has exact backing ownership as well as exact bits.
    // A user control stack is private ordinary anonymous memory; a kernel
    // control stack is kernel data. Guest RAM, immutable code, device memory
    // and protected table/record frames never become mutable return state
    // merely because the architectural control-flow encoding is otherwise
    // shaped correctly.
    if leaf.controlFlowWritable {
      guard role == (user ? PageRole.anonymous : PageRole.kernelData) else { return false }
    }
    // Nonzero aarch64 kernel POIndex and x64 supervisor protection-key values
    // are not alternate spellings of ordinary kernel memory. They are the
    // write-protection ownership key of the protected-data run. The exact
    // keyed publication is a supervisor, writable, never-executable ordinary
    // write-back leaf over protected records or page-table memory; the closed
    // key/overlay is what removes write authority outside the gate. A nonzero
    // key without exact composition evidence, the wrong numeric key, ordinary
    // kernel backing, a read-only or executable leaf, or a non-write-back
    // memory type is therefore foreign ownership evidence rather than a
    // harmless protection hint. User-half PKU/POIndex values are deliberately
    // outside this rule: those indices are user architectural state.
    let protectedStorageRole = role == .pageTable || role == .protectedRecord
    // Every access to protected storage, not only the keyed writable
    // publication, must name the same encryption context. A read-only
    // inspection leaf with the wrong C-bit or KeyID does not inspect the
    // protected bytes: it interprets another encryption context at the same
    // reduced data frame. The keyed checks below therefore no longer carry a
    // separate encryption special case.
    if architecture == .x64 && protectedStorageRole {
      guard x64ProtectedMemoryEncryptionMatches(word, format: activeFormat)
      else { return false }
    }
    var keyedProtectedStorage = false
    if architecture == .aarch64 && !user {
      let overlayIndex = UInt8((word >> 60) & 7)
      if overlayIndex != 0 {
        // Only the ordinary kernel read-write permission shape is the keyed
        // protected-memory publication. In the guarded layout index 9 is a
        // kernel guarded control stack: its control-flow stores count as
        // write authority for backing policy, but they are not the port's
        // ordinary writable mapping. Direct-layout writable-clean DBM kernel
        // encodings are already refused as foreign dirty ownership above.
        let permissionIndex = (bit(word, 54) ? 8 : 0) | (bit(word, 53) ? 4 : 0)
          | (bit(word, 51) ? 2 : 0) | (bit(word, 6) ? 1 : 0)
        let ordinaryWritable = activeFormat.aarch64PermissionIndirection
          ? permissionIndex == 12
          : !bit(word, 7)
        guard overlayIndex == activeFormat.aarch64ProtectedOverlayIndex,
          protectedStorageRole, ordinaryWritable, !leaf.kernelExecutable,
          leaf.memoryAttribute == 0
        else { return false }
        keyedProtectedStorage = true
      }
    }
    if architecture == .x64 && !user {
      let protectionKey = UInt8((word >> 59) & 0xF)
      if protectionKey != 0 {
        // CET's W-clear/D-set leaf is control-flow write authority, not the
        // ordinary writable mapping the keyed port publishes.
        guard protectionKey == activeFormat.x64ProtectedSupervisorKey,
          protectedStorageRole, bit(word, 1), !leaf.kernelExecutable,
          leaf.memoryAttribute == 0
        else { return false }
        keyedProtectedStorage = true
      }
    }
    // x64 bit 11 is the memory manager's explicit ownership mark for exact
    // machine dirty evidence. It has the same ordinary user-data backing
    // boundary as rv64 bit 8: anonymous memory, not guest RAM or an immutable
    // or kernel-owned frame that never entered writeback/copy-out ownership.
    // Without the mark, a writable user leaf is untracked whatever its
    // backing. In an untracked composition the translation format publishes
    // every writable user leaf in the conservative already-dirty form —
    // anonymous data, guest RAM and device objects alike — because
    // publication itself is the last certain write observation, hardware
    // never clears the bit, and the only re-arming edit is defined for a
    // marked leaf. Once dirty tracking is exact machine composition evidence
    // the same unmarked form is foreign over anonymous memory: the format
    // tracks writable memory-object user leaves outside the device cache
    // policy. Guest RAM is not memory-object writeback/copy-out ownership,
    // and device-policy memory is deliberately outside dirty tracking; both
    // keep the conservative untracked lifecycle. Because x64 uncached and
    // device object policies share the UC encoding, that one memory type
    // cannot prove which positive rule applies in a single word. Dirty
    // sealing clears the
    // write bit and the dirty bit together because the W-clear/D-set pair is
    // the shadow-stack encoding, and a protection downgrade constructs its
    // read-only replacement whole rather than carrying dirty evidence across.
    // A writable unmarked user leaf with D clear is therefore foreign state
    // in every backing role, not live conservative evidence and not exact
    // clean evidence. The control-flow W-clear/D-set encoding is outside this
    // ordinary writable data lifecycle, and supervisor publication is outside
    // it as well: kernel constructors publish writable leaves with D clear
    // and hardware alone sets it, so both values remain live kernel state.
    if architecture == .x64 {
      if bit(word, 11) {
        guard role == .anonymous else { return false }
      } else if user, bit(word, 1) {
        guard bit(word, 6) else { return false }
        if activeFormat.x64DirtyTracking {
          guard role != .anonymous || leaf.memoryAttribute == 3 else { return false }
        }
      }
    }
    // In the direct layout an aarch64 leaf with DBM set is in the same
    // memory-manager dirty-data lifecycle. It is writable authority even when
    // the clean form is stored, so role exactness cannot wait for the first
    // hardware or software write. Anonymous memory is the user-reachable
    // ordinary-data role in that lifecycle; guest RAM and immutable or
    // kernel-owned frames never become writeback evidence this way.
    if architecture == .aarch64 && !activeFormat.aarch64PermissionIndirection {
      if word & (UInt64(1) << 51) != 0 {
        guard role == .anonymous else { return false }
      } else if activeFormat.aarch64DirtyTracking, user, leaf.writable {
        // In a tracked direct-layout composition every writable memory-object
        // user leaf outside the device cache policy carries DBM. An unmarked
        // writable leaf over ordinary memory-object backing is not a weaker
        // spelling of the same mapping there; guest RAM is outside
        // memory-object writeback ownership and device-policy memory is
        // deliberately untracked.
        guard role != .anonymous || leaf.memoryAttribute == 1 else { return false }
      }
    }
    // rv64's dirty-tracking marker is ordinary data ownership, not merely a
    // user/non-executable encoding. A signed or sealed code frame can be
    // mapped read-only for inspection, but it was never writable data whose
    // writeback lifecycle the memory manager may own. Anonymous memory is the
    // user-reachable ordinary-data role in that lifecycle. As on x64, an
    // unmarked writable user leaf is untracked whatever its backing. In an
    // untracked composition the translation format publishes every writable
    // user leaf in the conservative already-dirty form — anonymous data,
    // guest RAM and device objects alike — because publication itself is the
    // last certain write observation, hardware never clears D, and the only
    // re-arming edit is defined for a marked leaf. Once dirty tracking is
    // exact machine composition evidence the same unmarked form is foreign
    // over anonymous memory: the format tracks writable memory-object user
    // leaves outside the device cache policy. Guest RAM is not memory-object
    // writeback/copy-out ownership, and device-policy memory is deliberately
    // outside dirty tracking; both keep the conservative untracked lifecycle.
    // A writable unmarked user leaf with D clear
    // is therefore foreign state in every backing role, not live conservative
    // evidence and not exact clean evidence. The write-without-read
    // shadow-stack encoding is control-flow memory, not ordinary writable
    // data, and is outside this publication rule.
    if architecture == .rv64 {
      if bit(word, 8) {
        guard role == .anonymous else { return false }
      } else if user, bit(word, 1), bit(word, 2) {
        guard bit(word, 7) else { return false }
        if activeFormat.rv64DirtyTracking {
          guard role != .anonymous || leaf.memoryAttribute == 2 else { return false }
        }
      }
    }
    // Tarwin's x64 encrypted-memory constructors never encrypt device MMIO:
    // encryption is a memory-semantic alias, not a device access control.
    // Other roles' encryption domains are composition policy carried by the
    // translation builders, but this cross-domain case is never admissible.
    if leaf.memoryEncrypted && role == .deviceMemory { return false }
    if role == .deviceMemory {
      // Device memory is not ordinary RAM with a different owner. Its exact
      // architectural memory type suppresses cacheable, speculative and
      // weakly ordered access to registers: Device-nGnRE on aarch64, UC on
      // x64 and PBMT=IO on rv64. A cacheable or merely non-cacheable mapping
      // of the same frame is a different hardware access contract and is not
      // admitted as device memory.
      let deviceAttribute: UInt8
      switch architecture {
      case .aarch64: deviceAttribute = 1
      case .x64: deviceAttribute = 3
      case .rv64: deviceAttribute = 2
      }
      guard leaf.memoryAttribute == deviceAttribute else { return false }
      // x64 and rv64 publish supervisor device mappings explicitly without
      // the global bit: hot-plug and remapping must not leave a device frame
      // reachable through a stale translation after the root that authorized
      // it is gone. The bit is therefore ownership evidence here, not a
      // generic kernel-global composition choice. aarch64 has the opposite
      // exact split already enforced above: every user leaf is ASID-tagged
      // and every shared kernel-half leaf is global.
      if !user && (architecture == .x64 || architecture == .rv64) {
        guard !leaf.global else { return false }
      }
    }
    // Kernel RAM has only the memory-type encodings its constructors
    // publish. Every architecture uses ordinary write-back memory for the
    // kernel's own data; aarch64 additionally has tagged normal memory when
    // exact machine evidence admits the tagged kernel heap/direct-map form.
    // The object-policy non-cacheable and write-combining selectors exist for
    // user memory objects, while the device selectors belong to device
    // backing; none is a kernel-data constructor encoding. Device apertures,
    // DMA object backing and user memory objects keep their own backing-role
    // rules, so this is not a claim that those selectors are malformed in the
    // abstract.
    if !user && role == .kernelData {
      switch architecture {
      case .aarch64:
        guard leaf.memoryAttribute == 0 || leaf.memoryAttribute == 4 else { return false }
      case .x64, .rv64:
        guard leaf.memoryAttribute == 0 else { return false }
      }
    }
    // AArch64 tagged normal memory is not merely another cache-policy
    // spelling. It carries allocation-tag ownership: user translations use it
    // only for the anonymous/clone frames a process class publishes as tagged
    // memory, and kernel translations use it for kernel data such as the
    // tagged heap's direct-map backing. Guest RAM, device memory, immutable
    // code and protected control memory have no such tag-owner pairing in
    // Tarwin's translation constructors. The immutable roles are already
    // confined to write-back memory below; this rule gives the ordinary-data
    // side the same exact backing boundary rather than letting a foreign word
    // attach tag side effects to memory whose owner never published them.
    if architecture == .aarch64 && leaf.memoryAttribute == 4 {
      guard role == (user ? PageRole.anonymous : PageRole.kernelData) else { return false }
    }
    // Immutable code, protected control data and translation tables are
    // ordinary write-back memory on every architecture. The hardware access
    // contract of those frames is not a cache policy a caller may choose:
    // instruction fetch, page-table walking and the gate's own record and
    // table access are defined over ordinary cacheable memory, and no Tarwin
    // constructor publishes a device, non-cacheable, write-combining or
    // tagged selector for them. A non-write-back leaf over such a frame is
    // therefore foreign memory-ordering ownership evidence, not a variant of
    // the same mapping. The write-back selector is zero in every
    // architecture profile: aarch64 MAIR index 0, x64 PAT index 0 and rv64
    // PBMT=PMA. Ordinary user and guest data roles are outside this rule:
    // object cache policy remains a composition decision for anonymous and
    // guest frames. Kernel data has its own exact backing rule immediately
    // above, including the aarch64 direct map's evidenced tagged form.
    switch role {
    case .signedImageCode, .sealedCompileCode, .kernelCode, .pageTable,
      .protectedRecord:
      guard leaf.memoryAttribute == 0 else { return false }
    case .anonymous, .kernelData, .guestRam, .deviceMemory:
      break
    }
    if leaf.kernelExecutable {
      guard !user, role == .kernelCode else { return false }
    }
    // The keyed protected-storage leaf is deliberately writable in its base
    // permissions even though the generic page-table/protected-record role
    // rule forbids ordinary writable mappings of those frames. Its exact
    // nonzero key and closed machine register are the write boundary; the
    // checks above have already tied that key, backing, privilege, memory
    // type and non-executable shape together.
    if keyedProtectedStorage { return true }
    return mappingAllowed(
      role,
      MappingRights(
        writable: leaf.writable,
        executable: user ? leaf.userExecutable : leaf.kernelExecutable,
        user: user))
  }
}

extension GatedWriter {
  /// Store one page-table entry through the gate. The word is validated from
  /// its hardware encoding inside the masked, alias-open window, and `store`
  /// receives exactly the validated word, so the checked value and the
  /// written value cannot differ. `format` is the machine translation-format
  /// evidence used for that validation. `entryIndex` is the exact slot of the
  /// entry inside its table page when the caller knows it; positional
  /// evidence distinguishes x64 root halves, confines aarch64 root branches
  /// to the exact input-width and address-range slots constructors use and
  /// binds aarch64 contiguous hints to their group position, while omitting
  /// it keeps the inspection union described on `pageTableEntryWriteAllowed`.
  public mutating func writePageTableEntry<InterruptState>(
    _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
    format: ProtectedPageTableFormat? = nil,
    entryIndex: UInt16? = nil,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    write(
      validate: {
        pageTableEntryWriteAllowed(
          word, architecture: architecture, depthFromLeaf: depthFromLeaf,
          space: space, targetRole: targetRole, format: format, entryIndex: entryIndex)
      },
      maskInterrupts: maskInterrupts,
      openAlias: openAlias,
      writeBytes: { store(word) },
      closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
  }
}
