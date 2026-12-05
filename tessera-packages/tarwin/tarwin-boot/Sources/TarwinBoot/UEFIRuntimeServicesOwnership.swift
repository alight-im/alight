import KCore

/// The exact reason the immutable memory map cannot own the admitted UEFI
/// runtime-service evidence. Table cases concern the checksum-valid table
/// bytes themselves; entry cases concern every callable entry point the
/// table published for a service Tarwin may enter. Map malformation after
/// handoff admission is mutation evidence because admission already proved
/// the same bytes well-formed.
public enum UEFIRuntimeServicesOwnershipFailure: Error, Equatable {
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  /// Part of the full system table lies in memory the map hands to the
  /// kernel allocator. The structural prefix proof of handoff admission is
  /// deliberately not a proof of the whole checksummed table.
  case systemTableInUsableMemory
  /// The full system table is not covered by readable memory whose kind is
  /// not assigned to the kernel allocator or another handoff object.
  case uncoveredSystemTable
  /// Part of the runtime-services table lies in memory the map hands to
  /// the kernel allocator.
  case runtimeServicesTableInUsableMemory
  /// The runtime-services table is not covered by readable memory whose
  /// kind is not assigned to the kernel allocator or another handoff object.
  case uncoveredRuntimeServicesTable
  /// A callable entry point lies in memory the map hands to the kernel
  /// allocator. Letting the kernel allocate memory firmware later executes
  /// would make two owners of the same bytes.
  case runtimeServiceEntryInUsableMemory(service: UEFIRuntimeService, entryPoint: UInt64)
  /// A callable entry point is not inside readable firmware-runtime-code
  /// memory. Runtime services are physical-mode firmware code in Tarwin;
  /// reserved or data memory cannot become instruction authority by being
  /// named in a checksum-valid table.
  case runtimeServiceEntryOutsideRuntimeCode(service: UEFIRuntimeService, entryPoint: UInt64)
}

private func runtimeOwnershipOverlap(
  _ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64
) -> UInt64 {
  if aLength == 0 || bLength == 0 { return 0 }
  if aBase == bBase { return min(aLength, bLength) }
  if aBase < bBase {
    let distance = bBase - aBase
    guard distance < aLength else { return 0 }
    return min(aLength - distance, bLength)
  }
  let distance = aBase - bBase
  guard distance < bLength else { return 0 }
  return min(bLength - distance, aLength)
}

private func runtimeOwnershipCoverage(current: UInt64, overlap: UInt64, needed: UInt64) -> UInt64 {
  guard current < needed else { return needed }
  return current + min(overlap, needed - current)
}

// As with the structural handoff proof, reserved, firmware-runtime data,
// ACPI-reclaimable or NVS and persistent memory can hold a firmware table
// without giving it a second owner. ACPI-reclaimable memory is sufficient
// for the tables because admission copies every callable entry point before
// the memory inventory exists; it is not sufficient for the entry points
// themselves, which must remain firmware code for the machine's life.
private func runtimeTableBackingKind(_ kind: UInt32, attributes: UInt32) -> Bool {
  attributes & 0x2000 == 0 && (kind == 1 || kind == 3 || kind == 4 || kind == 5 || kind == 6)
}

private func runtimeCallableService(_ service: UEFIRuntimeService) -> Bool {
  service != .setVirtualAddressMap && service != .convertPointer
}

/// Bind one checksum-valid runtime-service table to the immutable handoff
/// memory map. The input map is re-walked rather than trusted from an earlier
/// parse: mutation after handoff admission is exact corruption evidence.
/// Validation is one pass, allocation-free and changes no machine state.
@_semantics("tarwin.context.any")
@unsafe func bindUEFIRuntimeServicesOwnership(
  table: UEFIRuntimeServiceTable,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, UEFIRuntimeServicesOwnershipFailure> {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var systemCovered: UInt64 = 0
  var runtimeCovered: UInt64 = 0
  var systemInUsable = false
  var runtimeInUsable = false
  var entryInUsable = InlineArray<14, Bool>(repeating: false)
  var entryInRuntimeCode = InlineArray<14, Bool>(repeating: false)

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

    let kind = UInt32(truncatingIfNeeded: flags)
    let attributes = UInt32(truncatingIfNeeded: flags >> 32)
    let systemOverlap = runtimeOwnershipOverlap(
      table.systemTableAddress, table.systemTableBytes, base, length)
    if systemOverlap != 0 {
      if kind == 0 { systemInUsable = true }
      if runtimeTableBackingKind(kind, attributes: attributes) {
        systemCovered = runtimeOwnershipCoverage(
          current: systemCovered, overlap: systemOverlap, needed: table.systemTableBytes)
      }
    }
    let runtimeOverlap = runtimeOwnershipOverlap(
      table.runtimeTableAddress, table.runtimeTableBytes, base, length)
    if runtimeOverlap != 0 {
      if kind == 0 { runtimeInUsable = true }
      if runtimeTableBackingKind(kind, attributes: attributes) {
        runtimeCovered = runtimeOwnershipCoverage(
          current: runtimeCovered, overlap: runtimeOverlap, needed: table.runtimeTableBytes)
      }
    }

    for raw in UInt8(0)..<UInt8(14) {
      guard let service = UEFIRuntimeService(rawValue: raw), runtimeCallableService(service),
        let entryPoint = table.entryPoint(service),
        runtimeOwnershipOverlap(entryPoint, 1, base, length) != 0
      else { continue }
      if kind == 0 { entryInUsable[Int(raw)] = true }
      if kind == 2 && attributes & 0x2000 == 0 { entryInRuntimeCode[Int(raw)] = true }
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }

  if systemInUsable { return .failure(.systemTableInUsableMemory) }
  if runtimeInUsable { return .failure(.runtimeServicesTableInUsableMemory) }
  for raw in UInt8(0)..<UInt8(14) {
    guard let service = UEFIRuntimeService(rawValue: raw), runtimeCallableService(service),
      let entryPoint = table.entryPoint(service), entryInUsable[Int(raw)]
    else { continue }
    return .failure(.runtimeServiceEntryInUsableMemory(service: service, entryPoint: entryPoint))
  }
  guard systemCovered == table.systemTableBytes else { return .failure(.uncoveredSystemTable) }
  guard runtimeCovered == table.runtimeTableBytes else {
    return .failure(.uncoveredRuntimeServicesTable)
  }
  for raw in UInt8(0)..<UInt8(14) {
    guard let service = UEFIRuntimeService(rawValue: raw), runtimeCallableService(service),
      let entryPoint = table.entryPoint(service), !entryInRuntimeCode[Int(raw)]
    else { continue }
    return .failure(.runtimeServiceEntryOutsideRuntimeCode(service: service, entryPoint: entryPoint))
  }
  return .success(())
}
