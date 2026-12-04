import Testing
import TarwinArchAarch64

@Test func mmioAccessValidationRequiresKernelRangeAndNaturalAlignment() {
  for format in [ArmDescriptorFormat.bits48, .bits52] {
    let kernel = armKernelHalfBase(format: format)
    #expect(armMMIOAccessValid(kernel, width: 1, format: format))
    #expect(armMMIOAccessValid(kernel + 2, width: 2, format: format))
    #expect(armMMIOAccessValid(kernel + 4, width: 4, format: format))
    #expect(armMMIOAccessValid(kernel + 8, width: 8, format: format))

    #expect(!armMMIOAccessValid(0, width: 1, format: format))
    #expect(!armMMIOAccessValid(kernel + 1, width: 2, format: format))
    #expect(!armMMIOAccessValid(kernel + 2, width: 4, format: format))
    #expect(!armMMIOAccessValid(kernel + 4, width: 8, format: format))
    #expect(!armMMIOAccessValid(kernel, width: 3, format: format))
  }
}

@Test func mmioAccessValidationKeepsThe48BitPolicyHoleClosed() {
  // TTBR1 architecturally translates more of the high half in the 48-bit
  // regime than Tarwin assigns to the kernel. The bottom half of that input
  // range is not device-memory evidence merely because it is canonical.
  let translatedButOutsideKernel = UInt64(0xffff_0000_0000_0000)
  #expect(armStage1CanonicalAddress(translatedButOutsideKernel, format: .bits48))
  #expect(!armMMIOAccessValid(translatedButOutsideKernel, width: 8, format: .bits48))

  // FEAT_LPA2 widens Tarwin's kernel range to the upper 2^52. An address in
  // that extension is valid only when the composition selected that format.
  let lpa2Only = armKernelHalfBase(format: .bits52) + 8
  #expect(armMMIOAccessValid(lpa2Only, width: 8, format: .bits52))
  #expect(!armMMIOAccessValid(lpa2Only, width: 8, format: .bits48))
}

@Test func kernelHalfBasesAreCanonicalAndExactForTheirFormats() {
  let base48 = armKernelHalfBase(format: .bits48)
  let base52 = armKernelHalfBase(format: .bits52)
  #expect(armKernelRangeContains(base48, format: .bits48))
  #expect(!armKernelRangeContains(base48 - 1, format: .bits48))
  #expect(armStage1CanonicalAddress(base48, format: .bits48))
  #expect(armKernelRangeContains(base52, format: .bits52))
  #expect(!armKernelRangeContains(base52 - 1, format: .bits52))
  #expect(armStage1CanonicalAddress(base52, format: .bits52))
}
