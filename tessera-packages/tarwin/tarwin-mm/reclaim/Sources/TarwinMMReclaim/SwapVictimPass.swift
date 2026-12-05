import TarwinMM

// Victim-ordered swap write-out in depth. Section 13.7
// writes the compressed pool's coldest *segments* to swap, and the owner-aware
// batch converts cold blocks of one segment; neither decides which segment a
// bounded pass works on when the pool holds several. This pass is that join:
// victims are attempted in the directory's exact coldest-first order, every
// victim batch receives only the pass budget still owed, victim accounting is
// republished from post-batch evidence before the next victim is chosen, and
// the whole pass never exceeds the fixed 32-block quantum however many
// segments the pool holds. Keeping the join here prevents the two composition
// mistakes a per-segment batch invites: writing whichever segment the caller
// happened to hold rather than the coldest, and ending the pass at the first
// victim's exhaustion while colder-or-equal segments still owe convertible
// memory.

/// Post-batch evidence of one victim segment. `report` is the exact bounded
/// batch outcome; the accounting fields must be the victim segment's state
/// *after* the batch, because the pass republishes them before reselecting
/// victims and stale coldness would misorder every later choice. The step
/// contract requires them to come from the same serialized segment access the
/// batch ran in, never from pre-batch snapshots.
public struct SwapVictimBatchEvidence: Equatable, Sendable {
  public var report: ObjectSwapBatchReport
  /// The victim segment's live compressed bytes after the batch.
  public var liveBytes: UInt32
  /// The victim segment's compressed page count after the batch.
  public var pageCount: UInt32
  /// Age of the victim segment's coldest live block after the batch, 255
  /// when empty — `compressedSegmentColdestAge`'s exact contract.
  public var coldestAge: UInt8
  /// Candidate selections whose bounded coordination work did not permit
  /// conversion. In swap these selections are already inside
  /// `report.attempted`, whose contract counts owner candidates selected;
  /// this separate count is coordination evidence, never extra quantum.
  public var blocked: UInt32
  /// Coordination completion or cancellation refusals after conversion work.
  /// These are invariant failures of the caller's backing-ownership join, not
  /// compressed-owner conversion failures.
  public var transferFinishRefusals: UInt32
  /// Incomplete backing transfers cancelled because their fan-out did not
  /// drain inside this quantum. Cancellation reopens admission rather than
  /// stranding users behind pressure work that may not resume.
  public var incompleteTransferCancellations: UInt32
  /// Cancellation of an incomplete backing transfer refused. This is
  /// coordination-invariant evidence and ends the pass exactly as a finish
  /// refusal does.
  public var cancellationRefusals: UInt32

  public init(
    report: ObjectSwapBatchReport, liveBytes: UInt32, pageCount: UInt32, coldestAge: UInt8,
    blocked: UInt32 = 0, transferFinishRefusals: UInt32 = 0,
    incompleteTransferCancellations: UInt32 = 0, cancellationRefusals: UInt32 = 0
  ) {
    self.report = report
    self.liveBytes = liveBytes
    self.pageCount = pageCount
    self.coldestAge = coldestAge
    self.blocked = blocked
    self.transferFinishRefusals = transferFinishRefusals
    self.incompleteTransferCancellations = incompleteTransferCancellations
    self.cancellationRefusals = cancellationRefusals
  }
}

/// The serialized port into one victim segment. Runs the owner-aware batch
/// of at most `budget` blocks against the segment the composition holds at
/// `victim`, at the pass's cold threshold, and answers the exact post-batch
/// evidence. Nil means the directory names a segment the composition does
/// not hold — a composition invariant failure, which ends the pass rather
/// than selecting victims against records that describe nothing.
public typealias SwapVictimBatchStep = (
  _ victim: Int, _ coldThreshold: UInt8, _ budget: UInt32
) -> SwapVictimBatchEvidence?

/// What one victim-ordered swap pass did. Counts span every victim the pass
/// attempted: selection and stopping are in compressed blocks because one
/// conversion is bounded by frame geometry while compressed size is
/// data-dependent.
public struct SwapVictimPassReport: Equatable, Sendable {
  /// Victim segments the pass ran a batch against, in coldest-first order.
  public var victimsAttempted: UInt32 = 0
  /// Victims whose cold convertible candidates were exhausted by their batch.
  public var victimsDrained: UInt32 = 0
  /// Owner candidates attempted across all victim batches.
  public var attempted: UInt32 = 0
  /// Compressed blocks completely converted to swap across all victims.
  public var swapped: UInt32 = 0
  /// The conversion failure that ended the pass, counting the block tarwin-mm
  /// refused. Failure is pass-global — slot, backing or owner-invariant state
  /// no colder victim can cure — so a failed batch never rotates.
  public var failed: UInt32 = 0
  /// Victim selections whose bounded revocation or backing-coordination work
  /// did not permit conversion. These are already included in `attempted`
  /// because swap counts selected owner candidates; they end the pass so one
  /// serialized quantum cannot become several revocation quanta by rotating
  /// to another victim.
  public var blocked: UInt32 = 0
  /// Coordination completion or cancellation refusals across victim batches.
  public var transferFinishRefusals: UInt32 = 0
  /// Incomplete backing transfers cancelled across victim batches when their
  /// fan-out could not drain inside the fixed quantum.
  public var incompleteTransferCancellations: UInt32 = 0
  /// Incomplete-transfer cancellation refusals across victim batches.
  public var cancellationRefusals: UInt32 = 0
  /// No victim in the pool reached the swap threshold: the rung's honest
  /// pool-wide exhaustion evidence for the ladder.
  public var exhaustedVictims: Bool = false
  /// The directory reselected a victim this pass had already attempted. With
  /// exact republished accounting that can only be zero-progress evidence —
  /// blocks cold in age that conversion will not touch — so the pass ends
  /// rather than spinning its budget on victims it cannot convert.
  public var victimRepeated: Bool = false
  /// A victim record named no live segment in the composition.
  public var victimMissing: Bool = false

  public init() {}
}

/// Execute one bounded victim-ordered swap write-out pass. At most `blocks`
/// owner candidates are selected across all victims, clamped to
/// `swapBatchExecutionLimit`: the pass quantum does not grow with the pool's
/// segment count, and larger deficits are met by repeated pressure passes
/// against fresh availability rather than by one unbounded sweep.
///
/// Ordering and rotation contract:
///
/// 1. every victim is chosen by `pickSwapVictim`, the directory's exact
///    coldest-first, utilization-tie-broken order;
/// 2. each victim batch receives the whole remaining pass budget, so a cold
///    victim is drained as far as the quantum allows before any less-cold
///    segment is touched;
/// 3. a drained victim's exact post-batch accounting and coldness are
///    republished before the next selection, so rotation never reselects a
///    victim whose coldest blocks have already left it;
/// 4. a victim is attempted at most once per pass. Because victim coldness
///    cannot decrease inside one serialized pass and batches already loop to
///    budget or exhaustion internally, reselection is zero-progress evidence
///    and ends the pass exactly rather than spinning;
/// 5. a conversion failure, coordination-blocked victim or transfer-edge
///    refusal ends the pass: slot space, backing geometry and owner
///    invariants are pass-global, while immediate victim rotation would either
///    reselect the same blockage or spend another revocation quantum in the
///    same serialized pass.
///
/// The pass never scans memory: victim selection is over the directory's
/// fixed segment records, and the per-victim work is the batch's own bounded
/// owner-index walk.
public func executeSwapVictimPass(
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32,
  step: SwapVictimBatchStep
) -> SwapVictimPassReport {
  var report = SwapVictimPassReport()
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()
  var victims = InlineArray<32, Int>(repeating: -1)
  var victimCount = 0

  while report.attempted < limit {
    guard let victim = directory.pickSwapVictim(thresholds: thresholds) else {
      report.exhaustedVictims = true
      break
    }
    var repeated = false
    for i in 0..<victimCount {
      if victims[i] == victim { repeated = true; break }
    }
    if repeated || victimCount >= 32 {
      if repeated { report.victimRepeated = true }
      break
    }
    victims[victimCount] = victim
    victimCount += 1
    report.victimsAttempted += 1

    guard let evidence = step(victim, thresholds.coldest, limit - report.attempted) else {
      report.victimMissing = true
      break
    }
    report.attempted += evidence.report.attempted
    report.swapped += evidence.report.swapped
    report.blocked += evidence.blocked
    report.transferFinishRefusals += evidence.transferFinishRefusals
    report.incompleteTransferCancellations += evidence.incompleteTransferCancellations
    report.cancellationRefusals += evidence.cancellationRefusals
    // Exact absolute republication before reselection: victim ordering reads
    // these records, and conversion changes both what the segment holds and
    // how cold what remains is.
    directory.noteStored(victim, liveBytes: evidence.liveBytes, pageCount: evidence.pageCount)
    directory.noteColdestAge(victim, age: evidence.coldestAge)

    if evidence.report.failed != 0 {
      report.failed += evidence.report.failed
      break
    }
    if evidence.blocked != 0 || evidence.transferFinishRefusals != 0
      || evidence.cancellationRefusals != 0
    { break }
    if evidence.report.exhaustedCandidates { report.victimsDrained += 1 }
  }
  return report
}

/// True when another victim pass may immediately have useful work: this pass
/// spent its whole budget on conversions, never met failure or coordination
/// blockage, and never proved the pool's cold victims exhausted. A pass that
/// ended at a repeated victim needs the object-memory state that blocks
/// conversion to change first; immediate repetition would retrace the same
/// zero-progress selection.
public func swapVictimPassWorkRemains(
  _ report: SwapVictimPassReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 || report.blocked != 0
    || report.transferFinishRefusals != 0 || report.cancellationRefusals != 0
    || report.victimRepeated || report.victimMissing
  {
    return false
  }
  let effective = budget < swapBatchExecutionLimit() ? budget : swapBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedVictims
}
