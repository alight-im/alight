/// Flat MSI interrupt remapping for the RISC-V IOMMU.
///
/// Tarwin §18.2 rule 3 makes IOMMU remapping part of every MSI/MSI-X route.
/// On rv64 that mechanism is not a vector-number table of the x64 form: an
/// MSI is a memory write whose address names a virtual interrupt-file page
/// and whose data is the interrupt identity. The IOMMU recognises the page
/// through the device context's mask/pattern pair, extracts a dense interrupt
/// file number from the wildcarded page-number bits and reads one sixteen-byte
/// flat MSI page-table entry. Only then does the write receive the real
/// interrupt-file page (or MRIF and notice target) it may reach.
///
/// This file owns the exact window arithmetic, the fixed table image and the
/// write/invalidation ordering of an edit. It does not allocate contiguous
/// physical memory, program device MSI capability registers or decide which
/// hart owns a vector; those remain composition responsibilities. The table
/// image is fixed storage because MSI routing is used in the kernel's
/// no-allocation profile.
///
/// The table is limited to 512 entries, matching Tarwin's machine-wide
/// virtual-CPU bound. That is an implementation bound rather than an
/// architectural maximum. A composition chooses mask bits for the interrupt
/// files it actually uses; choosing more than nine wildcard bits would create
/// a sparse architectural namespace this implementation does not claim to
/// carry. Every operation still indexes directly, so cost does not grow with
/// interrupt or machine history.

/// Width in bits of the guest physical page number an IOMMU can compare in
/// its MSI mask/pattern fields. This is MGPAW minus twelve, using the first
/// supported x4 mode in the architectural priority order and PAS when no x4
/// mode exists. Nil means contradictory capability evidence; the callers
/// already validate the capability word itself.
@_semantics("tarwin.context.any")
public func rvIOMMUMSIGuestPageBits(
  capabilities: RvIOMMUCapabilities
) -> UInt8? {
  let guestWidth: UInt8
  if capabilities.supportsSv57x4 { guestWidth = 59 }
  else if capabilities.supportsSv48x4 { guestWidth = 50 }
  else if capabilities.supportsSv39x4 { guestWidth = 41 }
  else if capabilities.supportsSv32x4 { guestWidth = 34 }
  else { guestWidth = capabilities.physicalAddressBits }
  guard guestWidth >= 12, guestWidth <= 64 else { return nil }
  return guestWidth - 12
}

/// A validated MSI-address mask/pattern window and the dense flat table that
/// backs it. Mask and pattern are page-number fields, not byte-address masks:
/// bit zero is guest physical address bit twelve.
public struct RvIOMMUFlatMSIWindow: Equatable, Sendable {
  /// Fixed implementation bound: nine extracted mask bits produce 512 dense
  /// entries. The composition can always use fewer entries by clearing mask
  /// bits, but cannot use this implementation for a wider sparse machine.
  public static let maximumIndexBits: UInt8 = 9
  public static let maximumEntries: UInt16 = 512

  public let mask: UInt64
  public let pattern: UInt64
  public let indexBits: UInt8
  public let entryCount: UInt16

  /// Validate one canonical window. The architectural fields are 52 bits;
  /// bits at or above the implemented guest page-number width are reserved
  /// and must be zero. Pattern bits underneath mask bits are meaningless to
  /// hardware, so Tarwin admits only the canonical form in which they are
  /// zero rather than preserving two descriptions of one routing window.
  /// More than `maximumIndexBits` wildcard bits is outside the fixed table
  /// implementation.
  @_semantics("tarwin.context.any")
  public init?(
    mask: UInt64,
    pattern: UInt64,
    capabilities: RvIOMMUCapabilities
  ) {
    guard capabilities.supportsFlatMSITables,
      let pageBits = rvIOMMUMSIGuestPageBits(capabilities: capabilities),
      mask >> 52 == 0, pattern >> 52 == 0
    else { return nil }
    let widthMask = pageBits == 64 ? UInt64.max : (UInt64(1) << UInt64(pageBits)) - 1
    guard mask & ~widthMask == 0, pattern & ~widthMask == 0,
      pattern & mask == 0
    else { return nil }
    let bits = UInt8(mask.nonzeroBitCount)
    guard bits <= Self.maximumIndexBits,
      let entries = UInt16(exactly: UInt32(1) << UInt32(bits))
    else { return nil }
    self.mask = mask
    self.pattern = pattern
    indexBits = bits
    entryCount = entries
  }

  /// Whether a guest physical address is in the virtual interrupt-file
  /// window. The comparison is architectural page-number equality outside
  /// every mask bit. Addresses outside the machine's representable guest
  /// width do not match even if their low bits do.
  @_semantics("tarwin.context.any")
  public func matches(guestPhysicalAddress: UInt64, capabilities: RvIOMMUCapabilities) -> Bool {
    guard let pageBits = rvIOMMUMSIGuestPageBits(capabilities: capabilities)
    else { return false }
    let page = guestPhysicalAddress >> 12
    if pageBits < 64, page >> UInt64(pageBits) != 0 { return false }
    return rvIOMMUMSIAddressMatches(
      guestPhysicalAddress: guestPhysicalAddress, mask: mask, pattern: pattern)
  }

  /// The dense flat-table index of one MSI address, nil when the address is
  /// outside the window. Because index construction is the architecture's
  /// parallel bit extraction, the result is always below `entryCount`.
  @_semantics("tarwin.context.any")
  public func entryIndex(
    guestPhysicalAddress: UInt64,
    capabilities: RvIOMMUCapabilities
  ) -> UInt16? {
    guard matches(guestPhysicalAddress: guestPhysicalAddress, capabilities: capabilities)
    else { return nil }
    let index = rvIOMMUMSIInterruptFileNumber(
      guestPhysicalAddress: guestPhysicalAddress, mask: mask)
    guard index < UInt64(entryCount) else { return nil }
    return UInt16(index)
  }

  /// Bytes of dense table entries, before rounding to the whole memory page
  /// the table pointer names. This is exact power-of-two arithmetic because
  /// the index width was admitted at construction.
  @_semantics("tarwin.context.any")
  public var entryBytes: UInt64 { UInt64(entryCount) * 16 }

  /// The contiguous bytes the composition must pin. Even a one-entry table
  /// consumes the architectural page because `msiptp` carries only a PPN.
  @_semantics("tarwin.context.any")
  public var pinnedBytes: UInt64 { max(UInt64(4096), entryBytes) }

  /// Whether a physical root can represent every dense index through the
  /// architecture's `(root | index * 16)` construction. A table of one page
  /// needs only the PPN's 4 KiB alignment. A larger table must be naturally
  /// aligned to its own power-of-two byte length; otherwise the OR can drop
  /// a carry and two indexes can alias one entry.
  @_semantics("tarwin.context.any")
  public func validTableRoot(_ physicalRoot: UInt64, capabilities: RvIOMMUCapabilities) -> Bool {
    guard physicalRoot != 0, physicalRoot & 4095 == 0,
      physicalRoot < UInt64(1) << capabilities.physicalAddressBits,
      physicalRoot < UInt64(1) << 56
    else { return false }
    let alignment = pinnedBytes
    guard physicalRoot & (alignment - 1) == 0 else { return false }
    let end = physicalRoot.addingReportingOverflow(pinnedBytes - 1)
    guard !end.overflow else { return false }
    return end.partialValue < UInt64(1) << capabilities.physicalAddressBits
  }
}

/// One ordered doubleword write in a table edit. The IOMMU may read the two
/// words of an MSI PTE in either order, so a live edit must never publish a
/// valid first word while the second word still belongs to another route.
public struct RvIOMMUFlatMSITableWrite: Equatable, Sendable {
  public let entryIndex: UInt16
  /// Byte offset within the sixteen-byte entry: zero for the PTE word and
  /// eight for the MRIF information word.
  public let byteOffset: UInt8
  public let value: UInt64

  @_semantics("tarwin.context.any")
  public init?(entryIndex: UInt16, byteOffset: UInt8, value: UInt64) {
    guard byteOffset == 0 || byteOffset == 8 else { return nil }
    self.entryIndex = entryIndex
    self.byteOffset = byteOffset
    self.value = value
  }
}

/// The complete architectural edit of one MSI PTE: ordered memory writes
/// followed by the exact second-stage invalidation for the untranslated MSI
/// page. The command must complete before the composition treats the edit as
/// visible. Until it completes the architecture explicitly permits either the
/// old or new PTE to be used; edit ordering exists to make both of those
/// outcomes owned states rather than a torn MRIF/basic mixture.
public struct RvIOMMUFlatMSITableEdit: Equatable, Sendable {
  public let writes: InlineArray<3, RvIOMMUFlatMSITableWrite?>
  public let writeCount: UInt8
  public let invalidation: RvIOMMUCommand

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.writeCount == right.writeCount, left.invalidation == right.invalidation
    else { return false }
    for index in 0..<3 where left.writes[index] != right.writes[index] { return false }
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate init?(
    writes: InlineArray<3, RvIOMMUFlatMSITableWrite?>,
    writeCount: UInt8,
    invalidation: RvIOMMUCommand?
  ) {
    guard let invalidation, writeCount <= 3 else { return nil }
    self.writes = writes
    self.writeCount = writeCount
    self.invalidation = invalidation
  }

  /// Apply this edit's memory half to a validated in-memory table model.
  /// This is behavioral test composition: a production composition performs
  /// the same ordered writes into pinned physical memory before queueing the
  /// invalidation command.
  @_semantics("tarwin.context.any")
  public func applyMemoryWrites(to table: inout RvIOMMUFlatMSIRemappingTable) -> Bool {
    var index = 0
    while index < Int(writeCount) {
      guard let write = writes[index],
        table.writeArchitecturalWord(write)
      else { return false }
      index += 1
    }
    return true
  }
}

/// A dense flat MSI remapping table. Only entries below the window's
/// `entryCount` can be live; the rest of the fixed storage is always invalid.
/// Entry memory itself is architectural data and never allocates.
public struct RvIOMMUFlatMSIRemappingTable: Equatable, Sendable {
  public let window: RvIOMMUFlatMSIWindow
  public let physicalRoot: UInt64
  private var valid = InlineArray<8, UInt64>(repeating: 0)
  private var entries = InlineArray<512, RvIOMMUFlatMSITableWrite>(repeating:
    RvIOMMUFlatMSITableWrite(entryIndex: 0, byteOffset: 0, value: 0)!)

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.window == right.window, left.physicalRoot == right.physicalRoot
    else { return false }
    for bank in 0..<8 where left.valid[bank] != right.valid[bank] { return false }
    for index in 0..<512 {
      guard left.entries[index] == right.entries[index],
        left.infoWords[index] == right.infoWords[index]
      else { return false }
    }
    return true
  }

  /// Construct an empty table over one validated root. Every entry starts
  /// invalid, so memory left by firmware or a previous kernel cannot raise an
  /// interrupt before a vector owner publishes it.
  @_semantics("tarwin.context.any")
  public init?(
    window: RvIOMMUFlatMSIWindow,
    physicalRoot: UInt64,
    capabilities: RvIOMMUCapabilities
  ) {
    guard window.validTableRoot(physicalRoot, capabilities: capabilities)
    else { return nil }
    self.window = window
    self.physicalRoot = physicalRoot
  }

  @_semantics("tarwin.context.any")
  private func validWord(index: UInt16) -> (bank: Int, bit: UInt64)? {
    guard index < RvIOMMUFlatMSIWindow.maximumEntries else { return nil }
    return (Int(index / 64), UInt64(1) << UInt64(index % 64))
  }

  /// Whether an entry is live. Out-of-window indexes are absent rather than
  /// false positives from spare fixed storage.
  @_semantics("tarwin.context.any")
  public func isLive(_ index: UInt16) -> Bool {
    guard index < window.entryCount, let location = validWord(index: index)
    else { return false }
    return valid[location.bank] & location.bit != 0
  }

  /// The live entry's two architectural words, nil for a vacant or invalid
  /// index. Entry zero is a legitimate MSI table entry; vacancy is tracked
  /// separately from the payload words.
  @_semantics("tarwin.context.any")
  public func entry(_ index: UInt16) -> (pte: UInt64, mrifInfo: UInt64)? {
    guard isLive(index) else { return nil }
    let stored = entries[Int(index)]
    return (stored.value, entries[Int(index)].byteOffset == 0
      ? entriesMirrorInfo(index) : 0)
  }

  /// Internal representation keeps PTE and MRIF information packed as two
  /// writes. This helper is intentionally small and total; invalid entries
  /// have zero information.
  @_semantics("tarwin.context.any")
  private func entriesMirrorInfo(_ index: UInt16) -> UInt64 {
    infoWords[Int(index)]
  }

  private var infoWords = InlineArray<512, UInt64>(repeating: 0)

  /// Write one word exactly as an edit plan orders it. This mutating model
  /// exists so tests and hosted composition can compare the architectural
  /// table state without performing interpretation of their own.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeArchitecturalWord(_ write: RvIOMMUFlatMSITableWrite) -> Bool {
    guard write.entryIndex < window.entryCount,
      let location = validWord(index: write.entryIndex)
    else { return false }
    if write.byteOffset == 0 {
      entries[Int(write.entryIndex)] = write
      if write.value & 1 != 0 { valid[location.bank] |= location.bit }
      else { valid[location.bank] &= ~location.bit }
    } else {
      infoWords[Int(write.entryIndex)] = write.value
    }
    return true
  }

  /// The invalidation required after changing the PTE selected by an MSI
  /// address. `guestSoftContextID` is the exact GSCID of the device context's
  /// `iohgatp`, never a convenience zero when the context carries another
  /// identifier.
  @_semantics("tarwin.context.any")
  public func invalidation(
    forMSIAddress guestPhysicalAddress: UInt64,
    guestSoftContextID: UInt32,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUCommand? {
    guard window.entryIndex(
      guestPhysicalAddress: guestPhysicalAddress, capabilities: capabilities) != nil
    else { return nil }
    return RvIOMMUCommand.iotinvalGVMA(
      guestSoftContextID: guestSoftContextID,
      address: guestPhysicalAddress & ~UInt64(4095),
      guestValid: true,
      addressValid: true)
  }

  /// Whole-context invalidation for edits whose exact MSI page is no longer
  /// known. The composition pays the wider invalidation rather than guessing
  /// an address or skipping cache maintenance.
  @_semantics("tarwin.context.any")
  public func invalidateAll(guestSoftContextID: UInt32) -> RvIOMMUCommand? {
    RvIOMMUCommand.iotinvalGVMA(
      guestSoftContextID: guestSoftContextID,
      guestValid: true,
      addressValid: false)
  }

  /// The IOFENCE.C form that proves previously processed MSI writes are
  /// committed to the global ordering point. This does not invalidate cached
  /// translations; it is the final ownership drain after the invalidation
  /// completes, before vector teardown reuses interrupt identities.
  @_semantics("tarwin.context.any")
  public func drainProcessedWrites() -> RvIOMMUCommand? {
    RvIOMMUCommand.iofence(orderReads: false, orderWrites: true)
  }

  /// Plan installation of a valid entry. The MRIF information word is written
  /// before the valid PTE word. For a basic translation that word is the
  /// architectural zero it must remain, so even stale information from an
  /// earlier owner cannot become part of the route.
  @_semantics("tarwin.context.any")
  public func installation(
    entry: RvIOMMUMSITableEntry,
    atMSIAddress guestPhysicalAddress: UInt64,
    guestSoftContextID: UInt32,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUFlatMSITableEdit? {
    guard let index = window.entryIndex(
      guestPhysicalAddress: guestPhysicalAddress, capabilities: capabilities),
      !isLive(index),
      RvIOMMUMSITableEntry(words: entry.words, capabilities: capabilities) == entry,
      let invalidation = invalidation(
        forMSIAddress: guestPhysicalAddress,
        guestSoftContextID: guestSoftContextID,
        capabilities: capabilities),
      let info = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 8, value: entry.mrifInfo),
      let pte = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 0, value: entry.pte)
    else { return nil }
    var writes = InlineArray<3, RvIOMMUFlatMSITableWrite?>(repeating: nil)
    writes[0] = info
    writes[1] = pte
    return RvIOMMUFlatMSITableEdit(
      writes: writes, writeCount: 2, invalidation: invalidation)
  }

  /// Plan retirement of an entry. The valid word disappears first; only after
  /// it cannot form a valid pair is the information word cleared. The caller
  /// must still complete the invalidation and drain before releasing vector
  /// ownership, because the IOMMU may use the old entry in between.
  @_semantics("tarwin.context.any")
  public func retirement(
    atMSIAddress guestPhysicalAddress: UInt64,
    guestSoftContextID: UInt32,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUFlatMSITableEdit? {
    guard let index = window.entryIndex(
      guestPhysicalAddress: guestPhysicalAddress, capabilities: capabilities),
      isLive(index),
      let invalidation = invalidation(
        forMSIAddress: guestPhysicalAddress,
        guestSoftContextID: guestSoftContextID,
        capabilities: capabilities),
      let clearPTE = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 0, value: 0),
      let clearInfo = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 8, value: 0)
    else { return nil }
    var writes = InlineArray<3, RvIOMMUFlatMSITableWrite?>(repeating: nil)
    writes[0] = clearPTE
    writes[1] = clearInfo
    return RvIOMMUFlatMSITableEdit(
      writes: writes, writeCount: 2, invalidation: invalidation)
  }

  /// Plan replacement of one live entry. The first write clears validity, so
  /// a concurrent table walk can see only the complete old pair, the invalid
  /// transitional state or the complete new pair after ordering — never a
  /// new PTE with the old MRIF information word.
  @_semantics("tarwin.context.any")
  public func replacement(
    entry: RvIOMMUMSITableEntry,
    atMSIAddress guestPhysicalAddress: UInt64,
    guestSoftContextID: UInt32,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUFlatMSITableEdit? {
    guard let index = window.entryIndex(
      guestPhysicalAddress: guestPhysicalAddress, capabilities: capabilities),
      isLive(index),
      RvIOMMUMSITableEntry(words: entry.words, capabilities: capabilities) == entry,
      let invalidation = invalidation(
        forMSIAddress: guestPhysicalAddress,
        guestSoftContextID: guestSoftContextID,
        capabilities: capabilities),
      let clear = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 0, value: 0),
      let info = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 8, value: entry.mrifInfo),
      let pte = RvIOMMUFlatMSITableWrite(
        entryIndex: index, byteOffset: 0, value: entry.pte)
    else { return nil }
    var writes = InlineArray<3, RvIOMMUFlatMSITableWrite?>(repeating: nil)
    writes[0] = clear
    writes[1] = info
    writes[2] = pte
    return RvIOMMUFlatMSITableEdit(
      writes: writes, writeCount: 3, invalidation: invalidation)
  }
}

extension RvIOMMUDeviceContext {
  /// Complete form of the guest-domain constructor, with the table root kept
  /// explicit because a window describes selection arithmetic rather than
  /// memory ownership. `table` must be the same dense window and a root valid
  /// for it. The returned context is revalidated from its architectural eight
  /// words before publication.
  @_semantics("tarwin.context.any")
  public static func guestDomainWithFlatMSIRemapping(
    firstStageMode: RvIOMMUFirstStageMode,
    firstStageRoot: UInt64,
    secondStageMode: RvIOMMUSecondStageMode,
    secondStageRoot: UInt64,
    guestSoftContextID: UInt32,
    processSoftContextID: UInt32 = 0,
    control: RvIOMMUTranslationControl,
    table: RvIOMMUFlatMSIRemappingTable,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUDeviceContext? {
    guard secondStageMode != .bare,
      !control.processDirectory,
      firstStageMode != .bare || processSoftContextID == 0,
      processSoftContextID < 1 << 20,
      let fsc = rvIOMMUFirstStagePointer(
        mode: firstStageMode,
        physicalRoot: firstStageRoot,
        capabilities: capabilities),
      let iohgatp = rvIOMMUSecondStagePointer(
        mode: secondStageMode,
        physicalRoot: secondStageRoot,
        guestSoftContextID: guestSoftContextID,
        capabilities: capabilities),
      let msiptp = rvIOMMUMSITablePointer(
        mode: .flat,
        physicalRoot: table.physicalRoot,
        capabilities: capabilities)
    else { return nil }
    var words = InlineArray<8, UInt64>(repeating: 0)
    words[0] = control.rawValue
    words[1] = iohgatp
    words[2] = firstStageMode == .bare ? 0 : UInt64(processSoftContextID) << 12
    words[3] = fsc
    words[4] = msiptp
    words[5] = table.window.mask
    words[6] = table.window.pattern
    words[7] = 0
    return RvIOMMUDeviceContext(words: words, capabilities: capabilities)
  }
}

extension RvIOMMUDeviceContext {
  /// Production host-slot constructor for Tarwin §18.2. A host driver still
  /// owns only its first-stage domain, but the device context also carries a
  /// Tarwin-controlled non-Bare second stage. That second stage is what makes
  /// architectural MSI recognition legal (`msiptp` must be Off when x4 is
  /// Bare) and gives the kernel an isolation layer the driver cannot rewrite.
  /// The first-stage output is therefore a guest-physical MSI-file page which
  /// the flat table translates before ordinary second-stage translation.
  ///
  /// This is intentionally a small composition surface rather than a global
  /// device-slot policy object: the memory manager still owns both translation
  /// roots, the interrupt composer owns the IMSIC target and this constructor
  /// proves only that the architectural pieces form one valid context.
  @_semantics("tarwin.context.any")
  public static func hostDomainWithFlatMSIRemapping(
    firstStageMode: RvIOMMUFirstStageMode,
    firstStageRoot: UInt64,
    secondStageMode: RvIOMMUSecondStageMode,
    secondStageRoot: UInt64,
    guestSoftContextID: UInt32,
    processSoftContextID: UInt32 = 0,
    control: RvIOMMUTranslationControl,
    table: RvIOMMUFlatMSIRemappingTable,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUDeviceContext? {
    guestDomainWithFlatMSIRemapping(
      firstStageMode: firstStageMode,
      firstStageRoot: firstStageRoot,
      secondStageMode: secondStageMode,
      secondStageRoot: secondStageRoot,
      guestSoftContextID: guestSoftContextID,
      processSoftContextID: processSoftContextID,
      control: control,
      table: table,
      capabilities: capabilities)
  }
}
