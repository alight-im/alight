import KCore
import Testing
@testable import Tarboot
@testable import TarwinBoot

/// Machine memory in which only the table pages hold anything: what the
/// processor would read while walking the map.
private struct TableMemory: ByteSource {
  let tables: UnsafeRawBufferPointer
  let physical: UInt64
  let size: UInt64
  func byteCount() -> UInt64 { size }
  func byteAt(_ offset: UInt64) -> UInt8 {
    offset >= physical && offset - physical < UInt64(tables.count)
      ? tables[Int(offset - physical)] : 0
  }
}

private func entryState(root: UInt64, tbib: UInt64, fiveLevel: Bool = false)
  -> X64KernelEntryEvidence
{
  X64KernelEntryEvidence(
    cr0: 0x8000_0001, cr3: root, cr4: (1 << 5) | (fiveLevel ? 1 << 12 : 0),
    efer: (1 << 8) | (1 << 10), rflags: 2, rdi: tbib, tbibPhysical: tbib,
    codeSegmentIs64Bit: true)
}

/// Whether the entry-state validator of TarwinBoot, which walks the tables
/// on its own, finds `extent` and the block at `tbib` identity mapped.
private func accepted(
  _ memory: TableMemory, root: UInt64, extent: Range<UInt64>, tbib: UInt64
) -> Bool {
  [extent].withUnsafeBufferPointer {
    x64KernelEntryStateValid(
      evidence: entryState(root: root, tbib: tbib), loadedImageExtents: $0,
      physicalMemory: memory)
  }
}

@Test func x64IdentityMapTranslatesEveryAddressBelowTopToItself() throws {
  let gib = UInt64(1) << 30
  let top = 5 * gib + 12345
  let pages = try #require(x64IdentityMapTablePages(top: top))
  let tables = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(pages) * 4096, alignment: 4096)
  defer { tables.deallocate() }
  // Stale bytes must not survive into the map.
  tables.initializeMemory(as: UInt8.self, repeating: 0xff)
  let physical = UInt64(0x7fe0_0000)
  let root = try #require(buildX64IdentityMap(tables: tables, physical: physical, top: top))
  let memory = TableMemory(
    tables: UnsafeRawBufferPointer(tables), physical: physical, size: 8 * gib)

  // An image crossing leaf, leaf-table and 4 GiB boundaries, and the first
  // and last pages the map covers.
  #expect(accepted(memory, root: root, extent: (4 * gib - 0x30_0000)..<(4 * gib + 0x30_0000),
      tbib: 0x1000))
  #expect(accepted(memory, root: root, extent: 0..<4096, tbib: 6 * gib - 4096))
  #expect(accepted(memory, root: root, extent: physical..<(physical + pages * 4096),
      tbib: physical))
  // The map ends at the next 1 GiB boundary above `top`.
  #expect(!accepted(memory, root: root, extent: (6 * gib - 4096)..<(6 * gib + 4096), tbib: 0x1000))
  #expect(!accepted(memory, root: root, extent: 0..<4096, tbib: 6 * gib))
  #expect(!accepted(memory, root: root, extent: (7 * gib)..<(7 * gib + 4096), tbib: 0x1000))
}

@Test func x64IdentityMapRefusesStorageItCannotUse() throws {
  let gib = UInt64(1) << 30
  let pages = try #require(x64IdentityMapTablePages(top: 2 * gib))
  let tables = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(pages) * 4096, alignment: 4096)
  defer { tables.deallocate() }
  #expect(buildX64IdentityMap(tables: tables, physical: 0x10_0000, top: 2 * gib) != nil)
  // One page short, misplaced, or asked for nothing or for more than
  // four-level translation can map one to one.
  let short = UnsafeMutableRawBufferPointer(rebasing: tables[..<(tables.count - 4096)])
  #expect(buildX64IdentityMap(tables: short, physical: 0x10_0000, top: 2 * gib) == nil)
  #expect(buildX64IdentityMap(tables: tables, physical: 0x10_0800, top: 2 * gib) == nil)
  #expect(buildX64IdentityMap(tables: tables, physical: 0x10_0000, top: 0) == nil)
  #expect(x64IdentityMapTablePages(top: 0) == nil)
  #expect(x64IdentityMapTablePages(top: (UInt64(1) << 47) + 1) == nil)
  #expect(x64IdentityMapTablePages(top: UInt64(1) << 47) != nil)
}

@Test func x64IdentityMapSpansMoreThanOnePointerTable() throws {
  // 600 GiB needs a second pointer table.
  let gib = UInt64(1) << 30
  let top = 600 * gib
  let pages = try #require(x64IdentityMapTablePages(top: top))
  let tables = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(pages) * 4096, alignment: 4096)
  defer { tables.deallocate() }
  let physical = UInt64(0x4000_0000)
  let root = try #require(buildX64IdentityMap(tables: tables, physical: physical, top: top))
  let memory = TableMemory(
    tables: UnsafeRawBufferPointer(tables), physical: physical, size: top)
  #expect(accepted(memory, root: root, extent: (512 * gib - 4096)..<(512 * gib + 4096),
      tbib: 599 * gib))
  #expect(accepted(memory, root: root, extent: (top - 0x20_0000)..<top, tbib: 0))
}

@Test func x64IdentityMapTopIsTheEndOfMemoryTheFirmwareMapNames() {
  let gib = UInt64(1) << 30
  func top(_ regions: [FirmwareRegion]) -> UInt64? {
    regions.withUnsafeBufferPointer { x64IdentityMapTop($0) }
  }
  func region(_ base: UInt64, _ length: UInt64, _ type: UInt32) -> FirmwareRegion {
    FirmwareRegion(base: base, length: length, type: type, attributes: 0)
  }
  // Conventional memory, ACPI tables and runtime services count; a device
  // window and reserved space above them do not.
  #expect(top([region(0, gib, 7), region(4 * gib, 2 * gib, 7), region(gib, 4096, 9)]) == 6 * gib)
  #expect(top([region(0, gib, 7), region(8 * gib, gib, 11), region(16 * gib, gib, 0)]) == gib)
  #expect(top([region(0, gib, 7), region(2 * gib, 4096, 6)]) == 2 * gib + 4096)
  #expect(top([region(8 * gib, gib, 11)]) == nil)
  #expect(top([]) == nil)
  #expect(top([region(UInt64.max - 4095, 8192, 7)]) == nil)
  #expect(top([region(UInt64(1) << 47, 4096, 7)]) == nil)
}

@Test func x64IdentityMapBuildBenchmark() throws {
  // A large server: 4 TiB of memory, one leaf table for each GiB.
  let top = UInt64(4) << 40
  let pages = try #require(x64IdentityMapTablePages(top: top))
  let tables = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(pages) * 4096, alignment: 4096)
  defer { tables.deallocate() }
  let physical = UInt64(0x4000_0000)
  let clock = ContinuousClock()
  var root: UInt64?
  let elapsed = clock.measure {
    root = buildX64IdentityMap(tables: tables, physical: physical, top: top)
  }
  let built = try #require(root)
  let memory = TableMemory(
    tables: UnsafeRawBufferPointer(tables), physical: physical, size: top)
  #expect(accepted(memory, root: built, extent: (top - 0x40_0000)..<top, tbib: top / 2))
  print("x64 identity map of 4 TiB, \(pages) table pages: \(elapsed)")
}
