import KCore
import TarwinArchRv64
import Testing

@Test func descriptorTests() {
  #expect(rvUserPage(0x3000, write: true, execute: false) == 0xc17)
  #expect(rvUserPage(0x3000, write: false, execute: true) == 0xc1b)
  #expect(rvUserPage(1, write: true, execute: false) == 0)
  #expect(rvUserPage(0, write: true, execute: true) == 0)
  #expect(rvUserPage(UInt64(1) << 56, write: false, execute: false) == 0)
  #expect(rvWalkIndex(0x3fe0_0000, levelFromLeaf: 1, sv57: false) == 511)
  #expect(rvWalkIndex(0, levelFromLeaf: 4, sv57: false) == 512)
}

@Test func cachePolicyPbmtAttributes() {
  let base = rvUserPage(0x2000, write: true, execute: false)
  #expect(base == rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .writeBack))
  #expect(base & (UInt64(3) << 61) == 0)
  let combining = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(combining == base | (UInt64(1) << 61))
  let uncached = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .uncached)
  #expect(uncached == combining)
  let device = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .device)
  #expect(device == base | (UInt64(2) << 61))
  #expect(rvUserPageCached(1, write: true, execute: false, cachePolicy: .device) == 0)
  #expect(rvUserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!rvUserLeafMatchesCachePolicy(base, cachePolicy: .device))
  #expect(rvUserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(rvUserLeafMatchesCachePolicy(combining, cachePolicy: .uncached))
  #expect(rvUserLeafMatchesCachePolicy(device, cachePolicy: .device))
  #expect(!rvUserLeafMatchesCachePolicy(device, cachePolicy: .uncached))
  #expect(!rvUserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
}

@Test func sfenceVmaAndStaleLeafInvalidation() {
  let va: UInt64 = 1 << 32
  let ops = rvSfenceVmaOperands(va: va, asid: 3)
  #expect(ops?.rs1 == va && ops?.rs2 == 3)
  let all = rvSfenceVmaOperands(va: 0, asid: 0)
  #expect(all?.rs1 == 0 && all?.rs2 == 0)
  #expect(rvSfenceVmaOperands(va: va + 1, asid: 3) == nil)
  let wholeASID = rvSfenceVmaOperands(va: 0, asid: 3)
  #expect(wholeASID?.rs1 == 0 && wholeASID?.rs2 == 3)
  #expect(rvCanonicalAddress(0x0000_7fff_ffff_f000, sv57: false))
  #expect(rvCanonicalAddress(0xffff_8000_0000_0000, sv57: false))
  #expect(!rvCanonicalAddress(0x0000_8000_0000_0000, sv57: false))
  #expect(rvCanonicalAddress(0xff00_0000_0000_0000, sv57: true))
  #expect(!rvCanonicalAddress(0x0100_0000_0000_0000, sv57: true))
  #expect(rvSfenceVmaOperands(va: 0x0000_8000_0000_0000, asid: 3) == nil)
  #expect(rvSfenceVmaOperands(va: 0xffff_8000_0000_0000, asid: 3)?.rs1 == 0xffff_8000_0000_0000)
  #expect(rvSfenceVmaOperands(va: 0xff00_0000_0000_0000, asid: 3, sv57: true)?.rs1 == 0xff00_0000_0000_0000)
  #expect(rvSfenceVmaOperands(va: 0xff00_0000_0000_0000, asid: 3) == nil)
  let leaf = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .writeBack)
  #expect(rvStaleLeafInvalidation(leaf: leaf, va: va, asid: 3, cachePolicy: .writeBack, publishedGeneration: 2, currentGeneration: 2) == nil)
  #expect(rvStaleLeafInvalidation(leaf: leaf, va: va, asid: 3, cachePolicy: .writeBack, publishedGeneration: 2, currentGeneration: 3) == nil)
  let stale = rvStaleLeafInvalidation(leaf: leaf, va: va, asid: 3, cachePolicy: .device, publishedGeneration: 2, currentGeneration: 3)
  #expect(stale?.operation == .sinvalVma && stale?.rs1 == va && stale?.rs2 == 3)
  let broadFallback = rvLeafVmaInvalidation(va: va, asid: 3, svinval: false)
  #expect(broadFallback?.operation == .sfenceVma)
  #expect(rvLeafVmaInvalidation(va: 0, asid: 3) == nil)
  #expect(rvLeafVmaInvalidation(va: va + 1, asid: 3) == nil)
}

@Test func userTranslationBuildsTablesWithPolicyLeaves() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let kernelStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  defer { storage.deallocate(); kernelStorage.deallocate() }
  let root: UInt64 = 0x100000
  guard var t = RvUserTranslation(backing: storage, physical: root),
    var kernel = RvKernelTranslation(backing: kernelStorage, physical: 0x800000)
  else {
    Issue.record("init")
    return
  }
  let kernelInserted = kernel.insert(
    virtual: rvKernelHalfBase(sv57: false), physical: 0x900000,
    write: false, execute: true)
  let kernelFrozen = kernel.freezeTemplate()
  #expect(kernelInserted)
  #expect(kernelFrozen)
  let va: UInt64 = 1 << 32
  let first = t.insert(virtual: va, physical: 0x40000, write: true, execute: false)
  let device = t.insertCached(
    virtual: va + 2 * 4096 * 512, physical: 0x44000, write: true, execute: false,
    cachePolicy: .device)
  #expect(first && device)
  let dupInsert = t.insert(virtual: va, physical: 0x48000, write: true, execute: false)
  let lowInsert = t.insert(virtual: 1 << 20, physical: 0x40000, write: true, execute: false)
  let highInsert = t.insert(virtual: UInt64(1) << 47, physical: 0x40000, write: true, execute: false)
  #expect(!dupInsert && !lowInsert && !highInsert)
  let leafA = t.leaf(va)
  let leafB = t.leaf(va + 2 * 4096 * 512)
  let leafNone = t.leaf(va + 4096)
  #expect(leafA == rvUserPage(0x40000, write: true, execute: false))
  #expect(leafB == rvUserPageCached(0x44000, write: true, execute: false, cachePolicy: .device))
  #expect(leafB != nil && rvUserLeafMatchesCachePolicy(leafB!, cachePolicy: .device))
  #expect(leafNone == nil)
  #expect(t.leaf(va + 1) == nil)
  let words = storage.bindMemory(to: UInt64.self)
  #expect(words[0] == (((root + 4096) >> 12) << 10) | 1)
  let kernelImported = t.importKernelHalf(kernel)
  #expect(kernelImported)
  guard let finished = t.finish() else {
    Issue.record("finish")
    return
  }
  #expect(finished.physical == root && !finished.sv57)
}

@Test func userTranslationFailedCapacityIsNonMutating() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var t = RvUserTranslation(backing: storage, physical: 0x100000) else {
    Issue.record("init")
    return
  }
  // As on x64, a base-page insertion in top-level slot zero needs three new
  // tables. Its failure must not consume the single table a 1 GiB leaf in
  // top-level slot one can use.
  let smallInsert = t.insert(virtual: 1 << 32, physical: 0x40000, write: true, execute: false)
  #expect(!smallInsert)
  #expect(t.usedPages == 1)
  let largeInsert = t.insertLarge(
    virtual: UInt64(1) << 39, physical: UInt64(1) << 30, write: true, execute: false,
    level: .page1GiB)
  #expect(largeInsert)
  #expect(t.usedPages == 2)
  #expect(t.largeLeaf(UInt64(1) << 39, level: .page1GiB) != nil)
}

@Test func userTranslationBackingBeyond255PagesDoesNotTrapCapacityCheck() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 260 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var t = RvUserTranslation(backing: storage, physical: 0x100000) else {
    Issue.record("init")
    return
  }
  let inserted = t.insert(virtual: 1 << 32, physical: 0x40000, write: true, execute: false)
  #expect(inserted)
}

@Test func hfenceGvmaOperands() {
  let gpa: UInt64 = 1 << 20
  let ops = rvHfenceGvmaOperands(gpa: gpa, vmid: 3)
  #expect(ops?.rs1 == gpa >> 2 && ops?.rs2 == 3)
  let all = rvHfenceGvmaOperands(gpa: 0, vmid: 0)
  #expect(all?.rs1 == 0 && all?.rs2 == 0)
  #expect(rvHfenceGvmaOperands(gpa: gpa + 1, vmid: 3) == nil)
  let allForVM = rvHfenceGvmaOperands(gpa: 0, vmid: 3)
  #expect(allForVM?.rs1 == 0 && allForVM?.rs2 == 3)
  #expect(rvHfenceGvmaOperands(gpa: UInt64(1) << 50, vmid: 3) == nil)
}
