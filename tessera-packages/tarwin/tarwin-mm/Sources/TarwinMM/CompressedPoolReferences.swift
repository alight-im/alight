// Compressed-pool population routing in depth. `CompressedSegment` is one
// caller-owned segment while the section 13.6 compressed pool is the fixed
// set of segments the composition wired at boot. Object-memory entries
// nevertheless carry only a `CompressedPage`: segment identity, slot and
// mutation serial. This small table is the ownership join between those
// facts. It lets every backing operation select the exact segment that
// issued a compressed reference without trying storage it does not own,
// while the reclamation directory's segment index selects the same pinned
// segment for compression, recompression, compaction and swap-out.
//
// The table is deliberately fixed caller-owned storage. Lookup scans only
// the pool's own segment records — tens at the machines this pool serves —
// never compressed blocks, objects or memory history. Duplicate identities
// or directory indexes are rejected at wiring time because either would
// make exact ownership ambiguous.

/// One pinned compressed segment in a composition's pool population.
/// `directoryIndex` is the index of the matching `CompressedPoolDirectory`
/// record in tarwin-mm/reclaim. The directory type is deliberately not
/// imported here: object memory needs only the integer join, and the core
/// memory package must not depend on the reclaim package that implements
/// the directory.
@safe
public struct CompressedPoolReference {
  public let directoryIndex: Int
  public let segment: UnsafeMutablePointer<CompressedSegment>

  // Invariant: the caller keeps the referenced segment storage allocated,
  // initialized and exclusively owned by the memory composition for the
  // composition's lifetime. This value stores the pointer only.
  public init(directoryIndex: Int, segment: UnsafeMutablePointer<CompressedSegment>) {
    self.directoryIndex = directoryIndex
    unsafe self.segment = segment  // Invariant: caller-pinned segment storage outlives every use of this reference.
  }
}

/// The fixed compressed-segment population of one serialized memory
/// composition. The buffer belongs to the caller and remains pinned for the
/// composition's lifetime, exactly like the segments it names.
@safe
public struct CompressedPoolReferences {
  private let references: UnsafeMutableBufferPointer<CompressedPoolReference>

  /// Validate and adopt the fixed population. Nil means it is empty, a
  /// directory index is negative, or a segment identity or directory index
  /// occurs twice. Validation is quadratic only in the fixed pool-segment
  /// count and happens once while wiring the composition; no memory or
  /// compressed-block history is scanned.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given.
  public init?(references: UnsafeMutableBufferPointer<CompressedPoolReference>) {
    guard !references.isEmpty else { return nil }  // Invariant: the count reads only the caller-supplied buffer extent.
    for index in references.indices {  // Invariant: iteration reaches only positions inside the caller-supplied buffer extent.
      let reference = unsafe references[index]
      guard reference.directoryIndex >= 0 else { return nil }
      let identity = unsafe reference.segment.pointee.identity  // Invariant: the wiring contract pins this segment for the composition lifetime.
      guard identity != 0 else { return nil }
      for prior in 0..<index {
        let other = unsafe references[prior]
        let otherIdentity = unsafe other.segment.pointee.identity  // Invariant: same pinned-segment lifetime as above.
        guard otherIdentity != identity,
          other.directoryIndex != reference.directoryIndex
        else { return nil }
      }
    }
    unsafe self.references = references  // Invariant: the count and base are exactly the caller-pinned reference storage handed to this initializer.
  }

  /// Number of fixed segment records in the population.
  public var count: Int { unsafe references.count }  // Invariant: the count reads only the caller-supplied buffer extent.

  /// The population's record positions. Iterating them is bounded by the
  /// fixed number of compressed pool segments, never by memory occupancy.
  public var indices: Range<Int> { unsafe references.indices }  // Invariant: the range is exactly the caller-supplied buffer positions.

  /// Read one population record by position.
  public borrowing func reference(_ index: Int) -> CompressedPoolReference? {
    guard unsafe references.indices.contains(index) else { return nil }  // Invariant: the contains check reads only the caller-supplied buffer extent.
    return unsafe references[index]  // Invariant: the contains check keeps the access inside caller-owned reference storage.
  }

  /// The population record for compressed blocks with `identity`, or nil
  /// when this composition owns no such segment. The directory index in the
  /// result is the accounting and reclaim join for the same exact issuer.
  public borrowing func reference(forIdentity identity: UInt64) -> CompressedPoolReference? {
    for index in unsafe references.indices {  // Invariant: iteration reaches only positions inside caller-owned reference storage.
      let reference = unsafe references[index]  // Invariant: reference records are caller-pinned and the loop index stays inside their count.
      if unsafe reference.segment.pointee.identity == identity {  // Invariant: the referenced segment is composition-pinned for the population lifetime.
        return reference
      }
    }
    return nil
  }

  /// The segment that issued compressed blocks with `identity`, or nil when
  /// this composition owns no such segment. Segment identity is part of the
  /// compressed-block generation, so this lookup is exact ownership evidence:
  /// a foreign or retired segment is never substituted for the issuer.
  public borrowing func pool(forIdentity identity: UInt64)
    -> UnsafeMutablePointer<CompressedSegment>?
  {
    unsafe reference(forIdentity: identity)?.segment  // Invariant: the returned pointer is the exact population record validated above.
  }

  /// The segment joined to one compressed-pool directory index, or nil when
  /// the population has no such record. Reclaim execution uses this edge
  /// after the directory chooses a victim or store segment; identity routing
  /// remains the backing-correctness key for references already issued.
  public borrowing func pool(atDirectoryIndex directoryIndex: Int)
    -> UnsafeMutablePointer<CompressedSegment>?
  {
    for index in unsafe references.indices {  // Invariant: iteration reaches only positions inside caller-owned reference storage.
      let reference = unsafe references[index]  // Invariant: the loop index stays inside caller-owned reference storage.
      if reference.directoryIndex == directoryIndex { return unsafe reference.segment }  // Invariant: the pointer value was pinned by the population wiring contract.
    }
    return nil
  }
}
