import KCore

// PBMT (Svpbmt) assignment in leaf bits [62:61]: PMA passes the physical
// memory attribute for write-back RAM, NC overrides to non-cacheable, IO to
// strongly ordered device memory. Svpbmt has no write-combining override, so
// write combining and uncached share NC; the weak ordering NC permits is the
// merger tolerance write combining needs.
@_semantics("tarwin.context.any")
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
@_semantics("tarwin.context.any")
public func rvUserPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  if (write && execute) || (pa & 4095) != 0 || pa >= (UInt64(1) << 56) { return 0 }
  let w: UInt64 = write ? 4 : 0
  let x: UInt64 = execute ? 8 : 0
  return ((pa >> 12) << 10) | 0x13 | w | x | (rvCachePbmt(cachePolicy) << 61)
}

// PBMT=PMA form of rvUserPageCached.
@_semantics("tarwin.context.any")
public func rvUserPage(_ pa: UInt64, write: Bool, execute: Bool) -> UInt64 {
  rvUserPageCached(pa, write: write, execute: execute, cachePolicy: .writeBack)
}

/// Architectural non-NAPOT large-page levels in an Sv48/Sv57 walk. One and
/// two exist in both formats; three and four are admitted only by an Sv57
/// root, whose walk has those levels.
public enum RvLargePageLevel: UInt8, Equatable, Sendable {
  case page2MiB = 1
  case page1GiB = 2
  case page512GiB = 3
  case page256TiB = 4

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { UInt64(1) << (12 + UInt64(rawValue) * 9) }
}

/// A user non-NAPOT large leaf at one of the levels of
/// `RvLargePageLevel`. RISC-V has no separate page-size bit: a nonzero
/// R/W/X encoding at a non-final level is the architectural large leaf,
/// while N remains clear because Svnapot applies only to 64 KiB final-level
/// translations. The encoder carries the format-independent bits; the root
/// builder is what admits or refuses level three/four for Sv48/Sv57.
@_semantics("tarwin.context.any")
public func rvUserLargePageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
  level: RvLargePageLevel
) -> UInt64 {
  let size = level.bytes
  if (write && execute) || pa & (size - 1) != 0 || pa >= (UInt64(1) << 56)
    || size > (UInt64(1) << 56) - pa
  {
    return 0
  }
  let w: UInt64 = write ? 4 : 0
  let x: UInt64 = execute ? 8 : 0
  return ((pa >> 12) << 10) | 0x13 | w | x | (rvCachePbmt(cachePolicy) << 61)
}

/// Default PBMT=PMA form of rvUserLargePageCached.
@_semantics("tarwin.context.any")
public func rvUserLargePage(
  _ pa: UInt64, write: Bool, execute: Bool, level: RvLargePageLevel
) -> UInt64 {
  rvUserLargePageCached(pa, write: write, execute: execute, cachePolicy: .writeBack, level: level)
}

/// A final-level Svnapot 64 KiB user leaf.  The architectural encoding is
/// N=1 with PPN[3:0]=0b1000; the base physical page number is naturally
/// 64 KiB aligned and therefore has those four low bits clear before the
/// NAPOT pattern is inserted. A/D start clear exactly like a base-page leaf.
@_semantics("tarwin.context.any")
public func rvUserNapot64KiBPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
) -> UInt64 {
  guard pa & 65535 == 0 else { return 0 }
  let base = rvUserPageCached(pa, write: write, execute: execute, cachePolicy: cachePolicy)
  guard base != 0 else { return 0 }
  let lowPpnMask = UInt64(0xf) << 10
  return (base & ~lowPpnMask) | (UInt64(8) << 10) | (UInt64(1) << 63)
}

/// Default PBMT=PMA form of rvUserNapot64KiBPageCached.
@_semantics("tarwin.context.any")
public func rvUserNapot64KiBPage(_ pa: UInt64, write: Bool, execute: Bool) -> UInt64 {
  rvUserNapot64KiBPageCached(pa, write: write, execute: execute, cachePolicy: .writeBack)
}

/// Whether a published leaf carries exactly the PBMT override a policy
/// requires. Write-combining and uncached both encode NC, so comparing
/// encodings rather than decoding overrides keeps the invalidation decision
/// exact. A leaf without the valid bit is not a translation and never matches.
@_semantics("tarwin.context.any")
public func rvUserLeafMatchesCachePolicy(_ leaf: UInt64, cachePolicy: MemoryCachePolicy) -> Bool {
  if leaf & 1 == 0 { return false }
  return (leaf >> 61) & 3 == rvCachePbmt(cachePolicy)
}

@_semantics("tarwin.context.any")
public func rvWalkIndex(_ va: UInt64, levelFromLeaf: UInt8, sv57: Bool) -> UInt64 {
  if levelFromLeaf > 4 || (levelFromLeaf == 4 && !sv57) { return 512 }
  return (va >> (12 + UInt64(levelFromLeaf) * 9)) & 511
}

/// First canonical address in the rv64 kernel half for the selected walk.
/// This is also the first address whose top-level index is 256, which lets a
/// process root share upper-half entries without touching a user-half index.
@_semantics("tarwin.context.any")
public func rvKernelHalfBase(sv57: Bool) -> UInt64 {
  let bits: UInt64 = sv57 ? 56 : 47
  return ~((UInt64(1) << bits) - 1)
}

/// Whether `address` is canonical in the rv64 kernel half for the selected
/// translation mode. The canonical upper half is contiguous through UInt64.max.
@_semantics("tarwin.context.any")
public func rvCanonicalKernelAddress(_ address: UInt64, sv57: Bool) -> Bool {
  address >= rvKernelHalfBase(sv57: sv57)
}

/// Whether `address` is canonical in the rv64 low user half. The null guard
/// keeps every Tarwin user mapping at or above 2^32 regardless of walk depth.
@_semantics("tarwin.context.any")
public func rvCanonicalUserAddress(_ address: UInt64, sv57: Bool) -> Bool {
  address >= UInt64(1) << 32 && address < UInt64(1) << (sv57 ? 56 : 47)
}

/// A kernel 4 KiB leaf. User is clear, W^X is enforced, A is set and D
/// follows writability: kernel mappings are published complete rather than
/// demand-accounted like user memory. `global` is explicit composition policy
/// and is valid only for translations identical in every ASID.
@_semantics("tarwin.context.any")
public func rvKernelPageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
  global: Bool = false
) -> UInt64 {
  if (write && execute) || (pa & 4095) != 0 || pa >= (UInt64(1) << 56) { return 0 }
  let w: UInt64 = write ? 4 : 0
  let x: UInt64 = execute ? 8 : 0
  let d: UInt64 = write ? 128 : 0
  let g: UInt64 = global ? 32 : 0
  return ((pa >> 12) << 10) | 3 | w | x | 64 | d | g | (rvCachePbmt(cachePolicy) << 61)
}

/// Default PBMT=PMA form of rvKernelPageCached.
@_semantics("tarwin.context.any")
public func rvKernelPage(_ pa: UInt64, write: Bool, execute: Bool, global: Bool = false) -> UInt64 {
  rvKernelPageCached(pa, write: write, execute: execute, cachePolicy: .writeBack, global: global)
}

/// A kernel non-NAPOT large leaf. RISC-V identifies it by R/W/X at a
/// non-final level; there is no page-size bit. User is clear and W^X is
/// enforced exactly as for base pages.
@_semantics("tarwin.context.any")
public func rvKernelLargePageCached(
  _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
  level: RvLargePageLevel, global: Bool = false
) -> UInt64 {
  let size = level.bytes
  if (write && execute) || pa & (size - 1) != 0 || pa >= (UInt64(1) << 56)
    || size > (UInt64(1) << 56) - pa
  {
    return 0
  }
  let w: UInt64 = write ? 4 : 0
  let x: UInt64 = execute ? 8 : 0
  let d: UInt64 = write ? 128 : 0
  let g: UInt64 = global ? 32 : 0
  return ((pa >> 12) << 10) | 3 | w | x | 64 | d | g | (rvCachePbmt(cachePolicy) << 61)
}

/// Default PBMT=PMA form of rvKernelLargePageCached.
@_semantics("tarwin.context.any")
public func rvKernelLargePage(
  _ pa: UInt64, write: Bool, execute: Bool, level: RvLargePageLevel, global: Bool = false
) -> UInt64 {
  rvKernelLargePageCached(
    pa, write: write, execute: execute, cachePolicy: .writeBack, level: level, global: global)
}
