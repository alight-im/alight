import KCore

// The identity map tarboot hands an x64 kernel (Tarwin.md section 6.6:
// "paging on with an identity map of the loaded images and the boot
// information block"; decision BO-069).
//
// Firmware's own tables live in memory the kernel is free to reclaim, and
// may be five-level. tarboot therefore builds a four-level map of its own in
// loader pages: every address below `top` translates to itself through
// 2 MiB leaves, writable and executable, supervisor only. `top` is rounded
// up to 1 GiB, the span of one leaf table.

private let leafSpan = UInt64(1) << 21
private let directorySpan = UInt64(1) << 30
private let pointerSpan = UInt64(1) << 39
/// Four-level translation reaches 2^48 addresses; an identity map can use
/// the lower canonical half only.
private let x64IdentityLimit = UInt64(1) << 47

/// Number of 4 KiB table pages `buildX64IdentityMap` needs for `[0, top)`:
/// one root, one pointer table per 512 GiB and one leaf table per 1 GiB.
/// Nil when `top` is zero or beyond what an identity map can reach.
public func x64IdentityMapTablePages(top: UInt64) -> UInt64? {
  guard top > 0, top <= x64IdentityLimit else { return nil }
  let directories = (top + directorySpan - 1) / directorySpan
  let pointers = (top + pointerSpan - 1) / pointerSpan
  return 1 + pointers + directories
}

/// Fill `tables` with a four-level identity map of `[0, top)` and return the
/// physical address of its root, the value for CR3.
///
/// `tables` is exclusively owned loader memory that starts at physical
/// address `physical` (4 KiB aligned) and holds at least
/// `x64IdentityMapTablePages(top:)` pages; it is overwritten whole. Nothing
/// outside it is written, and the processor is not touched.
public func buildX64IdentityMap(
  tables: UnsafeMutableRawBufferPointer, physical: UInt64, top: UInt64
) -> UInt64? {
  guard let pages = x64IdentityMapTablePages(top: top),
    physical & 4095 == 0, physical <= x64IdentityLimit,
    pages <= UInt64(tables.count) / 4096,
    pages * 4096 <= x64IdentityLimit - physical
  else { return nil }
  let directories = (top + directorySpan - 1) / directorySpan
  let pointers = (top + pointerSpan - 1) / pointerSpan
  let used = Int(pages * 4096)
  UnsafeMutableRawBufferPointer(rebasing: tables[..<used])
    .initializeMemory(as: UInt8.self, repeating: 0)
  func store(_ entry: UInt64, page: UInt64, index: UInt64) {
    tables.storeBytes(
      of: entry.littleEndian, toByteOffset: Int(page * 4096 + index * 8), as: UInt64.self)
  }
  // Present and writable; leaves also carry the page-size bit.
  let table = UInt64(0x3)
  let leaf = UInt64(0x83)
  let firstPointer = UInt64(1)
  let firstDirectory = 1 + pointers
  for pointer in 0..<pointers {
    store((physical + (firstPointer + pointer) * 4096) | table, page: 0, index: pointer)
  }
  for directory in 0..<directories {
    store(
      (physical + (firstDirectory + directory) * 4096) | table,
      page: firstPointer + directory / 512, index: directory % 512)
    let base = directory * directorySpan
    for index in UInt64(0)..<512 {
      store((base + index * leafSpan) | leaf, page: firstDirectory + directory, index: index)
    }
  }
  return physical
}

/// The exclusive end of the address range an x64 kernel's identity map has
/// to cover: the highest end of any region of the final firmware memory map
/// that is memory or holds firmware data (conventional, loader, boot and
/// runtime services, ACPI tables and firmware state), so the images, the
/// boot information block, the boot set, the event log and the firmware
/// tables are all inside. Device windows and reserved address space above
/// installed memory are left to the kernel. Nil when the map names no such
/// region or one ends beyond what an identity map can reach.
public func x64IdentityMapTop(_ regions: UnsafeBufferPointer<FirmwareRegion>) -> UInt64? {
  var top: UInt64 = 0
  for region in regions {
    switch region.type {
    case 1...7, 9, 10:
      let (end, overflow) = region.base.addingReportingOverflow(region.length)
      guard !overflow, end <= x64IdentityLimit else { return nil }
      if end > top { top = end }
    default: break
    }
  }
  return top > 0 ? top : nil
}
