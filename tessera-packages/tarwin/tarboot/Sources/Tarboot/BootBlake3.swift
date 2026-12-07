import KCore

/// A byte source that can copy one bounded extent into caller-owned memory in
/// a single implementation-defined bulk operation.
///
/// The contract is exactness, not best effort: `output.count` bytes must be
/// written from `offset` or the method must return false. Implementations
/// bounds-check both extents themselves and never write outside `output`.
/// `output` must be caller-owned storage disjoint from the source extent, as
/// it is in the fixed digest staging used by tarboot. Boot digest code uses
/// this capability only as a transport optimization;
/// the byte-at-a-time `ByteSource` path remains the exact semantic fallback
/// for sources without bulk access.
public protocol BootBulkByteSource: ByteSource {
  @_semantics("tarwin.context.any")
  func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool
}

/// Eight little-endian words of BLAKE3 chaining state. Fixed-size scalar
/// storage only: the boot profile has neither heap nor SIMD requirements.
public struct BootBlake3CV: Equatable, Sendable {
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

/// Sixteen little-endian message words. Bytes beyond a short final block are
/// zero before the block reaches compression.
struct BootBlake3Block {
  var low: BootBlake3CV
  var high: BootBlake3CV
}

/// Caller-owned right-to-left chaining-value frontier. Its 54 entries cover
/// every input representable in a UInt64 byte count; no allocation or recursion
/// occurs while hashing a boot-set member.
public struct BootBlake3Scratch {
  var nodes = InlineArray<54, BootBlake3CV>(
    repeating: BootBlake3CV(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
  var count = 0

  public init() {}
}

private func bootBlake3InitialCV() -> BootBlake3CV {
  BootBlake3CV(
    w0: 0x6a09e667, w1: 0xbb67ae85, w2: 0x3c6ef372, w3: 0xa54ff53a,
    w4: 0x510e527f, w5: 0x9b05688c, w6: 0x1f83d9ab, w7: 0x5be0cd19)
}

private struct BootBlake3Mix {
  let a: UInt32
  let b: UInt32
  let c: UInt32
  let d: UInt32
}

private func bootBlake3Rotate(_ word: UInt32, _ bits: UInt32) -> UInt32 {
  (word >> bits) | (word << (32 - bits))
}

private func bootBlake3Mix(
  _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32,
  _ x: UInt32, _ y: UInt32
) -> BootBlake3Mix {
  let a1 = a &+ b &+ x
  let d1 = bootBlake3Rotate(d ^ a1, 16)
  let c1 = c &+ d1
  let b1 = bootBlake3Rotate(b ^ c1, 12)
  let a2 = a1 &+ b1 &+ y
  let d2 = bootBlake3Rotate(d1 ^ a2, 8)
  let c2 = c1 &+ d2
  return BootBlake3Mix(a: a2, b: bootBlake3Rotate(b1 ^ c2, 7), c: c2, d: d2)
}

private func bootBlake3Round(
  _ state: BootBlake3Block, _ message: BootBlake3Block
) -> BootBlake3Block {
  let c0 = bootBlake3Mix(
    state.low.w0, state.low.w4, state.high.w0, state.high.w4,
    message.low.w0, message.low.w1)
  let c1 = bootBlake3Mix(
    state.low.w1, state.low.w5, state.high.w1, state.high.w5,
    message.low.w2, message.low.w3)
  let c2 = bootBlake3Mix(
    state.low.w2, state.low.w6, state.high.w2, state.high.w6,
    message.low.w4, message.low.w5)
  let c3 = bootBlake3Mix(
    state.low.w3, state.low.w7, state.high.w3, state.high.w7,
    message.low.w6, message.low.w7)
  let d0 = bootBlake3Mix(c0.a, c1.b, c2.c, c3.d, message.high.w0, message.high.w1)
  let d1 = bootBlake3Mix(c1.a, c2.b, c3.c, c0.d, message.high.w2, message.high.w3)
  let d2 = bootBlake3Mix(c2.a, c3.b, c0.c, c1.d, message.high.w4, message.high.w5)
  let d3 = bootBlake3Mix(c3.a, c0.b, c1.c, c2.d, message.high.w6, message.high.w7)
  return BootBlake3Block(
    low: BootBlake3CV(
      w0: d0.a, w1: d1.a, w2: d2.a, w3: d3.a,
      w4: d3.b, w5: d0.b, w6: d1.b, w7: d2.b),
    high: BootBlake3CV(
      w0: d2.c, w1: d3.c, w2: d0.c, w3: d1.c,
      w4: d1.d, w5: d2.d, w6: d3.d, w7: d0.d))
}

private func bootBlake3Permute(_ message: BootBlake3Block) -> BootBlake3Block {
  BootBlake3Block(
    low: BootBlake3CV(
      w0: message.low.w2, w1: message.low.w6,
      w2: message.low.w3, w3: message.high.w2,
      w4: message.low.w7, w5: message.low.w0,
      w6: message.low.w4, w7: message.high.w5),
    high: BootBlake3CV(
      w0: message.low.w1, w1: message.high.w3,
      w2: message.high.w4, w3: message.low.w5,
      w4: message.high.w1, w5: message.high.w6,
      w6: message.high.w7, w7: message.high.w0))
}

/// One BLAKE3 compression. The first eight result words are both the chaining
/// value and the first 32 bytes of output block zero when `flags` has ROOT.
private func bootBlake3Compress(
  _ cv: BootBlake3CV, _ message: BootBlake3Block,
  _ counter: UInt64, _ length: UInt32, _ flags: UInt32
) -> BootBlake3CV {
  let iv = bootBlake3InitialCV()
  var state = BootBlake3Block(
    low: cv,
    high: BootBlake3CV(
      w0: iv.w0, w1: iv.w1, w2: iv.w2, w3: iv.w3,
      w4: UInt32(truncatingIfNeeded: counter),
      w5: UInt32(truncatingIfNeeded: counter >> 32),
      w6: length, w7: flags))
  var schedule = message
  for round in 0..<7 {
    state = bootBlake3Round(state, schedule)
    if round != 6 { schedule = bootBlake3Permute(schedule) }
  }
  return BootBlake3CV(
    w0: state.low.w0 ^ state.high.w0,
    w1: state.low.w1 ^ state.high.w1,
    w2: state.low.w2 ^ state.high.w2,
    w3: state.low.w3 ^ state.high.w3,
    w4: state.low.w4 ^ state.high.w4,
    w5: state.low.w5 ^ state.high.w5,
    w6: state.low.w6 ^ state.high.w6,
    w7: state.low.w7 ^ state.high.w7)
}

private func bootBlake3Parent(
  _ left: BootBlake3CV, _ right: BootBlake3CV, root: Bool
) -> BootBlake3CV {
  bootBlake3Compress(
    bootBlake3InitialCV(), BootBlake3Block(low: left, high: right),
    0, 64, root ? 4 | 8 : 4)
}

private func bootBlake3ChunkCV(
  length: UInt64, chunk: UInt64, root: Bool,
  byteAt: (UInt64) -> UInt8
) -> BootBlake3CV? {
  guard length <= 1024 else { return nil }
  var cv = bootBlake3InitialCV()
  var consumed: UInt64 = 0
  var first = true
  repeat {
    let blockLength = min(UInt64(64), length - consumed)
    var words = InlineArray<16, UInt32>(repeating: 0)
    for byteIndex in 0..<Int(blockLength) {
      let byte = UInt32(byteAt(consumed + UInt64(byteIndex)))
      words[byteIndex / 4] |= byte << UInt32((byteIndex & 3) * 8)
    }
    let message = BootBlake3Block(
      low: BootBlake3CV(
        w0: words[0], w1: words[1], w2: words[2], w3: words[3],
        w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
      high: BootBlake3CV(
        w0: words[8], w1: words[9], w2: words[10], w3: words[11],
        w4: words[12], w5: words[13], w6: words[14], w7: words[15]))
    consumed += blockLength
    var flags: UInt32 = 0
    if first { flags |= 1 }
    if consumed == length { flags |= 2 }
    if root && consumed == length { flags |= 8 }
    cv = bootBlake3Compress(
      cv, message, chunk, UInt32(blockLength), flags)
    first = false
  } while consumed < length
  return cv
}

/// One BLAKE3 chunk whose bytes are already contiguous. Full little-endian
/// message words are loaded as words rather than reassembled one byte at a
/// time; only the trailing one to three bytes of a short block use byte lanes.
/// The compression schedule, flags and tree semantics are exactly those of
/// `bootBlake3ChunkCV`.
private func bootBlake3ChunkCVFromBytes(
  length: UInt64, chunk: UInt64, root: Bool,
  bytes: UnsafeRawBufferPointer
) -> BootBlake3CV? {
  guard length <= 1024, length <= UInt64(bytes.count) else { return nil }
  var cv = bootBlake3InitialCV()
  var consumed: UInt64 = 0
  var first = true
  repeat {
    let blockLength = min(UInt64(64), length - consumed)
    let blockEnd = Int(blockLength)
    let blockBase = Int(consumed)
    var words = InlineArray<16, UInt32>(repeating: 0)
    var byteIndex = 0
    while byteIndex < blockEnd {
      if byteIndex + 4 <= blockEnd {
        words[byteIndex / 4] = UInt32(littleEndian: bytes.loadUnaligned(
          fromByteOffset: blockBase + byteIndex, as: UInt32.self))
        byteIndex += 4
      } else {
        words[byteIndex / 4] |= UInt32(bytes[blockBase + byteIndex])
          << UInt32((byteIndex & 3) * 8)
        byteIndex += 1
      }
    }
    let message = BootBlake3Block(
      low: BootBlake3CV(
        w0: words[0], w1: words[1], w2: words[2], w3: words[3],
        w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
      high: BootBlake3CV(
        w0: words[8], w1: words[9], w2: words[10], w3: words[11],
        w4: words[12], w5: words[13], w6: words[14], w7: words[15]))
    consumed += blockLength
    var flags: UInt32 = 0
    if first { flags |= 1 }
    if consumed == length { flags |= 2 }
    if root && consumed == length { flags |= 8 }
    cv = bootBlake3Compress(
      cv, message, chunk, UInt32(blockLength), flags)
    first = false
  } while consumed < length
  return cv
}

/// Push a non-final chunk chaining value into the right-to-left frontier.
/// Merges in this phase are never root compressions; the root flag is applied
/// only when the final chunk and complete frontier are folded together.
private func bootBlake3Push(
  _ scratch: inout BootBlake3Scratch, cv input: BootBlake3CV, chunk index: UInt64
) -> Bool {
  var cv = input
  // The binary counter is the number of completed chunks, not the zero-based
  // chunk index. Its trailing zeroes choose which frontier entries merge.
  var shifted = index + 1
  while shifted & 1 == 0 {
    guard scratch.count > 0 else { return false }
    scratch.count -= 1
    cv = bootBlake3Parent(scratch.nodes[scratch.count], cv, root: false)
    shifted >>= 1
  }
  guard scratch.count < 54 else { return false }
  scratch.nodes[scratch.count] = cv
  scratch.count += 1
  return true
}

private func bootBlake3Digest(_ cv: BootBlake3CV) -> InlineArray<32, UInt8> {
  var digest = InlineArray<32, UInt8>(repeating: 0)
  var words = InlineArray<8, UInt32>(repeating: 0)
  words[0] = cv.w0
  words[1] = cv.w1
  words[2] = cv.w2
  words[3] = cv.w3
  words[4] = cv.w4
  words[5] = cv.w5
  words[6] = cv.w6
  words[7] = cv.w7
  for wordIndex in 0..<8 {
    for byteIndex in 0..<4 {
      digest[wordIndex * 4 + byteIndex] = UInt8(
        truncatingIfNeeded: words[wordIndex] >> UInt32(byteIndex * 8))
    }
  }
  return digest
}

/// Incremental BLAKE3-256 over bytes whose length is not known before they
/// arrive. The state is fixed storage: one partial 1024-byte chunk plus the
/// same right-to-left chaining-value frontier as the one-shot archive digest.
/// No input-sized copy, allocation or recursion is needed, so firmware and
/// hosted producers hash exactly the bytes they write or verify.
public struct BootBlake3Stream {
  private var scratch = BootBlake3Scratch()
  private var chunkBytes = InlineArray<1024, UInt8>(repeating: 0)
  private var chunkLength = 0
  private var completedChunks: UInt64 = 0
  private var finished = false
  private var failed = false

  public init() {}

  /// Compress the delayed full chunk only after another input byte proves it
  /// is not the input's final chunk. BLAKE3 gives the final chunk different
  /// root treatment, so a full chunk cannot be sealed merely because it filled.
  private mutating func sealFullChunk() -> Bool {
    guard chunkLength == 1024 else { return false }
    let maybeCV = withUnsafeBytes(of: &chunkBytes) { bytes in
      bootBlake3ChunkCVFromBytes(
        length: 1024, chunk: completedChunks, root: false, bytes: bytes)
    }
    guard let cv = maybeCV,
      bootBlake3Push(&scratch, cv: cv, chunk: completedChunks)
    else { return false }
    completedChunks += 1
    chunkLength = 0
    return true
  }

  /// Append bytes in arrival order. Arriving extents are copied into the
  /// fixed partial chunk with raw-memory bulk copies, never one Swift byte
  /// write per input byte. False means the representable input length was
  /// exceeded, the input pointer was invalid for a nonempty extent, or the
  /// stream was already finished; the stream then remains failed rather than
  /// producing a partial digest as if it were the digest of the complete input.
  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !finished, !failed else { return false }
    var position = 0
    while position < bytes.count {
      if chunkLength == 1024, !sealFullChunk() {
        failed = true
        return false
      }
      let count = min(1024 - chunkLength, bytes.count - position)
      if count != 0 {
        guard let source = bytes.baseAddress else {
          failed = true
          return false
        }
        let copied = withUnsafeMutableBytes(of: &chunkBytes) { chunk in
          guard let destination = chunk.baseAddress else { return false }
          destination.advanced(by: chunkLength).copyMemory(
            from: source.advanced(by: position), byteCount: count)
          return true
        }
        guard copied else {
          failed = true
          return false
        }
      }
      chunkLength += count
      position += count
    }
    return true
  }

  /// Finish the input and return its BLAKE3-256 digest. Calling this more
  /// than once, or after a failed append, produces no digest because either
  /// use would obscure whether the complete byte stream was hashed exactly
  /// once.
  public mutating func finish() -> InlineArray<32, UInt8>? {
    guard !finished, !failed else { return nil }
    finished = true
    let maybeCV = withUnsafeBytes(of: &chunkBytes) { bytes in
      bootBlake3ChunkCVFromBytes(
        length: UInt64(chunkLength), chunk: completedChunks,
        root: completedChunks == 0,
        bytes: UnsafeRawBufferPointer(rebasing: bytes[..<chunkLength]))
    }
    guard var cv = maybeCV else { return nil }
    while scratch.count > 0 {
      scratch.count -= 1
      cv = bootBlake3Parent(
        scratch.nodes[scratch.count], cv, root: scratch.count == 0)
    }
    return bootBlake3Digest(cv)
  }
}

/// BLAKE3-256 of bytes exposed through the archive `ByteSource` interface.
///
/// The extent must already have been bounds-checked by the caller. Hashing is
/// streaming and constant-work per input byte: no member-sized allocation,
/// recursion, compression support or trusted meaning is introduced. This is a
/// digest only; archive signature verification remains the separate platform
/// key-chain operation.
public func bootBlake3<S: ByteSource>(
  _ bytes: S, offset: UInt64, length: UInt64,
  scratch: inout BootBlake3Scratch
) -> InlineArray<32, UInt8>? {
  guard offset <= bytes.byteCount(), length <= bytes.byteCount() - offset else {
    return nil
  }
  let chunks = length == 0 ? UInt64(1) : (length - 1) / 1024 + 1
  scratch.count = 0
  if chunks > 1 {
    for chunk in 0..<(chunks - 1) {
      guard let cv = bootBlake3ChunkCV(
        length: 1024, chunk: chunk, root: false,
        byteAt: { bytes.byteAt(offset + chunk * 1024 + $0) }),
        bootBlake3Push(&scratch, cv: cv, chunk: chunk)
      else {
        scratch.count = 0
        return nil
      }
    }
  }

  let last = chunks - 1
  let lastLength = length - last * 1024
  guard var cv = bootBlake3ChunkCV(
    length: lastLength, chunk: last, root: chunks == 1,
    byteAt: { bytes.byteAt(offset + last * 1024 + $0) })
  else {
    scratch.count = 0
    return nil
  }
  while scratch.count > 0 {
    scratch.count -= 1
    cv = bootBlake3Parent(
      scratch.nodes[scratch.count], cv, root: scratch.count == 0)
  }

  return bootBlake3Digest(cv)
}

/// BLAKE3-256 of bytes exposed through a bulk-capable archive source.
///
/// The digest is exactly the same BLAKE3 tree as `bootBlake3`: each source
/// read is bounded to one 1024-byte chunk, the final chunk keeps BLAKE3's
/// root treatment even when its length is zero or exactly 1024, and chaining
/// values use the same caller-owned frontier. A short, out-of-range or failed
/// bulk copy is digest failure evidence; no partial chunk is padded into a
/// substitute input. Bulk access removes repeated source dispatch but never
/// changes the bytes admitted to the compressor.
public func bootBlake3Bulk<S: BootBulkByteSource>(
  _ bytes: S, offset: UInt64, length: UInt64,
  scratch: inout BootBlake3Scratch
) -> InlineArray<32, UInt8>? {
  guard offset <= bytes.byteCount(), length <= bytes.byteCount() - offset else {
    return nil
  }
  let chunks = length == 0 ? UInt64(1) : (length - 1) / 1024 + 1
  scratch.count = 0
  var staging = InlineArray<1024, UInt8>(repeating: 0)

  func copyChunk(_ index: UInt64, length chunkLength: UInt64) -> Bool {
    guard chunkLength != 0 else { return true }
    let count = Int(chunkLength)
    return withUnsafeMutableBytes(of: &staging) { buffer in
      bytes.copyBytes(
        at: offset + index * 1024,
        into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]))
    }
  }

  func chunkCV(_ index: UInt64, length chunkLength: UInt64, root: Bool) -> BootBlake3CV? {
    guard copyChunk(index, length: chunkLength) else { return nil }
    let count = Int(chunkLength)
    return withUnsafeBytes(of: &staging) { buffer in
      bootBlake3ChunkCVFromBytes(
        length: chunkLength, chunk: index, root: root,
        bytes: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
    }
  }

  if chunks > 1 {
    for chunk in 0..<(chunks - 1) {
      guard let cv = chunkCV(chunk, length: 1024, root: false),
        bootBlake3Push(&scratch, cv: cv, chunk: chunk)
      else {
        scratch.count = 0
        return nil
      }
    }
  }

  let last = chunks - 1
  let lastLength = length - last * 1024
  guard var cv = chunkCV(last, length: lastLength, root: chunks == 1) else {
    scratch.count = 0
    return nil
  }
  while scratch.count > 0 {
    scratch.count -= 1
    cv = bootBlake3Parent(
      scratch.nodes[scratch.count], cv, root: scratch.count == 0)
  }

  return bootBlake3Digest(cv)
}

/// BLAKE3 `derive_key`, 32-byte output, for bounded boot material. This is
/// the same two-context-key/material construction as the kernel random
/// service, implemented directly on the boot compressor so no allocation or
/// hosted loader code enters the firmware profile.
func bootDeriveSmallBlakeKey(
  context: StaticString, material: UnsafeRawBufferPointer
) -> BootBlake3CV? {
  func oneChunk(_ input: UnsafeRawBufferPointer, key: BootBlake3CV, mode: UInt32) -> BootBlake3CV {
    var cv = key
    var at = 0
    repeat {
      let count = min(64, input.count - at)
      let end = at + count
      var words = InlineArray<16, UInt32>(repeating: 0)
      for index in at..<end {
        words[(index - at) / 4] |= UInt32(input[index]) << UInt32(((index - at) & 3) * 8)
      }
      let message = BootBlake3Block(
        low: BootBlake3CV(
          w0: words[0], w1: words[1], w2: words[2], w3: words[3],
          w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
        high: BootBlake3CV(
          w0: words[8], w1: words[9], w2: words[10], w3: words[11],
          w4: words[12], w5: words[13], w6: words[14], w7: words[15]))
      let flags = mode | (at == 0 ? 1 : 0) | (end == input.count ? 2 | 8 : 0)
      cv = bootBlake3Compress(cv, message, 0, UInt32(count), flags)
      at = end
    } while at < input.count
    return cv
  }
  guard context.utf8CodeUnitCount > 0, context.utf8CodeUnitCount <= 1024,
    material.count <= 1024, material.count == 0 || material.baseAddress != nil
  else { return nil }
  let contextBytes = UnsafeRawBufferPointer(
    start: context.utf8Start, count: context.utf8CodeUnitCount)
  let contextKey = oneChunk(contextBytes, key: bootBlake3InitialCV(), mode: 32)
  return oneChunk(material, key: contextKey, mode: 64)
}

/// Compare the BLAKE3-256 of one archive extent with all 32 expected digest
/// bytes without an early-exit mismatch oracle. `expected` is the digest bytes
/// carried by the already archive-validated TIRA directory.
public func bootMemberDigestMatches<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64,
  expected: UnsafeRawBufferPointer,
  scratch: inout BootBlake3Scratch
) -> Bool {
  guard expected.count == 32, expected.baseAddress != nil,
    let digest = bootBlake3(archive, offset: offset, length: length, scratch: &scratch)
  else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= digest[index] ^ expected[index] }
  return difference == 0
}

/// Compare one member digest using the source's bounded bulk reads.
///
/// This is transport-specialized, not a different admission rule: the digest
/// tree, constant-time 32-byte comparison and failure value are exactly those
/// of `bootMemberDigestMatches`. Use it when the archive representation can
/// prove exact bounded copies through `BootBulkByteSource`; file, flash,
/// decompression or firmware sources that cannot make that proof remain on
/// the byte-source implementation.
public func bootMemberDigestMatchesBulk<S: BootBulkByteSource>(
  _ archive: S, offset: UInt64, length: UInt64,
  expected: UnsafeRawBufferPointer,
  scratch: inout BootBlake3Scratch
) -> Bool {
  guard expected.count == 32, expected.baseAddress != nil,
    let digest = bootBlake3Bulk(archive, offset: offset, length: length, scratch: &scratch)
  else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= digest[index] ^ expected[index] }
  return difference == 0
}
