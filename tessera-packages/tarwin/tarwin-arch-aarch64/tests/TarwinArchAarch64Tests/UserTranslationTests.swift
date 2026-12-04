import KCore
import TarwinArchAarch64
import Testing

@Test func buildsPrivateTablesWithoutPartialUpdatesOrWritableCode() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var t = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  func insert(_ virtual: UInt64, _ physical: UInt64, write: Bool, execute: Bool) -> Bool {
    t.insert(virtual: virtual, physical: physical, write: write, execute: execute)
  }
  let va: UInt64 = 1 << 32
  #expect(insert(va, 0x40000, write: false, execute: true))
  #expect(t.usedPages == 4)
  let words = storage.bindMemory(to: UInt64.self)
  #expect(words[0] == root + 16384 + 3)
  #expect(words[2048] == root + 32768 + 3)
  #expect(words[4096 + 128] == root + 49152 + 3)
  #expect(words[6144] == armUserPage(0x40000, write: false, execute: true, lpa2: false) | (1 << 50))
  let before = Array(words)
  #expect(!insert(va, 0x40000, write: true, execute: false))
  #expect(!insert(va + 16384, root, write: true, execute: false))
  #expect(!insert(va + 16384, 0x44000, write: true, execute: true))
  #expect(!insert(1 << 38, 0x44000, write: true, execute: false))
  #expect(!insert(1 << 48, 0x44000, write: true, execute: false))
  #expect(!insert(va + 1, 0x44000, write: false, execute: false))
  #expect(Array(words) == before)
  #expect(insert(va + 16384, 0x44000, write: true, execute: false))
  #expect(words[6145] == armUserPage(0x44000, write: true, execute: false, lpa2: false))
}

@Test func insertCachedPublishesPolicyAttributeInLeaf() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var t = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let deviceInserted = t.insertCached(virtual: va, physical: 0x40000, write: true, execute: false, cachePolicy: .device)
  let wbInserted = t.insertCached(virtual: va + 16384, physical: 0x44000, write: true, execute: false, cachePolicy: .writeBack)
  #expect(deviceInserted && wbInserted)
  let words = storage.bindMemory(to: UInt64.self)
  let deviceLeaf = armUserPageCached(0x40000, write: true, execute: false, lpa2: false, cachePolicy: .device)
  let wbLeaf = armUserPageCached(0x44000, write: true, execute: false, lpa2: false, cachePolicy: .writeBack)
  #expect(deviceLeaf != 0 && wbLeaf != 0 && deviceLeaf != wbLeaf)
  #expect((0..<words.count).contains { words[$0] == deviceLeaf })
  #expect((0..<words.count).contains { words[$0] == wbLeaf })
  #expect(armUserLeafMatchesCachePolicy(deviceLeaf, cachePolicy: .device))
  #expect(!armUserLeafMatchesCachePolicy(deviceLeaf, cachePolicy: .writeBack))
}

@Test func contiguous2MiBExtentPublishes128HintedLeavesWithoutPartialUpdates() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var t = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let physical: UInt64 = 0x200_0000
  let insertedContiguous = t.insertContiguous2MiB(
    virtual: va, physical: physical, write: true, execute: false)
  #expect(insertedContiguous)
  #expect(t.usedPages == 4)
  let mappedContiguous = t.mapsContiguous2MiB(
    va, physical: physical, write: true, execute: false)
  #expect(mappedContiguous)

  let words = storage.bindMemory(to: UInt64.self)
  for index in 0..<armContiguous2MiBPageCount {
    let expected = armUserPageCached(
      physical + UInt64(index) * 16384,
      write: true, execute: false, lpa2: false, cachePolicy: .writeBack) | (UInt64(1) << 52)
    #expect(words[6144 + index] == expected)
  }

  let before = Array(words)
  let duplicateContiguous = t.insertContiguous2MiB(
    virtual: va, physical: physical + armContiguous2MiBSize, write: true, execute: false)
  let misalignedContiguous = t.insertContiguous2MiB(
    virtual: va + 16384, physical: physical + armContiguous2MiBSize, write: true, execute: false)
  let writableExecutableContiguous = t.insertContiguous2MiB(
    virtual: va + armContiguous2MiBSize, physical: physical + armContiguous2MiBSize,
    write: true, execute: true)
  let overlappingSmallPage = t.insert(
    virtual: va, physical: 0x400_0000, write: true, execute: false)
  #expect(!duplicateContiguous)
  #expect(!misalignedContiguous)
  #expect(!writableExecutableContiguous)
  #expect(!overlappingSmallPage)
  #expect(Array(words) == before)

  let insertedSecondContiguous = t.insertContiguous2MiB(
    virtual: va + armContiguous2MiBSize, physical: physical + armContiguous2MiBSize,
    write: false, execute: false, cachePolicy: .uncached)
  #expect(insertedSecondContiguous)
  #expect(t.usedPages == 4)
  let mappedSecondContiguous = t.mapsContiguous2MiB(
    va + armContiguous2MiBSize, physical: physical + armContiguous2MiBSize,
    write: false, execute: false, cachePolicy: .uncached)
  #expect(mappedSecondContiguous)
}

@Test func block32MiBPublishesOneLevelTwoBlockAndExcludesOverlaps() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var t = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let physical: UInt64 = 0x200_0000
  let insertedBlock = t.insertBlock32MiB(
    virtual: va, physical: physical, write: false, execute: true)
  #expect(insertedBlock)
  #expect(t.usedPages == 3)
  let mappedBlock = t.mapsBlock32MiB(
    va, physical: physical, write: false, execute: true)
  #expect(mappedBlock)

  let words = storage.bindMemory(to: UInt64.self)
  let expected = armUserBlock32MiB(physical, write: false, execute: true, lpa2: false) | (UInt64(1) << 50)
  #expect(expected != 0)
  #expect(words[0] == root + 16384 + 3)
  #expect(words[2048] == root + 32768 + 3)
  #expect(words[4096 + 128] == expected)

  let before = Array(words)
  let duplicateBlock = t.insertBlock32MiB(
    virtual: va, physical: physical + armBlock32MiBSize, write: true, execute: false)
  let writableExecutableBlock = t.insertBlock32MiB(
    virtual: va + armBlock32MiBSize, physical: physical + armBlock32MiBSize,
    write: true, execute: true)
  let misalignedBlock = t.insertBlock32MiB(
    virtual: va + 16384, physical: physical + armBlock32MiBSize, write: true, execute: false)
  let misalignedPhysicalBlock = t.insertBlock32MiB(
    virtual: va + armBlock32MiBSize, physical: physical + armBlock32MiBSize + 16384,
    write: true, execute: false)
  let overlappingBlockSmallPage = t.insert(
    virtual: va, physical: 0x400_0000, write: true, execute: false)
  let overlappingBlockContiguous = t.insertContiguous2MiB(
    virtual: va, physical: 0x400_0000, write: true, execute: false)
  #expect(!duplicateBlock)
  #expect(!writableExecutableBlock)
  #expect(!misalignedBlock)
  #expect(!misalignedPhysicalBlock)
  #expect(!overlappingBlockSmallPage)
  #expect(!overlappingBlockContiguous)
  #expect(Array(words) == before)
}

@Test func contiguous2MiBExtentUsesTheSelectedPhysicalOutputWidth() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  let va: UInt64 = 1 << 32
  let physical: UInt64 = 1 << 48

  guard var wide = ArmUserTranslation(backing: storage, physical: root, format: .bits52)
  else {
    Issue.record("failed to open a 52-bit owned arena")
    return
  }
  let insertedWide = wide.insertContiguous2MiB(
    virtual: va, physical: physical, write: true, execute: false)
  #expect(insertedWide)
  let mappedWide = wide.mapsContiguous2MiB(va, physical: physical, write: true, execute: false)
  #expect(mappedWide)
  let wideFormat = wide.format
  #expect(wideFormat == .bits52)

  let narrowStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { narrowStorage.deallocate() }
  guard var narrow = ArmUserTranslation(backing: narrowStorage, physical: root, format: .bits48)
  else {
    Issue.record("failed to open a 48-bit owned arena")
    return
  }
  let insertedNarrow = narrow.insertContiguous2MiB(
    virtual: va, physical: physical, write: true, execute: false)
  #expect(!insertedNarrow)
}
