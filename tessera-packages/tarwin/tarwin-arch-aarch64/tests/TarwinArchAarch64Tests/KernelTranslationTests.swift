import TarwinArchAarch64
import Testing

@Test func upperRootUsesPrivilegedOnlyLeavesAndRejectsInvalidMappings() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let base: UInt64 = 0xffff_8000_0000_0000
  let root: UInt64 = 0x80_000
  guard var tables = ArmKernelTranslation(backing: arena, physical: root) else {
    Issue.record("could not initialize a private root")
    return
  }
  func insert(_ va: UInt64, _ pa: UInt64, _ w: Bool, _ x: Bool) -> Bool {
    tables.insert(virtual: va, physical: pa, write: w, execute: x)
  }
  #expect(insert(base, 0x40000, false, true))
  #expect(insert(base + 16384, 0x44000, true, false))
  #expect(insert(base + 32768, 0x48000, false, false))
  let words = arena.bindMemory(to: UInt64.self)
  #expect(tables.usedPages == 4 && tables.physicalRoot == root)
  #expect(words[0] == 0 && words[1] == root + 16384 + 3)
  #expect(words[6144] == 0x0044_0000_0004_0783)
  #expect(words[6145] == 0x0060_0000_0004_4703)
  #expect(words[6146] == 0x0060_0000_0004_8783)
  let before = Array(words)
  for (va, pa, w, x) in [
    (base, 0x40000 as UInt64, true, false), (base + 49152, root, false, false),
    (base + 49152, 0x4c000, true, true), (base + 49152, 1 << 48, false, false),
    (base + 49152, 0x4c001, false, false), (base + 49153, 0x4c000, false, false),
    (base - 16384, 0x4c000, false, false), (1 << 32, 0x4c000, false, false),
    (base + (1 << 38), 0x4c000, false, false),
  ] {
    #expect(!insert(va, pa, w, x))
  }
  #expect(Array(words) == before)
}

@Test func directMapUses64GiBPrivilegedNonExecutableBlocks() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let base: UInt64 = 0xffff_8000_0000_0000
  let root: UInt64 = 0x80_000
  let size = armBlock64GiBSize
  let pa = size
  guard var tables = ArmKernelTranslation(backing: arena, physical: root) else {
    Issue.record("could not initialize a private root")
    return
  }

  func insertBlock(_ va: UInt64, _ frame: UInt64) -> Bool {
    tables.insertDirectMapBlock64GiB(virtual: va, physical: frame)
  }
  func mapsBlock(_ va: UInt64, _ frame: UInt64) -> Bool {
    tables.mapsDirectMapBlock64GiB(va, physical: frame)
  }
  #expect(insertBlock(base, pa))
  #expect(tables.usedPages == 2)
  #expect(mapsBlock(base, pa))
  #expect(!mapsBlock(base, pa + size))
  #expect(!mapsBlock(base + size, pa))

  let words = arena.bindMemory(to: UInt64.self)
  #expect(words[1] == root + 16384 + 3)
  #expect(words[2048] == pa | 1 | 0x700 | (UInt64(1) << 53) | (UInt64(1) << 54))
  let before = Array(words)
  for (va, frame) in [
    (base + 16384, pa),
    (UInt64(1) << 32, pa),
    (base, 0),
    (base, pa + 16384),
    (base, (UInt64(1) << 48)),
  ] {
    #expect(!insertBlock(va, frame))
  }
  #expect(!insertBlock(base, pa))
  #expect(Array(words) == before)

  #expect(armKernelDirectMapBlock64GiB((UInt64(1) << 48) - size) != 0)
  #expect(armKernelDirectMapBlock64GiB(UInt64(1) << 48) == 0)
}

@Test func directMapBlockRejectsTableOverlapAndSplitTranslations() {
  let size = armBlock64GiBSize
  let pa = size
  let rootInsideBlock = pa + 16384
  let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 16384, alignment: 16)
  defer { overlapping.deallocate() }
  guard var overlapTables = ArmKernelTranslation(backing: overlapping, physical: rootInsideBlock)
  else {
    Issue.record("could not initialize overlapping private root")
    return
  }
  let before = Array(overlapping.bindMemory(to: UInt64.self))
  func insertOverlap() -> Bool {
    overlapTables.insertDirectMapBlock64GiB(virtual: 0xffff_8000_0000_0000, physical: pa)
  }
  #expect(!insertOverlap())
  #expect(overlapTables.usedPages == 1)
  #expect(Array(overlapping.bindMemory(to: UInt64.self)) == before)
  func insertFrameZero() -> Bool {
    overlapTables.insertDirectMapBlock64GiB(virtual: 0xffff_8000_0000_0000, physical: 0)
  }
  #expect(insertFrameZero())
  func mapsFrameZero() -> Bool {
    overlapTables.mapsDirectMapBlock64GiB(0xffff_8000_0000_0000, physical: 0)
  }
  #expect(mapsFrameZero())

  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  guard var smallPages = ArmKernelTranslation(backing: arena, physical: 0x80_000)
  else {
    Issue.record("could not initialize small-page private root")
    return
  }
  func insertSmall() -> Bool {
    smallPages.insert(
      virtual: 0xffff_8000_0000_0000, physical: 0x40_000, write: true, execute: false)
  }
  #expect(insertSmall())
  func mapsSmallAsBlock() -> Bool {
    smallPages.mapsDirectMapBlock64GiB(0xffff_8000_0000_0000, physical: pa)
  }
  #expect(!mapsSmallAsBlock())

  let guardedArena = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 16384, alignment: 16)
  defer { guardedArena.deallocate() }
  guard var guarded = ArmKernelTranslation(
    backing: guardedArena, physical: 0x80_000, layout: .guarded)
  else {
    Issue.record("could not initialize guarded private root")
    return
  }
  func insertGuarded() -> Bool {
    guarded.insertDirectMapBlock64GiB(virtual: 0xffff_8000_0000_0000, physical: pa)
  }
  #expect(insertGuarded())
  func mapsGuarded() -> Bool {
    guarded.mapsDirectMapBlock64GiB(0xffff_8000_0000_0000, physical: pa)
  }
  #expect(mapsGuarded())
}
