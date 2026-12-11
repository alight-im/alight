/// AMD-Vi architectural structure and command encodings (Tarwin §18.1 and
/// §18.2). These types are the x64 architecture package's exact AMD IOMMU
/// surface: feature interpretation, register images, device-table entries,
/// host I/O page-table entries, interrupt-remapping entries, command-ring
/// descriptors, event records and enhanced peripheral page-request records.
/// Unit discovery, memory ownership, command execution, domain lifetime,
/// PASID policy and device-group recovery remain device-composition work.
///
/// AMD's disabled or invalid device-table state forwards transactions
/// untranslated. Tarwin therefore uses the encodings here only as part of a
/// cold start in which every device behind the unit is quiesced and every
/// device-table entry is made explicitly blocked before the unit is enabled.
/// No constructor in this file treats absence of an IOMMU, absence of PASID
/// support or absence of interrupt remapping as permission to bypass it.

/// Architectural register offsets of one AMD-Vi MMIO register block. The
/// command/event/status extension registers are valid only when the platform
/// proves the register extent covers them; the numeric address alone is not
/// machine evidence.
public enum X64AmdViRegister {
  public static let deviceTableBase: UInt32 = 0x00
  public static let commandBufferBase: UInt32 = 0x08
  public static let eventLogBase: UInt32 = 0x10
  public static let control: UInt32 = 0x18
  public static let features: UInt32 = 0x30
  public static let pageRequestLogBase: UInt32 = 0x38
  public static let extendedFeatures2: UInt32 = 0x01a0

  public static let commandHead: UInt32 = 0x2000
  public static let commandTail: UInt32 = 0x2008
  public static let eventHead: UInt32 = 0x2010
  public static let eventTail: UInt32 = 0x2018
  public static let status: UInt32 = 0x2020
  public static let extent: UInt32 = 0x2028
  public static let pageRequestHead: UInt32 = 0x2030
  public static let pageRequestTail: UInt32 = 0x2038

  /// Whether the trusted register extent reaches the inclusive final byte
  /// needed by the base command/event interface.
  @_semantics("tarwin.context.any")
  public static func extentCoversCommandEventInterface(bytes: UInt32) -> Bool {
    bytes >= extent + 8
  }

  /// Whether the trusted register extent reaches the enhanced page-request
  /// head and tail registers. A platform whose extent is shorter must not
  /// enable page-request service even when the feature register advertises it.
  @_semantics("tarwin.context.any")
  public static func extentCoversPageRequests(bytes: UInt32) -> Bool {
    bytes >= pageRequestTail + 8
  }
}

/// The architectural host-physical-address limit used by AMD-Vi structure
/// pointers. Bit 51 is the highest implemented physical-structure bit in the
/// architectural encodings represented here.
@_semantics("tarwin.context.any")
public func x64AmdViStructureAddressValid(_ physical: UInt64, bytes: UInt64) -> Bool {
  guard physical != 0, bytes != 0, physical & 4095 == 0 else { return false }
  let limit = (UInt64(1) << 52) - 1
  return physical <= limit && bytes - 1 <= limit - physical
}

/// Decoded AMD-Vi feature-register evidence. Reserved or all-ones register
/// images are not optional features; they are malformed machine evidence and
/// produce no value. The exact architectural bit meanings are deliberately
/// kept separate so composition cannot accidentally treat PASID translation,
/// enhanced page requests or interrupt remapping as one undifferentiated
/// capability.
public struct X64AmdViFeatures: Equatable, Sendable {
  public let rawValue: UInt64
  /// Peripheral page-request service is enumerated.
  public let pageRequests: Bool
  /// The architectural INVALIDATE_IOMMU_ALL command exists.
  public let invalidateAll: Bool
  /// x2APIC translation support (architectural XT evidence).
  public let x2APICSupport: Bool
  /// Guest-APIC-format interrupt-entry support (architectural GA evidence).
  public let guestAPICFormatSupport: Bool
  /// The unit has the x2APIC-facing interrupt-remapping form Tarwin uses:
  /// 128-bit guest-APIC-format entries with 32-bit destinations.
  public let x2APICInterruptRemapping: Bool
  /// Guest/PASID translation is supported.
  public let pasidTranslation: Bool
  /// Requests without a PASID can be routed to PASID zero.
  public let pasidZeroRouting: Bool
  /// Guest I/O translation support is enumerated (the architectural GIOSUP
  /// evidence). Tarwin's composition separately proves privilege confinement
  /// of the processor-format tables this support can select.
  public let guestIOTranslationSupport: Bool
  /// Enhanced page-request records carry the PASID and permission evidence
  /// needed for shared virtual addressing.
  public let enhancedPageRequests: Bool
  /// The number of meaningful PASID bits, zero when PASID translation is not
  /// usable for Tarwin's shared-addressing contract.
  public let pasidBits: UInt8
  /// Whether GLX evidence permits at least one intermediate PASID-table
  /// level. This is a convenience summary only; `guestTableLevels` is the
  /// exact architectural shape and distinguishes two-level from three-level
  /// evidence.
  public let twoLevelPASIDTables: Bool
  /// Host I/O page-table depth encoding; value three is architectural
  /// reserved evidence and makes the whole feature image invalid.
  public let hostTableDepth: UInt8
  /// Guest translation input-width encoding (the architectural GATS field).
  public let guestTranslationSize: UInt8
  /// Guest/PASID table level encoding (the architectural GLX field); zero is
  /// one-level only, and value three is reserved evidence.
  public let guestTableLevels: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue != .max, rawValue & (1 << 6) != 0 else { return nil }
    let hostDepth = UInt8((rawValue >> 10) & 3)
    let guestTranslationSize = UInt8((rawValue >> 12) & 3)
    let guestTableLevels = UInt8((rawValue >> 14) & 3)
    guard hostDepth != 3, guestTableLevels != 3 else { return nil }
    self.rawValue = rawValue
    pageRequests = rawValue & 2 != 0
    invalidateAll = true
    x2APICSupport = rawValue & (1 << 2) != 0
    guestAPICFormatSupport = rawValue & (1 << 7) != 0
    x2APICInterruptRemapping = x2APICSupport && guestAPICFormatSupport
    pasidTranslation = rawValue & (1 << 4) != 0
    pasidZeroRouting = rawValue & (UInt64(1) << 37) != 0
    guestIOTranslationSupport = rawValue & (UInt64(1) << 48) != 0
    enhancedPageRequests = rawValue & (UInt64(1) << 50) != 0
    hostTableDepth = hostDepth
    self.guestTranslationSize = guestTranslationSize
    self.guestTableLevels = guestTableLevels
    twoLevelPASIDTables = guestTableLevels != 0
    let shared = pasidTranslation && pasidZeroRouting && guestIOTranslationSupport
      && guestTranslationSize <= 1
    let pasidWidth = UInt8((rawValue >> 32) & 31) + 1
    // PASID is architecturally twenty bits. A unit usable for Tarwin's
    // shared-addressing contract cannot meaningfully enumerate a wider
    // format; accepting it would let composition compare wire PASIDs against
    // a width no AMD-Vi record can carry.
    guard !shared || pasidWidth <= 20 else { return nil }
    pasidBits = shared ? pasidWidth : 0
  }

  /// Whether the unit can serve Tarwin's enhanced nonzero-PASID page-request
  /// contract. Legacy-format requests are not weaker evidence of the same
  /// thing: they cannot carry the PASID and permission facts the contract
  /// needs, so they must remain disabled.
  @_semantics("tarwin.context.any")
  public var usableEnhancedPageRequests: Bool {
    pageRequests && pasidBits != 0 && enhancedPageRequests
  }

  /// Whether this unit's evidence admits one shared-addressing geometry.
  /// PASID translation, PASID-zero routing and guest I/O protection are
  /// already folded into `pasidBits`; this additionally requires the requested
  /// width, enough GLX table levels and architectural evidence for the
  /// selected processor-format depth. A unit reporting five-level input can
  /// select either depth; four-level-only evidence cannot select five. The
  /// caller still must prove that the process root being installed actually
  /// has the selected depth and remains pinned for the context lifetime.
  @_semantics("tarwin.context.any")
  public func admitsSharedAddressing(
    requiredPASIDBits: UInt8,
    pasidTableLevels: UInt8,
    guestPagingDepth: X64AmdViGuestPagingDepth
  ) -> Bool {
    guard pasidBits != 0, requiredPASIDBits >= 1, requiredPASIDBits <= pasidBits,
      let minimumLevels = X64AmdViPasidSlots.minimumTableLevels(pasidBits: requiredPASIDBits),
      pasidTableLevels >= minimumLevels,
      pasidTableLevels <= guestTableLevels
    else { return false }
    switch guestPagingDepth {
    case .fourLevel:
      return guestTranslationSize <= 1
    case .fiveLevel:
      return guestTranslationSize == 1
    }
  }

  /// Machine-wide intersection of feature evidence. Structural geometry is
  /// kept only when it is identical; differing PASID widths narrow to the
  /// smaller width, while differing table-shape support removes optional
  /// shared-addressing support rather than inventing a common format.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self? {
    guard hostTableDepth == other.hostTableDepth,
      guestTranslationSize == other.guestTranslationSize,
      guestTableLevels == other.guestTableLevels
    else { return nil }
    var raw = rawValue
    // Start from a bit-intersection and then preserve the architectural width
    // fields separately: a bit-wise intersection of multi-bit widths would
    // produce values neither machine reported.
    raw &= other.rawValue
    let width = min(pasidBits, other.pasidBits)
    raw &= ~(UInt64(31) << 32)
    if width != 0 {
      raw |= UInt64(width - 1) << 32
    } else {
      // Encoded width zero is still one PASID bit. Remove the feature
      // evidence instead of manufacturing a capability neither unit had.
      raw &= ~((UInt64(1) << 4) | (UInt64(1) << 37) | (UInt64(1) << 48))
    }
    return Self(rawValue: raw)
  }
}

/// Decoded AMD-Vi extended-feature-register-two evidence. EFR2 is a separate
/// architectural register from EFR; in particular it carries whether interrupt
/// remapping tables may use the 2,048-entry form. Other EFR2 capabilities are
/// deliberately not collapsed into Boolean ownership here because this package
/// does not yet implement their machine objects. Reserved encodings of the
/// interrupt-table scale field are malformed machine evidence.
public struct X64AmdViExtendedFeatures2: Equatable, Sendable {
  public let rawValue: UInt64
  /// Architectural maximum interrupt-table entries admitted by this unit.
  public let interruptTableEntries: UInt32
  /// Largest valid architectural interrupt-table length field.
  public let maximumInterruptTableIndexBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue != .max else { return nil }
    switch (rawValue >> 8) & 3 {
    case 0:
      interruptTableEntries = 512
      maximumInterruptTableIndexBits = 9
    case 1:
      interruptTableEntries = 2048
      maximumInterruptTableIndexBits = 11
    default:
      return nil
    }
    self.rawValue = rawValue
  }

  /// Machine-wide interrupt-table scale intersection. This is deliberately
  /// not a whole-EFR2 bitwise intersection: other EFR2 fields are multi-bit
  /// capabilities this architecture does not yet own, while the table scale
  /// lattice is exactly legacy-or-2K and narrows to the smaller geometry.
  @_semantics("tarwin.context.any")
  public func maximumInterruptTableIndexBitsIntersected(
    with other: Self
  ) -> UInt8 {
    min(maximumInterruptTableIndexBits, other.maximumInterruptTableIndexBits)
  }

  /// Whether this feature evidence and one exact control mode admit a table
  /// length field. Reserved control mode values are never admissible. Legacy
  /// length fields remain legal in 2K mode, while length fields above nine
  /// require both EFR2 2K evidence and the control mode that makes the
  /// message address/data geometry architectural.
  @_semantics("tarwin.context.any")
  public func admitsInterruptTableLength(
    indexBits: UInt8,
    control: X64AmdViControl
  ) -> Bool {
    let mode = control.interruptTableModeField
    guard mode <= 1, indexBits <= maximumInterruptTableIndexBits else { return false }
    if indexBits <= 9 { return mode == 0 || maximumInterruptTableIndexBits == 11 }
    return mode == 1 && maximumInterruptTableIndexBits == 11
  }
}

/// A validated AMD-Vi ring-base register image. AMD-Vi ring lengths are
/// architectural powers of two in entries: length code 8 is 256 entries and
/// length code 9 is 512 entries. Each entry is sixteen bytes. The type
/// validates contiguous physical extent and alignment but does not allocate
/// or own memory.
public struct X64AmdViRingBase: Equatable, Sendable {
  public let physical: UInt64
  public let lengthCode: UInt8
  public let entries: UInt32
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(physical: UInt64, lengthCode: UInt8) {
    guard lengthCode >= 8, lengthCode <= 15 else { return nil }
    let entries = UInt32(1) << lengthCode
    let bytes = UInt64(entries) * 16
    guard x64AmdViStructureAddressValid(physical, bytes: bytes) else { return nil }
    self.physical = physical
    self.lengthCode = lengthCode
    self.entries = entries
    rawValue = physical | UInt64(lengthCode) << 56
  }

  /// The ring byte offset carried by a head or tail register. Nil for all
  /// ones, a misaligned offset or an offset outside this ring.
  @_semantics("tarwin.context.any")
  public func offset(_ raw: UInt64) -> UInt64? {
    guard raw != .max, raw & 15 == 0, raw < UInt64(entries) * 16 else { return nil }
    return raw
  }

  /// The architectural next offset after `offset`.
  @_semantics("tarwin.context.any")
  public func advancedOffset(_ offset: UInt64, entries count: UInt64 = 1) -> UInt64? {
    guard self.offset(offset) != nil, count != 0, count <= UInt64(entries) else { return nil }
    return (offset + count * 16) % (UInt64(entries) * 16)
  }
}

/// AMD-Vi command descriptor kinds represented by the architecture package.
/// The numeric opcode occupies bits 63...60 of the low quadword.
public enum X64AmdViCommandKind: UInt8, Equatable, Sendable {
  case completionWait = 1
  case invalidateDeviceTableEntry = 2
  case invalidateIOMMUPages = 3
  case invalidateDeviceCache = 4
  case invalidateInterruptTable = 5
  case completePageRequest = 7
  case invalidateIOMMUAll = 8
}

/// A validated sixteen-byte AMD-Vi command descriptor. These constructors
/// serialize architectural fields exactly; execution, serialization,
/// completion waiting and recovery from uncertain execution remain with the
/// unit owner.
public struct X64AmdViCommand: Equatable, Sendable {
  public let low: UInt64
  public let high: UInt64

  @_semantics("tarwin.context.any")
  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }

  @_semantics("tarwin.context.any")
  public var kind: X64AmdViCommandKind? {
    X64AmdViCommandKind(rawValue: UInt8(low >> 60))
  }

  /// The host-physical-address bits AMD-Vi uses when an address covers every
  /// page or lies outside the ordinary page field.
  public static let everythingAddress: UInt64 = 0x7fff_ffff_ffff_f000

  /// Completion wait. The hardware stores `value` at `address` after every
  /// earlier command is complete. The target is an eight-byte physical store,
  /// not a page-table base: it must be naturally aligned and its complete
  /// eight-byte range must fit the architectural 52-bit command field. The
  /// optional interrupt flag is architectural command evidence; whether the
  /// unit may raise it remains controlled by control-register bit 4.
  @_semantics("tarwin.context.any")
  public static func completionWait(
    store value: UInt64, at address: UInt64, interrupt: Bool = false
  ) -> Self? {
    let limit = (UInt64(1) << 52) - 1
    guard address != 0, address & 7 == 0, address <= limit, 7 <= limit - address
    else { return nil }
    return Self(low: (UInt64(1) << 60) | address | 1 | (interrupt ? 2 : 0), high: value)
  }

  /// Invalidate one device-table entry.
  @_semantics("tarwin.context.any")
  public static func deviceTableEntry(device: UInt16) -> Self {
    Self(low: 2 << 60 | UInt64(device), high: 0)
  }

  /// Invalidate every translation cached for one domain.
  @_semantics("tarwin.context.any")
  public static func domain(_ domain: UInt16) -> Self {
    Self(low: 3 << 60 | UInt64(domain) << 32, high: everythingAddress | 1 | 2)
  }

  /// Invalidate one 4 KiB host I/O page of one domain.
  @_semantics("tarwin.context.any")
  public static func hostPage(domain: UInt16, address: UInt64) -> Self? {
    guard address & 4095 == 0, address <= everythingAddress else { return nil }
    return Self(low: 3 << 60 | UInt64(domain) << 32, high: address)
  }

  /// Invalidate one guest/PASID page. `includeTables` also invalidates cached
  /// upper-level walk entries and is mandatory when process page-table memory
  /// itself was retired or repurposed.
  @_semantics("tarwin.context.any")
  public static func guestPage(
    domain: UInt16, pasid: UInt32, address: UInt64, includeTables: Bool
  ) -> Self? {
    guard pasid < (1 << 20), address & 4095 == 0, address <= everythingAddress else { return nil }
    return Self(
      low: 3 << 60 | UInt64(domain) << 32 | UInt64(pasid),
      high: address | 4 | (includeTables ? 2 : 0))
  }

  /// Invalidate every cached guest translation and context of one PASID.
  @_semantics("tarwin.context.any")
  public static func guestAll(domain: UInt16, pasid: UInt32) -> Self? {
    guard pasid < (1 << 20) else { return nil }
    return Self(
      low: 3 << 60 | UInt64(domain) << 32 | UInt64(pasid),
      high: everythingAddress | 1 | 2 | 4)
  }

  /// Encode the address/span payload of a device-cache invalidation. `span`
  /// is the base-two page count exponent; span 52 with address zero is the
  /// architectural whole-cache form. Intermediate spans must be naturally
  /// aligned, because the low address bits are part of the encoded mask.
  @_semantics("tarwin.context.any")
  public static func deviceCachePayload(address: UInt64, span: UInt8) -> UInt64? {
    guard span <= 52, address & 4095 == 0, address >> 63 == 0 else { return nil }
    if span == 52 {
      guard address == 0 else { return nil }
      return everythingAddress | 1
    }
    if span != 0 {
      guard (address >> 12) & ((UInt64(1) << span) - 1) == 0 else { return nil }
      return address | (((UInt64(1) << (11 + UInt64(span))) - 1) & ~UInt64(4095)) | 1
    }
    return address
  }

  /// Invalidate a device's address-translation-cache entries for its DMA
  /// address space. `atsQueueDepth` is the raw architectural queue-depth
  /// field composition obtained from the device's ATS capability; it is not
  /// translated or defaulted here because the encoding belongs to machine
  /// evidence, not to a convenient software policy.
  @_semantics("tarwin.context.any")
  public static func deviceCache(
    device: UInt16, atsQueueDepth: UInt8, address: UInt64, span: UInt8
  ) -> Self? {
    guard let payload = deviceCachePayload(address: address, span: span) else { return nil }
    return Self(
      low: 4 << 60 | UInt64(device) << 32 | UInt64(atsQueueDepth) << 24 | UInt64(device),
      high: payload)
  }

  /// Invalidate a device's address-translation-cache entries for one nonzero
  /// PASID. AMD carries the PASID split across the low command word.
  @_semantics("tarwin.context.any")
  public static func deviceCache(
    device: UInt16, atsQueueDepth: UInt8, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Self? {
    guard pasid != 0, pasid < (1 << 20),
      let plain = deviceCache(
        device: device, atsQueueDepth: atsQueueDepth, address: address, span: span)
    else { return nil }
    return Self(
      low: plain.low | UInt64((pasid >> 8) & 0xff) << 16 | UInt64(pasid & 0xff) << 48,
      high: plain.high | 4)
  }

  /// Invalidate everything cached in the interrupt table of one device.
  @_semantics("tarwin.context.any")
  public static func interruptTable(device: UInt16) -> Self {
    Self(low: 5 << 60 | UInt64(device), high: 0)
  }

  /// Invalidate every AMD-Vi cache of the unit.
  public static let invalidateAll = Self(low: 8 << 60, high: 0)
}

/// The architectural first quadword opcode field of an event record. Values
/// not named here are integrity evidence for the composition, never silently
/// reinterpreted as device faults.
public enum X64AmdViEventCode: UInt8, Equatable, Sendable {
  case translationFault = 2
  case deviceCacheInvalidationTimeout = 7
  case invalidDeviceRequest = 8
  case invalidPageRequest = 9
}

/// One decoded AMD-Vi event record. `rawFirst` and `rawAddress` are retained
/// because exact diagnostics must not erase architectural evidence while
/// classifying it for policy.
public struct X64AmdViEvent: Equatable, Sendable {
  public let rawFirst: UInt64
  public let rawAddress: UInt64
  public let code: UInt8
  public let device: UInt16
  public let domainOrPASIDLow: UInt16
  public let pasid: UInt32?
  public let write: Bool
  public let interrupt: Bool
  public let translationByPASID: Bool
  public let tableReservedBit: Bool

  @_semantics("tarwin.context.any")
  public init(first: UInt64, address: UInt64) {
    rawFirst = first
    rawAddress = address
    code = UInt8(first >> 60)
    device = UInt16(truncatingIfNeeded: first)
    domainOrPASIDLow = UInt16((first >> 32) & 0xffff)
    // Event flags occupy the upper event dword at qword bits 48...59.
    // Architectural flag bit 9 (GN) — qword bit 57 — says the record carries
    // a PASID. Flag bit 0 (qword bit 48) is receive direction evidence for
    // page requests and must not be confused with PASID presence.
    translationByPASID = code == X64AmdViEventCode.translationFault.rawValue
      && first & (UInt64(1) << 57) != 0
    if translationByPASID {
      pasid = UInt32((first >> 32) & 0xffff) | UInt32((first >> 16) & 15) << 16
    } else {
      pasid = nil
    }
    write = first & (UInt64(1) << 53) != 0
    interrupt = code == X64AmdViEventCode.translationFault.rawValue
      && first & (UInt64(1) << 51) != 0
    tableReservedBit = first & (UInt64(1) << 55) != 0
  }

  @_semantics("tarwin.context.any")
  public var eventCode: X64AmdViEventCode? {
    X64AmdViEventCode(rawValue: code)
  }
}

/// One host-format AMD-Vi I/O page-table entry. The architecture contract
/// represented here is the 39-bit, three-level, 4 KiB-page form Tarwin uses
/// for device DMA domains. Large-device-page encodings and other input widths
/// are deliberately outside this narrow type.
public struct X64AmdViHostPageTableEntry: Equatable, Sendable {
  public let rawValue: UInt64

  public static let present: UInt64 = 1
  public static let read: UInt64 = 1 << 61
  public static let write: UInt64 = 1 << 62
  public static let addressMask: UInt64 = 0x000f_ffff_ffff_f000

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// A non-root link to the next table level. `nextLevel` is the architectural
  /// level number of the table being named; Tarwin's three-level host tables
  /// use values 1 and 2 at links.
  @_semantics("tarwin.context.any")
  public static func link(to table: UInt64, nextLevel: UInt8) -> Self? {
    guard nextLevel == 1 || nextLevel == 2,
      x64AmdViStructureAddressValid(table, bytes: 4096)
    else { return nil }
    return Self(rawValue: table | present | UInt64(nextLevel) << 9 | read | write)
  }

  /// A 4 KiB device-DMA leaf. The direction bits are independent because a
  /// device-write-only mapping must not imply device-read authority.
  @_semantics("tarwin.context.any")
  public static func leaf(frame: UInt64, deviceRead: Bool, deviceWrite: Bool) -> Self? {
    guard deviceRead || deviceWrite,
      x64AmdViStructureAddressValid(frame, bytes: 4096)
    else { return nil }
    var value = frame | present
    if deviceRead { value |= read }
    if deviceWrite { value |= write }
    return Self(rawValue: value)
  }

  /// The quarantine image of a detached frame: nonzero and not present, so
  /// a failed or incomplete invalidation can never be mistaken for a vacant
  /// slot or a live mapping.
  @_semantics("tarwin.context.any")
  public static func detached(frame: UInt64) -> Self? {
    guard x64AmdViStructureAddressValid(frame, bytes: 4096) else { return nil }
    return Self(rawValue: frame)
  }

  @_semantics("tarwin.context.any")
  public var isPresent: Bool { rawValue & Self.present != 0 }
  @_semantics("tarwin.context.any")
  public var address: UInt64 { rawValue & Self.addressMask }
  @_semantics("tarwin.context.any")
  public var permitsDeviceRead: Bool { rawValue & Self.read != 0 }
  @_semantics("tarwin.context.any")
  public var permitsDeviceWrite: Bool { rawValue & Self.write != 0 }

  /// Validate the exact shape this architecture writes for a host table link.
  @_semantics("tarwin.context.any")
  public func validLink(nextLevel: UInt8) -> Bool {
    let expected = Self.link(to: address, nextLevel: nextLevel)
    return expected?.rawValue == rawValue
  }

  /// Validate the exact shape of a present leaf, including nonzero frame and
  /// at least one direction. Other bits are rejected because this narrow host
  /// format never writes them.
  @_semantics("tarwin.context.any")
  public func validLeaf() -> Bool {
    guard isPresent, address != 0, x64AmdViStructureAddressValid(address, bytes: 4096)
    else { return false }
    let permissions = rawValue & (Self.read | Self.write)
    return permissions != 0 && rawValue == address | Self.present | permissions
  }
}

/// The first two device-table words of a host-translated DMA binding. The
/// architecture permits no implicit unmapped state: blocked entries are
/// explicit, and a translation root is accepted only as an aligned nonzero
/// AMD-Vi structure address.
public struct X64AmdViHostDeviceBinding: Equatable, Sendable {
  /// Device-table word zero.
  public let translation: UInt64
  /// Device-table word one.
  public let control: UInt64

  /// A blocked device: valid and translation-valid, but with no table and no
  /// permission. The second word is zero until domain control evidence is
  /// installed.
  public static let blockedTranslation: UInt64 = 3

  @_semantics("tarwin.context.any")
  public init?(domain: UInt16, root: UInt64, addressTranslationCache: Bool) {
    guard domain != 0, x64AmdViStructureAddressValid(root, bytes: 4096) else { return nil }
    translation = Self.blockedTranslation | 3 << 9 | root
      | X64AmdViHostPageTableEntry.read | X64AmdViHostPageTableEntry.write
    control = UInt64(domain) | (addressTranslationCache ? UInt64(1) << 32 : 0)
  }
}

/// One complete 256-bit host-translated AMD-Vi device-table entry. Word two
/// is interrupt ownership rather than an optional neighbor object: a device
/// binding that omits it is only half of the machine entry. Word three is
/// reserved zero in Tarwin's supported non-confidential-computing form, so
/// unknown state there is integrity evidence rather than carry-through data.
public struct X64AmdViHostDeviceTableEntry: Equatable, Sendable {
  public let word0: UInt64
  public let word1: UInt64
  public let word2: UInt64
  public let word3: UInt64

  /// The fail-closed cold entry: translation valid with no root or device
  /// permission, domain control vacant, interrupt requests blocked and every
  /// reserved high word zero.
  public static let blocked = Self(
    word0: X64AmdViHostDeviceBinding.blockedTranslation,
    word1: 0,
    word2: X64AmdViInterruptControl.blocked,
    word3: 0)

  @_semantics("tarwin.context.any")
  private init(word0: UInt64, word1: UInt64, word2: UInt64, word3: UInt64) {
    self.word0 = word0
    self.word1 = word1
    self.word2 = word2
    self.word3 = word3
  }

  @_semantics("tarwin.context.any")
  public init?(
    binding: X64AmdViHostDeviceBinding,
    interruptControl: UInt64,
    maximumInterruptIndexBits: UInt8 = 9
  ) {
    guard interruptControl == X64AmdViInterruptControl.blocked
      || X64AmdViInterruptControl.decodeTableBinding(
        interruptControl, maximumIndexBits: maximumInterruptIndexBits) != nil
    else { return nil }
    word0 = binding.translation
    word1 = binding.control
    word2 = interruptControl
    word3 = 0
  }

  /// Decode only the exact complete host-entry shape this architecture
  /// writes. Unknown high-word state, malformed interrupt ownership or any
  /// inconsistent host translation fragment is integrity evidence, never an
  /// ownership binding whose extra bits can be ignored.
  @_semantics("tarwin.context.any")
  public init?(
    word0: UInt64,
    word1: UInt64,
    word2: UInt64,
    word3: UInt64,
    maximumInterruptIndexBits: UInt8 = 9
  ) {
    guard word3 == 0 else { return nil }
    if word0 == Self.blocked.word0, word1 == 0, word2 == X64AmdViInterruptControl.blocked {
      self = .blocked
      return
    }
    let root = word0 & X64AmdViHostPageTableEntry.addressMask
    guard let binding = X64AmdViHostDeviceBinding(
      domain: UInt16(truncatingIfNeeded: word1),
      root: root,
      addressTranslationCache: word1 & (UInt64(1) << 32) != 0),
      binding.translation == word0,
      binding.control == word1,
      let entry = Self(
        binding: binding,
        interruptControl: word2,
        maximumInterruptIndexBits: maximumInterruptIndexBits)
    else { return nil }
    self = entry
  }
}

/// The processor-format paging depth an AMD-Vi shared-addressing device
/// table entry selects for every PASID context. AMD encodes the four-level
/// form as zero and the five-level form as one in bits 54...55 of device-table
/// word two. The encoding is carried separately from the PASID-table pointer
/// because word two also carries interrupt-remapping ownership.
public enum X64AmdViGuestPagingDepth: UInt64, Equatable, Sendable {
  case fourLevel = 0
  case fiveLevel = 1

  @_semantics("tarwin.context.any")
  public var deviceTableBits: UInt64 { rawValue << 54 }
}

/// Device-table words zero and one for a shared-addressing binding. In this
/// form the device table has no host translation root of its own: requests
/// carry PASIDs into processor-format context tables, while requests without
/// a PASID are routed to PASID zero. The context-table pointer is split
/// architecturally across both qwords; the serializer keeps those fragments
/// together so a composition cannot update half of one machine pointer.
public struct X64AmdViSharedDeviceBinding: Equatable, Sendable {
  /// Device-table word zero.
  public let translation: UInt64
  /// Device-table word one.
  public let control: UInt64
  /// The architectural GLX value: zero is one table level, one is two and
  /// two is three. Three is reserved machine evidence and is refused.
  public let pasidTableLevels: UInt8
  /// Processor-format paging depth applied to every selected PASID context.
  public let guestPagingDepth: X64AmdViGuestPagingDepth

  /// `contexts` is the root PASID context-table page. It must be one pinned
  /// zero-filled page. `pasidTableLevels` is the architectural GLX value, so
  /// zero means the root directly holds context entries and each additional
  /// level adds one nine-bit table level. The serializer does not decide
  /// PASID width or page-request policy; it only preserves the exact machine
  /// encoding of facts composition proved.
  @_semantics("tarwin.context.any")
  public init?(
    domain: UInt16,
    contextTableRoot contexts: UInt64,
    addressTranslationCache: Bool,
    pasidTableLevels: UInt8,
    guestPagingDepth: X64AmdViGuestPagingDepth
  ) {
    guard domain != 0, pasidTableLevels <= 2,
      x64AmdViStructureAddressValid(contexts, bytes: 4096)
    else { return nil }
    self.pasidTableLevels = pasidTableLevels
    self.guestPagingDepth = guestPagingDepth
    control = UInt64(domain)
      | (addressTranslationCache ? UInt64(1) << 32 : 0)
      | ((contexts >> 15) & 0xffff) << 16
      | ((contexts >> 31) & 0x1f_ffff) << 43
    translation = X64AmdViHostDeviceBinding.blockedTranslation
      | X64AmdViHostPageTableEntry.read | X64AmdViHostPageTableEntry.write
      | 1 << 55 | 1 << 54 | 1 << 52
      | UInt64(pasidTableLevels) << 56
      | ((contexts >> 12) & 7) << 58
  }

  /// Reconstruct the architectural split context-table root exactly. Because
  /// the type validates the root at construction, the fragments always form
  /// the original nonzero aligned page when decoded in the same order.
  @_semantics("tarwin.context.any")
  public var contextTableRoot: UInt64 {
    let low = (translation >> 58) & 7
    let middle = (control >> 16) & 0xffff
    let high = (control >> 43) & 0x1f_ffff
    return low << 12 | middle << 15 | high << 31
  }

  /// Device-table word two for one interrupt-control shape. The word is not
  /// formed by bit-or at the call site: this validates that the interrupt
  /// control is either Tarwin's blocked cold state or an exact table binding,
  /// proves it does not already carry paging-depth bits, then places the
  /// shared-addressing depth in its architectural field.
  /// `maximumInterruptIndexBits` is intersected machine evidence: pass eleven
  /// only when EFR2 admits the 2K form and the control image selects its
  /// message geometry.
  @_semantics("tarwin.context.any")
  public func deviceTableWord2(
    interruptControl: UInt64,
    maximumInterruptIndexBits: UInt8 = 9
  ) -> UInt64? {
    guard interruptControl == X64AmdViInterruptControl.blocked
      || X64AmdViInterruptControl.decodeTableBinding(
        interruptControl, maximumIndexBits: maximumInterruptIndexBits) != nil,
      interruptControl & (UInt64(3) << 54) == 0
    else { return nil }
    return interruptControl | guestPagingDepth.deviceTableBits
  }
}

/// One complete 256-bit shared-addressing device-table entry. AMD-Vi device
/// table entries are four qwords, not two: word zero and word one carry the
/// split PASID-table root and domain, word two combines interrupt ownership
/// with processor-format paging depth, and word three is reserved zero in
/// this Tarwin shape. Keeping the complete object together prevents a
/// composition from publishing the PASID half while forgetting the paging
/// depth or accidentally preserving unknown high-word state.
public struct X64AmdViSharedDeviceTableEntry: Equatable, Sendable {
  public let word0: UInt64
  public let word1: UInt64
  public let word2: UInt64
  public let word3: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    binding: X64AmdViSharedDeviceBinding,
    interruptControl: UInt64,
    maximumInterruptIndexBits: UInt8 = 9
  ) {
    guard let word2 = binding.deviceTableWord2(
      interruptControl: interruptControl, maximumInterruptIndexBits: maximumInterruptIndexBits)
    else { return nil }
    word0 = binding.translation
    word1 = binding.control
    self.word2 = word2
    word3 = 0
  }

  /// Decode only the exact complete-entry shape this architecture writes.
  /// Unknown word-three state, reserved GLX or guest-depth encodings and
  /// malformed interrupt ownership are integrity evidence, not a binding.
  @_semantics("tarwin.context.any")
  public init?(
    word0: UInt64,
    word1: UInt64,
    word2: UInt64,
    word3: UInt64,
    maximumInterruptIndexBits: UInt8 = 9
  ) {
    guard word3 == 0 else { return nil }
    let low = (word0 >> 58) & 7
    let middle = (word1 >> 16) & 0xffff
    let high = (word1 >> 43) & 0x1f_ffff
    let contextRoot = low << 12 | middle << 15 | high << 31
    let levels = UInt8((word0 >> 56) & 3)
    let depthBits = (word2 >> 54) & 3
    let depth: X64AmdViGuestPagingDepth
    switch depthBits {
    case 0: depth = .fourLevel
    case 1: depth = .fiveLevel
    default: return nil
    }
    guard let binding = X64AmdViSharedDeviceBinding(
      domain: UInt16(truncatingIfNeeded: word1),
      contextTableRoot: contextRoot,
      addressTranslationCache: word1 & (UInt64(1) << 32) != 0,
      pasidTableLevels: levels,
      guestPagingDepth: depth),
      binding.translation == word0,
      binding.control == word1,
      let entry = Self(
        binding: binding,
        interruptControl: word2 & ~(UInt64(3) << 54),
        maximumInterruptIndexBits: maximumInterruptIndexBits),
      entry.word2 == word2
    else { return nil }
    self = entry
  }
}

/// Decode the exact shared binding shape written by
/// `X64AmdViSharedDeviceBinding`. Reserved or inconsistent fragments are not
/// ownership evidence and therefore do not match.
@_semantics("tarwin.context.any")
public func x64AmdViSharedDeviceBindingMatches(
  translation: UInt64,
  control: UInt64,
  domain: UInt16,
  contextTableRoot: UInt64,
  addressTranslationCache: Bool,
  pasidTableLevels: UInt8,
  guestPagingDepth: X64AmdViGuestPagingDepth
) -> Bool {
  guard let expected = X64AmdViSharedDeviceBinding(
    domain: domain, contextTableRoot: contextTableRoot,
    addressTranslationCache: addressTranslationCache,
    pasidTableLevels: pasidTableLevels, guestPagingDepth: guestPagingDepth)
  else { return false }
  return translation == expected.translation && control == expected.control
}

/// Slot indexes of one 39-bit host I/O virtual address in Tarwin's
/// three-level AMD-Vi host table. Keeping the bit decomposition in one place
/// prevents a walker from using processor four-level indexes on an AMD host
/// table whose root is level three.
public struct X64AmdViHostAddressSlots: Equatable, Sendable {
  public let level3: UInt16
  public let level2: UInt16
  public let level1: UInt16

  @_semantics("tarwin.context.any")
  public init?(iova: UInt64) {
    guard iova != 0, iova & 4095 == 0, iova < (UInt64(1) << 39) else { return nil }
    level3 = UInt16((iova >> 30) & 511)
    level2 = UInt16((iova >> 21) & 511)
    level1 = UInt16((iova >> 12) & 511)
  }

  /// Recompose the canonical page-base address of these slots.
  @_semantics("tarwin.context.any")
  public var iova: UInt64 {
    UInt64(level3) << 30 | UInt64(level2) << 21 | UInt64(level1) << 12
  }
}

/// Decode the exact host binding shape written by
/// `X64AmdViHostDeviceBinding`. A bit-for-bit match is required because
/// undefined device-table bits are not ownership evidence Tarwin may ignore.
@_semantics("tarwin.context.any")
public func x64AmdViHostDeviceBindingMatches(
  translation: UInt64, control: UInt64, domain: UInt16, root: UInt64,
  addressTranslationCache: Bool
) -> Bool {
  guard let expected = X64AmdViHostDeviceBinding(
    domain: domain, root: root, addressTranslationCache: addressTranslationCache)
  else { return false }
  return translation == expected.translation && control == expected.control
}

/// AMD-Vi device-table interrupt-control word for a device with no attached
/// interrupt table. Fixed and arbitrated requests are aborted, and INIT,
/// external, NMI and LINT requests are not passed. This is the only safe cold
/// state because a missing interrupt table must never become direct delivery.
public enum X64AmdViInterruptControl {
  public static let blocked: UInt64 = 1

  /// Encode the interrupt-table binding of one device. `indexBits` is the
  /// architectural table-size field; 2^indexBits entries exist. Legacy units
  /// admit at most field value nine (512 entries). Units whose EFR2 evidence
  /// selects the 2K form and whose control image selects that mode may pass
  /// eleven; reserved intermediate machine evidence is never widened by this
  /// serializer.
  @_semantics("tarwin.context.any")
  public static func tableBinding(
    table: UInt64,
    indexBits: UInt8,
    maximumIndexBits: UInt8 = 9
  ) -> UInt64? {
    guard maximumIndexBits == 9 || maximumIndexBits == 11,
      indexBits <= maximumIndexBits,
      x64AmdViStructureAddressValid(table, bytes: UInt64(16) << indexBits)
    else { return nil }
    return 1 | UInt64(indexBits) << 1 | table | 2 << 60
  }

  /// Decode the exact table-binding shape admitted by one machine geometry.
  /// Any extra bit is malformed evidence because it may alter delivery
  /// semantics; omitting EFR2's 2K evidence keeps the legacy 512-entry cap.
  @_semantics("tarwin.context.any")
  public static func decodeTableBinding(
    _ raw: UInt64,
    maximumIndexBits: UInt8 = 9
  ) -> (table: UInt64, indexBits: UInt8)? {
    let indexBits = UInt8((raw >> 1) & 0xf)
    let table = raw & X64AmdViHostPageTableEntry.addressMask
    guard let expected = tableBinding(
      table: table, indexBits: indexBits, maximumIndexBits: maximumIndexBits), expected == raw
    else { return nil }
    return (table, indexBits)
  }
}

/// One x2APIC target of an AMD-Vi interrupt-remapping entry. AMD uses a
/// fixed physical destination and no redirection in this Tarwin form; trigger
/// remains the sender's property.
public struct X64AmdViInterruptTarget: Equatable, Sendable {
  public let vector: UInt8
  public let destination: UInt32

  @_semantics("tarwin.context.any")
  public init?(vector: UInt8, destination: UInt32) {
    guard X64DeviceVectorSpace.validDeviceVector(vector) else { return nil }
    self.vector = vector
    self.destination = destination
  }

  @_semantics("tarwin.context.any")
  public var low: UInt64 { 1 | UInt64(destination & 0xff_ffff) << 8 }
  @_semantics("tarwin.context.any")
  public var high: UInt64 { UInt64(vector) | UInt64(destination >> 24) << 56 }

  /// Decode exactly the valid/fixed/physical/non-guest encoding written by
  /// this architecture. No other control shape is accepted as a target.
  @_semantics("tarwin.context.any")
  public init?(low: UInt64, high: UInt64) {
    guard low & ~(UInt64(0xff_ffff) << 8) == 1,
      high & 0x00ff_ffff_ffff_ff00 == 0
    else { return nil }
    self.init(
      vector: UInt8(truncatingIfNeeded: high),
      destination: UInt32((low >> 8) & 0xff_ffff) | UInt32(high >> 56) << 24)
  }
}

/// The message a device writes to raise position `index` of its AMD-Vi
/// interrupt table. Positions are table indexes, not vectors or processor
/// destinations. MSI multi-message runs must be aligned because the device
/// replaces low data bits with its message number.
public struct X64AmdViInterruptMessage: Equatable, Sendable {
  public let address: UInt64
  public let data: UInt32

  /// In legacy mode positions use at most the nine low data bits. In the
  /// architectural 2K mode the message address carries the destination-mode
  /// bit even though the remapping entry owns the actual destination mode,
  /// and positions may use eleven data bits. `largeTableMode` must therefore
  /// come from intersected EFR2 plus control evidence, not merely from the
  /// size of one table allocation.
  @_semantics("tarwin.context.any")
  public init?(
    index: UInt32,
    messageCount: UInt32 = 1,
    tableEntries: UInt32,
    largeTableMode: Bool = false
  ) {
    let maximumEntries = largeTableMode ? UInt32(2048) : UInt32(512)
    guard tableEntries != 0, tableEntries <= maximumEntries,
      tableEntries & (tableEntries - 1) == 0,
      messageCount != 0, messageCount <= 32,
      messageCount & (messageCount - 1) == 0,
      index < tableEntries,
      index & (messageCount - 1) == 0,
      messageCount <= tableEntries - index
    else { return nil }
    address = largeTableMode ? 0xfee0_0004 : 0xfee0_0000
    data = index
  }
}

/// Serialize one AMD-Vi interrupt-remapping entry into caller-owned memory.
/// Production replacement of a live entry must use `x64AtomicStore16`, the
/// architecture's single sixteen-byte atomic store; this helper is for
/// initially vacant table memory or for composition code whose memory
/// primitive performs that exact store externally. `maximumEntries` is
/// machine evidence, not allocation size: pass 2,048 only for intersected
/// EFR2/control 2K geometry.
// Invariant: Guards prove `index < capacity`, a non-nil base and sixteen
// bytes at `index * 16`; both aligned little-endian words are stored inside
// them. Ownership and atomicity of a live replacement remain the caller's
// memory-primitive contract.
@_semantics("tarwin.context.any")
public func x64WriteAmdViInterruptEntry(
  into table: UnsafeMutableRawBufferPointer,
  target: X64AmdViInterruptTarget,
  index: UInt32,
  capacity: UInt32,
  maximumEntries: UInt32 = 512
) -> Bool {
  guard maximumEntries == 512 || maximumEntries == 2048,
    index < capacity, capacity != 0, capacity <= maximumEntries,
    let base = table.baseAddress
  else { return false }
  let byteOffset = UInt64(index) * 16
  guard byteOffset <= UInt64(Int.max), table.count >= Int(byteOffset) + 16 else { return false }
  unsafe base.storeBytes(of: target.low.littleEndian, toByteOffset: Int(byteOffset), as: UInt64.self)
  unsafe base.storeBytes(of: target.high.littleEndian, toByteOffset: Int(byteOffset) + 8, as: UInt64.self)
  return true
}

/// What one AMD-Vi host translation leaf cell holds when read through a
/// validated walk. `detached` is quarantined storage, never a vacant mapping.
public enum X64AmdViHostLeafState: Equatable, Sendable {
  case vacant
  case live(frame: UInt64, deviceRead: Bool, deviceWrite: Bool)
  case detached(frame: UInt64)
  case damaged
}

@safe
private struct AmdViHostRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let totalPages: Int
  private(set) var usedPages: Int

  // Invariant: The guard proved a non-nil 8-byte-aligned base and a whole
  // number of 4 KiB pages, so binding the bytes to `UInt64` and zeroing them
  // stays inside the backing. The caller of this `@unsafe` initializer
  // vouches the arena is pinned, physically contiguous, exclusively owned for
  // the domain's lifetime and starts at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      x64AmdViStructureAddressValid(physical, bytes: UInt64(backing.count))
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    physicalRoot = physical
    totalPages = backing.count / 4096
    usedPages = 1
  }

  /// Decode only the exact link shape this builder writes and translate its
  /// physical target into the arena-local page index. Links never point at
  /// the root or sideways into already consumed table memory, because those
  /// shapes can create cycles or aliasing ownership.
  // Invariant: A successful result is below `usedPages`, hence below
  // `words.count / 512`.
  @_semantics("tarwin.context.any")
  private func childIndex(_ descriptor: UInt64, linkLevel: UInt8) -> UInt64? {
    guard linkLevel == 3 || linkLevel == 2 else { return nil }
    let nextLevel = linkLevel - 1
    let entry = X64AmdViHostPageTableEntry(rawValue: descriptor)
    guard entry.validLink(nextLevel: nextLevel), entry.address >= physicalRoot + 4096
    else { return nil }
    let child = (entry.address - physicalRoot) >> 12
    guard child < UInt64(usedPages) else { return nil }
    return child
  }

  @_semantics("tarwin.context.any")
  private static func cell(table: UInt64, index: UInt16) -> Int {
    Int(table) * 512 + Int(index)
  }

  /// Count the table pages an insertion needs and validate every existing
  /// link before mutation. AMD-Vi host links are not implied by a present bit
  /// alone: the complete read/write/next-level shape must match this
  /// builder's exact ownership form.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`; slot indexes are below 512, so reads stay inside `words`.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(slots: X64AmdViHostAddressSlots) -> Int? {
    var table: UInt64 = 0
    let rootCell = Self.cell(table: table, index: slots.level3)
    let rootLink = unsafe words[rootCell]
    if rootLink == 0 { return 2 }
    guard let level2 = childIndex(rootLink, linkLevel: 3), level2 > table else { return nil }
    table = level2
    let middleCell = Self.cell(table: table, index: slots.level2)
    let middleLink = unsafe words[middleCell]
    if middleLink == 0 { return 1 }
    guard let level1 = childIndex(middleLink, linkLevel: 2), level1 > table else { return nil }
    table = level1
    let leafCell = Self.cell(table: table, index: slots.level1)
    return unsafe words[leafCell] == 0 ? 0 : nil
  }

  /// Insert one prevalidated leaf. Failure before the first write is
  /// complete; after preflight there is no expected failure path because the
  /// arena shape and capacity have already been proved.
  // Invariant: `table` is 0, a validated child below `usedPages`, or the bump
  // frontier page whose existence the capacity guard proved; every computed
  // cell is inside `words`.
  @_semantics("tarwin.context.any")
  mutating func insert(slots: X64AmdViHostAddressSlots, leaf: UInt64) -> Bool {
    guard let missingTables = missingTablesForInsert(slots: slots),
      unsafe missingTables <= words.count / 512 - usedPages
    else { return false }
    var table: UInt64 = 0
    let firstCell = Self.cell(table: table, index: slots.level3)
    if unsafe words[firstCell] == 0 {
      table = UInt64(usedPages)
      usedPages += 1
      let target = physicalRoot + table * 4096
      guard let link = X64AmdViHostPageTableEntry.link(to: target, nextLevel: 2) else {
        return false
      }
      unsafe words[firstCell] = link.rawValue
    } else {
      guard let child = childIndex(unsafe words[firstCell], linkLevel: 3), child > table else {
        return false
      }
      table = child
    }

    let secondCell = Self.cell(table: table, index: slots.level2)
    if unsafe words[secondCell] == 0 {
      let child = UInt64(usedPages)
      usedPages += 1
      let target = physicalRoot + child * 4096
      guard let link = X64AmdViHostPageTableEntry.link(to: target, nextLevel: 1) else {
        return false
      }
      unsafe words[secondCell] = link.rawValue
      table = child
    } else {
      guard let child = childIndex(unsafe words[secondCell], linkLevel: 2), child > table else {
        return false
      }
      table = child
    }

    let leafCell = Self.cell(table: table, index: slots.level1)
    guard unsafe words[leafCell] == 0 else { return false }
    unsafe words[leafCell] = leaf
    return true
  }

  /// Walk to one leaf cell. Nil is structural damage; `-1` is a vacant path.
  // Invariant: `table` is 0 or a `childIndex` result below `usedPages`; slot
  // indexes are below 512, so reads stay inside `words`.
  @_semantics("tarwin.context.any")
  func leafCell(slots: X64AmdViHostAddressSlots) -> Int? {
    var table: UInt64 = 0
    let first = unsafe words[Self.cell(table: table, index: slots.level3)]
    if first == 0 { return -1 }
    guard let level2 = childIndex(first, linkLevel: 3), level2 > table else { return nil }
    table = level2
    let second = unsafe words[Self.cell(table: table, index: slots.level2)]
    if second == 0 { return -1 }
    guard let level1 = childIndex(second, linkLevel: 2), level1 > table else { return nil }
    table = level1
    return Self.cell(table: table, index: slots.level1)
  }

  // Invariant: A non-negative `leafCell` result addresses one UInt64 inside
  // `words`; the method reads exactly that cell.
  @_semantics("tarwin.context.any")
  func leafState(slots: X64AmdViHostAddressSlots) -> X64AmdViHostLeafState? {
    guard let cell = leafCell(slots: slots) else { return nil }
    if cell < 0 { return .vacant }
    let raw = unsafe words[cell]
    if raw == 0 { return .vacant }
    let entry = X64AmdViHostPageTableEntry(rawValue: raw)
    if entry.isPresent {
      guard entry.validLeaf() else { return .damaged }
      return .live(
        frame: entry.address, deviceRead: entry.permitsDeviceRead,
        deviceWrite: entry.permitsDeviceWrite)
    }
    guard raw == entry.address, entry.address != 0,
      x64AmdViStructureAddressValid(entry.address, bytes: 4096)
    else { return .damaged }
    return .detached(frame: entry.address)
  }

  // Invariant: A non-negative `leafCell` result addresses exactly one UInt64
  // inside `words`; detach writes only that cell.
  @_semantics("tarwin.context.any")
  mutating func detach(slots: X64AmdViHostAddressSlots) -> UInt64? {
    guard let cell = leafCell(slots: slots), cell >= 0 else { return nil }
    guard case .some(.live(let frame, _, _)) = leafState(slots: slots),
      let detached = X64AmdViHostPageTableEntry.detached(frame: frame)
    else { return nil }
    unsafe words[cell] = detached.rawValue
    return frame
  }

  // Invariant: A non-negative `leafCell` result addresses exactly one UInt64
  // inside `words`; clearing writes only that cell.
  @_semantics("tarwin.context.any")
  mutating func clearDetached(slots: X64AmdViHostAddressSlots, frame: UInt64) -> Bool? {
    guard let cell = leafCell(slots: slots), cell >= 0,
      let detached = X64AmdViHostPageTableEntry.detached(frame: frame),
      unsafe words[cell] == detached.rawValue
    else { return nil }
    unsafe words[cell] = 0
    return true
  }
}

/// One AMD-Vi host I/O translation root in caller-owned physically
/// contiguous pinned memory. The architecture form is deliberately narrow:
/// a 39-bit aperture, three levels and 4 KiB leaves. Larger device pages and
/// other root depths are separate architectural encodings, not silent growth
/// of this object.
public struct X64AmdViHostTranslation: ~Copyable {
  private var root: AmdViHostRoot

  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  // Invariant: Passes the caller's arena to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the arena is pinned, physically contiguous, exclusively owned for
  // the domain's lifetime and starts at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64) {
    guard let root = unsafe AmdViHostRoot(backing: backing, physical: physical) else { return nil }
    self.root = root
  }

  /// Install one device leaf. The memory owner supplies a pinned authorized
  /// frame; insertion never widens, overwrites or repurposes an occupied,
  /// detached or malformed cell, and never makes the translation arena itself
  /// device reachable.
  @_semantics("tarwin.context.any")
  public mutating func insert(
    iova: UInt64, frame: UInt64, deviceRead: Bool, deviceWrite: Bool
  ) -> Bool {
    guard let slots = X64AmdViHostAddressSlots(iova: iova),
      let leaf = X64AmdViHostPageTableEntry.leaf(
        frame: frame, deviceRead: deviceRead, deviceWrite: deviceWrite),
      frame < root.physicalRoot
        || frame >= root.physicalRoot + UInt64(root.totalPages) * 4096
    else { return false }
    return root.insert(slots: slots, leaf: leaf.rawValue)
  }

  /// Read one leaf through the complete validated walk. Structural damage is
  /// distinct from vacancy because composition must not reuse memory whose
  /// ownership shape it no longer understands.
  @_semantics("tarwin.context.any")
  public func leafState(iova: UInt64) -> X64AmdViHostLeafState? {
    guard let slots = X64AmdViHostAddressSlots(iova: iova) else { return nil }
    return root.leafState(slots: slots)
  }

  /// Detach one live leaf into its nonzero not-present quarantine image and
  /// answer the exact frame whose translations must be invalidated. The frame
  /// remains unreusable until the caller completes device-table, domain and
  /// device-cache invalidation according to the binding's ownership chain.
  @_semantics("tarwin.context.any")
  public mutating func detach(iova: UInt64) -> UInt64? {
    guard let slots = X64AmdViHostAddressSlots(iova: iova) else { return nil }
    return root.detach(slots: slots)
  }

  /// Clear a detached frame only after the caller's invalidation evidence is
  /// complete. The exact frame answer from `detach` must be supplied; this
  /// prevents a retry or a wrong-frame teardown from opening a different IOVA.
  @_semantics("tarwin.context.any")
  public mutating func clearDetached(iova: UInt64, frame: UInt64) -> Bool? {
    guard let slots = X64AmdViHostAddressSlots(iova: iova) else { return nil }
    return root.clearDetached(slots: slots, frame: frame)
  }
}
