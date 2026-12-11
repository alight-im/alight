import KCore
import TarwinBoot
import TarwinUpdate
import Testing

/// A memory map as `tarboot` hands it over, in physical order.
func encodeMap(_ entries: [(base: UInt64, length: UInt64, kind: UInt32)]) -> [UInt8] {
  var bytes: [UInt8] = []
  for entry in entries {
    for word in [entry.base, entry.length, UInt64(entry.kind), 0] {
      for i in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(i * 8))) }
    }
  }
  return bytes
}

func decodeMap(_ bytes: UnsafeRawBufferPointer, count: UInt64) -> [(UInt64, UInt64, UInt32)] {
  (0..<Int(count)).map { i in
    func word(_ o: Int) -> UInt64 { bytes.loadUnaligned(fromByteOffset: i * 32 + o, as: UInt64.self) }
    return (word(0), word(8), UInt32(truncatingIfNeeded: word(16)))
  }
}

func rewrite(_ old: [UInt8], _ edits: [MemoryMapEdit], capacity: Int = 32)
  -> [(UInt64, UInt64, UInt32)]?
{
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity * 32, alignment: 8)
  defer { out.deallocate() }
  let count = old.withUnsafeBytes { o in
    edits.withUnsafeBufferPointer {
      rewriteMemoryMap(old: o, count: UInt64(old.count / 32), edits: $0, into: out)
    }
  }
  guard let count else { return nil }
  return decodeMap(UnsafeRawBufferPointer(out), count: count)
}

let usableOnly = UInt32(1) << MemoryKind.usable
let reservedRange = PhysicalExtent(base: 0x100_0000, length: 0x100_0000)

/// The boot machine: 64 MiB of RAM, firmware below 1 MiB, the old kernel's
/// handoff (block, map, boot set) and the reserved soft-reboot range.
let bootMap = encodeMap([
  (0, 0x10_0000, 1),  // firmware, the event log
  (0x10_0000, 0x10_0000, 1),  // the running kernel
  (0x20_0000, 0x1000, 8),  // the running kernel's block and map
  (0x20_1000, 0xf000, 0),
  (0x21_0000, 0x1_0000, 7),  // the running kernel's boot set
  (0x22_0000, 0x3de_0000, 0),
])

struct SoftRebootMemoryTests {
  @Test func theLayoutKeepsEveryPartInsideTheReservedRangeAndApart() throws {
    for page: UInt64 in [4096, 16384] {
      let layout = try #require(
        SoftRebootLayout(
          reserved: reservedRange, bootSetSize: 300_001, mapEntries: 40, pageSize: page,
          translationPages: 6))
      let parts = [layout.trampoline, layout.bootData, layout.bootSet, layout.kernelSpace]
      for (i, part) in parts.enumerated() {
        #expect(reservedRange.contains(part))
        #expect(part.base % page == 0)
        for other in parts[(i + 1)...] { #expect(!part.overlaps(other)) }
      }
      #expect(layout.bootData.contains(layout.translation))
      #expect(layout.translation.length == 6 * page)
      #expect(layout.mapEntries >= 40)
      #expect(layout.bootSet.length == 300_001)
    }
    #expect(
      SoftRebootLayout(
        reserved: PhysicalExtent(base: 0x100_0800, length: 0x10_0000), bootSetSize: 1,
        mapEntries: 1, pageSize: 4096) == nil)
    #expect(
      SoftRebootLayout(
        reserved: PhysicalExtent(base: 0x100_0000, length: 0x4000), bootSetSize: 0x2000,
        mapEntries: 1, pageSize: 4096) == nil)
    // Impossible large-page geometry is refused by checked arithmetic: the
    // translation-table size alone would pass 2^64 here.
    let hugePage = UInt64(1) << 44
    #expect(
      SoftRebootLayout(
        reserved: PhysicalExtent(base: hugePage, length: hugePage), bootSetSize: 4096,
        mapEntries: 1, pageSize: hugePage, translationPages: 1 << 20) == nil)
    // A wrapped extent is invalid input, not memory that overlaps low pages.
    #expect(
      !PhysicalExtent(base: UInt64.max - 7, length: 16).overlaps(
        PhysicalExtent(base: 0, length: 16)))
  }

  @Test func kernelPlacementIsAlignedInsideTheKernelSpaceAndFollowsTheSlide() throws {
    let layout = try #require(
      SoftRebootLayout(reserved: reservedRange, bootSetSize: 4096, mapEntries: 8, pageSize: 4096))
    var bases = Set<UInt64>()
    for slide: UInt64 in [0, 1, 2, 3, 77, 1 << 40, .max] {
      let kernel = try #require(layout.placingKernel(size: 0x30_0001, alignment: 0x20_0000, slide: slide))
      #expect(kernel.base % 0x20_0000 == 0)
      #expect(layout.kernelSpace.contains(kernel))
      bases.insert(kernel.base)
    }
    #expect(bases.count > 1)
    #expect(layout.placingKernel(size: layout.kernelSpace.length + 1, alignment: 4096, slide: 0) == nil)
  }

  @Test func theOldHandoffBecomesUsableAndAdjacentUsableMemoryMerges() throws {
    let map = try #require(rewrite(bootMap, []))
    #expect(map.map { $0.2 } == [1, 0])
    #expect(map[1].0 == 0x20_0000 && map[1].0 + map[1].1 == 0x400_0000)
  }

  @Test func anEditMaySpanContiguousEntriesButNeverLeaveUsableMemory() throws {
    // 0x1f_f000..0x20_2000 covers the end of the old kernel: reserved, refused.
    #expect(
      rewrite(bootMap, [
        MemoryMapEdit(extent: PhysicalExtent(base: 0x1f_f000, length: 0x3000), kind: 7, from: usableOnly)
      ]) == nil)
    // Spanning the old block, the usable gap and the old boot set is allowed:
    // all of them are usable for the new kernel.
    let map = try #require(
      rewrite(bootMap, [
        MemoryMapEdit(extent: PhysicalExtent(base: 0x20_0000, length: 0x2_0000), kind: 7, from: usableOnly)
      ]))
    #expect(map.map { $0.2 } == [1, 7, 0])
    #expect(map[1].0 == 0x20_0000 && map[1].1 == 0x2_0000)
    // Out of order, overlapping, outside the map or too many entries.
    let a = MemoryMapEdit(extent: PhysicalExtent(base: 0x30_0000, length: 0x1000), kind: 1, from: usableOnly)
    let b = MemoryMapEdit(extent: PhysicalExtent(base: 0x30_0800, length: 0x1000), kind: 1, from: usableOnly)
    #expect(rewrite(bootMap, [a, b]) == nil)
    #expect(rewrite(bootMap, [b, a]) == nil)
    #expect(
      rewrite(bootMap, [
        MemoryMapEdit(extent: PhysicalExtent(base: 0x3ff_f000, length: 0x2000), kind: 1, from: usableOnly)
      ]) == nil)
    #expect(rewrite(bootMap, [a], capacity: 3) == nil)
    #expect(rewrite(bootMap, [a], capacity: 4) != nil)
  }

  @Test func theNewKernelsHandoffReaderAcceptsTheComposedBlock() throws {
    let layout = try #require(
      SoftRebootLayout(reserved: reservedRange, bootSetSize: 0x8123, mapEntries: 16, pageSize: 4096))
    let kernel = try #require(layout.placingKernel(size: 0x12_3456, alignment: 0x20_0000, slide: 9))
    let reserved = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(reservedRange.length), alignment: 4096)
    defer { reserved.deallocate() }
    var entropy = InlineArray<8, UInt64>(repeating: 0)
    for i in 0..<8 { entropy[i] = 0x9e37_79b9 &* UInt64(i + 11) }
    let handoff = try #require(
      bootMap.withUnsafeBytes { old in
        composeSoftRebootHandoff(
          reserved: reserved, layout: layout, oldMap: old, oldCount: 6, kernel: kernel,
          released: PhysicalExtent(base: 0x10_0000, length: 0x8_0000),
          kernelVirtual: 0xffff_ffff_a000_0000, pageSize: 4096, options: 0, logAddress: 0x8_0000,
          logSize: 0x1000, entropy: entropy)
      })
    var carried = carriedBootInfo(train(26, 11, 1))
    carried.logAddress = 0x8_0000
    carried.logSize = 0x1000
    let info = try #require(
      softRebootBootInfo(
        carried: carried, producer: train(26, 11, 1), slot: .b, bootSetSize: 0x8123,
        handoff: handoff, debugImage: false))
    for offset in 0..<4096 { handoff.block[offset] = bootInfoByte(info, offset: UInt64(offset)) }

    let mapOffset = Int(layout.mapAddress - reservedRange.base)
    let map = UnsafeRawBufferPointer(rebasing: reserved[mapOffset..<(mapOffset + Int(layout.mapEntries) * 32)])
    let history = [train(26, 11, 1), train(26, 12, 1)]
    let decoded = try #require(
      history.withUnsafeBufferPointer {
        unsafe readHandoff(
          block: UnsafeRawBufferPointer(handoff.block), at: layout.blockAddress, map: map,
          at: layout.mapAddress, currentTrain: train(26, 12, 1), trainHistory: $0)
      })
    #expect(decoded.bootSet == layout.bootSet.base && decoded.bootSetSize == 0x8123)
    #expect(decoded.kernelPhysical == kernel.base)
    #expect(decoded.slot == 1 && decoded.security & 0x10 != 0)
    // The running kernel's handoff is free memory for the new one; the new
    // kernel's image, boot set and block are not.
    let entries = decodeMap(map, count: decoded.mapCount)
    func kind(at address: UInt64) -> UInt32? {
      entries.first { address >= $0.0 && address - $0.0 < $0.1 }?.2
    }
    #expect(kind(at: 0x10_0000) == MemoryKind.usable)
    #expect(kind(at: 0x17_ffff) == MemoryKind.usable)
    #expect(kind(at: 0x18_0000) == MemoryKind.reserved)
    #expect(kind(at: 0xf_ffff) == MemoryKind.reserved)
    #expect(kind(at: 0x21_0000) == MemoryKind.usable)
    #expect(kind(at: 0x20_0000) == MemoryKind.usable)
    #expect(kind(at: layout.trampoline.base) == MemoryKind.usable)
    #expect(kind(at: kernel.end - 1) == MemoryKind.reserved)
    #expect(kind(at: layout.bootSet.end - 1) == MemoryKind.bootSet)
    #expect(kind(at: layout.mapAddress) == MemoryKind.bootInformation)
    // A receiver whose window excludes the producer refuses the block.
    let narrow = [train(27, 12, 1)]
    let refused = narrow.withUnsafeBufferPointer {
      unsafe readHandoff(
        block: UnsafeRawBufferPointer(handoff.block), at: layout.blockAddress, map: map,
        at: layout.mapAddress, currentTrain: train(27, 12, 1), trainHistory: $0)
    }
    #expect(refused == nil)
  }

  @Test func theJumpNamesTheEntryBlockAndPerISAArgument() throws {
    let plain = try #require(
      SoftRebootLayout(reserved: reservedRange, bootSetSize: 4096, mapEntries: 8, pageSize: 4096))
    let kernel = try #require(plain.placingKernel(size: 0x10_0000, alignment: 0x20_0000, slide: 0))
    let arm = try #require(
      SoftRebootJump(isa: .aarch64, layout: plain, kernel: kernel, entryOffset: 0x40, processor: 0))
    #expect(arm.entry == kernel.base + 0x40 && arm.blockAddress == plain.blockAddress)
    #expect(arm.third <= plain.blockAddress && arm.fourth >= kernel.end)
    #expect(SoftRebootJump(isa: .aarch64, layout: plain, kernel: kernel, entryOffset: 2, processor: 0) == nil)
    #expect(SoftRebootJump(isa: .x64, layout: plain, kernel: kernel, entryOffset: 0, processor: 0) == nil)
    #expect(SoftRebootJump(isa: .rv64, layout: plain, kernel: kernel, entryOffset: kernel.length, processor: 0) == nil)
    #expect(SoftRebootJump(isa: .rv64, layout: plain, kernel: kernel, entryOffset: 0, processor: 3) == nil)
    for width in [UInt16(0), 62, 64, 2048] {
      #expect(
        SoftRebootJump(
          isa: .rv64, layout: plain, kernel: kernel, entryOffset: 0, processor: 3,
          rv64InterruptLastIdentity: width) == nil)
    }
    for width in [UInt16(63), 2047] {
      #expect(
        SoftRebootJump(
          isa: .rv64, layout: plain, kernel: kernel, entryOffset: 0, processor: 3,
          rv64InterruptLastIdentity: width)?.fourth == UInt64(width))
    }
    let rv = try #require(
      SoftRebootJump(
        isa: .rv64, layout: plain, kernel: kernel, entryOffset: 0, processor: 3,
        rv64InterruptLastIdentity: 255))
    #expect(rv.third == 3 && rv.fourth == 255)
  }

  /// x64's reverse LA57 transition is made in compatibility mode, whose far
  /// pointers and CR3 write carry 32 bits. The trampoline page and the first
  /// (root) translation page are therefore a low-memory placement contract:
  /// exactly below 4 GiB is admitted, while either half above the boundary
  /// refuses the jump before anything is stopped.
  @Test func x64JumpKeepsTheTrampolineAndRootBelowTheCompatibilityBoundary() throws {
    func lowLayout(base: UInt64) throws -> SoftRebootLayout {
      try #require(
        SoftRebootLayout(
          reserved: PhysicalExtent(base: base, length: 0x1_0000), bootSetSize: 4096,
          mapEntries: 1, pageSize: 4096, translationPages: 2))
    }
    func jump(in layout: SoftRebootLayout) -> SoftRebootJump? {
      guard let kernel = layout.placingKernel(size: 4096, alignment: 4096, slide: 0) else { return nil }
      return SoftRebootJump(isa: .x64, layout: layout, kernel: kernel, entryOffset: 0, processor: 0)
    }

    // With one-entry map padding of 8192 bytes, this base puts the root page
    // exactly at the last page below 4 GiB. One page later the trampoline
    // remains below the boundary but the root does not; with the reserved
    // range itself at the boundary both low-half constraints fail.
    let edge = try lowLayout(base: 0xffff_c000)
    let admitted = jump(in: edge)
    let highRoot = try lowLayout(base: 0xffff_e000)
    let highTrampoline = try lowLayout(base: 0x1_0000_0000)
    #expect(
      edge.translation.base == 0xffff_f000 && admitted?.third == 0xffff_f000
        && highRoot.trampoline.end <= UInt64(1) << 32
        && highRoot.translation.base > 0xffff_f000 && jump(in: highRoot) == nil
        && jump(in: highTrampoline) == nil)
  }
}

/// Physical memory starting at address zero, as the x64 entry validator reads it.
struct PhysicalBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A sparse high-memory machine whose only nonzero bytes are page tables at
/// `tables`; every mapped high-memory payload reads as zero.
struct SparsePhysicalBytes: ByteSource {
  let tableBytes: [UInt8]
  let tables: UInt64
  let count: UInt64
  func byteCount() -> UInt64 { count }
  func byteAt(_ offset: UInt64) -> UInt8 {
    if offset >= tables {
      let tableOffset = offset - tables
      if tableOffset < UInt64(tableBytes.count) { return tableBytes[Int(tableOffset)] }
    }
    return 0
  }
}

struct X64IdentityRootTests {
  /// The reverse LA57 transition writes CR3 in compatibility mode, so only a
  /// root page wholly below 4 GiB can be installed. Exactly the last low
  /// page is valid; the first page above the boundary is refused rather
  /// than truncated by the 32-bit write.
  @Test func identityRootPlacementStopsAtTheCompatibilityBoundary() throws {
    let pages = try #require(x64IdentityRootPages(limit: 0x1_0000_0000, gigabytePages: true))
    var memory = [UInt8](repeating: 0, count: Int(pages) * 4096)
    func write(at physical: UInt64) -> UInt64? {
      memory.withUnsafeMutableBytes {
        writeX64IdentityRoot(tables: $0, physical: physical, limit: 0x1_0000_0000, gigabytePages: true)
      }
    }
    #expect(write(at: 0xffff_f000) == 0xffff_f000 && write(at: 0x1_0000_0000) == nil)
  }

  @Test func theTablesSatisfyTheBootPackagesEntryValidator() throws {
    for gigabytePages in [false, true] {
      var memory = [UInt8](repeating: 0, count: 0x20_0000)
      let tables: UInt64 = 0x10_0000
      let pages = try #require(x64IdentityRootPages(limit: 0x1_0000_0000, gigabytePages: gigabytePages))
      let root = try memory.withUnsafeMutableBytes { all in
        try #require(
          writeX64IdentityRoot(
            tables: UnsafeMutableRawBufferPointer(
              rebasing: all[Int(tables)..<(Int(tables) + Int(pages) * 4096)]),
            physical: tables, limit: 0x1_0000_0000, gigabytePages: gigabytePages))
      }
      let block: UInt64 = 0x8000
      let evidence = X64KernelEntryEvidence(
        cr0: 0x8000_0011, cr3: root, cr4: 0x624, efer: 0x500, rflags: 2, rdi: block,
        tbibPhysical: block, codeSegmentIs64Bit: true)
      let extents: [Range<UInt64>] = [0x1_0000..<0x5_0000, 0x18_0000..<0x1f_ffff]
      let valid = extents.withUnsafeBufferPointer {
        x64KernelEntryStateValid(
          evidence: evidence, loadedImageExtents: $0, physicalMemory: PhysicalBytes(bytes: memory))
      }
      #expect(valid)
      // The writer's return is the exact control-bit-free CR3 value the
      // trampoline installs; introducing PCID residue makes the same root
      // unclean for the entered kernel.
      #expect(
        SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: 0x8000_0011, cr3: root, cr4: 0x624, efer: 0x500, rflags: 2))
      #expect(
        !SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: 0x8000_0011, cr3: root | 1, cr4: 0x624, efer: 0x500, rflags: 2))
      // Without the tables the same evidence fails.
      let empty = extents.withUnsafeBufferPointer {
        x64KernelEntryStateValid(
          evidence: evidence, loadedImageExtents: $0,
          physicalMemory: PhysicalBytes(bytes: [UInt8](repeating: 0, count: memory.count)))
      }
      #expect(!empty)
    }
    #expect(x64IdentityRootPages(limit: UInt64(1) << 48, gigabytePages: true) != nil)
    #expect(x64IdentityRootPages(limit: (UInt64(1) << 48) + 1, gigabytePages: true) == nil)
  }

  @Test func identityTablesScalePastTheFirst512GiB() throws {
    let gib = UInt64(1) << 30
    #expect(x64IdentityRootPages(limit: 512 * gib, gigabytePages: true) == 2)
    #expect(x64IdentityRootPages(limit: 512 * gib + 1, gigabytePages: true) == 3)
    #expect(x64IdentityRootPages(limit: 600 * gib, gigabytePages: false) == 603)

    for gigabytePages in [false, true] {
      let physical: UInt64 = 0x20_0000
      let pages = try #require(x64IdentityRootPages(limit: 600 * gib, gigabytePages: gigabytePages))
      var memory = [UInt8](repeating: 0, count: Int(pages) * 4096)
      let root = memory.withUnsafeMutableBytes { bytes in
        writeX64IdentityRoot(tables: bytes, physical: physical, limit: 600 * gib, gigabytePages: gigabytePages)
      }
      #expect(root == physical)
      func entry(_ page: UInt64, _ index: UInt64) -> UInt64 {
        memory.withUnsafeBytes { bytes in
          UInt64(littleEndian: bytes.loadUnaligned(
            fromByteOffset: Int(page * 4096 + index * 8), as: UInt64.self))
        }
      }
      #expect(entry(0, 0) == (physical + 4096) | 0x3)
      #expect(entry(0, 1) == (physical + 2 * 4096) | 0x3)
      if gigabytePages {
        #expect(entry(1, 511) == (511 * gib) | 0x83)
        #expect(entry(2, 87) == (599 * gib) | 0x83)
      } else {
        #expect(entry(1, 511) == (physical + 514 * 4096) | 0x3)
        #expect(entry(2, 87) == (physical + 602 * 4096) | 0x3)
        #expect(entry(602, 511) == (599 * gib + 511 * 2 * 1024 * 1024) | 0x83)
      }

      // TarwinBoot's own page walker reaches memory beyond the first PDPT
      // page rather than treating the writer's layout as a private format.
      let machine = SparsePhysicalBytes(tableBytes: memory, tables: physical, count: 600 * gib)
      let block: UInt64 = 4096
      let high = (600 * gib - 4096)..<(600 * gib)
      let extents: [Range<UInt64>] = [high]
      let valid = extents.withUnsafeBufferPointer {
        x64KernelEntryStateValid(
          evidence: X64KernelEntryEvidence(
            cr0: 0x8000_0011, cr3: physical, cr4: 0x624, efer: 0x500, rflags: 2, rdi: block,
            tbibPhysical: block, codeSegmentIs64Bit: true),
          loadedImageExtents: $0, physicalMemory: machine)
      }
      #expect(valid)
    }
  }
}
