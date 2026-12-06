/// The pager's immutable BLAKE3 chaining-value table for one measured byte
/// stream.
///
/// The tree has one leaf for each 1 KiB chunk and is laid out in inorder
/// positions in exactly `2 * chunkCount - 1` caller-pinned CV slots: chunk
/// leaf `i` is at position `2 * i`, and each interior node is at the odd
/// position fixed by the left-complete BLAKE3 split of its chunk range.
/// Every CV stored in the backing is a chaining value with the root flag
/// clear, including the node occupying the tree-root position. The
/// authenticated root is kept separately in `root`; callers compare that
/// value with the image's signed build identifier or another measurement
/// they have already authorized.
///
/// Proof extraction never reads image bytes and never hashes. It derives
/// the tree shape only from the measured byte count and copies the sibling
/// CVs in the bottom-up order consumed by `ImageChunkProof.sibling`.
public struct Blake3ChainTable {
  /// Number of bytes measured by the tree. This is exact, not rounded up
  /// to a chunk or page.
  public let byteCount: UInt64
  /// Number of 1 KiB chunks in the measured stream.
  public let chunkCount: UInt64
  /// The authenticated BLAKE3 root, computed while filling the table.
  public let root: BlakeCv
  private let backing: UnsafeBufferPointer<BlakeCv>

  /// The exact number of CV slots the inorder table occupies, or nil when
  /// the stream geometry cannot be represented in pinned memory.
  public static func capacity(byteCount: UInt64) -> Int? {
    guard let chunks = chunks(for: byteCount) else { return nil }
    return capacity(chunkCount: chunks)
  }

  /// The exact number of CV slots for a chunk count already derived by the
  /// caller. Nil for zero or for a count whose high bit or doubled inorder
  /// size cannot be represented exactly.
  static func capacity(chunkCount chunks: UInt64) -> Int? {
    guard chunks != 0, chunks & (1 << 63) == 0,
      chunks <= (UInt64(Int.max) + 1) / 2
    else { return nil }
    let count = chunks * 2 - 1
    guard count <= UInt64(Int.max) else { return nil }
    return Int(count)
  }

  /// Adopt caller-pinned backing already filled for this byte stream. The
  /// backing must have exactly `capacity(byteCount:)` entries. `root` is
  /// the separately retained authenticated root produced when the backing
  /// was filled; this initializer does not hash the image again.
  public init?(byteCount: UInt64, root: BlakeCv, backing: UnsafeBufferPointer<BlakeCv>) {
    guard let needed = Self.capacity(byteCount: byteCount), backing.count == needed,
      let chunks = Self.chunks(for: byteCount)
    else { return nil }
    self.byteCount = byteCount
    self.chunkCount = chunks
    self.root = root
    self.backing = backing
  }

  static func chunks(for byteCount: UInt64) -> UInt64? {
    guard byteCount != 0 else { return nil }
    let chunks = (byteCount - 1) / 1024 + 1
    // Refuse a chunk count whose high bit would make positional arithmetic
    // and the BLAKE3 chunk counter representation ambiguous in this table.
    guard chunks & (1 << 63) == 0 else { return nil }
    return chunks
  }

  /// The number of proof bytes needed for a nonempty in-image chunk range.
  /// The result is the concatenation of each chunk's independent sibling
  /// sequence, which is the wire form `verifyFilePage` consumes.
  public func proofSize(chunks range: Range<UInt64>) -> Int? {
    guard !range.isEmpty, range.lowerBound < chunkCount, range.upperBound <= chunkCount
    else { return nil }
    var total = 0
    for chunk in range {
      var width = chunkCount
      var span: UInt64 = 1
      while width > 1 {
        let group = chunk / span
        let sibling = group ^ 1
        if sibling < width {
          guard total <= Int.max - 32 else { return nil }
          total += 32
        }
        width = (width + 1) / 2
        span *= 2
      }
    }
    return total
  }

  /// Copy the sibling CVs for every chunk in `range` into `output` in chunk
  /// order, each chunk's own witnesses ordered from leaf level toward the
  /// root. The output capacity is proved before the first write, so a
  /// malformed range or undersized or overlapping output produces no partial
  /// proof. Returns the number of proof bytes written.
  public func proof(chunks range: Range<UInt64>, into output: UnsafeMutableRawBufferPointer)
    -> Int?
  {
    guard let needed = proofSize(chunks: range), output.count >= needed,
      backing.count <= Int.max / MemoryLayout<BlakeCv>.stride,
      let backingRange = relocationExtent(
        UnsafeRawPointer(backing.baseAddress), backing.count * MemoryLayout<BlakeCv>.stride),
      let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
      !backingRange.overlaps(outputRange)
    else { return nil }

    var used = 0
    for chunk in range {
      var width = chunkCount
      var span: UInt64 = 1
      while width > 1 {
        let group = chunk / span
        let sibling = group ^ 1
        if sibling < width {
          let start = sibling * span
          let count = min(span, chunkCount - start)
          guard let position = Self.position(start: start, chunkCount: count) else { return nil }
          chainTableWriteCv(backing[Int(position)], into: output, used: &used)
        }
        width = (width + 1) / 2
        span *= 2
      }
    }
    return used == needed ? used : nil
  }

  /// Copy the sibling CVs of one chunk. Nil when the chunk is outside the
  /// measured stream or the output is unsuitable; no partial proof is written.
  public func proof(chunk: UInt64, into output: UnsafeMutableRawBufferPointer) -> Int? {
    guard chunk < chunkCount, chunk < UInt64.max else { return nil }
    return proof(chunks: chunk..<(chunk + 1), into: output)
  }

  static func position(start: UInt64, chunkCount count: UInt64) -> UInt64? {
    guard count != 0 else { return nil }
    if count == 1 {
      guard start <= (UInt64.max - 1) / 2 else { return nil }
      return start * 2
    }
    var split: UInt64 = 1
    while split < count - split { split *= 2 }
    // `split` is now the greatest power of two strictly below `count` for a
    // power-of-two count as well as for a non-power-of-two count. The root
    // of this subtree follows the whole left subtree in inorder.
    let leftEnd = start + split
    guard leftEnd <= (UInt64.max) / 2 else { return nil }
    return leftEnd * 2 - 1
  }
}

private func chainTableWriteWord(
  _ word: UInt32, into output: UnsafeMutableRawBufferPointer, used: inout Int
) {
  for byte in 0..<4 {
    output[used + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8))
  }
  used += 4
}

private func chainTableWriteCv(
  _ cv: BlakeCv, into output: UnsafeMutableRawBufferPointer, used: inout Int
) {
  chainTableWriteWord(cv.w0, into: output, used: &used)
  chainTableWriteWord(cv.w1, into: output, used: &used)
  chainTableWriteWord(cv.w2, into: output, used: &used)
  chainTableWriteWord(cv.w3, into: output, used: &used)
  chainTableWriteWord(cv.w4, into: output, used: &used)
  chainTableWriteWord(cv.w5, into: output, used: &used)
  chainTableWriteWord(cv.w6, into: output, used: &used)
  chainTableWriteWord(cv.w7, into: output, used: &used)
}

/// Hash one nonzero logical chunk with no root flag in its chaining value.
/// When the chunk is the whole tree, also produce the authenticated root by
/// applying the root flag to the final compression before discarding the
/// block. The view supplies the canonical logical byte stream, including any
/// wire-format omission, without copying it.
private func chainTableLeaf(
  _ view: DigestView, start: Int, length: Int, chunk: UInt64, single: Bool
) -> (chain: BlakeCv, root: BlakeCv?)? {
  var chain = initialCv()
  var root: BlakeCv? = nil
  var at = start
  let end = start + length
  while at < end {
    let blockEnd = min(at + 64, end)
    let length32 = UInt32(blockEnd - at)
    let block = BlakeBlock(low: view.cv(at, blockEnd), high: view.cv(at + 32, blockEnd))
    var flags: UInt32 = 0
    if at == start { flags |= 1 }
    if blockEnd == end { flags |= 2 }
    if single && blockEnd == end {
      root = blakeCompress(chain, block, chunk, length32, flags | 8)
    }
    chain = blakeCompress(chain, block, chunk, length32, flags)
    at = blockEnd
  }
  return at == end ? (chain, root) : nil
}

/// Measure the logical byte stream presented by `view` once and fill its
/// complete chaining-value table. This is the internal form used when the
/// canonical stream is not physically contiguous because signature bytes are
/// omitted; the backing geometry and memory ownership rules are the same as
/// the public contiguous form.
func blake3FillChainTable(
  view: DigestView,
  backing: UnsafeMutableBufferPointer<BlakeCv>
) -> Blake3ChainTable? {
  guard view.zeros.lowerBound >= 0, view.zeros.upperBound <= view.bytes.count,
    view.omit.lowerBound >= 0, view.omit.upperBound <= view.bytes.count,
    !view.omit.overlaps(view.zeros), view.bytes.count >= view.omit.count
  else { return nil }
  let logicalBytes = view.bytes.count - view.omit.count
  guard logicalBytes != 0, let byteCount = UInt64(exactly: logicalBytes),
    let needed = Blake3ChainTable.capacity(byteCount: byteCount), backing.count == needed,
    let chunks = Blake3ChainTable.chunks(for: byteCount),
    backing.count <= Int.max / MemoryLayout<BlakeCv>.stride,
    let byteRange = relocationExtent(UnsafeRawPointer(view.bytes.baseAddress), view.bytes.count),
    let backingRange = relocationExtent(
      UnsafeRawPointer(backing.baseAddress), backing.count * MemoryLayout<BlakeCv>.stride),
    !byteRange.overlaps(backingRange)
  else { return nil }

  var root: BlakeCv? = nil
  for index in 0..<Int(chunks) {
    let start = index * 1024
    let length = min(1024, logicalBytes - start)
    guard let leaf = chainTableLeaf(
      view, start: start, length: length, chunk: UInt64(index), single: chunks == 1)
    else { return nil }
    backing[index * 2] = leaf.chain
    if chunks == 1 { root = leaf.root }
  }

  var width = chunks
  var span: UInt64 = 1
  while width > 1 {
    for pair in 0..<(width / 2) {
      let leftGroup = pair * 2
      let rightGroup = leftGroup + 1
      let leftStart = leftGroup * span
      let rightStart = rightGroup * span
      let leftCount = min(span, chunks - leftStart)
      let rightCount = min(span, chunks - rightStart)
      guard let leftPosition = Blake3ChainTable.position(start: leftStart, chunkCount: leftCount),
        let rightPosition = Blake3ChainTable.position(start: rightStart, chunkCount: rightCount),
        let parentPosition = Blake3ChainTable.position(
          start: leftStart, chunkCount: leftCount + rightCount)
      else { return nil }
      let left = backing[Int(leftPosition)]
      let right = backing[Int(rightPosition)]
      let pairBlock = BlakeBlock(low: left, high: right)
      backing[Int(parentPosition)] = blakeCompress(initialCv(), pairBlock, 0, 64, 4)
      if width == 2 {
        root = blakeCompress(initialCv(), pairBlock, 0, 64, 12)
      }
    }
    width = (width + 1) / 2
    span *= 2
  }

  guard let root else { return nil }
  return Blake3ChainTable(
    byteCount: byteCount, root: root,
    backing: UnsafeBufferPointer(start: backing.baseAddress, count: backing.count))
}

/// Measure `bytes` once and fill their complete BLAKE3 chaining-value table.
///
/// `backing` must have exactly `Blake3ChainTable.capacity(byteCount:)` slots
/// and be disjoint from the immutable bytes. Both facts are proved before
/// the first backing write. The construction is iterative and uses no heap
/// storage: leaves are written at their even inorder positions, then each
/// level pairs the already materialized child subtree roots and writes each
/// parent at its fixed odd position. Unpaired rightmost children are not
/// copied because an inorder position is intrinsic to their subtree and is
/// therefore already correct.
///
/// Nil means the geometry or backing is invalid. A nil result writes nothing.
public func blake3FillChainTable(
  _ bytes: UnsafeRawBufferPointer,
  backing: UnsafeMutableBufferPointer<BlakeCv>
) -> Blake3ChainTable? {
  blake3FillChainTable(
    view: DigestView(bytes: bytes, zeros: 0..<0, omit: 0..<0), backing: backing)
}
