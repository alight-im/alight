// Loader-kept BLAKE3 chaining values for page-in proof extraction (Tarwin.md
// section 25.3 rule 2). The table is the complete binary tree of one image in
// inorder positions: chunk leaf i is at position 2i, every interior node is
// at the odd position fixed by the leaves below it, and a tree of n chunks
// therefore occupies exactly 2n-1 chaining values. Filling the table hashes
// the image once at load/finalization; extracting a proof is then only fixed
// index arithmetic and copies of the sibling chaining values, never a rehash
// of image bytes. The backing is caller-owned pinned kernel memory, so this
// file allocates nothing and recurses never.

/// The number of chaining-value nodes a complete table needs for
/// `chunkCount` chunks, or nil for a shape a UInt64-byte image cannot have.
/// A full binary tree with n leaves has n-1 interior nodes, hence 2n-1
/// nodes in all. The 2^54 chunk bound is the most an input representable in
/// a UInt64 byte count can occupy at 1,024 bytes per chunk.
public func blake3ChainTableNodeCount(forChunkCount chunkCount: UInt64) -> UInt64? {
  guard chunkCount != 0, chunkCount <= UInt64(1) << 54 else { return nil }
  return chunkCount * 2 - 1
}

/// The inorder position of the root of the subtree covering `count` chunks
/// starting at `firstChunk`. Leaves occupy even positions; for a node whose
/// left subtree covers `left` chunks, exactly `2 * left - 1` positions belong
/// to that left subtree before the node itself.
func blake3ChainNodeIndex(firstChunk: UInt64, chunkCount: UInt64) -> UInt64 {
  if chunkCount == 1 { return firstChunk * 2 }
  let left = blake3LeftSplit(chunkCount)
  return (firstChunk + left) * 2 - 1
}

/// An immutable reader over the loader's complete chaining-value table.
/// Construction validates only the table geometry; the bytes of the values
/// are trusted only because they were produced by `blake3FillChainTable`
/// into this exact backing before the image was accepted. It is unchecked
/// sendable because the values never change after filling while the backing's
/// pinned lifetime is the loader's ownership proof rather than a type-system
/// property of a raw pointer.
public struct Blake3ChainTable: @unchecked Sendable {
  public let imageChunkCount: UInt64
  private let nodes: UnsafeBufferPointer<Blake3CV>

  public init?(nodes: UnsafeBufferPointer<Blake3CV>, imageChunkCount: UInt64) {
    guard let expected = blake3ChainTableNodeCount(forChunkCount: imageChunkCount),
      UInt64(nodes.count) == expected
    else { return nil }
    self.nodes = nodes
    self.imageChunkCount = imageChunkCount
  }

  /// The chaining value of the subtree covering `count` chunks starting at
  /// `firstChunk`, read in place from the table. Nil only when the requested
  /// range leaves the image or is empty; the lookup itself never hashes or
  /// writes. Values are stored without the root flag even for the tree root,
  /// matching the sibling-chaining-value form proofs carry.
  public func chainingValue(firstChunk: UInt64, chunkCount count: UInt64) -> Blake3CV? {
    guard count != 0, firstChunk <= imageChunkCount,
      count <= imageChunkCount - firstChunk
    else { return nil }
    let index = blake3ChainNodeIndex(firstChunk: firstChunk, chunkCount: count)
    guard index < UInt64(nodes.count) else { return nil }
    return nodes[Int(index)]
  }

  /// Extract the canonical bottom-up proof of one chunk from the kept
  /// chaining values. This is the production pager's extraction operation:
  /// no image byte is read and no BLAKE3 compression runs here. The tree
  /// shape is recomputed from the chunk geometry, each sibling subtree root
  /// position is the same inorder position the fill wrote, and the resulting
  /// sequence is byte-for-byte the reference proof produced from image bytes.
  /// Nil means the chunk is outside the image; a partial proof is never
  /// returned.
  public func proof(forChunk chunkIndex: UInt64) -> Blake3ChunkProof? {
    guard chunkIndex < imageChunkCount else { return nil }
    var starts = InlineArray<54, UInt64>(repeating: 0)
    var counts = InlineArray<54, UInt64>(repeating: 0)
    var start: UInt64 = 0
    var count = imageChunkCount
    var level = 0
    while count > 1 {
      guard level < blake3MaximumProofDepth else { return nil }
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

    var proof = Blake3ChunkProof()
    proof.depth = level
    for topDown in 0..<level {
      guard
        let sibling = chainingValue(
          firstChunk: starts[topDown], chunkCount: counts[topDown])
      else { return nil }
      proof.siblings[level - 1 - topDown] = sibling
    }
    return proof
  }
}

private struct Blake3ChainFillFrame {
  var firstChunk: UInt64
  var chunkCount: UInt64
  /// 0: descend left; 1: descend right; 2: combine the two child roots.
  var phase: UInt8
}

/// Fill a complete loader-kept chaining-value table for an image of
/// `imageLength` bytes read through `byteAt` (indexed absolutely in bytes).
/// `output` must be initialized backing whose count is exactly
/// `blake3ChainTableNodeCount(forChunkCount:)` for the image's chunk count.
/// Geometry and backing size are validated before the first write. Given a
/// backing that satisfies that contract the operation fills every node and
/// returns true; false means the table is not admitted for use. The table's
/// values are subtree chaining values with the root flag off, exactly as
/// `blake3VerifyChunk` expects proof siblings to be compressed; the root
/// flag remains exclusively part of final verification against the build
/// identifier.
public func blake3FillChainTable(
  into output: UnsafeMutableBufferPointer<Blake3CV>,
  imageLength: UInt64,
  byteAt: (UInt64) -> UInt8
) -> Bool {
  let chunkCount = blake3ChunkCount(forImageLength: imageLength)
  guard let nodeCount = blake3ChainTableNodeCount(forChunkCount: chunkCount),
    UInt64(output.count) == nodeCount,
    output.count == 0 || output.baseAddress != nil
  else { return false }

  // Iterative postorder over the shape fixed by the chunk count. Fifty-six
  // frames cover the root plus the deepest possible 54-level descent with
  // margin; because the input bound is fixed, reaching the bound is proof of
  // malformed internal geometry rather than a reason to allocate.
  var frames = InlineArray<56, Blake3ChainFillFrame>(
    repeating: Blake3ChainFillFrame(firstChunk: 0, chunkCount: 0, phase: 0))
  var frameCount = 0
  frames[frameCount] = Blake3ChainFillFrame(
    firstChunk: 0, chunkCount: chunkCount, phase: 0)
  frameCount += 1

  while frameCount != 0 {
    let frame = frames[frameCount - 1]
    if frame.chunkCount == 1 {
      let length = chunkLengthAt(frame.firstChunk, imageLength: imageLength)
      guard
        let leaf = blake3ChunkCV(
          length: length, chunk: frame.firstChunk, root: false,
          byteAt: { byteAt(frame.firstChunk * blake3ChunkLength + $0) })
      else { return false }
      output[Int(frame.firstChunk * 2)] = leaf
      frameCount -= 1
      continue
    }

    let left = blake3LeftSplit(frame.chunkCount)
    if frame.phase == 0 {
      frames[frameCount - 1].phase = 1
      guard frameCount < 56 else { return false }
      frames[frameCount] = Blake3ChainFillFrame(
        firstChunk: frame.firstChunk, chunkCount: left, phase: 0)
      frameCount += 1
    } else if frame.phase == 1 {
      frames[frameCount - 1].phase = 2
      guard frameCount < 56 else { return false }
      frames[frameCount] = Blake3ChainFillFrame(
        firstChunk: frame.firstChunk + left,
        chunkCount: frame.chunkCount - left, phase: 0)
      frameCount += 1
    } else {
      let leftIndex = blake3ChainNodeIndex(
        firstChunk: frame.firstChunk, chunkCount: left)
      let rightFirst = frame.firstChunk + left
      let rightCount = frame.chunkCount - left
      let rightIndex = blake3ChainNodeIndex(
        firstChunk: rightFirst, chunkCount: rightCount)
      let nodeIndex = blake3ChainNodeIndex(
        firstChunk: frame.firstChunk, chunkCount: frame.chunkCount)
      guard leftIndex < UInt64(output.count), rightIndex < UInt64(output.count),
        nodeIndex < UInt64(output.count)
      else { return false }
      output[Int(nodeIndex)] = blake3Parent(
        output[Int(leftIndex)], output[Int(rightIndex)], root: false)
      frameCount -= 1
    }
  }
  return true
}
