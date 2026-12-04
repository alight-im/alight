// BLAKE3-256 for the probe build identifier (Tarwin §25.3 rule 4). The
// loader and boot packages own their image formats, while a probe's detached
// signature already authenticates the exact canonical ELF bytes; this small
// streaming implementation hashes those bytes without allocation, recursion
// or a second contiguous copy. It follows BLAKE3 1.8.2: 1,024-byte chunks,
// 64-byte blocks, a left-balanced parent tree and ROOT only on the final
// compression of the complete tree.

/// Eight little-endian words of BLAKE3 chaining state.
public struct ProbeBlake3CV: Equatable, Sendable {
  public var w0: UInt32
  public var w1: UInt32
  public var w2: UInt32
  public var w3: UInt32
  public var w4: UInt32
  public var w5: UInt32
  public var w6: UInt32
  public var w7: UInt32

  public init(
    w0: UInt32, w1: UInt32, w2: UInt32, w3: UInt32,
    w4: UInt32, w5: UInt32, w6: UInt32, w7: UInt32
  ) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
    self.w4 = w4
    self.w5 = w5
    self.w6 = w6
    self.w7 = w7
  }
}

struct ProbeBlake3Block {
  var low: ProbeBlake3CV
  var high: ProbeBlake3CV
}

/// Caller-owned right-to-left chaining-value frontier. Fifty-four entries
/// cover every input length representable in a UInt64 byte count.
public struct ProbeBlake3Scratch: Sendable {
  var nodes = InlineArray<54, ProbeBlake3CV>(
    repeating: ProbeBlake3CV(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
  var count = 0

  public init() {}
}

/// The 256-bit probe build identifier in the same little-endian word order
/// used by Tarwin's revocation lists.
public struct ProbeBuildIdentifier: Equatable, Sendable {
  public let w0: UInt64
  public let w1: UInt64
  public let w2: UInt64
  public let w3: UInt64

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }

  /// Byte `index` of the canonical 32-byte digest encoding.
  public func byte(_ index: UInt64) -> UInt8 {
    guard index < 32 else { return 0 }
    let word = index < 8 ? w0 : index < 16 ? w1 : index < 24 ? w2 : w3
    return UInt8((word >> ((index & 7) * 8)) & 255)
  }
}

@inline(__always)
func probeBlake3InitialCV() -> ProbeBlake3CV {
  ProbeBlake3CV(
    w0: 0x6a09e667, w1: 0xbb67ae85, w2: 0x3c6ef372, w3: 0xa54ff53a,
    w4: 0x510e527f, w5: 0x9b05688c, w6: 0x1f83d9ab, w7: 0x5be0cd19)
}

private struct ProbeBlake3Mix {
  let a: UInt32
  let b: UInt32
  let c: UInt32
  let d: UInt32
}

@inline(__always)
private func probeBlake3Rotate(_ word: UInt32, _ bits: UInt32) -> UInt32 {
  (word >> bits) | (word << (32 - bits))
}

@inline(__always)
private func probeBlake3Mix(
  _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32,
  _ x: UInt32, _ y: UInt32
) -> ProbeBlake3Mix {
  let a1 = a &+ b &+ x
  let d1 = probeBlake3Rotate(d ^ a1, 16)
  let c1 = c &+ d1
  let b1 = probeBlake3Rotate(b ^ c1, 12)
  let a2 = a1 &+ b1 &+ y
  let d2 = probeBlake3Rotate(d1 ^ a2, 8)
  let c2 = c1 &+ d2
  return ProbeBlake3Mix(a: a2, b: probeBlake3Rotate(b1 ^ c2, 7), c: c2, d: d2)
}

private func probeBlake3Round(
  _ state: ProbeBlake3Block, _ message: ProbeBlake3Block
) -> ProbeBlake3Block {
  let c0 = probeBlake3Mix(
    state.low.w0, state.low.w4, state.high.w0, state.high.w4,
    message.low.w0, message.low.w1)
  let c1 = probeBlake3Mix(
    state.low.w1, state.low.w5, state.high.w1, state.high.w5,
    message.low.w2, message.low.w3)
  let c2 = probeBlake3Mix(
    state.low.w2, state.low.w6, state.high.w2, state.high.w6,
    message.low.w4, message.low.w5)
  let c3 = probeBlake3Mix(
    state.low.w3, state.low.w7, state.high.w3, state.high.w7,
    message.low.w6, message.low.w7)
  let d0 = probeBlake3Mix(c0.a, c1.b, c2.c, c3.d, message.high.w0, message.high.w1)
  let d1 = probeBlake3Mix(c1.a, c2.b, c3.c, c0.d, message.high.w2, message.high.w3)
  let d2 = probeBlake3Mix(c2.a, c3.b, c0.c, c1.d, message.high.w4, message.high.w5)
  let d3 = probeBlake3Mix(c3.a, c0.b, c1.c, c2.d, message.high.w6, message.high.w7)
  return ProbeBlake3Block(
    low: ProbeBlake3CV(
      w0: d0.a, w1: d1.a, w2: d2.a, w3: d3.a,
      w4: d3.b, w5: d0.b, w6: d1.b, w7: d2.b),
    high: ProbeBlake3CV(
      w0: d2.c, w1: d3.c, w2: d0.c, w3: d1.c,
      w4: d1.d, w5: d2.d, w6: d3.d, w7: d0.d))
}

private func probeBlake3Permute(_ message: ProbeBlake3Block) -> ProbeBlake3Block {
  ProbeBlake3Block(
    low: ProbeBlake3CV(
      w0: message.low.w2, w1: message.low.w6,
      w2: message.low.w3, w3: message.high.w2,
      w4: message.low.w7, w5: message.low.w0,
      w6: message.low.w4, w7: message.high.w5),
    high: ProbeBlake3CV(
      w0: message.low.w1, w1: message.high.w3,
      w2: message.high.w4, w3: message.low.w5,
      w4: message.high.w1, w5: message.high.w6,
      w6: message.high.w7, w7: message.high.w0))
}

@inline(__always)
private func probeBlake3Compress(
  _ cv: ProbeBlake3CV, _ message: ProbeBlake3Block,
  _ counter: UInt64, _ length: UInt32, _ flags: UInt32
) -> ProbeBlake3CV {
  let iv = probeBlake3InitialCV()
  var state = ProbeBlake3Block(
    low: cv,
    high: ProbeBlake3CV(
      w0: iv.w0, w1: iv.w1, w2: iv.w2, w3: iv.w3,
      w4: UInt32(truncatingIfNeeded: counter),
      w5: UInt32(truncatingIfNeeded: counter >> 32),
      w6: length, w7: flags))
  var schedule = message
  for round in 0..<7 {
    state = probeBlake3Round(state, schedule)
    if round != 6 { schedule = probeBlake3Permute(schedule) }
  }
  return ProbeBlake3CV(
    w0: state.low.w0 ^ state.high.w0,
    w1: state.low.w1 ^ state.high.w1,
    w2: state.low.w2 ^ state.high.w2,
    w3: state.low.w3 ^ state.high.w3,
    w4: state.low.w4 ^ state.high.w4,
    w5: state.low.w5 ^ state.high.w5,
    w6: state.low.w6 ^ state.high.w6,
    w7: state.low.w7 ^ state.high.w7)
}

@inline(__always)
private func probeBlake3Parent(
  _ left: ProbeBlake3CV, _ right: ProbeBlake3CV, root: Bool
) -> ProbeBlake3CV {
  probeBlake3Compress(
    probeBlake3InitialCV(), ProbeBlake3Block(low: left, high: right),
    0, 64, root ? 4 | 8 : 4)
}

private func probeBlake3ChunkCV(
  offset: UInt64, length: UInt64, chunk: UInt64, root: Bool,
  byte: (UInt64) -> UInt8
) -> ProbeBlake3CV? {
  guard length <= 1024 else { return nil }
  var cv = probeBlake3InitialCV()
  var consumed: UInt64 = 0
  var first = true
  repeat {
    let blockLength = min(UInt64(64), length - consumed)
    var words = InlineArray<16, UInt32>(repeating: 0)
    var byteIndex: UInt64 = 0
    while byteIndex < blockLength {
      words[Int(byteIndex / 4)] |= UInt32(byte(offset + consumed + byteIndex))
        << UInt32((byteIndex & 3) * 8)
      byteIndex += 1
    }
    let message = ProbeBlake3Block(
      low: ProbeBlake3CV(
        w0: words[0], w1: words[1], w2: words[2], w3: words[3],
        w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
      high: ProbeBlake3CV(
        w0: words[8], w1: words[9], w2: words[10], w3: words[11],
        w4: words[12], w5: words[13], w6: words[14], w7: words[15]))
    consumed += blockLength
    var flags: UInt32 = 0
    if first { flags |= 1 }
    if consumed == length { flags |= 2 }
    if root && consumed == length { flags |= 8 }
    cv = probeBlake3Compress(cv, message, chunk, UInt32(blockLength), flags)
    first = false
  } while consumed < length
  return cv
}

private func probeBlake3Push(
  _ scratch: inout ProbeBlake3Scratch, cv input: ProbeBlake3CV, chunk index: UInt64
) -> Bool {
  var cv = input
  var shifted = index + 1
  while shifted & 1 == 0 {
    guard scratch.count > 0 else { return false }
    scratch.count -= 1
    cv = probeBlake3Parent(scratch.nodes[scratch.count], cv, root: false)
    shifted >>= 1
  }
  guard scratch.count < 54 else { return false }
  scratch.nodes[scratch.count] = cv
  scratch.count += 1
  return true
}

/// BLAKE3-256 of `length` bytes exposed by `byte`. The indexed extent is a
/// logical extent: callers prove their own bounds before exposing the reader.
/// Nil is reserved for arithmetic that cannot represent the input; hashing
/// itself never fails for a UInt64 length.
public func probeBlake3(
  length: UInt64, byte: (UInt64) -> UInt8, scratch: inout ProbeBlake3Scratch
) -> ProbeBuildIdentifier? {
  let chunks = length == 0 ? UInt64(1) : (length - 1) / 1024 + 1
  scratch.count = 0
  if chunks > 1 {
    var chunk: UInt64 = 0
    while chunk + 1 < chunks {
      guard let cv = probeBlake3ChunkCV(
        offset: chunk * 1024, length: 1024, chunk: chunk, root: false, byte: byte),
        probeBlake3Push(&scratch, cv: cv, chunk: chunk)
      else {
        scratch.count = 0
        return nil
      }
      chunk += 1
    }
  }

  let last = chunks - 1
  let lastLength = length - last * 1024
  guard var cv = probeBlake3ChunkCV(
    offset: last * 1024, length: lastLength, chunk: last, root: chunks == 1, byte: byte)
  else {
    scratch.count = 0
    return nil
  }
  while scratch.count > 0 {
    scratch.count -= 1
    cv = probeBlake3Parent(scratch.nodes[scratch.count], cv, root: scratch.count == 0)
  }
  return ProbeBuildIdentifier(
    w0: UInt64(cv.w0) | UInt64(cv.w1) << 32,
    w1: UInt64(cv.w2) | UInt64(cv.w3) << 32,
    w2: UInt64(cv.w4) | UInt64(cv.w5) << 32,
    w3: UInt64(cv.w6) | UInt64(cv.w7) << 32)
}

/// BLAKE3-256 of one immutable contiguous input. This is the form probe
/// verification uses after the kernel has copied the attach image into pinned
/// memory.
public func probeBlake3(
  _ bytes: UnsafeRawBufferPointer, scratch: inout ProbeBlake3Scratch
) -> ProbeBuildIdentifier? {
  probeBlake3(length: UInt64(bytes.count), byte: { unsafe bytes[Int($0)] }, scratch: &scratch)
}
