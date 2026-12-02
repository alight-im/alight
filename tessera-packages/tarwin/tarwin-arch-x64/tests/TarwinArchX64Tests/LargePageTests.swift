import KCore
import TarwinArchX64
import Testing

@Test func x64LargeLeafUsesPageSizeAndLargePatEncodings() {
  let pa: UInt64 = 0x20_0000
  let wb = x64UserLargePage(pa, paBits: 52, write: true, execute: false, level: .page2MiB)
  #expect(wb == (UInt64(1) << 63) | pa | 0x87)
  let wc = x64UserLargePageCached(
    pa, paBits: 52, write: true, execute: false, cachePolicy: .writeCombining,
    level: .page2MiB)
  #expect(wc == wb | 0x1010)
  let uc = x64UserLargePageCached(
    pa, paBits: 52, write: true, execute: false, cachePolicy: .uncached,
    level: .page2MiB)
  #expect(uc == wb | 0x18)
  let rx = x64UserLargePage(0x4000_0000, paBits: 52, write: false, execute: true, level: .page1GiB)
  #expect(rx & (UInt64(1) << 63) == 0)
  #expect(rx & 2 == 0 && rx & 5 == 5 && rx & 0x80 != 0)
  #expect(x64UserLargePage(pa + 4096, paBits: 52, write: true, execute: false, level: .page2MiB) == 0)
  #expect(x64UserLargePage(pa, paBits: 52, write: true, execute: true, level: .page2MiB) == 0)
  #expect(x64UserLargePage((UInt64(1) << 52) - 0x20_0000, paBits: 52, write: true, execute: false, level: .page2MiB) != 0)
  #expect(x64UserLargePage((UInt64(1) << 52) - 0x10_0000, paBits: 52, write: true, execute: false, level: .page2MiB) == 0)
}

@Test func x64LargePagesInstallAtTheirArchitecturalLevel() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 10 * 4096, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x100000
  guard var translation = X64UserTranslation(backing: storage, physical: root, paBits: 52)
  else {
    Issue.record("init")
    return
  }
  let va2: UInt64 = 1 << 32
  let pa2: UInt64 = 0x20_0000
  let inserted2 = translation.insertLargeCached(
    virtual: va2, physical: pa2, write: true, execute: false,
    cachePolicy: .writeCombining, level: .page2MiB)
  #expect(inserted2)
  #expect(translation.usedPages == 3)
  let expected = x64UserLargePageCached(
    pa2, paBits: 52, write: true, execute: false, cachePolicy: .writeCombining,
    level: .page2MiB)
  let leafBase = translation.largeLeaf(va2, level: .page2MiB)
  let leafInterior = translation.largeLeaf(va2 + 4096, level: .page2MiB)
  let leafEnd = translation.largeLeaf(va2 + 0x1f_f000, level: .page2MiB)
  let leafAfter = translation.largeLeaf(va2 + 0x20_0000, level: .page2MiB)
  let smallLeaf = translation.leaf(va2)
  #expect(leafBase == expected)
  #expect(leafInterior == expected)
  #expect(leafEnd == expected)
  #expect(leafAfter == nil)
  #expect(smallLeaf == nil)
  let overlappingBase = translation.insert(virtual: va2 + 4096, physical: 0x50000, write: true, execute: false)
  let duplicateLarge = translation.insertLarge(virtual: va2, physical: 0x40_0000, write: true, execute: false, level: .page2MiB)
  #expect(!overlappingBase)
  #expect(!duplicateLarge)

  let va1: UInt64 = UInt64(1) << 39
  let pa1: UInt64 = 0x4000_0000
  let inserted1 = translation.insertLarge(virtual: va1, physical: pa1, write: false, execute: true, level: .page1GiB)
  #expect(inserted1)
  let leaf1End = translation.largeLeaf(va1 + 0x3fff_f000, level: .page1GiB)
  let leaf1WrongLevel = translation.largeLeaf(va1 + 0x3fff_f000, level: .page2MiB)
  #expect(leaf1End != nil)
  #expect(leaf1WrongLevel == nil)
  #expect(translation.usedPages == 4)

  let misalignedVirtual = translation.insertLarge(virtual: va2 + 4096, physical: pa2, write: true, execute: false, level: .page2MiB)
  let misalignedPhysical = translation.insertLarge(virtual: va2, physical: pa2 + 4096, write: true, execute: false, level: .page2MiB)
  let belowUser = translation.insertLarge(virtual: 1 << 20, physical: pa2, write: true, execute: false, level: .page2MiB)
  let beyondUser = translation.insertLarge(virtual: UInt64(1) << 47, physical: pa1, write: true, execute: false, level: .page1GiB)
  #expect(!misalignedVirtual)
  #expect(!misalignedPhysical)
  #expect(!belowUser)
  #expect(!beyondUser)
}

@Test func x64LargePageVirtualRangeMayEndExactlyAtTheUserBoundary() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var translation = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 52)
  else {
    Issue.record("init")
    return
  }
  let oneGiB = UInt64(1) << 30
  let endAtBoundary = (UInt64(1) << 47) - oneGiB
  let inserted = translation.insertLarge(
    virtual: endAtBoundary, physical: 0x4000_0000, write: true, execute: false,
    level: .page1GiB)
  let lastLeaf = translation.largeLeaf(endAtBoundary + oneGiB - 4096, level: .page1GiB)
  #expect(inserted)
  #expect(lastLeaf != nil)
}
