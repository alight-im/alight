/// Svrsw60t59b extended software metadata in Sv48/Sv57 and x4 page-table
/// entries.
///
/// Without the extension bits 60:59 of a PTE are nonzero-reserved: a walker
/// that reaches them in a first-stage entry raises a page fault, and in a
/// G-stage entry raises a guest-page fault. With Svrsw60t59b the same two
/// bits are reserved for supervisor software and ignored by hardware in both
/// first-stage and (because Tarwin mandates H) G-stage PTEs. They are not
/// additional permission, cache, NAPOT or frame bits and never participate in
/// translation identity.
///
/// This file owns only the architectural encoding. The meaning of the four
/// metadata values is a composition ownership contract: memory management,
/// migration, guest-memory accounting and debugging must not independently
/// reinterpret bits another owner published. Tarwin's builders additionally
/// keep branch entries free of this metadata, so all live uses are leaf-local
/// and can be removed with the leaf that owns them.
public enum RvExtendedPTEMetadataEncoding {
  /// PTE bits 60:59. Bit zero of `RvExtendedPTEMetadata` is PTE bit 59 and
  /// bit one is PTE bit 60.
  public static let mask: UInt64 = 0x1800_0000_0000_0000

  /// Bits 58:54 remain reserved by the architecture whether or not the
  /// extension exists. No Tarwin encoding may use them.
  public static let reservedMask: UInt64 = 0x07c0_0000_0000_0000

  /// The low architectural software bits 9:8. They are always software
  /// bits in the base PTE format; bit eight is already used by Tarwin's
  /// dirty-tracking ownership, so this mask is evidence for conflict
  /// analysis rather than a free allocation pool.
  public static let lowSoftwareMask: UInt64 = 0x300

  /// Decode the raw two-bit field without judging whether the machine has
  /// Svrsw60t59b. The result is zero through three exactly.
  @_semantics("tarwin.context.any")
  public static func encodedBits(in entry: UInt64) -> UInt8 {
    UInt8((entry & mask) >> 59)
  }

  /// Whether all high bits around the extended software field are legal in
  /// the feature state. Bits 58:54 are always reserved zero. Bits 60:59 must
  /// be zero when the machine does not implement Svrsw60t59b and are valid
  /// software metadata when it does.
  @_semantics("tarwin.context.any")
  public static func highBitsValid(_ entry: UInt64, extendedSoftwareBits: Bool) -> Bool {
    entry & reservedMask == 0 && (extendedSoftwareBits || entry & mask == 0)
  }
}

/// One exact two-bit software metadata value carried in PTE bits 60:59.
/// Raw bit zero maps to PTE bit 59 and raw bit one to PTE bit 60. Values are
/// deliberately small and fixed width: no scan, allocation or variable-size
/// serialization is needed on a translation path.
public struct RvExtendedPTEMetadata: Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt8) {
    guard rawValue < 4 else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  private init(validated rawValue: UInt8) { self.rawValue = rawValue }

  /// The empty metadata value. This is also the only legal value on a hart
  /// whose machine-wide feature set lacks Svrsw60t59b.
  public static let clear = RvExtendedPTEMetadata(validated: 0)

  /// The architectural contribution of this value to a PTE.
  @_semantics("tarwin.context.any")
  public var bits: UInt64 { UInt64(rawValue) << 59 }
}

/// Decode metadata from an entry in one exact feature state. nil means the
/// input cannot be a legal PTE under that state: nonzero bits 60:59 without
/// machine-wide Svrsw60t59b, or any nonzero bit in the always-reserved
/// 58:54 field. A zero metadata value is returned when the extension is
/// absent because zero is the architecturally required encoding there.
@_semantics("tarwin.context.any")
public func rvExtendedPTEMetadata(
  in entry: UInt64,
  extendedSoftwareBits: Bool
) -> RvExtendedPTEMetadata? {
  guard RvExtendedPTEMetadataEncoding.highBitsValid(
    entry, extendedSoftwareBits: extendedSoftwareBits)
  else { return nil }
  return RvExtendedPTEMetadata(
    rawValue: RvExtendedPTEMetadataEncoding.encodedBits(in: entry))
}

/// Replace only PTE bits 60:59. Every architectural permission, frame,
/// accessed/dirty, low software, PBMT and NAPOT bit is preserved exactly;
/// bits 58:54 must already be zero. The write is refused when the machine
/// lacks Svrsw60t59b even if `metadata` is clear: composition must use the
/// absence of the feature as proof that it has no extended metadata owner,
/// not silently encode a no-op that hides an ownership mistake.
@_semantics("tarwin.context.any")
public func rvExtendedPTEMetadataWrite(
  _ metadata: RvExtendedPTEMetadata,
  into entry: UInt64,
  extendedSoftwareBits: Bool
) -> UInt64? {
  guard extendedSoftwareBits,
    entry & RvExtendedPTEMetadataEncoding.reservedMask == 0
  else { return nil }
  return (entry & ~RvExtendedPTEMetadataEncoding.mask) | metadata.bits
}

/// Whether two entries differ only in the extended software field. This is
/// the exact test a live-edit owner uses to prove that changing metadata can
/// never alter what either translation resolves to.
@_semantics("tarwin.context.any")
public func rvEntriesDifferOnlyInExtendedPTEMetadata(_ first: UInt64, _ second: UInt64) -> Bool {
  (first ^ second) & ~RvExtendedPTEMetadataEncoding.mask == 0 && first != second
}

/// Machine-wide admission predicate for the extension. Tarwin §5.1 permits
/// use only when every online hart has the feature; a hart-local discovery
/// bit must never be passed directly to a publication path on an SMP machine.
@_semantics("tarwin.context.any")
public func rvExtendedPTEMetadataMachineWide(
  _ commonFeatures: RvOptionalProcessorFeatures
) -> Bool {
  commonFeatures.contains(.extendedSoftwarePageTableBits)
}
