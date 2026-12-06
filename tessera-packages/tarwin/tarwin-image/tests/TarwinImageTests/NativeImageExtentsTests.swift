import TarwinImage
import Testing

@Suite struct NativeImageExtentsTests {
  private func make(
    codeStart: UInt64 = 4096, codeEnd: UInt64 = 8192, readOnlyEnd: UInt64 = 12288,
    relocatedEnd: UInt64 = 16384, imageEnd: UInt64 = 20480
  ) -> NativeImageExtents? {
    NativeImageExtents(
      architecture: .x64, codeStart: codeStart, codeEnd: codeEnd,
      readOnlyEnd: readOnlyEnd, relocatedEnd: relocatedEnd, imageEnd: imageEnd)
  }

  @Test func roleIndependentExtentsMayExceedTheKernelLatticeCeiling() {
    let beyond = kernelImageByteLimit + 4096
    let extents = NativeImageExtents(
      architecture: .x64, codeStart: 4096, codeEnd: 8192,
      readOnlyEnd: 8192, relocatedEnd: 8192, imageEnd: beyond)
    #expect(extents?.imageEnd == beyond)
    #expect(
      KernelImageExtents(
        architecture: .x64, codeStart: 4096, codeEnd: 8192,
        readOnlyEnd: 8192, relocatedEnd: 8192, imageEnd: beyond) == nil)
  }

  @Test func extentShapeIsPageAlignedAscendingAndHasNonemptyCode() {
    #expect(make() != nil)
    #expect(make(codeStart: 0) == nil)
    #expect(make(codeEnd: 4096) == nil)
    #expect(make(readOnlyEnd: 4096) == nil)
    #expect(make(relocatedEnd: 8192) == nil)
    #expect(make(imageEnd: 12288) == nil)
    #expect(make(codeEnd: 8191) == nil)
    #expect(make(imageEnd: 20481) == nil)
  }
}
