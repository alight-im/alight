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

private func detailedHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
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

  var cursor = beginMemoryMap(info.mapCount, available: UInt64(map.count))
  var blockCoveredBytes: UInt64 = 0
  var mapCoveredBytes: UInt64 = 0
  var archiveCoveredBytes: UInt64 = 0
  var kernelCoveredBytes: UInt64 = 0
  var logCoveredBytes: UInt64 = 0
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

    switch UInt32(truncatingIfNeeded: flags) {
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
  }

  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  guard blockCoveredBytes == 4096 else { return .failure(.uncoveredBootInformationBlock) }
  guard mapCoveredBytes == mapBytes else { return .failure(.uncoveredMemoryMap) }
  guard archiveCoveredBytes == info.bootSetSize else { return .failure(.uncoveredBootSet) }
  guard kernelCoveredBytes == 4096 else { return .failure(.uncoveredKernelReservation) }
  guard info.logSize == 0 || logCoveredBytes == info.logSize else {
    return .failure(.uncoveredEventLog)
  }
  return .success(info)
}

/// Admit the physical handoff with exact structural failure evidence. The
/// caller supplies stable mappings from an independent authority. Never
/// dereference a pointer obtained from the block to validate it. Walk and
/// validate firmware tables, event log, framebuffer and kernel separately.
@unsafe public func admitHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, fixed: nil,
    currentTrain: nil, trainHistory: nil)
}

/// Checked form of `admitHandoff` that also rejects a producer train outside
/// the receiver's approved 52-train compatibility window.
@unsafe public func admitHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> Result<BootInfo, HandoffAdmissionFailure> {
  detailedHandoff(
    block: block, at: address, map: map, at: mapAddress, fixed: nil,
    currentTrain: currentTrain, trainHistory: trainHistory)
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
      block: block, at: address, map: map, at: mapAddress, fixed: claim,
      currentTrain: nil, trainHistory: nil)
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
      block: block, at: address, map: map, at: mapAddress, fixed: claim,
      currentTrain: currentTrain, trainHistory: trainHistory)
  else { return nil }
  return (info, claim)
}
