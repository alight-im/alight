/// Final 4 KiB user shadow-stack leaf.  Zicfiss assigns the otherwise
/// reserved write-only leaf encoding R=0/W=1/X=0 to shadow-stack memory.
/// Ordinary stores fault; only shadow-stack instructions may write it, while
/// ordinary loads remain readable for backtracing.  A/D start clear exactly
/// like ordinary leaves so first-access accounting remains explicit.
public func rvUserShadowStackPage(_ pa: UInt64) -> UInt64 {
  if pa == 0 || pa & 4095 != 0 || pa >= UInt64(1) << 56 { return 0 }
  return ((pa >> 12) << 10) | 0x15
}

/// First thread only: validate the private, unpublished user shadow-stack
/// mapping.  rv64 starts it empty at the page-aligned end; the first `sspush`
/// decrements SSP before storing its return address.  The composition owns
/// zeroing the memory, pinning it, and excluding aliases, DMA and reuse.
public struct RvInitialControlStack {
  public let root, pointer: UInt64

  public init?(
    tables: borrowing RvUserTranslation, shadow: Range<UInt64>, physical: UInt64,
    stackBytes: UInt64
  ) {
    let page: UInt64 = 4096
    let limit: UInt64 = UInt64(1) << (tables.sv57 ? 56 : 47)
    let bytes = shadow.upperBound - shadow.lowerBound
    let physicalLimit = UInt64(1) << 56
    guard let required = rvUserShadowStackBytes(stackBytes: stackBytes),
      bytes == required, shadow.lowerBound >= (UInt64(1) << 32) + page,
      shadow.upperBound <= limit - page,
      (shadow.lowerBound | shadow.upperBound | physical) & (page - 1) == 0,
      bytes <= physicalLimit, physical != 0, physical <= physicalLimit - bytes,
      tables.leaf(shadow.lowerBound - page) == nil,
      tables.leaf(shadow.upperBound) == nil
    else { return nil }
    var offset: UInt64 = 0
    while offset < bytes {
      guard tables.leaf(shadow.lowerBound + offset) == rvUserShadowStackPage(physical + offset)
      else { return nil }
      offset += page
    }
    root = tables.physicalRoot
    pointer = shadow.upperBound
  }
}
