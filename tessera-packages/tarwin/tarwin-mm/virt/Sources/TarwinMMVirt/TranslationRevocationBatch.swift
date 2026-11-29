// Bounded translation revocation in depth. The reverse index can enumerate
// a backing page's consumers, but invalidating one inside that enumeration
// would mutate the chain being walked, while collecting consumers in ordinary
// memory would allocate under the memory lock. This executor splits the two
// phases exactly: first it copies at most 32 exact target records into fixed
// inline storage without mutating the index, then the translation owner
// invalidates those snapshots and each successful invalidation is completed
// against the ledger. Repeated bounded batches drain large sharing fan-out
// without rescanning completed consumers or making one revocation quantum
// proportional to all backing history.

/// The most translations one revocation batch attempts. Thirty-two is the
/// same fixed memory-owner quantum as compression, compaction and swap: one
/// invalidation is bounded architecture or IOMMU work, and larger fan-out is
/// drained by repeated serialized batches rather than one unbounded critical
/// section.
public func translationRevocationBatchLimit() -> UInt32 { 32 }

/// What one bounded translation-revocation batch did. The fixed target
/// snapshots are evidence of exactly which translations were selected before
/// any removal mutated the reverse index. Counts are translations, not pages
/// of backing history: a clone-shared frame may have consumers in several
/// objects and every one is its own invalidation and consumer-count unit.
public struct VirtTranslationRevocationBatchReport {
  /// Target snapshots copied before mutation began, up to the fixed batch
  /// limit.
  public private(set) var targetCount = 0
  /// Targets whose invalidation was attempted. A refused invalidation is
  /// counted here and in `failed`.
  public var attempted: UInt32 = 0
  /// Targets the translation owner acknowledged as invalidated.
  public var invalidated: UInt32 = 0
  /// Acknowledged targets whose reverse-index relation and backing consumer
  /// count were both removed.
  public var completed: UInt32 = 0
  /// The target at which the batch stopped because invalidation or completion
  /// refused it. Since execution stops at the first refusal this is zero or
  /// one; the count form matches the other memory-owner batch reports.
  public var failed: UInt32 = 0
  /// The collection walk reached the end of the backing's scoped target chain
  /// before filling the batch. When the batch is exactly full this remains
  /// false even if it happened to collect the last target: only the next
  /// bounded collection can prove exhaustion without scanning beyond the
  /// quantum.
  public var exhaustedTargets = false
  /// The translation owner refused the failed target. It remains indexed and
  /// still counts as a backing consumer.
  public var invalidationRefused = false
  /// The translation owner acknowledged invalidation, but the relation could
  /// not be completed against the reverse index and handoff ledger. Correct
  /// serialized use cannot produce this; it is evidence of mutation inside the
  /// invalidation closure or a broken coordination invariant.
  public var completionRefused = false
  /// The handoff status after the most recent completed target. On the final
  /// target of a drained transfer this is `.ready`; while more consumers or
  /// later batches remain it is the ledger's exact outstanding count.
  public var lastStatus: VirtTransferStatus? = nil

  private var targets = InlineArray<32, VirtShareEntry?>(repeating: nil)

  public init() {}

  mutating func noteTarget(_ target: VirtShareEntry) {
    guard targetCount < 32 else { return }
    targets[targetCount] = target
    targetCount += 1
  }

  /// Selected target `index`, or nil outside `0..<targetCount`.
  public func target(_ index: Int) -> VirtShareEntry? {
    guard index >= 0 && index < targetCount else { return nil }
    return targets[index]
  }
}

/// True when another revocation batch may immediately have useful work: this
/// batch spent no refusal and could not prove that the scoped chain was empty.
/// A batch exactly at the fixed limit therefore returns true even when it may
/// have drained the chain; the next batch is the bounded exhaustion proof. A
/// refusal instead leaves its target first in the same backing chain, so
/// immediate repetition would reselect it without changed translation state.
public func translationRevocationBatchWorkRemains(
  _ report: VirtTranslationRevocationBatchReport
) -> Bool {
  if report.failed != 0 { return false }
  return !report.exhaustedTargets
}

extension VirtFaultDirector {
  /// Execute one bounded revocation batch for `identity` and `scope`.
  ///
  /// Collection and mutation are strictly ordered:
  ///
  /// 1. at most `translationRevocationBatchLimit` exact target snapshots are
  ///    copied while the reverse index is not mutated;
  /// 2. `invalidate` is called for each snapshot outside that index walk;
  /// 3. only an acknowledged invalidation is completed, removing its share
  ///    relation and exactly one backing consumer count in the same serialized
  ///    operation;
  /// 4. a refusal stops the batch. Earlier acknowledgments remain revoked —
  ///    translation invalidation is not transactional across independent CPU
  ///    or device consumers — while the refused target remains indexed and
  ///    must be retried after the translation owner's state changes.
  ///
  /// `invalidate` must perform the CPU or device invalidation named by its
  /// entry and must not mutate this director. It runs under the caller's
  /// memory-owner serialization and never sleeps.
  public borrowing func executeTranslationRevocationBatch(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope,
    invalidate: (VirtShareEntry) -> Bool
  ) -> VirtTranslationRevocationBatchReport {
    var report = VirtTranslationRevocationBatchReport()
    let limit = Int(translationRevocationBatchLimit())
    let collected = shares.forEachRevocationTargetBatch(
      identity, scope: scope, maximum: limit
    ) { target in
      report.noteTarget(target)
    }
    report.exhaustedTargets = collected < limit

    var index = 0
    while index < report.targetCount {
      guard let target = report.target(index) else { break }
      report.attempted += 1
      guard invalidate(target) else {
        report.failed += 1
        report.invalidationRefused = true
        return report
      }
      report.invalidated += 1
      guard let status = completeRevokedTranslation(target.handle) else {
        report.failed += 1
        report.completionRefused = true
        return report
      }
      report.completed += 1
      report.lastStatus = status
      index += 1
    }
    return report
  }
}
