import TarwinArchRv64
import Testing

@Test func rvKernelTemplateFreezesAndUserRootImportsUpperHalf() {
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let userBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { kernelBacking.deallocate(); userBacking.deallocate() }
  guard var kernel = RvKernelTranslation(backing: kernelBacking, physical: 0x100000),
    var user = RvUserTranslation(backing: userBacking, physical: 0x200000)
  else {
    Issue.record("missing translation builder")
    return
  }
  let kernelBase = rvKernelHalfBase(sv57: false)
  let kernelPhysical: UInt64 = 0x300000
  #expect(rvCanonicalKernelAddress(kernelBase, sv57: false))
  #expect(!rvCanonicalKernelAddress((UInt64(1) << 47) - 1, sv57: false))
  let rejectedLower = kernel.insert(
    virtual: UInt64(1) << 32, physical: kernelPhysical, write: false, execute: true)
  let insertedCode = kernel.insert(
    virtual: kernelBase, physical: kernelPhysical, write: false, execute: true, global: true)
  let insertedDevice = kernel.insertDevice(virtual: kernelBase + 4096, physical: 0x400000, write: true)
  let insertedShadow = kernel.insertShadow(virtual: kernelBase + 8192, physical: 0x600000)
  #expect(!rejectedLower)
  #expect(insertedCode)
  #expect(insertedDevice)
  #expect(insertedShadow)

  let beforeSelfMap = kernel.usedPages
  let rejectedSelfMap = kernel.insert(
    virtual: kernelBase + 12288, physical: 0x101000, write: true, execute: false)
  let importBeforeFreeze = user.importKernelHalf(kernel)
  let froze = kernel.freezeTemplate()
  #expect(!rejectedSelfMap)
  #expect(kernel.usedPages == beforeSelfMap)
  #expect(!importBeforeFreeze)
  #expect(froze)

  let codeLeaf = rvKernelPageCached(
    kernelPhysical, write: false, execute: true, cachePolicy: .writeBack, global: true)
  #expect(kernel.leaf(kernelBase) == codeLeaf)
  #expect(codeLeaf & 16 == 0)
  #expect(codeLeaf & 4 == 0)
  #expect(codeLeaf & 8 != 0)
  #expect(codeLeaf & 64 != 0)
  #expect(codeLeaf & 128 == 0)
  #expect(codeLeaf & 32 != 0)
  let deviceLeaf = kernel.leaf(kernelBase + 4096)
  #expect(deviceLeaf != nil)
  #expect(deviceLeaf! & 8 == 0)
  #expect(deviceLeaf! & 32 == 0)
  #expect((deviceLeaf! >> 61) & 3 == 2)
  let shadowLeaf = kernel.leaf(kernelBase + 8192)
  #expect(shadowLeaf == rvSupervisorShadowStackPage(0x600000))
  #expect(shadowLeaf != nil)
  #expect(shadowLeaf! & 2 == 0)
  #expect(shadowLeaf! & 4 != 0)
  #expect(shadowLeaf! & 8 == 0)
  #expect(shadowLeaf! & 16 == 0)
  #expect(shadowLeaf! & 32 == 0)

  let insertedUser = user.insert(
    virtual: UInt64(1) << 32, physical: 0x500000, write: true, execute: false)
  let imported = user.importKernelHalf(kernel)
  let secondImport = user.importKernelHalf(kernel)
  let frozenState = kernel.isFrozen
  #expect(insertedUser)
  #expect(frozenState)
  #expect(imported)
  #expect(!secondImport)

  #expect(user.topLevelEntry(0) != nil)
  #expect(kernel.topLevelEntry(256) != nil)
  for index in 256..<512 {
    #expect(user.topLevelEntry(UInt16(index)) == kernel.topLevelEntry(UInt16(index)))
  }
  let frozenPages = kernel.usedPages
  let insertAfterFreeze = kernel.insert(
    virtual: kernelBase + 3 * 4096, physical: 0x501000, write: true, execute: false)
  let shadowAfterFreeze = kernel.insertShadow(virtual: kernelBase + 4 * 4096, physical: 0x601000)
  #expect(!insertAfterFreeze)
  #expect(!shadowAfterFreeze)
  #expect(kernel.usedPages == frozenPages)
  guard let finishedKernel = kernel.finish() else {
    Issue.record("kernel finish")
    return
  }
  let finishedSv57 = finishedKernel.sv57
  #expect(finishedKernel.physical == 0x100000)
  #expect(!finishedSv57)
}

@Test func rvKernelLargeLeavesAndPagingModeBoundariesAreExact() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = RvKernelTranslation(backing: backing, physical: 0x100000)
  else {
    Issue.record("missing kernel translation")
    return
  }
  let base = rvKernelHalfBase(sv57: false)
  let largeVA = base + (UInt64(1) << 39)
  let insertedLarge = kernel.insertLarge(
    virtual: largeVA, physical: 0x40000000, write: true, execute: false,
    level: .page1GiB, global: true)
  #expect(insertedLarge)
  let leaf = rvKernelLargePageCached(
    0x40000000, write: true, execute: false, cachePolicy: .writeBack,
    level: .page1GiB, global: true)
  #expect(kernel.largeLeaf(largeVA, level: .page1GiB) == leaf)
  #expect(leaf & 16 == 0)
  #expect(leaf & 4 != 0)
  #expect(leaf & 8 == 0)
  #expect(leaf & 64 != 0)
  #expect(leaf & 128 != 0)

  let misalignedLarge = kernel.insertLarge(
    virtual: largeVA + 4096, physical: 0x80000000, write: true, execute: false,
    level: .page1GiB)
  let writableExecutable = kernel.insert(
    virtual: base + (UInt64(1) << 39), physical: 0x500000, write: true, execute: true)
  let overlappingTables = kernel.insert(
    virtual: base + 4096, physical: 0x104000, write: true, execute: false)
  #expect(!misalignedLarge)
  #expect(!writableExecutable)
  #expect(!overlappingTables)

  #expect(rvKernelHalfBase(sv57: false) == 0xffff800000000000)
  #expect(rvKernelHalfBase(sv57: true) == 0xff00000000000000)
  #expect(rvTrapVectorValid(0xffff800000000000, sv57: false))
  #expect(!rvTrapVectorValid(0xffff800000000000 - 4096, sv57: false))
  #expect(rvTrapVectorValid(0xff00000000000000, sv57: true))
  #expect(!rvTrapVectorValid(0xff00000000000000 - 4096, sv57: true))
  #expect(!rvTrapVectorValid(0xffff800000000002, sv57: false))
}

@Test func rvUserRootCannotFinishWithoutKernelHalfImport() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var user = RvUserTranslation(backing: storage, physical: 0x200000)
  else {
    Issue.record("missing user translation")
    return
  }
  let insertedUser = user.insert(virtual: UInt64(1) << 32, physical: 0x500000, write: true, execute: false)
  #expect(insertedUser)
  if user.finish() != nil {
    Issue.record("user root finished without its kernel half")
  }
}
