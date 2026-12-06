/// An optional, rebuildable cache for page-in. Protect the root and layout
/// from writes; cached CVs are never a substitute for checking the frame.
public struct NativePageIndex {
  public let canonicalSize: UInt64
  public let root: BlakeCv
  private let unchangedPrefix: UInt64
  private let nodeCount: Int

  /// Number of initialized CV slots needed for an ELF in the TSG1 format.
  /// The slots are the complete inorder chain table of the canonical stream
  /// with raw signature bytes omitted.
  public static func capacity(fileBytes: Int) -> Int? {
    guard fileBytes > 3373, fileBytes <= Int.max - 1024 else { return nil }
    return Blake3ChainTable.capacity(byteCount: UInt64(fileBytes - 3373))
  }

  /// Supply the *same* immutable ELF and layout that passed signature and
  /// policy checks. Construction verifies its claimed digest, not its signer.
  /// Storage is caller-owned, exactly `capacity(fileBytes:)` entries and
  /// disjoint from that ELF.
  public init?(
    file: UnsafeRawBufferPointer, image: InspectedImage,
    storage: UnsafeMutableBufferPointer<BlakeCv>
  ) {
    guard let n = Self.capacity(fileBytes: file.count), storage.count == n,
      storage.count <= Int.max / MemoryLayout<BlakeCv>.stride,
      let fileRange = relocationExtent(file.baseAddress, file.count),
      let storageRange = relocationExtent(
        UnsafeRawPointer(storage.baseAddress), storage.count * MemoryLayout<BlakeCv>.stride),
      !fileRange.overlaps(storageRange),
      let id = image.notes.buildID, id.lowerBound >= 0, id.upperBound <= file.count, id.count == 32,
      let sig = image.notes.signature, let e = HybridEnvelope(file, descriptor: sig),
      !id.overlaps(sig)
    else { return nil }
    let view = DigestView(bytes: file, zeros: id, omit: e.ed25519.lowerBound..<e.mldsa65.upperBound)
    let size = UInt64(file.count - view.omit.count)
    guard let table = blake3FillChainTable(view: view, backing: storage) else { return nil }
    let identity = DigestView(bytes: file, zeros: 0..<0, omit: 0..<0).cv(
      id.lowerBound, id.upperBound)
    guard table.root.matches(identity) else { return nil }
    self.canonicalSize = size
    self.root = identity
    self.unchangedPrefix = UInt64(min(id.lowerBound, sig.lowerBound))
    self.nodeCount = n
  }

  func covers(offset: UInt64, pageSize: UInt64) -> Bool {
    (pageSize == 4096 || pageSize == 16384) && offset % pageSize == 0
      && imageContains(unchangedPrefix, offset, pageSize)
  }

  /// Emit sibling CVs in verifyFilePage order. Only complete, unchanged
  /// file pages before the notes qualify; segment permissions, offset and
  /// zero-fill of segment padding are separate checks by the fault path.
  /// The immutable nodes and exclusive output must be disjoint. Failure
  /// leaves output unchanged.
  public func witnesses(
    offset: UInt64, pageSize: UInt64, nodes: UnsafeBufferPointer<BlakeCv>,
    into output: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard nodes.count == nodeCount, covers(offset: offset, pageSize: pageSize),
      let table = Blake3ChainTable(byteCount: canonicalSize, root: root, backing: nodes)
    else { return nil }
    let first = offset / 1024
    let count = pageSize / 1024
    return table.proof(chunks: first..<(first + count), into: output)
  }
}
