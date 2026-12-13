import KCore
import TarwinMM

// Owner-aware recompression batching in depth. `executeRecompressionPass` is
// the pool-side walk: it produces replacement evidence while leaving object
// retargeting to a custom composition. The normal kernel composition already
// has tarwin-mm's object-aware conversion, which restores the exact logical
// frame, publishes the zstd replacement and retargets the object entry in one
// serialized operation. This executor batches that complete mechanism so the
// background compactor never reimplements owner lookup or risks dropping a
// compressed reference without moving its owner.

/// What one owner-aware recompression batch did. Counts are object-owner
/// conversions, not pool bytes: one clone-shared block can have several
/// owners, and each conversion consumes exactly one reference to its source
/// block. Byte accounting belongs to the pool directory's absolute totals,
/// republished by the composition after the batch.
public struct ObjectRecompressionBatchReport: Equatable, Sendable {
  /// Owner candidates selected from the compressed pool's cold LZ4 index.
  public var attempted: UInt32 = 0
  /// Candidates whose object entry was retargeted to a zstd replacement.
  public var recompressed: UInt32 = 0
  /// The candidate at which the batch stopped because tarwin-mm refused the
  /// conversion. Zero when every attempted candidate succeeded.
  public var failed: UInt32 = 0
  /// True when no cold compressed LZ4 owner candidate remained before the
  /// budget was spent.
  public var exhaustedCandidates: Bool = false

  public init() {}
}

/// Execute a bounded batch of complete LZ4-to-zstd object conversions,
/// coldest first. At most `blocks` owner candidates are attempted, clamped to
/// `recompressionExecutionLimit`.
///
/// Every successful conversion consumes one reference to its source block, so
/// the next owner-aware candidate query makes progress even when clone sharers
/// keep the source block alive. A failure deliberately stops the batch: the
/// failed candidate remains an LZ4-backed object page and the owner-aware
/// selection interface has no cursor that would let this executor skip it
/// without reselecting it forever. Failure is either pass-global (scratch or
/// pool capacity) or evidence that the object/pool owner invariant refused
/// conversion; neither justifies spending the rest of a bounded pass retrying
/// the same block.
///
/// Recompression is maintenance rather than use. tarwin-mm's conversion
/// carries the source block's age to the replacement, so a batch cannot make
/// long-unused memory hot merely by shrinking it, and the swap ordering that
/// later reads the age index remains honest. When the fixed compressed-pool
/// population is present, candidate selection is globally coldest-first
/// across that population and conversion runs in the exact segment identity
/// that issued each block; the supplied pool remains the primary and the
/// producer for legacy one-segment wiring, never a substitute owner.
// Invariant: scratch is the caller's pinned storage for this pass. tarwin-mm
// slices it to the exact tagged or untagged logical frame of each conversion;
// reuse begins only after that conversion has either retargeted its object
// entry or left the compressed representation untouched.
public func executeObjectRecompressionBatch<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  workspace: inout ZstdWorkspace,
  compressedPools population: CompressedPoolReferences? = nil
) -> ObjectRecompressionBatchReport {
  var report = ObjectRecompressionBatchReport()
  let limit = blocks < recompressionExecutionLimit() ? blocks : recompressionExecutionLimit()
  while report.attempted < limit {
    let candidate: (handle: MemoryObjectHandle, page: Int)?
    if let population {
      candidate = space.zstdRecompressionCandidateAcrossPool(
        pool: pool, compressedPools: population, coldThreshold: coldThreshold)
    } else {
      candidate = space.zstdRecompressionCandidate(
        pool: pool, coldThreshold: coldThreshold)
    }
    guard let candidate else {
      report.exhaustedCandidates = true
      break
    }
    report.attempted += 1
    guard let backing = space.backingIdentity(of: candidate.handle, page: candidate.page),
      backing.storage == .compressedBlock,
      let compressed = backing.compressed
    else {
      report.failed += 1
      break
    }
    let converted: Bool
    if compressed.segmentIdentity == pool.identity {
      converted = unsafe space.recompressCompressedPage(
        candidate.handle, page: candidate.page, pool: &pool, scratch: scratch,
        table: &table, workspace: &workspace)
    } else if let population,
      let segment = unsafe population.pool(forIdentity: compressed.segmentIdentity)
    {
      converted = unsafe space.recompressCompressedPage(
        candidate.handle, page: candidate.page, pool: &segment.pointee,
        scratch: scratch, table: &table, workspace: &workspace)  // Invariant: population lookup returns composition-pinned segment storage valid for this serialized conversion.
    } else {
      converted = false
    }
    if converted {
      report.recompressed += 1
    } else {
      report.failed += 1
      break
    }
  }
  return report
}

/// True when another owner-aware recompression batch may have work: this
/// batch spent its effective budget without exhausting candidates or stopping
/// at a failed conversion. Failure requires changed scratch, pool capacity or
/// repaired owner invariants before retrying; immediate repetition would
/// select the same compressed owner.
public func objectRecompressionBatchWorkRemains(
  _ report: ObjectRecompressionBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 { return false }
  let effective = budget < recompressionExecutionLimit() ? budget : recompressionExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}
