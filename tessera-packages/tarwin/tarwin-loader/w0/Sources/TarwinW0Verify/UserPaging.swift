import TarwinLoader

/// The two executable segments of the verified W1 user pair, captured for
/// demand paging. The descriptors borrow no mutable storage: their witness
/// nodes remain caller-owned pinned memory and must be passed back unchanged
/// to `witnesses`/`prepare` for every fault.
public struct W1UserExecutableSegments {
  public let process, library: NativeExecutableSegment
}

private func userPagingWide(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
}

private func userPagingWord(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
}

private func userPagingExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<(start + UInt(count))
}

private func userPagingDisjoint(
  _ left: UnsafeRawBufferPointer, _ right: UnsafeMutableBufferPointer<BlakeCv>
) -> Bool {
  guard right.count <= Int.max / MemoryLayout<BlakeCv>.stride,
    let input = userPagingExtent(left.baseAddress, left.count),
    let nodes = userPagingExtent(
      UnsafeRawPointer(right.baseAddress), right.count * MemoryLayout<BlakeCv>.stride)
  else { return false }
  return !input.overlaps(nodes)
}

private func userPagingDisjointNodes(
  _ left: UnsafeMutableBufferPointer<BlakeCv>, _ right: UnsafeMutableBufferPointer<BlakeCv>
) -> Bool {
  guard left.count <= Int.max / MemoryLayout<BlakeCv>.stride,
    right.count <= Int.max / MemoryLayout<BlakeCv>.stride,
    let a = userPagingExtent(
      UnsafeRawPointer(left.baseAddress), left.count * MemoryLayout<BlakeCv>.stride),
    let b = userPagingExtent(
      UnsafeRawPointer(right.baseAddress), right.count * MemoryLayout<BlakeCv>.stride)
  else { return false }
  return !a.overlaps(b)
}

private func userCodeProgramHeader(_ member: W1UserMember) -> Int? {
  let headers = member.layout.image.programHeaders
  guard headers.lowerBound >= 0, headers.upperBound <= member.bytes.count,
    headers.count % 56 == 0
  else { return nil }
  var found: Int?
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
    guard userPagingWord(member.bytes, at) == 1 else { continue }
    let flags = userPagingWord(member.bytes, at + 4)
    let address = userPagingWide(member.bytes, at + 16)
    let fileBytes = userPagingWide(member.bytes, at + 32)
    guard fileBytes <= UInt64.max - address else { return nil }
    guard flags == 5, address == member.layout.code.lowerBound,
      address + fileBytes == member.layout.code.upperBound
    else { continue }
    guard found == nil else { return nil }
    found = at
  }
  return found
}

extension W1BootSet {
  /// Capture both authenticated user RX segments for exact demand page-in.
  ///
  /// `processNodes` and `libraryNodes` are caller-owned, pinned, disjoint
  /// witness-cache storage, each at least `NativePageIndex.capacity` for its
  /// image. Construction recomputes the complete BLAKE3 tree of each signed
  /// ELF and compares it with the authenticated build identifier before a
  /// descriptor exists. The returned values are not execution authority: the
  /// caller still owns private mappings, protection, RELRO sealing, CFI and
  /// the thread-entry handoff. On every fault the page RVA selects the file
  /// offset through the descriptor, never through caller input. A nil result
  /// produces no descriptor; either node cache may be partially written and
  /// must be reconstructed before use.
  public func captureUserExecutableSegments(
    processNodes: UnsafeMutableBufferPointer<BlakeCv>,
    libraryNodes: UnsafeMutableBufferPointer<BlakeCv>
  ) -> W1UserExecutableSegments? {
    guard let processCapacity = NativePageIndex.capacity(fileBytes: process.bytes.count),
      let libraryCapacity = NativePageIndex.capacity(fileBytes: library.bytes.count),
      processNodes.count >= processCapacity, libraryNodes.count >= libraryCapacity,
      userPagingDisjointNodes(processNodes, libraryNodes),
      userPagingDisjoint(process.bytes, libraryNodes),
      userPagingDisjoint(library.bytes, processNodes),
      let processIndex = NativePageIndex(
        file: process.bytes, image: process.layout.image, storage: processNodes),
      let libraryIndex = NativePageIndex(
        file: library.bytes, image: library.layout.image, storage: libraryNodes),
      let processHeader = userCodeProgramHeader(process),
      let libraryHeader = userCodeProgramHeader(library),
      let processSegment = NativeExecutableSegment(
        file: process.bytes, image: process.layout.image,
        programHeader: processHeader, index: processIndex),
      let librarySegment = NativeExecutableSegment(
        file: library.bytes, image: library.layout.image,
        programHeader: libraryHeader, index: libraryIndex),
      processSegment.rva == process.layout.code.lowerBound,
      processSegment.fileBytes == UInt64(process.layout.code.count),
      librarySegment.rva == library.layout.code.lowerBound,
      librarySegment.fileBytes == UInt64(library.layout.code.count)
    else { return nil }
    return W1UserExecutableSegments(process: processSegment, library: librarySegment)
  }
}
