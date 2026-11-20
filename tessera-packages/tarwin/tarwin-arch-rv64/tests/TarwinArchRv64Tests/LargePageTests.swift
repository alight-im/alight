import KCore
import TarwinArchRv64
import Testing

@Test func rvLargeAndNapotLeafEncodingsAreArchitectural() {
  let pa2: UInt64 = 0x20_0000
  let wb = rvUserLargePage(pa2, write: true, execute: false, level: .page2MiB)
  #expect(wb == ((pa2 >> 12) << 10) | 0x17)
  #expect(wb & (UInt64(1) << 63) == 0)
  let nc = rvUserLargePageCached(
    pa2, write: true, execute: false, cachePolicy: .writeCombining, level: .page2MiB)
  #expect(nc == wb | (UInt64(1) << 61))
  let io = rvUserLargePageCached(
    pa2, write: true, execute: false, cachePolicy: .device, level: .page2MiB)
  #expect(io == wb | (UInt64(2) << 61))
  #expect(rvUserLargePage(pa2 + 4096, write: true, execute: false, level: .page2MiB) == 0)
  #expect(rvUserLargePage(pa2, write: true, execute: true, level: .page2MiB) == 0)

  let napotPA: UInt64 = 0x1_0000
  let napot = rvUserNapot64KiBPage(napotPA, write: false, execute: false)
  #expect(napot & (UInt64(1) << 63) != 0)
  #expect((napot >> 10) & 0xf == 8)
  #expect(napot & 0x1f == 0x13)
  #expect(rvUserNapot64KiBPage(napotPA + 4096, write: false, execute: false) == 0)
  let napotNC = rvUserNapot64KiBPageCached(
    napotPA, write: true, execute: false, cachePolicy: .uncached)
  #expect((napotNC >> 61) & 3 == 1)
}

@Test func rvNapot64KiBReplicatesAllSixteenFinalLevelEntries() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 10 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var translation = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("init")
    return
  }
  let va: UInt64 = 1 << 32
  let pa: UInt64 = 0x1_0000
  let inserted = translation.insertNapot64KiBCached(
    virtual: va, physical: pa, write: true, execute: false, cachePolicy: .writeBack)
  #expect(inserted)
  #expect(translation.usedPages == 4)
  let expected = rvUserNapot64KiBPage(pa, write: true, execute: false)
  var replicated = true
  for page in 0..<16 {
    replicated = replicated && translation.leaf(va + UInt64(page) * 4096) == expected
  }
  let after = translation.leaf(va + 65536)
  #expect(replicated)
  #expect(after == nil)
  let overlappingBase = translation.insert(virtual: va + 4096, physical: 0x50000, write: true, execute: false)
  let duplicate = translation.insertNapot64KiB(
    virtual: va, physical: 0x20_0000, write: true, execute: false)
  let misalignedVirtual = translation.insertNapot64KiB(
    virtual: va + 4096, physical: 0x20_0000, write: true, execute: false)
  let belowUser = translation.insertNapot64KiB(
    virtual: 1 << 20, physical: 0x20_0000, write: true, execute: false)
  #expect(!overlappingBase)
  #expect(!duplicate)
  #expect(!misalignedVirtual)
  #expect(!belowUser)
}

@Test func rvLargePagesInstallAtTheirArchitecturalLevel() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 10 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var translation = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("init")
    return
  }
  let va2: UInt64 = 1 << 32
  let pa2: UInt64 = 0x20_0000
  let inserted2 = translation.insertLargeCached(
    virtual: va2, physical: pa2, write: true, execute: false,
    cachePolicy: .device, level: .page2MiB)
  #expect(inserted2)
  #expect(translation.usedPages == 3)
  let expected2 = rvUserLargePageCached(
    pa2, write: true, execute: false, cachePolicy: .device, level: .page2MiB)
  let leafBase = translation.largeLeaf(va2, level: .page2MiB)
  let leafEnd = translation.largeLeaf(va2 + 0x1f_f000, level: .page2MiB)
  let leafAfter = translation.largeLeaf(va2 + 0x20_0000, level: .page2MiB)
  let smallLeaf = translation.leaf(va2)
  #expect(leafBase == expected2)
  #expect(leafEnd == expected2)
  #expect(leafAfter == nil)
  #expect(smallLeaf == nil)
  let overlappingBase = translation.insert(virtual: va2 + 4096, physical: 0x50000, write: true, execute: false)
  #expect(!overlappingBase)

  let va1: UInt64 = UInt64(1) << 39
  let pa1: UInt64 = 0x4000_0000
  let inserted1 = translation.insertLarge(virtual: va1, physical: pa1, write: false, execute: true, level: .page1GiB)
  #expect(inserted1)
  let leaf1End = translation.largeLeaf(va1 + 0x3fff_f000, level: .page1GiB)
  let leaf1WrongLevel = translation.largeLeaf(va1 + 0x3fff_f000, level: .page2MiB)
  #expect(leaf1End != nil)
  #expect(leaf1WrongLevel == nil)
  #expect(translation.usedPages == 4)
  let duplicate = translation.insertLarge(virtual: va2, physical: 0x40_0000, write: true, execute: false, level: .page2MiB)
  let misalignedVirtual = translation.insertLarge(virtual: va2 + 4096, physical: pa2, write: true, execute: false, level: .page2MiB)
  let beyondUser = translation.insertLarge(virtual: UInt64(1) << 47, physical: pa1, write: true, execute: false, level: .page1GiB)
  #expect(!duplicate)
  #expect(!misalignedVirtual)
  #expect(!beyondUser)
}
