import TarwinMM

// Provider-accounting adaptation in depth. tarwin-mm publishes compressed
// pool totals by stable segment identity because that is the backing owner's
// exact namespace; the reclaim directory addresses segments by fixed record
// index because lookup and victim selection must never hash or scan memory.
// The composition needs one explicit edge between those namespaces. Keeping
// it here, beside the directory, prevents every kernel composition from
// reimplementing the conversion with a different overflow or wrong-segment
// policy.

/// Return the provider-accounting edge that mirrors one segment's absolute
/// totals into `directory`'s `directorySegment` record.
///
/// `directory` must name pinned, initialized directory storage that outlives
/// every use of the returned closure and is mutated only under the memory
/// owner's serialization, exactly as the directory itself requires.
/// `segmentIdentity` is the stable `CompressedSegment.identity` published by
/// the backing provider; a publication for any other identity is ignored
/// rather than being allowed to corrupt this record. Totals that cannot be
/// represented in the fixed 32-bit directory fields are likewise ignored:
/// silently truncating them would make victim selection and reclamation
/// availability inexact.
///
/// The adapter performs no allocation and no scan. It is one identity check
/// and one absolute `noteStored` update, so it satisfies the provider edge's
/// bounded serialized callback contract. It is exact only for the legacy
/// one-segment composition: a multi-segment pool must use the population
/// overload below, or every nonprimary segment's publication is ignored as
/// unknown identity evidence.
public func compressedPoolDirectoryAccounting(
  directory: UnsafeMutablePointer<CompressedPoolDirectory>,
  directorySegment: Int,
  segmentIdentity: UInt64
) -> CompressedPoolAccounting {
  { segment, liveBytes, liveBlocks in
    guard segment == segmentIdentity,
      liveBytes <= UInt64(UInt32.max), liveBlocks <= UInt64(UInt32.max)
    else { return }
    unsafe directory.pointee.noteStored(  // Invariant: directory is the pinned compressed-pool directory, alive for the pool lifetime; noteStored writes its own accounting words.
      directorySegment, liveBytes: UInt32(liveBytes), pageCount: UInt32(liveBlocks))
  }
}

/// Return the provider-accounting edge for a multi-segment compressed pool.
/// The population is the same fixed ownership table backing operations use:
/// each published stable identity resolves to exactly one directory index,
/// and unknown identities are ignored rather than being allowed to corrupt
/// whichever record happened to be first. The callback scans only the fixed
/// segment population and writes one absolute record; it never scans blocks,
/// objects or memory history.
///
/// `directory` and every record in `population` must remain pinned and
/// serialized with the memory owner for every use of the returned closure,
/// exactly as the provider and directory contracts require.
public func compressedPoolDirectoryAccounting(
  directory: UnsafeMutablePointer<CompressedPoolDirectory>,
  population: CompressedPoolReferences
) -> CompressedPoolAccounting {
  { segment, liveBytes, liveBlocks in
    guard liveBytes <= UInt64(UInt32.max), liveBlocks <= UInt64(UInt32.max),
      let reference = population.reference(forIdentity: segment)
    else { return }
    unsafe directory.pointee.noteStored(  // Invariant: directory is the pinned compressed-pool directory, alive for the pool lifetime; noteStored writes its own accounting words.
      reference.directoryIndex, liveBytes: UInt32(liveBytes), pageCount: UInt32(liveBlocks))
  }
}
