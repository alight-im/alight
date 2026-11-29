import KCore

// PAT entry assignment for object cache policies. Entries 0 (WB) and 3 (UC)
// are the architected reset types; entry 6 is reprogrammed from UC- to WC
// because the reset PAT carries no write-combining type. x64 has no stronger
// uncacheable normal-memory type than UC, so device and uncached share it;
// device exclusion is the mapping's job, not the memory type's. PAT MSR
// bytes: 0=WB(6) 1=WT(4) 2=UC-(7) 3=UC(0) 4=WB(6) 5=WP(5) 6=WC(1) 7=UC(0).
public let x64CachePat: UInt64 = 0x0001_0506_0007_0406

// 4 KiB leaf PAT-index bits: bit 7 = PAT, bit 4 = PCD, bit 3 = PWT.
public func x64CacheLeafBits(_ policy: MemoryCachePolicy) -> UInt64 {
  switch policy {
  case .writeBack: return 0
  case .writeCombining: return (1 << 7) | (1 << 4)  // PAT index 6 = WC
  case .uncached, .device: return (1 << 4) | (1 << 3)  // PAT index 3 = UC
  }
}

// Final 4 KiB user leaf in four- or five-level paging with the cache policy
// encoded through the PAT index.
public func x64UserPageCached(
  _ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if paBits < 32 || paBits > 52 || (write && execute) || (pa & 4095) != 0
    || pa >= (UInt64(1) << UInt64(paBits))
  {
    return 0
  }
  let rw: UInt64 = write ? 2 : 0
  let nx: UInt64 = execute ? 0 : (UInt64(1) << 63)
  return pa | 5 | rw | nx | x64CacheLeafBits(cachePolicy)
}

// Default WB PAT form of x64UserPageCached.
public func x64UserPage(_ pa: UInt64, paBits: UInt8, write: Bool, execute: Bool) -> UInt64 {
  x64UserPageCached(pa, paBits: paBits, write: write, execute: execute, cachePolicy: .writeBack)
}

/// Whether a published 4 KiB leaf carries exactly the PAT index a policy
/// requires. Comparing encodings rather than decoding memory types keeps the
/// uncached/device ambiguity out of the invalidation decision: both encode
/// UC, so either policy matches the same leaf and no false invalidation or
/// false retention is possible. Large pages carry PAT in bit 12 instead of
/// bit 7 and are outside this predicate.
public func x64UserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  if leaf & 1 == 0 { return false }
  return leaf & 0x98 == x64CacheLeafBits(cachePolicy)
}

public func x64WalkIndex(_ va: UInt64, levelFromLeaf: UInt8, la57: Bool) -> UInt64 {
  if levelFromLeaf > 4 || (levelFromLeaf == 4 && !la57) { return 512 }
  return (va >> (12 + UInt64(levelFromLeaf) * 9)) & 511
}
