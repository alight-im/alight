import TarwinMM

// Rung execution in depth. The compression and swap mechanisms are bounded
// batches of at most 32 pages so no single scan, report or accounting
// critical section grows with memory history. The ladder, however, assigns a
// deficit to a rung, not to one batch. If one batch were treated as the whole
// compression attempt, its quantum cutoff would look like mechanism
// underproduction and the same pass would inherit the remaining debt into
// swap while cold resident memory still sat ready to compress. These runners
// therefore repeat the mechanism's bounded batches inside the rung step until
// the assignment is met or the mechanism itself proves exhaustion, capacity
// loss or a retry-blocking refusal. Every repetition reselects current
// candidates and republishes accounting, so cost remains proportional to
// memory actually converted rather than to compressed or resident history.

/// What the compression rung did for one ladder assignment. `compressed` is
/// the production counted by the ladder: resident anonymous pages whose
/// frames were released into compressed backing. The batch-count and stop
/// evidence distinguish quantum repetition from a true mechanism stop.
public struct PoolCompressionRungReport: Equatable, Sendable {
  /// Pages the ladder assigned to compression.
  public var assigned: UInt64 = 0
  /// Bounded batches executed. More than one is quantum repetition, not a
  /// replan or a weakening of the fixed batch bound.
  public var batches: UInt64 = 0
  /// Candidate compressions attempted across all batches.
  public var attempted: UInt64 = 0
  /// Pages successfully compressed across all batches.
  public var compressed: UInt64 = 0
  /// Compressed pages whose stored frames include memory tags.
  public var tagged: UInt64 = 0
  /// Stores placed through the pool's overflow fallback.
  public var overflowStores: UInt64 = 0
  /// No compression candidate remained in the final batch.
  public var exhaustedCandidates = false
  /// A revocation or compression refusal ended the rung. This is real
  /// underproduction and may inherit down the ladder.
  public var failed = false
  /// The caller's frame scratch could not represent a logical frame.
  public var scratchTooSmall = false
  /// No active pool segment could accept compressed output.
  public var poolCapacityExhausted = false
  /// The directory named a segment the composition does not hold.
  public var segmentMissing = false
  /// Backing-transfer completion or cancellation refusals across all batches.
  /// These are coordination invariant failures, never candidate refusals.
  public var transferFinishRefusals: UInt64 = 0

  public init() {}

  /// Whether the assignment was fully produced by compression.
  public var complete: Bool { compressed >= assigned }
}

/// Execute the compression rung for up to `pages` logical pages by repeating
/// bounded pool compression batches. The runner stops immediately when a
/// batch reports a refusal or capacity state that a repeated quantum would
/// merely reselect; it also stops when the candidate class is exhausted. A
/// batch boundary by itself is never evidence of either condition.
public func executePoolCompressionRung<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  coldThreshold: UInt8,
  pages: UInt64,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  withPoolSegment: PoolSegmentAccess,
  revokeTranslations: PageTranslationRevoke,
  finishTransfer: CompressionTransferFinish = { _, _, _, _ in true }
) -> PoolCompressionRungReport {
  var report = PoolCompressionRungReport()
  report.assigned = pages
  while report.compressed < pages {
    let remaining = pages - report.compressed
    let quantum = UInt64(compressionBatchExecutionLimit())
    let budget = UInt32(remaining < quantum ? remaining : quantum)
    if budget == 0 { break }
    let batch = unsafe executePoolCompressionBatch(  // Invariant: every raw pointer passed names rung state alive for the serialized batch, and the batch mutates only through them.
      space: space, directory: &directory, coldThreshold: coldThreshold,
      blocks: budget, frameScratch: frameScratch, table: &table,
      withPoolSegment: withPoolSegment, revokeTranslations: revokeTranslations,
      finishTransfer: finishTransfer)
    report.batches += 1
    report.attempted += UInt64(batch.attempted)
    report.compressed += UInt64(batch.compressed)
    report.tagged += UInt64(batch.tagged)
    report.overflowStores += UInt64(batch.overflowStores)
    report.exhaustedCandidates = batch.exhaustedCandidates
    report.failed = batch.failed != 0
    report.scratchTooSmall = batch.scratchTooSmall
    report.poolCapacityExhausted = batch.poolCapacityExhausted
    report.segmentMissing = batch.segmentMissing
    report.transferFinishRefusals += UInt64(batch.transferFinishRefusals)

    if batch.failed != 0 || batch.scratchTooSmall || batch.poolCapacityExhausted
      || batch.segmentMissing || batch.transferFinishRefusals != 0
      || batch.exhaustedCandidates || batch.compressed == 0
    { break }
  }
  return report
}

/// What the swap rung did for one ladder assignment across the compressed
/// pool. Counts are logical compressed pages completely converted to swap;
/// victim detail is aggregate evidence of how the fixed quanta were spent.
public struct SwapVictimRungReport: Equatable, Sendable {
  /// Pages the ladder assigned to swap write-out.
  public var assigned: UInt64 = 0
  /// Bounded victim passes executed.
  public var passes: UInt64 = 0
  /// Victim segments attempted across all passes.
  public var victimsAttempted: UInt64 = 0
  /// Victim segments whose cold convertible candidates were drained.
  public var victimsDrained: UInt64 = 0
  /// Owner conversions attempted across all passes.
  public var attempted: UInt64 = 0
  /// Compressed pages completely converted to swap.
  public var swapped: UInt64 = 0
  /// Conversion failures that ended the rung.
  public var failed: UInt64 = 0
  /// Victim selections whose bounded revocation or backing-coordination work
  /// did not permit conversion. These are already inside `attempted`, because
  /// swap counts selected owner candidates; they are not extra production
  /// quantum, but they do end the rung's immediate repetition.
  public var blocked: UInt64 = 0
  /// Backing-transfer completion or cancellation refusals across all passes.
  /// These are coordination invariant failures, never candidate refusals.
  public var transferFinishRefusals: UInt64 = 0
  /// Incomplete backing transfers cancelled across all passes when fan-out
  /// could not drain inside their fixed quanta.
  public var incompleteTransferCancellations: UInt64 = 0
  /// Incomplete-transfer cancellation refusals across all passes.
  public var cancellationRefusals: UInt64 = 0
  /// No memory-resident victim reached the swap threshold in the final pass.
  public var exhaustedVictims = false
  /// Exact republication reselected a victim already attempted in one pass.
  public var victimRepeated = false
  /// The directory named a segment the composition does not hold.
  public var victimMissing = false

  public init() {}

  /// Whether the assignment was fully produced by swap write-out.
  public var complete: Bool { swapped >= assigned }
}

/// Execute the swap rung for up to `pages` compressed pages by repeating
/// bounded victim-ordered write-out passes. The victim pass is the quantum;
/// this runner is the ladder-assignment join. It stops at the first failed
/// conversion, coordination-blocked victim, transfer-edge refusal, missing or
/// repeated victim, global victim exhaustion, or any zero-production quantum,
/// because those are mechanism states rather than batch-cutoff evidence. Only
/// the deficit still owed is given to the next quantum, so the final pass
/// never overshoots the rung assignment.
public func executeSwapVictimRung(
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  step: SwapVictimBatchStep
) -> SwapVictimRungReport {
  var report = SwapVictimRungReport()
  report.assigned = pages
  while report.swapped < pages {
    let remaining = pages - report.swapped
    let quantum = UInt64(swapBatchExecutionLimit())
    let budget = UInt32(remaining < quantum ? remaining : quantum)
    if budget == 0 { break }
    let pass = executeSwapVictimPass(
      directory: &directory, thresholds: thresholds, blocks: budget, step: step)
    report.passes += 1
    report.victimsAttempted += UInt64(pass.victimsAttempted)
    report.victimsDrained += UInt64(pass.victimsDrained)
    report.attempted += UInt64(pass.attempted)
    report.swapped += UInt64(pass.swapped)
    report.failed += UInt64(pass.failed)
    report.blocked += UInt64(pass.blocked)
    report.transferFinishRefusals += UInt64(pass.transferFinishRefusals)
    report.incompleteTransferCancellations += UInt64(pass.incompleteTransferCancellations)
    report.cancellationRefusals += UInt64(pass.cancellationRefusals)
    report.exhaustedVictims = pass.exhaustedVictims
    report.victimRepeated = pass.victimRepeated
    report.victimMissing = pass.victimMissing

    if pass.failed != 0 || pass.blocked != 0 || pass.transferFinishRefusals != 0
      || pass.cancellationRefusals != 0 || pass.victimRepeated || pass.victimMissing
      || pass.exhaustedVictims || pass.swapped == 0
    { break }
  }
  return report
}
