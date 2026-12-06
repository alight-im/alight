import KCore

// Appendix A.1's revision-one memory ownership kind for the preserved
// previous-panic-record region.
private let panicRecordMemoryMapKind: UInt32 = 9

/// The exact physical extent of the previous kernel's panic record as owned
/// by the immutable handoff memory map.
///
/// Revision 1 of the boot-information block carries only the record region's
/// base address. The region's length and firmware attributes live in the one
/// memory-map descriptor of the panic-record kind whose base is exactly that
/// address. This artifact joins those two pieces of immutable evidence so a
/// later diagnostic or recovery consumer never has to guess a capacity, read
/// beyond the owned region or treat an interior address as the region base.
public struct PanicRecordExtent: Equatable, Sendable {
  /// Physical base address of the complete panic-record region.
  public let base: UInt64
  /// Byte length of the complete region. The region is half-open and nonzero
  /// because memory-map validation requires a representable nonempty extent.
  public let length: UInt64
  /// Firmware memory-attribute bits of the owning memory-map descriptor.
  /// They are evidence for the consumer's access mode; this artifact itself
  /// neither maps nor reads the record.
  public let attributes: UInt32

  public init(base: UInt64, length: UInt64, attributes: UInt32) {
    self.base = base
    self.length = length
    self.attributes = attributes
  }

  /// One past the last physical byte owned by the region. The arithmetic
  /// cannot wrap because memory-map admission requires a representable
  /// nonzero extent.
  public var end: UInt64 { base + length }

  /// Whether `address` lies in the region's half-open physical extent.
  public func contains(_ address: UInt64) -> Bool {
    address >= base && address - base < length
  }
}

/// The exact reason the immutable memory map cannot produce the panic-record
/// extent its handoff block named at admission.
///
/// Structural handoff admission already proved that a nonzero offset-208
/// address was the base of one panic-record-kind descriptor. These failures
/// therefore describe substituted, truncated or mutated pinned map bytes when
/// the composition rewalks them, not a valid machine without a record. A boot
/// genuinely without a previous record carries zero in the block and is the
/// composition's positive nil answer instead.
public enum PanicRecordOwnershipFailure: Error, Equatable {
  /// The pinned byte storage is shorter than the descriptor count carried by
  /// the admitted block. Short bytes are caller substitution evidence because
  /// admission already proved the complete byte extent.
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  /// The descriptor at `entryIndex` no longer satisfies the immutable
  /// revision-one memory-map encoding.
  case malformedMemoryMap(entryIndex: Int)
  /// The declared descriptor stream did not complete exactly. The sticky
  /// streaming cursor preserves this as mutation evidence even when an early
  /// descriptor looked like the panic-record region.
  case incompleteMemoryMap
  /// No panic-record-kind descriptor has exactly the base address the
  /// admitted boot-information block carries. Because structural admission
  /// proved that such a descriptor existed, its absence now is exact mutation
  /// or substitution evidence rather than a second opinion about the machine.
  case panicRecordRegionAbsent(base: UInt64)
}

/// Bind the panic-record base of the admitted boot-information block to the
/// complete descriptor that owns its extent.
///
/// The whole map is always rewalked and validated, including descriptors after
/// a matching region. Accepting the first match early would let trailing
/// mutation coexist with a seemingly valid artifact, while the handoff's
/// ownership proof is over one immutable map stream. Validation is one pass,
/// allocation-free, writes nothing and reaches no machine state.
@_semantics("tarwin.context.any")
@unsafe func bindPanicRecordOwnership(
  base: UInt64,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<PanicRecordExtent, PanicRecordOwnershipFailure> {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var region: PanicRecordExtent?
  for index in 0..<Int(mapCount) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
    }
    let entryBase = word(0)
    let entryLength = word(8)
    let flags = word(16)
    guard acceptRegion(
      &cursor, base: entryBase, length: entryLength, typeAndAttributes: flags,
      reserved: word(24))
    else { return .failure(.malformedMemoryMap(entryIndex: index)) }

    if entryBase == base, UInt32(truncatingIfNeeded: flags) == panicRecordMemoryMapKind {
      region = PanicRecordExtent(
        base: entryBase, length: entryLength,
        attributes: UInt32(truncatingIfNeeded: flags >> 32))
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  guard let region else { return .failure(.panicRecordRegionAbsent(base: base)) }
  return .success(region)
}
