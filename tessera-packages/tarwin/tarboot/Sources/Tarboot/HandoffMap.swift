import KCore
import TarwinBoot

struct LoaderExtent {
  let base: UInt64
  let length: UInt64
  let kind: UInt32

  var valid: Bool {
    base > 0 && (base | length) & 4095 == 0 && validExtent(base, length: length)
  }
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
// entries. Adjacent, unrelated LoaderData pages never inherit either type.
private func handoffMapPass(
  _ regions: UnsafeBufferPointer<FirmwareRegion>, archive: LoaderExtent,
  handoff: LoaderExtent, into output: UnsafeMutableRawBufferPointer, write: Bool
) -> Int? {
  guard archive.valid, handoff.valid, archive.kind == 7, handoff.kind == 8,
    disjointHandoffRegions(regions, output)
  else { return nil }
  let first = archive.base < handoff.base ? archive : handoff
  let second = archive.base < handoff.base ? handoff : archive
  guard first.base + first.length <= second.base else { return nil }
  var pins = 0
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
    while pins < 2 {
      let pin = pins == 0 ? first : second
      if pin.base >= end { break }
      guard pin.base >= start, pin.length <= end - pin.base, r.type == 2, r.ordinaryWritableRAM,
        emit(start, pin.base, kind, r.attributes, &count),
        emit(pin.base, pin.base + pin.length, pin.kind, r.attributes, &count)
      else { return nil }
      pins += 1
      start = pin.base + pin.length
    }
    guard emit(start, end, kind, r.attributes, &count) else { return nil }
  }
  return pins == 2 ? count : nil
}

func writeHandoffMap(
  _ regions: UnsafeBufferPointer<FirmwareRegion>, archive: LoaderExtent,
  handoff: LoaderExtent, into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let count = handoffMapPass(
    regions, archive: archive, handoff: handoff, into: output, write: false),
    handoffMapPass(regions, archive: archive, handoff: handoff, into: output, write: true) == count
  else { return nil }
  return count
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  /// Finalize in the boot CPU's physical identity map after successful firmware
  /// exit. Both allocations are exclusive, disjoint from scratch and live until
  /// the kernel takes over. No executable mapping or signature claim is implied.
  @unsafe public func writeHandoff(
    _ initial: BootInfo, regions: UnsafeBufferPointer<FirmwareRegion>,
    storage: borrowing FirmwareBootServices.LoaderPages,
    archive: borrowing FirmwareBootServices.LoaderPages, archiveBytes: UInt64,
    debugFixedGeneration: DebugQEMUFixedGeneration? = nil, mapCapacity: Int? = nil
  ) -> Bool {
    guard storage.length >= 8192, storage.length <= UInt64(Int.max),
      let destination = UnsafeMutableRawPointer(bitPattern: UInt(storage.base)),
      archiveBytes > 0, archiveBytes <= archive.length,
      validExtent(storage.base, length: storage.length), validExtent(archive.base, length: archive.length),
      storage.base + storage.length <= archive.base || archive.base + archive.length <= storage.base,
      disjointHandoffRegions(
        regions, .init(start: destination, count: Int(storage.length)))
    else { return false }
    let capacity = mapCapacity ?? Int(storage.length) - 4096
    guard capacity >= 32, capacity <= Int(storage.length) - 4096 else { return false }
    let map = UnsafeMutableRawBufferPointer(start: destination.advanced(by: 4096), count: capacity)
    let archiveExtent = LoaderExtent(base: archive.base, length: archive.length, kind: 7)
    let handoffExtent = LoaderExtent(base: storage.base, length: storage.length, kind: 8)
    guard
      let n = handoffMapPass(
        regions, archive: archiveExtent, handoff: handoffExtent, into: map, write: false)
    else { return false }
    var info = initial
    info.bootSet = archive.base
    info.bootSetSize = archiveBytes
    info.mapAddress = storage.base + 4096
    info.mapCount = UInt64(n)
    guard validBootInfo(info), debugFixedGeneration == nil || info.security == 2 else { return false }
    if info.logSize != 0 {
      let end = info.logAddress + info.logSize
      guard (end <= storage.base || storage.base + storage.length <= info.logAddress),
        (end <= archive.base || archive.base + archive.length <= info.logAddress)
      else { return false }
      var covered = false
      for region in regions {
        let kind = region.bootMapKind(afterExit: false)
        if (kind == 1 || kind == 4 || kind == 5), info.logAddress >= region.base {
          let offset = info.logAddress - region.base
          if offset <= region.length && info.logSize <= region.length - offset { covered = true }
        }
      }
      guard covered else { return false }
    }
    guard
      handoffMapPass(regions, archive: archiveExtent, handoff: handoffExtent, into: map, write: true) == n
    else { return false }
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
    return true
  }
#endif
