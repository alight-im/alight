import KCore
import Testing

/// Independent reference for Unicode well-formed UTF-8 byte sequences,
/// written directly from the Unicode Standard's Table 3-7 rather than from
/// any property of the implementation under test. `validUTF8` must agree
/// with it on every input: anything else is either an acceptance of
/// malformed input across a trust boundary or a refusal of a scalar the
/// kernel diagnostic paths must carry.
private func table37WellFormedUTF8(_ bytes: [UInt8]) -> Bool {
  var index = 0
  while index < bytes.count {
    let first = bytes[index]
    switch first {
    case 0x00...0x7f:
      index += 1
    case 0xc2...0xdf:
      guard index + 1 < bytes.count else { return false }
      guard bytes[index + 1] & 0xc0 == 0x80 else { return false }
      index += 2
    case 0xe0:
      guard index + 2 < bytes.count else { return false }
      guard bytes[index + 1] >= 0xa0, bytes[index + 1] <= 0xbf,
        bytes[index + 2] & 0xc0 == 0x80
      else { return false }
      index += 3
    case 0xe1...0xec, 0xee, 0xef:
      guard index + 2 < bytes.count else { return false }
      guard bytes[index + 1] & 0xc0 == 0x80, bytes[index + 2] & 0xc0 == 0x80
      else { return false }
      index += 3
    case 0xed:
      guard index + 2 < bytes.count else { return false }
      guard bytes[index + 1] >= 0x80, bytes[index + 1] <= 0x9f,
        bytes[index + 2] & 0xc0 == 0x80
      else { return false }
      index += 3
    case 0xf0:
      guard index + 3 < bytes.count else { return false }
      guard bytes[index + 1] >= 0x90, bytes[index + 1] <= 0xbf,
        bytes[index + 2] & 0xc0 == 0x80, bytes[index + 3] & 0xc0 == 0x80
      else { return false }
      index += 4
    case 0xf1...0xf3:
      guard index + 3 < bytes.count else { return false }
      guard bytes[index + 1] & 0xc0 == 0x80, bytes[index + 2] & 0xc0 == 0x80,
        bytes[index + 3] & 0xc0 == 0x80
      else { return false }
      index += 4
    case 0xf4:
      guard index + 3 < bytes.count else { return false }
      guard bytes[index + 1] >= 0x80, bytes[index + 1] <= 0x8f,
        bytes[index + 2] & 0xc0 == 0x80, bytes[index + 3] & 0xc0 == 0x80
      else { return false }
      index += 4
    default:
      return false
    }
  }
  return true
}

private func kernelValidUTF8(_ bytes: [UInt8]) -> Bool {
  bytes.withUnsafeBytes { validUTF8($0) }
}

@Test func utf8ValidationAgreesWithTable37OnExhaustiveShortInputs() {
  // Every one-byte input and every two-byte input: 65,536 cases covering
  // every lead byte paired with every continuation or non-continuation.
  var disagreements = 0
  for first in 0...255 {
    let one = [UInt8(first)]
    if kernelValidUTF8(one) != table37WellFormedUTF8(one) { disagreements += 1 }
    for second in 0...255 {
      let two = [UInt8(first), UInt8(second)]
      if kernelValidUTF8(two) != table37WellFormedUTF8(two) { disagreements += 1 }
    }
  }
  #expect(disagreements == 0)
}

@Test func utf8ValidationAgreesWithTable37OnBoundaryCorpus() {
  // The exact edges of Table 3-7's ranges: the first and last well-formed
  // sequence of every row, the first overlong form below each row, and the
  // first out-of-range form above it.
  let corpus: [[UInt8]] = [
    [0x00], [0x7f],
    [0xc2, 0x80], [0xdf, 0xbf],
    [0xc0, 0x80], [0xc1, 0xbf],
    [0xe0, 0xa0, 0x80], [0xe0, 0xbf, 0xbf],
    [0xe0, 0x9f, 0xbf],
    [0xe1, 0x80, 0x80], [0xec, 0xbf, 0xbf],
    [0xed, 0x80, 0x80], [0xed, 0x9f, 0xbf],
    [0xed, 0xa0, 0x80], [0xed, 0xbf, 0xbf],
    [0xee, 0x80, 0x80], [0xef, 0xbf, 0xbf],
    [0xf0, 0x90, 0x80, 0x80], [0xf0, 0xbf, 0xbf, 0xbf],
    [0xf0, 0x8f, 0xbf, 0xbf],
    [0xf1, 0x80, 0x80, 0x80], [0xf3, 0xbf, 0xbf, 0xbf],
    [0xf4, 0x80, 0x80, 0x80], [0xf4, 0x8f, 0xbf, 0xbf],
    [0xf4, 0x90, 0x80, 0x80],
    [0xf5, 0x80, 0x80, 0x80], [0xff],
    // Truncations of a valid four-byte sequence at every length.
    [0xf4], [0xf4, 0x8f], [0xf4, 0x8f, 0xbf],
    // A valid sequence followed by a stray continuation.
    [0x61, 0x80],
    // Continuations in place of a lead.
    [0x80, 0x61], [0xbf, 0xbf],
  ]
  var disagreements = 0
  for bytes in corpus {
    if kernelValidUTF8(bytes) != table37WellFormedUTF8(bytes) { disagreements += 1 }
  }
  #expect(disagreements == 0)
}

@Test func utf8ValidationAgreesWithTable37UnderRandomMutation() {
  // Random byte strings biased toward multi-byte lead and continuation
  // values, plus random single-byte mutations of well-formed sequences.
  // Agreement on thousands of shaped inputs is the differential evidence;
  // the reference is never the implementation's own logic.
  var state: UInt64 = 0x243f_6a88_85a3_08d3
  func nextByte() -> UInt8 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    z ^= z >> 31
    return UInt8(truncatingIfNeeded: z)
  }
  var disagreements = 0
  var produced = 0
  while produced < 4096 {
    var bytes: [UInt8] = []
    let length = Int(nextByte() & 7)
    for _ in 0..<length {
      // Half uniform bytes, half bytes drawn from the structural range
      // 0x80...0xff where every well-formedness decision is made.
      let byte = nextByte()
      bytes.append(byte & 1 == 0 ? byte : 0x80 | (byte & 0x7f))
    }
    if kernelValidUTF8(bytes) != table37WellFormedUTF8(bytes) { disagreements += 1 }

    // Mutate a well-formed sequence: every scalar boundary below U+0080 is
    // trivial, so use the three- and four-byte forms whose continuation
    // constraints the mutation is most likely to break either way.
    var base: [UInt8] = [0xf0, 0x90, 0x80, 0x80, 0xe1, 0x80, 0x80]
    let position = Int(nextByte()) % base.count
    base[position] = nextByte()
    if kernelValidUTF8(base) != table37WellFormedUTF8(base) { disagreements += 1 }
    produced += 1
  }
  #expect(disagreements == 0)
}
