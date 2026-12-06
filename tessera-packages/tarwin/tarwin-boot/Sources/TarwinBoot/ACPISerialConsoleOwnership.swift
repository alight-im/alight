import KCore

/// The exact reason the immutable memory map cannot own the complete ACPI
/// root chain whose serial-console evidence was admitted. The structural
/// handoff proof covers only the RSDP prefix; these cases concern every byte
/// of the checksum-covered root, XSDT and SPCR extents the one-pass discovery
/// consumed, including a valid negative-evidence table that describes no
/// 16550 console.
public enum ACPISerialConsoleOwnershipFailure: Error, Equatable {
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
  /// Part of the checksum-covered SPCR lies in memory the map hands to the
  /// kernel allocator.
  case spcrInUsableMemory
  /// The complete SPCR is not covered by readable memory whose kind is not
  /// assigned to the kernel allocator or another handoff object.
  case uncoveredSPCR
  /// Part of a memory-mapped UART register window lies in memory the map
  /// hands to the kernel allocator. System-I/O windows have no memory-map
  /// extent and cannot produce this case.
  case registerWindowInUsableMemory
}

/// Bind the complete checksum-covered ACPI root chain of serial-console
/// evidence to the immutable handoff memory map. Every extent was already
/// proven inside the caller's pinned window by discovery, so no extent
/// arithmetic here can overflow. The input map is re-walked rather than
/// trusted from an earlier parse: malformed or incomplete bytes after handoff
/// admission are exact mutation evidence. Validation is one pass,
/// allocation-free and changes no state.
@_semantics("tarwin.context.any")
@unsafe func bindACPISerialConsoleOwnership(
  location: ACPISerialConsoleLocation,
  console: ACPISerial16550Console?,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, ACPISerialConsoleOwnershipFailure> {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var rsdpCovered: UInt64 = 0
  var xsdtCovered: UInt64 = 0
  var spcrCovered: UInt64 = 0
  var rsdpInUsable = false
  var xsdtInUsable = false
  var spcrInUsable = false
  var registerWindowInUsable = false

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
    if let spcrAddress = location.spcrAddress, let spcrBytes = location.spcrBytes {
      let spcrOverlap = bootOwnershipOverlap(spcrAddress, spcrBytes, entryBase, entryLength)
      if spcrOverlap != 0 {
        if kind == 0 { spcrInUsable = true }
        if backing {
          spcrCovered = bootOwnershipCoverage(
            current: spcrCovered, overlap: spcrOverlap, needed: spcrBytes)
        }
      }
    }
    if let console, console.accessSpace == .systemMemory, kind == 0 {
      if bootOwnershipOverlap(console.baseAddress, 8, entryBase, entryLength) != 0 {
        registerWindowInUsable = true
      }
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  // Allocator overlap anywhere in the chain is terminal ownership corruption
  // before any coverage question, exactly as the other ACPI bindings order it.
  if rsdpInUsable { return .failure(.rsdpInUsableMemory) }
  if xsdtInUsable { return .failure(.xsdtInUsableMemory) }
  if spcrInUsable { return .failure(.spcrInUsableMemory) }
  if registerWindowInUsable { return .failure(.registerWindowInUsableMemory) }
  guard rsdpCovered == ACPIFirmwareTableLayout.rsdpBytes else { return .failure(.uncoveredRSDP) }
  guard xsdtCovered == location.xsdtBytes else { return .failure(.uncoveredXSDT) }
  if let spcrBytes = location.spcrBytes {
    guard spcrCovered == spcrBytes else { return .failure(.uncoveredSPCR) }
  }
  return .success(())
}
