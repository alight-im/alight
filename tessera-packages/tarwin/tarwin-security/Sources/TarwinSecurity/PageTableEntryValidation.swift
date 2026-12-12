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

  private init(
    uncheckedHostAddressBits hostAddressBits: UInt8, dataAddressBits: UInt8,
    encryptionMetadataMask: UInt64
  ) {
    self.hostAddressBits = hostAddressBits
    self.dataAddressBits = dataAddressBits
    self.encryptionMetadataMask = encryptionMetadataMask
  }

  /// The narrowest unencrypted profile. With no machine width evidence this
  /// is the fail-closed geometry: addresses at or above 4 GiB are refused
  /// rather than assumed representable.
  public static let minimumUnencrypted = Self(
    uncheckedHostAddressBits: 32, dataAddressBits: 32, encryptionMetadataMask: 0)

  /// The architectural maximum unencrypted width. This constant only names a
  /// geometry; it is valid evidence only when the machine really has a
  /// 52-bit unencrypted physical-address implementation.
  public static let architecturalMaximumUnencrypted = Self(
    uncheckedHostAddressBits: 52, dataAddressBits: 52, encryptionMetadataMask: 0)

  /// Unencrypted x64 physical addressing of exactly `hostAddressBits` bits.
  public init?(hostAddressBits: UInt8) {
    guard hostAddressBits >= 32, hostAddressBits <= 52 else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = hostAddressBits
    encryptionMetadataMask = 0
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
  }
}

/// The active translation format for whose entries a write is being checked.
///
/// The format is machine evidence, not a caller preference. A table built for
/// one format is not a table of another: aarch64's 52-bit FEAT_LPA2 format
/// moves output-address and shareability bits, x64 LA57 changes the number of
/// walk levels, and rv64 Sv57 adds one walk level. Optional encodings are
/// likewise evidence: x64 1 GiB leaves exist only where the processor has
/// them, aarch64 leaf bits [62:60] are a POIndex only with FEAT_S1POE, and
/// rv64 PTE bits 60:59 are nonzero-reserved unless the machine has
/// Svrsw60t59b.
///
/// The constructors fix every fact for their architecture. Callers that do
/// not pass a format receive the unconditional base profile: aarch64 48-bit
/// descriptors with direct permissions, x64 four-level paging without 1 GiB
/// leaves and with only 32-bit unencrypted physical addressing, and Sv48
/// without extended software bits. Omitting evidence
/// therefore fails closed for a format or feature that has not been proved,
/// never open.
public struct ProtectedPageTableFormat: Equatable, Sendable {
  public let architecture: CpuArchitecture
  let aarch64LPA2: Bool
  let aarch64PermissionIndirection: Bool
  let aarch64KernelPermissionOverlay: Bool
  let aarch64UserPermissionOverlay: Bool
  let aarch64TableAccessFlag: Bool
  let aarch64TaggedMemory: Bool
  let x64LA57: Bool
  let x64Page1GiB: Bool
  let x64Addressing: X64PageTableAddressing
  let x64UserProtectionKeys: Bool
  let x64SupervisorProtectionKeys: Bool
  let rv64Sv57: Bool
  let rv64ExtendedSoftwareBits: Bool

  private init(
    architecture: CpuArchitecture, aarch64LPA2: Bool = false,
    aarch64PermissionIndirection: Bool = false,
    aarch64KernelPermissionOverlay: Bool = false,
    aarch64UserPermissionOverlay: Bool = false,
    aarch64TableAccessFlag: Bool = false, aarch64TaggedMemory: Bool = false,
    x64LA57: Bool = false, x64Page1GiB: Bool = false,
    x64Addressing: X64PageTableAddressing = .minimumUnencrypted,
    x64UserProtectionKeys: Bool = false, x64SupervisorProtectionKeys: Bool = false,
    rv64Sv57: Bool = false, rv64ExtendedSoftwareBits: Bool = false
  ) {
    self.architecture = architecture
    self.aarch64LPA2 = aarch64LPA2
    self.aarch64PermissionIndirection = aarch64PermissionIndirection
    self.aarch64KernelPermissionOverlay = aarch64KernelPermissionOverlay
    self.aarch64UserPermissionOverlay = aarch64UserPermissionOverlay
    self.aarch64TableAccessFlag = aarch64TableAccessFlag
    self.aarch64TaggedMemory = aarch64TaggedMemory
    self.x64LA57 = x64LA57
    self.x64Page1GiB = x64Page1GiB
    self.x64Addressing = x64Addressing
    self.x64UserProtectionKeys = x64UserProtectionKeys
    self.x64SupervisorProtectionKeys = x64SupervisorProtectionKeys
    self.rv64Sv57 = rv64Sv57
    self.rv64ExtendedSoftwareBits = rv64ExtendedSoftwareBits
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
  public static func aarch64(
    lpa2: Bool, permissionIndirection: Bool, hardwareTableAccessFlag: Bool = false,
    kernelPermissionOverlay: Bool = false, userPermissionOverlay: Bool = false,
    taggedMemory: Bool = false
  ) -> Self {
    Self(
      architecture: .aarch64, aarch64LPA2: lpa2,
      aarch64PermissionIndirection: permissionIndirection,
      aarch64KernelPermissionOverlay: kernelPermissionOverlay,
      aarch64UserPermissionOverlay: userPermissionOverlay,
      aarch64TableAccessFlag: hardwareTableAccessFlag,
      aarch64TaggedMemory: taggedMemory)
  }

  /// x64 paging. `la57` is exact machine-wide evidence for the active
  /// five-level regime; `page1GiB` is exact processor evidence for 1 GiB
  /// leaves. `addressing` is exact host-width and memory-encryption geometry;
  /// its conservative default is 32-bit unencrypted addressing rather than an
  /// assumption that every architected address bit exists on this machine.
  /// The protection-key booleans are exact machine-wide PKU/PKS admission
  /// evidence; a nonzero key of the corresponding privilege class is reserved
  /// without it.
  public static func x64(
    la57: Bool, page1GiB: Bool,
    addressing: X64PageTableAddressing = .minimumUnencrypted,
    userProtectionKeys: Bool = false, supervisorProtectionKeys: Bool = false
  ) -> Self {
    Self(
      architecture: .x64, x64LA57: la57, x64Page1GiB: page1GiB,
      x64Addressing: addressing, x64UserProtectionKeys: userProtectionKeys,
      x64SupervisorProtectionKeys: supervisorProtectionKeys)
  }

  /// RISC-V first-stage paging. `sv57` is exact evidence that the active SATP
  /// mode is Sv57 rather than Sv48. `extendedSoftwareBits` is machine-wide
  /// Svrsw60t59b evidence; without it PTE bits 60:59 remain nonzero-reserved.
  /// Svpbmt, Svnapot and Zicfiss are mandatory Tarwin rv64 features and are
  /// therefore part of both profiles rather than optional inputs.
  public static func rv64(sv57: Bool, extendedSoftwareBits: Bool) -> Self {
    Self(
      architecture: .rv64, rv64Sv57: sv57,
      rv64ExtendedSoftwareBits: extendedSoftwareBits)
  }

  static func base(for architecture: CpuArchitecture) -> Self {
    switch architecture {
    case .aarch64: return .aarch64(lpa2: false, permissionIndirection: false)
    case .x64: return .x64(la57: false, page1GiB: false)
    case .rv64: return .rv64(sv57: false, extendedSoftwareBits: false)
    }
  }

  func matches(_ architecture: CpuArchitecture) -> Bool {
    self.architecture == architecture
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
    global: Bool = false, branchTargetGuarded: Bool = false
  ) {
    self.physicalAddress = physicalAddress
    self.byteCount = byteCount
    self.writable = writable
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
  /// The entry translates nothing. Storing it only removes authority.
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
  format: ProtectedPageTableFormat
) -> DecodedPageTableEntry? {
  guard depth <= 3 else { return nil }
  guard bit(word, 0) else { return .notPresent }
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
  // feature. The overlay can only restrict the leaf's own permissions, never
  // add authority, so the exact index does not weaken the backing-page role
  // decision made from those base permissions. Bit 5 is the output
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
    let accessFlag = bit(word, 10) ? UInt64(1) << 10 : 0
    let encodedOutput = aarch64EncodedOutputBits(output, lpa2: format.aarch64LPA2)
    guard (encodedOutput | 3 | accessFlag) == word else { return nil }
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
  }
  // BTI is mandatory in Tarwin's aarch64 machine profile. Every executable
  // leaf carries the guarded-page bit so an indirect branch must land on a
  // BTI, and no non-executable leaf carries a foreign control-flow marker.
  // The rule is identical under direct and permission-indirect permissions:
  // bit 50 is outside the PIIndex in both layouts.
  guard bit(word, 50) == (userExecutable || kernelExecutable) else { return nil }
  return .leaf(
    PageTableLeaf(
      physicalAddress: output, byteCount: byteCount,
      writable: writable, userAccessible: userAccessible,
      userExecutable: userExecutable, kernelExecutable: kernelExecutable,
      memoryAttribute: memoryAttribute, global: !bit(word, 11),
      branchTargetGuarded: bit(word, 50)))
}

/// x64 paging entry. Depth 0 is the page table, 1 the page directory, 2 the
/// directory-pointer table, 3 and (only in LA57) 4 the upper levels.
private func decodeX64(
  _ word: UInt64, _ depth: UInt8, format: ProtectedPageTableFormat
) -> DecodedPageTableEntry? {
  guard depth <= (format.x64LA57 ? 4 : 3) else { return nil }
  guard bit(word, 0) else { return .notPresent }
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
      return .table(physicalAddress: output)
    }
    guard depth == 1 || format.x64Page1GiB else { return nil }
    byteCount = depth == 1 ? 2 << 20 : 1 << 30
    // Bit 12 of a large entry is its memory-type bit; the output-address
    // bits below the page size are reserved and must be zero.
    guard output & (byteCount - 1) & ~UInt64(0x1000) == 0 else { return nil }
  default:
    // The page-size bit is reserved in the upper levels.
    guard !large, protectionKeyBits == 0 else { return nil }
    return .table(physicalAddress: output)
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
  let memoryEncrypted = word & addressing.encryptionMetadataMask != 0
  // With SMEP mandatory (section 5.1) the kernel never executes a
  // user-accessible page, and user mode never reaches a supervisor page.
  return .leaf(
    PageTableLeaf(
      physicalAddress: output & ~(byteCount - 1), byteCount: byteCount,
      writable: bit(word, 1) || controlFlowWritable, userAccessible: user,
      userExecutable: user && executable, kernelExecutable: !user && executable,
      memoryEncrypted: memoryEncrypted, memoryAttribute: memoryAttribute,
      global: bit(word, 8)))
}

/// RISC-V Sv48/Sv57 entry with mandatory Svpbmt, Svnapot and Zicfiss. Depth
/// 0 is the 4 KiB level. Sv57 alone has depth 4. Bits 58:54 are always
/// reserved; bits 60:59 are nonzero-reserved without machine-wide
/// Svrsw60t59b evidence and leaf-local software metadata with it.
private func decodeRV64(
  _ word: UInt64, _ depth: UInt8, format: ProtectedPageTableFormat
) -> DecodedPageTableEntry? {
  guard depth <= (format.rv64Sv57 ? 4 : 3) else { return nil }
  guard bit(word, 0) else { return .notPresent }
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
  let executable = bit(word, 3)
  let user = bit(word, 4)
  let frame = (word >> 10) & 0x0000_0FFF_FFFF_FFFF
  if !readable && !writable && !executable {
    // A pointer to the next level: the last level cannot hold one, and the
    // user, accessed, dirty, memory-type, metadata and contiguous bits are
    // reserved or have no owner in a branch entry.
    guard depth > 0, !user, !bit(word, 6), !bit(word, 7), memoryType == 0,
      extendedMetadata == 0, !contiguous
    else { return nil }
    return .table(physicalAddress: frame << 12)
  }
  if writable && !readable {
    // Zicfiss gives the W-without-R final-level encoding to shadow-stack
    // memory. The W+X-without-R encoding remains reserved, and the
    // shadow-stack encoding is not defined for a large or NAPOT leaf level.
    guard depth == 0, !executable else { return nil }
  } else {
    // No other write-without-read encoding exists. Execute-only and
    // read/execute combinations remain architectural leaf permissions.
    guard readable || !writable else { return nil }
  }
  var byteCount = UInt64(4_096) << (9 * UInt64(depth))
  var base = frame
  if contiguous {
    // The only defined contiguous range is 64 KiB at the last level.
    guard depth == 0, frame & 0xF == 0x8 else { return nil }
    byteCount = 65_536
    base = frame & ~UInt64(0xF)
  } else {
    guard frame & ((UInt64(1) << (9 * UInt64(depth))) - 1) == 0 else { return nil }
  }
  // Supervisor mode never executes a user page; user mode reaches only
  // user pages.
  return .leaf(
    PageTableLeaf(
      physicalAddress: base << 12, byteCount: byteCount, writable: writable,
      userAccessible: user, userExecutable: user && executable,
      kernelExecutable: !user && executable, memoryAttribute: UInt8(memoryType),
      global: bit(word, 5)))
}

/// Decode the word about to be stored into a translation table.
/// `depthFromLeaf` is 0 for the last-level table and grows toward the root.
/// Nil means the encoding is reserved or is one Tarwin never produces in the
/// evidenced machine format. `space` is the half whose table the word belongs
/// to when feature evidence is half-specific; omitting it decodes the union
/// of the two halves and is for inspection, not a write decision.
///
/// `format` must describe the same architecture as `architecture`; a mismatch
/// is malformed evidence and refuses the write. Omitting it selects the
/// unconditional base profile documented on `ProtectedPageTableFormat`.
public func decodePageTableEntry(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
  space: PageTableSpace? = nil,
  format: ProtectedPageTableFormat? = nil
) -> DecodedPageTableEntry? {
  let activeFormat = format ?? .base(for: architecture)
  guard activeFormat.matches(architecture) else { return nil }
  switch architecture {
  case .aarch64: return decodeAArch64(word, depthFromLeaf, space: space, format: activeFormat)
  case .x64: return decodeX64(word, depthFromLeaf, format: activeFormat)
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
/// the mapping.
public func pageTableEntryWriteAllowed(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
  space: PageTableSpace,
  targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
  format: ProtectedPageTableFormat? = nil
) -> Bool {
  guard
    let decoded = decodePageTableEntry(
      word, architecture: architecture, depthFromLeaf: depthFromLeaf,
      space: space, format: format)
  else { return false }
  switch decoded {
  case .notPresent:
    return true
  case .table(let physicalAddress):
    return targetRole(physicalAddress, pageTableByteCount(architecture)) == .pageTable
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
    }
    if leaf.kernelExecutable {
      guard !user, role == .kernelCode else { return false }
    }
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
  /// evidence used for that validation.
  public mutating func writePageTableEntry<InterruptState>(
    _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
    format: ProtectedPageTableFormat? = nil,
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
          space: space, targetRole: targetRole, format: format)
      },
      maskInterrupts: maskInterrupts,
      openAlias: openAlias,
      writeBytes: { store(word) },
      closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
  }
}
