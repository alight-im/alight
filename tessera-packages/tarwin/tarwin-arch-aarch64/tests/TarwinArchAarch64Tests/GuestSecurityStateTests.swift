import Testing

@testable import TarwinArchAarch64

@Test func pacBankLayoutMatchesArchitectureKeyOrder() {
  #expect(ArmGuestPACStateLayout.apiaLo == 0)
  #expect(ArmGuestPACStateLayout.apiaHi == 1)
  #expect(ArmGuestPACStateLayout.apibLo == 2)
  #expect(ArmGuestPACStateLayout.apibHi == 3)
  #expect(ArmGuestPACStateLayout.apdaLo == 4)
  #expect(ArmGuestPACStateLayout.apdaHi == 5)
  #expect(ArmGuestPACStateLayout.apdbLo == 6)
  #expect(ArmGuestPACStateLayout.apdbHi == 7)
  #expect(ArmGuestPACStateLayout.apgaLo == 8)
  #expect(ArmGuestPACStateLayout.apgaHi == 9)
  #expect(ArmGuestPACStateLayout.wordCount == 10)
  #expect(ArmGuestPACStateLayout.byteCount == 80)
}

@Test func pacStateCopiesEveryBitPatternExactly() {
  var input = InlineArray<10, UInt64>(repeating: 0)
  for index in 0..<ArmGuestPACStateLayout.wordCount {
    input[index] = UInt64.max &>> UInt64(index * 3)
  }
  let state = ArmGuestPACState(words: input)
  #expect(!state.allZero)

  var output = [UInt64](repeating: 0xffff, count: ArmGuestPACStateLayout.wordCount)
  let copied = output.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(copied)
  for index in 0..<ArmGuestPACStateLayout.wordCount {
    #expect(output[index] == input[index])
  }

  var short = [UInt64](repeating: 0xffff, count: ArmGuestPACStateLayout.wordCount - 1)
  let copiedShort = short.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(!copiedShort)
  #expect(short.allSatisfy { $0 == 0xffff })
}

@Test func pacStateAcceptsZeroAsTransferStateAndErasesExactBuffers() {
  let state = ArmGuestPACState()
  #expect(state.allZero)
  var storage = [UInt64](repeating: 0xdead_beef, count: ArmGuestPACStateLayout.wordCount)
  let erased = storage.withUnsafeMutableBufferPointer {
    ArmGuestPACState.eraseWords($0)
  }
  #expect(erased)
  #expect(storage.allSatisfy { $0 == 0 })

  storage = [UInt64](repeating: 0xdead_beef, count: ArmGuestPACStateLayout.wordCount - 1)
  let erasedShort = storage.withUnsafeMutableBufferPointer {
    ArmGuestPACState.eraseWords($0)
  }
  #expect(!erasedShort)
  #expect(storage.allSatisfy { $0 == 0xdead_beef })
}

@Test func pacHypervisorExposureIsCompleteAndPreservesOtherControls() {
  let unrelated = (UInt64(1) << 34) | (UInt64(1) << 31) | (UInt64(1) << 25)
  let exposed = ArmGuestPACHypervisorControl.write(current: unrelated)
  #expect(exposed & unrelated == unrelated)
  #expect(ArmGuestPACHypervisorControl.exposed(exposed))
  #expect(!ArmGuestPACHypervisorControl.exposed(unrelated))
  #expect(!ArmGuestPACHypervisorControl.exposed(exposed & ~ArmGuestPACHypervisorControl.api))
  #expect(!ArmGuestPACHypervisorControl.exposed(exposed & ~ArmGuestPACHypervisorControl.apk))
}

@Test func mteLayoutAndWordValidationAreExact() {
  #expect(ArmGuestMTEStateLayout.rgsr == 0)
  #expect(ArmGuestMTEStateLayout.gcr == 1)
  #expect(ArmGuestMTEStateLayout.tfsrEL1 == 2)
  #expect(ArmGuestMTEStateLayout.tfsre0EL1 == 3)
  #expect(ArmGuestMTEStateLayout.wordCount == 4)

  #expect(armGuestMTERandomSeedValid(0))
  #expect(armGuestMTERandomSeedValid(0xf | (0xffff << 8)))
  #expect(!armGuestMTERandomSeedValid(1 << 4))
  #expect(!armGuestMTERandomSeedValid(1 << 24))

  #expect(armGuestMTEGenerationControlValid(0xffff | (1 << 16)))
  #expect(!armGuestMTEGenerationControlValid(1 << 17))
  #expect(armGuestMTETagFaultsValid(3))
  #expect(!armGuestMTETagFaultsValid(4))
}

@Test func mteStateValidationRequiresMachineFeatureAndExactWords() {
  var words = InlineArray<4, UInt64>(repeating: 0)
  words[ArmGuestMTEStateLayout.rgsr] = 0xe | (0x1234 << 8)
  words[ArmGuestMTEStateLayout.gcr] = 0xfffe | (1 << 16)
  words[ArmGuestMTEStateLayout.tfsrEL1] = 1
  words[ArmGuestMTEStateLayout.tfsre0EL1] = 2

  #expect(!ArmGuestMTEState.valid(words, machineWideFeatures: []))
  #expect(ArmGuestMTEState.valid(words, machineWideFeatures: [.mte2]))
  #expect(ArmGuestMTEState(words: words, machineWideFeatures: [.mte2]) != nil)
  #expect(ArmGuestMTEState(words: words, machineWideFeatures: []) == nil)

  words[ArmGuestMTEStateLayout.gcr] |= 1 << 17
  #expect(!ArmGuestMTEState.valid(words, machineWideFeatures: [.mte2]))
  #expect(ArmGuestMTEState(words: words, machineWideFeatures: [.mte2]) == nil)
  words[ArmGuestMTEStateLayout.gcr] = 0xfffe | (1 << 16)
  words[ArmGuestMTEStateLayout.tfsrEL1] = 4
  #expect(!ArmGuestMTEState.valid(words, machineWideFeatures: [.mte2]))
}

@Test func mteStateCopiesExactlyAndRejectsShortOutput() {
  var input = InlineArray<4, UInt64>(repeating: 0)
  input[ArmGuestMTEStateLayout.rgsr] = 9 | (0xbeef << 8)
  input[ArmGuestMTEStateLayout.gcr] = 0x8001 | (1 << 16)
  input[ArmGuestMTEStateLayout.tfsrEL1] = 3
  input[ArmGuestMTEStateLayout.tfsre0EL1] = 1
  guard let state = ArmGuestMTEState(
    words: input, machineWideFeatures: [.mte2])
  else {
    Issue.record("valid MTE state refused")
    return
  }

  var output = [UInt64](repeating: 0xffff, count: ArmGuestMTEStateLayout.wordCount)
  let copied = output.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(copied)
  for index in 0..<ArmGuestMTEStateLayout.wordCount {
    #expect(output[index] == input[index])
  }

  var short = [UInt64](repeating: 0xffff, count: ArmGuestMTEStateLayout.wordCount - 1)
  let copiedShort = short.withUnsafeMutableBufferPointer { state.copyWords(into: $0) }
  #expect(!copiedShort)
  #expect(short.allSatisfy { $0 == 0xffff })
}
