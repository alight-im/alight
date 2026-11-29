import KCore

// PBMT (Svpbmt) assignment in leaf bits [62:61]: PMA passes the physical
// memory attribute for write-back RAM, NC overrides to non-cacheable, IO to
// strongly ordered device memory. Svpbmt has no write-combining override, so
// write combining and uncached share NC; the weak ordering NC permits is the
// merger tolerance write combining needs.
public func rvCachePbmt(_ policy: MemoryCachePolicy) -> UInt64 {
  switch policy {
  case .writeBack: return 0
  case .writeCombining, .uncached: return 1
  case .device: return 2
  }
}

// Ordinary Sv48/Sv57 final-level user leaf with the cache policy encoded in
// PBMT, N=0. Start with A/D clear so the MM can account for first access and
// first write.
public func rvUserPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if (write && execute) || (pa & 4095) != 0 || pa >= (UInt64(1) << 56) { return 0 }
  let w: UInt64 = write ? 4 : 0
  let x: UInt64 = execute ? 8 : 0
  return ((pa >> 12) << 10) | 0x13 | w | x | (rvCachePbmt(cachePolicy) << 61)
}

// PBMT=PMA form of rvUserPageCached.
public func rvUserPage(_ pa: UInt64, write: Bool, execute: Bool) -> UInt64 {
  rvUserPageCached(pa, write: write, execute: execute, cachePolicy: .writeBack)
}

/// Whether a published leaf carries exactly the PBMT override a policy
/// requires. Write-combining and uncached both encode NC, so comparing
/// encodings rather than decoding overrides keeps the invalidation decision
/// exact. A leaf without the valid bit is not a translation and never matches.
public func rvUserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  if leaf & 1 == 0 { return false }
  return (leaf >> 61) & 3 == rvCachePbmt(cachePolicy)
}

public func rvWalkIndex(_ va: UInt64, levelFromLeaf: UInt8, sv57: Bool) -> UInt64 {
  if levelFromLeaf > 4 || (levelFromLeaf == 4 && !sv57) { return 512 }
  return (va >> (12 + UInt64(levelFromLeaf) * 9)) & 511
}
