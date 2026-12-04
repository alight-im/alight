import Testing

@testable import TarwinArchX64

private let amx: UInt64 = (1 << 17) | (1 << 18)

/// The standard-format offsets a CPU with APX and AVX-512 enumerates: APX
/// sits where the MPX components used to.
private func avx512Layout() throws -> X64AVX512StorageLayout {
  try #require(
    X64AVX512StorageLayout(
      opmaskSize: 64, opmaskOffset: 1088,
      zmmHi256Size: 512, zmmHi256Offset: 1152,
      hi16ZMMSize: 1024, hi16ZMMOffset: 1664))
}

@Test func apxIsUsableOnlyWithItsInstructionsAndItsStateComponent() {
  let both = X64APXMachineEvidence(cpuid7Subleaf1EDX: 1 << 21, xcr0ValidLow32: 0x8_0007)
  #expect(both.usableEagerState)
  #expect(!X64APXMachineEvidence(cpuid7Subleaf1EDX: 1 << 21, xcr0ValidLow32: 7).usableEagerState)
  #expect(!X64APXMachineEvidence(cpuid7Subleaf1EDX: 0, xcr0ValidLow32: 0x8_0007).usableEagerState)
}

@Test func enablingAPXKeepsEveryOtherComponent() {
  let evidence = X64APXMachineEvidence(cpuid7Subleaf1EDX: 1 << 21, xcr0ValidLow32: 0x8_00e7)
  for current: UInt64 in [7, 0xe7, 7 | amx, 0xe7 | amx] {
    let value = x64XCR0APXMachineValue(current: current, evidence: evidence)
    #expect(value.map(x64XCR0APXEnabled) == true)
    #expect(value.map { $0 & ~x64XSaveAPXComponentMask } == current)
    // Enabling twice changes nothing.
    #expect(value.flatMap { x64XCR0APXMachineValue(current: $0, evidence: evidence) } == value)
  }
  #expect(!x64XCR0APXEnabled(0xe7))
  // No baseline, MPX in the registers' place, the reserved bit, or no APX.
  #expect(x64XCR0APXMachineValue(current: 3, evidence: evidence) == nil)
  #expect(x64XCR0APXMachineValue(current: 7 | (1 << 3), evidence: evidence) == nil)
  #expect(x64XCR0APXMachineValue(current: 7 | (1 << 4), evidence: evidence) == nil)
  #expect(x64XCR0APXMachineValue(current: 7 | (1 << 63), evidence: evidence) == nil)
  let absent = X64APXMachineEvidence(cpuid7Subleaf1EDX: 0, xcr0ValidLow32: 0xe7)
  #expect(x64XCR0APXMachineValue(current: 7, evidence: absent) == nil)
}

@Test func theImageHoldsEveryComponentTheSwitchMoves() throws {
  let alone = try #require(X64APXStorageLayout(apxSize: 128, apxOffset: 960))
  #expect(alone.mask == x64XSaveOrdinaryComponentMask | x64XSaveAPXComponentMask)
  #expect(alone.validStorage(address: 0xffff_8800_0040_0000, count: Int(alone.storageBytes)))
  #expect(!alone.validStorage(address: 0xffff_8800_0040_0000, count: Int(alone.storageBytes) - 1))
  #expect(!alone.validStorage(address: 0xffff_8800_0040_0020, count: Int(alone.storageBytes)))
  #expect(!alone.validStorage(address: 0, count: Int(alone.storageBytes)))
  // The registers end beyond the baseline context's own image.
  #expect(alone.storageBytes > UInt64(X64MachineContextLayout.xsaveBytes))

  let wide = try #require(X64APXStorageLayout(apxSize: 128, apxOffset: 960, avx512: avx512Layout()))
  #expect(wide.mask == x64XSaveEagerAVX512Mask | x64XSaveAPXComponentMask)
  #expect(wide.storageBytes == (try avx512Layout()).storageBytes)
  // APX enumerated after the vector components lengthens the image.
  let after = try #require(X64APXStorageLayout(apxSize: 128, apxOffset: 2688, avx512: avx512Layout()))
  #expect(after.storageBytes == 2688 + 128)

  // Wrong size, inside the fixed prefix, misaligned, or over another component.
  #expect(X64APXStorageLayout(apxSize: 64, apxOffset: 960) == nil)
  #expect(X64APXStorageLayout(apxSize: 128, apxOffset: 768) == nil)
  #expect(X64APXStorageLayout(apxSize: 128, apxOffset: 968) == nil)
  #expect(X64APXStorageLayout(apxSize: 128, apxOffset: .max - 63) == nil)
  for offset: UInt64 in [1024, 1088, 1152, 1600, 1664, 2624] {
    #expect(X64APXStorageLayout(apxSize: 128, apxOffset: offset, avx512: try avx512Layout()) == nil)
  }
}

@Test func aStoppedThreadsRegistersAreReadAndSetInItsImage() throws {
  let layout = try #require(X64APXStorageLayout(apxSize: 128, apxOffset: 960, avx512: avx512Layout()))
  let image = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(layout.storageBytes), alignment: 64)
  defer { image.deallocate() }
  // A new thread's image is zeroed, and stale bytes under an absent
  // component are not the registers' values.
  image.initializeMemory(as: UInt8.self, repeating: 0)
  for index in 960..<1088 { image[index] = 0xa5 }
  image.storeBytes(of: UInt64(7), toByteOffset: 512, as: UInt64.self)
  for number: UInt8 in 16...31 {
    #expect(layout.register(number, in: UnsafeRawBufferPointer(image)) == 0)
  }
  #expect(layout.register(15, in: UnsafeRawBufferPointer(image)) == nil)
  #expect(layout.register(32, in: UnsafeRawBufferPointer(image)) == nil)

  #expect(layout.setRegister(21, to: 0x1122_3344_5566_7788, in: image))
  for number: UInt8 in 16...31 {
    let expected: UInt64 = number == 21 ? 0x1122_3344_5566_7788 : 0
    #expect(layout.register(number, in: UnsafeRawBufferPointer(image)) == expected)
  }
  // The other components the image held are still held.
  #expect(image.load(fromByteOffset: 512, as: UInt64.self) == 7 | x64XSaveAPXComponentMask)
  #expect(layout.setRegister(31, to: 9, in: image))
  #expect(layout.register(21, in: UnsafeRawBufferPointer(image)) == 0x1122_3344_5566_7788)
  #expect(layout.register(31, in: UnsafeRawBufferPointer(image)) == 9)

  #expect(!layout.setRegister(15, to: 1, in: image))
  let short = UnsafeMutableRawBufferPointer(rebasing: image[0..<1024])
  #expect(!layout.setRegister(16, to: 1, in: short))
  #expect(layout.register(16, in: UnsafeRawBufferPointer(short)) == nil)
  #expect(layout.register(16, in: UnsafeRawBufferPointer(image)) == 0)
}

@Test func threadRegistersAreReadAndSetAtScale() throws {
  let layout = try #require(X64APXStorageLayout(apxSize: 128, apxOffset: 960))
  let image = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(layout.storageBytes), alignment: 64)
  defer { image.deallocate() }
  image.initializeMemory(as: UInt8.self, repeating: 0)
  var sum: UInt64 = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for i in 0..<2_000_000 {
      let number = UInt8(16 + i & 15)
      if layout.setRegister(number, to: UInt64(i), in: image) {
        sum &+= layout.register(number, in: UnsafeRawBufferPointer(image)) ?? 0
      }
    }
  }
  #expect(sum == UInt64(2_000_000) * UInt64(1_999_999) / 2)
  print("x64 APX thread state: 2000000 register writes and reads in \(elapsed)")
}
