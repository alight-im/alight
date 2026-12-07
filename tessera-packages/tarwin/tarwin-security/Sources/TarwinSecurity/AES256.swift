// AES-256 (FIPS 197) and the AES key wrap (RFC 3394) for kernel key objects
// (Tarwin §25.7). Keys wrapped here are the stored form of per-user keys and
// of any key object that leaves the kernel: the wrapped bytes may be written
// anywhere, the clear key never is.
//
// The block cipher has no secret-dependent table index and no
// secret-dependent branch: the substitution is computed arithmetically
// (inversion in GF(2^8) followed by the affine map) for every byte. Key
// wrapping is a rare operation (unlocking a user's key, creating a key), so
// it pays for constant time with throughput. The same arithmetic cipher backs
// the canonical one-shot AES-256-XTS reference operation below; production
// storage throughput comes from pinned CPU cipher schedules keyed through
// `KernelKeyring.withStoragePair`, never from exporting key bytes.

@inline(__always)
private func aesMultiply(_ left: UInt8, _ right: UInt8) -> UInt8 {
  var a = left
  var b = right
  var product: UInt8 = 0
  for _ in 0..<8 {
    product ^= a & (0 &- (b & 1))
    let carry = 0 &- (a >> 7)
    a = (a << 1) ^ (carry & 0x1b)
    b >>= 1
  }
  return product
}

/// The multiplicative inverse in GF(2^8), with 0 mapping to 0: x^254.
@inline(__always)
private func aesInverse(_ x: UInt8) -> UInt8 {
  let x2 = aesMultiply(x, x)
  let x4 = aesMultiply(x2, x2)
  let x8 = aesMultiply(x4, x4)
  let x16 = aesMultiply(x8, x8)
  let x32 = aesMultiply(x16, x16)
  let x64 = aesMultiply(x32, x32)
  let x128 = aesMultiply(x64, x64)
  var result = aesMultiply(x2, x4)
  result = aesMultiply(result, x8)
  result = aesMultiply(result, x16)
  result = aesMultiply(result, x32)
  result = aesMultiply(result, x64)
  return aesMultiply(result, x128)
}

@inline(__always)
private func rotateLeft(_ value: UInt8, _ count: UInt8) -> UInt8 {
  (value << count) | (value >> (8 - count))
}

@inline(__always)
private func aesSubstitute(_ value: UInt8) -> UInt8 {
  let inverse = aesInverse(value)
  return inverse ^ rotateLeft(inverse, 1) ^ rotateLeft(inverse, 2) ^ rotateLeft(inverse, 3)
    ^ rotateLeft(inverse, 4) ^ 0x63
}

@inline(__always)
private func aesInverseSubstitute(_ value: UInt8) -> UInt8 {
  aesInverse(rotateLeft(value, 1) ^ rotateLeft(value, 3) ^ rotateLeft(value, 6) ^ 0x05)
}

@inline(__always)
private func aesDouble(_ value: UInt8) -> UInt8 {
  (value << 1) ^ ((0 &- (value >> 7)) & 0x1b)
}

/// One expanded AES-256 key. The schedule is as secret as the key; `erase`
/// clears it, and every owner in this module does so before returning.
struct AES256: ~Copyable {
  private var schedule = InlineArray<240, UInt8>(repeating: 0)

  /// `key` is exactly 32 bytes.
  init?(key: UnsafeRawBufferPointer) {
    guard key.count == 32 else { return nil }
    for index in 0..<32 { schedule[index] = key[index] }
    var roundConstant: UInt8 = 1
    var position = 32
    while position < 240 {
      var t0 = schedule[position - 4]
      var t1 = schedule[position - 3]
      var t2 = schedule[position - 2]
      var t3 = schedule[position - 1]
      if position % 32 == 0 {
        let first = t0
        t0 = aesSubstitute(t1) ^ roundConstant
        t1 = aesSubstitute(t2)
        t2 = aesSubstitute(t3)
        t3 = aesSubstitute(first)
        roundConstant = aesDouble(roundConstant)
      } else if position % 32 == 16 {
        t0 = aesSubstitute(t0)
        t1 = aesSubstitute(t1)
        t2 = aesSubstitute(t2)
        t3 = aesSubstitute(t3)
      }
      schedule[position] = schedule[position - 32] ^ t0
      schedule[position + 1] = schedule[position - 31] ^ t1
      schedule[position + 2] = schedule[position - 30] ^ t2
      schedule[position + 3] = schedule[position - 29] ^ t3
      position += 4
    }
  }

  mutating func erase() {
    withUnsafeMutableBytes(of: &schedule) { eraseSecretBytes($0) }
  }

  private borrowing func addRoundKey(_ round: Int, _ state: inout InlineArray<16, UInt8>) {
    for index in 0..<16 { state[index] ^= schedule[round * 16 + index] }
  }

  /// Encrypt one block in place. The state is column-major, as in FIPS 197.
  borrowing func encrypt(_ state: inout InlineArray<16, UInt8>) {
    addRoundKey(0, &state)
    for round in 1...14 {
      var next = InlineArray<16, UInt8>(repeating: 0)
      // SubBytes and ShiftRows: row r of column c comes from column c + r.
      for column in 0..<4 {
        for row in 0..<4 {
          next[column * 4 + row] = aesSubstitute(state[((column + row) & 3) * 4 + row])
        }
      }
      if round != 14 {
        for column in 0..<4 {
          let a0 = next[column * 4]
          let a1 = next[column * 4 + 1]
          let a2 = next[column * 4 + 2]
          let a3 = next[column * 4 + 3]
          let all = a0 ^ a1 ^ a2 ^ a3
          next[column * 4] = a0 ^ all ^ aesDouble(a0 ^ a1)
          next[column * 4 + 1] = a1 ^ all ^ aesDouble(a1 ^ a2)
          next[column * 4 + 2] = a2 ^ all ^ aesDouble(a2 ^ a3)
          next[column * 4 + 3] = a3 ^ all ^ aesDouble(a3 ^ a0)
        }
      }
      state = next
      addRoundKey(round, &state)
      withUnsafeMutableBytes(of: &next) { eraseSecretBytes($0) }
    }
  }

  /// Decrypt one block in place (the straightforward inverse cipher).
  borrowing func decrypt(_ state: inout InlineArray<16, UInt8>) {
    addRoundKey(14, &state)
    var round = 13
    while round >= 0 {
      var next = InlineArray<16, UInt8>(repeating: 0)
      // InvShiftRows and InvSubBytes: row r of column c comes from column c - r.
      for column in 0..<4 {
        for row in 0..<4 {
          next[column * 4 + row] = aesInverseSubstitute(state[((column + 4 - row) & 3) * 4 + row])
        }
      }
      state = next
      addRoundKey(round, &state)
      if round != 0 {
        for column in 0..<4 {
          let a0 = state[column * 4]
          let a1 = state[column * 4 + 1]
          let a2 = state[column * 4 + 2]
          let a3 = state[column * 4 + 3]
          // Multiply the column by {0e, 0b, 0d, 09}: first by {05, 00, 04, 00},
          // then by the forward matrix {02, 03, 01, 01}.
          let u = aesDouble(aesDouble(a0 ^ a2))
          let v = aesDouble(aesDouble(a1 ^ a3))
          let b0 = a0 ^ u
          let b1 = a1 ^ v
          let b2 = a2 ^ u
          let b3 = a3 ^ v
          let all = b0 ^ b1 ^ b2 ^ b3
          state[column * 4] = b0 ^ all ^ aesDouble(b0 ^ b1)
          state[column * 4 + 1] = b1 ^ all ^ aesDouble(b1 ^ b2)
          state[column * 4 + 2] = b2 ^ all ^ aesDouble(b2 ^ b3)
          state[column * 4 + 3] = b3 ^ all ^ aesDouble(b3 ^ b0)
        }
      }
      withUnsafeMutableBytes(of: &next) { eraseSecretBytes($0) }
      round -= 1
    }
  }
}

/// Encrypt or decrypt one AES-256 block: the primitive under the key wrap,
/// reachable so its behavior can be checked against FIPS 197. False for a
/// key that is not 32 bytes or a block that is not 16.
func aes256Block(
  key: UnsafeRawBufferPointer, block: UnsafeMutableRawBufferPointer, decrypt: Bool
) -> Bool {
  guard block.count == 16, var cipher = AES256(key: key) else { return false }
  var state = InlineArray<16, UInt8>(repeating: 0)
  for index in 0..<16 { state[index] = block[index] }
  if decrypt { cipher.decrypt(&state) } else { cipher.encrypt(&state) }
  for index in 0..<16 { block[index] = state[index] }
  cipher.erase()
  withUnsafeMutableBytes(of: &state) { eraseSecretBytes($0) }
  return true
}

/// Byte count of the wrapped form of `keyByteCount` key bytes, or nil when
/// the key wrap does not take that length (a positive multiple of 8, at
/// least 16).
public func aesKeyWrapByteCount(keyByteCount: Int) -> Int? {
  guard keyByteCount >= 16, keyByteCount % 8 == 0, keyByteCount <= 64 else { return nil }
  return keyByteCount + 8
}

private let keyWrapInitialValue: UInt8 = 0xa6

/// RFC 3394 key wrap of `key` (16 to 64 bytes, a multiple of 8) under the
/// 32-byte `wrappingKey`. `output` is exactly eight bytes longer than `key`
/// and disjoint from both inputs; an overlap is a write-nothing refusal, not
/// an in-place operation.
func aesKeyWrap(
  wrappingKey: UnsafeRawBufferPointer, key: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let wrappedCount = aesKeyWrapByteCount(keyByteCount: key.count),
    output.count == wrappedCount,
    outputDisjoint(from: wrappingKey, into: output),
    outputDisjoint(from: key, into: output),
    var cipher = AES256(key: wrappingKey)
  else { return false }
  let blocks = key.count / 8
  for index in 0..<8 { output[index] = keyWrapInitialValue }
  for index in 0..<key.count { output[8 + index] = key[index] }
  var state = InlineArray<16, UInt8>(repeating: 0)
  for step in 0..<6 {
    for block in 1...blocks {
      for index in 0..<8 {
        state[index] = output[index]
        state[8 + index] = output[block * 8 + index]
      }
      cipher.encrypt(&state)
      var counter = UInt64(blocks * step + block)
      var index = 7
      while index >= 0 {
        output[index] = state[index] ^ UInt8(truncatingIfNeeded: counter)
        counter >>= 8
        index -= 1
      }
      for index in 0..<8 { output[block * 8 + index] = state[8 + index] }
    }
  }
  cipher.erase()
  withUnsafeMutableBytes(of: &state) { eraseSecretBytes($0) }
  return true
}

/// RFC 3394 unwrap. `output` is exactly eight bytes shorter than `wrapped`
/// and disjoint from both inputs; an overlap is a write-nothing refusal, not
/// an in-place operation. False, with `output` cleared, when the integrity
/// check fails: the wrapping key is not the one that wrapped these bytes, or
/// the bytes were changed.
func aesKeyUnwrap(
  wrappingKey: UnsafeRawBufferPointer, wrapped: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard wrapped.count >= 24, let wrappedCount = aesKeyWrapByteCount(keyByteCount: wrapped.count - 8),
    wrappedCount == wrapped.count, output.count == wrapped.count - 8,
    outputDisjoint(from: wrappingKey, into: output),
    outputDisjoint(from: wrapped, into: output),
    var cipher = AES256(key: wrappingKey)
  else { return false }
  let blocks = output.count / 8
  var check = InlineArray<8, UInt8>(repeating: 0)
  for index in 0..<8 { check[index] = wrapped[index] }
  for index in 0..<output.count { output[index] = wrapped[8 + index] }
  var state = InlineArray<16, UInt8>(repeating: 0)
  var step = 5
  while step >= 0 {
    var block = blocks
    while block >= 1 {
      var counter = UInt64(blocks * step + block)
      var index = 7
      while index >= 0 {
        state[index] = check[index] ^ UInt8(truncatingIfNeeded: counter)
        counter >>= 8
        index -= 1
      }
      for index in 0..<8 { state[8 + index] = output[(block - 1) * 8 + index] }
      cipher.decrypt(&state)
      for index in 0..<8 {
        check[index] = state[index]
        output[(block - 1) * 8 + index] = state[8 + index]
      }
      block -= 1
    }
    step -= 1
  }
  cipher.erase()
  withUnsafeMutableBytes(of: &state) { eraseSecretBytes($0) }
  var difference: UInt8 = 0
  for index in 0..<8 { difference |= check[index] ^ keyWrapInitialValue }
  if difference != 0 {
    eraseSecretBytes(output)
    return false
  }
  return true
}

/// XOR `bytes` with the AES-256 counter-mode keystream of `key` starting at
/// the 16-byte `initialCounter` block, which is incremented as one 128-bit
/// big-endian counter for each further block (FIPS 197, NIST SP 800-38A).
/// Encryption and decryption are the same operation. The caller guarantees a
/// counter block is never reused under the same key: sealed storage draws a
/// fresh 128-bit random nonce per blob. False for a key that is not 32 bytes
/// or a counter block that is not 16.
func aes256CounterCrypt(
  key: UnsafeRawBufferPointer, initialCounter: UnsafeRawBufferPointer,
  bytes: UnsafeMutableRawBufferPointer
) -> Bool {
  guard key.count == 32, initialCounter.count == 16, var cipher = AES256(key: key)
  else { return false }
  var counter = InlineArray<16, UInt8>(repeating: 0)
  for index in 0..<16 { counter[index] = initialCounter[index] }
  var position = 0
  while position < bytes.count {
    var stream = counter
    cipher.encrypt(&stream)
    var index = 0
    while index < 16, position < bytes.count {
      bytes[position] ^= stream[index]
      position += 1
      index += 1
    }
    withUnsafeMutableBytes(of: &stream) { eraseSecretBytes($0) }
    var carry: UInt16 = 1
    var digit = 15
    while digit >= 0, carry != 0 {
      let sum = UInt16(counter[digit]) + carry
      counter[digit] = UInt8(truncatingIfNeeded: sum)
      carry = sum >> 8
      digit -= 1
    }
  }
  cipher.erase()
  withUnsafeMutableBytes(of: &counter) { eraseSecretBytes($0) }
  return true
}

/// Largest byte count of one kernel XTS data unit. TRFS normally uses one
/// 4,096-byte sector; the larger fixed bound lets a trusted storage
/// composition process a small batch without turning a caller-controlled
/// length into unbounded kernel work.
public let aes256XTSMaximumByteCount = 16 * 1024 * 1024

/// Advance one XTS tweak by the generator of GF(2^128), using the
/// little-endian data-unit-sequence representation TRFS.md fixes.
@inline(__always)
private func aesXTSMultiplyTweak(_ tweak: inout InlineArray<16, UInt8>) {
  var carry: UInt8 = 0
  for index in 0..<16 {
    let nextCarry = tweak[index] >> 7
    tweak[index] = (tweak[index] << 1) | carry
    carry = nextCarry
  }
  tweak[0] ^= 0x87 & (0 &- carry)
}

/// AES-256-XTS over one whole-block data unit (IEEE Std 1619-2019 and
/// TRFS.md's sector transform). `tweakKey` and `dataKey` are the two
/// independent 32-byte halves of one storage pair, in that order; equal
/// halves are refused rather than used as a weakened XTS key. `tweak` is
/// the exact 16-byte data-unit sequence number already encoded by the
/// caller (little-endian for TRFS sectors). Input and output are the same
/// positive whole-block byte count, at most `aes256XTSMaximumByteCount`,
/// and disjoint; ciphertext stealing and empty units are outside this
/// contract because Tarwin storage data units are whole AES blocks.
///
/// The primitive's validation is complete before the first output byte, so
/// a shape refusal writes nothing. Once admitted, transformation of the
/// requested fixed length cannot fail. Expanded schedules and tweak state
/// are erased before return. Encryption and decryption use the same entry
/// point because XTS decrypting otherwise identical storage is not a
/// distinct authority.
func aes256XTSCrypt(
  tweakKey: UnsafeRawBufferPointer, dataKey: UnsafeRawBufferPointer,
  tweak: UnsafeRawBufferPointer, input: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer, decrypt: Bool
) -> Bool {
  guard tweakKey.count == 32, dataKey.count == 32, tweak.count == 16,
    input.count != 0, input.count % 16 == 0,
    input.count <= aes256XTSMaximumByteCount,
    output.count == input.count,
    outputDisjoint(from: tweakKey, into: output),
    outputDisjoint(from: dataKey, into: output),
    outputDisjoint(from: tweak, into: output),
    outputDisjoint(from: input, into: output)
  else { return false }
  var distinct: UInt8 = 0
  for index in 0..<32 { distinct |= tweakKey[index] ^ dataKey[index] }
  guard distinct != 0,
    var tweakCipher = AES256(key: tweakKey),
    var dataCipher = AES256(key: dataKey)
  else { return false }

  var tweakBlock = InlineArray<16, UInt8>(repeating: 0)
  var block = InlineArray<16, UInt8>(repeating: 0)
  for index in 0..<16 { tweakBlock[index] = tweak[index] }
  tweakCipher.encrypt(&tweakBlock)

  var position = 0
  while position < input.count {
    for index in 0..<16 {
      block[index] = input[position + index] ^ tweakBlock[index]
    }
    if decrypt { dataCipher.decrypt(&block) } else { dataCipher.encrypt(&block) }
    for index in 0..<16 {
      output[position + index] = block[index] ^ tweakBlock[index]
    }
    aesXTSMultiplyTweak(&tweakBlock)
    position += 16
  }

  tweakCipher.erase()
  dataCipher.erase()
  withUnsafeMutableBytes(of: &tweakBlock) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &block) { eraseSecretBytes($0) }
  return true
}
