import Tarboot
import Testing

private func admission(_ raw: [UInt64]) -> AArch64ProcessorAdmission? {
  raw.withUnsafeBufferPointer { admitAArch64ProcessorEvidence($0) }
}

private let aarch64MandatoryFields = [
  (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
  (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
  (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
  (7, 8, 1), (7, 20, 2), (8, 32, 1),
]

private func aarch64MandatorySnapshot() -> [UInt64] {
  var words = [UInt64](repeating: 0, count: 12)
  words[0] = 8
  words[9] = 62_500_000
  for (index, shift, value) in aarch64MandatoryFields { words[index] |= UInt64(value) << shift }
  return words
}

private func shortfallText(_ text: StaticString) -> String {
  String(
    decoding: UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount),
    as: UTF8.self)
}

@Test func aarch64BootAdmissionRequiresEveryMandatoryFeature() {
  let fields = aarch64MandatoryFields
  let words = aarch64MandatorySnapshot()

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
  // The defined extension ends at MMFR4. An unversioned tail is malformed
  // evidence, never forward-compatible padding.
  #expect(admission(words + [UInt64](repeating: 0, count: 6)) == nil)

  // Reserved capture bits are malformed evidence, distinct from a real CPU
  // at another exception level or one with a lower architected frequency.
  var malformedEL = words
  malformedEL[0] |= 1
  #expect(admission(malformedEL) == nil)
  malformedEL[0] = 8 | (UInt64(1) << 63)
  #expect(admission(malformedEL) == nil)
  var malformedFrequency = words
  malformedFrequency[9] |= UInt64(1) << 32
  #expect(admission(malformedFrequency) == nil)
}

@Test func aarch64ShortfallEvidenceSeparatesMissingMandatoryRows() {
  let words = aarch64MandatorySnapshot()
  var damaged: [[UInt64]] = []

  var el1 = words
  el1[0] = 4
  damaged.append(el1)
  var noEL2 = words
  noEL2[1] &= ~(15 << 8)
  damaged.append(noEL2)
  var noVHE = words
  noVHE[7] &= ~(15 << 8)
  damaged.append(noVHE)
  var noGranule = words
  noGranule[6] &= ~(15 << 20)
  damaged.append(noGranule)
  var noPAN2 = words
  noPAN2[7] &= ~(15 << 20)
  damaged.append(noPAN2)
  var noGIC = words
  noGIC[1] &= ~(15 << 24)
  damaged.append(noGIC)
  var noTimer = words
  noTimer[9] = 0
  damaged.append(noTimer)
  var belowBase = words
  belowBase[3] &= ~(15 << 16)
  damaged.append(belowBase)

  let diagnostics = damaged.map { snapshot -> String in
    guard let admitted = admission(snapshot) else {
      Issue.record("damaged feature evidence must remain decodable")
      return ""
    }
    #expect(!admitted.mandatory)
    return shortfallText(aarch64ProcessorShortfall(admitted))
  }
  #expect(Set(diagnostics).count == diagnostics.count)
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

@Test func aarch64BootAdmissionDecodesTVISAPublicationFeatures() {
  var words = [UInt64](repeating: 0, count: 17)
  words[3] |= 1 << 60  // RNDR
  words[3] |= 2 << 4  // AES and PMULL
  words[3] |= 1 << 8  // SHA1
  words[3] |= 2 << 12  // SHA256 and SHA512
  words[3] |= 1 << 32  // SHA3
  words[3] |= 1 << 48  // FHM
  words[4] |= 1 << 44  // BF16
  words[4] |= 1 << 52  // I8MM

  let expected =
    AArch64BootOptionalFeatureBit.rng | AArch64BootOptionalFeatureBit.aes
    | AArch64BootOptionalFeatureBit.pmull | AArch64BootOptionalFeatureBit.sha1
    | AArch64BootOptionalFeatureBit.sha2 | AArch64BootOptionalFeatureBit.sha3
    | AArch64BootOptionalFeatureBit.sha512 | AArch64BootOptionalFeatureBit.fhm
    | AArch64BootOptionalFeatureBit.bf16 | AArch64BootOptionalFeatureBit.i8mm
  #expect((admission(words)?.optionalFeatures ?? 0) & 0x3ff_0000 == expected)

  var aesOnly = words
  aesOnly[3] &= ~(15 << 4)
  aesOnly[3] |= 1 << 4
  let aesDecoded = admission(aesOnly)?.optionalFeatures ?? 0
  #expect(aesDecoded & AArch64BootOptionalFeatureBit.aes != 0)
  #expect(aesDecoded & AArch64BootOptionalFeatureBit.pmull == 0)

  var sha256Only = words
  sha256Only[3] &= ~(15 << 12)
  sha256Only[3] |= 1 << 12
  let shaDecoded = admission(sha256Only)?.optionalFeatures ?? 0
  #expect(shaDecoded & AArch64BootOptionalFeatureBit.sha2 != 0)
  #expect(shaDecoded & AArch64BootOptionalFeatureBit.sha512 == 0)
}
