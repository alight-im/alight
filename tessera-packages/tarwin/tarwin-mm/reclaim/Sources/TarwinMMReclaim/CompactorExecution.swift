import KCore
import TarwinMM

// Recompression execution in depth (decision RC-017). The compactor policy
// chooses the segment and budget; this executor is the bounded walk over the
// segment's own age-indexed LZ4 candidates. It is deliberately separate from
// policy: the walk has exactly one stateful difficulty — a successful
// recompression removes the candidate the walk was positioned at, while a
// failed candidate must not be retried forever — and that cursor discipline
// lives here once rather than in every composition.

/// One committed replacement: the compressed reference one object owner used
/// before the pass and the reference that owner must be moved to before the
/// memory lock is released. The pool has already dropped exactly one reference
/// to the old block; clone sharers keep theirs. Carrying the pair through the
/// report is what lets the composition make that owner's retargeting part of
/// the same serialized operation instead of losing the evidence of which
/// block replacement the consumed reference became.
public struct RecompressionReplacement: Equatable {
  public let source: CompressedPage
  public let replacement: CompressedPage

  public init(source: CompressedPage, replacement: CompressedPage) {
    self.source = source
    self.replacement = replacement
  }
}

/// The most replacements one pass can report: the compactor's fixed 32-block
/// budget. Larger caller budgets are clamped to this execution limit rather
/// than backed by allocation.
public func recompressionExecutionLimit() -> UInt32 { 32 }

/// What one bounded recompression pass did. Counts are block operations, not
/// bytes: the budget and the stop condition are both in blocks, because one
/// block's cost is bounded by the fixed page size while its compressed size
/// is data-dependent.
public struct RecompressionPassReport {
  /// Candidates the pass attempted.
  public var attempted: UInt32 = 0
  /// Candidates replaced by zstd blocks.
  public var recompressed: UInt32 = 0
  /// Candidates left as LZ4 because restoration, compression or capacity
  /// refused the replacement. They remain live and are skipped for the rest
  /// of this pass.
  public var failed: UInt32 = 0
  /// Pool bytes before and after, for exact accounting of what the pass won.
  public var usedBytesBefore: UInt64 = 0
  public var usedBytesAfter: UInt64 = 0
  /// True when the pass reached the end of the segment's cold LZ4 candidate
  /// index before spending its whole block budget.
  public var exhaustedCandidates: Bool = false
  /// Replacement pairs in commit order. Fixed inline storage: reporting can
  /// never allocate while the memory lock is held.
  private var replacements = InlineArray<32, RecompressionReplacement?>(repeating: nil)
  public private(set) var replacementCount: Int = 0

  public init() {}

  mutating func noteReplacement(source: CompressedPage, replacement: CompressedPage) {
    guard replacementCount < 32 else { return }
    replacements[replacementCount] = RecompressionReplacement(
      source: source, replacement: replacement)
    replacementCount += 1
  }

  /// Replacement pair `index`, or nil outside `0..<replacementCount`.
  public func replacement(_ index: Int) -> RecompressionReplacement? {
    guard index >= 0 && index < replacementCount else { return nil }
    return replacements[index]
  }

  /// Net bytes won by recompression, saturating at zero: zstd is chosen only
  /// when it fits below the resident page, but a pathological sequence of
  /// replacements is never allowed to wrap accounting.
  public var bytesWon: UInt64 {
    usedBytesAfter < usedBytesBefore ? usedBytesBefore - usedBytesAfter : 0
  }
}

/// Execute one recompression pass over one compressed segment. At most
/// `blocks` candidates are attempted. The scan never walks free slots or
/// object history: it follows `CompressedSegment`'s age-indexed LZ4 list,
/// coldest first, exactly as section 13.6's "long-unused" requirement asks.
///
/// Cursor discipline: a failed candidate remains an LZ4 block, so it is the
/// cursor for the rest of the pass and is never attempted twice. A successful
/// candidate leaves the LZ4 index entirely; the cursor is therefore *not*
/// advanced to it. When a failed cursor exists, the next scan resumes after
/// that still-valid cursor and naturally passes over the successful block's
/// removal; when none exists, the first-candidate query is already at the
/// next unreprocessed block. This is what keeps a pass proportional to the
/// candidates it attempts instead of rescanning the head of the index after
/// every successful replacement.
public func executeRecompressionPass<D: ByteBuffer, H: MatchTable>(
  segment: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  scratch: inout D,
  table: inout H,
  workspace: inout ZstdWorkspace
) -> RecompressionPassReport {
  var report = RecompressionPassReport()
  report.usedBytesBefore = UInt64(segment.usedBytes)
  report.usedBytesAfter = report.usedBytesBefore
  var failedCursor: CompressedPage? = nil

  let limit = blocks < recompressionExecutionLimit() ? blocks : recompressionExecutionLimit()
  while report.attempted < limit {
    let candidate: CompressedPage?
    if let failedCursor {
      candidate = segment.recompressCandidate(coldThreshold: coldThreshold, after: failedCursor)
    } else {
      candidate = segment.recompressCandidate(coldThreshold: coldThreshold)
    }
    guard let candidate else {
      report.exhaustedCandidates = true
      break
    }
    report.attempted += 1
    if let replacement = segment.recompressZstd(
      candidate, scratch: &scratch, table: &table, workspace: &workspace) {
      report.recompressed += 1
      report.noteReplacement(source: candidate, replacement: replacement)
    } else {
      report.failed += 1
      failedCursor = candidate
    }
  }
  report.usedBytesAfter = UInt64(segment.usedBytes)
  return report
}

/// True when the compactor has more useful recompression work after a pass:
/// it spent its entire budget and did not reach the end of the cold candidate
/// index. The scheduler uses this to run another bounded idle pass without
/// asking the segment to enumerate candidates outside the compactor's own
/// serialized walk.
public func recompressionWorkRemains(_ report: RecompressionPassReport, budget: UInt32) -> Bool {
  let effective = budget < recompressionExecutionLimit() ? budget : recompressionExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}

/// The most block moves one compaction pass can attempt. The budget is the
/// same fixed compactor quantum as recompression: every move copies at most
/// one architecture base page of compressed bytes plus one bounded shard
/// repacking pass.
public func compactionExecutionLimit() -> UInt32 { 32 }

/// What one bounded victim-emptying pass did. `bytesMoved` is compressed
/// storage bytes, not logical page bytes; it is the exact occupancy the victim
/// no longer carries. Failed candidates were attempted exactly once in this
/// pass and remain in the victim.
public struct CompactionPassReport: Equatable, Sendable {
  public var attempted: UInt32 = 0
  public var moved: UInt32 = 0
  public var failed: UInt32 = 0
  public var bytesMoved: UInt64 = 0
  public var exhaustedVictim = false
  /// At least one victim occupant fit no other shard's packed free tail or
  /// fixed occupant list in this pass. Smaller occupants may still have
  /// moved; the bit is evidence that victim emptying is capacity-blocked
  /// rather than merely unfinished at the execution budget.
  public var targetExhausted = false
  public init() {}
}

/// The first victim-shard occupant this pass has not already attempted. The
/// occupant list is capped by one shard's fixed slot cardinality, so skipping
/// the pass's bounded attempted set never becomes a scan of pool history.
private func uncompactedVictimCandidate(
  segment: borrowing CompressedSegment, victim: Int,
  wasAttempted: (CompressedPage) -> Bool
) -> CompressedPage? {
  var scan = segment.firstOccupant(ofShard: victim)
  while let occupant = scan {
    if !wasAttempted(occupant) { return occupant }
    scan = segment.nextOccupant(after: occupant)
  }
  return nil
}

/// Execute one bounded compaction pass from `victim` into `target`. The pass
/// never scans the whole pool: every candidate comes from the victim byte
/// shard's intrusive occupant list, and each of the at-most-32 attempts is
/// recorded in fixed inline storage so a block that refuses movement is never
/// retried inside the same pass. Movement preserves the compressed identity,
/// so object-memory owners need no retargeting even when the bytes cross a
/// shard boundary.
public func executeCompactionPass(
  segment: inout CompressedSegment,
  victim: Int,
  target: Int,
  blocks: UInt32
) -> CompactionPassReport {
  var report = CompactionPassReport()
  guard victim != target else {
    report.exhaustedVictim = true
    return report
  }
  var attemptedRefs = InlineArray<32, CompressedPage?>(repeating: nil)
  let limit = blocks < compactionExecutionLimit() ? blocks : compactionExecutionLimit()

  while report.attempted < limit {
    guard let candidate = uncompactedVictimCandidate(
      segment: segment, victim: victim,
      wasAttempted: { occupant in
        for index in 0..<Int(report.attempted) where attemptedRefs[index] == occupant {
          return true
        }
        return false
      }
    ) else {
      report.exhaustedVictim = true
      break
    }

    attemptedRefs[Int(report.attempted)] = candidate
    report.attempted += 1
    if segment.moveCompressedBlock(candidate, toShard: target) {
      report.moved += 1
      report.bytesMoved += candidate.storedBytes
    } else {
      report.failed += 1
    }
  }
  return report
}

/// Choose the byte shard into which one victim occupant compacts. The target
/// is the fullest occupied shard whose packed free tail still fits the block
/// — best fit — so evacuation packs compressed bytes instead of spreading
/// them back across the pool. Empty shards are deliberately not targets:
/// moving victim bytes into one would leave the number of empty shards
/// unchanged. Occupancy-list capacity is part of fitness: tarwin-mm's
/// multi-shard contract fixes exactly 64 slots per shard, and a block moved
/// into a full list could not be enumerated for later eviction even though
/// its bytes fit. The scan is over the segment's fixed shard geometry, never
/// compressed blocks or pool history.
public func pickCompactionTarget(
  segment: borrowing CompressedSegment, victim: Int, blockBytes: UInt64
) -> Int? {
  guard blockBytes <= UInt64(Int.max), segment.shardUsedBytes(victim) != nil
  else { return nil }
  let needed = Int(blockBytes)
  var target = -1
  var targetFree = Int.max
  var shard = 0
  while let free = segment.shardFreeBytes(shard) {
    let occupancy = segment.shardOccupancyCount(shard) ?? Int.max
    if shard != victim, free >= needed, free < targetFree,
      occupancy != 0, occupancy < 64 {
      target = shard
      targetFree = free
    }
    shard += 1
  }
  return target < 0 ? nil : target
}

/// Execute one bounded victim-emptying pass without a caller-nominated
/// target. Every attempted block receives its own best-fit target from the
/// segment's current packed occupancy, so one full destination does not make
/// the pass waste its budget on blocks another shard can accept. A candidate
/// for which no target exists is attempted exactly once and recorded in the
/// same fixed inline cursor discipline as a refused move; smaller candidates
/// later in the victim list are still considered because compressed block
/// sizes differ.
///
/// The movement mechanism is the compressed segment's own shard evacuation
/// primitive. When the caller provisioned exact free-byte target buckets that
/// primitive chooses every target in fixed architecture-domain time; the
/// reclaim executor deliberately does not duplicate the bucket index with a
/// shard scan of its own. Pools built without that optional metadata use the
/// segment's fixed-geometry compatibility scan with the same visible report.
public func executeBestFitCompactionPass(
  segment: inout CompressedSegment,
  victim: Int,
  blocks: UInt32
) -> CompactionPassReport {
  var report = CompactionPassReport()
  guard blocks != 0 else { return report }
  let boundedBlocks = blocks < compactionExecutionLimit() ? blocks : compactionExecutionLimit()
  let evacuation = segment.evacuateShard(victim: victim, blocks: boundedBlocks)
  report.attempted = evacuation.attempted
  report.moved = evacuation.moved
  report.failed = evacuation.failed
  report.bytesMoved = evacuation.bytesMoved
  report.exhaustedVictim = evacuation.exhaustedVictim
  report.targetExhausted = evacuation.targetExhausted
  return report
}

/// True when victim-emptying work remains after a pass. A pass that spent its
/// budget may simply have more occupants. Failure evidence means the victim
/// is not empty, but not that immediate repetition is useful: a fixed-target
/// pass needs another target, while a pass with `targetExhausted` needs more
/// pool capacity or smaller compressed blocks before the same victim can
/// finish.
public func compactionWorkRemains(_ report: CompactionPassReport) -> Bool {
  return !report.exhaustedVictim || report.failed != 0
}

/// Exact evidence of how one evacuation victim was selected. An indexed pool
/// answers from its occupied-shard heap root; `shardsExamined` is therefore
/// zero. A compatibility pool built without that metadata uses a scan bounded
/// by fixed shard geometry, and the count proves it never touched compressed
/// blocks or object history.
public struct CompressedPoolEvacuationVictimSelection: Equatable, Sendable {
  public var victim: Int?
  public var usedVictimIndex = false
  public var shardsExamined: UInt32 = 0

  public init(victim: Int?, usedVictimIndex: Bool, shardsExamined: UInt32) {
    self.victim = victim
    self.usedVictimIndex = usedVictimIndex
    self.shardsExamined = shardsExamined
  }
}

/// Select the compressed-pool byte shard whose evacuation repays the most
/// storage: the non-empty shard with the lowest utilization, but only when
/// that utilization is at or below half. Every shard of one segment has the
/// same byte capacity, so greatest free bytes is exact lowest utilization.
/// Empty shards are already reclaimed storage, and a one-shard pool has no
/// evacuation target at all.
///
/// Production pools carry caller-pinned victim-heap metadata and answer from
/// that heap in constant time. The compatibility scan remains for pools built
/// before that metadata existed; it is bounded by the fixed shard records and
/// never by compressed-block population.
public func selectCompressedPoolEvacuationVictim(
  segment: borrowing CompressedSegment
) -> CompressedPoolEvacuationVictimSelection {
  // Shard indices are contiguous, so one fixed probe distinguishes the
  // no-target one-shard geometry without scanning the shard records.
  guard segment.shardUsedBytes(1) != nil else {
    return CompressedPoolEvacuationVictimSelection(
      victim: nil, usedVictimIndex: segment.hasEvacuationVictimIndex(), shardsExamined: 0)
  }
  if segment.hasEvacuationVictimIndex() {
    return CompressedPoolEvacuationVictimSelection(
      victim: segment.evacuationVictim(), usedVictimIndex: true, shardsExamined: 0)
  }

  var shardCount = 0
  var victim = -1
  var victimFree = -1
  var shard = 0
  var examined: UInt32 = 0
  while let used = segment.shardUsedBytes(shard),
    let free = segment.shardFreeBytes(shard),
    let occupancy = segment.shardOccupancyCount(shard)
  {
    shardCount += 1
    examined += 1
    let capacity = used + free
    if occupancy != 0, capacity != 0, used <= capacity / 2, free > victimFree {
      victim = shard
      victimFree = free
    }
    shard += 1
  }
  guard shardCount > 1 else {
    return CompressedPoolEvacuationVictimSelection(
      victim: nil, usedVictimIndex: false, shardsExamined: examined)
  }
  return CompressedPoolEvacuationVictimSelection(
    victim: victim >= 0 ? victim : nil, usedVictimIndex: false, shardsExamined: examined)
}

/// True when a bounded evacuation pass may usefully continue the same victim
/// in the next serialized quantum. Only a clean full-budget pass continues:
/// moved occupants leave the victim list, so the next pass resumes with
/// unattempted occupants. A failed occupant would be reselected before them,
/// and capacity exhaustion is not cured by spinning inside one maintenance
/// step.
public func evacuationPassWorkRemains(
  _ report: CompactionPassReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 { return false }
  let effective = budget < compactionExecutionLimit() ? budget : compactionExecutionLimit()
  return report.attempted == effective && !report.exhaustedVictim
}

/// What one victim-selected evacuation pass did. `victim` is the byte shard
/// whose occupants the movement report describes. `continuationVictim` is
/// that same shard only when `evacuationPassWorkRemains` is true; otherwise
/// it is -1, telling the scheduler to clear any victim continuation it kept.
public struct EvacuationPassReport: Equatable, Sendable {
  public var victim = -1
  public var victimSelected = false
  public var victimSelectionUsedIndex = false
  public var victimSelectionShardsExamined: UInt32 = 0
  /// A caller-supplied continuation victim is not part of the pool any more.
  /// The movement pass did not run; stale continuation state must be cleared.
  public var victimMissing = false
  public var movement = CompactionPassReport()
  public var continuationVictim = -1

  public init() {}
}

/// Execute one bounded victim-shard evacuation pass. Without a continuation
/// the victim is the exact lowest-utilization occupied shard selected above;
/// with one the same victim is retained until it empties or becomes blocked,
/// so successive quanta finish one evacuation instead of chasing whichever
/// shard fragmentation made coldest in the meantime. Movement itself remains
/// `executeBestFitCompactionPass`: immutable bytes move, compressed-page
/// identities and object owners do not.
///
/// A zero budget performs no victim selection at all. An empty continued
/// victim is successful completion evidence rather than missing state: the
/// scheduler clears its continuation and pays no scan. Selection of a fresh
/// victim uses the occupied-shard heap when the pool carries one, with the
/// fixed-geometry compatibility scan only for older pool instances.
public func executeEvacuationCompactionPass(
  segment: inout CompressedSegment,
  blocks: UInt32,
  continuingVictim: Int? = nil
) -> EvacuationPassReport {
  var report = EvacuationPassReport()
  guard blocks != 0 else { return report }

  let victim: Int
  if let continuingVictim {
    guard segment.shardUsedBytes(continuingVictim) != nil,
      let occupancy = segment.shardOccupancyCount(continuingVictim)
    else {
      report.victimMissing = true
      return report
    }
    victim = continuingVictim
    report.victim = victim
    report.victimSelected = true
    if occupancy == 0 {
      report.movement.exhaustedVictim = true
      return report
    }
  } else {
    let selection = selectCompressedPoolEvacuationVictim(segment: segment)
    report.victimSelectionUsedIndex = selection.usedVictimIndex
    report.victimSelectionShardsExamined = selection.shardsExamined
    guard let selected = selection.victim else { return report }
    victim = selected
    report.victim = victim
    report.victimSelected = true
  }

  report.movement = executeBestFitCompactionPass(
    segment: &segment, victim: victim, blocks: blocks)
  if evacuationPassWorkRemains(report.movement, budget: blocks) {
    report.continuationVictim = victim
  }
  return report
}
