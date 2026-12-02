import Testing
import TarwinArchX64

private func representativeAVX512Layout(
  opmaskOffset: UInt64 = 832,
  zmmHi256Offset: UInt64 = 1024,
  hi16ZMMOffset: UInt64 = 1536
) -> X64AVX512StorageLayout? {
  X64AVX512StorageLayout(
    opmaskSize: 64, opmaskOffset: opmaskOffset,
    zmmHi256Size: 512, zmmHi256Offset: zmmHi256Offset,
    hi16ZMMSize: 1024, hi16ZMMOffset: hi16ZMMOffset)
}

@Test func avx512StorageLayoutCoversEveryEnumeratedComponentExactly() {
  let layout = representativeAVX512Layout()
  #expect(layout != nil)
  #expect(layout?.storageBytes == 2560)
  #expect(layout?.validStorage(address: 0xffff_8800_0040_0000, count: 2560) == true)
  #expect(layout?.validStorage(address: 0xffff_8800_0040_0000, count: 2559) == false)
  #expect(layout?.validStorage(address: 0xffff_8800_0040_0044, count: 2560) == false)
}

@Test func avx512StorageLayoutRejectsOverlapAndMalformedMachineEvidence() {
  #expect(representativeAVX512Layout(hi16ZMMOffset: 1408) == nil)
  #expect(representativeAVX512Layout(opmaskOffset: 768) == nil)
  #expect(representativeAVX512Layout(zmmHi256Offset: 1088) == nil)
  #expect(X64AVX512StorageLayout(
    opmaskSize: 128, opmaskOffset: 832,
    zmmHi256Size: 512, zmmHi256Offset: 1024,
    hi16ZMMSize: 1024, hi16ZMMOffset: 1536) == nil)
}

@Test func avx512SaveImagesMustNotAlias() {
  #expect(x64XSaveStorageDisjoint(
    firstAddress: 0xffff_8800_0000_0000, firstCount: 2560,
    secondAddress: 0xffff_8800_0000_2000, secondCount: 2560))
  #expect(!x64XSaveStorageDisjoint(
    firstAddress: 0xffff_8800_0000_0000, firstCount: 2560,
    secondAddress: 0xffff_8800_0000_0800, secondCount: 2560))
}

@Test func avx512EvidenceSeparatesInstructionsFromStateControl() {
  let foundationOnly = X64AVX512MachineEvidence(
    cpuid7EBX: 1 << 16, xcr0ValidLow32: 0xe7)
  #expect(foundationOnly.requiresEagerState)
  #expect(foundationOnly.usableEagerState)
  #expect(!foundationOnly.tesseraV4Instructions)

  let missingZMMHi256 = X64AVX512MachineEvidence(
    cpuid7EBX: 1 << 16, xcr0ValidLow32: 0xa7)
  #expect(missingZMMHi256.requiresEagerState)
  #expect(!missingZMMHi256.usableEagerState)

  let v4 = X64AVX512MachineEvidence(
    cpuid7EBX: (1 << 16) | (1 << 17) | (1 << 28) | (1 << 30) | (1 << 31),
    xcr0ValidLow32: 0xe7)
  #expect(v4.tesseraV4Instructions)
  #expect(v4.usableEagerState)
}

@Test func avx512XCR0PublicationIsCompleteAndPreservesOtherComponents() {
  let evidence = X64AVX512MachineEvidence(cpuid7EBX: 1 << 16, xcr0ValidLow32: 0xe7)
  #expect(x64XCR0AVX512MachineValue(current: 7, evidence: evidence) == 0xe7)
  #expect(x64XCR0AVX512Enabled(0xe7))
  #expect(!x64XCR0AVX512Enabled(7))

  let amx = (UInt64(1) << 17) | (UInt64(1) << 18)
  #expect(x64XCR0AVX512MachineValue(current: 7 | amx, evidence: evidence) == 0xe7 | amx)
  #expect(x64XCR0AVX512MachineValue(current: 7 | (1 << 6), evidence: evidence) == nil)
  #expect(x64XCR0AVX512MachineValue(current: 7 | x64XSaveAVX512ComponentMask, evidence: evidence) == 0xe7)

  let noInstructions = X64AVX512MachineEvidence(cpuid7EBX: 0, xcr0ValidLow32: 0xe7)
  #expect(x64XCR0AVX512MachineValue(current: 7, evidence: noInstructions) == nil)
  #expect(x64XCR0AVX512MachineValue(current: 7 | (UInt64(1) << 63), evidence: evidence) == nil)
}
