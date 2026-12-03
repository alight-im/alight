import KCore
import TarwinBoot
import TarwinImage
import TarwinMM

// Firmware's description of the machine and the device registers it names,
// as the stages after the memory stage reach them.

/// A device tree read in place through the direct map.
struct DirectMappedBytes: ByteSource {
  let base: UnsafePointer<UInt8>
  let count: UInt64
  func byteCount() -> UInt64 { count }
  func byteAt(_ offset: UInt64) -> UInt8 { offset < count ? base[Int(offset)] : 0 }
  func word(_ offset: UInt64) -> UInt32 {
    UInt32(byteAt(offset)) << 24 | UInt32(byteAt(offset + 1)) << 16
      | UInt32(byteAt(offset + 2)) << 8 | UInt32(byteAt(offset + 3))
  }
  /// A number of one or two cells.
  func cells(_ offset: UInt64, count: UInt64) -> UInt64 {
    count == 2 ? UInt64(word(offset)) << 32 | UInt64(word(offset + 4)) : UInt64(word(offset))
  }
  func matches(_ at: UInt64, _ length: UInt64, _ name: StaticString) -> Bool {
    guard length == UInt64(name.utf8CodeUnitCount) else { return false }
    var index: UInt64 = 0
    while index < length {
      if byteAt(at + index) != name.utf8Start[Int(index)] { return false }
      index += 1
    }
    return true
  }
  /// Whether the string list of `length` bytes at `at` holds `name`.
  func lists(_ at: UInt64, _ length: UInt64, _ name: StaticString) -> Bool {
    var start: UInt64 = 0
    var index: UInt64 = 0
    while index < length {
      if byteAt(at + index) == 0 {
        if matches(at + start, index - start, name) { return true }
        start = index + 1
      }
      index += 1
    }
    return false
  }
}

/// The device tree the boot information block names, when it is one.
func deviceTree(info: BootInfo, layout: KernelStartupLayout) -> DirectMappedBytes? {
  guard info.deviceTree != 0, let virtual = layout.directMapAddress(physical: info.deviceTree),
    let base = UnsafePointer<UInt8>(bitPattern: UInt(virtual))
  else { return nil }
  // The header states the tree's size; nothing past it is read.
  let header = DirectMappedBytes(base: base, count: 8)
  guard header.word(0) == 0xd00d_feed, header.word(4) >= 40 else { return nil }
  return DirectMappedBytes(base: base, count: UInt64(header.word(4)))
}

/// The kernel's table format with leaves that map device registers:
/// writable, never executable, with the architecture's device attributes.
struct DeviceTables: KernelTableEncoding {
  let memory = ArchTables()
  var format: KernelTableFormat { memory.format }
  func table(_ physical: UInt64) -> UInt64 { memory.table(physical) }
  func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
    level == 0 ? archDeviceLeaf(physical) : 0
  }
  func child(_ entry: UInt64, level: Int) -> UInt64? { memory.child(entry, level: level) }
}

/// Map `bytes` of device registers at `physical` and return where. The
/// mappings are taken downward from the end of the randomized allocator
/// range, an unmapped page between one and the next, and are never removed.
func mapDeviceRegisters(
  _ record: UnsafeMutablePointer<BootRecord>, physical: UInt64, bytes: UInt64
) -> UInt64? {
  guard let layout = record.pointee.layout,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
  else { return nil }
  let page = layout.architecture.pageBytes
  let start = physical & ~(page - 1)
  guard bytes != 0, physical <= UInt64.max - bytes, physical + bytes <= UInt64.max - page else {
    return nil
  }
  let span = ((physical + bytes + page - 1) & ~(page - 1)) - start
  // The kernel heap grows up from the start of the range (HeapStage.swift).
  let floor = max(layout.base(.allocator), memory.pointee.heapEnd)
  let end =
    memory.pointee.nextDeviceEnd != 0
    ? memory.pointee.nextDeviceEnd : floor + layout.bytes(.allocator)
  guard end > floor, end - floor > span + page else { return nil }
  let virtual = end - span
  let storage = bootStorage()
  let info = record.pointee.info
  let toPhysical = info.kernelPhysical &- info.kernelVirtual
  guard memory.pointee.regions.permits(virtual, length: span, write: true, execute: false),
    let pool = UnsafeMutableRawPointer(bitPattern: UInt(storage.tables)),
    var tables = KernelBootTables(
      encoding: DeviceTables(),
      adopting: UnsafeMutableRawBufferPointer(
        start: pool, count: Int(storage.tablesEnd - storage.tables)),
      physical: storage.tables &+ toPhysical, usedPages: record.pointee.usedTablePages),
    tables.reachFrames(
      directMapBase: layout.directMapBase, physicalBytes: layout.directMapBytes)
  else { return nil }
  let mapped = tables.map(
    root: record.pointee.root, virtual: virtual, physical: start, bytes: span,
    protection: .data,
    tableFrame: {
      let table = memory.pointee.frames.allocate(cpu: 0, order: 0)
      return table.ok ? table.address : nil
    })
  record.pointee.usedTablePages = tables.usedPages
  guard mapped else { return nil }
  memory.pointee.nextDeviceEnd = virtual - page
  return virtual + (physical - start)
}
