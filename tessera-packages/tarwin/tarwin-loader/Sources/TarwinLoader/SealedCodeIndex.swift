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
  private let nodeCount: Int

  /// Number of initialized CV slots needed for a byte stream. The table is
  /// the complete canonical BLAKE3 tree in the inorder positions of
  /// `Blake3ChainTable`: exactly `2 * chunkCount - 1` slots, with no level
  /// padding or copied promotion nodes.
  public static func capacity(byteCount: UInt64) -> Int? {
    Blake3ChainTable.capacity(byteCount: byteCount)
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
    guard let needed = Self.capacity(byteCount: byteCount),
      let table = blake3FillChainTable(
        byteCount: byteCount, backing: storage, scratch: scratch, readChunk: readChunk)
    else { return nil }

    self.byteCount = byteCount
    self.root = table.root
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
    guard nodes.count == nodeCount, covers(page: page, pageBytes: pageBytes),
      let table = Blake3ChainTable(byteCount: byteCount, root: root, backing: nodes)
    else { return nil }

    let chunksInPage = pageBytes / 1024
    let first = page * chunksInPage
    return table.proof(chunks: first..<(first + chunksInPage), into: output)
  }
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
