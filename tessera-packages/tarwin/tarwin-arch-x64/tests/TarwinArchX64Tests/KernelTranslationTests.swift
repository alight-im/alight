import TarwinArchX64
import Testing

@Test func x64KernelTemplateFreezesAndUserRootImportsUpperHalf() {
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let userBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { kernelBacking.deallocate(); userBacking.deallocate() }
  guard var kernel = X64KernelTranslation(
    backing: kernelBacking, physical: 0x100000, paBits: 44),
    var user = X64UserTranslation(backing: userBacking, physical: 0x200000, paBits: 44)
  else {
    Issue.record("missing translation builder")
    return
  }
  let kernelBase = x64KernelHalfBase(la57: false)
  let kernelPhysical: UInt64 = 0x300000
  #expect(x64CanonicalKernelAddress(kernelBase, la57: false))
  #expect(!x64CanonicalKernelAddress((UInt64(1) << 47) - 1, la57: false))
  let rejectedLower = kernel.insert(
    virtual: UInt64(1) << 32, physical: kernelPhysical, write: false, execute: true)
  let insertedCode = kernel.insert(
    virtual: kernelBase, physical: kernelPhysical, write: false, execute: true, global: true)
  let insertedDevice = kernel.insertDevice(virtual: kernelBase + 4096, physical: 0x400000, write: true)
  let insertedShadow = kernel.insertShadow(virtual: kernelBase + 4 * 4096, physical: 0x600000)
  #expect(!rejectedLower)
  #expect(insertedCode)
  #expect(insertedDevice)
  #expect(insertedShadow)

  let beforeSelfMap = kernel.usedPages
  let rejectedSelfMap = kernel.insert(
    virtual: kernelBase + 8192, physical: 0x101000, write: true, execute: false)
  let importBeforeFreeze = user.importKernelHalf(kernel)
  let froze = kernel.freezeTemplate()
  #expect(!rejectedSelfMap)
  #expect(kernel.usedPages == beforeSelfMap)
  #expect(!importBeforeFreeze)
  #expect(froze)

  let codeLeaf = x64KernelPageCached(
    kernelPhysical, paBits: 44, write: false, execute: true, cachePolicy: .writeBack, global: true)
  #expect(kernel.leaf(kernelBase) == codeLeaf)
  #expect(codeLeaf & 4 == 0)
  #expect(codeLeaf & 2 == 0)
  #expect(codeLeaf & (UInt64(1) << 63) == 0)
  #expect(codeLeaf & (UInt64(1) << 8) != 0)
  let deviceLeaf = kernel.leaf(kernelBase + 4096)
  #expect(deviceLeaf != nil)
  #expect(deviceLeaf! & (UInt64(1) << 63) != 0)
  #expect(deviceLeaf! & (UInt64(1) << 8) == 0)
  let shadowLeaf = kernel.leaf(kernelBase + 4 * 4096)
  #expect(shadowLeaf == x64SupervisorShadowStackPage(0x600000, paBits: 44))
  #expect(shadowLeaf != nil)
  #expect(shadowLeaf! & 2 == 0)
  #expect(shadowLeaf! & 4 == 0)
  #expect(shadowLeaf! & (1 << 6) != 0)
  #expect(shadowLeaf! & (UInt64(1) << 8) == 0)
  #expect(shadowLeaf! & (UInt64(1) << 63) != 0)
  #expect(x64SupervisorShadowStackPage(0x600001, paBits: 44) == 0)
  #expect(x64SupervisorShadowStackPage(UInt64(1) << 44, paBits: 44) == 0)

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
  #expect(user.topLevelEntry(0)! & 4095 == 7)
  #expect(kernel.topLevelEntry(256) != nil)
  #expect(kernel.topLevelEntry(256)! & 4095 == 3)
  for index in 256..<512 {
    #expect(user.topLevelEntry(UInt16(index)) == kernel.topLevelEntry(UInt16(index)))
  }
  let frozenPages = kernel.usedPages
  let insertAfterFreeze = kernel.insert(
    virtual: kernelBase + 3 * 4096, physical: 0x501000, write: true, execute: false)
  let shadowAfterFreeze = kernel.insertShadow(virtual: kernelBase + 5 * 4096, physical: 0x601000)
  #expect(!insertAfterFreeze)
  #expect(!shadowAfterFreeze)
  #expect(kernel.usedPages == frozenPages)
  guard let finishedKernel = kernel.finish() else {
    Issue.record("kernel finish")
    return
  }
  let finishedLA57 = finishedKernel.la57
  #expect(finishedKernel.physical == 0x100000)
  #expect(!finishedLA57)
  #expect(finishedKernel.paBits == 44)
}

@Test func x64KernelLargeLeavesAndPagingModeBoundariesAreExact() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else {
    Issue.record("missing kernel translation")
    return
  }
  let base = x64KernelHalfBase(la57: false)
  let largeVA = base + (UInt64(1) << 39)
  let insertedLarge = kernel.insertLarge(
    virtual: largeVA, physical: 0x40000000, write: true, execute: false,
    level: .page1GiB, global: true)
  #expect(insertedLarge)
  let leaf = x64KernelLargePageCached(
    0x40000000, paBits: 44, write: true, execute: false, cachePolicy: .writeBack,
    level: .page1GiB, global: true)
  #expect(kernel.largeLeaf(largeVA, level: .page1GiB) == leaf)
  #expect(leaf & (UInt64(1) << 7) != 0)
  #expect(leaf & 4 == 0)
  #expect(leaf & 2 != 0)
  #expect(leaf & (UInt64(1) << 63) != 0)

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

  #expect(x64KernelHalfBase(la57: false) == 0xffff800000000000)
  #expect(x64KernelHalfBase(la57: true) == 0xff00000000000000)
}

@Test func x64UserRootCannotFinishWithoutKernelHalfImport() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var user = X64UserTranslation(backing: storage, physical: 0x200000, paBits: 44)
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
