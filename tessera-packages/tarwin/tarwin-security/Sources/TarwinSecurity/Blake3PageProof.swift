// Per-chunk BLAKE3 tree proofs for kernel page-in verification (Tarwin.md
// section 25.3 rule 2): every code page is verified on every page-in against
// the image's build identifier with the chaining values the loader keeps for
// the image, and a page that does not prove is never executed. The proof for
// one chunk is the canonical bottom-up sequence of sibling subtree chaining
// values along the chunk's path to the tree root; because the tree's shape is
// fixed by the chunk count alone, the sibling positions need no encoding and
// the verifier recomputes them. Verification is a pure exact predicate: it
// writes nothing, allocates nothing, recurses never, and a malformed proof
// shape, wrong chunk geometry or wrong bytes are the one false result.

/// The maximum depth of a BLAKE3 tree over an input representable in a
/// UInt64 byte count: at most 2^54 chunks of 1024 bytes, whose deepest proof
/// path is 54 sibling chaining values.
public let blake3MaximumProofDepth = 54

/// The canonical proof that one chunk belongs to the image a build
/// identifier commits to. `siblings[0]` is the chaining value of the subtree
/// sibling closest to the leaf and `siblings[depth - 1]` the sibling of the
/// tree root's child on the chunk's side — bottom-up order, fixed storage,
/// no allocation. Slots at and beyond `depth` carry no meaning.
public struct Blake3ChunkProof: Equatable {
  public var depth = 0
  public var siblings = InlineArray<54, Blake3CV>(
    repeating: Blake3CV(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))

  public init() {}

  // Manual equality: InlineArray carries no synthesized conformance on the
  // kernel toolchain. Meaningful slots are exactly those below `depth`.
  public static func == (first: Blake3ChunkProof, second: Blake3ChunkProof) -> Bool {
    guard first.depth == second.depth else { return false }
    for index in 0..<min(first.depth, 54) {
      if first.siblings[index] != second.siblings[index] { return false }
    }
    return true
  }
}

/// The largest power-of-two chunk count strictly below `count`: the size of
/// the left subtree in BLAKE3's recursive split, so the left subtree is
/// always a complete binary tree and the right keeps at least one chunk.
func blake3LeftSplit(_ count: UInt64) -> UInt64 {
  guard count > 1 else { return 0 }
  // The largest power of two not greater than count, computed without a
  // shifting loop: malformed geometry with the high bit set must be refused
  // after a bounded walk, never hang or overflow the loop's power probe.
  let floorPower = UInt64(1) << (UInt64.bitWidth - 1 - count.leadingZeroBitCount)
  return count & (count - 1) == 0 ? count / 2 : floorPower
}

/// The depth of the proof path for chunk `chunkIndex` in an image of
/// `chunkCount` chunks, plus the child direction at each level. Bit `level`
/// of the returned mask is set when the path node at that top-down level is
/// the right child of its parent. Both results are pure functions of the
/// tree shape; invalid geometry reports zero depth and never enters a walk.
private func blake3PathShape(
  chunkIndex: UInt64, chunkCount: UInt64
) -> (depth: Int, rightChildMask: UInt64) {
  var depth = 0
  var mask: UInt64 = 0
  var start: UInt64 = 0
  var count = chunkCount
  while count > 1 {
    let left = blake3LeftSplit(count)
    if chunkIndex - start < left {
      count = left
    } else {
      mask |= UInt64(1) << UInt64(depth)
      start += left
      count -= left
    }
    depth += 1
  }
  return (depth, mask)
}

/// Verify exactly one chunk against the image build identifier.
///
/// - `chunkBytes` is the chunk's exact byte content: 1024 bytes for every
///   chunk but the image's last, whose length is the image remainder (zero
///   only for the empty image's single chunk).
/// - `chunkIndex` and `chunkCount` are the chunk's position and the image's
///   total chunk count; the tree shape, the compression counter and the
///   direction of every parent compression are recomputed from them.
/// - `proof` is the canonical bottom-up sibling chaining-value sequence the
///   loader produced from the chaining values it keeps for the image.
/// - `buildIdentifier` is the 32-byte BLAKE3-256 root the image was signed
///   against.
///
/// The result is exactly true or false. Any malformed shape — a chunk index
/// outside the image, a non-final chunk that is not exactly 1024 bytes, a
/// final chunk length inconsistent with the chunk count, a proof depth that
/// is not the path depth the chunk geometry fixes, or a short build
/// identifier — is false, as is any byte or chaining value that does not
/// prove. False never distinguishes which input was wrong.
public func blake3VerifyChunk(
  chunkBytes: UnsafeRawBufferPointer,
  chunkIndex: UInt64,
  chunkCount: UInt64,
  proof: Blake3ChunkProof,
  buildIdentifier: UnsafeRawBufferPointer
) -> Bool {
  guard chunkCount != 0, chunkIndex < chunkCount, buildIdentifier.count == 32,
    proof.depth <= blake3MaximumProofDepth
  else { return false }
  // Chunk geometry: every chunk but the last is exactly 1024 bytes; the last
  // is one to 1024 bytes, except the empty image's single empty chunk.
  if chunkIndex + 1 == chunkCount {
    guard chunkBytes.count <= Int(blake3ChunkLength) else { return false }
    if chunkCount != 1 {
      guard chunkBytes.count != 0 else { return false }
    }
  } else {
    guard UInt64(chunkBytes.count) == blake3ChunkLength else { return false }
  }
  guard chunkBytes.count == 0 || chunkBytes.baseAddress != nil else { return false }

  let shape = blake3PathShape(chunkIndex: chunkIndex, chunkCount: chunkCount)
  guard proof.depth == shape.depth else { return false }

  guard
    var cv = blake3ChunkCV(
      length: UInt64(chunkBytes.count), chunk: chunkIndex,
      root: shape.depth == 0,
      byteAt: { chunkBytes[Int($0)] })
  else { return false }

  // Walk bottom-up. The bottom-up level j is top-down depth-1-j, whose
  // right-child bit the shape mask carries; the final compression is the
  // tree root and carries the root flag.
  var level = 0
  while level < shape.depth {
    let topDown = shape.depth - 1 - level
    let isRightChild = (shape.rightChildMask >> UInt64(topDown)) & 1 == 1
    let sibling = proof.siblings[level]
    let isRoot = level == shape.depth - 1
    cv = isRightChild
      ? blake3Parent(sibling, cv, root: isRoot)
      : blake3Parent(cv, sibling, root: isRoot)
    level += 1
  }
  return blake3DigestEqual(blake3Serialize(cv), buildIdentifier)
}

/// The number of chunks an image of `length` bytes commits to. The empty
/// image has exactly one empty chunk.
public func blake3ChunkCount(forImageLength length: UInt64) -> UInt64 {
  length == 0 ? 1 : (length - 1) / blake3ChunkLength + 1
}

/// Produce the canonical proof for chunk `chunkIndex` of an image of
/// `imageLength` bytes read through `byteAt` (indexed absolutely in bytes).
///
/// This is the reference extraction: it recomputes each sibling subtree root
/// from the image bytes, in the same fixed allocation-free arithmetic the
/// loader's kept chaining values encode. Its cost is linear in the image
/// chunks below the root, so it belongs to image-finalization and test
/// composition; a production pager extracts the same canonical bottom-up
/// sequence from the chaining values the loader keeps, without rehashing.
/// Nil means the chunk is outside the image or the image bytes cannot back
/// the range; nothing is produced in either case.
public func blake3ProveChunk(
  chunkIndex: UInt64, imageLength: UInt64,
  byteAt: (UInt64) -> UInt8
) -> Blake3ChunkProof? {
  let chunkCount = blake3ChunkCount(forImageLength: imageLength)
  guard chunkIndex < chunkCount else { return nil }
  let shape = blake3PathShape(chunkIndex: chunkIndex, chunkCount: chunkCount)
  guard shape.depth <= blake3MaximumProofDepth else { return nil }

  var proof = Blake3ChunkProof()
  proof.depth = shape.depth

  // Re-walk top-down, recording each sibling subtree, then fill the proof in
  // bottom-up order. Sibling ranges are recomputed rather than trusted.
  var starts = InlineArray<54, UInt64>(repeating: 0)
  var counts = InlineArray<54, UInt64>(repeating: 0)
  var start: UInt64 = 0
  var count = chunkCount
  var level = 0
  while count > 1 {
    let left = blake3LeftSplit(count)
    if chunkIndex - start < left {
      starts[level] = start + left
      counts[level] = count - left
      count = left
    } else {
      starts[level] = start
      counts[level] = left
      start += left
      count -= left
    }
    level += 1
  }
  for topDown in 0..<level {
    guard
      let sibling = blake3SubtreeCV(
        firstChunk: starts[topDown], chunkCount: counts[topDown],
        imageLength: imageLength, byteAt: byteAt)
    else { return nil }
    proof.siblings[level - 1 - topDown] = sibling
  }
  return proof
}

/// Verify one code page against the image build identifier, the composition
/// Tarwin.md section 25.3 rule 2 mandates on every page-in. The page covers
/// chunks `firstChunk` upward within the image; `pageBytes` is the exact
/// image byte range backing the page (clipped at the image end, so the final
/// page may be short), and `proofForChunk` supplies the canonical proof the
/// loader produced for each chunk index. Every chunk overlapping the page
/// must prove with exactly its own byte length; one failure, a missing
/// proof, a chunk count that leaves the page outside the image, or a page
/// geometry that is not a whole number of chunks inside the image is the one
/// false result, with no distinction of which input was wrong. Writes
/// nothing and allocates nothing.
public func blake3VerifyPage(
  pageBytes: UnsafeRawBufferPointer,
  firstChunk: UInt64,
  chunkCount: UInt64,
  buildIdentifier: UnsafeRawBufferPointer,
  proofForChunk: (UInt64) -> Blake3ChunkProof?
) -> Bool {
  guard chunkCount != 0, buildIdentifier.count == 32,
    pageBytes.count == 0 || pageBytes.baseAddress != nil
  else { return false }
  // The chunks overlapping this byte range, starting at a chunk boundary.
  let length = UInt64(pageBytes.count)
  let chunksInPage = length == 0 ? UInt64(0) : (length - 1) / blake3ChunkLength + 1
  guard chunksInPage != 0 else { return false }
  guard firstChunk <= chunkCount, chunksInPage <= chunkCount - firstChunk
  else { return false }
  for offset in 0..<chunksInPage {
    let index = firstChunk + offset
    let byteStart = offset * blake3ChunkLength
    let byteLength = Int(min(blake3ChunkLength, length - byteStart))
    guard let base = pageBytes.baseAddress else { return false }
    let chunkBytes = UnsafeRawBufferPointer(
      start: base.advanced(by: Int(byteStart)), count: byteLength)
    guard let proof = proofForChunk(index),
      blake3VerifyChunk(
        chunkBytes: chunkBytes, chunkIndex: index, chunkCount: chunkCount,
        proof: proof, buildIdentifier: buildIdentifier)
    else { return false }
  }
  return true
}
