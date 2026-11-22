/// Architectural x64 MSRs used for user control-flow and TLS state.  These
/// numbers are fixed by the architecture; validation of the values written to
/// them belongs to the Swift wrappers and boot composition.
public enum X64ArchitecturalMSR {
  public static let fsBase: UInt32 = 0xc000_0100
  public static let userCET: UInt32 = 0x6a0
  public static let supervisorCET: UInt32 = 0x6a2
  public static let pl0SSP: UInt32 = 0x6a4
  public static let pl1SSP: UInt32 = 0x6a5
  public static let pl2SSP: UInt32 = 0x6a6
  public static let pl3SSP: UInt32 = 0x6a7
  public static let interruptSSPTable: UInt32 = 0x6a8
}

/// IA32_U_CET bits relevant to a Tarwin user process.  The kernel keeps the
/// feature mandatory; per-process type-tag policy is loader composition.
public enum X64UserCET {
  public static let shadowStackEnable: UInt64 = 1 << 0
  public static let shadowStackWriteEnable: UInt64 = 1 << 1
  public static let indirectBranchTrackingEnable: UInt64 = 1 << 2
  public static let legacyInterworkEnable: UInt64 = 1 << 3
  public static let noTrackEnable: UInt64 = 1 << 4
  public static let suppressDisable: UInt64 = 1 << 5

  /// Backward-edge and forward-edge integrity active for user code. WRUSS
  /// remains available to privileged construction code through supervisor
  /// CET; user mode itself does not need WRSS-enable in its persistent MSR.
  /// Legacy interworking and NOTRACK are clear because Tarwin user images are
  /// built with ENDBR coverage and must not carry an IBT bypass.
  public static let tarwinUser = shadowStackEnable | indirectBranchTrackingEnable
}

/// Final 4 KiB user shadow-stack leaf.  Intel requires Write=0 and Dirty=1
/// for a shadow-stack page.  The page remains user-accessible and executable
/// is always disabled; only shadow-stack instructions may write it.
@_semantics("tarwin.context.any")
public func x64UserShadowStackPage(_ pa: UInt64, paBits: UInt8) -> UInt64 {
  if paBits < 32 || paBits > 52 || pa & 4095 != 0 || pa == 0
    || pa >= UInt64(1) << UInt64(paBits)
  {
    return 0
  }
  return pa | 1 | (1 << 2) | (1 << 6) | (UInt64(1) << 63)
}

@_semantics("tarwin.context.any")
private func x64UserPageUnmapped(tables: borrowing X64UserTranslation, _ va: UInt64) -> Bool {
  let base2MiB = va & ~(X64LargePageLevel.page2MiB.bytes - 1)
  let base1GiB = va & ~(X64LargePageLevel.page1GiB.bytes - 1)
  return tables.leaf(va) == nil
    && tables.largeLeaf(base2MiB, level: .page2MiB) == nil
    && tables.largeLeaf(base1GiB, level: .page1GiB) == nil
}

/// First thread only: validate the private, unpublished user shadow-stack
/// mapping.  x64 starts it empty at the page-aligned end; the first user CALL
/// decrements SSP before storing its return address.  The composition owns
/// zeroing the memory, pinning it, and excluding aliases, DMA and reuse.
public struct X64InitialControlStack {
  public let root, pointer: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing X64UserTranslation, shadow: Range<UInt64>, physical: UInt64,
    stackBytes: UInt64
  ) {
    let page: UInt64 = 4096
    let limit: UInt64 = UInt64(1) << (tables.la57 ? 56 : 47)
    let bytes = shadow.upperBound - shadow.lowerBound
    let physicalLimit = UInt64(1) << UInt64(tables.paBits)
    guard let required = x64UserShadowStackBytes(stackBytes: stackBytes),
      bytes == required, shadow.lowerBound >= (UInt64(1) << 32) + page,
      shadow.upperBound <= limit - page,
      (shadow.lowerBound | shadow.upperBound | physical) & (page - 1) == 0,
      bytes <= physicalLimit, physical != 0, physical <= physicalLimit - bytes,
      x64UserPageUnmapped(tables: tables, shadow.lowerBound - page),
      x64UserPageUnmapped(tables: tables, shadow.upperBound)
    else { return nil }
    var offset: UInt64 = 0
    while offset < bytes {
      guard
        tables.leaf(shadow.lowerBound + offset)
          == x64UserShadowStackPage(physical + offset, paBits: tables.paBits)
      else { return nil }
      offset += page
    }
    root = tables.physicalRoot
    pointer = shadow.upperBound
  }
}
