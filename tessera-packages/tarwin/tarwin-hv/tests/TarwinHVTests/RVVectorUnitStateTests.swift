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

@Test func rvVectorUnitLengthAdmissionIsTheArchitectureBoundsPowerOfTwo() {
  #expect(RVVectorUnitState.validVlenb(1))
  #expect(RVVectorUnitState.validVlenb(4))
  #expect(RVVectorUnitState.validVlenb(16))
  #expect(RVVectorUnitState.validVlenb(128))
  #expect(RVVectorUnitState.validVlenb(8192))
  #expect(!RVVectorUnitState.validVlenb(15))
  #expect(!RVVectorUnitState.validVlenb(24))
  #expect(!RVVectorUnitState.validVlenb(16384))
  #expect(!RVVectorUnitState.validVlenb(0))
}

@Test func rvVectorUnitWordCountFollowsTheMachineVectorLength() {
  // 16 bytes per register: 32 registers in two words each, then the four
  // control words. At one byte per register the 32 register bytes pack into
  // four words before the same control words.
  #expect(RVVectorUnitState.wordCount(vlenb: 1) == 8)
  #expect(RVVectorUnitState.wordCount(vlenb: 16) == 68)
  #expect(RVVectorUnitState.wordCount(vlenb: 64) == 260)
  #expect(RVVectorUnitState.wordCount(vlenb: 8192) == 32772)
  #expect(RVVectorUnitState.wordCount(vlenb: 24) == nil)
}

@Test func rvVectorUnitResetIsCanonicalAndValidates() {
  for vlenb in [16, 32, 64, 256] {
    var words = unitStateWords(vlenb)
    words.withUnsafeMutableBufferPointer { RVVectorUnitState.reset(into: $0, vlenb: vlenb) }
    // Everything zero: the valid e8m1 reset form, not an illegal vtype.
    for index in 0..<(vlenb * 4) { #expect(words[index] == 0) }
    #expect(words[vlenb * 4] == 0)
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

  // LMUL 8 scales VLMAX to 128 elements.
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

@Test func rvVectorUnitVlmaxUsesTheWholeRegisterGroupBeforeDivision() {
  // VLEN 32 with ELEN 32: one register cannot hold a 64-bit element, but an
  // eight-register group is 256 bits wide and architecturally holds four.
  // Dividing VLEN by SEW before applying LMUL would wrongly answer vill.
  let vlenb = 4
  var words = unitStateWords(vlenb)
  let control = vlenb * 4
  words[control] = (3 << 3) | 3  // SEW 64, LMUL 8: VLMAX is four.
  words[control + 1] = 4
  words[control + 2] = 3
  #expect(validUnitState(words, vlenb: vlenb, elen: 32))

  words[control + 1] = 5
  #expect(!validUnitState(words, vlenb: vlenb, elen: 32))

  words[control + 1] = 4
  words[control + 2] = 4
  #expect(!validUnitState(words, vlenb: vlenb, elen: 32))
}

@Test func rvVectorUnitVlmaxMatchesPowerOfTwoCapacityAcrossTheMatrix() {
  // Independent exponent arithmetic for LMUL × VLEN/SEW. This deliberately
  // does not mirror the implementation's integer division order: it proves
  // that multiplication by the register-group count happens before division
  // by the element width for every encodable power-of-two combination.
  var vlenb = 1
  while vlenb <= 8192 {
    let vlenLog2 = vlenb.trailingZeroBitCount + 3  // VLEN in bits, not bytes.
    for vsew in UInt64(0)...3 {
      for lmulBits in [UInt64(0), 1, 2, 3, 5, 6, 7] {
        let exponent = RVVectorUnitState.lmulExponent(lmulBits)!
        let capacityExponent = vlenLog2 + exponent - (3 + Int(vsew))
        let expected = capacityExponent >= 0 ? UInt64(1) << capacityExponent : 0
        #expect(RVVectorUnitState.vlmax(vlenb: vlenb, vsew: vsew, lmulBits: lmulBits) == expected)
      }
    }
    vlenb *= 2
  }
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

  // SEW 64 at LMUL 1/4 violates the architectural group capacity rule:
  // the widest element is wider than LMUL times ELEN.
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

@Test func rvVectorUnitVstartStaysWithinTheSelectedElementCapacity() {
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

@Test func rvVectorUnitConfigurationIsValidatedMachineEvidence() {
  #expect(RVVectorUnitConfiguration(vlenb: 16, elen: 64) != nil)
  #expect(RVVectorUnitConfiguration(vlenb: 8192, elen: 8) != nil)
  #expect(RVVectorUnitConfiguration(vlenb: 1, elen: 8) != nil)
  #expect(RVVectorUnitConfiguration(vlenb: 4, elen: 64) == nil)
  #expect(RVVectorUnitConfiguration(vlenb: 24, elen: 64) == nil)
  #expect(RVVectorUnitConfiguration(vlenb: 16, elen: 0) == nil)
  #expect(RVVectorUnitConfiguration(vlenb: 16, elen: 4) == nil)
  #expect(RVVectorUnitConfiguration(vlenb: 16, elen: 24) == nil)
  #expect(RVVectorUnitConfiguration(vlenb: 16, elen: 128) == nil)
}

@Test func rvVectorUnitAppliesTheArchitecturalSEWLMULElementRelation() {
  // A wide register file does not rescue a fractional group that cannot
  // hold one element of the selected width: at VLEN 1024, e64m1/8 has a
  // nonzero VLMAX but violates SEW <= LMUL * ELEN.
  let vlenb = 128
  var words = unitStateWords(vlenb)
  let control = vlenb * 4
  words[control] = (3 << 3) | 5
  words[control + 1] = 1
  #expect(!validUnitState(words, vlenb: vlenb, elen: 64))

  // Encodings above SEW 64 are reserved regardless of element evidence.
  words[control] = 4 << 3
  #expect(!validUnitState(words, vlenb: vlenb, elen: 64))
}

@Test func rvVectorUnitVstartIsBelowTheExactCurrentVLMAX() {
  let vlenb = 16
  var words = unitStateWords(vlenb)
  let control = vlenb * 4
  words[control] = 2 << 3  // SEW 32, LMUL 1: VLMAX is four elements.
  words[control + 2] = 3
  #expect(validUnitState(words, vlenb: vlenb))
  words[control + 2] = 4
  #expect(!validUnitState(words, vlenb: vlenb))
}

@Test func rvVectorUnitSubwordLengthsValidateAgainstElementEvidence() {
  // One-byte registers with ELEN 8: SEW 8 at LMUL 1 has exactly one element
  // of VLMAX. The register bytes share the leading words with their neighbours.
  var tiny = unitStateWords(1)
  tiny.withUnsafeMutableBufferPointer { RVVectorUnitState.reset(into: $0, vlenb: 1) }
  #expect(validUnitState(tiny, vlenb: 1, elen: 8))
  let tinyControl = 4
  tiny[tinyControl] = 0
  tiny[tinyControl + 1] = 1
  #expect(validUnitState(tiny, vlenb: 1, elen: 8))
  tiny[tinyControl + 1] = 2
  #expect(!validUnitState(tiny, vlenb: 1, elen: 8))

  // VLEN >= ELEN is architectural machine evidence: four-byte registers can
  // carry ELEN 32 but not ELEN 64.
  var narrow = unitStateWords(4)
  let narrowControl = 16
  narrow[narrowControl] = 2 << 3
  narrow[narrowControl + 1] = 1
  #expect(validUnitState(narrow, vlenb: 4, elen: 32))
  #expect(!validUnitState(narrow, vlenb: 4, elen: 64))
}
