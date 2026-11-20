import Tarboot
import Testing

private func admission(_ raw: [UInt64]) -> AArch64ProcessorAdmission? {
  raw.withUnsafeBufferPointer { admitAArch64ProcessorEvidence($0) }
}

@Test func aarch64BootAdmissionRequiresEveryMandatoryFeature() {
  let fields = [
    (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
    (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
    (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
    (7, 8, 1), (7, 20, 2), (8, 32, 1),
  ]
  var words = [UInt64](repeating: 0, count: 12)
  words[0] = 8
  words[9] = 62_500_000
  for (index, shift, value) in fields { words[index] |= UInt64(value) << shift }

  #expect(admission(words)?.mandatory == true)
  for (index, shift, _) in fields {
    var missing = words
    missing[index] &= ~(15 << shift)
    #expect(admission(missing)?.mandatory == false)
    missing[index] |= 15 << shift
    #expect(admission(missing)?.mandatory == false)
  }
  var el1 = words
  el1[0] = 4
  #expect(admission(el1)?.mandatory == false)
  var noTimer = words
  noTimer[9] = 0
  #expect(admission(noTimer)?.mandatory == false)
  #expect(admission(Array(words.prefix(11))) == nil)
}

@Test func aarch64BootAdmissionDecodesOptionalFeatureBits() {
  var words = [UInt64](repeating: 0, count: 17)
  words[1] |= 3 << 24
  words[1] |= 1 << 32
  words[1] |= 1 << 52
  words[2] |= 3 << 8
  words[2] |= 2 << 24
  words[2] |= 1 << 44
  words[4] |= 4 << 4
  words[6] |= 2 << 20
  words[6] |= 3 << 32
  words[7] |= 3 << 20
  words[8] |= 2 << 24
  words[13] |= 1

  let decoded = admission(words)
  #expect(decoded?.optionalFeatures == 0xfff)

  var noStage2LPA2 = words
  noStage2LPA2[6] &= ~(15 << 32)
  #expect((admission(noStage2LPA2)?.optionalFeatures ?? 0) & 0xc0 == 0x40)

  var pauthLROnly = words
  pauthLROnly[4] &= ~(15 << 4)
  pauthLROnly[4] |= 6 << 4
  #expect((admission(pauthLROnly)?.optionalFeatures ?? 0) & 0x8 == 0)

  var nv2p1Only = words
  nv2p1Only[16] |= 2 << 20
  #expect((admission(nv2p1Only)?.optionalFeatures ?? 0) & 0x100 == 0)
}
