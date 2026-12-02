import TarwinArchRv64
import Testing

@Test func rvFinishedRootSATPUsesTheBuilderTranslationMode() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  let kernelStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate(); kernelStorage.deallocate() }
  guard var translation = RvUserTranslation(backing: storage, physical: 0x100000, sv57: true),
    var kernel = RvKernelTranslation(backing: kernelStorage, physical: 0x800000, sv57: true)
  else {
    Issue.record("init")
    return
  }
  let inserted = translation.insert(virtual: 1 << 32, physical: 0x40000, write: true, execute: false)
  #expect(inserted)
  let kernelInserted = kernel.insert(
    virtual: rvKernelHalfBase(sv57: true), physical: 0x900000,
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
  let satp = finished.satp(asid: 7)
  let isSv57 = finished.sv57
  #expect(isSv57)
  #expect(satp == (Rv64Satp.modeSv57 << 60) | (UInt64(7) << 44) | (0x100000 >> 12))
  #expect(satp != Rv64Satp.sv48(rootPhysical: 0x100000, asid: 7))
}
