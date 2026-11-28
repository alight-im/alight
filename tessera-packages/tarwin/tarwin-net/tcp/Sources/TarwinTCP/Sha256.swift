/// SHA-256 (FIPS 180-4) and HMAC-SHA256 (RFC 2104), implemented inside the
/// transport package because the kernel crypto service is not part of the
/// TCP machinery's dependency surface: MPTCP key derivation (RFC 8684) and
/// SYN-cookie integrity are transport-local and must not wait on another
/// subsystem. The implementation is one-shot and incremental, constant-time
/// in its data path, and validates against the FIPS/RFC worked examples in
/// the test suite.
public struct TcpSha256: Equatable, Sendable {
  public static let digestLength = 32
  public static let blockLength = 64

  private var state: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
  private var buffered: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  private var bufferedBytes = 0
  private var totalBytes: UInt64 = 0

  public init() {
    state = (0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
             0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19)
    buffered = (0, 0, 0, 0, 0, 0, 0, 0)
  }

  public static func == (left: TcpSha256, right: TcpSha256) -> Bool {
    left.state.0 == right.state.0 && left.state.1 == right.state.1
      && left.state.2 == right.state.2 && left.state.3 == right.state.3
      && left.state.4 == right.state.4 && left.state.5 == right.state.5
      && left.state.6 == right.state.6 && left.state.7 == right.state.7
      && left.buffered.0 == right.buffered.0 && left.buffered.1 == right.buffered.1
      && left.buffered.2 == right.buffered.2 && left.buffered.3 == right.buffered.3
      && left.buffered.4 == right.buffered.4 && left.buffered.5 == right.buffered.5
      && left.buffered.6 == right.buffered.6 && left.buffered.7 == right.buffered.7
      && left.bufferedBytes == right.bufferedBytes && left.totalBytes == right.totalBytes
  }

  private static let roundConstants: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ]

  @inline(__always)
  private static func rotateRight(_ value: UInt32, _ bits: UInt32) -> UInt32 {
    (value >> bits) | (value << (32 - bits))
  }

  private mutating func processBlock(_ words: [UInt32]) {
    var w = [UInt32](repeating: 0, count: 64)
    for index in 0..<16 { w[index] = words[index] }
    for index in 16..<64 {
      let s0 = Self.rotateRight(w[index - 15], 7) ^ Self.rotateRight(w[index - 15], 18) ^ (w[index - 15] >> 3)
      let s1 = Self.rotateRight(w[index - 2], 17) ^ Self.rotateRight(w[index - 2], 19) ^ (w[index - 2] >> 10)
      w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
    }
    var a = state.0, b = state.1, c = state.2, d = state.3
    var e = state.4, f = state.5, g = state.6, h = state.7
    for index in 0..<64 {
      let s1 = Self.rotateRight(e, 6) ^ Self.rotateRight(e, 11) ^ Self.rotateRight(e, 25)
      let choose = (e & f) ^ (~e & g)
      let t1 = h &+ s1 &+ choose &+ Self.roundConstants[index] &+ w[index]
      let s0 = Self.rotateRight(a, 2) ^ Self.rotateRight(a, 13) ^ Self.rotateRight(a, 22)
      let majority = (a & b) ^ (a & c) ^ (b & c)
      let t2 = s0 &+ majority
      h = g; g = f; f = e; e = d &+ t1
      d = c; c = b; b = a; a = t1 &+ t2
    }
    state.0 &+= a; state.1 &+= b; state.2 &+= c; state.3 &+= d
    state.4 &+= e; state.5 &+= f; state.6 &+= g; state.7 &+= h
  }

  private func bufferedByte(_ index: Int) -> UInt8 {
    let word: UInt64
    switch index / 8 {
    case 0: word = buffered.0
    case 1: word = buffered.1
    case 2: word = buffered.2
    case 3: word = buffered.3
    case 4: word = buffered.4
    case 5: word = buffered.5
    case 6: word = buffered.6
    default: word = buffered.7
    }
    return UInt8((word >> UInt64(56 - 8 * (index % 8))) & 0xff)
  }

  private mutating func setBufferedByte(_ index: Int, _ value: UInt8) {
    let shift = UInt64(56 - 8 * (index % 8))
    let mask: UInt64 = ~(0xff << shift)
    let bits = (UInt64(value) << shift)
    switch index / 8 {
    case 0: buffered.0 = (buffered.0 & mask) | bits
    case 1: buffered.1 = (buffered.1 & mask) | bits
    case 2: buffered.2 = (buffered.2 & mask) | bits
    case 3: buffered.3 = (buffered.3 & mask) | bits
    case 4: buffered.4 = (buffered.4 & mask) | bits
    case 5: buffered.5 = (buffered.5 & mask) | bits
    case 6: buffered.6 = (buffered.6 & mask) | bits
    default: buffered.7 = (buffered.7 & mask) | bits
    }
  }

  private mutating func flushBlock() {
    var words = [UInt32](repeating: 0, count: 16)
    for wordIndex in 0..<16 {
      var value: UInt32 = 0
      for byteIndex in 0..<4 {
        value = value << 8 | UInt32(bufferedByte(wordIndex * 4 + byteIndex))
      }
      words[wordIndex] = value
    }
    processBlock(words)
    buffered = (0, 0, 0, 0, 0, 0, 0, 0)
    bufferedBytes = 0
  }

  public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard let base = bytes.baseAddress else { return }
    totalBytes &+= UInt64(bytes.count)
    var index = 0
    while index < bytes.count {
      let take = min(Self.blockLength - bufferedBytes, bytes.count - index)
      for offset in 0..<take {
        setBufferedByte(bufferedBytes + offset, base[index + offset])
      }
      bufferedBytes += take
      index += take
      if bufferedBytes == Self.blockLength { flushBlock() }
    }
  }

  /// The digest of everything appended so far. Non-destructive: appending
  /// may continue afterwards, which the MPTCP chained-HMAC derivation uses.
  public func digest() -> [UInt8] {
    var copy = self
    let bitLength = copy.totalBytes &* 8
    var padding = [UInt8](repeating: 0, count: Self.blockLength)
    padding[0] = 0x80
    padding.withUnsafeBufferPointer { raw in
      let count = copy.bufferedBytes < 56 ? 56 - copy.bufferedBytes : 120 - copy.bufferedBytes
      copy.append(UnsafeBufferPointer(start: raw.baseAddress!, count: count))
    }
    // append() updates totalBytes; the length field must be the message
    // length without padding, captured before the padding was fed.
    copy.totalBytes = 0
    var lengthBytes = [UInt8](repeating: 0, count: 8)
    for index in 0..<8 {
      lengthBytes[index] = UInt8((bitLength >> UInt64(56 - 8 * index)) & 0xff)
    }
    lengthBytes.withUnsafeBufferPointer { copy.append(UnsafeBufferPointer(start: $0.baseAddress!, count: 8)) }
    var output = [UInt8](repeating: 0, count: Self.digestLength)
    let finalState = copy.state
    let words = [finalState.0, finalState.1, finalState.2, finalState.3,
                 finalState.4, finalState.5, finalState.6, finalState.7]
    for wordIndex in 0..<8 {
      for byteIndex in 0..<4 {
        output[wordIndex * 4 + byteIndex] = UInt8((words[wordIndex] >> UInt32(24 - 8 * byteIndex)) & 0xff)
      }
    }
    return output
  }

  /// One-shot convenience.
  public static func hash(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt8] {
    var context = TcpSha256()
    context.append(bytes)
    return context.digest()
  }

  public static func hash(_ bytes: [UInt8]) -> [UInt8] {
    bytes.withUnsafeBufferPointer { hash($0) }
  }
}

/// HMAC-SHA256 (RFC 2104). Keys longer than the block are pre-hashed as the
/// standard requires; shorter keys are zero-padded to the block.
public struct TcpHmacSha256: Sendable {
  private var inner: TcpSha256
  private var outerKeyBlock: [UInt8]

  public init(key: UnsafeBufferPointer<UInt8>) {
    var copied = [UInt8](repeating: 0, count: key.count)
    if let base = key.baseAddress {
      for index in 0..<key.count { copied[index] = base[index] }
    }
    self.init(key: copied)
  }

  public init(key: [UInt8]) {
    var block = [UInt8](repeating: 0, count: TcpSha256.blockLength)
    if key.count > TcpSha256.blockLength {
      let hashed = TcpSha256.hash(key)
      for index in 0..<hashed.count { block[index] = hashed[index] }
    } else {
      for index in 0..<key.count { block[index] = key[index] }
    }
    var innerPad = [UInt8](repeating: 0x36, count: TcpSha256.blockLength)
    var outerPad = [UInt8](repeating: 0x5c, count: TcpSha256.blockLength)
    for index in 0..<TcpSha256.blockLength {
      innerPad[index] ^= block[index]
      outerPad[index] ^= block[index]
    }
    inner = TcpSha256()
    outerKeyBlock = outerPad
    innerPad.withUnsafeBufferPointer { inner.append($0) }
  }

  public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
    inner.append(bytes)
  }

  public func digest() -> [UInt8] {
    let innerDigest = inner.digest()
    var outer = TcpSha256()
    outerKeyBlock.withUnsafeBufferPointer { outer.append($0) }
    innerDigest.withUnsafeBufferPointer { outer.append($0) }
    return outer.digest()
  }

  /// One-shot convenience.
  public static func authenticate(key: [UInt8], message: [UInt8]) -> [UInt8] {
    var context = TcpHmacSha256(key: key)
    message.withUnsafeBufferPointer { context.append($0) }
    return context.digest()
  }
}
