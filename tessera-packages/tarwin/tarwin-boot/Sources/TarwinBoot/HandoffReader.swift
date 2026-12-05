import KCore

/// The exact structural reason a physical boot handoff cannot be admitted.
/// These failures describe the immutable handoff bytes only; platform, image,
/// measurement and CPU admission are separate proofs.
public enum HandoffAdmissionFailure: Error, Equatable {
  case nullBlockAddress
  case blockTooSmall(required: Int, provided: Int)
  case invalidBlockMemory
  case invalidMapMemory
  case bootBlockDoesNotFit(address: UInt64, capacity: UInt64)
  case malformedBootInformation(byteOffset: Int)
  case invalidBootInformation
  case memoryMapAddressMismatch(expected: UInt64, actual: UInt64)
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case bootInformationOverlapsMemoryMap
  case producerTrainOutsideWindow
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  case uncoveredBootInformationBlock
  case uncoveredMemoryMap
  case uncoveredBootSet
  case uncoveredKernelReservation
  case uncoveredEventLog
  /// The framebuffer description is internally inconsistent: a zero base
  /// with nonzero dimensions, a nonzero base with no dimensions, a stride
  /// below the width, an unknown format, a misaligned base or a wrapping
  /// aperture.
  case malformedFramebuffer
  /// The framebuffer aperture overlaps memory the map hands to the kernel
  /// allocator as usable. Aperture bytes in MMIO holes or non-usable map
  /// entries are not allocator memory and do not need a covering entry.
  case framebufferInUsableMemory
  /// A nonzero firmware-table root violates the alignment or representable
  /// structural-prefix extent of the format it names.
  case malformedFirmwareTable
  /// RSDP, device-tree or UEFI system-table structural bytes overlap memory
  /// the map hands to the kernel allocator as usable.
  case firmwareTableInUsableMemory
  /// A nonzero firmware-table root is not backed for its structural prefix by
  /// readable memory whose ownership is not assigned to another handoff object.
  case uncoveredFirmwareTable
  /// A nonzero previous-panic-record address is not the base of a memory-map
  /// extent of the panic-record kind.
  case uncoveredPanicRecord
  /// Two independently owned physical extents named by the block overlap.
  case overlappingHandoffExtents
}

private func handoffOverlapBytes(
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

private func handoffCoverage(current: UInt64, overlap: UInt64, needed: UInt64) -> UInt64 {
  guard current < needed else { return needed }
  return current + min(overlap, needed - current)
}

private struct HandoffOwnedExtent {
  var base: UInt64
  var length: UInt64
}

private func handoffOwnedExtentsDisjoint(_ extents: InlineArray<10, HandoffOwnedExtent>) -> Bool {
  for first in 0..<9 {
    for second in (first + 1)..<10 {
      if handoffOverlapBytes(
        extents[first].base, extents[first].length,
        extents[second].base, extents[second].length) != 0
      { return false }
    }
  }
  return true
}

// ACPI 6.4's extended RSDP is 36 bytes on a 16-byte boundary. A flattened
// device tree begins with its 40-byte header on an 8-byte boundary. The
// fixed 64-bit UEFI system table is 120 bytes and naturally 8-byte aligned.
// A device tree's total length and every ACPI/UEFI table reached through
// these roots remain the separate format validators' proofs; ownership of
// these prefixes is what the handoff itself can prove without dereferencing
// an untrusted physical address.
private let handoffRSDPBytes: UInt64 = 36
private let handoffDeviceTreeHeaderBytes: UInt64 = 40
private let handoffUEFISystemTableBytes: UInt64 = 120

// The structural prefix of a firmware table must be readable memory whose
// map ownership is not already assigned to the kernel image, the boot set,
// the handoff itself or the panic record. Runtime code is execution memory,
// not table storage; unusable memory is no backing at all. ACPI-reclaimable
// memory counts here because the kernel reads the tables before reclaiming
// it, exactly as the type's name provides.
private func handoffFirmwareBackingKind(_ kind: UInt32, attributes: UInt32) -> Bool {
  // EFI_MEMORY_RP (0x2000) makes the bytes unreadable however the map
  // classifies the region; the structural proof cannot accept them as
  // firmware-table backing.
  attributes & 0x2000 == 0 && (kind == 1 || kind == 3 || kind == 4 || kind == 5 || kind == 6)
}

private func handoffFramebufferBytes(_ info: BootInfo) -> UInt64? {
  if info.framebuffer == 0 {
    return info.width == 0 && info.height == 0 && info.stride == 0 && info.format == 0 ? 0 : nil
  }
  guard info.width != 0, info.height != 0, info.stride >= info.width, info.format <= 1,
    info.framebuffer & 3 == 0
  else { return nil }
  let rows = UInt64(info.height)
  let pixelsPerRow = UInt64(info.stride)
  guard pixelsPerRow <= UInt64.max / rows else { return nil }
  let pixels = pixelsPerRow * rows
  guard pixels <= UInt64.max / 4 else { return nil }
  let bytes = pixels * 4
  return validExtent(info.framebuffer, length: bytes) ? bytes : nil
}

private func detailedHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  ownershipEvidence: Bool,
  fixed: DebugQEMUFixedGeneration?,
  currentTrain: TarwinTrainVersion?, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>?
) -> Result<BootInfo, HandoffAdmissionFailure> {
  guard address != 0 else { return .failure(.nullBlockAddress) }
  guard block.count >= 4096 else {
    return .failure(.blockTooSmall(required: 4096, provided: block.count))
  }
  guard validBootMapping(block) else { return .failure(.invalidBlockMemory) }
  guard validBootMapping(map) else { return .failure(.invalidMapMemory) }
  guard bootBlockFits(address, capacity: UInt64(block.count)) else {
    return .failure(.bootBlockDoesNotFit(address: address, capacity: UInt64(block.count)))
  }

  var state = beginBootInfo(address, capacity: 4096)
  for i in 0..<4096 {
    let byte: UInt8
    if fixed != nil && i == 7 { byte = 1 }
    else if fixed != nil && (216..<240).contains(i) { byte = 0 }
    else { byte = block[i] }
    guard acceptBootByte(&state, byte: byte) else {
      return .failure(.malformedBootInformation(byteOffset: i))
    }
  }
  guard let info = state.decoded else { return .failure(.invalidBootInformation) }

  let mapBytes = info.mapCount * 32
  guard info.mapAddress == mapAddress else {
    return .failure(.memoryMapAddressMismatch(expected: info.mapAddress, actual: mapAddress))
  }
  guard info.mapCount <= UInt64(map.count / 32) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }
  guard address + 4096 <= mapAddress || mapAddress + mapBytes <= address else {
    return .failure(.bootInformationOverlapsMemoryMap)
  }
  if let currentTrain, let trainHistory {
    guard bootTrainAccepted(
      producerYear: info.year, producerMonth: info.month, producerWeek: info.week,
      current: currentTrain, history: trainHistory)
    else { return .failure(.producerTrainOutsideWindow) }
  }

  let framebufferBytes: UInt64
  if ownershipEvidence {
    guard let decodedFramebufferBytes = handoffFramebufferBytes(info)
    else { return .failure(.malformedFramebuffer) }
    framebufferBytes = decodedFramebufferBytes
    guard info.rsdp == 0
      || (alignedTo(info.rsdp, alignment: 16) && validExtent(info.rsdp, length: handoffRSDPBytes)),
      info.deviceTree == 0
        || (alignedTo(info.deviceTree, alignment: 8)
          && validExtent(info.deviceTree, length: handoffDeviceTreeHeaderBytes)),
      info.uefiTable == 0
        || (alignedTo(info.uefiTable, alignment: 8)
          && validExtent(info.uefiTable, length: handoffUEFISystemTableBytes))
    else { return .failure(.malformedFirmwareTable) }
  } else {
    framebufferBytes = 0
  }
  let rsdpBytes = ownershipEvidence && info.rsdp != 0 ? handoffRSDPBytes : 0
  let deviceTreeBytes = ownershipEvidence && info.deviceTree != 0 ? handoffDeviceTreeHeaderBytes : 0
  let uefiBytes = ownershipEvidence && info.uefiTable != 0 ? handoffUEFISystemTableBytes : 0

  var cursor = beginMemoryMap(info.mapCount, available: UInt64(map.count))
  var blockCoveredBytes: UInt64 = 0
  var mapCoveredBytes: UInt64 = 0
  var archiveCoveredBytes: UInt64 = 0
  var kernelCoveredBytes: UInt64 = 0
  var logCoveredBytes: UInt64 = 0
  var panicCovered = info.panicRecord == 0
  var panicRecordLength: UInt64 = 0
  var rsdpBackedBytes: UInt64 = 0
  var deviceTreeBackedBytes: UInt64 = 0
  var uefiBackedBytes: UInt64 = 0
  var rsdpInUsable = false
  var deviceTreeInUsable = false
  var uefiInUsable = false
  var framebufferInUsable = false
  let entriesToRead = Int(info.mapCount)
  for i in 0..<entriesToRead {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: i * 32 + offset, as: UInt64.self))
    }
    let start = word(0)
    let length = word(8)
    let flags = word(16)
    guard
      acceptRegion(
        &cursor, base: start, length: length, typeAndAttributes: flags, reserved: word(24))
    else { return .failure(.malformedMemoryMap(entryIndex: i)) }

    let kind = UInt32(truncatingIfNeeded: flags)
    let attributes = UInt32(truncatingIfNeeded: flags >> 32)
    switch kind {
    case 1:
      // Revision 1 does not carry the kernel's length. The first 4 KiB at
      // the physical base is necessarily inside the image on every
      // architecture, and reserved-memory coverage of it may be split at
      // memory-map boundaries.
      kernelCoveredBytes = handoffCoverage(
        current: kernelCoveredBytes,
        overlap: handoffOverlapBytes(info.kernelPhysical, 4096, start, length),
        needed: 4096)
      if info.logSize != 0 {
        logCoveredBytes = handoffCoverage(
          current: logCoveredBytes,
          overlap: handoffOverlapBytes(info.logAddress, info.logSize, start, length),
          needed: info.logSize)
      }
    case 4, 5:
      if info.logSize != 0 {
        logCoveredBytes = handoffCoverage(
          current: logCoveredBytes,
          overlap: handoffOverlapBytes(info.logAddress, info.logSize, start, length),
          needed: info.logSize)
      }
    case 7:
      archiveCoveredBytes = handoffCoverage(
        current: archiveCoveredBytes,
        overlap: handoffOverlapBytes(info.bootSet, info.bootSetSize, start, length),
        needed: info.bootSetSize)
    case 8:
      blockCoveredBytes = handoffCoverage(
        current: blockCoveredBytes,
        overlap: handoffOverlapBytes(address, 4096, start, length),
        needed: 4096)
      mapCoveredBytes = handoffCoverage(
        current: mapCoveredBytes,
        overlap: handoffOverlapBytes(mapAddress, mapBytes, start, length),
        needed: mapBytes)
    default: break
    }

    if ownershipEvidence && info.panicRecord != 0 && kind == 9 && start == info.panicRecord {
      // A nonzero offset-208 value is the panic-record region's own base
      // address, not merely some byte inside that region. The whole map
      // extent is independently owned, so it participates in pairwise
      // disjointness below rather than only proving the first byte.
      panicCovered = true
      panicRecordLength = length
    }
    if ownershipEvidence && rsdpBytes != 0 {
      let overlap = handoffOverlapBytes(info.rsdp, rsdpBytes, start, length)
      if overlap != 0 {
        if kind == 0 { rsdpInUsable = true }
        if handoffFirmwareBackingKind(kind, attributes: attributes) {
          rsdpBackedBytes = handoffCoverage(
            current: rsdpBackedBytes, overlap: overlap, needed: rsdpBytes)
        }
      }
    }
    if ownershipEvidence && deviceTreeBytes != 0 {
      let overlap = handoffOverlapBytes(info.deviceTree, deviceTreeBytes, start, length)
      if overlap != 0 {
        if kind == 0 { deviceTreeInUsable = true }
        if handoffFirmwareBackingKind(kind, attributes: attributes) {
          deviceTreeBackedBytes = handoffCoverage(
            current: deviceTreeBackedBytes, overlap: overlap, needed: deviceTreeBytes)
        }
      }
    }
    if ownershipEvidence && uefiBytes != 0 {
      let overlap = handoffOverlapBytes(info.uefiTable, uefiBytes, start, length)
      if overlap != 0 {
        if kind == 0 { uefiInUsable = true }
        if handoffFirmwareBackingKind(kind, attributes: attributes) {
          uefiBackedBytes = handoffCoverage(
            current: uefiBackedBytes, overlap: overlap, needed: uefiBytes)
        }
      }
    }
    if ownershipEvidence && framebufferBytes != 0 && kind == 0
      && handoffOverlapBytes(info.framebuffer, framebufferBytes, start, length) != 0
    { framebufferInUsable = true }
  }

  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  if ownershipEvidence {
    guard panicCovered else { return .failure(.uncoveredPanicRecord) }

    var owned = InlineArray<10, HandoffOwnedExtent>(
      repeating: HandoffOwnedExtent(base: 0, length: 0))
    owned[0] = HandoffOwnedExtent(base: address, length: 4096)
    owned[1] = HandoffOwnedExtent(base: mapAddress, length: mapBytes)
    owned[2] = HandoffOwnedExtent(base: info.bootSet, length: info.bootSetSize)
    // Revision 1 does not carry the kernel's exact length. The first 4 KiB is
    // the structural part this layer can prove; image geometry deepens the
    // same ownership proof where the measured kernel extent is known.
    owned[3] = HandoffOwnedExtent(base: info.kernelPhysical, length: 4096)
    owned[4] = HandoffOwnedExtent(base: info.framebuffer, length: framebufferBytes)
    owned[5] = HandoffOwnedExtent(base: info.logAddress, length: info.logSize)
    owned[6] = HandoffOwnedExtent(base: info.rsdp, length: rsdpBytes)
    owned[7] = HandoffOwnedExtent(base: info.deviceTree, length: deviceTreeBytes)
    owned[8] = HandoffOwnedExtent(base: info.uefiTable, length: uefiBytes)
    owned[9] = HandoffOwnedExtent(base: info.panicRecord, length: panicRecordLength)
    guard handoffOwnedExtentsDisjoint(owned) else {
      return .failure(.overlappingHandoffExtents)
    }
  }

  guard blockCoveredBytes == 4096 else { return .failure(.uncoveredBootInformationBlock) }
  guard mapCoveredBytes == mapBytes else { return .failure(.uncoveredMemoryMap) }
  guard archiveCoveredBytes == info.bootSetSize else { return .failure(.uncoveredBootSet) }
  guard kernelCoveredBytes == 4096 else { return .failure(.uncoveredKernelReservation) }
  guard info.logSize == 0 || logCoveredBytes == info.logSize else {
    return .failure(.uncoveredEventLog)
  }
  if ownershipEvidence {
    guard !rsdpInUsable && !deviceTreeInUsable && !uefiInUsable else {
      return .failure(.firmwareTableInUsableMemory)
    }
    guard rsdpBackedBytes == rsdpBytes && deviceTreeBackedBytes == deviceTreeBytes
      && uefiBackedBytes == uefiBytes
    else { return .failure(.uncoveredFirmwareTable) }
    guard !framebufferInUsable else { return .failure(.framebufferInUsableMemory) }
  }
  return .success(info)
}

/// Admit the physical handoff's bytes and memory map with exact structural
/// failure evidence. The caller supplies stable mappings from an independent
/// authority. Never dereference a pointer obtained from the block to validate
/// it. Deep physical-object ownership is `admitHandoffOwnership`; format
/// validators still walk firmware tables, the event log, framebuffer and
/// kernel separately.
@unsafe public func admitHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, ownershipEvidence: false,
    fixed: nil, currentTrain: nil, trainHistory: nil)
}

/// Checked form of `admitHandoff` that also rejects a producer train outside
/// the receiver's approved 52-train compatibility window.
@unsafe public func admitHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, ownershipEvidence: false,
    fixed: nil, currentTrain: currentTrain, trainHistory: trainHistory)
}

/// Admit the physical handoff together with its deep physical-ownership
/// proof: framebuffer shape and allocator exclusion, firmware-table identity,
/// alignment and readable structural backing, panic-record ownership and
/// pairwise disjointness of every object the block names. This checked form
/// is the one early-boot composition uses; the shallower `admitHandoff`
/// remains the byte/map proof consumed by image-specific validators that
/// layer their own exact evidence over it.
@unsafe public func admitHandoffOwnership(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, ownershipEvidence: true,
    fixed: nil, currentTrain: nil, trainHistory: nil)
}

/// Checked form of `admitHandoffOwnership` that also rejects a producer train
/// outside the receiver's approved 52-train compatibility window.
@unsafe public func admitHandoffOwnership(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, ownershipEvidence: true,
    fixed: nil, currentTrain: currentTrain, trainHistory: trainHistory)
}

/// Decode the physical handoff and cross-check the location of the block, map
/// and archive in it. This optional form is for composition code that already
/// collapses every structural refusal into the terminal bad-boot path.
@unsafe public func readHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> BootInfo? {
  guard case .success(let info) = admitHandoff(
    block: block, at: address, map: map, at: mapAddress)
  else { return nil }
  return info
}

/// Decode the physical handoff and reject a producer train outside the
/// receiver's approved 52-train compatibility window. This is the optional
/// compatibility form of the checked handoff admission above.
@unsafe public func readHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> BootInfo? {
  guard case .success(let info) = admitHandoff(
    block: block, at: address, map: map, at: mapAddress,
    currentTrain: currentTrain, trainHistory: trainHistory)
  else { return nil }
  return info
}

/// Only for an independently selected, non-restorable debug QEMU profile.
/// The TBIB carries the ID, never the authority to select that profile.
@unsafe public func readFixedDebugQEMUHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> (boot: BootInfo, generation: DebugQEMUFixedGeneration)? {
  guard let claim = DebugQEMUFixedGeneration.decode(block),
    case .success(let info) = detailedHandoff(
      block: block, at: address, map: map, at: mapAddress, ownershipEvidence: false,
      fixed: claim, currentTrain: nil, trainHistory: nil)
  else { return nil }
  return (info, claim)
}

/// Checked form of the fixed-generation debug handoff reader.
@unsafe public func readFixedDebugQEMUHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> (boot: BootInfo, generation: DebugQEMUFixedGeneration)? {
  guard let claim = DebugQEMUFixedGeneration.decode(block),
    case .success(let info) = detailedHandoff(
      block: block, at: address, map: map, at: mapAddress, ownershipEvidence: false,
      fixed: claim, currentTrain: currentTrain, trainHistory: trainHistory)
  else { return nil }
  return (info, claim)
}
