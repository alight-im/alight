import KCore

// MAIR index assignment for object cache policies: 0 = normal WB (0xff),
// 1 = Device-nGnRE (0x04) for device memory, 2 = normal non-cacheable (0x44)
// for write combining, 3 = normal non-cacheable (0x44) for uncached ordinary
// RAM. Write combining has no architected arm64 memory type; non-cacheable
// normal memory is the weakest normal type and the only merger-tolerant
// encoding short of device memory. Write-combining and uncached therefore
// share a memory type but keep separate indices, so exact encoding comparison
// still sees the object-policy mutation even though the hardware type is the
// same.
public let armCacheMair: UInt64 = 0x0000_0000_4444_04ff

// MAIR index 4 is the architected normal tagged write-back memory type
// (0xf0). It is programmed only by a composition that has proved FEAT_MTE2
// machine-wide; before that proof the encoding is not a usable memory type.
// Tag-capable user heap and kernel-heap leaves select this index rather than
// inventing a second cache policy: tagging is memory-type evidence on aarch64,
// not an ordering or cacheability policy shared with x64/rv64.
public let armTaggedCacheMair: UInt64 = 0x0000_00f0_4444_04ff
public let armTaggedMemoryAttrIndex: UInt64 = 4

@_semantics("tarwin.context.any")
public func armCacheAttrIndex(_ policy: MemoryCachePolicy) -> UInt64 {
  switch policy {
  case .writeBack: return 0
  case .device: return 1
  case .writeCombining: return 2
  case .uncached: return 3
  }
}

/// The stage-one descriptor format of a translation regime with the 16 KiB
/// granule. It is a property of the regime, the same in both halves and at
/// every level, fixed by TCR_ELx.DS when translation is turned on: tables
/// built in one format are not tables of the other.
public enum ArmDescriptorFormat: UInt8, Equatable, Sendable {
  /// TCR_ELx.DS clear: output addresses below 2^48 in bits [47:14], the
  /// shareability of a leaf in its bits [9:8], no block above level two.
  case bits48
  /// TCR_ELx.DS set (FEAT_LPA2): output addresses below 2^52, with bits
  /// [49:14] in place and bits [51:50] in descriptor bits [9:8]; a leaf has
  /// no shareability field (TCR_ELx.SH0 and SH1 give it), and level one has
  /// a 64 GiB block.
  case bits52

  /// One past the largest output address a descriptor can hold.
  @_semantics("tarwin.context.any")
  public var physicalLimit: UInt64 { self == .bits52 ? 1 << 52 : 1 << 48 }

  /// Bits [9:8] and the address bits of a descriptor naming `pa`, which the
  /// caller has checked against the alignment of its level and
  /// `physicalLimit`. `shareability` is the two-bit field of a 48-bit leaf
  /// and is not encoded in the 52-bit format.
  @_semantics("tarwin.context.any")
  func addressBits(_ pa: UInt64, shareability: UInt64) -> UInt64 {
    switch self {
    case .bits48: return pa | shareability << 8
    case .bits52: return pa & ((1 << 50) - 1) | (pa >> 50) << 8
    }
  }

  /// The output address a valid descriptor holds, to the 16 KiB frame.
  @_semantics("tarwin.context.any")
  public func outputAddress(_ descriptor: UInt64) -> UInt64 {
    switch self {
    case .bits48: return descriptor & ((1 << 48) - 1) & ~0x3fff
    case .bits52:
      return descriptor & ((1 << 50) - 1) & ~0x3fff | ((descriptor >> 8) & 3) << 50
    }
  }
}

/// Span of one level-one entry, and the size of the level-one block the
/// 52-bit format has: 64 GiB.
public let armBlock64GiBSize: UInt64 = 64 * 1024 * 1024 * 1024

// EL1&0 stage-1 final-level user page, 16 KiB granule. `lpa2` selects the
// 52-bit descriptor format of a regime with TCR_ELx.DS set; a descriptor of
// one format must never be stored in a table of the other, where bits [9:8]
// mean something else. The cache policy selects the MAIR index in descriptor
// bits [4:2].
@_semantics("tarwin.context.any")
public func armUserPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  let format: ArmDescriptorFormat = lpa2 ? .bits52 : .bits48
  if (write && execute) || (pa & 0x3fff) != 0 || pa >= format.physicalLimit { return 0 }
  let ap: UInt64 = write ? 0x40 : 0xc0
  let uxn: UInt64 = execute ? 0 : (UInt64(1) << 54)
  let attr = armCacheAttrIndex(cachePolicy) << 2
  return format.addressBits(pa, shareability: 3) | 3 | ap | 0x400 | 0x800 | attr
    | (UInt64(1) << 53) | uxn
}

// MAIR index 0 = normal WB form of armUserPageCached.
@_semantics("tarwin.context.any")
public func armUserPage(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  armUserPageCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: .writeBack)
}

/// A tagged-normal-write-back final-level user page. Tagged memory is exact:
/// it is not a device, noncacheable or write-combining mapping, so the only
/// valid base policy is write-back and the AttrIndx field is replaced with
/// the tagged-memory index. This constructor performs no MTE feature proof;
/// composition must require machine-wide FEAT_MTE2 before publishing it.
@_semantics("tarwin.context.any")
public func armUserTaggedPage(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  let page = armUserPage(pa, write: write, execute: execute, lpa2: lpa2)
  guard page != 0 else { return 0 }
  return (page & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// Whether a published leaf is a tagged-normal-memory translation. This is
/// deliberately independent of cache-policy matching: index four has different
/// tag-storage side effects and is never interchangeable with ordinary WB.
@_semantics("tarwin.context.any")
public func armStageOneLeafIsTaggedMemory(_ leaf: UInt64) -> Bool {
  leaf & 1 != 0 && (leaf >> 2) & 7 == armTaggedMemoryAttrIndex
}

/// Tarwin §13.2's 32 MiB level-two block granularity for the 16 KiB granule.
/// A level-two block covers 2^11 final-level pages of 2^14 bytes.
public let armBlock32MiBSize: UInt64 = 32 * 1024 * 1024
/// Span of one level-two table: 2,048 blocks of 32 MiB. The direct map
/// spends one 16 KiB table page per 64 GiB of physical memory.
public let armLevel2TableSpan: UInt64 = 64 * 1024 * 1024 * 1024
public let armContiguous2MiBSize: UInt64 = 2 * 1024 * 1024
public let armContiguous2MiBPageCount = 128

/// Privileged read-write, non-executable level-two block for Tarwin §13.14's
/// direct map: 32 MiB with the mandatory 16 KiB granule. The architecture
/// has a level-one (64 GiB) block for this granule only in the FEAT_LPA2
/// descriptor format (TCR_ELx.DS set); in the 48-bit format this package
/// programs, a block encoding at level one is reserved and faults, so the
/// direct map is built from level-two blocks (decision AA-043). Bit zero
/// alone is the block descriptor type; AttrIndx zero selects normal
/// write-back memory in `armCacheMair`, while inner shareability and AF use
/// the same leaf encodings as small kernel pages. PXN and UXN are both set
/// under direct permissions, and select the privileged-RW PIIndex under the
/// guarded permission-indirection layout. No writable-executable,
/// user-accessible or device-memory form exists. Physical frame zero is a
/// legitimate frame here: unlike a null optional address, a valid descriptor
/// remains nonzero because its type and attribute bits are set.
@_semantics("tarwin.context.any")
public func armKernelDirectMapBlock32MiB(_ pa: UInt64) -> UInt64 {
  armKernelBlock32MiB(pa, access: .data)
}

/// The 64 GiB level-one block of the direct map in a FEAT_LPA2 regime
/// (Tarwin §13.2): privileged read-write, never executable, normal
/// write-back memory, or tagged normal memory with `tagged`. The 48-bit
/// format has no such block, so there is no format parameter: zero refuses
/// a frame that is not 64 GiB aligned or does not end below 2^52.
@_semantics("tarwin.context.any")
public func armKernelDirectMapBlock64GiB(_ pa: UInt64, tagged: Bool = false) -> UInt64 {
  let block = armKernelBlock64GiB(pa, access: .data)
  guard block != 0, tagged else { return block }
  return (block & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// The 32 MiB direct-map block in the given format, tagged or not.
@_semantics("tarwin.context.any")
public func armKernelDirectMapBlock32MiB(
  _ pa: UInt64, tagged: Bool, format: ArmDescriptorFormat
) -> UInt64 {
  let block = armKernelBlock32MiB(pa, access: .data, format: format)
  guard block != 0, tagged else { return block }
  return (block & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// Tagged-normal-write-back form of the privileged direct-map block. Kernel
/// heap pages reached through this mapping can carry allocation tags as §14.3
/// requires; the permissions remain privileged read-write/non-executable and
/// composition may publish it only after machine-wide MTE proof and tagged
/// MAIR/TCR programming.
@_semantics("tarwin.context.any")
public func armKernelTaggedDirectMapBlock32MiB(_ pa: UInt64) -> UInt64 {
  let block = armKernelDirectMapBlock32MiB(pa)
  guard block != 0 else { return 0 }
  return (block & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// EL1&0 stage-1 level-two user block, 16 KiB granule, 48-bit output
/// addresses. The permission, shareability, access-flag, non-global and MAIR
/// fields are exactly those of a final-level page; only the descriptor type
/// changes from page (`0b11`) to block (`0b01`). The caller separately sets
/// the guarded-page bit for executable mappings, as it does for pages. LPA2
/// remains rejected because its output-address bits repurpose upper descriptor
/// bits that this encoding must never guess at.
@_semantics("tarwin.context.any")
public func armUserBlock32MiBCached(
  _ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if (write && execute) || (pa & (armBlock32MiBSize - 1)) != 0 { return 0 }
  let page = armUserPageCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: cachePolicy)
  if page == 0 { return 0 }
  return (page & ~UInt64(3)) | 1
}

/// MAIR index 0 = normal WB form of armUserBlock32MiBCached.
@_semantics("tarwin.context.any")
public func armUserBlock32MiB(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  armUserBlock32MiBCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: .writeBack)
}

/// Tagged-normal-write-back form of the 32 MiB user block. Its permission,
/// shareability and contiguity fields are exactly those of the ordinary WB
/// block; only AttrIndx selects the tagged memory type.
@_semantics("tarwin.context.any")
public func armUserTaggedBlock32MiB(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  let block = armUserBlock32MiB(pa, write: write, execute: execute, lpa2: lpa2)
  guard block != 0 else { return 0 }
  return (block & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// Whether a published leaf carries exactly the MAIR index a policy requires.
/// The compare-and-invalidate composition walks published translations after
/// an object's cache-policy generation changes: a mismatch means the
/// translation is stale and must be invalidated before any reuse, because
/// mismatched memory attributes for one physical page are architecturally
/// unpredictable. Non-leaf or non-memory descriptors are not translations of
/// object pages and never match.
@_semantics("tarwin.context.any")
public func armUserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  // Valid block descriptors end in 0b01 and valid page descriptors in 0b11;
  // both are leaf memory translations and carry AttrIndx in the same bits.
  if leaf & 1 == 0 { return false }
  return (leaf >> 2) & 7 == armCacheAttrIndex(cachePolicy)
}

// 48-bit VA: the first level has one index bit, not the sign-extension bits.
@_semantics("tarwin.context.any")
public func armWalkIndex(_ va: UInt64, level: UInt8) -> UInt64 {
  armWalkIndex(va, level: level, inputBits: 48)
}

/// The index of `va` at walk `level` in a half of `inputBits` input address
/// bits (64 minus TxSZ): 48, where the root has two entries, or 52, where a
/// FEAT_LPA2 regime's root has thirty-two. 2048 is no index.
@_semantics("tarwin.context.any")
public func armWalkIndex(_ va: UInt64, level: UInt8, inputBits: UInt8) -> UInt64 {
  if level > 3 || (inputBits != 48 && inputBits != 52) { return 2048 }
  let rootMask: UInt64 = inputBits == 52 ? 31 : 1
  return (va >> (14 + (3 - UInt64(level)) * 11)) & (level == 0 ? rootMask : 2047)
}

/// What a kernel-half leaf permits. Nothing writable is executable and
/// nothing in the kernel half is reachable from EL0 (Tarwin §13.14).
public enum ArmKernelLeafAccess: UInt8, Equatable, Sendable {
  /// Privileged read and execute, mapped as a guarded page: with
  /// SCTLR_EL2.BT set, an indirect branch into it must land on a BTI.
  case code
  /// Privileged read only.
  case readOnly
  /// Privileged read and write, never executable.
  case data
}

/// The permission and type-independent bits of a kernel-half leaf in the
/// EL2&0 regime, 48-bit descriptors: access flag, privileged-only access
/// permission, UXN always, and the guarded-page bit on code or PXN on
/// everything else. Under the guarded (permission-indirection) layout the
/// same four bits {UXN, PXN, DBM, AP[1]} are the PIIndex: code is index 8,
/// read-only data sets bit 51 instead of PXN to select index 10, and
/// writable data is index 12. The entry is global (nG clear): the kernel half
/// is the same under every address-space identifier.
@_semantics("tarwin.context.any")
func armKernelLeafPermissions(_ access: ArmKernelLeafAccess, layout: ArmPermissionLayout) -> UInt64 {
  let uxn = UInt64(1) << 54
  switch access {
  case .code: return 0x480 | uxn | (1 << 50)
  case .readOnly: return 0x480 | uxn | (layout == .guarded ? 1 << 51 : 1 << 53)
  case .data: return 0x400 | uxn | (1 << 53)
  }
}

/// A kernel-half final-level page of normal write-back memory, 16 KiB
/// granule, inner shareable. Zero refuses: a misaligned frame or one at or
/// above the format's limit. Frame zero is a frame; the descriptor stays
/// nonzero.
@_semantics("tarwin.context.any")
public func armKernelPage(
  _ pa: UInt64, access: ArmKernelLeafAccess, layout: ArmPermissionLayout = .direct,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  if pa & 0x3fff != 0 || pa >= format.physicalLimit { return 0 }
  return format.addressBits(pa, shareability: 3) | 3
    | armKernelLeafPermissions(access, layout: layout)
}

/// A kernel-half page of a kernel shadow stack (Tarwin §8.3, FEAT_GCS):
/// PIIndex 9, {UXN, AP[1]}, which `ArmPermissionLayout.pir` gives the guarded
/// control-stack permission at EL2 and `pire0` gives nothing at EL0. Calls
/// and returns read and write it, an ordinary load reads it and an ordinary
/// store faults. Zero refuses: the encoding exists only under the guarded
/// layout (the same bits under the direct layout would be a page EL0 can
/// write), and the frame is aligned, nonzero and below the format's limit.
@_semantics("tarwin.context.any")
public func armKernelShadowStackPage(
  _ pa: UInt64, layout: ArmPermissionLayout, format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  if layout != .guarded || pa == 0 || pa & 0x3fff != 0 || pa >= format.physicalLimit { return 0 }
  return format.addressBits(pa, shareability: 3) | 3 | 0x400 | (1 << 54) | (1 << 6)
}

/// The 32 MiB level-two block form of `armKernelPage`: the same fields with
/// the block descriptor type. With `.data` under the direct layout it is
/// `armKernelDirectMapBlock32MiB`.
@_semantics("tarwin.context.any")
public func armKernelBlock32MiB(
  _ pa: UInt64, access: ArmKernelLeafAccess, layout: ArmPermissionLayout = .direct,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  if pa & (armBlock32MiBSize - 1) != 0 || pa > format.physicalLimit - armBlock32MiBSize {
    return 0
  }
  return format.addressBits(pa, shareability: 3) | 1
    | armKernelLeafPermissions(access, layout: layout)
}

/// The 64 GiB level-one block form of `armKernelPage`, which only the
/// 52-bit format has. Zero refuses a frame that is not 64 GiB aligned or
/// does not end below 2^52.
@_semantics("tarwin.context.any")
public func armKernelBlock64GiB(
  _ pa: UInt64, access: ArmKernelLeafAccess, layout: ArmPermissionLayout = .direct
) -> UInt64 {
  let format = ArmDescriptorFormat.bits52
  if pa & (armBlock64GiBSize - 1) != 0 || pa > format.physicalLimit - armBlock64GiBSize {
    return 0
  }
  return format.addressBits(pa, shareability: 3) | 1
    | armKernelLeafPermissions(access, layout: layout)
}

/// A kernel-half page of device registers: Device-nGnRE (MAIR index 1 of
/// `armCacheMair`), privileged only, never executable at either level, read
/// only unless `write`. Device memory has no shareability of its own; the
/// field holds the outer-shareable encoding. There is no block form and no
/// executable form: registers are mapped a page at a time, exactly the
/// frames a device owns.
@_semantics("tarwin.context.any")
public func armKernelDevicePage(
  _ pa: UInt64, write: Bool, layout: ArmPermissionLayout = .direct,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  if pa & 0x3fff != 0 || pa >= format.physicalLimit { return 0 }
  let type: UInt64 = 3 | (armCacheAttrIndex(.device) << 2)
  return format.addressBits(pa, shareability: 2) | type
    | armKernelLeafPermissions(write ? .data : .readOnly, layout: layout)
}

/// Bit 10 of a stage-one table descriptor: the access flag hardware sets
/// during a translation walk when every online CPU has FEAT_HAFT. Unlike a
/// leaf access flag, a clear table access flag does not fault. It is aging
/// evidence only: software may clear it and a later walk sets it again.
public let armTableAccessFlagBit = UInt64(1) << 10

/// The descriptor of a next-level table at `pa`: no hierarchical permission
/// or attribute bits, so every permission is the leaf's own. `accessed`
/// publishes the FEAT_HAFT table access flag; it is not a permission bit and
/// must never be set without machine-wide `.hardwareTableAccessFlag` evidence.
/// Zero refuses a misaligned table and one at or above the format's output
/// limit. Frame zero is a frame here too: its descriptor is nonzero.
@_semantics("tarwin.context.any")
public func armTableDescriptor(
  _ pa: UInt64, format: ArmDescriptorFormat = .bits48, accessed: Bool = false
) -> UInt64 {
  if pa & 0x3fff != 0 || pa >= format.physicalLimit { return 0 }
  return format.addressBits(pa, shareability: 0) | 3
    | (accessed ? armTableAccessFlagBit : 0)
}

/// Whether `entry` is a valid table descriptor of `format` whose exact
/// architectural encoding is the one Tarwin publishes. In particular bits
/// that are reserved in a table descriptor are not silently masked away, and
/// the FEAT_HAFT access bit is preserved rather than treated as corruption.
/// This exactness matters after hardware updates the bit in live memory:
/// walkers and validators must accept the update while still rejecting every
/// foreign permission or attribute bit.
@_semantics("tarwin.context.any")
public func armTableDescriptorValid(_ entry: UInt64, format: ArmDescriptorFormat = .bits48) -> Bool {
  guard entry & 3 == 3 else { return false }
  let target = format.outputAddress(entry)
  return armTableDescriptor(
    target, format: format, accessed: entry & armTableAccessFlagBit != 0) == entry
}

/// Whether a valid table descriptor has its FEAT_HAFT access flag set.
/// nil means the entry is not one of Tarwin's exact table descriptors.
@_semantics("tarwin.context.any")
public func armTableDescriptorAccessed(
  _ entry: UInt64, format: ArmDescriptorFormat = .bits48
) -> Bool? {
  guard armTableDescriptorValid(entry, format: format) else { return nil }
  return entry & armTableAccessFlagBit != 0
}

/// Re-arm table access aging after the composition has consumed the evidence:
/// the same descriptor with the access bit clear. Hardware makes it dirty
/// again on a later walk; a clear bit never faults, so this transition is
/// measurement policy rather than access control. Zero is refusal rather
/// than a partially masked foreign descriptor.
@_semantics("tarwin.context.any")
public func armTableDescriptorRearmedEntry(
  _ entry: UInt64, format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  guard armTableDescriptorValid(entry, format: format),
    entry & armTableAccessFlagBit != 0
  else { return 0 }
  return entry & ~armTableAccessFlagBit
}

/// Mark a valid table descriptor as already accessed, normally when a root
/// is first published on a machine whose HAFT support has not been proved.
/// Zero is refusal; existing accessed state is returned unchanged because it
/// is already the exact result.
@_semantics("tarwin.context.any")
public func armTableDescriptorAccessedEntry(
  _ entry: UInt64, format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  guard armTableDescriptorValid(entry, format: format) else { return 0 }
  return entry | armTableAccessFlagBit
}

/// The table a descriptor found at walk `level` (0 the root, 3 the last)
/// names, or nil when the entry is invalid, a block, not Tarwin's exact table
/// encoding, or at the last level, where the same low bits are a page.
@_semantics("tarwin.context.any")
public func armTableDescriptorTarget(
  _ entry: UInt64, level: UInt8, format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  guard level < 3, armTableDescriptorValid(entry, format: format) else { return nil }
  return format.outputAddress(entry)
}
