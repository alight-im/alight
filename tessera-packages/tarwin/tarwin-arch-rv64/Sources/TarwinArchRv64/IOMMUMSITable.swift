/// One sixteen-byte flat MSI page-table entry. Basic translation redirects a
/// write to one real interrupt-file page while preserving the write data;
/// MRIF mode names a memory-resident interrupt file and its notice MSI. The
/// implementation-defined custom form is fail-closed in Tarwin because it has
/// no portable ownership contract.
public struct RvIOMMUMSITableEntry: Equatable, Sendable {
  public let pte: UInt64
  public let mrifInfo: UInt64

  @_semantics("tarwin.context.any")
  public var words: (UInt64, UInt64) { (pte, mrifInfo) }

  @_semantics("tarwin.context.any")
  private init(pte: UInt64, mrifInfo: UInt64) {
    self.pte = pte
    self.mrifInfo = mrifInfo
  }

  /// Build a basic translation entry for a real IMSIC interrupt-file page.
  /// The target must be one naturally aligned 4 KiB page inside PAS evidence.
  @_semantics("tarwin.context.any")
  public static func basic(
    interruptFilePhysical: UInt64,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUMSITableEntry? {
    guard interruptFilePhysical != 0, interruptFilePhysical & 4095 == 0,
      interruptFilePhysical < UInt64(1) << capabilities.physicalAddressBits,
      interruptFilePhysical < UInt64(1) << 56,
      capabilities.supportsFlatMSITables
    else { return nil }
    let pte = 1 | (UInt64(3) << 1) | ((interruptFilePhysical >> 12) << 10)
    return RvIOMMUMSITableEntry(pte: pte, mrifInfo: 0)
  }

  /// Build an MRIF entry. `mrifPhysical` is addressed in 512-byte units by
  /// the architecture; the notice target remains a naturally aligned IMSIC
  /// page and `noticeIdentity` is the full eleven-bit architectural identity.
  @_semantics("tarwin.context.any")
  public static func memoryResidentInterruptFile(
    mrifPhysical: UInt64,
    noticePhysical: UInt64,
    noticeIdentity: UInt16,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUMSITableEntry? {
    guard capabilities.supportsFlatMSITables, capabilities.supportsMRIF,
      mrifPhysical != 0, mrifPhysical & 511 == 0,
      noticePhysical != 0, noticePhysical & 4095 == 0,
      noticeIdentity < 2048,
      mrifPhysical < UInt64(1) << capabilities.physicalAddressBits,
      noticePhysical < UInt64(1) << capabilities.physicalAddressBits,
      mrifPhysical < UInt64(1) << 56, noticePhysical < UInt64(1) << 56
    else { return nil }
    let pte = 1 | (UInt64(1) << 1) | ((mrifPhysical >> 9) << 7)
    let info = UInt64(noticeIdentity & 1023)
      | ((noticePhysical >> 12) << 10)
      | (UInt64(noticeIdentity >> 10) << 60)
    return RvIOMMUMSITableEntry(pte: pte, mrifInfo: info)
  }

  /// Validate an in-memory entry exactly. Reserved encodings M=0/2, custom
  /// entries and all nonzero reserved bits are malformed rather than treated
  /// as implementation personality.
  @_semantics("tarwin.context.any")
  public init?(words: (UInt64, UInt64), capabilities: RvIOMMUCapabilities) {
    let (pte, info) = words
    guard pte & 1 != 0, pte & (UInt64(1) << 63) == 0 else { return nil }
    switch (pte >> 1) & 3 {
    case 3:
      guard capabilities.supportsFlatMSITables, info == 0,
        pte & 0x3f8 == 0, pte >> 54 == 0
      else { return nil }
      let physical = ((pte >> 10) & ((UInt64(1) << 44) - 1)) << 12
      guard physical != 0, physical & 4095 == 0,
        physical < UInt64(1) << capabilities.physicalAddressBits
      else { return nil }
    case 1:
      guard capabilities.supportsFlatMSITables, capabilities.supportsMRIF,
        pte & 0x78 == 0, pte >> 54 == 0,
        info & ~(UInt64(0x3ff) | (UInt64(0xffffffffff) << 10) | (UInt64(1) << 60)) == 0
      else { return nil }
      let mrif = ((pte >> 7) & ((UInt64(1) << 47) - 1)) << 9
      let notice = ((info >> 10) & ((UInt64(1) << 44) - 1)) << 12
      guard mrif != 0, notice != 0,
        mrif < UInt64(1) << capabilities.physicalAddressBits,
        notice < UInt64(1) << capabilities.physicalAddressBits
      else { return nil }
    default:
      return nil
    }
    self.init(pte: pte, mrifInfo: info)
  }

  /// Basic translated interrupt-file page, nil in MRIF mode.
  @_semantics("tarwin.context.any")
  public var basicInterruptFilePhysical: UInt64? {
    guard (pte >> 1) & 3 == 3 else { return nil }
    return ((pte >> 10) & ((UInt64(1) << 44) - 1)) << 12
  }

  /// MRIF notice identity, nil outside MRIF mode.
  @_semantics("tarwin.context.any")
  public var noticeIdentity: UInt16? {
    guard (pte >> 1) & 3 == 1 else { return nil }
    return UInt16((mrifInfo & 1023) | (((mrifInfo >> 60) & 1) << 10))
  }
}
