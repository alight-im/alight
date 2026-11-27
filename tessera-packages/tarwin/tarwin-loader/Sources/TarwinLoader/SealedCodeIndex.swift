import TarwinSecurity

// The kernel's measurement tree of a compile-service Code memory object
// (Tarwin.md sections 7.4 and 25.3). Freezing the object makes its bytes
// immutable; this index measures exactly those bytes once, keeps the
// interior chaining values in pinned kernel memory, and afterwards supplies
// only the sibling witnesses of the one page being faulted in. The witnesses
// are rebuildable evidence, never authority: the frame itself is hashed on
// every page-in and checked against the root that the device signature
// sealed.
//
// Storage is caller-pinned and disjoint from the chunk scratch. `readChunk`
// is trusted memory-manager code: it copies exactly the chunk's frozen bytes
// into the scratch it is given, in order and with no other effect. The
// memory manager owns serialization of the frozen object while measurement
// runs; after freezing, no writer exists by the SealedCodeObject state
// machine.

public struct SealedCodeIndex {
  public let byteCount: UInt64
  public let root: BlakeCv
  private let leaves: Int
  private let nodeCount: Int

  /// Number of initialized CV slots needed for a byte stream. Every level
  /// of the tree, including promoted odd rightmost nodes and the root, is
  /// contiguous in the caller's storage.
  public static func capacity(byteCount: UInt64) -> Int? {
    guard byteCount != 0 else { return nil }
    var level = (byteCount - 1) / 1024 + 1
    var total = level
    while level > 1 {
      level = (level + 1) / 2
      guard total <= UInt64(Int.max) - level else { return nil }
      total += level
    }
    guard total <= UInt64(Int.max) else { return nil }
    return Int(total)
  }

  /// Measure a frozen byte stream. Nil when a chunk cannot be read, the
  /// storage or scratch is insufficient, or the two scratch extents overlap.
  /// A failure leaves no index whose root could be sealed.
  public init?(
    byteCount: UInt64,
    storage: UnsafeMutableBufferPointer<BlakeCv>,
    scratch: UnsafeMutableRawBufferPointer,
    readChunk: (UInt64, UnsafeMutableRawBufferPointer) -> Bool
  ) {
    guard let needed = Self.capacity(byteCount: byteCount), storage.count >= needed,
      scratch.count >= 1024,
      storage.count <= Int.max / MemoryLayout<BlakeCv>.stride,
      let storageRange = relocationExtent(
        UnsafeRawPointer(storage.baseAddress), storage.count * MemoryLayout<BlakeCv>.stride),
      let scratchRange = relocationExtent(UnsafeRawPointer(scratch.baseAddress), scratch.count),
      !storageRange.overlaps(scratchRange)
    else { return nil }

    let leafCount = Int((byteCount - 1) / 1024) + 1
    for index in 0..<leafCount {
      let start = UInt64(index) * 1024
      let length = Int(min(UInt64(1024), byteCount - start))
      let chunk = UnsafeMutableRawBufferPointer(start: scratch.baseAddress, count: length)
      guard readChunk(UInt64(index), chunk),
        let leaf = sealedCodeLeaf(byteCount: byteCount, chunk: UInt64(index), bytes: UnsafeRawBufferPointer(chunk))
      else { return nil }
      storage[index] = leaf
    }

    var base = 0
    var width = leafCount
    while width > 1 {
      let next = base + width
      for index in stride(from: 0, to: width, by: 2) {
        let left = storage[base + index]
        if index + 1 == width {
          // BLAKE3 promotes an unpaired rightmost node unchanged. Keeping it
          // in the next level makes witness generation a direct indexed walk.
          storage[next + index / 2] = left
        } else {
          let pair = BlakeBlock(low: left, high: storage[base + index + 1])
          storage[next + index / 2] = blakeCompress(
            initialCv(), pair, 0, 64, width == 2 ? 12 : 4)
        }
      }
      base = next
      width = (width + 1) / 2
    }

    self.byteCount = byteCount
    self.root = storage[base]
    self.leaves = leafCount
    self.nodeCount = needed
  }

  /// The measurement in the form `SealedCodeObject.seal` binds into the
  /// device-signed transcript.
  public var digest: Measurement256 { sealedCodeDigest(root) }

  /// The exact byte length of one page of the measured object, or nil when
  /// the object geometry is not whole pages of a supported size.
  public func covers(page: UInt64, pageBytes: UInt64) -> Bool {
    guard pageBytes == 4096 || pageBytes == 16384, byteCount % pageBytes == 0 else {
      return false
    }
    return page < byteCount / pageBytes
  }

  /// Emit sibling CVs in `verifyFilePage`'s consume order: for each 1 KiB
  /// chunk of the page, from leaf level toward the root. `nodes` must be the
  /// same immutable storage the index was built in. The output must be
  /// disjoint from it; failure writes no witness and returns nil.
  public func witnesses(
    page: UInt64, pageBytes: UInt64, nodes: UnsafeBufferPointer<BlakeCv>,
    into output: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard nodes.count >= nodeCount, covers(page: page, pageBytes: pageBytes),
      nodes.count <= Int.max / MemoryLayout<BlakeCv>.stride,
      let nodeRange = relocationExtent(
        UnsafeRawPointer(nodes.baseAddress), nodes.count * MemoryLayout<BlakeCv>.stride),
      let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
      !nodeRange.overlaps(outputRange)
    else { return nil }

    let chunksInPage = Int(pageBytes / 1024)
    let first = Int(page * (pageBytes / 1024))
    var needed = 0
    for leaf in first..<(first + chunksInPage) {
      var at = leaf
      var width = leaves
      while width > 1 {
        if (at ^ 1) < width {
          guard needed <= Int.max - 32 else { return nil }
          needed += 32
        }
        width = (width + 1) / 2
        at /= 2
      }
    }
    guard needed <= output.count else { return nil }

    var used = 0
    func put(_ value: UInt32, at offset: Int) {
      for byte in 0..<4 {
        output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
      }
    }
    for leaf in first..<(first + chunksInPage) {
      var at = leaf
      var width = leaves
      var base = 0
      while width > 1 {
        let sibling = at ^ 1
        if sibling < width {
          let cv = nodes[base + sibling]
          put(cv.w0, at: used)
          put(cv.w1, at: used + 4)
          put(cv.w2, at: used + 8)
          put(cv.w3, at: used + 12)
          put(cv.w4, at: used + 16)
          put(cv.w5, at: used + 20)
          put(cv.w6, at: used + 24)
          put(cv.w7, at: used + 28)
          used += 32
        }
        base += width
        width = (width + 1) / 2
        at /= 2
      }
    }
    return used
  }
}

private func sealedWord(_ bytes: UnsafeRawBufferPointer, _ at: Int, _ end: Int) -> UInt32 {
  var value: UInt32 = 0
  for byte in 0..<4 {
    let position = at + byte
    if position < end { value |= UInt32(bytes[position]) << UInt32(byte * 8) }
  }
  return value
}

private func sealedCv(_ bytes: UnsafeRawBufferPointer, _ at: Int, _ end: Int) -> BlakeCv {
  BlakeCv(
    w0: sealedWord(bytes, at + 0, end), w1: sealedWord(bytes, at + 4, end),
    w2: sealedWord(bytes, at + 8, end), w3: sealedWord(bytes, at + 12, end),
    w4: sealedWord(bytes, at + 16, end), w5: sealedWord(bytes, at + 20, end),
    w6: sealedWord(bytes, at + 24, end), w7: sealedWord(bytes, at + 28, end))
}

private func sealedCodeLeaf(
  byteCount: UInt64, chunk: UInt64, bytes: UnsafeRawBufferPointer
) -> BlakeCv? {
  var leaf = imageChunk(byteCount, chunk)
  var position = 0
  while !leaf.hashed {
    var length = leaf.remaining
    if length > 64 { length = 64 }
    guard length != 0, length <= UInt64(bytes.count - position) else { return nil }
    let end = position + Int(length)
    let block = BlakeBlock(
      low: sealedCv(bytes, position, end), high: sealedCv(bytes, position + 32, end))
    guard leaf.absorb(block, UInt32(length)) else { return nil }
    position = end
  }
  return position == bytes.count ? leaf.chain : nil
}

/// Page one frame of a sealed Code object in through its measured tree.
///
/// `index` must be the measurement whose digest the object sealed, and
/// `frame` exactly one private pinned object page. The function emits exactly
/// the witnesses for that page, hashes the frame itself, and only then lets
/// the object's pager publish it. A mismatch invalidates the object through
/// `SealedCodeObject.pageIn`; no later page of it can be prepared.
public func sealedCodeFramePageIn(
  _ object: inout SealedCodeObject,
  index: SealedCodeIndex,
  nodes: UnsafeBufferPointer<BlakeCv>,
  page: UInt64,
  frame: UnsafeMutableBufferPointer<UInt8>,
  witnessScratch: UnsafeMutableRawBufferPointer
) -> NativeCodePageResult? {
  let pageBytes = UInt64(object.pageBytes)
  guard index.byteCount == object.pageCount * pageBytes,
    UInt64(frame.count) == pageBytes,
    let count = index.witnesses(
      page: page, pageBytes: pageBytes, nodes: nodes, into: witnessScratch),
    count >= 0, count <= witnessScratch.count
  else { return nil }
  let witnesses = UnsafeBufferPointer(
    start: witnessScratch.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)
  return object.pageIn(page) { faultedPage, digest in
    guard faultedPage == page, sealedCodeRoot(digest).matches(index.root) else { return false }
    return verifyFilePage(
      UnsafeBufferPointer(frame), witnesses, index.byteCount, page * pageBytes, pageBytes,
      index.root)
  }
}
