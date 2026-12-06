import KCore

/// The exact reason the immutable memory map cannot own the complete
/// flattened device tree whose processor inventory was admitted. The
/// structural handoff proof covers only the tree header prefix; these cases
/// concern every byte of the immutable tree extent the one-pass parser
/// consumed.
public enum DeviceTreeOwnershipFailure: Error, Equatable {
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  /// The physical tree extent admitted through the pinned window cannot be
  /// represented without wraparound. Such an extent cannot become owned
  /// memory evidence regardless of what the map says.
  case unrepresentableDeviceTreeExtent(base: UInt64, bytes: UInt64)
  /// Part of the complete tree lies in memory the map hands to the kernel
  /// allocator. Inventory bytes and allocator frames cannot have two owners.
  case deviceTreeInUsableMemory
  /// The complete tree is not covered by readable memory whose kind is not
  /// assigned to the kernel allocator or another handoff object.
  case uncoveredDeviceTree
  /// Part of an admitted device-memory window named by the tree lies in
  /// memory the map hands to the kernel allocator. Device-memory holes need
  /// no affirmative coverage because absence is already non-allocation
  /// evidence, but allocator overlap is always two-owner corruption.
  case deviceMemoryWindowInUsableMemory
}

/// Bind the complete flattened-tree extent to the immutable handoff memory
/// map. The input map is re-walked rather than trusted from an earlier parse:
/// malformed or incomplete bytes after handoff admission are exact mutation
/// evidence. Validation is one pass, allocation-free and changes no state.
@_semantics("tarwin.context.any")
@unsafe func bindDeviceTreeOwnership(
  base: UInt64, bytes: UInt64,
  map: UnsafeRawBufferPointer, mapCount: UInt64,
  deviceMemoryWindow: (base: UInt64, bytes: UInt64)? = nil
) -> Result<Void, DeviceTreeOwnershipFailure> {
  guard validExtent(base, length: bytes) else {
    return .failure(.unrepresentableDeviceTreeExtent(base: base, bytes: bytes))
  }
  if let deviceMemoryWindow, !validExtent(deviceMemoryWindow.base, length: deviceMemoryWindow.bytes) {
    return .failure(.deviceMemoryWindowInUsableMemory)
  }
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var covered: UInt64 = 0
  var inUsable = false
  var deviceWindowInUsable = false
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

    let kind = UInt32(truncatingIfNeeded: flags)
    let attributes = UInt32(truncatingIfNeeded: flags >> 32)
    let overlap = bootOwnershipOverlap(base, bytes, entryBase, entryLength)
    if overlap != 0 {
      if kind == 0 { inUsable = true }
      if bootFirmwareTableBackingKind(kind, attributes: attributes) {
        covered = bootOwnershipCoverage(current: covered, overlap: overlap, needed: bytes)
      }
    }
    if let deviceMemoryWindow, kind == 0,
      bootOwnershipOverlap(
        deviceMemoryWindow.base, deviceMemoryWindow.bytes, entryBase, entryLength) != 0
    { deviceWindowInUsable = true }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  if inUsable { return .failure(.deviceTreeInUsableMemory) }
  if deviceWindowInUsable { return .failure(.deviceMemoryWindowInUsableMemory) }
  guard covered == bytes else { return .failure(.uncoveredDeviceTree) }
  return .success(())
}
