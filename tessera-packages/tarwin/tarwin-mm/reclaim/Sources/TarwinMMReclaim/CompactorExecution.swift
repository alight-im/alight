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
public struct CompactionPassReport: Equatable {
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
/// is the fullest shard whose packed free tail still fits the block — best
/// fit — so evacuation packs compressed bytes instead of spreading them back
/// across the pool. Occupancy-list capacity is part of fitness: tarwin-mm's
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
    if shard != victim, free >= needed, free < targetFree, occupancy < 64 {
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
public func executeBestFitCompactionPass(
  segment: inout CompressedSegment,
  victim: Int,
  blocks: UInt32
) -> CompactionPassReport {
  var report = CompactionPassReport()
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
    guard let target = pickCompactionTarget(
      segment: segment, victim: victim, blockBytes: candidate.storedBytes)
    else {
      report.failed += 1
      report.targetExhausted = true
      continue
    }
    if segment.moveCompressedBlock(candidate, toShard: target) {
      report.moved += 1
      report.bytesMoved += candidate.storedBytes
    } else {
      report.failed += 1
    }
  }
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
