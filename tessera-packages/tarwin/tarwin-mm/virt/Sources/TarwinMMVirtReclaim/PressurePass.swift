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
          runAgingEpoch: {
            _ = executePoolAgingEpoch(
              space: space, directory: &directory, withPoolSegment: withPoolSegment)
          },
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
