import Testing

@testable import TarwinArchAarch64

private typealias IntegerLayout = ArmGuestIntegerStateLayout
private typealias ProgramLayout = ArmGuestProgramStateLayout

private func armIntegerImage() -> InlineArray<32, UInt64> {
  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 0..<IntegerLayout.wordCount {
    words[index] = 0x2000_0000_0000_0000 | UInt64(index * 0x101)
  }
  return words
}

@Test func integerInitialStateAndCopyAreExact() {
  let initial = ArmGuestIntegerState()
  for index in 0..<IntegerLayout.wordCount {
    #expect(initial.words[index] == 0)
  }

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0xaaaa)
  #expect(initial.copyWords(into: output))
  #expect(output.allSatisfy { $0 == 0 })
  #expect(ArmGuestIntegerState.valid(UnsafeBufferPointer(output)))

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount - 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0xbbbb)
  #expect(!initial.copyWords(into: short))
  #expect(short[0] == 0xbbbb)
}

@Test func integerBitPatternsAndEqualityAreExact() {
  let image = armIntegerImage()
  let state = ArmGuestIntegerState(words: image)
  #expect(state == ArmGuestIntegerState(words: image))
  var changed = image
  changed[IntegerLayout.spEL1] ^= 1
  #expect(state != ArmGuestIntegerState(words: changed))

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(state.copyWords(into: output))
  for index in 0..<IntegerLayout.wordCount {
    #expect(output[index] == image[index])
  }
}

@Test func splitIntegerStorageRoundTripsExactly() {
  let general = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.generalCount)
  defer { general.deallocate() }
  for index in 0..<IntegerLayout.generalCount { general[index] = UInt64(700 + index) }
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)

  #expect(
    unsafe exportArmGuestIntegerState(
      x0Through30: UnsafeBufferPointer(general), spEL1: 731, into: output))
  for index in 0..<IntegerLayout.generalCount {
    #expect(output[index] == UInt64(700 + index))
  }
  #expect(output[IntegerLayout.spEL1] == 731)

  for index in 0..<IntegerLayout.generalCount { general[index] = 0 }
  let spStorage = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  defer { spStorage.deallocate() }
  spStorage.initialize(to: 0)
  #expect(
    unsafe installArmGuestIntegerState(
      UnsafeBufferPointer(output), intoX0Through30: general, spEL1: spStorage))
  for index in 0..<IntegerLayout.generalCount {
    #expect(general[index] == UInt64(700 + index))
  }
  #expect(spStorage.pointee == 731)
}

@Test func aliasedIntegerStorageIsRefusedBeforeAnyWrite() {
  let backing = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  defer { backing.deallocate() }
  backing.initialize(repeating: 0x55)
  let general = UnsafeMutableBufferPointer(
    start: backing.baseAddress, count: IntegerLayout.generalCount)
  let overlappingOutput = UnsafeMutableBufferPointer(
    start: backing.baseAddress!.advanced(by: 8), count: IntegerLayout.wordCount)
  let exportRefused = unsafe exportArmGuestIntegerState(
    x0Through30: UnsafeBufferPointer(general), spEL1: 9, into: overlappingOutput)
  #expect(!exportRefused)

  let image = UnsafeBufferPointer(overlappingOutput)
  let sp = backing.baseAddress!.advanced(by: 50)
  let installRefused = unsafe installArmGuestIntegerState(
    image, intoX0Through30: general, spEL1: sp)
  #expect(!installRefused)
  for index in 0..<64 {
    #expect(backing[index] == 0x55)
  }
}

@Test func programInitialStateAndAdmissionAreExact() {
  #expect(armGuestProgramFlagsValid(0))
  #expect(armGuestProgramFlagsValid(4 | 0xf << 6))
  #expect(armGuestProgramFlagsValid(5 | 0x3c0))
  #expect(armGuestProgramFlagsValid(ProgramLayout.admittedSPSR & ~UInt64(0x1f) | 5))
  #expect(!armGuestProgramFlagsValid(8))
  #expect(!armGuestProgramFlagsValid(9))
  #expect(!armGuestProgramFlagsValid(1 << 20 | 5))
  #expect(!armGuestProgramFlagsValid(1 << 32 | 5))
  #expect(armGuestProgramStateValid(elr: 0x4000, spsr: 5))
  #expect(!armGuestProgramStateValid(elr: 0x4002, spsr: 5))

  let initial = ArmGuestProgramState()
  #expect(initial.words[ProgramLayout.elr] == ProgramLayout.initialELR)
  #expect(initial.words[ProgramLayout.spsr] == ProgramLayout.initialSPSR)
  #expect(ArmGuestProgramState.valid(initial.words))
  #expect(ArmGuestProgramState(words: initial.words) != nil)
}

@Test func programScalarStorageRoundTripsExactly() {
  let image = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { image.deallocate() }
  image.initialize(repeating: 0)
  #expect(
    unsafe exportArmGuestProgramState(
      elr: ProgramLayout.initialELR, spsr: ProgramLayout.initialSPSR, into: image))
  #expect(image[ProgramLayout.elr] == ProgramLayout.initialELR)
  #expect(image[ProgramLayout.spsr] == ProgramLayout.initialSPSR)

  let scalarStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer { scalarStorage.deallocate() }
  scalarStorage.initialize(repeating: 0)
  let elr = scalarStorage.baseAddress!
  let spsr = scalarStorage.baseAddress!.advanced(by: 1)
  #expect(
    unsafe installArmGuestProgramState(
      UnsafeBufferPointer(image), elr: elr, spsr: spsr))
  #expect(elr.pointee == ProgramLayout.initialELR)
  #expect(spsr.pointee == ProgramLayout.initialSPSR)

  let roundTrip = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { roundTrip.deallocate() }
  roundTrip.initialize(repeating: 0)
  #expect(
    unsafe exportArmGuestProgramState(
      elr: elr.pointee, spsr: spsr.pointee, into: roundTrip))
  for index in 0..<ProgramLayout.wordCount {
    #expect(roundTrip[index] == image[index])
  }

  image[ProgramLayout.elr] = 2
  elr.pointee = 111
  spsr.pointee = 222
  let malformedInstallRefused = unsafe installArmGuestProgramState(
    UnsafeBufferPointer(image), elr: elr, spsr: spsr)
  #expect(!malformedInstallRefused)
  #expect(elr.pointee == 111)
  #expect(spsr.pointee == 222)

  image[ProgramLayout.elr] = ProgramLayout.initialELR
  let sharedScalarInstallRefused = unsafe installArmGuestProgramState(
    UnsafeBufferPointer(image), elr: elr, spsr: elr)
  #expect(!sharedScalarInstallRefused)
  #expect(elr.pointee == 111)
}

@Test func programCopyAndMalformedImagesAreExact() {
  let initial = ArmGuestProgramState()
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(initial.copyWords(into: output))
  #expect(output[ProgramLayout.elr] == ProgramLayout.initialELR)
  #expect(output[ProgramLayout.spsr] == ProgramLayout.initialSPSR)
  #expect(ArmGuestProgramState.valid(UnsafeBufferPointer(output)))

  var malformed = initial.words
  malformed[ProgramLayout.elr] = 2
  #expect(ArmGuestProgramState(words: malformed) == nil)
  malformed[ProgramLayout.elr] = 0
  malformed[ProgramLayout.spsr] = 8
  #expect(ArmGuestProgramState(words: malformed) == nil)
  malformed[ProgramLayout.spsr] = 5 | 1 << 20
  #expect(ArmGuestProgramState(words: malformed) == nil)

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0x77)
  #expect(!initial.copyWords(into: short))
  #expect(short[0] == 0x77)
}
