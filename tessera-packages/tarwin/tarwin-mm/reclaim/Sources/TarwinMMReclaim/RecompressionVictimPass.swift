import TarwinMM

// Victim-ordered background recompression in depth. The directory knows which
// fixed segment holds the coldest reclaim-path LZ4 block; the owner-aware batch
// knows how to convert that segment's cold blocks through object memory. This
// pass is the join: victims are attempted coldest-first, every victim receives
// only the pass budget still owed, and codec-specific aging evidence is
// republished before the next victim is selected. Without that join a drained
// or zstd-only victim would remain the directory's apparent recompression
// candidate until the next aging epoch, sending every idle pass back to work
// that no longer exists.

/// Post-batch evidence of one recompression victim. The accounting fields are
/// read in the same serialized segment access as the batch, after conversion:
/// victim selection consumes them before touching another segment.
public struct RecompressionVictimBatchEvidence: Equatable, Sendable {
  public var report: ObjectRecompressionBatchReport
  public var liveBytes: UInt32
  public var pageCount: UInt32
  /// Coldest live block of either codec, for swap ordering.
  public var coldestAge: UInt8
  /// Coldest live reclaim-path LZ4 block, 255 when the victim has none left.
  public var coldestLZ4Age: UInt8

  /// Coordination-blocked candidates within the batch. Kept outside
  /// `ObjectRecompressionBatchReport` because that report counts only exact
  /// owner conversion attempts.
  public var blocked: UInt32
  /// Coordination completion or cancellation refusals after conversion work.
  /// These are invariant failures of the caller's backing-ownership join, not
  /// compressed-owner conversion failures.
  public var transferFinishRefusals: UInt32

  public init(
    report: ObjectRecompressionBatchReport, liveBytes: UInt32, pageCount: UInt32,
    coldestAge: UInt8, coldestLZ4Age: UInt8, blocked: UInt32 = 0,
    transferFinishRefusals: UInt32 = 0
  ) {
    self.report = report
    self.blocked = blocked
    self.transferFinishRefusals = transferFinishRefusals
    self.liveBytes = liveBytes
    self.pageCount = pageCount
    self.coldestAge = coldestAge
    self.coldestLZ4Age = coldestLZ4Age
  }
}

/// Serialized port into one victim segment. It runs the owner-aware batch of
/// at most `budget` owner conversions at the pass cold threshold and answers
/// the victim's exact post-batch evidence. Nil means the directory named a
/// segment the composition does not hold: invariant failure, not exhaustion.
public typealias RecompressionVictimBatchStep = (
  _ victim: Int, _ coldThreshold: UInt8, _ budget: UInt32
) -> RecompressionVictimBatchEvidence?

/// What one victim-ordered recompression pass did across the fixed pool.
public struct RecompressionVictimPassReport: Equatable, Sendable {
  public var victimsAttempted: UInt32 = 0
  public var victimsDrained: UInt32 = 0
  public var attempted: UInt32 = 0
  public var recompressed: UInt32 = 0
  public var failed: UInt32 = 0
  /// Victim selections that performed coordination work but were not allowed
  /// to run conversion in their bounded batch. These consume the serialized
  /// quantum even though they are not owner conversion attempts.
  public var blocked: UInt32 = 0
  /// Coordination completion or cancellation refusals across victim batches.
  public var transferFinishRefusals: UInt32 = 0
  /// No memory-resident segment reached the LZ4 recompression threshold.
  public var exhaustedVictims: Bool = false
  /// Victim selection returned a segment this pass already attempted. With
  /// exact post-batch republication that is zero-progress evidence, so the
  /// pass stops rather than spinning its fixed quantum on the same victim.
  public var victimRepeated: Bool = false
  public var victimMissing: Bool = false

  public init() {}
}

/// Execute one bounded pool-wide background recompression pass. At most
/// `blocks` victim candidates spend conversion or coordination work across
/// all victims, clamped to `recompressionExecutionLimit`: idle maintenance
/// never grows its serialized quantum with the number of pool segments.
///
/// Ordering contract:
///
/// 1. every victim comes from `pickRecompressionVictim`, the directory's
///    codec-specific coldest-first fixed-record selection;
/// 2. each victim batch receives the whole remaining pass budget;
/// 3. absolute occupancy and both coldness summaries are republished before
///    reselection, so a victim whose LZ4 storage was drained cannot be chosen
///    again merely because its zstd or already-converted blocks remain cold;
/// 4. a victim is attempted at most once per pass. Reappearance after exact
///    republication is zero-progress evidence rather than useful work;
/// 5. a conversion failure or coordination-blocked victim ends the pass:
///    immediate reselection would either repeat the same failure or spend
///    another revocation quantum against unchanged backing state.
public func executeRecompressionVictimPass(
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32,
  step: RecompressionVictimBatchStep
) -> RecompressionVictimPassReport {
  var report = RecompressionVictimPassReport()
  let limit = blocks < recompressionExecutionLimit() ? blocks : recompressionExecutionLimit()
  var victims = InlineArray<32, Int>(repeating: -1)
  var victimCount = 0

  while report.attempted + report.blocked < limit {
    guard let victim = directory.pickRecompressionVictim(thresholds: thresholds) else {
      report.exhaustedVictims = true
      break
    }
    var repeated = false
    for i in 0..<victimCount where victims[i] == victim {
      repeated = true
    }
    if repeated || victimCount >= 32 {
      if repeated { report.victimRepeated = true }
      break
    }
    victims[victimCount] = victim
    victimCount += 1
    report.victimsAttempted += 1

    let spent = report.attempted + report.blocked
    guard let evidence = step(victim, thresholds.coldest, limit - spent) else {
      report.victimMissing = true
      break
    }
    report.attempted += evidence.report.attempted
    report.recompressed += evidence.report.recompressed
    report.blocked += evidence.blocked
    report.transferFinishRefusals += evidence.transferFinishRefusals
    directory.noteStored(victim, liveBytes: evidence.liveBytes, pageCount: evidence.pageCount)
    directory.noteColdestAge(victim, age: evidence.coldestAge)
    directory.noteColdestLZ4Age(victim, age: evidence.coldestLZ4Age)

    if evidence.report.failed != 0 {
      report.failed += evidence.report.failed
      break
    }
    if evidence.blocked != 0 || evidence.transferFinishRefusals != 0 { break }
    if evidence.report.exhaustedCandidates { report.victimsDrained += 1 }
  }
  return report
}

/// True when another victim pass may immediately have useful work: this pass
/// spent its whole conversion budget without failure, missing storage or
/// proving the pool's LZ4 victims exhausted. Repetition after a repeated or
/// missing victim requires the composition invariant blocking progress to
/// change first.
public func recompressionVictimPassWorkRemains(
  _ report: RecompressionVictimPassReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 || report.blocked != 0
    || report.transferFinishRefusals != 0 || report.victimRepeated || report.victimMissing
  {
    return false
  }
  let effective = budget < recompressionExecutionLimit() ? budget : recompressionExecutionLimit()
  return report.attempted + report.blocked == effective && !report.exhaustedVictims
}
