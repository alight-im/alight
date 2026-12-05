import KCore
import TarwinArchX64
import Testing

@Test func descriptorTests() {
  #expect(x64UserPage(0x3000, paBits: 48, write: true, execute: false) == 0x8000_0000_0000_3007)
  #expect(x64UserPage(0x3000, paBits: 48, write: false, execute: true) == 0x3005)
  #expect(x64UserPage(4095, paBits: 48, write: true, execute: false) == 0)
  #expect(x64UserPage(0, paBits: 48, write: true, execute: true) == 0)
  #expect(x64UserPage(UInt64(1) << 40, paBits: 40, write: false, execute: true) == 0)
  #expect(x64WalkIndex(0x1ff000, levelFromLeaf: 0, la57: false) == 511)
  #expect(x64WalkIndex(UInt64(1) << 48, levelFromLeaf: 4, la57: true) == 1)
}

@Test func cachePolicyPatAttributes() {
  let base = x64UserPage(0x2000, paBits: 52, write: true, execute: false)
  #expect(base == x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeBack))
  #expect(base & 0x98 == 0)
  let combining = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(combining == base | 0x90)
  let uncached = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .uncached)
  #expect(uncached == base | 0x18)
  let device = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .device)
  #expect(device == uncached)
  #expect(x64UserPageCached(1, paBits: 52, write: true, execute: false, cachePolicy: .device) == 0)
  #expect(x64CachePat & 0xff == 0x06)
  #expect((x64CachePat >> 24) & 0xff == 0x00)
  #expect((x64CachePat >> 48) & 0xff == 0x01)
  #expect(x64UserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!x64UserLeafMatchesCachePolicy(base, cachePolicy: .uncached))
  #expect(x64UserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(x64UserLeafMatchesCachePolicy(uncached, cachePolicy: .uncached))
  #expect(x64UserLeafMatchesCachePolicy(uncached, cachePolicy: .device))
  #expect(!x64UserLeafMatchesCachePolicy(combining, cachePolicy: .uncached))
  #expect(!x64UserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
}

@Test func invlpgInvpcidAndStaleLeafInvalidation() {
  let va: UInt64 = 0x0000_7f80_0000_0000
  #expect(x64InvlpgCanonical(va, la57: false) == va)
  #expect(x64InvlpgCanonical(va + 1, la57: false) == nil)
  #expect(x64InvlpgCanonical(0x0010_0000_0000_0000, la57: false) == nil)
  #expect(x64InvlpgCanonical(0xffff_8000_0000_0000, la57: false) == 0xffff_8000_0000_0000)
  let zero = x64InvpcidDescriptor(.individualAddress, pcid: 5, va: va, la57: false)
  #expect(zero?.0 == 5 && zero?.1 == va)
  #expect(x64InvpcidDescriptor(.individualAddress, pcid: 0x1000, va: va, la57: false) == nil)
  #expect(x64InvpcidDescriptor(.singleContext, pcid: 5, va: va, la57: false) == nil)
  let all = x64InvpcidDescriptor(.allExceptGlobal, pcid: 0, va: 0, la57: false)
  #expect(all?.0 == 0 && all?.1 == 0)
  let leaf = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeBack)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeBack, publishedGeneration: 1, currentGeneration: 1) == nil)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeBack, publishedGeneration: 1, currentGeneration: 2) == nil)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeCombining, publishedGeneration: 1, currentGeneration: 2) == va)
}

@Test func invlpgbRegisterSerializationIsArchitectural() {
  let va: UInt64 = 0x0000_7f80_0000_0000
  let operands = x64InvlpgbOperands(
    va: va, pcid: 0x123, pageCount: 7, stride: .largePage,
    matchVirtualAddress: true, matchPCID: true, includeGlobal: true,
    finalOnly: true, includeNested: true, la57: false)
  #expect(operands?.rax == va | 0x3f)
  #expect(operands?.rcx == (UInt64(1) << 31) | 6)
  #expect(operands?.rdx == 0x123 << 16)

  let pcidOnly = x64InvlpgbOperands(
    va: 0, pcid: 7, pageCount: 1, stride: .page,
    matchVirtualAddress: false, matchPCID: true, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false)
  #expect(pcidOnly?.rax == 0x6 && pcidOnly?.rcx == 0 && pcidOnly?.rdx == 7 << 16)
  #expect(x64InvlpgbAllNonGlobalOperands().rax == 4)
  #expect(x64InvlpgbAllIncludingGlobalOperands().rax == 12)

  #expect(x64InvlpgbOperands(
    va: va + 1, pcid: 0, pageCount: 1, stride: .page,
    matchVirtualAddress: true, matchPCID: false, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false) == nil)
  #expect(x64InvlpgbOperands(
    va: va, pcid: 0, pageCount: 0, stride: .page,
    matchVirtualAddress: true, matchPCID: false, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false) == nil)
  #expect(x64InvlpgbOperands(
    va: 1 << 20, pcid: 0, pageCount: 1, stride: .page,
    matchVirtualAddress: false, matchPCID: false, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false) == nil)
  #expect(x64InvlpgbOperands(
    va: 0, pcid: 3, pageCount: 1, stride: .page,
    matchVirtualAddress: false, matchPCID: false, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false) == nil)
  #expect(x64InvlpgbOperands(
    va: 0, pcid: 0x1000, pageCount: 1, stride: .page,
    matchVirtualAddress: false, matchPCID: true, includeGlobal: false,
    finalOnly: false, includeNested: false, la57: false) == nil)
}

@Test func userTranslationBuildsTablesWithPolicyLeaves() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let kernelStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  defer { storage.deallocate(); kernelStorage.deallocate() }
  let root: UInt64 = 0x100000
  guard var t = X64UserTranslation(backing: storage, physical: root, paBits: 52),
    var kernel = X64KernelTranslation(backing: kernelStorage, physical: 0x800000, paBits: 52)
  else {
    Issue.record("init")
    return
  }
  let kernelInserted = kernel.insert(
    virtual: x64KernelHalfBase(la57: false), physical: 0x900000,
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
  #expect(leafA == x64UserPage(0x40000, paBits: 52, write: true, execute: false))
  #expect(leafB == x64UserPageCached(0x44000, paBits: 52, write: true, execute: false, cachePolicy: .device))
  #expect(leafB != nil && x64UserLeafMatchesCachePolicy(leafB!, cachePolicy: .device))
  #expect(leafNone == nil)
  #expect(t.leaf(va + 1) == nil)
  let words = storage.bindMemory(to: UInt64.self)
  #expect(words[0] == root + 4096 + 7)
  let kernelImported = t.importKernelHalf(kernel)
  #expect(kernelImported)
  guard let finished = t.finish() else {
    Issue.record("finish")
    return
  }
  #expect(finished.physical == root && !finished.la57)
}

@Test func userTranslationFailedCapacityIsNonMutating() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var t = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 52) else {
    Issue.record("init")
    return
  }
  // A 4 KiB mapping in PML4 slot zero needs three new tables but only two
  // backing pages remain. The failed attempt must leave both free for a
  // 1 GiB leaf in a different top-level slot, which needs only one.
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
  guard var t = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 52) else {
    Issue.record("init")
    return
  }
  let inserted = t.insert(virtual: 1 << 32, physical: 0x40000, write: true, execute: false)
  #expect(inserted)
}

@Test func inveptDescriptors() {
  let eptp: UInt64 = 0x100000 | 0x1e
  let single = x64InveptDescriptor(.singleContext, eptp: eptp)
  #expect(single?.low == eptp && single?.high == 0)
  #expect(x64InveptDescriptor(.singleContext, eptp: eptp | 1) == nil)
  #expect(x64InveptDescriptor(.singleContext, eptp: 0x1e) == nil)
  let all = x64InveptDescriptor(.allContexts, eptp: 0)
  #expect(all?.low == 0 && all?.high == 0)
  #expect(x64InveptDescriptor(.allContexts, eptp: eptp) == nil)
}

@Test func vtdTranslationBuildsDeviceOnlyTables() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x100000
  guard var t = VtdTranslation(backing: storage, physical: root, apertureLimit: UInt64(1) << 39)
  else {
    Issue.record("init")
    return
  }
  let first = t.insert(iova: 0x4000_0000, physical: 0x40000, permissions: 3)
  #expect(first)
  let leafA = t.leaf(0x4000_0000)
  #expect(leafA == 0x40003)
  #expect(t.leaf(0x4000_1000) == nil)
  #expect(t.leaf(0x4000_0001) == nil)
  let dupInsert = t.insert(iova: 0x4000_0000, physical: 0x48000, permissions: 3)
  let zeroIova = t.insert(iova: 0, physical: 0x48000, permissions: 3)
  let beyondAperture = t.insert(iova: UInt64(1) << 39, physical: 0x48000, permissions: 3)
  let arenaAliased = t.insert(iova: 0x4000_1000, physical: root + 4096, permissions: 3)
  let badPerms = t.insert(iova: 0x4000_1000, physical: 0x48000, permissions: 0)
  #expect(!dupInsert && !zeroIova && !beyondAperture && !arenaAliased && !badPerms)
  let writeOnly = t.insert(iova: 0x4000_1000, physical: 0x48000, permissions: 2)
  #expect(writeOnly)
  let leafW = t.leaf(0x4000_1000)
  #expect(leafW == 0x48002)
  #expect(VtdTranslation.leaf(physical: 0, permissions: 3) == 0)
  #expect(VtdTranslation.leaf(physical: 0x40000, permissions: 4) == 0)
  guard let finished = t.finish() else {
    Issue.record("finish")
    return
  }
  #expect(finished.physical == root)
}

@Test func vtdTranslationRetiresDeviceLeavesExactly() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x100000
  guard var t = VtdTranslation(backing: storage, physical: root, apertureLimit: UInt64(1) << 39)
  else {
    Issue.record("init")
    return
  }
  let insertA = t.insert(iova: 0x4000_0000, physical: 0x40000, permissions: 3)
  let insertB = t.insert(iova: 0x4000_1000, physical: 0x48000, permissions: 2)
  #expect(insertA && insertB)
  // Refusals change nothing: never-inserted, misaligned, zero and
  // beyond-aperture IOVAs all keep both published leaves intact.
  let absent = t.remove(iova: 0x4000_2000)
  let misaligned = t.remove(iova: 0x4000_0001)
  let zero = t.remove(iova: 0)
  let beyond = t.remove(iova: UInt64(1) << 39)
  #expect(absent == nil && misaligned == nil && zero == nil && beyond == nil)
  #expect(t.leaf(0x4000_0000) == 0x40003)
  #expect(t.leaf(0x4000_1000) == 0x48002)
  // The retirement answers the exact published leaf, clears exactly that
  // entry and leaves its sibling in the same table untouched.
  let retired = t.remove(iova: 0x4000_0000)
  #expect(retired == 0x40003)
  #expect(t.leaf(0x4000_0000) == nil)
  #expect(t.leaf(0x4000_1000) == 0x48002)
  // A second retirement of the same IOVA is a refusal, and the cleared
  // entry accepts a fresh insertion through the surviving tables.
  let twice = t.remove(iova: 0x4000_0000)
  #expect(twice == nil)
  let reinserted = t.insert(iova: 0x4000_0000, physical: 0x4a000, permissions: 1)
  #expect(reinserted)
  #expect(t.leaf(0x4000_0000) == 0x4a001)
  // finish() remains exact about the root after retirements.
  guard let finished = t.finish() else {
    Issue.record("finish")
    return
  }
  #expect(finished.physical == root)
}

@Test func x64IotlbInvalidationEncodesExactOperands() {
  guard let psi = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 5, maxDomain: 255, iova: 0x4000_0000, addressMask: 0)
  else {
    Issue.record("psi")
    return
  }
  #expect(psi.iva == 0x4000_0000)
  #expect(psi.iotlb == (UInt64(1) << 63) | (UInt64(3) << 60) | (3 << 48) | (UInt64(5) << 32))
  guard let dom = x64IotlbInvalidation(
    granularity: .domainSelective, domain: 5, maxDomain: 255, iova: 0, addressMask: 0)
  else {
    Issue.record("domain")
    return
  }
  #expect(dom.iva == nil)
  #expect(dom.iotlb == (UInt64(1) << 63) | (UInt64(2) << 60) | (3 << 48) | (UInt64(5) << 32))
  guard let wide = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 255, iova: 0x8000, addressMask: 2)
  else {
    Issue.record("wide")
    return
  }
  #expect(wide.iva == 0x8002)
  let global = x64IotlbInvalidation(
    granularity: .global, domain: 0, maxDomain: 255, iova: 0, addressMask: 0)
  #expect(global != nil && global?.iva == nil)
  #expect(global?.iotlb == (UInt64(1) << 63) | (UInt64(1) << 60) | (3 << 48))
  let zeroPage = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 5, maxDomain: 255, iova: 0, addressMask: 0)
  let misaligned = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 5, maxDomain: 255, iova: 0x1001, addressMask: 0)
  let maskMisaligned = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 5, maxDomain: 255, iova: 0x1000, addressMask: 1)
  let wideMask = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 5, maxDomain: 255, iova: 0x2000, addressMask: 9)
  let beyondDomain = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 6, maxDomain: 5, iova: 0x1000, addressMask: 0)
  let zeroDomain = x64IotlbInvalidation(
    granularity: .domainSelective, domain: 0, maxDomain: 255, iova: 0, addressMask: 0)
  let overflow = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 255, iova: (UInt64(1) << 39) - 4096,
    addressMask: 1)
  let beyondAperture = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 255, iova: UInt64(1) << 39, addressMask: 0)
  let globalWithDomain = x64IotlbInvalidation(
    granularity: .global, domain: 1, maxDomain: 255, iova: 0, addressMask: 0)
  #expect(zeroPage == nil && misaligned == nil && maskMisaligned == nil && wideMask == nil)
  #expect(beyondDomain == nil && zeroDomain == nil && overflow == nil && beyondAperture == nil)
  #expect(globalWithDomain == nil)
}
