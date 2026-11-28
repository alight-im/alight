import KCore
import TarwinMM

// Owner-aware swap batching in depth. `SwapBatchExecution` is the pool-side
// publication walk: it produces exact evidence while leaving compressed
// copies in place for a custom migration. The normal kernel composition does
// not need that lower-level split because tarwin-mm already owns the exact
// compressed-owner reverse index, validates clone sharing, publishes the
// frame, retargets every owner and drops their compressed references as one
// serialized operation. This executor batches *that* complete mechanism. It
// is the write-out loop the pressure rung can use without reimplementing
// owner migration or weakening clone-shared swap references.

/// What one owner-aware swap batch did. Unlike `SwapBatchReport`, no
/// publication evidence is returned: every successful unit is already fully
/// installed in object memory and the ledger. There is no uncompressed or
/// unowned intermediate for the caller to finish.
public struct ObjectSwapBatchReport: Equatable, Sendable {
  /// Owner candidates selected from the compressed pool's cold index.
  public var attempted: UInt32 = 0
  /// Candidates whose compressed backing was completely converted to swap.
  public var swapped: UInt32 = 0
  /// The candidate at which the batch stopped because tarwin-mm refused the
  /// conversion. Zero when every attempted candidate succeeded.
  public var failed: UInt32 = 0
  /// True when no cold compressed owner candidate remained before the budget
  /// was spent.
  public var exhaustedCandidates: Bool = false

  public init() {}
}

/// Execute a bounded batch of complete compressed-to-swap conversions,
/// coldest first. At most `blocks` owner candidates are attempted, clamped
/// to `swapBatchExecutionLimit`.
///
/// A successful conversion removes the compressed block (or all its clone
/// owners) from the candidate index, so the next coldest-first query naturally
/// makes progress. A failure deliberately stops the batch: the failed
/// candidate remains compressed and object memory's owner-aware selection
/// interface has no cursor that would let this executor skip it without
/// reselecting it forever. Failure is either pass-global (no slot/backing) or
/// evidence that the object/pool owner invariant refused migration; neither
/// is a reason to spend the rest of a bounded pass retrying the same block.
///
/// Every step is atomic at object-memory granularity. Compressed bytes are
/// copied and encrypted before owners move, clone-shared slots carry the same
/// reference cardinality the compressed block did, and compressed references
/// are dropped only after their owners name the swap slot. Thus a fault or
/// destruction racing the end of the serialized operation never finds a page
/// without a complete copy.
// Invariant: compressedScratch and nonceScratch are the caller's pinned
// storage for this pass. Each tarwin-mm conversion bounds and slices them for
// the frame it handles before use; reuse begins only after that conversion's
// durable ledger and object state are complete.
public func executeObjectSwapBatch(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> ObjectSwapBatchReport {
  var report = ObjectSwapBatchReport()
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()
  while report.attempted < limit {
    guard let candidate = space.swapCandidate(pool: pool, coldThreshold: coldThreshold)
    else {
      report.exhaustedCandidates = true
      break
    }
    report.attempted += 1
    if unsafe space.swapOutCompressedPage(
      candidate.handle, page: candidate.page, ledger: &ledger, key: key, pool: &pool,
      compressedScratch: compressedScratch, swapOutput: swapOutput,
      nonceScratch: nonceScratch)
    {
      report.swapped += 1
    } else {
      report.failed += 1
      break
    }
  }
  return report
}

/// True when another owner-aware batch may have work: this batch spent its
/// effective budget without exhausting candidates or stopping at a failed
/// conversion. Failure requires changed slot/backing state or repaired owner
/// invariants before retrying; immediate repetition would select the same
/// compressed block.
public func objectSwapBatchWorkRemains(
  _ report: ObjectSwapBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 { return false }
  let effective = budget < swapBatchExecutionLimit() ? budget : swapBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}
