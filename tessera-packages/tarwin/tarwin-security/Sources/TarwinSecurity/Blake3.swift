// BLAKE3 for kernel code-image verification (Tarwin.md sections 7.1 and
// 25.3): the build identifier is a BLAKE3-256 tree hash whose structure lets
// the kernel verify each paged-in chunk against the identifier with the
// chaining values the loader keeps. Non-allocating fixed storage throughout:
// no heap traffic, no recursion and no input-sized copies, so the same source
// compiles into the allocation-free kernel security module and runs on the
// hosted machine. This file holds the compression function, chunk chaining
// values, subtree roots and the streaming whole-image digest; the page-proof
// format and its exact verifier live in Blake3PageProof.swift.

/// Eight little-endian words of BLAKE3 chaining state.
public struct Blake3CV: Equatable, Sendable {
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

/// Sixteen little-endian message words: one 64-byte compression block.
struct Blake3Block {
  var low: Blake3CV
  var high: Blake3CV
}

func blake3InitialCV() -> Blake3CV {
  Blake3CV(
    w0: 0x6a09_e667, w1: 0xbb67_ae85, w2: 0x3c6e_f372, w3: 0xa54f_f53a,
    w4: 0x510e_527f, w5: 0x9b05_688c, w6: 0x1f83_d9ab, w7: 0x5be0_cd19)
}

// BLAKE3 chunk and output constants of the public specification.
let blake3ChunkLength: UInt64 = 1024
let blake3BlockLength: UInt64 = 64
private let chunkStartFlag: UInt32 = 1
private let chunkEndFlag: UInt32 = 2
private let parentFlag: UInt32 = 4
private let rootFlag: UInt32 = 8

@inline(__always)
private func blake3Rotate(_ word: UInt32, _ bits: UInt32) -> UInt32 {
  (word >> bits) | (word << (32 - bits))
}

private struct Blake3Mix {
  let a: UInt32
  let b: UInt32
  let c: UInt32
  let d: UInt32
}

@inline(__always)
private func blake3Mix(
  _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32,
  _ x: UInt32, _ y: UInt32
) -> Blake3Mix {
  let a1 = a &+ b &+ x
  let d1 = blake3Rotate(d ^ a1, 16)
  let c1 = c &+ d1
  let b1 = blake3Rotate(b ^ c1, 12)
  let a2 = a1 &+ b1 &+ y
  let d2 = blake3Rotate(d1 ^ a2, 8)
  let c2 = c1 &+ d2
  return Blake3Mix(a: a2, b: blake3Rotate(b1 ^ c2, 7), c: c2, d: d2)
}

private func blake3Round(
  _ state: Blake3Block, _ message: Blake3Block
) -> Blake3Block {
  let c0 = blake3Mix(
    state.low.w0, state.low.w4, state.high.w0, state.high.w4,
    message.low.w0, message.low.w1)
  let c1 = blake3Mix(
    state.low.w1, state.low.w5, state.high.w1, state.high.w5,
    message.low.w2, message.low.w3)
  let c2 = blake3Mix(
    state.low.w2, state.low.w6, state.high.w2, state.high.w6,
    message.low.w4, message.low.w5)
  let c3 = blake3Mix(
    state.low.w3, state.low.w7, state.high.w3, state.high.w7,
    message.low.w6, message.low.w7)
  let d0 = blake3Mix(c0.a, c1.b, c2.c, c3.d, message.high.w0, message.high.w1)
  let d1 = blake3Mix(c1.a, c2.b, c3.c, c0.d, message.high.w2, message.high.w3)
  let d2 = blake3Mix(c2.a, c3.b, c0.c, c1.d, message.high.w4, message.high.w5)
  let d3 = blake3Mix(c3.a, c0.b, c1.c, c2.d, message.high.w6, message.high.w7)
  return Blake3Block(
    low: Blake3CV(
      w0: d0.a, w1: d1.a, w2: d2.a, w3: d3.a,
      w4: d3.b, w5: d0.b, w6: d1.b, w7: d2.b),
    high: Blake3CV(
      w0: d2.c, w1: d3.c, w2: d0.c, w3: d1.c,
      w4: d1.d, w5: d2.d, w6: d3.d, w7: d0.d))
}

private func blake3Permute(_ message: Blake3Block) -> Blake3Block {
  Blake3Block(
    low: Blake3CV(
      w0: message.low.w2, w1: message.low.w6,
      w2: message.low.w3, w3: message.high.w2,
      w4: message.low.w7, w5: message.low.w0,
      w6: message.low.w4, w7: message.high.w5),
    high: Blake3CV(
      w0: message.low.w1, w1: message.high.w3,
      w2: message.high.w4, w3: message.low.w5,
      w4: message.high.w1, w5: message.high.w6,
      w6: message.high.w7, w7: message.high.w0))
}

/// One BLAKE3 compression. The first eight result words are both the
/// chaining value and, when `flags` carries ROOT, the first 32 bytes of the
/// root output block.
func blake3Compress(
  _ cv: Blake3CV, _ message: Blake3Block,
  _ counter: UInt64, _ length: UInt32, _ flags: UInt32
) -> Blake3CV {
  let iv = blake3InitialCV()
  var state = Blake3Block(
    low: cv,
    high: Blake3CV(
      w0: iv.w0, w1: iv.w1, w2: iv.w2, w3: iv.w3,
      w4: UInt32(truncatingIfNeeded: counter),
      w5: UInt32(truncatingIfNeeded: counter >> 32),
      w6: length, w7: flags))
  var schedule = message
  for round in 0..<7 {
    state = blake3Round(state, schedule)
    if round != 6 { schedule = blake3Permute(schedule) }
  }
  return Blake3CV(
    w0: state.low.w0 ^ state.high.w0,
    w1: state.low.w1 ^ state.high.w1,
    w2: state.low.w2 ^ state.high.w2,
    w3: state.low.w3 ^ state.high.w3,
    w4: state.low.w4 ^ state.high.w4,
    w5: state.low.w5 ^ state.high.w5,
    w6: state.low.w6 ^ state.high.w6,
    w7: state.low.w7 ^ state.high.w7)
}

func blake3Serialize(_ cv: Blake3CV) -> InlineArray<32, UInt8> {
  var digest = InlineArray<32, UInt8>(repeating: 0)
  // Fixed scalar fields only: an array literal here would be heap traffic in
  // the kernel profile.
  serializeWord(cv.w0, into: &digest, at: 0)
  serializeWord(cv.w1, into: &digest, at: 1)
  serializeWord(cv.w2, into: &digest, at: 2)
  serializeWord(cv.w3, into: &digest, at: 3)
  serializeWord(cv.w4, into: &digest, at: 4)
  serializeWord(cv.w5, into: &digest, at: 5)
  serializeWord(cv.w6, into: &digest, at: 6)
  serializeWord(cv.w7, into: &digest, at: 7)
  return digest
}

@inline(__always)
private func serializeWord(
  _ word: UInt32, into digest: inout InlineArray<32, UInt8>, at index: Int
) {
  for byteIndex in 0..<4 {
    digest[index * 4 + byteIndex] = UInt8(
      truncatingIfNeeded: word >> UInt32(byteIndex * 8))
  }
}

/// Constant-time equality of two 32-byte digests. Verification outcomes are
/// exact either way; the fixed-time compare keeps a partial-match oracle out
/// of every caller, including ones that later reuse this on secret-derived
/// identifiers.
func blake3DigestEqual(
  _ first: InlineArray<32, UInt8>, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard second.count == 32 else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 {
    difference |= first[index] ^ second[index]
  }
  return difference == 0
}

/// One parent compression over two child chaining values. Never a root node
/// unless `root` is set: callers computing subtree chaining values for a
/// proof must keep the root flag off even for the subtree's top node, because
/// only the one tree root of the whole image carries it.
func blake3Parent(_ left: Blake3CV, _ right: Blake3CV, root: Bool) -> Blake3CV {
  blake3Compress(
    blake3InitialCV(), Blake3Block(low: left, high: right),
    0, 64, root ? parentFlag | rootFlag : parentFlag)
}

/// The chaining value of one chunk of at most 1024 bytes read through
/// `byteAt`. `chunk` is the chunk's index in the whole image, which the
/// compression counter commits to; `root` is true only when this chunk is the
/// entire input. Returns nil for a length over the chunk bound.
func blake3ChunkCV(
  length: UInt64, chunk: UInt64, root: Bool,
  byteAt: (UInt64) -> UInt8
) -> Blake3CV? {
  guard length <= blake3ChunkLength else { return nil }
  var cv = blake3InitialCV()
  var consumed: UInt64 = 0
  var first = true
  repeat {
    let blockLength = min(blake3BlockLength, length - consumed)
    var words = InlineArray<16, UInt32>(repeating: 0)
    for byteIndex in 0..<Int(blockLength) {
      let byte = UInt32(byteAt(consumed + UInt64(byteIndex)))
      words[byteIndex / 4] |= byte << UInt32((byteIndex & 3) * 8)
    }
    let message = Blake3Block(
      low: Blake3CV(
        w0: words[0], w1: words[1], w2: words[2], w3: words[3],
        w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
      high: Blake3CV(
        w0: words[8], w1: words[9], w2: words[10], w3: words[11],
        w4: words[12], w5: words[13], w6: words[14], w7: words[15]))
    consumed += blockLength
    var flags: UInt32 = 0
    if first { flags |= chunkStartFlag }
    if consumed == length { flags |= chunkEndFlag }
    if root && consumed == length { flags |= rootFlag }
    cv = blake3Compress(cv, message, chunk, UInt32(blockLength), flags)
    first = false
  } while consumed < length
  return cv
}

/// Caller-owned right-to-left chaining-value frontier. Its 54 entries cover
/// every input representable in a UInt64 byte count.
public struct Blake3Frontier {
  var nodes = InlineArray<54, Blake3CV>(
    repeating: Blake3CV(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
  var count = 0

  public init() {}
}

/// Push a non-final chunk chaining value into the right-to-left frontier.
/// `completed` is the number of chunks completed before this one anywhere in
/// the tree being accumulated, so the caller chooses subtree-local or
/// whole-image counting to match the shape it is hashing.
func blake3FrontierPush(
  _ frontier: inout Blake3Frontier, cv input: Blake3CV, completed: UInt64
) -> Bool {
  var cv = input
  var shifted = completed + 1
  while shifted & 1 == 0 {
    guard frontier.count > 0 else { return false }
    frontier.count -= 1
    cv = blake3Parent(frontier.nodes[frontier.count], cv, root: false)
    shifted >>= 1
  }
  guard frontier.count < 54 else { return false }
  frontier.nodes[frontier.count] = cv
  frontier.count += 1
  return true
}

/// The root chaining value, as a non-root interior node, of the subtree
/// covering `chunkCount` consecutive chunks starting at global chunk index
/// `firstChunk`, reading image bytes through `byteAt` (indexed absolutely,
/// in bytes, from the start of the image). `imageLength` bounds the final
/// chunk of the whole image. This is the proof-generation primitive: the
/// sibling of every node on a verified chunk's path is the root of such a
/// subtree, and a subtree's shape depends only on its chunk count, never on
/// where it sits in the image. Returns nil when the range leaves the image
/// or the image shape is malformed.
func blake3SubtreeCV(
  firstChunk: UInt64, chunkCount: UInt64, imageLength: UInt64,
  byteAt: (UInt64) -> UInt8
) -> Blake3CV? {
  guard chunkCount != 0 else { return nil }
  let totalChunks = imageLength == 0 ? UInt64(1) : (imageLength - 1) / blake3ChunkLength + 1
  guard firstChunk <= totalChunks, chunkCount <= totalChunks - firstChunk else {
    return nil
  }
  if chunkCount == 1 {
    let length = chunkLengthAt(firstChunk, imageLength: imageLength)
    return blake3ChunkCV(
      length: length, chunk: firstChunk, root: false,
      byteAt: { byteAt(firstChunk * blake3ChunkLength + $0) })
  }
  var frontier = Blake3Frontier()
  for local in 0..<(chunkCount - 1) {
    let global = firstChunk + local
    guard
      let cv = blake3ChunkCV(
        length: blake3ChunkLength, chunk: global, root: false,
        byteAt: { byteAt(global * blake3ChunkLength + $0) }),
      blake3FrontierPush(&frontier, cv: cv, completed: local)
    else { return nil }
  }
  let lastGlobal = firstChunk + chunkCount - 1
  let lastLength = chunkLengthAt(lastGlobal, imageLength: imageLength)
  guard
    var cv = blake3ChunkCV(
      length: lastLength, chunk: lastGlobal, root: false,
      byteAt: { byteAt(lastGlobal * blake3ChunkLength + $0) })
  else { return nil }
  while frontier.count > 0 {
    frontier.count -= 1
    cv = blake3Parent(frontier.nodes[frontier.count], cv, root: false)
  }
  return cv
}

/// The byte length of chunk `index` in an image of `imageLength` bytes.
/// Every chunk but the last covers exactly 1024 bytes; the last covers the
/// remainder, which is zero only for the empty image's single chunk.
func chunkLengthAt(_ index: UInt64, imageLength: UInt64) -> UInt64 {
  let totalChunks = imageLength == 0 ? UInt64(1) : (imageLength - 1) / blake3ChunkLength + 1
  if index + 1 == totalChunks {
    return imageLength - index * blake3ChunkLength
  }
  return blake3ChunkLength
}

/// Incremental BLAKE3-256 over a whole image whose length is not known
/// before the bytes arrive: exactly the build-identifier computation of
/// Tarwin.md section 7.1. Fixed storage only — one partial 1024-byte chunk
/// plus the right-to-left frontier — so the loader hashes the image once, in
/// arrival order, without allocation, recursion or an image-sized copy.
public struct Blake3Stream {
  private var frontier = Blake3Frontier()
  private var chunkBytes = InlineArray<1024, UInt8>(repeating: 0)
  private var chunkLength = 0
  private var completedChunks: UInt64 = 0
  private var finished = false
  private var failed = false

  public init() {}

  /// Compress the delayed full chunk only once another input byte proves it
  /// is not the image's final chunk. BLAKE3 gives the final chunk different
  /// root treatment, so a full chunk cannot be sealed merely because it
  /// filled.
  private mutating func sealFullChunk() -> Bool {
    guard chunkLength == 1024 else { return false }
    let bytes = chunkBytes
    guard
      let cv = blake3ChunkCV(
        length: 1024, chunk: completedChunks, root: false,
        byteAt: { bytes[Int($0)] }),
      blake3FrontierPush(&frontier, cv: cv, completed: completedChunks)
    else { return false }
    completedChunks += 1
    chunkLength = 0
    return true
  }

  /// Append image bytes in arrival order. False means the stream was already
  /// finished or failed; a failed stream never produces a digest, because a
  /// partial digest presented as the build identifier of the complete image
  /// would be a verification bypass, not an error.
  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !finished, !failed else { return false }
    var position = 0
    while position < bytes.count {
      if chunkLength == 1024, !sealFullChunk() {
        failed = true
        return false
      }
      let count = min(1024 - chunkLength, bytes.count - position)
      for index in 0..<count { chunkBytes[chunkLength + index] = bytes[position + index] }
      chunkLength += count
      position += count
    }
    return true
  }

  /// Finish the image and return its build identifier: the BLAKE3-256 tree
  /// root digest. Calling this more than once, or after a failed append,
  /// produces no digest, because either use would obscure whether the
  /// complete image was hashed exactly once.
  public mutating func finish() -> InlineArray<32, UInt8>? {
    guard !finished, !failed else { return nil }
    finished = true
    guard
      var cv = blake3ChunkCV(
        length: UInt64(chunkLength), chunk: completedChunks,
        root: completedChunks == 0,
        byteAt: { chunkBytes[Int($0)] })
    else { return nil }
    while frontier.count > 0 {
      frontier.count -= 1
      cv = blake3Parent(
        frontier.nodes[frontier.count], cv, root: frontier.count == 0)
    }
    return blake3Serialize(cv)
  }
}

/// BLAKE3-256 of one contiguous byte extent, for callers that already hold
/// the whole image. Equivalent to streaming the same bytes through
/// `Blake3Stream` in any chunking; nil when a nonempty extent has no base.
public func blake3Digest(
  of bytes: UnsafeRawBufferPointer
) -> InlineArray<32, UInt8>? {
  guard bytes.count == 0 || bytes.baseAddress != nil else { return nil }
  var stream = Blake3Stream()
  guard stream.append(bytes) else { return nil }
  return stream.finish()
}
