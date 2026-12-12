import Testing

@testable import TarwinArchX64

private typealias IntegerLayout = X64GuestIntegerStateLayout
private typealias ProgramLayout = X64GuestProgramStateLayout

private func integerImage() -> InlineArray<16, UInt64> {
  var words = InlineArray<16, UInt64>(repeating: 0)
  for index in 0..<IntegerLayout.wordCount {
    words[index] = 0x1000_0000_0000_0000 | UInt64(index * 0x101)
  }
  return words
}

private func spillImage() -> InlineArray<14, UInt64> {
  var words = InlineArray<14, UInt64>(repeating: 0)
  for index in 0..<IntegerLayout.spillCount {
    words[index] = UInt64(100 + index)
  }
  return words
}

@Test func integerResetAndCopyAreExact() {
  let reset = X64GuestIntegerState()
  #expect(reset.words[IntegerLayout.rdx] == IntegerLayout.resetRdx)
  for index in 0..<IntegerLayout.wordCount where index != IntegerLayout.rdx {
    #expect(reset.words[index] == 0)
  }

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0xaaaa)
  #expect(reset.copyWords(into: output))
  #expect(output[IntegerLayout.rdx] == IntegerLayout.resetRdx)
  #expect(X64GuestIntegerState.valid(UnsafeBufferPointer(output)))

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount - 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0xbbbb)
  #expect(!reset.copyWords(into: short))
  #expect(short[0] == 0xbbbb)
}

@Test func integerBitPatternsAreArchitecturalData() {
  let image = integerImage()
  let state = X64GuestIntegerState(words: image)
  #expect(state == X64GuestIntegerState(words: image))
  var changed = image
  changed[IntegerLayout.r15] ^= 1
  #expect(state != X64GuestIntegerState(words: changed))

  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(state.copyWords(into: output))
  for index in 0..<IntegerLayout.wordCount {
    #expect(output[index] == image[index])
  }
}

@Test func privateBankConversionUsesTheExactRunPathOrder() {
  let bank = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { bank.deallocate() }
  for index in 0..<IntegerLayout.wordCount { bank[index] = UInt64(500 + index) }
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)

  #expect(unsafe exportX64GuestIntegerBank(UnsafeBufferPointer(bank), into: output))
  #expect(output[IntegerLayout.rax] == 500)
  #expect(output[IntegerLayout.rcx] == 502)
  #expect(output[IntegerLayout.rdx] == 503)
  #expect(output[IntegerLayout.rbx] == 501)
  #expect(output[IntegerLayout.rsp] == 515)
  #expect(output[IntegerLayout.rbp] == 506)
  #expect(output[IntegerLayout.rsi] == 504)
  #expect(output[IntegerLayout.rdi] == 505)
  for index in IntegerLayout.r8...IntegerLayout.r15 {
    #expect(output[index] == UInt64(500 + index - 1))
  }

  for index in 0..<IntegerLayout.wordCount { bank[index] = 0 }
  #expect(unsafe installX64GuestIntegerBank(UnsafeBufferPointer(output), into: bank))
  #expect(bank[0] == output[IntegerLayout.rax])
  #expect(bank[1] == output[IntegerLayout.rbx])
  #expect(bank[2] == output[IntegerLayout.rcx])
  #expect(bank[3] == output[IntegerLayout.rdx])
  #expect(bank[4] == output[IntegerLayout.rsi])
  #expect(bank[5] == output[IntegerLayout.rdi])
  #expect(bank[6] == output[IntegerLayout.rbp])
  #expect(bank[15] == output[IntegerLayout.rsp])
  for index in IntegerLayout.r8...IntegerLayout.r15 {
    #expect(bank[index - 1] == output[index])
  }
}

@Test func spillExportUsesArchitecturalModRMOrder() {
  let spillValues = spillImage()
  let spills = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.spillCount)
  defer { spills.deallocate() }
  for index in 0..<IntegerLayout.spillCount { spills[index] = spillValues[index] }
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)

  #expect(
    unsafe exportX64GuestIntegerState(
      spills: UnsafeBufferPointer(spills), rax: 200, rsp: 300, into: output))
  #expect(output[IntegerLayout.rax] == 200)
  #expect(output[IntegerLayout.rcx] == 101)
  #expect(output[IntegerLayout.rdx] == 102)
  #expect(output[IntegerLayout.rbx] == 100)
  #expect(output[IntegerLayout.rsp] == 300)
  #expect(output[IntegerLayout.rbp] == 105)
  #expect(output[IntegerLayout.rsi] == 103)
  #expect(output[IntegerLayout.rdi] == 104)
  for index in IntegerLayout.r8...IntegerLayout.r15 {
    #expect(output[index] == UInt64(100 + index - 2))
  }
}

@Test func spillInstallRoundTripsEveryRegisterExactly() {
  let image = integerImage()
  let input = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { input.deallocate() }
  for index in 0..<IntegerLayout.wordCount { input[index] = image[index] }
  let spills = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.spillCount)
  defer { spills.deallocate() }
  spills.initialize(repeating: 0)
  let scalarStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer { scalarStorage.deallocate() }
  scalarStorage.initialize(repeating: 0)
  let rax = scalarStorage.baseAddress!
  let rsp = scalarStorage.baseAddress!.advanced(by: 1)

  #expect(
    unsafe installX64GuestIntegerState(
      UnsafeBufferPointer(input), into: spills, rax: rax, rsp: rsp))
  #expect(rax.pointee == image[IntegerLayout.rax])
  #expect(rsp.pointee == image[IntegerLayout.rsp])
  #expect(spills[IntegerLayout.spillRbx] == image[IntegerLayout.rbx])
  #expect(spills[IntegerLayout.spillRcx] == image[IntegerLayout.rcx])
  #expect(spills[IntegerLayout.spillRdx] == image[IntegerLayout.rdx])
  #expect(spills[IntegerLayout.spillRsi] == image[IntegerLayout.rsi])
  #expect(spills[IntegerLayout.spillRdi] == image[IntegerLayout.rdi])
  #expect(spills[IntegerLayout.spillRbp] == image[IntegerLayout.rbp])
  for index in IntegerLayout.r8...IntegerLayout.r15 {
    #expect(spills[index - 2] == image[index])
  }

  let roundTrip = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: IntegerLayout.wordCount)
  defer { roundTrip.deallocate() }
  roundTrip.initialize(repeating: 0)
  #expect(
    unsafe exportX64GuestIntegerState(
      spills: UnsafeBufferPointer(spills), rax: rax.pointee, rsp: rsp.pointee,
      into: roundTrip))
  for index in 0..<IntegerLayout.wordCount {
    #expect(roundTrip[index] == image[index])
  }
}

@Test func aliasedIntegerStorageIsRefusedBeforeAnyWrite() {
  let backing = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 32)
  defer { backing.deallocate() }
  backing.initialize(repeating: 0x55)
  let spills = UnsafeMutableBufferPointer(
    start: backing.baseAddress, count: IntegerLayout.spillCount)
  let overlappingOutput = UnsafeMutableBufferPointer(
    start: backing.baseAddress!.advanced(by: 7), count: IntegerLayout.wordCount)
  let exportRefused = unsafe exportX64GuestIntegerState(
    spills: UnsafeBufferPointer(spills), rax: 1, rsp: 2, into: overlappingOutput)
  #expect(!exportRefused)

  let scalar = backing.baseAddress!.advanced(by: 30)
  let image = UnsafeBufferPointer(overlappingOutput)
  let overlappingInstallRefused = unsafe installX64GuestIntegerState(
    image, into: spills, rax: scalar, rsp: scalar.advanced(by: 1))
  #expect(!overlappingInstallRefused)
  let separateImage = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: IntegerLayout.wordCount)
  defer { separateImage.deallocate() }
  separateImage.initialize(repeating: 0)
  let sharedScalarInstallRefused = unsafe installX64GuestIntegerState(
    UnsafeBufferPointer(separateImage), into: spills, rax: scalar, rsp: scalar)
  #expect(!sharedScalarInstallRefused)
  for index in 0..<30 {
    #expect(backing[index] == 0x55)
  }
}

@Test func programResetAndAdmissionAreExact() {
  #expect(x64GuestProgramFlagsValid(2))
  #expect(x64GuestProgramFlagsValid(ProgramLayout.admittedRflags))
  #expect(x64GuestProgramFlagsValid(1 << 21 | 1 << 20 | 1 << 19 | 1 << 18 | 1 << 16 | 2))
  #expect(!x64GuestProgramFlagsValid(0))
  #expect(!x64GuestProgramFlagsValid(1 << 17 | 2))
  #expect(!x64GuestProgramFlagsValid(1 << 22 | 2))
  #expect(!x64GuestProgramFlagsValid(1 << 15 | 2))
  #expect(!x64GuestProgramFlagsValid(1 << 5 | 2))
  #expect(!x64GuestProgramFlagsValid(1 << 3 | 2))
  #expect(x64GuestProgramStateValid(rip: UInt64.max, rflags: 2))
  #expect(!x64GuestProgramStateValid(rip: 0xfff0, rflags: 0))

  let reset = X64GuestProgramState()
  #expect(reset.words[ProgramLayout.rip] == ProgramLayout.resetRip)
  #expect(reset.words[ProgramLayout.rflags] == ProgramLayout.resetRflags)
  #expect(X64GuestProgramState.valid(reset.words))
  #expect(X64GuestProgramState(words: reset.words) != nil)
}

@Test func programScalarStorageRoundTripsExactly() {
  let image = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { image.deallocate() }
  image.initialize(repeating: 0)
  #expect(
    unsafe exportX64GuestProgramState(
      rip: ProgramLayout.resetRip, rflags: ProgramLayout.resetRflags, into: image))
  #expect(image[ProgramLayout.rip] == ProgramLayout.resetRip)
  #expect(image[ProgramLayout.rflags] == ProgramLayout.resetRflags)

  let scalarStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer { scalarStorage.deallocate() }
  scalarStorage.initialize(repeating: 0)
  let rip = scalarStorage.baseAddress!
  let rflags = scalarStorage.baseAddress!.advanced(by: 1)
  #expect(
    unsafe installX64GuestProgramState(
      UnsafeBufferPointer(image), rip: rip, rflags: rflags))
  #expect(rip.pointee == ProgramLayout.resetRip)
  #expect(rflags.pointee == ProgramLayout.resetRflags)

  let roundTrip = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { roundTrip.deallocate() }
  roundTrip.initialize(repeating: 0)
  #expect(
    unsafe exportX64GuestProgramState(
      rip: rip.pointee, rflags: rflags.pointee, into: roundTrip))
  for index in 0..<ProgramLayout.wordCount {
    #expect(roundTrip[index] == image[index])
  }

  image[ProgramLayout.rflags] |= 1 << 17
  rip.pointee = 111
  rflags.pointee = 222
  let malformedInstallRefused = unsafe installX64GuestProgramState(
    UnsafeBufferPointer(image), rip: rip, rflags: rflags)
  #expect(!malformedInstallRefused)
  #expect(rip.pointee == 111)
  #expect(rflags.pointee == 222)

  image[ProgramLayout.rflags] = ProgramLayout.resetRflags
  let sharedScalarInstallRefused = unsafe installX64GuestProgramState(
    UnsafeBufferPointer(image), rip: rip, rflags: rip)
  #expect(!sharedScalarInstallRefused)
  #expect(rip.pointee == 111)
}

@Test func programCopyAndMalformedImagesAreExact() {
  let reset = X64GuestProgramState()
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ProgramLayout.wordCount)
  defer { output.deallocate() }
  output.initialize(repeating: 0)
  #expect(reset.copyWords(into: output))
  #expect(output[ProgramLayout.rip] == ProgramLayout.resetRip)
  #expect(output[ProgramLayout.rflags] == ProgramLayout.resetRflags)
  #expect(X64GuestProgramState.valid(UnsafeBufferPointer(output)))

  var malformed = reset.words
  malformed[ProgramLayout.rflags] |= 1 << 17
  #expect(X64GuestProgramState(words: malformed) == nil)
  malformed[ProgramLayout.rflags] = ProgramLayout.resetRflags | 1 << 22
  #expect(X64GuestProgramState(words: malformed) == nil)

  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  defer { short.deallocate() }
  short.initialize(repeating: 0x77)
  #expect(!reset.copyWords(into: short))
  #expect(short[0] == 0x77)
}
