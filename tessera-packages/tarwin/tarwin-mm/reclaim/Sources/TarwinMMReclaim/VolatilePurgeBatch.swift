import TarwinMM

// Volatile-purge execution in depth. tarwin-mm owns the volatile-object index
// and the all-or-nothing discard mechanism; the pressure ladder assigns a
// number of pages to the purge rung. This executor turns that assignment into
// a bounded walk of indexed volatile objects. Its stopping discipline is the
// same as the other reclaim batches: a successful discard removes the object
// from candidacy and is progress, while a revocation or discard refusal stops
// the batch rather than reselecting one still-blocked object for the rest of
// the pass.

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
  /// Selected objects whose translation revocation refused. Such a refusal is
  /// a batch boundary because the public candidate interface has no cursor
  /// past the same indexed head.
  public var revocationRefusals: UInt64 = 0
  /// Selected objects whose pinned, sealed or backing state refused discard
  /// after revocation. The object remains volatile and may become discardable
  /// when that state changes.
  public var discardRefusals: UInt64 = 0
  /// No indexed volatile object with reclaimable backing remained.
  public var exhaustedCandidates: Bool = false
  /// Candidates existed, or may still exist, but the batch could not produce
  /// from the selected head in this pass. Immediate repetition would reselect
  /// the same evidence rather than reclaim different memory.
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
/// Failure deliberately stops instead of rotating or reimplementing object
/// policy here: candidate rotation is part of the memory object's index, and a
/// duplicate policy in the executor would make the two disagree under pressure.
///
/// Compressed-pool accounting is republished as absolute totals after the
/// batch. Volatile discard can retire compressed blocks as well as resident
/// frames, and absolute publication keeps the directory exact even when a
/// later object in the batch refuses after earlier compressed blocks were
/// dropped.
public func executeVolatilePurgeBatch(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pool: inout CompressedSegment,
  poolSegment: Int,
  directory: inout CompressedPoolDirectory,
  ledger: inout SwapLedger,
  unpinFilePage: FilePageUnpin?,
  revokeTranslations: PageTranslationRevoke
) -> VolatilePurgeBatchReport {
  var report = VolatilePurgeBatchReport()
  while report.pagesDiscarded < pages {
    guard let candidate = space.volatileReclaimCandidate() else {
      report.exhaustedCandidates = true
      break
    }
    report.objectsAttempted += 1
    guard let info = space.info(candidate) else {
      // A candidate handle is minted by the object space itself, so a stale
      // handle here is an object-index invariant failure. It is still a
      // batch boundary: retrying would select the same head forever.
      report.discardRefusals += 1
      report.blocked = true
      break
    }
    guard revokeTranslations(candidate, 0..<info.pages) else {
      report.revocationRefusals += 1
      report.blocked = true
      break
    }
    let discarded = space.discardVolatile(
      candidate, compressedPool: &pool, swapLedger: &ledger,
      unpinFilePage: unpinFilePage)
    guard discarded != 0 else {
      report.discardRefusals += 1
      report.blocked = true
      break
    }
    report.objectsDiscarded += 1
    report.pagesDiscarded += UInt64(discarded)
  }
  _ = noteCompressedSegmentAccounting(
    directory: &directory, segmentIndex: poolSegment, segment: pool)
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
/// this batch produced the whole assignment, did not stop at a refusal, and
/// did not prove the indexed class empty. A blocked batch needs changed pin,
/// translation or backing state before retrying; re-entering it now would
/// select the same volatile head again.
public func volatilePurgeBatchWorkRemains(
  _ report: VolatilePurgeBatchReport, budget: UInt64
) -> Bool {
  budget != 0 && report.pagesDiscarded >= budget && !report.blocked
    && !report.exhaustedCandidates
}
