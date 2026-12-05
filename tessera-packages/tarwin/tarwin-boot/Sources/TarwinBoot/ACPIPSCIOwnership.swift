import KCore

/// The exact reason the immutable memory map cannot own the complete ACPI
/// root chain whose fixed-table PSCI mechanism was admitted. The structural
/// handoff proof covers only the RSDP prefix; these cases concern every
/// byte of the checksum-covered root, XSDT and fixed-table extents the
/// one-pass discovery consumed. Table cases are named per table so
/// allocator corruption is exact evidence rather than a coverage question.
public enum ACPIAArch64PSCIOwnershipFailure: Error, Equatable {
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  /// Part of the checksum-covered RSDP lies in memory the map hands to the
  /// kernel allocator. Root bytes and allocator frames cannot have two
  /// owners.
  case rsdpInUsableMemory
  /// The RSDP is not covered by readable memory whose kind is not assigned
  /// to the kernel allocator or another handoff object.
  case uncoveredRSDP
  /// Part of the checksum-covered XSDT lies in memory the map hands to the
  /// kernel allocator.
  case xsdtInUsableMemory
  /// The complete XSDT is not covered by readable memory whose kind is not
  /// assigned to the kernel allocator or another handoff object.
  case uncoveredXSDT
  /// Part of the checksum-covered fixed hardware description table lies in
  /// memory the map hands to the kernel allocator.
  case fadtInUsableMemory
  /// The complete fixed table is not covered by readable memory whose kind
  /// is not assigned to the kernel allocator or another handoff object.
  case uncoveredFADT
}

/// Bind the complete checksum-covered ACPI root chain of aarch64's
/// fixed-table PSCI evidence to the immutable handoff memory map. Every
/// extent was already proven inside the caller's pinned window by
/// discovery, so no extent arithmetic here can overflow. The input map is
/// re-walked rather than trusted from an earlier parse: malformed or
/// incomplete bytes after handoff admission are exact mutation evidence.
/// Validation is one pass, allocation-free and changes no state.
@_semantics("tarwin.context.any")
@unsafe func bindACPIAArch64PSCIOwnership(
  location: ACPIAArch64PSCILocation,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, ACPIAArch64PSCIOwnershipFailure> {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var rsdpCovered: UInt64 = 0
  var xsdtCovered: UInt64 = 0
  var fadtCovered: UInt64 = 0
  var rsdpInUsable = false
  var xsdtInUsable = false
  var fadtInUsable = false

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
    let backing = bootFirmwareTableBackingKind(kind, attributes: attributes)

    let rsdpOverlap = bootOwnershipOverlap(
      location.rsdpAddress, ACPIFirmwareTableLayout.rsdpBytes, entryBase, entryLength)
    if rsdpOverlap != 0 {
      if kind == 0 { rsdpInUsable = true }
      if backing {
        rsdpCovered = bootOwnershipCoverage(
          current: rsdpCovered, overlap: rsdpOverlap, needed: ACPIFirmwareTableLayout.rsdpBytes)
      }
    }
    let xsdtOverlap = bootOwnershipOverlap(
      location.xsdtAddress, location.xsdtBytes, entryBase, entryLength)
    if xsdtOverlap != 0 {
      if kind == 0 { xsdtInUsable = true }
      if backing {
        xsdtCovered = bootOwnershipCoverage(
          current: xsdtCovered, overlap: xsdtOverlap, needed: location.xsdtBytes)
      }
    }
    let fadtOverlap = bootOwnershipOverlap(
      location.fadtAddress, location.fadtBytes, entryBase, entryLength)
    if fadtOverlap != 0 {
      if kind == 0 { fadtInUsable = true }
      if backing {
        fadtCovered = bootOwnershipCoverage(
          current: fadtCovered, overlap: fadtOverlap, needed: location.fadtBytes)
      }
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  // Allocator overlap anywhere in the chain is terminal ownership corruption
  // before any coverage question, exactly as the inventory binding orders it.
  if rsdpInUsable { return .failure(.rsdpInUsableMemory) }
  if xsdtInUsable { return .failure(.xsdtInUsableMemory) }
  if fadtInUsable { return .failure(.fadtInUsableMemory) }
  guard rsdpCovered == ACPIFirmwareTableLayout.rsdpBytes else { return .failure(.uncoveredRSDP) }
  guard xsdtCovered == location.xsdtBytes else { return .failure(.uncoveredXSDT) }
  guard fadtCovered == location.fadtBytes else { return .failure(.uncoveredFADT) }
  return .success(())
}
