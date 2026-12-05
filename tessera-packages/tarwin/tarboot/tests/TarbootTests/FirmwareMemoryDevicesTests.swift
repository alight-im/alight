import KCore
import TarwinBoot
import Testing

@testable import Tarboot

// Decision BO-083: installed memory on a UEFI machine is what the SMBIOS
// memory devices state, and never less than what the map describes.

private struct TestBytes: ByteSource {
  var bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private let mebibyte: UInt64 = 1 << 20
private let gibibyte: UInt64 = 1 << 30

/// One SMBIOS structure: a formatted area of `length` bytes and its strings.
private func structure(
  type: UInt8, length: Int, strings: [String] = [], _ fill: (inout [UInt8]) -> Void = { _ in }
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes[0] = type
  bytes[1] = UInt8(length)
  fill(&bytes)
  for string in strings { bytes += Array(string.utf8) + [0] }
  bytes += strings.isEmpty ? [0, 0] : [0]
  return bytes
}

private func put(_ value: UInt64, at offset: Int, size: Int, in bytes: inout [UInt8]) {
  for index in 0..<size { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

/// A memory device whose size field states `megabytes`.
private func device(megabytes: UInt64, strings: [String] = ["DIMM 0", "Bank"]) -> [UInt8] {
  structure(type: 17, length: 0x28, strings: strings) {
    if megabytes >= 0x7fff {
      put(0x7fff, at: 0x0c, size: 2, in: &$0)
      put(megabytes, at: 0x1c, size: 4, in: &$0)
    } else {
      put(megabytes, at: 0x0c, size: 2, in: &$0)
    }
    $0[0x12] = 0x1a
  }
}

private let endOfTable = structure(type: 127, length: 4)

private func stated(_ structures: [[UInt8]]) -> UInt64? {
  smbiosMemoryDeviceBytes(TestBytes(bytes: Array(structures.joined())))
}

@Test func memoryDevicesStateTheMemoryThatIsInstalled() {
  let firmware = structure(type: 0, length: 0x18, strings: ["Vendor", "1.0"])
  let array = structure(type: 16, length: 0x17)
  // Small and extended sizes, with other structures between them.
  #expect(
    stated([firmware, array, device(megabytes: 8192), device(megabytes: 8192), endOfTable])
      == 16 * gibibyte)
  #expect(stated([device(megabytes: 65536), endOfTable]) == 64 * gibibyte)
  #expect(stated([device(megabytes: 1), device(megabytes: 32766), endOfTable]) == 32767 * mebibyte)
  // A size in kilobytes.
  let kilobytes = structure(type: 17, length: 0x15) { put(0x8000 | 2048, at: 0x0c, size: 2, in: &$0) }
  #expect(stated([kilobytes, endOfTable]) == 2 * mebibyte)
  // A structure without strings is followed by two zero bytes alone.
  #expect(stated([device(megabytes: 4096, strings: []), endOfTable]) == 4 * gibibyte)
  // The table may end without an end-of-table structure, and what follows
  // one is not read.
  #expect(stated([device(megabytes: 4096)]) == 4 * gibibyte)
  #expect(stated([device(megabytes: 4096), endOfTable, device(megabytes: 4096)]) == 4 * gibibyte)
}

@Test func memoryDevicesThatProvideNoMemoryAreNotCounted() {
  let present = device(megabytes: 8192)
  let empty = device(megabytes: 0)
  let unknown = structure(type: 17, length: 0x28) { put(0xffff, at: 0x0c, size: 2, in: &$0) }
  // The extended size is absent from a structure too short to hold it.
  let short = structure(type: 17, length: 0x15) { put(0x7fff, at: 0x0c, size: 2, in: &$0) }
  let logicalStorage = structure(type: 17, length: 0x28) {
    put(8192, at: 0x0c, size: 2, in: &$0)
    $0[0x12] = 0x1f
  }
  func persistent(technology: UInt8, volatile: UInt64?) -> [UInt8] {
    structure(type: 17, length: volatile == nil ? 0x2a : 0x54) {
      put(0x7fff, at: 0x0c, size: 2, in: &$0)
      put(131072, at: 0x1c, size: 4, in: &$0)
      $0[0x28] = technology
      if let volatile { put(volatile, at: 0x34, size: 8, in: &$0) }
    }
  }
  #expect(
    stated([
      empty, unknown, short, logicalStorage, persistent(technology: 5, volatile: 0),
      persistent(technology: 7, volatile: nil), persistent(technology: 7, volatile: UInt64.max),
      present, endOfTable,
    ]) == 8 * gibibyte)
  // A part that is persistent memory counts for the volatile share it states.
  #expect(stated([persistent(technology: 6, volatile: 16 * gibibyte), endOfTable]) == 16 * gibibyte)
  // Sockets that are all empty state zero; a table without sockets states nothing.
  #expect(stated([empty, endOfTable]) == 0)
  #expect(stated([structure(type: 16, length: 0x17), endOfTable]) == nil)
  #expect(stated([]) == nil)
}

@Test func aDamagedStructureTableStatesNothing() {
  let good = device(megabytes: 8192)
  // A formatted area shorter than its header, or longer than the table.
  var tiny = good
  tiny[1] = 3
  #expect(stated([tiny, endOfTable]) == nil)
  var long = good
  long[1] = 0xff
  #expect(stated([long]) == nil)
  // Strings that never end.
  #expect(stated([Array(good.dropLast())]) == nil)
  #expect(stated([good, [17, 0x28, 0]]) == nil)
}

/// A 64-bit or 32-bit entry point for a table at `address`.
private func entryPoint(wide: Bool, address: UInt64, length: UInt64) -> [UInt8] {
  var bytes: [UInt8]
  func seal(_ from: Int, _ count: Int, _ at: Int) {
    bytes[at] = 0
    bytes[at] = 0 &- bytes[from..<from + count].reduce(0, &+)
  }
  if wide {
    bytes = Array("_SM3_".utf8) + [UInt8](repeating: 0, count: 0x13)
    bytes[6] = 0x18
    bytes[7] = 3
    put(length, at: 0x0c, size: 4, in: &bytes)
    put(address, at: 0x10, size: 8, in: &bytes)
    seal(0, 0x18, 5)
  } else {
    bytes = Array("_SM_".utf8) + [UInt8](repeating: 0, count: 0x1b)
    bytes[5] = 0x1f
    bytes[6] = 2
    bytes.replaceSubrange(0x10..<0x15, with: Array("_DMI_".utf8))
    put(length, at: 0x16, size: 2, in: &bytes)
    put(address, at: 0x18, size: 4, in: &bytes)
    seal(0x10, 0x0f, 0x15)
    seal(0, 0x1f, 4)
  }
  return bytes
}

@Test func entryPointsNameTheirStructureTable() throws {
  for wide in [true, false] {
    let entry = entryPoint(wide: wide, address: 0x7f00_0000, length: 0x400)
    let table = try #require(smbiosStructureTable(TestBytes(bytes: entry)))
    #expect(table.address == 0x7f00_0000 && table.length == 0x400)
    // Any changed byte fails a checksum or the anchor.
    for index in entry.indices {
      var changed = entry
      changed[index] ^= 0x10
      let read = smbiosStructureTable(TestBytes(bytes: changed))
      #expect(read == nil || (read! == table))
      if index < 4 || index == 0x10 { #expect(read == nil) }
    }
    #expect(smbiosStructureTable(TestBytes(bytes: Array(entry.dropLast()))) == nil)
    #expect(
      smbiosStructureTable(TestBytes(bytes: entryPoint(wide: wide, address: 0, length: 0x400)))
        == nil)
    #expect(
      smbiosStructureTable(
        TestBytes(bytes: entryPoint(wide: wide, address: 0x7f00_0000, length: 0))) == nil)
  }
  #expect(
    smbiosStructureTable(
      TestBytes(bytes: entryPoint(wide: true, address: UInt64.max - 0x100, length: 0x400))) == nil)
}

@Test func installedMemoryIsTheMemoryDevicesAndNeverLessThanTheMap() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 8192)
  let base = UInt64(UInt(bitPattern: memory))
  func write(_ bytes: [UInt8], at offset: Int) {
    bytes.withUnsafeBytes { memory.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
  }
  let table = Array([device(megabytes: 8192), device(megabytes: 8192), endOfTable].joined())
  write(table, at: 4096)
  write(entryPoint(wide: true, address: base + 4096, length: UInt64(table.count)), at: 0)
  // Firmware keeps 64 MiB of the 16 GiB to itself: the map describes less.
  let described = 16 * gibibyte - 64 * mebibyte
  func installed(
    _ locations: FirmwareTableLocations, tableType: UInt32 = 6, described: UInt64 = described
  ) -> UInt64 {
    // The fake machine is built around the allocation itself so the memory
    // inventory is sorted and non-overlapping wherever the host places it.
    // Only the SMBIOS entry and table extents are real memory and read; the
    // remaining extents are never dereferenced, their kinds and lengths are
    // the whole of their evidence.
    let memoryBase = base + 3 * 4096
    let regions = [
      FirmwareRegion(base: base, length: 4096, type: 6, attributes: 0),
      FirmwareRegion(base: base + 4096, length: 4096, type: tableType, attributes: 0),
      FirmwareRegion(base: memoryBase, length: described - 8192, type: 7, attributes: 0),
      // Reserved address space and a device window are not memory.
      FirmwareRegion(base: memoryBase + described, length: 4 * gibibyte, type: 0, attributes: 0),
      FirmwareRegion(base: memoryBase + described + 4 * gibibyte, length: gibibyte, type: 11, attributes: 0),
    ]
    return regions.withUnsafeBufferPointer { firmwareInstalledMemoryBytes(locations, in: $0) }
  }
  let wide = FirmwareTableLocations(rsdp: 1, deviceTree: 0, finalEvents: 0, smbios3: base)
  #expect(installed(wide) == 16 * gibibyte)
  // Without a table, or with one outside readable firmware data, the map is
  // all there is.
  let none = FirmwareTableLocations(rsdp: 1, deviceTree: 0, finalEvents: 0)
  #expect(installed(none) == described)
  #expect(installed(wide, tableType: 7) < 16 * gibibyte)
  #expect(installed(wide, tableType: 11) < 16 * gibibyte)
  // Memory devices that state less than the map describes do not lower it.
  #expect(installed(wide, described: 32 * gibibyte) == 32 * gibibyte)

  // The 32-bit entry point is read where there is no usable 64-bit one.
  guard base + 8192 <= UInt64(UInt32.max) else { return }
  write(entryPoint(wide: false, address: base + 4096, length: UInt64(table.count)), at: 256)
  let narrow = FirmwareTableLocations(
    rsdp: 1, deviceTree: 0, finalEvents: 0, smbios: base + 256)
  #expect(installed(narrow) == 16 * gibibyte)
  memory.storeBytes(of: 0, toByteOffset: 0, as: UInt8.self)
  let both = FirmwareTableLocations(
    rsdp: 1, deviceTree: 0, finalEvents: 0, smbios3: base, smbios: base + 256)
  #expect(installed(both) == 16 * gibibyte)
}
