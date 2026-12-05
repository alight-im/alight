/// AES-256 block cipher schedules for TRFS's XTS data unit encryption.
///
/// This is the portable kernel implementation of the cipher contract: fixed
/// storage, no allocation, no recursion and no key bytes after expansion. The
/// architecture composition may substitute a CPU AES-instruction implementation
/// of the same `XtsCipher` boundary; both are keyed only through the retained
/// nonexportable key-object identity and neither can be reached by a driver.
///
/// The substitution tables are generated once at key-pinning time using the
/// arithmetic AES inverse/affine definition, then held in the pinned cipher
/// state. Raw key material is copied only long enough to expand the two
/// independent AES-256 schedules. XTS requires those keys to be distinct.
public struct TrfsAes256XtsCipher: XtsCipher {
  public let keyObject: UInt64
  private var tweakSchedule = InlineArray<240, UInt8>(repeating: 0)
  private var dataSchedule = InlineArray<240, UInt8>(repeating: 0)
  private var inverseDataSchedule = InlineArray<240, UInt8>(repeating: 0)
  private var substitution = InlineArray<256, UInt8>(repeating: 0)
  private var inverseSubstitution = InlineArray<256, UInt8>(repeating: 0)
  private var encryption0 = InlineArray<256, UInt32>(repeating: 0)
  private var encryption1 = InlineArray<256, UInt32>(repeating: 0)
  private var encryption2 = InlineArray<256, UInt32>(repeating: 0)
  private var encryption3 = InlineArray<256, UInt32>(repeating: 0)
  private var decryption0 = InlineArray<256, UInt32>(repeating: 0)
  private var decryption1 = InlineArray<256, UInt32>(repeating: 0)
  private var decryption2 = InlineArray<256, UInt32>(repeating: 0)
  private var decryption3 = InlineArray<256, UInt32>(repeating: 0)

  /// Expand the two AES-256 keys of one XTS key pair. `tweakKey` is the key
  /// used only for encrypted sector tweaks and `dataKey` only for data. The
  /// buffers are exactly 32 bytes each, kernel-private, and distinct.
  // Invariant: keys are pinned 32-byte inputs; fixed loops stay inside pinned schedule storage.
  public init?(
    keyObject: UInt64,
    tweakKey: UnsafeRawBufferPointer,
    dataKey: UnsafeRawBufferPointer
  ) {
    guard keyObject != 0, tweakKey.count == 32, dataKey.count == 32 else { return nil }
    var difference = UInt8(0)
    for i in 0..<32 { unsafe difference |= tweakKey[i] ^ dataKey[i] }
    guard difference != 0 else { return nil }
    self.keyObject = keyObject
    Self.makeSubstitution(into: &substitution, inverse: &inverseSubstitution)
    makeRoundTables()
    unsafe Self.expand(key: tweakKey, into: &tweakSchedule, substitution: substitution)
    unsafe Self.expand(key: dataKey, into: &dataSchedule, substitution: substitution)
    inverseDataSchedule = Self.inverseMixedSchedule(dataSchedule)
  }

  /// Best-effort erasure of the expanded key material. Native composition
  /// pins this value in non-pagable kernel memory; erasure is explicit because
  /// the schedules are equivalent to the keys for confidentiality.
  public mutating func eraseKeyframes() {
    for i in 0..<240 {
      tweakSchedule[i] = 0
      dataSchedule[i] = 0
      inverseDataSchedule[i] = 0
    }
  }

  public mutating func encryptTweak(_ block: CipherBlock) -> CipherBlock? {
    crypt(block, schedule: tweakSchedule, decrypt: false)
  }

  public mutating func data(_ block: CipherBlock, decrypt: Bool) -> CipherBlock? {
    crypt(block, schedule: decrypt ? inverseDataSchedule : dataSchedule, decrypt: decrypt)
  }

  private mutating func crypt(
    _ input: CipherBlock, schedule: borrowing InlineArray<240, UInt8>, decrypt: Bool
  ) -> CipherBlock {
    var column0 = Self.column0(input)
    var column1 = Self.column1(input)
    var column2 = Self.column2(input)
    var column3 = Self.column3(input)
    if decrypt {
      column0 ^= Self.roundKey(schedule, round: 14, column: 0)
      column1 ^= Self.roundKey(schedule, round: 14, column: 1)
      column2 ^= Self.roundKey(schedule, round: 14, column: 2)
      column3 ^= Self.roundKey(schedule, round: 14, column: 3)
      var round = 13
      while round >= 1 {
        let next0 = decryption0[Int(Self.row0(column0))] ^ decryption1[Int(Self.row1(column3))]
          ^ decryption2[Int(Self.row2(column2))] ^ decryption3[Int(Self.row3(column1))]
          ^ Self.roundKey(schedule, round: round, column: 0)
        let next1 = decryption0[Int(Self.row0(column1))] ^ decryption1[Int(Self.row1(column0))]
          ^ decryption2[Int(Self.row2(column3))] ^ decryption3[Int(Self.row3(column2))]
          ^ Self.roundKey(schedule, round: round, column: 1)
        let next2 = decryption0[Int(Self.row0(column2))] ^ decryption1[Int(Self.row1(column1))]
          ^ decryption2[Int(Self.row2(column0))] ^ decryption3[Int(Self.row3(column3))]
          ^ Self.roundKey(schedule, round: round, column: 2)
        let next3 = decryption0[Int(Self.row0(column3))] ^ decryption1[Int(Self.row1(column2))]
          ^ decryption2[Int(Self.row2(column1))] ^ decryption3[Int(Self.row3(column0))]
          ^ Self.roundKey(schedule, round: round, column: 3)
        column0 = next0
        column1 = next1
        column2 = next2
        column3 = next3
        round -= 1
      }
      let final0 = Self.word(
        inverseSubstitution[Int(Self.row0(column0))],
        inverseSubstitution[Int(Self.row1(column3))],
        inverseSubstitution[Int(Self.row2(column2))],
        inverseSubstitution[Int(Self.row3(column1))])
        ^ Self.roundKey(schedule, round: 0, column: 0)
      let final1 = Self.word(
        inverseSubstitution[Int(Self.row0(column1))],
        inverseSubstitution[Int(Self.row1(column0))],
        inverseSubstitution[Int(Self.row2(column3))],
        inverseSubstitution[Int(Self.row3(column2))])
        ^ Self.roundKey(schedule, round: 0, column: 1)
      let final2 = Self.word(
        inverseSubstitution[Int(Self.row0(column2))],
        inverseSubstitution[Int(Self.row1(column1))],
        inverseSubstitution[Int(Self.row2(column0))],
        inverseSubstitution[Int(Self.row3(column3))])
        ^ Self.roundKey(schedule, round: 0, column: 2)
      let final3 = Self.word(
        inverseSubstitution[Int(Self.row0(column3))],
        inverseSubstitution[Int(Self.row1(column2))],
        inverseSubstitution[Int(Self.row2(column1))],
        inverseSubstitution[Int(Self.row3(column0))])
        ^ Self.roundKey(schedule, round: 0, column: 3)
      return Self.block(final0, final1, final2, final3)
    }
    column0 ^= Self.roundKey(schedule, round: 0, column: 0)
    column1 ^= Self.roundKey(schedule, round: 0, column: 1)
    column2 ^= Self.roundKey(schedule, round: 0, column: 2)
    column3 ^= Self.roundKey(schedule, round: 0, column: 3)
    for round in 1..<14 {
      let next0 = encryption0[Int(Self.row0(column0))] ^ encryption1[Int(Self.row1(column1))]
        ^ encryption2[Int(Self.row2(column2))] ^ encryption3[Int(Self.row3(column3))]
        ^ Self.roundKey(schedule, round: round, column: 0)
      let next1 = encryption0[Int(Self.row0(column1))] ^ encryption1[Int(Self.row1(column2))]
        ^ encryption2[Int(Self.row2(column3))] ^ encryption3[Int(Self.row3(column0))]
        ^ Self.roundKey(schedule, round: round, column: 1)
      let next2 = encryption0[Int(Self.row0(column2))] ^ encryption1[Int(Self.row1(column3))]
        ^ encryption2[Int(Self.row2(column0))] ^ encryption3[Int(Self.row3(column1))]
        ^ Self.roundKey(schedule, round: round, column: 2)
      let next3 = encryption0[Int(Self.row0(column3))] ^ encryption1[Int(Self.row1(column0))]
        ^ encryption2[Int(Self.row2(column1))] ^ encryption3[Int(Self.row3(column2))]
        ^ Self.roundKey(schedule, round: round, column: 3)
      column0 = next0
      column1 = next1
      column2 = next2
      column3 = next3
    }
    let final0 = Self.word(
      substitution[Int(Self.row0(column0))], substitution[Int(Self.row1(column1))],
      substitution[Int(Self.row2(column2))], substitution[Int(Self.row3(column3))])
      ^ Self.roundKey(schedule, round: 14, column: 0)
    let final1 = Self.word(
      substitution[Int(Self.row0(column1))], substitution[Int(Self.row1(column2))],
      substitution[Int(Self.row2(column3))], substitution[Int(Self.row3(column0))])
      ^ Self.roundKey(schedule, round: 14, column: 1)
    let final2 = Self.word(
      substitution[Int(Self.row0(column2))], substitution[Int(Self.row1(column3))],
      substitution[Int(Self.row2(column0))], substitution[Int(Self.row3(column1))])
      ^ Self.roundKey(schedule, round: 14, column: 2)
    let final3 = Self.word(
      substitution[Int(Self.row0(column3))], substitution[Int(Self.row1(column0))],
      substitution[Int(Self.row2(column1))], substitution[Int(Self.row3(column2))])
      ^ Self.roundKey(schedule, round: 14, column: 3)
    return Self.block(final0, final1, final2, final3)
  }

  private static func byte(_ word: UInt64, _ at: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: word >> (at * 8)) & 0xff
  }
  private static func row0(_ word: UInt32) -> UInt32 { word >> 24 }
  private static func row1(_ word: UInt32) -> UInt32 { (word >> 16) & 0xff }
  private static func row2(_ word: UInt32) -> UInt32 { (word >> 8) & 0xff }
  private static func row3(_ word: UInt32) -> UInt32 { word & 0xff }

  private static func word(_ row0: UInt8, _ row1: UInt8, _ row2: UInt8, _ row3: UInt8) -> UInt32 {
    UInt32(row0) << 24 | UInt32(row1) << 16 | UInt32(row2) << 8 | UInt32(row3)
  }

  private static func roundKey(
    _ schedule: borrowing InlineArray<240, UInt8>, round: Int, column: Int
  ) -> UInt32 {
    let at = round * 16 + column * 4
    return word(schedule[at], schedule[at + 1], schedule[at + 2], schedule[at + 3])
  }
  private static func column0(_ input: CipherBlock) -> UInt32 {
    word(
      UInt8(byte(input.low, 0)), UInt8(byte(input.low, 1)),
      UInt8(byte(input.low, 2)), UInt8(byte(input.low, 3)))
  }
  private static func column1(_ input: CipherBlock) -> UInt32 {
    word(
      UInt8(byte(input.low, 4)), UInt8(byte(input.low, 5)),
      UInt8(byte(input.low, 6)), UInt8(byte(input.low, 7)))
  }
  private static func column2(_ input: CipherBlock) -> UInt32 {
    word(
      UInt8(byte(input.high, 0)), UInt8(byte(input.high, 1)),
      UInt8(byte(input.high, 2)), UInt8(byte(input.high, 3)))
  }
  private static func column3(_ input: CipherBlock) -> UInt32 {
    word(
      UInt8(byte(input.high, 4)), UInt8(byte(input.high, 5)),
      UInt8(byte(input.high, 6)), UInt8(byte(input.high, 7)))
  }
  private static func outputByte(_ word: UInt32, _ row: UInt32) -> UInt64 {
    UInt64((word >> (24 - row * 8)) & 0xff)
  }
  private static func block(
    _ column0: UInt32, _ column1: UInt32, _ column2: UInt32, _ column3: UInt32
  ) -> CipherBlock {
    var low = UInt64(0), high = UInt64(0)
    for row in 0..<4 {
      low |= outputByte(column0, UInt32(row)) << (row * 8)
      low |= outputByte(column1, UInt32(row)) << ((row + 4) * 8)
      high |= outputByte(column2, UInt32(row)) << (row * 8)
      high |= outputByte(column3, UInt32(row)) << ((row + 4) * 8)
    }
    return CipherBlock(low: low, high: high)
  }

  /// AES key expansion for the 60 words of an AES-256 schedule, stored as
  /// bytes in round-major then column-major order (round * 16 + column * 4 +
  /// row), matching the packed word rows above.
  // Invariant: keys are pinned 32-byte inputs; fixed loops stay inside pinned schedule storage.
  private static func expand(
    key: UnsafeRawBufferPointer, into schedule: inout InlineArray<240, UInt8>,
    substitution: borrowing InlineArray<256, UInt8>
  ) {
    for i in 0..<32 { schedule[i] = unsafe key[i] }
    let rcon: InlineArray<7, UInt8> = [1, 2, 4, 8, 16, 32, 64]
    for word in 8..<60 {
      var temp = InlineArray<4, UInt8>(repeating: 0)
      for i in 0..<4 { temp[i] = schedule[(word - 1) * 4 + i] }
      if word % 8 == 0 {
        let first = temp[0]
        temp[0] = substitution[Int(temp[1])] ^ rcon[word / 8 - 1]
        temp[1] = substitution[Int(temp[2])]
        temp[2] = substitution[Int(temp[3])]
        temp[3] = substitution[Int(first)]
      } else if word % 8 == 4 {
        for i in 0..<4 { temp[i] = substitution[Int(temp[i])] }
      }
      for i in 0..<4 { schedule[word * 4 + i] = schedule[(word - 8) * 4 + i] ^ temp[i] }
    }
  }

  /// Inverse-cipher round keys: rounds 1…13 are passed through inverse
  /// MixColumns so the T-table round can compose inverse substitution and
  /// inverse mixing before XORing the key. The first and last round keys are
  /// unchanged. This schedule is key material and stays in the same pinned
  /// cipher state as the encryption schedule.
  private static func inverseMixedSchedule(
    _ schedule: InlineArray<240, UInt8>
  ) -> InlineArray<240, UInt8> {
    var result = schedule
    for round in 1..<14 {
      for column in 0..<4 {
        let at = round * 16 + column * 4
        let s0 = schedule[at], s1 = schedule[at + 1], s2 = schedule[at + 2], s3 = schedule[at + 3]
        result[at] = multiply(14, s0) ^ multiply(11, s1) ^ multiply(13, s2) ^ multiply(9, s3)
        result[at + 1] = multiply(9, s0) ^ multiply(14, s1) ^ multiply(11, s2) ^ multiply(13, s3)
        result[at + 2] = multiply(13, s0) ^ multiply(9, s1) ^ multiply(14, s2) ^ multiply(11, s3)
        result[at + 3] = multiply(11, s0) ^ multiply(13, s1) ^ multiply(9, s2) ^ multiply(14, s3)
      }
    }
    return result
  }

  /// Build the round-composed substitution/MixColumns tables once at key
  /// pinning time. They are key-independent affine transformations; raw key
  /// material still appears only in the two expanded round-key schedules.
  private mutating func makeRoundTables() {
    for i in 0..<256 {
      let s = substitution[i]
      let inverse = inverseSubstitution[i]
      let s2 = Self.multiply(2, s)
      let s3 = s2 ^ s
      encryption0[i] = Self.word(s2, s, s, s3)
      encryption1[i] = Self.word(s3, s2, s, s)
      encryption2[i] = Self.word(s, s3, s2, s)
      encryption3[i] = Self.word(s, s, s3, s2)
      let i9 = Self.multiply(9, inverse)
      let i11 = Self.multiply(11, inverse)
      let i13 = Self.multiply(13, inverse)
      let i14 = Self.multiply(14, inverse)
      decryption0[i] = Self.word(i14, i9, i13, i11)
      decryption1[i] = Self.word(i11, i14, i9, i13)
      decryption2[i] = Self.word(i13, i11, i14, i9)
      decryption3[i] = Self.word(i9, i13, i11, i14)
    }
  }

  private static func makeSubstitution(
    into substitution: inout InlineArray<256, UInt8>,
    inverse: inout InlineArray<256, UInt8>
  ) {
    for i in 0..<256 {
      let x = UInt8(i)
      let inv = multiplicativeInverse(x)
      let value = inv ^ rotate(inv, 1) ^ rotate(inv, 2) ^ rotate(inv, 3) ^ rotate(inv, 4) ^ 0x63
      substitution[i] = value
      inverse[Int(value)] = x
    }
  }

  private static func rotate(_ x: UInt8, _ n: UInt8) -> UInt8 {
    (x << n) | (x >> (8 - n))
  }

  /// GF(2^8) multiplication with a fixed iteration count and no secret-dependent
  /// branch in the accumulator. This is used to construct the key-independent
  /// substitution tables, not as the per-sector fast path.
  private static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
    var result = UInt8(0)
    var x = a
    var y = b
    for _ in 0..<8 {
      let mask = UInt8(0) &- (y & 1)
      result ^= x & mask
      let carry = x >> 7
      x = (x << 1) ^ (0x1b & (UInt8(0) &- carry))
      y >>= 1
    }
    return result
  }

  /// x^254 in GF(2^8), which is the multiplicative inverse for nonzero x and
  /// zero for zero. The exponent chain is fixed and independent of the input.
  private static func multiplicativeInverse(_ x: UInt8) -> UInt8 {
    let x2 = multiply(x, x)
    let x4 = multiply(x2, x2)
    let x8 = multiply(x4, x4)
    let x16 = multiply(x8, x8)
    let x32 = multiply(x16, x16)
    let x64 = multiply(x32, x32)
    let x128 = multiply(x64, x64)
    var result = multiply(x2, x4)
    result = multiply(result, x8)
    result = multiply(result, x16)
    result = multiply(result, x32)
    result = multiply(result, x64)
    result = multiply(result, x128)
    return result
  }
}
