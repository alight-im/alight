import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Background-recompression maintenance in depth. The victim pass already
// knows how to spend one bounded owner-conversion quantum; it deliberately
// does not know when the pressure thread may spend another one. That ordering
// is itself memory-maintenance correctness: an aging epoch must run before
// the first victim selection whose coldness evidence it changes, while a
// quantum that ended only because it spent all 32 conversions still has
// coldest-first work proved present and must continue immediately rather
// than waiting for time to manufacture another epoch. This file owns that
// small scheduler state. Every quantum remains bounded and serialized; the
// continuation bit is a request for the next pressure-thread turn, never a
// loop inside the memory owner.

/// Why one maintenance quantum ran.
public enum VirtRecompressionMaintenanceCause: UInt8, Equatable, Sendable {
  /// A timer-owned aging epoch was consumed and aged both resident and
  /// compressed memory before victim selection.
  case agingEpoch = 1
  /// The previous quantum spent its whole conversion budget without proving
  /// the pool's recompression victims exhausted, so this turn continued that
  /// already-established work without aging memory again.
  case continuation = 2
}

/// Scheduler state of virt-joined background recompression. Aging notices
/// are counted rather than coalesced into a boolean: every timer tick is an
/// epoch the memory owner owes, while a full conversion quantum independently
/// owes immediate continuation. The state is fixed inline storage and carries
/// no victim identity; exact post-batch republication lets the next quantum
/// reselect the current coldest victim instead of freezing stale evidence.
public struct VirtRecompressionMaintenanceState: Equatable, Sendable {
  private var agingEpochs: UInt64 = 0
  /// Whether the last completed quantum spent its whole budget without
  /// failure, blockage or victim exhaustion. The pressure thread reads this
  /// as permission to run the next bounded quantum before another aging tick.
  public private(set) var continuationPending = false

  public init() {}

  /// Aging epochs counted but not yet consumed, saturating rather than
  /// wrapping. Each tick remains distinct evidence because aging is time
  /// passing; dropping one would make coldness younger than the machine is.
  public var pendingAgingEpochs: UInt64 { agingEpochs }

  /// True when either an aging epoch or immediate conversion continuation is
  /// owed. This is scheduler evidence only; it performs no memory-owner work.
  public var workPending: Bool {
    agingEpochs != 0 || continuationPending
  }

  /// Record one timer-owned aging epoch. Arithmetic saturates: a machine
  /// cannot wrap time backwards, and the saturated count remains honestly
  /// nonzero rather than collapsing a long backlog into no work.
  public mutating func noteAgingEpoch() {
    if agingEpochs != UInt64.max { agingEpochs += 1 }
  }

  /// Consume the work due for one serialized turn. Aging wins when both are
  /// pending because victim selection must read the newest coldness evidence;
  /// the old continuation is then recomputed from the post-aging quantum rather
  /// than preserved as stale evidence. Otherwise a pending continuation runs
  /// without aging, which is exactly the behavior that keeps a full quantum
  /// proportional to conversion work rather than timer cadence.
  mutating func beginPass() -> VirtRecompressionMaintenanceCause? {
    if agingEpochs != 0 {
      agingEpochs -= 1
      continuationPending = false
      return .agingEpoch
    }
    if continuationPending {
      continuationPending = false
      return .continuation
    }
    return nil
  }

  mutating func finishPass(workRemains: Bool) {
    continuationPending = workRemains
  }
}

/// What one background-recompression maintenance turn did. `aging` is present
/// only for an aging-caused turn. `ranVictimPass` is false only when aging
/// itself proved the pool composition incomplete; recompression then fails
/// closed because victim selection would otherwise consume coldness evidence
/// from a partial epoch.
public struct VirtRecompressionMaintenanceReport: Equatable, Sendable {
  public var cause: VirtRecompressionMaintenanceCause
  public var aging: PoolCompressedAgingReport?
  public var ranVictimPass = false
  public var pass = RecompressionVictimPassReport()
  /// Whether the caller must offer the next serialized turn immediately.
  /// This is recomputed only from the victim quantum that actually ran.
  public var continuationPending = false

  public init(
    cause: VirtRecompressionMaintenanceCause,
    aging: PoolCompressedAgingReport?
  ) {
    self.cause = cause
    self.aging = aging
  }
}

/// Execute one due background-recompression maintenance turn, or nil when the
/// state owes neither aging nor continuation. The function is deliberately one
/// quantum, never a loop: a machine with more than 32 convertible blocks runs
/// the next 32-owner quantum on the next pressure-thread turn, so faults and
/// allocation work never wait behind maintenance proportional to compressed
/// history.
///
/// Ordering contract:
///
/// 1. a consumed aging notice first runs the complete resident+pool aging
///    epoch, refreshing the directory's codec-specific victim evidence;
/// 2. victim selection and owner conversion remain
///    `executeVirtRecompressionVictimPass`, including bounded translation
///    revocation and exact backing-epoch completion;
/// 3. only a full clean quantum sets `continuationPending`, so conversion
///    debt continues without waiting for another aging epoch while failure,
///    coordination blockage, missing storage and proven exhaustion all stop
///    immediate repetition;
/// 4. if pool aging names a segment the composition does not hold, no victim
///    pass runs. Aging already performed cannot be rolled back, but using its
///    partial directory evidence for mutation would hide the invariant break.
func executeVirtRecompressionMaintenanceWithAging<H: MatchTable>(
  state: inout VirtRecompressionMaintenanceState,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32 = compactorPassBudget(),
  scratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  workspace: inout ZstdWorkspace,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool,
  preaged: PoolCompressedAgingReport?
) -> VirtRecompressionMaintenanceReport? {
  guard let cause = state.beginPass() else { return nil }
  var aging: PoolCompressedAgingReport? = nil
  if cause == .agingEpoch {
    aging = preaged ?? executePoolAgingEpoch(
      space: space, directory: &directory, withPoolSegment: withPoolSegment)
  }
  var report = VirtRecompressionMaintenanceReport(cause: cause, aging: aging)
  if aging?.segmentMissing == true {
    state.finishPass(workRemains: false)
    return report
  }

  report.pass = unsafe executeVirtRecompressionVictimPass(
    space: space, directory: &directory, thresholds: thresholds,
    blocks: blocks, scratch: scratch, table: &table, workspace: &workspace,
    withPoolSegment: withPoolSegment, director: director,
    revocationCursor: &revocationCursor, invalidate: invalidate)
  report.ranVictimPass = true
  let workRemains = recompressionVictimPassWorkRemains(report.pass, budget: blocks)
  state.finishPass(workRemains: workRemains)
  report.continuationPending = workRemains
  return report
}

/// Execute one due background-recompression maintenance turn, or nil when the
/// state owes neither aging nor continuation. This is the independent-entry
/// form: consuming an aging notice performs the physical resident+pool aging
/// epoch here. The pressure-maintenance composition uses the internal
/// pre-aged form above so one clock-opened epoch is shared with reclamation
/// availability rather than halved once for the ladder and again for victim
/// selection.
public func executeVirtRecompressionMaintenance<H: MatchTable>(
  state: inout VirtRecompressionMaintenanceState,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32 = compactorPassBudget(),
  scratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  workspace: inout ZstdWorkspace,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtRecompressionMaintenanceReport? {
  unsafe executeVirtRecompressionMaintenanceWithAging(
    state: &state, space: space, directory: &directory, thresholds: thresholds,
    blocks: blocks, scratch: scratch, table: &table, workspace: &workspace,
    withPoolSegment: withPoolSegment, director: director,
    revocationCursor: &revocationCursor, invalidate: invalidate, preaged: nil)
}
