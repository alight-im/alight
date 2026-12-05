import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// The measured pressure pass in depth. The reclamation package owns the
// pass skeleton — aging clock, watermarks, planner, executor and escalation
// — and this target owns the four virt-joined rung mechanisms. Nothing
// joined them: a composition that wired the skeleton's step port directly
// to tarwin-mm's mechanisms would compress, evict, purge or swap backing
// whose translations were never proven gone through the director's bounded
// quanta, and one that invoked the mechanisms in any other order would lose
// the pass's correctness ordering. This file is the one composition that
// closes the ladder: availability is snapshotted from the memory owner's
// exact incremental cardinalities, aging is the atomic pool-wide epoch, and
// every rung assignment is dispatched to the virt-joined mechanism of its
// class inside the same serialized pass, so translation revocation, backing
// transfer ownership and production counting compose exactly once.

/// Snapshot the reclamation availability of one serialized memory owner.
///
/// Three of the four cardinalities are exact incremental counts the memory
/// owner maintains at mutation time: clean unpinned file-cache leases,
/// resident compression candidates, and the compressed pool's swappable
/// coldest pages. Volatile purge is different by design: discard is
/// object-granular and opportunistic, and pin, seal and write-seal state is
/// per-page, so no honest page cardinality exists without a scan of volatile
/// history. What the ladder needs from the purge rung is means evidence, not
/// a page count (decision RC-023 already assigns every productive rung the
/// whole-goal upper bound): when any volatile object still holds memory the
/// rung is reported with the largest useful candidacy, which the planner
/// caps at the pass goal exactly as it does the exact counts, and when no
/// volatile memory exists the rung is truly empty. Pinned or sealed volatile
/// memory therefore reads as present-but-blocked — retried rather than
/// escalated past, exactly the RC-013 distinction between memory the means
/// can free and memory whose means are momentarily blocked.
///
/// The volatile existence check is the object space's own volatile-class
/// scan, bounded by volatile object cardinality rather than memory history;
/// compression, eviction and swap candidacy are constant-time counter reads.
public func virtReclaimAvailability(
  space: borrowing MemoryObjectSpace,
  directory: borrowing CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  swapEnabled: Bool
) -> ReclaimAvailability {
  let volatilePresent = space.volatileReclaimCandidate() != nil
  return ReclaimAvailability(
    purgeVolatile: RungState(candidates: volatilePresent ? UInt64.max : 0),
    evictCleanFile: RungState(candidates: UInt64(space.cleanFileReclaimCandidateCount())),
    compressAnonymous: RungState(candidates: UInt64(space.compressionReclaimCandidateCount())),
    swapCompressed: RungState(candidates: directory.swappablePages(thresholds: thresholds)),
    swapEnabled: swapEnabled)
}

/// Execute one complete measured pressure pass over the real memory owner,
/// with every rung of the ladder dispatched to its virt-joined mechanism.
///
/// The pass contract is the skeleton's (aging before availability, planning
/// from the post-aging snapshot, underproduction inheritance inside the
/// serialized pass, escalation judged from refreshed evidence); what this
/// composition adds is the exact mechanism wiring:
///
/// 1. `.purgeVolatile` runs bounded object-granular volatile purge through
///    the director, with certified atomic overshoot counted exactly;
/// 2. `.evictCleanFile` runs the director-joined clean file-cache eviction
///    batch, dropping leases only after their translations are proven gone;
/// 3. `.compressAnonymous` repeats bounded compression batches with
///    revocation-first ordering until the assignment or the candidate class
///    is spent;
/// 4. `.swapCompressed` repeats victim-ordered write-out passes in the
///    directory's coldest-first order with per-conversion transfer edges.
///
/// One revocation cursor is shared by every mechanism of the pass. It is
/// pass-local state: a cursor names one backing's transfer, so reuse across
/// mechanisms is impossible by construction and nothing survives the pass.
///
/// `purgePool` is the compressed-pool segment volatile discard retires
/// compressed backing through, exactly as the unjoined purge batch requires;
/// compression and swap victim selection remain pool-wide through
/// `withPoolSegment`. `backingScratch` is caller-pinned per-page backing
/// snapshot storage for the largest volatile object the pass may select.
///
/// The pass runs entirely inside the caller's memory-owner serialization.
/// No step sleeps, allocates or re-enters the pass.
private func executeVirtPressurePassCore<H: MatchTable>(
  clock: inout AgingClock,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  swapEnabled: Bool,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  swapOutput: SwapFrameSink,
  purgePool: inout CompressedSegment,
  purgePoolSegment: Int,
  backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
  unpinFilePage: FilePageUnpin?,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  invalidate: (VirtShareEntry) -> Bool,
  runAgingEpoch: () -> Void,
  measureFreePages: () -> UInt64
) -> ReclaimPassReport {
  var revocationCursor = VirtTranslationRevocationCursor()
  // These closures are passed directly into the non-escaping pass ports and
  // run inside this one serialized invocation; none is stored. The swap
  // sink and invalidation ports cross the victim-pass composition boundary,
  // whose mechanism typealiases are escaping in name only for the duration
  // of the call, exactly as in the virt rung compositions they wrap.
  return executeMeasuredReclaimPass(
          clock: &clock, freePages: freePages, watermarks: watermarks,
          availability: {
            virtReclaimAvailability(
              space: space, directory: directory, thresholds: thresholds,
              swapEnabled: swapEnabled)
          },
          runAgingEpoch: runAgingEpoch,
          measureFreePages: measureFreePages
        ) { rung, pages in
          switch rung {
          case .purgeVolatile:
            let batch = unsafe executeVirtVolatilePurgeBatch(
              space: space, pages: pages,
              pool: &purgePool, poolSegment: purgePoolSegment,
              directory: &directory, ledger: &ledger,
              unpinFilePage: unpinFilePage,
              backingScratch: backingScratch,
              director: director, revocationCursor: &revocationCursor,
              invalidate: invalidate)
            return virtVolatilePurgeStepResult(batch, ask: pages)
          case .evictCleanFile:
            let batch = executeVirtCleanFileEvictionBatch(
              space: space, pages: pages,
              unpinFilePage: unpinFilePage,
              director: director, revocationCursor: &revocationCursor,
              invalidate: invalidate)
            return RungStepResult(produced: batch.evicted)
          case .compressAnonymous:
            let rungReport = unsafe executeVirtPoolCompressionRung(
              space: space, directory: &directory,
              coldThreshold: thresholds.cold, pages: pages,
              frameScratch: frameScratch, table: &table,
              withPoolSegment: withPoolSegment,
              director: director, revocationCursor: &revocationCursor,
              invalidate: invalidate)
            return RungStepResult(produced: rungReport.compressed)
          case .swapCompressed:
            let rungReport = unsafe executeVirtSwapVictimRung(
              space: space, directory: &directory,
              thresholds: thresholds, pages: pages,
              ledger: &ledger, key: key,
              compressedScratch: compressedScratch,
              swapOutput: swapOutput, nonceScratch: nonceScratch,
              withPoolSegment: withPoolSegment,
              director: director, revocationCursor: &revocationCursor,
              invalidate: invalidate)
            return RungStepResult(produced: rungReport.swapped)
          case .exhausted:
            return RungStepResult(produced: 0)
          }
        }
}

/// Execute one complete measured pressure pass over the real memory owner,
/// with every rung of the ladder dispatched to its virt-joined mechanism.
/// This entry point owns reclamation only; compositions that also run
/// background LZ4-to-zstd maintenance use `executeVirtPressureMaintenancePass`
/// so both consumers share one physical aging epoch.
public func executeVirtPressurePass<H: MatchTable>(
  clock: inout AgingClock,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  swapEnabled: Bool,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  swapOutput: SwapFrameSink,
  purgePool: inout CompressedSegment,
  purgePoolSegment: Int,
  backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
  unpinFilePage: FilePageUnpin?,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  invalidate: (VirtShareEntry) -> Bool,
  measureFreePages: () -> UInt64
) -> ReclaimPassReport {
  executeVirtPressurePassCore(
    clock: &clock, freePages: freePages, watermarks: watermarks,
    swapEnabled: swapEnabled, space: space, directory: &directory,
    thresholds: thresholds, frameScratch: frameScratch,
    compressedScratch: compressedScratch, nonceScratch: nonceScratch,
    table: &table, ledger: &ledger, key: key, swapOutput: swapOutput,
    purgePool: &purgePool, purgePoolSegment: purgePoolSegment,
    backingScratch: backingScratch, unpinFilePage: unpinFilePage,
    withPoolSegment: withPoolSegment, director: director,
    invalidate: invalidate,
    runAgingEpoch: {
      _ = executePoolAgingEpoch(
        space: space, directory: &directory, withPoolSegment: withPoolSegment)
    },
    measureFreePages: measureFreePages)
}

/// State of one unified pressure/recompression maintenance composition. The
/// aging clock is readable but not externally advanceable, and the
/// recompression scheduler is not public at all: no caller can inject an
/// aging notice that would run after reclamation availability was already
/// snapshotted. Aging epochs therefore have exactly one owner — this state's
/// pressure-pass clock — while full conversion quanta still continue through
/// the recompression scheduler's bounded continuation rule.
public struct VirtPressureMaintenanceState {
  var clockStorage = AgingClock()
  var recompression = VirtRecompressionMaintenanceState()

  /// A snapshot of the pressure aging clock. It is intentionally a
  /// getter-only copy: callers may inspect epoch evidence but cannot advance
  /// or reset the clock outside the serialized maintenance pass.
  public var clock: AgingClock { clockStorage }

  public init() {}

  /// Whether the last recompression quantum spent its whole conversion budget
  /// without proving the pool's victims exhausted. Aging notices are transient
  /// inside the serialized pass and never visible as separate public state.
  public var recompressionContinuationPending: Bool {
    recompression.continuationPending
  }
}

/// What one unified pressure-thread maintenance turn did. `reclaim` is the
/// measured ladder pass. `recompression` is nil only when that turn neither
/// opened an aging epoch nor owed continuation; when it is present its cause
/// distinguishes first aging-caused maintenance from continuation that
/// deliberately performs no second aging epoch.
public struct VirtPressureMaintenanceReport {
  public var reclaim: ReclaimPassReport
  public var recompression: VirtRecompressionMaintenanceReport?

  public init(
    reclaim: ReclaimPassReport,
    recompression: VirtRecompressionMaintenanceReport?
  ) {
    self.reclaim = reclaim
    self.recompression = recompression
  }
}

/// Execute one pressure-thread turn whose reclamation pass and background
/// recompression share the same physical aging epoch.
///
/// This composition closes the ordering gap between the two virt-owned memory
/// maintenance pieces. When the pass clock opens an epoch, the pool-wide
/// resident+compressed aging join runs once inside the measured pass, before
/// availability is snapshotted. That same aging report is then consumed by
/// victim-ordered recompression after reclamation has had its bounded chance;
/// recompression never halves ages a second time for the epoch it shares. A
/// full clean conversion quantum still continues on a later turn, and that
/// continuation performs victim work without aging because time did not
/// advance merely because conversion budget was spent. The compression frame
/// scratch is reused only after the measured pass has returned, so the two
/// mechanisms never share live scratch storage.
///
/// The recompression quantum is intentionally after reclamation, matching the
/// pressure ordering: purge/evict/compress/swap answer the current deficit
/// first, while background codec improvement spends only the remaining
/// serialized turn. Every quantum remains bounded and no step sleeps, allocates
/// or re-enters the memory owner.
public func executeVirtPressureMaintenancePass<H: MatchTable>(
  state: inout VirtPressureMaintenanceState,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  swapEnabled: Bool,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  swapOutput: SwapFrameSink,
  purgePool: inout CompressedSegment,
  purgePoolSegment: Int,
  backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
  unpinFilePage: FilePageUnpin?,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool,
  recompressionWorkspace: inout ZstdWorkspace,
  recompressionBlocks: UInt32 = compactorPassBudget(),
  measureFreePages: () -> UInt64
) -> VirtPressureMaintenanceReport {
  // Work on local copies of the state's two halves while their non-escaping
  // closures are live. Swift's dynamic exclusivity enforcement cannot prove
  // that a pass-long inout access to `state.clock` and the aging closure's
  // mutation of `state.recompression` are disjoint through the outer inout,
  // and the split also makes the exact serialization boundary explicit.
  var clock = state.clockStorage
  var recompressionState = state.recompression
  var sharedAging: PoolCompressedAgingReport? = nil
  let reclaim = executeVirtPressurePassCore(
    clock: &clock, freePages: freePages, watermarks: watermarks,
    swapEnabled: swapEnabled, space: space, directory: &directory,
    thresholds: thresholds, frameScratch: frameScratch,
    compressedScratch: compressedScratch, nonceScratch: nonceScratch,
    table: &table, ledger: &ledger, key: key, swapOutput: swapOutput,
    purgePool: &purgePool, purgePoolSegment: purgePoolSegment,
    backingScratch: backingScratch, unpinFilePage: unpinFilePage,
    withPoolSegment: withPoolSegment, director: director,
    invalidate: invalidate,
    runAgingEpoch: {
      recompressionState.noteAgingEpoch()
      sharedAging = executePoolAgingEpoch(
        space: space, directory: &directory, withPoolSegment: withPoolSegment)
    },
    measureFreePages: measureFreePages)

  let recompression = executeVirtRecompressionMaintenanceWithAging(
    state: &recompressionState, space: space, directory: &directory,
    thresholds: thresholds, blocks: recompressionBlocks,
    scratch: frameScratch, table: &table, workspace: &recompressionWorkspace,
    withPoolSegment: withPoolSegment, director: director,
    revocationCursor: &revocationCursor, invalidate: invalidate,
    preaged: sharedAging)
  state.clockStorage = clock
  state.recompression = recompressionState
  return VirtPressureMaintenanceReport(
    reclaim: reclaim, recompression: recompression)
}
