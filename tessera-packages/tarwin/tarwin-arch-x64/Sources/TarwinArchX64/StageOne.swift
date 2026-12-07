import KCore

/// PAT entry assignment for object cache policies. Entries 0 (WB) and 3 (UC)
/// are the architected reset types; entry 6 is reprogrammed from UC- to WC
/// because the reset PAT carries no write-combining type. x64 has no stronger
/// uncacheable normal-memory type than UC, so device and uncached share it;
/// device exclusion is the mapping's job, not the memory type's. PAT MSR
/// bytes: 0=WB(6) 1=WT(4) 2=UC-(7) 3=UC(0) 4=WB(6) 5=WT(4) 6=WC(1) 7=UC(0); only entry 6 differs from reset.
///
/// Every leaf encoding in this file is valid only after the executing CPU has
/// exact evidence for this image; `x64PublishPageAttributeTable` is the model
/// operation and the kernel/AP entry assembly performs the target-machine
/// publication before composition code runs.
public let x64CachePat: UInt64 = 0x0001_0406_0007_0406

/// Tarwin's PAT-index assignment. Index 6 is WC after exact PAT publication;
/// index 3 is the architected-reset UC entry shared by uncached and device
/// mappings. Write-back uses index zero.
@_semantics("tarwin.context.any")
public func x64CachePatIndex(_ policy: MemoryCachePolicy) -> UInt64 {
  switch policy {
  case .writeBack: return 0
  case .writeCombining: return 6
  case .uncached, .device: return 3
  }
}

// 4 KiB leaf PAT-index bits: bit 7 = PAT, bit 4 = PCD, bit 3 = PWT.
@_semantics("tarwin.context.any")
public func x64CacheLeafBits(_ policy: MemoryCachePolicy) -> UInt64 {
  let index = x64CachePatIndex(policy)
  return ((index & 4) != 0 ? UInt64(1) << 7 : 0)
    | ((index & 2) != 0 ? UInt64(1) << 4 : 0)
    | ((index & 1) != 0 ? UInt64(1) << 3 : 0)
}

// Large-leaf PAT-index bits. In a 2 MiB or 1 GiB leaf bit 7 is the
// page-size bit, so the architectural PAT bit moves to bit 12; PCD/PWT
// remain bits 4/3.
@_semantics("tarwin.context.any")
public func x64LargeCacheLeafBits(_ policy: MemoryCachePolicy) -> UInt64 {
  let index = x64CachePatIndex(policy)
  return ((index & 4) != 0 ? UInt64(1) << 12 : 0)
    | ((index & 2) != 0 ? UInt64(1) << 4 : 0)
    | ((index & 1) != 0 ? UInt64(1) << 3 : 0)
}

/// Architectural large-page levels in a four- or five-level x64 walk.  The
/// numeric value is the level above the final 4 KiB leaf: one is a 2 MiB
/// PD leaf and two a 1 GiB PDPT leaf.
public enum X64LargePageLevel: UInt8, Equatable, Sendable {
  case page2MiB = 1
  case page1GiB = 2

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { UInt64(1) << (12 + UInt64(rawValue) * 9) }
}

// Final 4 KiB user leaf in four- or five-level paging with the cache policy
// encoded through the PAT index. Optional AMD memory-encryption evidence
// validates the data physical width before setting the architectural C-bit;
// mismatched or malformed evidence produces no leaf rather than a clipped
// alias.
@_semantics("tarwin.context.any")
public func x64UserPageCached(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
  protectionKey: UInt8 = 0, encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
    let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption),
    x64MemoryEncryptionExtentValid(pa, size: 4096, dataAddressBits: dataWidth)
  else { return 0 }
  if (write && execute) || (cachePolicy == .device && encryption != nil)
    || !X64UserProtectionKeys.validKey(protectionKey)
  {
    return 0
  }
  let rw: UInt64 = write ? 2 : 0
  let nx: UInt64 = execute ? 0 : (UInt64(1) << 63)
  let keyBits = X64UserProtectionKeys.leafKeyBits(protectionKey) ?? 0
  return pa | 5 | rw | nx | keyBits | encryptionBit | x64CacheLeafBits(cachePolicy)
}

// Default WB PAT form of x64UserPageCached.
@_semantics("tarwin.context.any")
public func x64UserPage(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  x64UserPageCached(
    pa, paBits: paBits, write: write, execute: execute, cachePolicy: .writeBack,
    protectionKey: protectionKey, encryption: encryption)
}

/// A user 2 MiB or 1 GiB leaf with the architectural PS bit and large-leaf
/// PAT encoding. Both endpoints of the physically contiguous extent must be
/// representable with the machine's data physical-address width. Optional
/// memory-encryption evidence supplies that reduced width and the exact C-bit
/// added to the leaf.
@_semantics("tarwin.context.any")
public func x64UserLargePageCached(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool,
  cachePolicy: MemoryCachePolicy, level: X64LargePageLevel, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  let size = level.bytes
  guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
    let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption),
    x64MemoryEncryptionExtentValid(pa, size: size, dataAddressBits: dataWidth)
  else { return 0 }
  if (write && execute) || (cachePolicy == .device && encryption != nil)
    || !X64UserProtectionKeys.validKey(protectionKey)
  {
    return 0
  }
  let rw: UInt64 = write ? 2 : 0
  let nx: UInt64 = execute ? 0 : (UInt64(1) << 63)
  let keyBits = X64UserProtectionKeys.leafKeyBits(protectionKey) ?? 0
  return pa | 5 | rw | nx | keyBits | encryptionBit | (UInt64(1) << 7)
    | x64LargeCacheLeafBits(cachePolicy)
}

/// Default WB PAT form of x64UserLargePageCached.
@_semantics("tarwin.context.any")
public func x64UserLargePage(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool, level: X64LargePageLevel,
  protectionKey: UInt8 = 0, encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  x64UserLargePageCached(
    pa, paBits: paBits, write: write, execute: execute, cachePolicy: .writeBack, level: level,
    protectionKey: protectionKey, encryption: encryption)
}

/// Whether a published 4 KiB leaf carries exactly the PAT index a policy
/// requires. Comparing encodings rather than decoding memory types keeps the
/// uncached/device ambiguity out of the invalidation decision: both encode
/// UC, so either policy matches the same leaf and no false invalidation or
/// false retention is possible. Large pages carry PAT in bit 12 instead of
/// bit 7 and are outside this predicate.
@_semantics("tarwin.context.any")
public func x64UserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  if leaf & 1 == 0 { return false }
  return leaf & 0x98 == x64CacheLeafBits(cachePolicy)
}

@_semantics("tarwin.context.any")
public func x64WalkIndex(_ va: UInt64, levelFromLeaf: UInt8, la57: Bool) -> UInt64 {
  if levelFromLeaf > 4 || (levelFromLeaf == 4 && !la57) { return 512 }
  return (va >> (12 + UInt64(levelFromLeaf) * 9)) & 511
}

/// A kernel 4 KiB leaf. User is clear and W^X is enforced. `global` is an
/// explicit composition choice: it is appropriate only for translations with
/// identical meaning on every CPU and never for per-CPU windows. Optional
/// memory-encryption evidence validates the reduced data width and adds the
/// exact architectural C-bit; device composition should omit it rather than
/// encrypting MMIO.
@_semantics("tarwin.context.any")
public func x64KernelPageCached(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool,
  cachePolicy: MemoryCachePolicy, global: Bool = false, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
    let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption),
    x64MemoryEncryptionExtentValid(pa, size: 4096, dataAddressBits: dataWidth)
  else { return 0 }
  if (write && execute) || (cachePolicy == .device && encryption != nil)
    || !X64SupervisorProtectionKeys.validKey(protectionKey)
  {
    return 0
  }
  let rw: UInt64 = write ? 2 : 0
  let nx: UInt64 = execute ? 0 : (UInt64(1) << 63)
  let globalBit: UInt64 = global ? 1 << 8 : 0
  let keyBits = X64SupervisorProtectionKeys.leafKeyBits(protectionKey) ?? 0
  return pa | 1 | rw | nx | globalBit | keyBits | encryptionBit
    | x64CacheLeafBits(cachePolicy)
}

/// Final 4 KiB supervisor shadow-stack leaf. CET recognizes Write=0/Dirty=1
/// as shadow-stack memory at every privilege level; User is clear and NX is
/// set, so ordinary kernel reads may inspect the bytes while ordinary writes
/// and instruction fetch cannot use the page. Only shadow-stack instructions
/// may write it. The encoding is deliberately separate from read-only data.
@_semantics("tarwin.context.any")
public func x64SupervisorShadowStackPage(
  _ pa: UInt64, paBits: UInt8, encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
    let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption),
    x64MemoryEncryptionExtentValid(pa, size: 4096, dataAddressBits: dataWidth)
  else { return 0 }
  if pa == 0 {
    return 0
  }
  return pa | 1 | (1 << 6) | encryptionBit | (UInt64(1) << 63)
}

/// A kernel 2 MiB or 1 GiB leaf with the architectural PS bit and large-leaf
/// PAT encoding. The global bit follows the same composition rule as the
/// base-page encoder. Optional memory-encryption evidence validates the
/// complete contiguous extent in reduced data width before the C-bit is set.
@_semantics("tarwin.context.any")
public func x64KernelLargePageCached(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool,
  cachePolicy: MemoryCachePolicy, level: X64LargePageLevel, global: Bool = false,
  protectionKey: UInt8 = 0, encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  let size = level.bytes
  guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
    let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption),
    x64MemoryEncryptionExtentValid(pa, size: size, dataAddressBits: dataWidth)
  else { return 0 }
  if (write && execute) || (cachePolicy == .device && encryption != nil)
    || !X64SupervisorProtectionKeys.validKey(protectionKey)
  {
    return 0
  }
  let rw: UInt64 = write ? 2 : 0
  let nx: UInt64 = execute ? 0 : (UInt64(1) << 63)
  let globalBit: UInt64 = global ? 1 << 8 : 0
  let keyBits = X64SupervisorProtectionKeys.leafKeyBits(protectionKey) ?? 0
  return pa | 1 | rw | nx | globalBit | keyBits | encryptionBit | (UInt64(1) << 7)
    | x64LargeCacheLeafBits(cachePolicy)
}
