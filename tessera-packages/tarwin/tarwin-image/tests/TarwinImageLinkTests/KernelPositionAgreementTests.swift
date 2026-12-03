import Tarboot
import TarwinImage
import Testing

/// tarboot draws the kernel's virtual base (section 7.6) and the kernel
/// refuses a base that is not one of its positions, so the two sides have to
/// state the same set. Every base tarboot can draw must be admissible to the
/// kernel, and tarboot must be able to draw every position of the kernel.
@Test func tarbootDrawsExactlyTheKernelsPositions() throws {
  for architecture in [KernelImageArchitecture.aarch64, .x64, .rv64] {
    let positions = try #require(KernelPositions(machine: architecture.machine))
    #expect(positions.region == kernelImageRegion(architecture))
    #expect(KernelPositions.imageByteLimit == kernelImageByteLimit)
    let page = architecture.pageBytes
    for word: UInt64 in [0, 1, 2, 0x1_5a5a, 0x2_0000, (1 << 18) - 2, (1 << 18) - 1, UInt64.max] {
      let drawn = try #require(positions.base(bytes: page, alignment: page, word: word))
      #expect(kernelVirtualBaseIsAdmissible(architecture, base: drawn, bytes: page))
      #expect(drawn == kernelImagePosition(architecture, index: word & ((1 << 18) - 1)))
      #expect(
        positions.base(bytes: kernelImageByteLimit, alignment: page, word: word) == drawn)
    }
    #expect(positions.base(bytes: kernelImageByteLimit + page, alignment: page, word: 0) == nil)
  }
}
