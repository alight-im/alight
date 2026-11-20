import TarwinArchX64
import Testing

@Test func x64CR3EncodesPCIDAndNoFlushOnlyWhenPCIDIsEnabled() {
  let root: UInt64 = 0x100000
  #expect(
    x64CR3Value(rootPhysical: root, paBits: 52, pcid: 5, pcidEnabled: true, noFlush: true)
      == (UInt64(1) << 63) | root | 5)
  #expect(
    x64CR3Value(rootPhysical: root, paBits: 52, pcid: 4095, pcidEnabled: true, noFlush: false)
      == root | 4095)
  #expect(x64CR3Value(rootPhysical: root, paBits: 52, pcid: 0, pcidEnabled: false, noFlush: false) == root)
  #expect(x64CR3Value(rootPhysical: root, paBits: 52, pcid: 1, pcidEnabled: false, noFlush: false) == nil)
  #expect(x64CR3Value(rootPhysical: root, paBits: 52, pcid: 0, pcidEnabled: false, noFlush: true) == nil)
  #expect(x64CR3Value(rootPhysical: root, paBits: 52, pcid: 4096, pcidEnabled: true, noFlush: false) == nil)
  #expect(x64CR3Value(rootPhysical: root + 1, paBits: 52, pcid: 0, pcidEnabled: true, noFlush: false) == nil)
  #expect(x64CR3Value(rootPhysical: UInt64(1) << 40, paBits: 40, pcid: 0, pcidEnabled: true, noFlush: false) == nil)
}

@Test func x64FinishedRootCarriesPhysicalWidthIntoCR3Encoding() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let kernelStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  defer { storage.deallocate(); kernelStorage.deallocate() }
  guard var translation = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 40),
    var kernel = X64KernelTranslation(backing: kernelStorage, physical: 0x800000, paBits: 40)
  else {
    Issue.record("init")
    return
  }
  let inserted = translation.insert(virtual: 1 << 32, physical: 0x40000, write: true, execute: false)
  #expect(inserted)
  let kernelInserted = kernel.insert(
    virtual: x64KernelHalfBase(la57: false), physical: 0x900000,
    write: false, execute: true)
  let kernelFrozen = kernel.freezeTemplate()
  let kernelImported = translation.importKernelHalf(kernel)
  #expect(kernelInserted)
  #expect(kernelFrozen)
  #expect(kernelImported)
  guard let finished = translation.finish() else {
    Issue.record("finish")
    return
  }
  let encoded = finished.cr3Value(pcid: 7, pcidEnabled: true, noFlush: true)
  #expect(finished.paBits == 40)
  #expect(encoded == (UInt64(1) << 63) | 0x100000 | 7)
}
