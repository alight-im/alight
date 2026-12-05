// Bounded translation revocation in depth. The reverse index can enumerate
// a backing page's consumers, but invalidating one inside that enumeration
// would mutate the chain being walked, while collecting consumers in ordinary
// memory would allocate under the memory lock. This executor splits the two
// phases exactly: first it copies at most 32 exact target records into fixed
// inline storage while scanning at most 128 chain nodes, without mutating the
// index, then the translation owner invalidates those snapshots and each
// successful invalidation is completed against the ledger. Repeated bounded
// batches drain large sharing fan-out without rescanning completed consumers
// or making one revocation quantum proportional to all backing history.

/// The most translations one revocation batch attempts. Thirty-two is the
/// same fixed memory-owner quantum as compression, compaction and swap: one
/// invalidation is bounded architecture or IOMMU work, and larger fan-out is
/// drained by repeated serialized batches rather than one unbounded critical
/// section.
public func translationRevocationBatchLimit() -> UInt32 { 32 }

/// The most exact-chain nodes one revocation collection examines. A chain node
/// is fixed-record indexed work rather than a CPU or device invalidation, so
/// the scan quantum is four target quanta; even so, a sparse write or execute
/// revocation cannot hold the serialized memory owner through unbounded
/// read-only sharing fan-out before finding its first target. The cursor
/// commits the first unexamined node, making the next quantum exactly as
/// bounded rather than restarting the prefix.
public func translationRevocationScanLimit() -> UInt32 { 128 }

/// Opaque resume state for repeated bounded revocation batches of one backing
/// transfer. The cursor names the first exact chain node a previous collection
/// had not examined, plus the identity, scope and handoff-transfer attempt it
/// belongs to. Storage mutations close admission before revocation, so no
/// matching consumer may be published behind the cursor. Independent
/// invalidations can only make it stale; generation validation then restarts
/// at the chain head rather than naming a reused slot. Cancellation or
/// completion of the transfer changes the ledger's transfer key and abandons
/// the cursor automatically. Zero-initializing the cursor is always correct
/// and simply costs a fresh exact-chain scan.
public struct VirtTranslationRevocationCursor: Sendable {
  var identity = VirtBackingIdentity.inactive
  var scope = VirtRevocationScope.none
  var transferKey: VirtHandoffTransferKey? = nil
  var slot = -1
  var generation: UInt64 = 0
  var exhausted = false
  var started = false

  public init() {}
}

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
  /// The collection walk reached the end of the backing chain, proving no
  /// remaining live translation of this identity can match the scope at that
  /// serialized instant. This is true even for a batch exactly at the fixed
  /// limit when its final target was also the end of the chain; it remains
  /// false when the target or scan limit stopped the walk before unchecked
  /// chain nodes.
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
/// A refusal instead leaves its target first in the same backing chain, so
/// immediate repetition would reselect it without changed translation state.
public func translationRevocationBatchWorkRemains(
  _ report: VirtTranslationRevocationBatchReport
) -> Bool {
  if report.failed != 0 { return false }
  return !report.exhaustedTargets
}

extension VirtFaultDirector {
  /// Execute one bounded revocation batch for `identity` and `scope`,
  /// resuming through `cursor`.
  ///
  /// Collection and mutation are strictly ordered:
  ///
  /// 1. at most `translationRevocationBatchLimit` exact target snapshots are
  ///    copied from at most `translationRevocationScanLimit` chain nodes while
  ///    the reverse index is not mutated;
  /// 2. `invalidate` is called for each snapshot outside that index walk;
  /// 3. only an acknowledged invalidation is completed, removing its share
  ///    relation and exactly one backing consumer count in the same serialized
  ///    operation;
  /// 4. a refusal stops the batch and rewinds the cursor to the refused
  ///    target. Earlier acknowledgments remain revoked — translation
  ///    invalidation is not transactional across independent CPU or device
  ///    consumers — while the refused target remains indexed and must be
  ///    retried after the translation owner's state changes.
  ///
  /// A completely successful batch commits the collection cursor to the first
  /// unexamined chain node. Because completed targets are removed after that
  /// position was captured, later quanta do not rewalk non-target sharing
  /// fan-out already proved outside the scope. Because the scan itself is
  /// bounded, draining sparse write or execute fan-out stays proportional to
  /// the scoped targets plus a fixed number of bounded chain-scan quanta,
  /// never quadratic in unrelated read-only translations and never one
  /// unbounded critical section.
  ///
  /// `invalidate` must perform the CPU or device invalidation named by its
  /// entry and must not mutate this director. It runs under the caller's
  /// memory-owner serialization and never sleeps.
  public borrowing func executeTranslationRevocationBatch(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope,
    cursor: inout VirtTranslationRevocationCursor,
    invalidate: (VirtShareEntry) -> Bool
  ) -> VirtTranslationRevocationBatchReport {
    let transferKey = handoffs.revocationTransferKey(identity, scope: scope)
    if transferKey == nil || !cursor.started || cursor.identity != identity
      || cursor.scope != scope || cursor.transferKey != transferKey
    {
      cursor = VirtTranslationRevocationCursor()
    }

    var report = VirtTranslationRevocationBatchReport()
    let limit = Int(translationRevocationBatchLimit())
    let collection = shares.collectRevocationTargetBatch(
      identity, scope: scope, maximum: limit,
      probeMaximum: Int(translationRevocationScanLimit()), cursor: cursor
    ) { target in
      report.noteTarget(target)
    }
    report.exhaustedTargets = collection.exhausted

    var index = 0
    while index < report.targetCount {
      guard let target = report.target(index) else { break }
      report.attempted += 1
      guard invalidate(target) else {
        report.failed += 1
        report.invalidationRefused = true
        if let transferKey {
          cursor.identity = identity
          cursor.scope = scope
          cursor.transferKey = transferKey
          cursor.slot = target.handle.slot
          cursor.generation = target.handle.generation
          cursor.exhausted = false
          cursor.started = true
        }
        return report
      }
      report.invalidated += 1
      guard let status = completeRevokedTranslation(target.handle) else {
        report.failed += 1
        report.completionRefused = true
        if let transferKey {
          cursor.identity = identity
          cursor.scope = scope
          cursor.transferKey = transferKey
          cursor.slot = target.handle.slot
          cursor.generation = target.handle.generation
          cursor.exhausted = false
          cursor.started = true
        }
        return report
      }
      report.completed += 1
      report.lastStatus = status
      index += 1
    }

    if let transferKey {
      cursor.identity = identity
      cursor.scope = scope
      cursor.transferKey = transferKey
      cursor.slot = collection.resumeSlot
      cursor.generation = collection.resumeGeneration
      cursor.exhausted = collection.exhausted
      cursor.started = true
    }
    return report
  }

  /// Execute one bounded revocation batch without caller-held resume state.
  /// This is the correct form for a complete small revocation or diagnostic
  /// use; repeated large-fan-out revocation should keep a cursor so sparse
  /// scoped revocation does not rescan non-target consumers every quantum.
  public borrowing func executeTranslationRevocationBatch(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope,
    invalidate: (VirtShareEntry) -> Bool
  ) -> VirtTranslationRevocationBatchReport {
    var cursor = VirtTranslationRevocationCursor()
    return executeTranslationRevocationBatch(
      identity, scope: scope, cursor: &cursor, invalidate: invalidate)
  }
}
