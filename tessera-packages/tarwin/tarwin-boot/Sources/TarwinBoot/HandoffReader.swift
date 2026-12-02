import KCore

/// Decode the physical handoff and cross-check the location of the block, map
/// and archive in it. The caller supplies stable mappings from an independent
/// authority. Never dereference a pointer obtained from the block to validate it.
/// Walk and validate firmware tables, event log, framebuffer and kernel separately.
@unsafe public func readHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> BootInfo? {
  validatedHandoff(
    block: block, at: address, map: map, at: mapAddress, fixed: nil,
    currentTrain: nil, trainHistory: nil)
}

/// Decode the physical handoff and reject a producer train outside the
/// receiver's approved 52-train compatibility window. This is the checked form
/// kernel composition uses; the four-argument entry point exists only for
/// composition code that has already performed the same check as part of
/// authenticating the boot chain.
@unsafe public func readHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  currentTrain: TarwinTrainVersion, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> BootInfo? {
  validatedHandoff(
    block: block, at: address, map: map, at: mapAddress, fixed: nil,
    currentTrain: currentTrain, trainHistory: trainHistory)
}

/// Only for an independently selected, non-restorable debug QEMU profile.
/// The TBIB carries the ID, never the authority to select that profile.
@unsafe public func readFixedDebugQEMUHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> (boot: BootInfo, generation: DebugQEMUFixedGeneration)? {
  guard let claim = DebugQEMUFixedGeneration.decode(block),
    let info = validatedHandoff(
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
    let info = validatedHandoff(
      block: block, at: address, map: map, at: mapAddress, fixed: claim,
      currentTrain: currentTrain, trainHistory: trainHistory)
  else { return nil }
  return (info, claim)
}

private func validatedHandoff(block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64, fixed: DebugQEMUFixedGeneration?,
  currentTrain: TarwinTrainVersion?, trainHistory: UnsafeBufferPointer<TarwinTrainVersion>?
) -> BootInfo? {
  guard address != 0, block.count >= 4096, validBootMapping(block), validBootMapping(map),
    bootBlockFits(address, capacity: UInt64(block.count))
  else { return nil }
  var state = beginBootInfo(address, capacity: 4096)
  for i in 0..<4096 {
    let byte: UInt8
    if fixed != nil && i == 7 { byte = 1 }
    else if fixed != nil && (216..<240).contains(i) { byte = 0 }
    else { byte = block[i] }
    guard acceptBootByte(&state, byte: byte) else { return nil }
  }
  guard let info = state.decoded, info.mapAddress == mapAddress,
    info.mapCount <= UInt64(map.count / 32),
    address + 4096 <= mapAddress || mapAddress + info.mapCount * 32 <= address
  else { return nil }
  if let currentTrain, let trainHistory {
    guard bootTrainAccepted(
      producerYear: info.year, producerMonth: info.month, producerWeek: info.week,
      current: currentTrain, history: trainHistory)
    else { return nil }
  }
  var cursor = beginMemoryMap(info.mapCount, available: UInt64(map.count))
  var blockCovered = false
  var mapCovered = false
  var archiveCovered = false
  var kernelCovered = false
  var logCovered = info.logAddress == 0 && info.logSize == 0
  for i in 0..<Int(info.mapCount) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: i * 32 + offset, as: UInt64.self))
    }
    let start = word(0)
    let length = word(8)
    let flags = word(16)
    guard
      acceptRegion(
        &cursor, base: start, length: length, typeAndAttributes: flags, reserved: word(24))
    else { return nil }
    func covers(_ base: UInt64, _ bytes: UInt64) -> Bool {
      base >= start && base - start <= length && bytes <= length - (base - start)
    }
    switch UInt32(truncatingIfNeeded: flags) {
    case 1:
      // The kernel extent is reserved memory and is nonempty and page
      // rounded. TBIB does not carry its length, but the first 4 KiB at
      // the physical base is necessarily inside it on every architecture.
      kernelCovered = kernelCovered || covers(info.kernelPhysical, 4096)
      if info.logSize > 0 && covers(info.logAddress,info.logSize) { logCovered = true }
    case 4, 5:
      if info.logSize > 0 && covers(info.logAddress,info.logSize) { logCovered = true }
    case 7: archiveCovered = archiveCovered || covers(info.bootSet, info.bootSetSize)
    case 8:
      blockCovered = blockCovered || covers(address, 4096)
      mapCovered = mapCovered || covers(mapAddress, info.mapCount * 32)
    default: break
    }
  }
  return completeMemoryMap(cursor) && blockCovered && mapCovered && archiveCovered
    && kernelCovered && logCovered ? info : nil
}
