import TarwinMM

// Volatile-purge execution in depth. tarwin-mm owns the volatile-object index
// and the all-or-nothing discard mechanism; the pressure ladder assigns a
// number of pages to the purge rung. This executor turns that assignment into
// a bounded walk of indexed volatile objects. Its stopping discipline is the
// same as the other reclaim batches: a successful discard removes the object
// from candidacy and is progress, while a revocation or discard refusal rotates
// the blocked object behind the rest of the indexed class. Rotation is part of
// the memory-object index and the batch caps selected objects, so starvation
// avoidance never becomes a scan of the machine's volatile population.

/// Maximum objects one volatile-purge quantum may select. Volatile loss is
/// object-granular, so a page assignment alone cannot bound the number of
/// object mutations when objects are small. The fixed object bound matches
/// the other reclaim mechanisms: a pressure pass never holds serialized
/// memory for work proportional to the machine's volatile-object population.
public func volatilePurgeBatchExecutionLimit() -> UInt32 { volatileReclaimObjectQuantum() }

/// What one volatile-purge batch did. Counts are exact mechanism outcomes:
/// objects are the unit of selection because volatile contents survive or are
/// lost as one object, while pages are the unit the ladder owes.
public struct VolatilePurgeBatchReport: Equatable, Sendable {
  /// Indexed volatile objects selected for reclamation.
  public var objectsAttempted: UInt64 = 0
  /// Objects whose volatile backing was discarded after translation revocation.
  public var objectsDiscarded: UInt64 = 0
  /// Resident, compressed, swapped and file-cache pages whose backing the
  /// batch released. This may exceed the assignment by less than one object:
  /// volatile loss is object-granular, and a page range cannot be partly lost
  /// without violating the object's survival result.
  public var pagesDiscarded: UInt64 = 0
  /// Selected objects whose translation revocation refused. The victim rotates
  /// behind the rest of the indexed class; these are blocked means, not absent
  /// means.
  public var revocationRefusals: UInt64 = 0
  /// Selected objects whose pinned, sealed or backing state refused discard
  /// after revocation. The object remains volatile and may become discardable
  /// when that state changes.
  public var discardRefusals: UInt64 = 0
  /// No indexed volatile object with reclaimable backing remained.
  public var exhaustedCandidates: Bool = false
  /// Candidates existed, but every object the bounded quantum could select
  /// refused or the object index contradicted itself. No backing was produced,
  /// so immediate repetition would measure the same blocked means.
  public var blocked: Bool = false

  public init() {}
}

/// Execute the volatile-purge rung for at most `pages` owed pages. Every
/// object is revoked over its whole page range before any backing is dropped:
/// resident frames are about to be reused, compressed and swapped copies are
/// about to be retired, and clean file leases are about to return to the
/// pager. Only after that proof does tarwin-mm's object-granular volatile
/// discard run, with the compressed pool and swap ledger present so volatile
/// objects in every backing state can be reclaimed rather than skipped.
///
/// The batch never scans nonvolatile object history. `volatileReclaimCandidate`
/// is tarwin-mm's intrusive volatile class; a successful discard unlinks the
/// object when its backing is gone, so repeating selection is exact progress.
/// Refused candidates rotate through the memory object's own intrusive list;
/// the executor reimplements no eligibility policy and never scans pages merely
/// to choose a victim. Because rotation is constant-time and the object quantum
/// is fixed, one pinned or unavailable object cannot starve the rest of the
/// class and the scan never costs the machine's volatile-object population.
///
/// Compressed-pool accounting is republished as absolute totals after the
/// batch. Volatile discard can retire compressed blocks as well as resident
/// frames, and absolute publication keeps the directory exact even when a
/// later object in the batch refuses after earlier compressed blocks were
/// dropped. The supplied pool remains the legacy primary; when a population
/// is present, each compressed reference is discarded through the exact
/// segment identity that issued it rather than through pool position.
public func executeVolatilePurgeBatch(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pool: inout CompressedSegment,
  poolSegment: Int,
  directory: inout CompressedPoolDirectory,
  ledger: inout SwapLedger,
  compressedPools population: CompressedPoolReferences? = nil,
  unpinFilePage: FilePageUnpin?,
  revokeTranslations: PageTranslationRevoke
) -> VolatilePurgeBatchReport {
  var report = VolatilePurgeBatchReport()
  let indexedObjects = UInt64(space.volatileReclaimCandidateCount())
  let mechanismLimit = UInt64(volatilePurgeBatchExecutionLimit())
  let objectLimit = indexedObjects < mechanismLimit ? indexedObjects : mechanismLimit
  report.exhaustedCandidates = indexedObjects == 0
  var invariantFailure = false
  while report.pagesDiscarded < pages && report.objectsAttempted < objectLimit {
    guard let candidate = space.volatileReclaimCandidate() else {
      report.exhaustedCandidates = true
      break
    }
    report.objectsAttempted += 1
    guard let info = space.info(candidate) else {
      // A candidate handle is minted by the object space itself, so a stale
      // handle here is an object-index invariant failure. Rotation cannot
      // repair that contradiction, so the batch stops at the boundary.
      report.discardRefusals += 1
      invariantFailure = true
      break
    }
    guard revokeTranslations(candidate, 0..<info.pages) else {
      report.revocationRefusals += 1
      if space.volatileReclaimCandidateCount() > 1,
        !space.rotateVolatileReclaimCandidate()
      {
        invariantFailure = true
        break
      }
      continue
    }
    let discarded = space.discardVolatile(
      candidate, compressedPool: &pool, swapLedger: &ledger,
      unpinFilePage: unpinFilePage, compressedPools: population)
    guard discarded != 0 else {
      report.discardRefusals += 1
      if space.volatileReclaimCandidateCount() > 1,
        !space.rotateVolatileReclaimCandidate()
      {
        invariantFailure = true
        break
      }
      continue
    }
    report.objectsDiscarded += 1
    report.pagesDiscarded += UInt64(discarded)
  }
  report.exhaustedCandidates = report.exhaustedCandidates
    || (report.objectsDiscarded != 0 && space.volatileReclaimCandidate() == nil)
  report.blocked = invariantFailure
    || (report.objectsDiscarded == 0
      && (report.revocationRefusals != 0 || report.discardRefusals != 0))
  _ = noteCompressedSegmentAccounting(
    directory: &directory, segmentIndex: poolSegment, segment: pool)
  if let population {
    let primaryIdentity = pool.identity
    for index in population.indices {
      guard let reference = population.reference(index) else { continue }
      let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
      guard unsafe segment.pointee.identity != primaryIdentity else { continue }  // Invariant: population records name caller-pinned segment storage for the batch.
      _ = unsafe noteCompressedSegmentAccounting(
        directory: &directory, segmentIndex: reference.directoryIndex,
        segment: segment.pointee)  // Invariant: same caller-pinned segment lifetime; accounting reads its maintained totals.
    }
  }
  return report
}

/// Convert one volatile-purge batch into measured rung production. The batch
/// never starts another object once its page count has crossed the assignment,
/// so every page above `ask` belongs to the indivisible object that crossed it.
/// Certifying exactly that excess lets the measured plan stop instead of
/// treating the object's real production as mechanism overreporting.
public func volatilePurgeStepResult(
  _ report: VolatilePurgeBatchReport, ask: UInt64
) -> RungStepResult {
  let overshoot = report.pagesDiscarded > ask ? report.pagesDiscarded - ask : 0
  return RungStepResult(produced: report.pagesDiscarded, atomicOvershoot: overshoot)
}

/// True when another volatile-purge batch may immediately have useful work:
/// this batch produced the whole assignment or filled its object quantum, did
/// not prove that every selected means was blocked, and did not prove the
/// indexed class empty. A fully blocked batch needs changed pin, translation
/// or backing state before retrying.
public func volatilePurgeBatchWorkRemains(
  _ report: VolatilePurgeBatchReport, budget: UInt64
) -> Bool {
  let quantumFilled = report.objectsAttempted >= UInt64(volatilePurgeBatchExecutionLimit())
  return budget != 0 && (report.pagesDiscarded >= budget || quantumFilled) && !report.blocked
    && !report.exhaustedCandidates
}
