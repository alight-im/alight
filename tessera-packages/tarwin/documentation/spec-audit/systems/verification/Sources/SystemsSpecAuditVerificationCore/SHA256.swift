/// Dependency-free SHA-256 implementation for source-span provenance digests.
///
/// The verifier is host tooling, but keeping the digest primitive portable
/// avoids binding documentation validation to one platform crypto module.
enum SHA256 {
  private static let initialState: [UInt32] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]

  private static let roundConstants: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
    0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
    0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
    0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
    0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
    0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ]

  static func hexDigest(bytes: [UInt8]) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var encoded: [UInt8] = []
    encoded.reserveCapacity(64)
    for byte in hash(bytes: bytes) {
      encoded.append(digits[Int(byte >> 4)])
      encoded.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: encoded, as: UTF8.self)
  }

  static func hash(bytes input: [UInt8]) -> [UInt8] {
    var message = input
    message.reserveCapacity(input.count + 72)
    let bitLength = UInt64(input.count) &* 8
    message.append(0x80)
    while message.count % 64 != 56 {
      message.append(0)
    }
    for shift in stride(from: 56, through: 0, by: -8) {
      message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
    }

    var state = initialState
    var schedule = [UInt32](repeating: 0, count: 64)
    var blockOffset = 0
    while blockOffset < message.count {
      compress(message: message, blockOffset: blockOffset, schedule: &schedule, state: &state)
      blockOffset += 64
    }

    var digest: [UInt8] = []
    digest.reserveCapacity(32)
    for word in state {
      digest.append(UInt8((word >> 24) & 0xff))
      digest.append(UInt8((word >> 16) & 0xff))
      digest.append(UInt8((word >> 8) & 0xff))
      digest.append(UInt8(word & 0xff))
    }
    return digest
  }

  /// Compress one padded block. The fixed-size loop uses buffer pointers
  /// because the verifier is normally debug-built, where repeated checked
  /// array subscripts dominated documentation-scale digest calculation.
  private static func compress(
    message: [UInt8],
    blockOffset: Int,
    schedule: inout [UInt32],
    state: inout [UInt32]
  ) {
    message.withUnsafeBufferPointer { messageBuffer in
      schedule.withUnsafeMutableBufferPointer { scheduleBuffer in
        state.withUnsafeMutableBufferPointer { stateBuffer in
          guard let messageBytes = messageBuffer.baseAddress,
                let scheduleWords = scheduleBuffer.baseAddress,
                let stateWords = stateBuffer.baseAddress else { return }
          let blockBytes = messageBytes.advanced(by: blockOffset)

          for index in 0..<16 {
            let base = index * 4
            scheduleWords[index] =
              (UInt32(blockBytes[base]) << 24)
              | (UInt32(blockBytes[base + 1]) << 16)
              | (UInt32(blockBytes[base + 2]) << 8)
              | UInt32(blockBytes[base + 3])
          }
          for index in 16..<64 {
            let s0 = smallSigma0(scheduleWords[index - 15])
            let s1 = smallSigma1(scheduleWords[index - 2])
            scheduleWords[index] = scheduleWords[index - 16] &+ s0 &+ scheduleWords[index - 7] &+ s1
          }

          var a = stateWords[0]
          var b = stateWords[1]
          var c = stateWords[2]
          var d = stateWords[3]
          var e = stateWords[4]
          var f = stateWords[5]
          var g = stateWords[6]
          var h = stateWords[7]

          for index in 0..<64 {
            let bigS1 = bigSigma1(e)
            let choose = (e & f) ^ ((~e) & g)
            let temporary1 = h &+ bigS1 &+ choose &+ roundConstants[index] &+ scheduleWords[index]
            let bigS0 = bigSigma0(a)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let temporary2 = bigS0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ temporary1
            d = c
            c = b
            b = a
            a = temporary1 &+ temporary2
          }

          stateWords[0] = stateWords[0] &+ a
          stateWords[1] = stateWords[1] &+ b
          stateWords[2] = stateWords[2] &+ c
          stateWords[3] = stateWords[3] &+ d
          stateWords[4] = stateWords[4] &+ e
          stateWords[5] = stateWords[5] &+ f
          stateWords[6] = stateWords[6] &+ g
          stateWords[7] = stateWords[7] &+ h
        }
      }
    }
  }

  @inline(__always)
  private static func rotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value >> count) | (value << (32 - count))
  }

  @inline(__always)
  private static func bigSigma0(_ value: UInt32) -> UInt32 {
    rotateRight(value, 2) ^ rotateRight(value, 13) ^ rotateRight(value, 22)
  }

  @inline(__always)
  private static func bigSigma1(_ value: UInt32) -> UInt32 {
    rotateRight(value, 6) ^ rotateRight(value, 11) ^ rotateRight(value, 25)
  }

  @inline(__always)
  private static func smallSigma0(_ value: UInt32) -> UInt32 {
    rotateRight(value, 7) ^ rotateRight(value, 18) ^ (value >> 3)
  }

  @inline(__always)
  private static func smallSigma1(_ value: UInt32) -> UInt32 {
    rotateRight(value, 17) ^ rotateRight(value, 19) ^ (value >> 10)
  }
}
