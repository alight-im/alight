import KCore

/// Composition authority over the machine's one contiguous locality-zero CRB
/// register aperture. The physical addresses are evidence for architecture
/// code's mapping; they are not virtual addresses and this value performs no
/// memory access. Consuming the token when constructing a register interface
/// is what makes the transport single-owner even though mapping itself is an
/// architecture operation outside this package.
public struct TPMCRBControlAdmission: ~Copyable {
  /// Physical base of the locality-zero window immediately preceding the
  /// ACPI-published control area.
  public let localityWindowAddress: UInt64
  /// Physical base of the control area published by the revision-4 TPM2
  /// table. This is the address CRB start/control accesses are relative to.
  public let controlAreaAddress: UInt64
  /// Exact bytes of the contiguous locality-window plus control-area
  /// aperture architecture code must map. Device-published command and
  /// response windows are separately bound by `TPMCRBMemory` values.
  public let registerWindowBytes: UInt64

  init(
    localityWindowAddress: UInt64, controlAreaAddress: UInt64,
    registerWindowBytes: UInt64
  ) {
    self.localityWindowAddress = localityWindowAddress
    self.controlAreaAddress = controlAreaAddress
    self.registerWindowBytes = registerWindowBytes
  }
}

/// The exact reason immutable memory ownership cannot bind the contiguous
/// CRB register aperture. Unlike firmware tables, a device register aperture
/// is expected to be a true memory-map hole: overlap with any descriptor,
/// including reserved handoff backing, would give device writes and memory
/// ownership the same physical bytes.
public enum TPMCRBControlOwnershipFailure: Error, Equatable {
  /// The pinned map bytes cannot contain the descriptor count the immutable
  /// handoff declared. Ownership validation never reads beyond the pin.
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  /// A descriptor no longer satisfies the immutable stream's ordering,
  /// extent, kind or reserved-word rules. Because handoff admission already
  /// proved the same bytes well-formed, this is substitution evidence.
  case malformedMemoryMap(entryIndex: Int)
  /// The stream ended before every declared descriptor was accepted.
  case incompleteMemoryMap
  /// Some byte of the locality/control aperture overlaps a memory descriptor.
  /// Device-owned bytes are a hole in this ownership protocol, never RAM,
  /// firmware memory, handoff backing or unusable memory.
  case registerApertureOverlapsMemoryMap(entryIndex: Int)
}

/// Fixed shape of the contiguous CRB population Tarwin's early transport
/// supports. ACPI publishes the control-area base; the population this
/// transport admits places locality zero's 64-byte window immediately before
/// the 48-byte control area. Machines publishing a disjoint control area are
/// outside this exact population rather than being guessed from AML or
/// resource bytes.
public enum TPMCRBControlSurfaceShape {
  public static let localityWindowBytes: UInt64 = 0x40
  public static let controlAreaBytes: UInt64 = 0x30
  public static let registerWindowBytes: UInt64 = 0x70
}

/// Derive the contiguous locality-zero/control-area aperture, or nothing if
/// the ACPI-published control address cannot represent that exact shape.
@_semantics("tarwin.context.any")
func tpmCRBControlSurface(
  controlAddress: UInt64
) -> (locality: UInt64, bytes: UInt64)? {
  guard controlAddress != 0, alignedTo(controlAddress, alignment: 8),
    controlAddress >= TPMCRBControlSurfaceShape.localityWindowBytes
  else { return nil }
  let locality = controlAddress - TPMCRBControlSurfaceShape.localityWindowBytes
  guard validExtent(locality, length: TPMCRBControlSurfaceShape.registerWindowBytes)
  else { return nil }
  return (locality, TPMCRBControlSurfaceShape.registerWindowBytes)
}

/// Bind a contiguous CRB register aperture against the immutable memory map.
/// This is one allocation-free pass over exactly the admitted descriptor
/// stream. It deliberately requires a memory-map hole rather than merely
/// rejecting allocator memory because device-owned bytes are never RAM or
/// handoff backing of another ownership kind.
@_semantics("tarwin.context.any")
@unsafe func bindTPMCRBControlOwnership(
  localityWindowAddress: UInt64, registerWindowBytes: UInt64,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, TPMCRBControlOwnershipFailure> {
  let (neededMapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, neededMapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: neededMapBytes, providedBytes: UInt64(map.count)))
  }
  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  for index in 0..<Int(mapCount) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
    }
    let base = word(0)
    let length = word(8)
    let flags = word(16)
    guard acceptRegion(
      &cursor, base: base, length: length, typeAndAttributes: flags, reserved: word(24))
    else { return .failure(.malformedMemoryMap(entryIndex: index)) }
    if bootOwnershipOverlap(
      localityWindowAddress, registerWindowBytes, base, length) != 0
    {
      return .failure(.registerApertureOverlapsMemoryMap(entryIndex: index))
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  return .success(())
}
