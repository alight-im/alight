import Testing

@testable import TarwinArchRv64

private typealias IntegerLayout = RV64GuestIntegerStateLayout
private typealias ProgramLayout = RV64GuestProgramStateLayout

private func rvIntegerImage() -> InlineArray<32, UInt64> {
  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 1..<IntegerLayout.wordCount {
    words[index] = 0x3000_0000_0000_0000 | UInt64(index * 0x101)
  }
  return words
}

@Test func integerInitialStateAdmissionAndCopyAreExact() {
  let initial = RV64GuestIntegerState()
  for index in 0..<IntegerLayout.wordCount {
    #expect(initial.words[index] == 0)
  }
  #expect(RV64GuestIntegerState(words: initial.words) != nil)

  var nonzeroZero = initial.words
  nonzeroZero[IntegerLayout.x0] = 1
  #expect(RV64GuestIntegerState(words: nonzeroZero) == nil)

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0xaaaa)
  #expect(initial.copyWords(into: output))
  #expect(output.allSatisfy { $0 == 0 })
  #expect(RV64GuestIntegerState.valid(UnsafeBufferPointer(output)))

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount - 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0xbbbb)
  #expect(!initial.copyWords(into: short))
  #expect(short[0] == 0xbbbb)
}

@Test func integerBitPatternsAndEqualityAreExact() {
  let image = rvIntegerImage()
  let state = RV64GuestIntegerState(words: image)
  #expect(state != nil)
  #expect(state == RV64GuestIntegerState(words: image))
  var changed = image
  changed[IntegerLayout.t6] ^= 1
  #expect(state != RV64GuestIntegerState(words: changed))

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(state?.copyWords(into: output) == true)
  for index in 0..<IntegerLayout.wordCount {
    #expect(output[index] == image[index])
  }
}

@Test func contiguousIntegerBankRoundTripsWithHardwiredZero() {
  let bank = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { bank.deallocate() }
  for index in 0..<IntegerLayout.wordCount { bank[index] = UInt64(900 + index) }
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)

  #expect(unsafe exportRV64GuestIntegerState(UnsafeBufferPointer(bank), into: output))
  #expect(output[IntegerLayout.x0] == 0)
  for index in 1..<IntegerLayout.wordCount {
    #expect(output[index] == UInt64(900 + index))
  }

  for index in 0..<IntegerLayout.wordCount { bank[index] = 0x44 }
  #expect(unsafe installRV64GuestIntegerState(UnsafeBufferPointer(output), into: bank))
  #expect(bank[IntegerLayout.x0] == 0x44)
  for index in 1..<IntegerLayout.wordCount {
    #expect(bank[index] == UInt64(900 + index))
  }

  output[IntegerLayout.x0] = 1
  for index in 0..<IntegerLayout.wordCount { bank[index] = 0x55 }
  let nonzeroZeroInstallRefused = unsafe installRV64GuestIntegerState(
    UnsafeBufferPointer(output), into: bank)
  #expect(!nonzeroZeroInstallRefused)
  #expect(bank.allSatisfy { $0 == 0x55 })
}

@Test func aliasedIntegerStorageIsRefusedBeforeAnyWrite() {
  let backing = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  defer { backing.deallocate() }
  backing.initialize(repeating: 0x66)
  let bank = UnsafeMutableBufferPointer(start: backing.baseAddress, count: IntegerLayout.wordCount)
  let overlappingOutput = UnsafeMutableBufferPointer(
    start: backing.baseAddress!.advanced(by: 16), count: IntegerLayout.wordCount)
  let exportRefused = unsafe exportRV64GuestIntegerState(
    UnsafeBufferPointer(bank), into: overlappingOutput)
  #expect(!exportRefused)

  let installRefused = unsafe installRV64GuestIntegerState(
    UnsafeBufferPointer(overlappingOutput), into: bank)
  #expect(!installRefused)
  #expect(backing.allSatisfy { $0 == 0x66 })
}

@Test func programInitialStateAndAdmissionAreExact() {
  #expect(rv64GuestProgramFlagsValid(0))
  #expect(rv64GuestProgramFlagsValid(ProgramLayout.vsModeBit))
  #expect(!rv64GuestProgramFlagsValid(1))
  #expect(!rv64GuestProgramFlagsValid(ProgramLayout.vsModeBit | 1 << 9))
  #expect(rv64GuestProgramStateValid(sepc: 2, pstate: ProgramLayout.vsModeBit))
  #expect(!rv64GuestProgramStateValid(sepc: 1, pstate: ProgramLayout.vsModeBit))

  let initial = RV64GuestProgramState()
  #expect(initial.words[ProgramLayout.sepc] == ProgramLayout.initialSepc)
  #expect(initial.words[ProgramLayout.pstate] == ProgramLayout.initialPstate)
  #expect(RV64GuestProgramState.valid(initial.words))
  #expect(RV64GuestProgramState(words: initial.words) != nil)
}

@Test func programScalarStorageRoundTripsExactly() {
  let image = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { image.deallocate() }
  image.initialize(repeating: 0)
  #expect(
    unsafe exportRV64GuestProgramState(
      sepc: ProgramLayout.initialSepc, pstate: ProgramLayout.initialPstate, into: image))
  #expect(image[ProgramLayout.sepc] == ProgramLayout.initialSepc)
  #expect(image[ProgramLayout.pstate] == ProgramLayout.initialPstate)

  let scalarStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer { scalarStorage.deallocate() }
  scalarStorage.initialize(repeating: 0)
  let sepc = scalarStorage.baseAddress!
  let pstate = scalarStorage.baseAddress!.advanced(by: 1)
  #expect(
    unsafe installRV64GuestProgramState(
      UnsafeBufferPointer(image), sepc: sepc, pstate: pstate))
  #expect(sepc.pointee == ProgramLayout.initialSepc)
  #expect(pstate.pointee == ProgramLayout.initialPstate)

  let roundTrip = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { roundTrip.deallocate() }
  roundTrip.initialize(repeating: 0)
  #expect(
    unsafe exportRV64GuestProgramState(
      sepc: sepc.pointee, pstate: pstate.pointee, into: roundTrip))
  for index in 0..<ProgramLayout.wordCount {
    #expect(roundTrip[index] == image[index])
  }

  image[ProgramLayout.sepc] = 1
  sepc.pointee = 111
  pstate.pointee = 222
  let malformedInstallRefused = unsafe installRV64GuestProgramState(
    UnsafeBufferPointer(image), sepc: sepc, pstate: pstate)
  #expect(!malformedInstallRefused)
  #expect(sepc.pointee == 111)
  #expect(pstate.pointee == 222)

  image[ProgramLayout.sepc] = ProgramLayout.initialSepc
  let sharedScalarInstallRefused = unsafe installRV64GuestProgramState(
    UnsafeBufferPointer(image), sepc: sepc, pstate: sepc)
  #expect(!sharedScalarInstallRefused)
  #expect(sepc.pointee == 111)
}

@Test func programCopyAndMalformedImagesAreExact() {
  let initial = RV64GuestProgramState()
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(initial.copyWords(into: output))
  #expect(output[ProgramLayout.sepc] == ProgramLayout.initialSepc)
  #expect(output[ProgramLayout.pstate] == ProgramLayout.initialPstate)
  #expect(RV64GuestProgramState.valid(UnsafeBufferPointer(output)))

  var malformed = initial.words
  malformed[ProgramLayout.sepc] = 1
  #expect(RV64GuestProgramState(words: malformed) == nil)
  malformed[ProgramLayout.sepc] = 0
  malformed[ProgramLayout.pstate] = 3
  #expect(RV64GuestProgramState(words: malformed) == nil)

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0x77)
  #expect(!initial.copyWords(into: short))
  #expect(short[0] == 0x77)
}
