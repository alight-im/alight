import KCore
import TarwinBoot

struct LoaderExtent {
  let base: UInt64
  let length: UInt64
  let kind: UInt32

  var valid: Bool {
    (base | length) & 4095 == 0 && validExtent(base, length: length)
  }
}

private func beforeLoaderExtent(_ a: LoaderExtent, _ b: LoaderExtent) -> Bool {
  a.base < b.base
}

private func disjointHandoffRegions(
  _ regions: UnsafeBufferPointer<FirmwareRegion>, _ output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard regions.count <= Int.max / MemoryLayout<FirmwareRegion>.stride else { return false }
  let regionSize = UInt(regions.count * MemoryLayout<FirmwareRegion>.stride)
  if regionSize == 0 || output.isEmpty { return true }
  guard let regionBase = regions.baseAddress, let outputBase = output.baseAddress else { return false }
  let start = UInt(bitPattern: regionBase), destination = UInt(bitPattern: outputBase)
  let outputSize = UInt(output.count)
  guard regionSize <= UInt.max - start, outputSize <= UInt.max - destination else { return false }
  return start + regionSize <= destination || destination + outputSize <= start
}

// Only exact, held EFI reservations become typed boot information or boot-set
// entries, and only the exact measured kernel reservation becomes reserved
// memory. Adjacent, unrelated LoaderData pages never inherit any of those
// types. A reservation may cross firmware memory-map descriptor boundaries:
// ownership is the contiguous cover of LoaderData pieces, never one descriptor
// (decision BO-101). The panic record region, when the machine has one, is
// the fourth such reservation (decision BO-081).
private func piecewiseHandoffCoverage(
  base: UInt64, length: UInt64, in regions: UnsafeBufferPointer<FirmwareRegion>,
  admitted: (FirmwareRegion) -> Bool
) -> Bool {
  guard validExtent(base, length: length) else { return false }
  var position = base
  let end = base + length
  for region in regions {
    guard validExtent(region.base, length: region.length) else { return false }
    let regionEnd = region.base + region.length
    if regionEnd <= position { continue }
    // Sorted, disjoint input makes a base beyond the position a hole in the
    // cover. Ownership may be piecewise, but every piece must be admitted.
    guard region.base <= position, admitted(region) else { return false }
    position = regionEnd
    if position >= end { return true }
  }
  return false
}

func piecewiseLoaderDataCoverage(
  base: UInt64, length: UInt64, in regions: UnsafeBufferPointer<FirmwareRegion>
) -> Bool {
  piecewiseHandoffCoverage(base: base, length: length, in: regions) {
    $0.type == 2 && $0.ordinaryWritableRAM
  }
}

private func loaderDataCoverage(
  _ pin: LoaderExtent, in regions: UnsafeBufferPointer<FirmwareRegion>
) -> Bool {
  piecewiseLoaderDataCoverage(base: pin.base, length: pin.length, in: regions)
}

private func eventLogCoverage(
  base: UInt64, length: UInt64, in regions: UnsafeBufferPointer<FirmwareRegion>
) -> Bool {
  piecewiseHandoffCoverage(base: base, length: length, in: regions) {
    let kind = $0.bootMapKind(afterExit: false)
    return kind == 1 || kind == 4 || kind == 5
  }
}

/// A byte-granular physical object named by TBIB. Unlike the loader pins,
/// these objects need not be page-aligned; their ownership is still exact.
private struct PublishedObjectExtent {
  let base: UInt64
  let length: UInt64
}

private func publishedObject(_ extent: LoaderExtent) -> PublishedObjectExtent {
  PublishedObjectExtent(base: extent.base, length: extent.length)
}

private func disjointPublishedObjects(_ a: PublishedObjectExtent, _ b: PublishedObjectExtent) -> Bool {
  a.base + a.length <= b.base || b.base + b.length <= a.base
}

private func disjointFromPinnedObjects(
  _ object: PublishedObjectExtent, archive: LoaderExtent, handoff: LoaderExtent,
  kernel: LoaderExtent, panicRecord: LoaderExtent?
) -> Bool {
  guard disjointPublishedObjects(object, publishedObject(archive)),
    disjointPublishedObjects(object, publishedObject(handoff)),
    disjointPublishedObjects(object, publishedObject(kernel))
  else { return false }
  if let panicRecord, !disjointPublishedObjects(object, publishedObject(panicRecord)) {
    return false
  }
  return true
}

private func firmwareTableObject(
  base: UInt64, alignment: UInt64, length: UInt64,
  in regions: UnsafeBufferPointer<FirmwareRegion>
) -> PublishedObjectExtent? {
  guard base != 0, alignedTo(base, alignment: alignment),
    piecewiseHandoffCoverage(base: base, length: length, in: regions, admitted: { $0.firmwareTableBacking })
  else { return nil }
  return PublishedObjectExtent(base: base, length: length)
}

private func publishedFramebufferObject(_ info: BootInfo) -> PublishedObjectExtent? {
  guard let framebuffer = describedFramebuffer(info) else { return nil }
  return PublishedObjectExtent(base: framebuffer.base, length: UInt64(framebuffer.mode.byteCount))
}

private func overlapsUsableMemory(
  _ object: PublishedObjectExtent, in regions: UnsafeBufferPointer<FirmwareRegion>
) -> Bool {
  let objectEnd = object.base + object.length
  for region in regions {
    guard validExtent(region.base, length: region.length) else { return true }
    let regionEnd = region.base + region.length
    if object.base < regionEnd && region.base < objectEnd,
      region.bootMapKind(afterExit: false) == 0
    {
      return true
    }
  }
  return false
}

private func handoffMapPass(
  _ regions: UnsafeBufferPointer<FirmwareRegion>, archive: LoaderExtent,
  handoff: LoaderExtent, kernel: LoaderExtent, panicRecord: LoaderExtent?,
  into output: UnsafeMutableRawBufferPointer, write: Bool
) -> Int? {
  guard archive.valid, handoff.valid, kernel.valid,
    archive.kind == 7, handoff.kind == 8, kernel.kind == 1,
    archive.base != 0, handoff.base != 0,
    panicRecord == nil
      || (panicRecord!.valid && panicRecord!.kind == 9 && panicRecord!.base != 0),
    disjointHandoffRegions(regions, output)
  else { return nil }

  var pins = InlineArray<4, LoaderExtent>(repeating: archive)
  pins[1] = handoff
  pins[2] = kernel
  var pinCount = 3
  if let panicRecord {
    pins[3] = panicRecord
    pinCount = 4
  }
  for i in 1..<pinCount {
    var j = i
    while j > 0, beforeLoaderExtent(pins[j], pins[j - 1]) {
      let value = pins[j]
      pins[j] = pins[j - 1]
      pins[j - 1] = value
      j -= 1
    }
  }
  for i in 1..<pinCount {
    guard pins[i - 1].base + pins[i - 1].length <= pins[i].base else { return nil }
  }
  for i in 0..<pinCount {
    guard loaderDataCoverage(pins[i], in: regions) else { return nil }
  }

  var pinIndex = 0
  var count = 0
  var last: UInt64 = 0
  func emit(_ start: UInt64, _ end: UInt64, _ kind: UInt32, _ attributes: UInt64, _ count: inout Int) -> Bool {
    if start == end { return true }
    guard count < output.count / 32 else { return false }
    if write {
      let entry = PhysicalRegion(
        base: start, length: end - start, kind: kind,
        attributes: UInt32(truncatingIfNeeded: attributes))
      for i in 0..<32 { output[count * 32 + i] = regionByte(entry, offset: UInt64(i)) }
    }
    count += 1
    return true
  }
  for r in regions {
    guard validExtent(r.base, length: r.length), last <= r.base else { return nil }
    let end = r.base + r.length
    last = end
    var start = r.base
    // Do not release firmware boot services, stack, FDT or loader storage
    // while they are still being used in the handoff identity mapping.
    let kind = r.bootMapKind(afterExit: false)
    while pinIndex < pinCount {
      let pin = pins[pinIndex]
      if pin.base >= end { break }
      let pinEnd = pin.base + pin.length
      if pinEnd <= r.base { return nil }
      let segmentStart = pin.base < start ? start : pin.base
      let segmentEnd = pinEnd < end ? pinEnd : end
      guard segmentStart < segmentEnd, r.type == 2, r.ordinaryWritableRAM,
        emit(start, segmentStart, kind, r.attributes, &count),
        emit(segmentStart, segmentEnd, pin.kind, r.attributes, &count)
      else { return nil }
      start = segmentEnd
      if segmentEnd == pinEnd { pinIndex += 1 }
      if start == end { break }
    }
    guard emit(start, end, kind, r.attributes, &count) else { return nil }
  }
  return pinIndex == pinCount ? count : nil
}

func writeHandoffMap(
  _ regions: UnsafeBufferPointer<FirmwareRegion>, archive: LoaderExtent,
  handoff: LoaderExtent, kernel: LoaderExtent, panicRecord: LoaderExtent? = nil,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let count = handoffMapPass(
    regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panicRecord,
    into: output, write: false),
    handoffMapPass(
      regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panicRecord,
      into: output, write: true) == count
  else { return nil }
  return count
}

struct WrittenHandoff {
  let info: BootInfo
  let mapCount: Int
}

/// Atomic-in-composition writer for one Appendix A.1 block followed by its
/// serialized memory map. `handoffMemory` is the exact writable identity-mapped
/// bytes beginning at `handoffPhysicalBase`. The first pass proves capacity,
/// ownership and extents before any output byte changes; the magic byte of the
/// TBIB is written last. `panicRecord` is the panic record region the map
/// names, when the machine has one; offset 208 of `initial` is then either
/// zero or that region's address (decision BO-081).
func writeCompleteHandoff(
  _ initial: BootInfo,
  regions: UnsafeBufferPointer<FirmwareRegion>,
  handoffMemory: UnsafeMutableRawBufferPointer,
  handoffPhysicalBase: UInt64,
  archive: LoaderExtent,
  archiveBytes: UInt64,
  kernel: LoaderExtent,
  panicRecord: LoaderExtent? = nil,
  debugFixedGeneration: DebugQEMUFixedGeneration? = nil,
  mapCapacity: Int? = nil
) -> WrittenHandoff? {
  let handoff = LoaderExtent(
    base: handoffPhysicalBase, length: UInt64(handoffMemory.count), kind: 8)
  guard handoffMemory.count >= 8192,
    archiveBytes > 0, archiveBytes <= archive.length,
    archive.valid, handoff.valid, kernel.valid,
    initial.kernelPhysical == kernel.base,
    initial.panicRecord == 0 || initial.panicRecord == panicRecord?.base,
    let destination = handoffMemory.baseAddress,
    disjointHandoffRegions(regions, handoffMemory)
  else { return nil }

  let capacity = mapCapacity ?? handoffMemory.count - 4096
  guard capacity >= 32, capacity <= handoffMemory.count - 4096 else { return nil }
  let map = UnsafeMutableRawBufferPointer(
    start: destination.advanced(by: 4096), count: capacity)
  guard
    let count = handoffMapPass(
      regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panicRecord,
      into: map, write: false)
  else { return nil }

  var info = initial
  info.bootSet = archive.base
  info.bootSetSize = archiveBytes
  info.mapAddress = handoff.base + 4096
  info.mapCount = UInt64(count)
  guard validBootInfo(info), debugFixedGeneration == nil || info.security == 2 else { return nil }

  // The block, map, archive, kernel, panic region, framebuffer aperture,
  // event log and every firmware-table structural prefix are independent
  // physical objects. Byte overlap between any two is impossible ownership
  // evidence even when one broad reserved descriptor backs both (BO-101).
  var additionalObjects = InlineArray<5, PublishedObjectExtent>(
    repeating: PublishedObjectExtent(base: 1, length: 1))
  var additionalCount = 0
  func addAdditionalObject(_ object: PublishedObjectExtent) -> Bool {
    guard validExtent(object.base, length: object.length),
      disjointFromPinnedObjects(
        object, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panicRecord)
    else { return false }
    for index in 0..<additionalCount
    where !disjointPublishedObjects(object, additionalObjects[index]) {
      return false
    }
    guard additionalCount < 5 else { return false }
    additionalObjects[additionalCount] = object
    additionalCount += 1
    return true
  }

  if info.logSize != 0 {
    let log = PublishedObjectExtent(base: info.logAddress, length: info.logSize)
    guard addAdditionalObject(log),
      eventLogCoverage(base: info.logAddress, length: info.logSize, in: regions)
    else { return nil }
  }

  if info.framebuffer == 0 {
    guard info.width == 0, info.height == 0, info.stride == 0, info.format == 0
    else { return nil }
  } else {
    guard let framebuffer = publishedFramebufferObject(info),
      !overlapsUsableMemory(framebuffer, in: regions), addAdditionalObject(framebuffer)
    else { return nil }
  }

  if info.rsdp != 0 {
    guard let table = firmwareTableObject(base: info.rsdp, alignment: 16, length: 36, in: regions),
      addAdditionalObject(table)
    else { return nil }
  }
  if info.deviceTree != 0 {
    guard let table = firmwareTableObject(base: info.deviceTree, alignment: 8, length: 40, in: regions),
      addAdditionalObject(table)
    else { return nil }
  }
  if info.uefiTable != 0 {
    guard let table = firmwareTableObject(base: info.uefiTable, alignment: 8, length: 120, in: regions),
      addAdditionalObject(table)
    else { return nil }
  }

  guard
    handoffMapPass(
      regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panicRecord,
      into: map, write: true) == count
  else { return nil }
  let block = UnsafeMutableRawBufferPointer(start: destination, count: 4096)
  block[0] = 0
  for i in 1..<4096 {
    if let debugFixedGeneration {
      block[i] = bootInfoByte(info, debugGeneration: debugFixedGeneration, offset: UInt64(i))
    } else {
      block[i] = bootInfoByte(info, offset: UInt64(i))
    }
  }
  block[0] = bootInfoByte(info, offset: 0)
  return WrittenHandoff(info: info, mapCount: count)
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  /// Finalize in the boot CPU's physical identity map after successful firmware
  /// exit. The handoff, boot-set archive and exact measured-kernel allocations
  /// are exclusive, pairwise disjoint and live until the kernel takes over. No
  /// executable mapping or signature claim is implied. The kernel reservation
  /// is published as reserved memory: Appendix A.1 has no kernel-specific type,
  /// and marking any of it usable would let the kernel allocator reuse the
  /// image under execution. `panicRecord` is the region the machine keeps for
  /// the kernel's panic record (decision BO-081); it is published with the
  /// map's panic-record type, and offset 208 of the block must then be either
  /// zero or exactly its base.
  @unsafe public func writeHandoff(
    _ initial: BootInfo, regions: UnsafeBufferPointer<FirmwareRegion>,
    storage: borrowing FirmwareBootServices.LoaderPages,
    archive: borrowing FirmwareBootServices.LoaderPages, archiveBytes: UInt64,
    kernel: borrowing FirmwareBootServices.LoaderPages,
    panicRecord: KernelPhysicalAllocation? = nil,
    debugFixedGeneration: DebugQEMUFixedGeneration? = nil, mapCapacity: Int? = nil
  ) -> Bool {
    guard storage.length <= UInt64(Int.max),
      validUEFIHandoffFirmwareTables(initial),
      let destination = UnsafeMutableRawPointer(bitPattern: UInt(storage.base))
    else { return false }
    return writeCompleteHandoff(
      initial,
      regions: regions,
      handoffMemory: .init(start: destination, count: Int(storage.length)),
      handoffPhysicalBase: storage.base,
      archive: LoaderExtent(base: archive.base, length: archive.length, kind: 7),
      archiveBytes: archiveBytes,
      kernel: LoaderExtent(base: kernel.base, length: kernel.length, kind: 1),
      panicRecord: panicRecord.map { LoaderExtent(base: $0.base, length: $0.length, kind: 9) },
      debugFixedGeneration: debugFixedGeneration,
      mapCapacity: mapCapacity) != nil
  }
#endif
