import KCore
import TarwinBoot

// Installed memory on a UEFI machine (Tarwin.md section 5.2; decision
// BO-083). The firmware memory map describes the memory firmware hands out,
// not the memory that is installed: what firmware keeps for itself as
// `EfiReservedMemoryType` (a framebuffer, a management engine's share) is in
// no descriptor that can be told from reserved address space. The SMBIOS
// memory devices (type 17) state what is installed, so the count is theirs
// where firmware publishes them, and never less than what the map describes
// as memory.

/// Bytes of memory the map describes: every region that is memory (not a
/// device window, not reserved or unusable address space, not persistent
/// memory).
public func firmwareMapMemoryBytes(_ regions: UnsafeBufferPointer<FirmwareRegion>) -> UInt64 {
  var total: UInt64 = 0
  for region in regions {
    switch region.type {
    case 1...7, 9, 10:
      let (sum, overflow) = total.addingReportingOverflow(region.length)
      total = overflow ? UInt64.max : sum
    default: break
    }
  }
  return total
}

/// Volatile bytes one SMBIOS memory device (type 17) of `length` formatted
/// bytes at `at` provides. An empty socket, an unknown size and a part that
/// is storage, not memory, provide none.
private func memoryDeviceBytes<S: ByteSource>(_ table: S, at: UInt64, length: UInt64) -> UInt64 {
  guard length >= 0x0e else { return 0 }
  // Memory type 0x1f is a logical non-volatile device; technologies 5 to 7
  // (NVDIMM-F, NVDIMM-P, Intel Optane persistent memory) are memory only by
  // the volatile size they state.
  if length >= 0x13, table.byteAt(at + 0x12) == 0x1f { return 0 }
  if length >= 0x29, (5...7).contains(table.byteAt(at + 0x28)) {
    guard length >= 0x3c else { return 0 }
    let volatile = little(table, at: at + 0x34, bytes: 8)
    return volatile == UInt64.max ? 0 : volatile
  }
  let size = little(table, at: at + 0x0c, bytes: 2)
  switch size {
  case 0, 0xffff: return 0
  case 0x7fff:
    guard length >= 0x20 else { return 0 }
    return (little(table, at: at + 0x1c, bytes: 4) & 0x7fff_ffff) << 20
  default:
    return size & 0x8000 != 0 ? (size & 0x7fff) << 10 : size << 20
  }
}

/// Bytes of memory the memory devices of an SMBIOS structure table state,
/// or nil when the table is damaged (a structure that runs off its end or
/// has no terminator) or holds no memory device. The table is read up to its
/// end-of-table structure (type 127) or its last byte.
public func smbiosMemoryDeviceBytes<S: ByteSource>(_ table: S) -> UInt64? {
  let end = table.byteCount()
  var at: UInt64 = 0
  var total: UInt64 = 0
  var devices = false
  while at < end {
    guard end - at >= 4 else { return nil }
    let type = table.byteAt(at)
    let length = UInt64(table.byteAt(at + 1))
    guard length >= 4, length <= end - at else { return nil }
    if type == 127 { break }
    if type == 17 {
      devices = true
      let (sum, overflow) = total.addingReportingOverflow(
        memoryDeviceBytes(table, at: at, length: length))
      total = overflow ? UInt64.max : sum
    }
    // The strings behind the formatted area end with two zero bytes.
    var next = at + length
    while true {
      guard end - next >= 2 else { return nil }
      if table.byteAt(next) == 0, table.byteAt(next + 1) == 0 { break }
      next += 1
    }
    at = next + 2
  }
  return devices ? total : nil
}

/// Where an SMBIOS entry point says its structure table is: the 64-bit
/// entry point (`_SM3_`, whose length is the table's maximum size) or the
/// 32-bit one (`_SM_` with its `_DMI_` half). Nil for anything else or a
/// failed checksum.
public func smbiosStructureTable<S: ByteSource>(_ entry: S) -> (address: UInt64, length: UInt64)? {
  func sums(_ from: UInt64, _ count: UInt64) -> Bool {
    var sum: UInt8 = 0
    for index in 0..<count { sum &+= entry.byteAt(from + index) }
    return sum == 0
  }
  let available = entry.byteCount()
  guard available >= 0x18 else { return nil }
  var result: (address: UInt64, length: UInt64)?
  if little(entry, at: 0, bytes: 5) == 0x5f_334d_535f {
    let length = UInt64(entry.byteAt(6))
    guard length >= 0x18, length <= available, sums(0, length) else { return nil }
    result = (little(entry, at: 0x10, bytes: 8), little(entry, at: 0x0c, bytes: 4))
  } else if little(entry, at: 0, bytes: 4) == 0x5f4d_535f {
    // Version 2.1 firmware states 0x1e for the 0x1f bytes it has.
    let length = UInt64(entry.byteAt(5))
    guard length >= 0x1e, available >= 0x1f, length <= available, sums(0, length),
      little(entry, at: 0x10, bytes: 5) == 0x5f_494d_445f, sums(0x10, 0x0f)
    else { return nil }
    result = (little(entry, at: 0x18, bytes: 4), little(entry, at: 0x16, bytes: 2))
  }
  guard let result, result.address != 0, result.length != 0,
    validExtent(result.address, length: result.length)
  else { return nil }
  return result
}

/// Bytes of memory firmware's SMBIOS memory devices state, or nil when
/// firmware publishes no SMBIOS table, or one that is damaged, lies outside
/// one readable region of the map, or names no memory device. The 64-bit
/// entry point is read first.
public func firmwareMemoryDeviceBytes(
  _ locations: FirmwareTableLocations, in map: UnsafeBufferPointer<FirmwareRegion>
) -> UInt64? {
  func devices(_ entry: UInt64) -> UInt64? {
    guard entry != 0, let header = view(entry, acpi: false, in: map),
      let table = smbiosStructureTable(header),
      let bytes = view(table.address, acpi: false, in: map), bytes.length >= table.length
    else { return nil }
    return smbiosMemoryDeviceBytes(TableBytes(data: bytes.data, length: table.length))
  }
  return devices(locations.smbios3) ?? devices(locations.smbios)
}

/// Installed memory for the admission of section 5.2 (decision BO-083): what
/// the SMBIOS memory devices state, and never less than the memory the map
/// describes.
public func firmwareInstalledMemoryBytes(
  _ locations: FirmwareTableLocations, in map: UnsafeBufferPointer<FirmwareRegion>
) -> UInt64 {
  max(firmwareMapMemoryBytes(map), firmwareMemoryDeviceBytes(locations, in: map) ?? 0)
}
