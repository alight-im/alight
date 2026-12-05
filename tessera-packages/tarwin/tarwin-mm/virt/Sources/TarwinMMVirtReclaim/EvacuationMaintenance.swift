import TarwinMM
import TarwinMMReclaim

// Background compressed-pool evacuation maintenance in depth. Recompression
// shrinks cold blocks in place and therefore has priority; what remains of
// the same fixed maintenance quantum may pack fragmented byte shards. That
// movement is deliberately not a backing handoff: RC-019 makes the byte
// position mutable while the compressed-page segment, slot and generation
// stay fixed, so object owners and translation coordination need no
// retargeting. The scheduler's own difficulty is pool-wide victim selection:
// the directory names the independent compressed segments while every such
// segment owns the exact shard index RC-020 walks. This file joins those two
// fixed scales without allocating or scanning compressed-block history.

/// Continuation state of victim-shard evacuation. Only a clean full-budget
/// quantum continues; failure, capacity exhaustion and victim completion all
/// clear the continuation because repeating them in the next serialized turn
/// would reselect the same blockage or scan work already proved absent.
public struct VirtEvacuationMaintenanceState: Equatable, Sendable {
  /// Directory segment of the unfinished victim shard, -1 while none is owed.
  public private(set) var continuationSegment = -1
  /// Byte shard inside that segment, -1 while none is owed.
  public private(set) var continuationVictim = -1

  public init() {}

  public var continuationPending: Bool {
    continuationSegment >= 0 && continuationVictim >= 0
  }

  mutating func continueVictim(segment: Int, shard: Int) {
    continuationSegment = segment
    continuationVictim = shard
  }

  mutating func clearContinuation() {
    continuationSegment = -1
    continuationVictim = -1
  }
}

/// Exact evidence of one evacuation scheduler quantum. `segment` is the
/// directory record whose compressed segment owns the byte shard named by
/// `pass.victim`; it is not itself the shard index. Counts are fixed
/// directory/geometry probes, never compressed-block or object-history scans.
public struct VirtEvacuationMaintenanceReport: Equatable, Sendable {
  /// Live directory segments examined while selecting a fresh victim.
  public var segmentsExamined: UInt32 = 0
  /// Compatibility-scan shard probes summed over those segments. Indexed
  /// pools report zero here because their victim answer is a heap root.
  public var shardProbes: UInt32 = 0
  /// The selected victim was answered by the segment's victim heap rather
  /// than by the fixed-geometry compatibility scan.
  public var usedVictimIndex = false
  /// This quantum continued the victim retained by scheduler state rather
  /// than selecting a fresh pool-wide victim.
  public var continued = false
  /// The directory or continuation named a segment the composition does not
  /// hold, or the continued victim's record is no longer live. This is an
  /// invariant failure and no movement ran for that victim.
  public var victimMissing = false
  /// Directory segment whose pool ran the movement pass, -1 before movement.
  public var segment = -1
  /// Exact victim selection and movement evidence. `pass.victim` is the byte
  /// shard and `pass.movement` is the bounded movement batch itself.
  public var pass = EvacuationPassReport()
  /// Whether the next serialized maintenance turn must continue this victim.
  public var continuationPending = false

  public init() {}
}

private struct VirtEvacuationTargetSelection {
  var segment = -1
  var victimShard = -1
  var freeBytes: UInt64 = 0
  var segmentsExamined: UInt32 = 0
  var shardProbes: UInt32 = 0
  var usedVictimIndex = false
  var victimMissing = false

  var hasVictim: Bool { segment >= 0 && victimShard >= 0 }
}

/// Select the byte shard whose evacuation repays the most storage across the
/// directory's fixed segments. The scan is over directory records only; each
/// segment's own victim answer is its indexed heap root or a scan bounded by
/// fixed shard geometry. Empty shards are already reclaimed storage and a
/// one-shard pool has no target, which `selectCompressedPoolEvacuationVictim`
/// itself proves.
private func selectVirtEvacuationTarget(
  directory: borrowing CompressedPoolDirectory,
  withPoolSegment: PoolSegmentAccess
) -> VirtEvacuationTargetSelection {
  var selection = VirtEvacuationTargetSelection()
  var bestSegment = -1
  var bestShard = -1
  var bestFree: UInt64 = 0
  var bestIndexed = false

  for index in 0..<directory.capacity {
    guard let record = directory.slotRecord(index),
      record.state == .active || record.state == .sealed,
      record.pageCount != 0
    else { continue }
    selection.segmentsExamined += 1

    var victimShard = -1
    var victimFree: UInt64 = 0
    var victimIndexed = false
    var probes: UInt32 = 0
    let accessed = withPoolSegment(index) { segment in
      let shardSelection = selectCompressedPoolEvacuationVictim(segment: segment)
      probes = shardSelection.shardsExamined
      victimIndexed = shardSelection.usedVictimIndex
      if let victim = shardSelection.victim,
        let free = segment.shardFreeBytes(victim), free >= 0
      {
        victimShard = victim
        victimFree = UInt64(free)
      }
    }
    selection.shardProbes += probes
    guard accessed else {
      selection.victimMissing = true
      selection.segment = index
      return selection
    }
    if victimShard >= 0 && (bestShard < 0 || victimFree > bestFree) {
      bestSegment = index
      bestShard = victimShard
      bestFree = victimFree
      bestIndexed = victimIndexed
    }
  }

  selection.segment = bestSegment
  selection.victimShard = bestShard
  selection.freeBytes = bestFree
  selection.usedVictimIndex = bestIndexed
  return selection
}

/// Execute one bounded victim-shard evacuation quantum, or only selection
/// evidence when no victim exists. The function never loops: a clean pass
/// that fills its budget publishes continuation state for the next serialized
/// maintenance turn, while the quantum itself remains capped by
/// `compactionExecutionLimit` however much compressed history exists.
///
/// Fresh victim selection is exact pool-wide best-repayment evidence: the
/// shard with the most free bytes among occupied shards whose utilization is
/// at or below half. Ties naturally choose the lowest directory segment
/// because strict improvement is required to replace the incumbent.
public func executeVirtEvacuationMaintenance(
  state: inout VirtEvacuationMaintenanceState,
  directory: borrowing CompressedPoolDirectory,
  blocks: UInt32,
  withPoolSegment: PoolSegmentAccess
) -> VirtEvacuationMaintenanceReport {
  var report = VirtEvacuationMaintenanceReport()
  guard blocks != 0 else { return report }

  var targetSegment = -1
  var targetShard = -1
  if state.continuationPending {
    targetSegment = state.continuationSegment
    targetShard = state.continuationVictim
    report.continued = true
    guard let record = directory.record(targetSegment),
      record.state == .active || record.state == .sealed
    else {
      report.victimMissing = true
      state.clearContinuation()
      return report
    }
  } else {
    let selection = selectVirtEvacuationTarget(
      directory: directory, withPoolSegment: withPoolSegment)
    report.segmentsExamined = selection.segmentsExamined
    report.shardProbes = selection.shardProbes
    report.usedVictimIndex = selection.usedVictimIndex
    guard !selection.victimMissing else {
      report.victimMissing = true
      report.segment = selection.segment
      return report
    }
    guard selection.hasVictim else { return report }
    targetSegment = selection.segment
    targetShard = selection.victimShard
  }

  var movement = EvacuationPassReport()
  let accessed = withPoolSegment(targetSegment) { segment in
    movement = executeEvacuationCompactionPass(
      segment: &segment, blocks: blocks, continuingVictim: targetShard)
  }
  guard accessed else {
    report.victimMissing = true
    report.segment = targetSegment
    state.clearContinuation()
    return report
  }

  report.segment = targetSegment
  report.pass = movement
  report.victimMissing = movement.victimMissing
  if movement.continuationVictim >= 0 {
    state.continueVictim(
      segment: targetSegment, shard: movement.continuationVictim)
    report.continuationPending = true
  } else {
    state.clearContinuation()
  }
  return report
}
