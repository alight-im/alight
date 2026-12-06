/// Intel VT-d root and context entries, the legacy device-context mechanism
/// that binds one PCI requester to a second-level translation root.
///
/// These values are exact architectural serializers and validators. They do
/// not activate a unit, walk ACPI DMAR scope tables, allocate domains or stop
/// DMA requesters. In particular the publish/retire ordering of an entry with
/// respect to its unit's context-cache and IOTLB invalidations is composition
/// work; the encodings here are the fixed machine objects that composition
/// publishes. Scalable-mode PASID entries are deliberately outside this legacy
/// profile.
///
/// A context table has exactly 256 entries, one for each device/function
/// number on the bus whose root entry names it. Root and context tables are
/// 4 KiB-aligned caller-owned pinned memory. The write helpers serialize one
/// complete entry image; they do not perform the present-bit publication
/// ordering described by VT-d because that ordering also involves write-buffer
/// and invalidation completion evidence outside memory representation alone.

/// A PCI source identifier in VT-d's architectural bus/device/function form.
/// The source is carried by context-cache invalidations and interrupt-remap
/// source validation as well as by device scope evidence.
public struct X64VtdSourceID: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt16

  /// Every sixteen-bit value is a representable source identifier. Parsing
  /// cannot fail; policy that restricts the bus topology belongs to firmware
  /// evidence composition.
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// Compose a source identifier. Device numbers above 31 and function
  /// numbers above seven are architecturally unrepresentable.
  @_semantics("tarwin.context.any")
  public init?(bus: UInt8, device: UInt8, function: UInt8) {
    guard device < 32, function < 8 else { return nil }
    rawValue = UInt16(bus) << 8 | UInt16(device) << 3 | UInt16(function)
  }

  @_semantics("tarwin.context.any")
  public var bus: UInt8 { UInt8(rawValue >> 8) }

  @_semantics("tarwin.context.any")
  public var device: UInt8 { UInt8((rawValue >> 3) & 31) }

  @_semantics("tarwin.context.any")
  public var function: UInt8 { UInt8(rawValue & 7) }

  /// The entry index in the context table of this source's bus.
  @_semantics("tarwin.context.any")
  public var contextIndex: UInt8 { UInt8(rawValue & 0xff) }
}

/// The translation type of a legacy VT-d context entry. Tarwin's ordinary
/// device isolation uses `multiLevel`; the other architectural forms are
/// represented so a machine image can be decoded exactly, not as permission
/// for composition to weaken isolation.
public enum X64VtdContextTranslationType: UInt64, Equatable, Sendable {
  /// The address-space root is a second-level translation table root.
  case multiLevel = 0
  /// Device-IOTLB translation form of the legacy architecture.
  case deviceIOTLB = 1
  /// Device addresses pass through without second-level translation.
  case passThrough = 2
}

/// Adjusted guest-address-width encoding of a legacy context entry.
public enum X64VtdContextAddressWidth: UInt8, Equatable, Sendable {
  case thirtyBit = 0
  case thirtyNineBit = 1
  case fortyEightBit = 2
  case fiftySevenBit = 3
  case sixtyFourBit = 4

  /// Number of radix levels the encoding selects.
  @_semantics("tarwin.context.any")
  public var levels: UInt8 { rawValue + 2 }

  /// Width of the guest-address aperture in bits.
  @_semantics("tarwin.context.any")
  public var addressBits: UInt8 {
    switch self {
    case .thirtyBit: return 30
    case .thirtyNineBit: return 39
    case .fortyEightBit: return 48
    case .fiftySevenBit: return 57
    case .sixtyFourBit: return 64
    }
  }

  /// The encoding of the narrowest architectural aperture containing
  /// `bits`. Nil when the width is not representable or exceeds 64 bits.
  @_semantics("tarwin.context.any")
  public init?(containing bits: UInt8) {
    switch bits {
    case 0...30: self = .thirtyBit
    case 31...39: self = .thirtyNineBit
    case 40...48: self = .fortyEightBit
    case 49...57: self = .fiftySevenBit
    case 58...64: self = .sixtyFourBit
    default: return nil
    }
  }
}

/// One legacy VT-d root-table entry. A zero entry is architecturally absent;
/// a present entry names one pinned 4 KiB context table. Bits one through
/// eleven and the entire upper qword are reserved and are never silently
/// dropped when decoding.
public enum X64VtdRootEntry: Equatable, Sendable {
  case absent
  case present(contextTablePhysical: UInt64)

  /// Compose a present root-table entry. The complete context-table page and
  /// its final byte must lie inside the unit's host-address-width evidence.
  @_semantics("tarwin.context.any")
  public static func present(
    contextTablePhysical: UInt64, hostAddressBits: UInt8
  ) -> Self? {
    guard x64VtdTablePageValid(contextTablePhysical, hostAddressBits: hostAddressBits)
    else { return nil }
    return .present(contextTablePhysical: contextTablePhysical)
  }

  /// Decode one architectural entry as Tarwin machine evidence. An absent
  /// entry must be exactly zero in both qwords; a present entry must have no
  /// reserved bits and must satisfy the same physical-width proof as a newly
  /// composed entry. Any other shape is malformed rather than a tolerated
  /// hardware or firmware variation.
  @_semantics("tarwin.context.any")
  public init?(low: UInt64, high: UInt64, hostAddressBits: UInt8) {
    if low == 0, high == 0 {
      self = .absent
      return
    }
    guard high == 0, low & 1 != 0, low & 0xffe == 0 else { return nil }
    let physical = low & ~UInt64(0xfff)
    guard Self.present(contextTablePhysical: physical, hostAddressBits: hostAddressBits) != nil
    else { return nil }
    self = .present(contextTablePhysical: physical)
  }

  @_semantics("tarwin.context.any")
  public var low: UInt64 {
    switch self {
    case .absent: return 0
    case .present(let physical): return physical | 1
    }
  }

  @_semantics("tarwin.context.any")
  public var high: UInt64 { 0 }

  @_semantics("tarwin.context.any")
  public var isPresent: Bool {
    switch self {
    case .absent: return false
    case .present: return true
    }
  }
}

/// Validate the physical page of one root or context table. The architectural
/// pointer field starts at bit twelve; zero is not a valid table because it
/// would make even a present encoding indistinguishable at its low bits from
/// absent machine state, and the whole pinned page must fit host evidence.
@_semantics("tarwin.context.any")
public func x64VtdTablePageValid(_ physical: UInt64, hostAddressBits: UInt8) -> Bool {
  guard (32...52).contains(hostAddressBits), physical != 0, physical & 4095 == 0
  else { return false }
  let limit = UInt64(1) << UInt64(hostAddressBits)
  return physical < limit && 4095 <= limit - 1 - physical
}

/// One legacy VT-d context-table entry. `absent` is exactly both qwords zero.
/// A present entry has Present in low bit zero, fault-processing-disable in
/// bit one, translation type in bits two and three, the second-level root in
/// the low qword's page field, address width in high bits zero through two,
/// and domain identifier in high bits eight through 23. Architecture software
/// available bits and every reserved bit are zero in Tarwin's exact profile.
public enum X64VtdContextEntry: Equatable, Sendable {
  case absent
  case present(
    translationRootPhysical: UInt64,
    translationType: X64VtdContextTranslationType,
    addressWidth: X64VtdContextAddressWidth,
    domainID: UInt16,
    faultProcessingDisabled: Bool
  )

  /// Compose a present context entry for one isolation domain. A nonzero
  /// domain is required even though the encoding admits zero: the zero domain
  /// is the legacy no-domain sentinel of firmware-owned pass-through state,
  /// never a Tarwin isolation domain. The translation root is one pinned
  /// architectural page inside host-address-width evidence; ownership of every
  /// table beneath it belongs to the root builder.
  @_semantics("tarwin.context.any")
  public static func present(
    translationRootPhysical: UInt64,
    translationType: X64VtdContextTranslationType,
    addressWidth: X64VtdContextAddressWidth,
    domainID: UInt16,
    maxDomainID: UInt16,
    faultProcessingDisabled: Bool = false,
    hostAddressBits: UInt8
  ) -> Self? {
    guard domainID != 0, domainID <= maxDomainID,
      x64VtdTablePageValid(translationRootPhysical, hostAddressBits: hostAddressBits)
    else { return nil }
    return .present(
      translationRootPhysical: translationRootPhysical,
      translationType: translationType,
      addressWidth: addressWidth,
      domainID: domainID,
      faultProcessingDisabled: faultProcessingDisabled)
  }

  /// Compose the context entry for a root built by `VtdTranslation`. That
  /// builder's unpublished table form is the architectural four-level walk,
  /// so the context width is always the 48-bit encoding even when the
  /// exposed aperture is narrower. The caller still proves the domain width
  /// and host physical width of its unit.
  @_semantics("tarwin.context.any")
  public static func fourLevelTranslation(
    _ root: borrowing VtdFinishedRoot,
    domainID: UInt16,
    maxDomainID: UInt16,
    faultProcessingDisabled: Bool = false,
    hostAddressBits: UInt8
  ) -> Self? {
    present(
      translationRootPhysical: root.physical,
      translationType: .multiLevel,
      addressWidth: .fortyEightBit,
      domainID: domainID,
      maxDomainID: maxDomainID,
      faultProcessingDisabled: faultProcessingDisabled,
      hostAddressBits: hostAddressBits)
  }

  /// Decode one architectural entry as Tarwin machine evidence. Reserved and
  /// software-available bits are part of the proof: nonzero bits make the
  /// image malformed rather than an entry whose meaning composition guesses.
  @_semantics("tarwin.context.any")
  public init?(
    low: UInt64, high: UInt64, maxDomainID: UInt16, hostAddressBits: UInt8
  ) {
    if low == 0, high == 0 {
      self = .absent
      return
    }
    guard low & 1 != 0, low & 0xff0 == 0,
      let type = X64VtdContextTranslationType(rawValue: (low >> 2) & 3)
    else { return nil }
    let physical = low & ~UInt64(0xfff)
    guard x64VtdTablePageValid(physical, hostAddressBits: hostAddressBits),
      let width = X64VtdContextAddressWidth(rawValue: UInt8(high & 7)),
      high & ~(UInt64(0xffff) << 8 | 7) == 0
    else { return nil }
    let domain = UInt16((high >> 8) & 0xffff)
    guard domain != 0, domain <= maxDomainID else { return nil }
    self = .present(
      translationRootPhysical: physical,
      translationType: type,
      addressWidth: width,
      domainID: domain,
      faultProcessingDisabled: low & 2 != 0)
  }

  @_semantics("tarwin.context.any")
  public var low: UInt64 {
    switch self {
    case .absent:
      return 0
    case .present(let physical, let type, _, _, let faultProcessingDisabled):
      return physical | 1
        | (faultProcessingDisabled ? UInt64(2) : 0)
        | type.rawValue << 2
    }
  }

  @_semantics("tarwin.context.any")
  public var high: UInt64 {
    switch self {
    case .absent:
      return 0
    case .present(_, _, let width, let domainID, _):
      return UInt64(width.rawValue) | UInt64(domainID) << 8
    }
  }

  @_semantics("tarwin.context.any")
  public var isPresent: Bool {
    switch self {
    case .absent: return false
    case .present: return true
    }
  }

  /// The complete serialized image with the architectural present bit
  /// clear. VT-d publication writes this image before the final present-bit
  /// store; it is qword representation rather than an `X64VtdContextEntry`
  /// case because the entry type distinguishes only architecturally absent
  /// zero from a validated present machine object. Composition still owns the
  /// memory-ordering and invalidation evidence that makes the transition safe.
  @_semantics("tarwin.context.any")
  public var inactivePublicationQwords: (low: UInt64, high: UInt64) {
    (low & ~UInt64(1), high)
  }
}

/// Serialize one 16-byte root entry at `bus` in a caller-owned root table.
/// The helper writes both qwords little-endian and touches no other entry.
/// It deliberately accepts absent and present forms so a cold table can be
/// constructed or an already quiesced entry retired exactly.
// Invariant: The table has at least 4 KiB and therefore all 256 entries;
// `bus` is a `UInt8`, so `Int(bus) * 16 + 16` is inside the table. The
// caller owns the table and serializes unit access.
@_semantics("tarwin.context.any")
public func x64WriteVtdRootEntry(
  into table: UnsafeMutableRawBufferPointer,
  entry: X64VtdRootEntry,
  bus: UInt8
) -> Bool {
  guard table.count >= 4096, let base = table.baseAddress else { return false }
  let offset = Int(bus) * 16
  unsafe base.storeBytes(of: entry.low.littleEndian, toByteOffset: offset, as: UInt64.self)
  unsafe base.storeBytes(of: entry.high.littleEndian, toByteOffset: offset + 8, as: UInt64.self)
  return true
}

/// Serialize one 16-byte context entry at `source.contextIndex` in the
/// context table of that source's bus. The helper writes the complete qword
/// pair only; publication ordering, write-buffer draining and invalidation
/// completion are composition work. The caller owns the pinned table and
/// serializes every writer and the remapping unit's access to it.
// Invariant: The table has at least 4 KiB and therefore all 256 entries;
// `contextIndex` is a `UInt8`, so the entry's 16 bytes are inside the table.
@_semantics("tarwin.context.any")
public func x64WriteVtdContextEntry(
  into table: UnsafeMutableRawBufferPointer,
  entry: X64VtdContextEntry,
  source: X64VtdSourceID
) -> Bool {
  guard table.count >= 4096, let base = table.baseAddress else { return false }
  let offset = Int(source.contextIndex) * 16
  unsafe base.storeBytes(of: entry.low.littleEndian, toByteOffset: offset, as: UInt64.self)
  unsafe base.storeBytes(of: entry.high.littleEndian, toByteOffset: offset + 8, as: UInt64.self)
  return true
}

/// Read back one serialized root entry through the same exact architectural
/// validation used for firmware or write-readback evidence. Nil means the
/// memory image is malformed, never merely absent.
// Invariant: The table has at least 4 KiB and therefore all 256 entries;
// `bus` is a `UInt8`, so both qword loads are inside the table.
@_semantics("tarwin.context.any")
public func x64ReadVtdRootEntry(
  from table: UnsafeRawBufferPointer,
  bus: UInt8,
  hostAddressBits: UInt8
) -> X64VtdRootEntry? {
  guard table.count >= 4096, let base = table.baseAddress else { return nil }
  let offset = Int(bus) * 16
  let low = unsafe base.load(fromByteOffset: offset, as: UInt64.self)
  let high = unsafe base.load(fromByteOffset: offset + 8, as: UInt64.self)
  return X64VtdRootEntry(
    low: UInt64(littleEndian: low), high: UInt64(littleEndian: high),
    hostAddressBits: hostAddressBits)
}

/// Read back one serialized context entry as validated Tarwin evidence. Nil
/// means malformed memory or width/domain evidence that does not admit it.
// Invariant: The table has at least 4 KiB and therefore all 256 entries;
// `contextIndex` is a `UInt8`, so both qword loads are inside the table.
@_semantics("tarwin.context.any")
public func x64ReadVtdContextEntry(
  from table: UnsafeRawBufferPointer,
  source: X64VtdSourceID,
  maxDomainID: UInt16,
  hostAddressBits: UInt8
) -> X64VtdContextEntry? {
  guard table.count >= 4096, let base = table.baseAddress else { return nil }
  let offset = Int(source.contextIndex) * 16
  let low = unsafe base.load(fromByteOffset: offset, as: UInt64.self)
  let high = unsafe base.load(fromByteOffset: offset + 8, as: UInt64.self)
  return X64VtdContextEntry(
    low: UInt64(littleEndian: low), high: UInt64(littleEndian: high),
    maxDomainID: maxDomainID, hostAddressBits: hostAddressBits)
}
