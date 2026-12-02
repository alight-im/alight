import KCore

// MAIR index assignment for object cache policies: 0 = normal WB (0xff),
// 1 = Device-nGnRnE (0x00), 2 = normal non-cacheable (0x44) for write
// combining, 3 = Device-nGnRE (0x04) for uncached. Write combining has no
// architected arm64 memory type; non-cacheable normal memory is the weakest
// normal type and the only merger-tolerant encoding short of device memory.
public let armCacheMair: UInt64 = 0x0000_0000_0444_00ff

public func armCacheAttrIndex(_ policy: MemoryCachePolicy) -> UInt64 {
  switch policy {
  case .writeBack: return 0
  case .device: return 1
  case .writeCombining: return 2
  case .uncached: return 3
  }
}

// EL1&0 stage-1 final-level user page, 16 KiB granule, 48-bit output
// addresses. Reject LPA2 rather than ignoring descriptor bits repurposed by
// that translation regime. The cache policy selects the MAIR index in
// descriptor bits [4:2].
public func armUserPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if lpa2 || (write && execute) || (pa & 0x3fff) != 0 || pa >= (UInt64(1) << 48) { return 0 }
  let ap: UInt64 = write ? 0x40 : 0xc0
  let uxn: UInt64 = execute ? 0 : (UInt64(1) << 54)
  let attr = armCacheAttrIndex(cachePolicy) << 2
  return pa | 3 | ap | 0x300 | 0x400 | 0x800 | attr | (UInt64(1) << 53) | uxn
}

// MAIR index 0 = normal WB form of armUserPageCached.
public func armUserPage(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  armUserPageCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: .writeBack)
}

/// Tarwin §13.2's 32 MiB level-two block granularity for the 16 KiB granule.
/// A level-two block covers 2^11 final-level pages of 2^14 bytes.
public let armBlock32MiBSize: UInt64 = 32 * 1024 * 1024
public let armBlock64GiBSize: UInt64 = 64 * 1024 * 1024 * 1024
public let armContiguous2MiBSize: UInt64 = 2 * 1024 * 1024
public let armContiguous2MiBPageCount = 128

/// Privileged read-write, non-executable level-one block for Tarwin §13.14's
/// direct map. For the mandatory 16 KiB granule a level-one block covers
/// 64 GiB. Bit zero alone is the block descriptor type; AttrIndx zero selects
/// normal write-back memory in `armCacheMair`, while inner shareability and
/// AF use the same leaf encodings as small kernel pages. PXN and UXN are both
/// set under direct permissions, and select the privileged-RW PIIndex under
/// the guarded permission-indirection layout. No writable-executable,
/// user-accessible or device-memory form exists. Physical frame zero is a
/// legitimate frame here: unlike a null optional address, a valid descriptor
/// remains nonzero because its type and attribute bits are set.
public func armKernelDirectMapBlock64GiB(_ pa: UInt64) -> UInt64 {
  if pa & (armBlock64GiBSize - 1) != 0 || pa >= UInt64(1) << 48
    || pa > (UInt64(1) << 48) - armBlock64GiBSize
  { return 0 }
  return pa | 1 | 0x700 | (UInt64(1) << 53) | (UInt64(1) << 54)
}

/// EL1&0 stage-1 level-two user block, 16 KiB granule, 48-bit output
/// addresses. The permission, shareability, access-flag, non-global and MAIR
/// fields are exactly those of a final-level page; only the descriptor type
/// changes from page (`0b11`) to block (`0b01`). The caller separately sets
/// the guarded-page bit for executable mappings, as it does for pages. LPA2
/// remains rejected because its output-address bits repurpose upper descriptor
/// bits that this encoding must never guess at.
public func armUserBlock32MiBCached(
  _ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if lpa2 || (write && execute) || (pa & (armBlock32MiBSize - 1)) != 0
    || pa >= (UInt64(1) << 48)
  { return 0 }
  let page = armUserPageCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: cachePolicy)
  if page == 0 { return 0 }
  return (page & ~UInt64(3)) | 1
}

/// MAIR index 0 = normal WB form of armUserBlock32MiBCached.
public func armUserBlock32MiB(_ pa: UInt64, write: Bool, execute: Bool, lpa2: Bool) -> UInt64 {
  armUserBlock32MiBCached(pa, write: write, execute: execute, lpa2: lpa2, cachePolicy: .writeBack)
}

/// Whether a published leaf carries exactly the MAIR index a policy requires.
/// The compare-and-invalidate composition walks published translations after
/// an object's cache-policy generation changes: a mismatch means the
/// translation is stale and must be invalidated before any reuse, because
/// mismatched memory attributes for one physical page are architecturally
/// unpredictable. Non-leaf or non-memory descriptors are not translations of
/// object pages and never match.
public func armUserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  // Valid block descriptors end in 0b01 and valid page descriptors in 0b11;
  // both are leaf memory translations and carry AttrIndx in the same bits.
  if leaf & 1 == 0 { return false }
  return (leaf >> 2) & 7 == armCacheAttrIndex(cachePolicy)
}

// 48-bit VA: the first level has one index bit, not the sign-extension bits.
public func armWalkIndex(_ va: UInt64, level: UInt8) -> UInt64 {
  if level > 3 { return 2048 }
  return (va >> (14 + (3 - UInt64(level)) * 11)) & (level == 0 ? 1 : 2047)
}
