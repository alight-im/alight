import Testing

@testable import TarwinHV

private func unitStateWords(_ vlenb: Int) -> [UInt64] {
  [UInt64](repeating: 0, count: RVVectorUnitState.wordCount(vlenb: vlenb) ?? 0)
}

private func validUnitState(
  _ words: [UInt64], vlenb: Int, elen: UInt64 = 64
) -> Bool {
  words.withUnsafeBufferPointer { RVVectorUnitState.valid($0, vlenb: vlenb, elen: elen) }
}

@Test func rvVectorUnitLengthAdmissionIsTheClosureBoundsPowerOfTwo() {
  #expect(RVVectorUnitState.validVlenb(16))
  #expect(RVVectorUnitState.validVlenb(128))
  #expect(RVVectorUnitState.validVlenb(8192))
  #expect(!RVVectorUnitState.validVlenb(8))
  #expect(!RVVectorUnitState.validVlenb(15))
  #expect(!RVVectorUnitState.validVlenb(24))
  #expect(!RVVectorUnitState.validVlenb(16384))
  #expect(!RVVectorUnitState.validVlenb(0))
}

@Test func rvVectorUnitWordCountFollowsTheMachineVectorLength() {
  // 16 bytes per register: 32 registers in two words each, then the four
  // control words.
  #expect(RVVectorUnitState.wordCount(vlenb: 16) == 68)
  #expect(RVVectorUnitState.wordCount(vlenb: 64) == 260)
  #expect(RVVectorUnitState.wordCount(vlenb: 8192) == 32772)
  #expect(RVVectorUnitState.wordCount(vlenb: 24) == nil)
}

@Test func rvVectorUnitResetIsCanonicalAndValidates() {
  for vlenb in [16, 32, 64, 256] {
    var words = unitStateWords(vlenb)
    words.withUnsafeMutableBufferPointer { RVVectorUnitState.reset(into: $0, vlenb: vlenb) }
    // Everything zero except the canonical vill-only vtype.
    for index in 0..<(vlenb * 4) { #expect(words[index] == 0) }
    #expect(words[vlenb * 4] == UInt64(1) << 63)
    #expect(words[vlenb * 4 + 1] == 0)
    #expect(words[vlenb * 4 + 2] == 0)
    #expect(words[vlenb * 4 + 3] == 0)
    #expect(validUnitState(words, vlenb: vlenb))
  }
}

@Test func rvVectorUnitValidFormEncodingsValidateExactly() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  words[vlenb * 4] = 0  // vsew 0 (SEW 8), vlmul 0 (LMUL 1): VLMAX is 16.
  words[vlenb * 4 + 1] = 16
  #expect(validUnitState(words, vlenb: vlenb))

  // vl above the encoding's VLMAX is not a vsetvl result.
  words[vlenb * 4 + 1] = 17
  #expect(!validUnitState(words, vlenb: vlenb))

  // LMUL 8 quadruples... scales VLMAX to 128 elements.
  words[vlenb * 4] = 3
  words[vlenb * 4 + 1] = 128
  #expect(validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 1] = 129
  #expect(!validUnitState(words, vlenb: vlenb))

  // Fractional LMUL narrows VLMAX: 1/2 of 16 elements.
  words[vlenb * 4] = 7
  words[vlenb * 4 + 1] = 8
  #expect(validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 1] = 9
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitRejectsEncodingsHardwareAnswersWithVill() {
  let vlenb = 16
  var words = unitStateWords(vlenb)

  // The reserved vlmul encoding 4.
  words[vlenb * 4] = 4
  #expect(!validUnitState(words, vlenb: vlenb))

  // SEW beyond the machine's element-width evidence: SEW 64 with elen 32.
  words[vlenb * 4] = 3 << 3
  #expect(!validUnitState(words, vlenb: vlenb, elen: 32))
  #expect(validUnitState(words, vlenb: vlenb, elen: 64))

  // A fractional combination below one element of capacity: at SEW 64 the
  // 128-bit register holds two elements, so LMUL 1/4 halves that to zero.
  words[vlenb * 4] = (3 << 3) | 6
  #expect(!validUnitState(words, vlenb: vlenb))

  // Reserved vtype bits 62...8 never carry meaning.
  words[vlenb * 4] = 1 << 8
  #expect(!validUnitState(words, vlenb: vlenb))
  words[vlenb * 4] = 1 << 40
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitVillFormIsCanonicalOrRefused() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  words[vlenb * 4] = UInt64(1) << 63
  #expect(validUnitState(words, vlenb: vlenb))

  // Nonzero low bits beside vill are not the canonical form.
  words[vlenb * 4] = (UInt64(1) << 63) | 1
  #expect(!validUnitState(words, vlenb: vlenb))

  // A vector length or start index beside vill claims state the machine
  // never produced.
  words[vlenb * 4] = UInt64(1) << 63
  words[vlenb * 4 + 1] = 1
  #expect(!validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 1] = 0
  words[vlenb * 4 + 2] = 1
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitVstartEnvelopeIsTheNarrowestElementCapacity() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  words[vlenb * 4] = 0  // SEW 8, LMUL 1
  words[vlenb * 4 + 2] = UInt64(vlenb) - 1
  #expect(validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 2] = UInt64(vlenb)
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitVcsrCarriesOnlyItsDefinedBits() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  words[vlenb * 4 + 3] = 7  // every vxrm encoding with vxsat
  #expect(validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 3] = 8
  #expect(!validUnitState(words, vlenb: vlenb))
  words[vlenb * 4 + 3] = UInt64(1) << 63
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitRegisterLanesAreUninterpretedArchitecturalData() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  // Every lane bit pattern restores exactly: fill v0...v31 with nonzero data.
  for index in 0..<(vlenb * 4) { words[index] = UInt64(index) &* 0x9e37_79b9 | 1 }
  #expect(validUnitState(words, vlenb: vlenb))

  // A surface of the wrong length for the machine is not its state at all.
  var short = unitStateWords(vlenb)
  short.removeLast()
  #expect(!validUnitState(short, vlenb: vlenb))
  #expect(!validUnitState(unitStateWords(32), vlenb: vlenb))
  #expect(!validUnitState(words, vlenb: 24))
}
