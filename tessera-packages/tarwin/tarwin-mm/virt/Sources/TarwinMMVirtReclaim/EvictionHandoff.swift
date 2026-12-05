import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Clean-file eviction backing handoff composition in depth. Eviction is the
// cheapest storage handoff in the reclamation ladder, but it is a handoff all
// the same: once the clean lease returns to the pager its cache frame may be
// reused, so every CPU or device translation of that exact lease must already
// be gone. The unjoined memory mechanism receives only a boolean revocation
// port; this file joins that port to the virt director's `.fileEviction`
// backing-transfer machine. One bounded revocation quantum may be spent for a
// candidate, the mechanism's mutation runs only after the ledger itself is
// ready, and the pager release is deferred until the post-mutation completion
// edge has closed the backing epoch. An incomplete quantum cancels its
// transfer before returning, exactly as compression does, because clean-file
// eviction is opportunistic pressure work and must never strand a live page
// behind a mutation the pressure thread may not resume.

/// What one bounded file-eviction revocation step proved. `readyForMutation`
/// is the only truth the memory mechanism may act on: it means the handoff
/// ledger itself has entered `readyForMutation` for this lease's eviction
/// transfer.
public struct VirtFileEvictionRevocationReport {
  /// The memory-owner backing snapshot names a pinned file-cache lease.
  public var backingValid = false
  /// The ledger accepted or continued exactly this eviction transfer.
  public var transferAccepted = false
  /// Status answered when the transfer was requested or continued.
  public var initialStatus: VirtTransferStatus? = nil
  /// The bounded revocation batch executed for this step, when consumers
  /// remained. Nil means the ledger was already empty and ready.
  public var batch: VirtTranslationRevocationBatchReport? = nil
  /// Every consumer of the lease epoch is revoked and the eviction mutation
  /// may detach it from the object entry. Anything else forbids eviction.
  public var readyForMutation = false
  /// An incomplete transfer was cancelled before the quantum returned. The
  /// revocations remain real translation progress, while admission is open
  /// again for consumers still using the page.
  public var incompleteTransferCancelled = false
  /// Cancellation of an incomplete transfer refused. Correct serialized use
  /// cannot produce this after the transfer was accepted; it is coordination
  /// invariant evidence and never permission to evict.
  public var cancellationRefused = false

  public init() {}
}

/// The result of the post-mutation transfer edge of one file eviction.
public enum VirtFileEvictionTransferOutcome: Equatable, Sendable {
  /// Eviction detached the lease and its ownership epoch closed. The release
  /// is the first point at which the pager lease may be unpinned.
  case completed(VirtBackingRelease)
  /// Eviction did not detach the lease, so the transfer was cancelled and
  /// the surviving backing epoch reopened or closed unpublished.
  case cancelled
  /// The ledger refused the completion or cancellation. Correct serialized
  /// use cannot produce this after a truthful revocation drain; it is a
  /// coordination invariant failure and must stop the eviction batch.
  case refused
  /// The pre-mutation backing snapshot was absent or not a file lease.
  case invalidBacking
}

private func virtFileEvictionSource(
  object: MemoryObjectHandle, page: Int, backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector
) -> (identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease)? {
  guard backing.storage == .fileLease, backing.leaseToken != 0 else { return nil }
  let identity = virtBackingIdentity(of: backing, object: object, page: page)
  guard identity.valid else { return nil }
  let lease = VirtPagerLease(
    token: backing.leaseToken, physical: backing.leasePhysical,
    write: backing.leaseWritable, dirty: backing.leaseDirty)
  if let existing = director.handoffs.snapshot(of: identity) {
    return (identity, existing.kind, lease)
  }
  // No record means no consumer or in-flight admission can exist. The fresh
  // record is audit evidence for the lease handoff only and closes at the
  // finish edge, so the storage-derived shared-file kind constrains no later
  // private or shared fault.
  return (identity, .fileShared, lease)
}

/// Request file-eviction ownership transfer of one clean pager lease and
/// execute at most one bounded revocation batch against it. The function
/// never loops to fan-out size: if a batch drains 32 consumers and more
/// remain, `readyForMutation` is false and the memory mechanism must refuse
/// this candidate in this quantum. Before returning, an incomplete transfer
/// is cancelled again. Eviction is opportunistic pressure work; admission may
/// not stay closed after the memory owner has stopped driving the mutation.
/// Revocations already completed stay complete because their translations
/// were genuinely invalidated, while a consumer that faults again republishes
/// and must be revoked by a later attempt.
///
/// `invalidate` is the translation owner's CPU or device invalidation port.
/// It runs inside the caller's memory-owner serialization and must not mutate
/// the director. The backing snapshot must be the memory owner's pre-revoke
/// snapshot of the same object page.
public func executeVirtFileEvictionRevocation(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtFileEvictionRevocationReport {
  var report = VirtFileEvictionRevocationReport()
  guard let source = virtFileEvictionSource(
    object: object, page: page, backing: backing, director: director)
  else { return report }
  report.backingValid = true

  let status = director.beginBackingTransfer(
    source.identity, kind: source.kind, lease: source.lease, mutation: .fileEviction)
  report.initialStatus = status
  switch status {
  case .ready:
    report.transferAccepted = true
    report.readyForMutation = true
  case .revokeRequired:
    report.transferAccepted = true
    let batch = director.executeTranslationRevocationBatch(
      source.identity, scope: virtBackingMutationRevocationScope(.fileEviction),
      cursor: &cursor, invalidate: invalidate)
    report.batch = batch
    report.readyForMutation = director.handoffs.snapshot(of: source.identity)?.state
      == .readyForMutation
  case .invalid, .conflict:
    break
  }
  if report.transferAccepted && !report.readyForMutation {
    if director.cancelBackingTransfer(source.identity, mutation: .fileEviction) {
      report.incompleteTransferCancelled = true
      _ = director.closeUnpublishedBacking(source.identity)
    } else {
      report.cancellationRefused = true
    }
  }
  return report
}

/// Finish the backing-transfer edge of one file eviction. `evicted` is the
/// memory mechanism's outcome, never the caller's intention: true completes
/// and closes the lease epoch only after the object entry has genuinely
/// stopped naming it; false cancels the mutation because the lease remains
/// memory-object backing. Cancellation closes the coordination record when no
/// consumer or in-flight admission names it, while a still-admitted fault
/// keeps the same open epoch because backing was never replaced.
public func finishVirtFileEvictionTransfer(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity?,
  evicted: Bool,
  director: borrowing VirtFaultDirector
) -> VirtFileEvictionTransferOutcome {
  guard let backing,
    let source = virtFileEvictionSource(
      object: object, page: page, backing: backing, director: director)
  else { return .invalidBacking }
  if evicted {
    guard let release = director.completeBackingTransfer(
      source.identity, mutation: .fileEviction)
    else { return .refused }
    return .completed(release)
  }
  guard director.cancelBackingTransfer(source.identity, mutation: .fileEviction)
  else { return .refused }
  _ = director.closeUnpublishedBacking(source.identity)
  return .cancelled
}

/// What one bounded virt-joined clean-file eviction batch did. Counts are
/// pages exactly as the unjoined batch counts them, with coordination evidence
/// beside them rather than hidden in the boolean revocation port.
public struct VirtCleanFileEvictionBatchReport: Equatable, Sendable {
  /// Calls made into the one-page mechanism, including the final refusing
  /// call when the batch stopped blocked.
  public var invocations: UInt64 = 0
  /// Clean file-cache pages whose leases were detached after revocation.
  public var evicted: UInt64 = 0
  /// Indexed candidates present when the batch began.
  public var candidatesBefore: UInt64 = 0
  /// Indexed candidates present when it ended.
  public var candidatesAfter: UInt64 = 0
  /// No clean unpinned lease remained in the indexed candidate class.
  public var exhaustedCandidates = false
  /// Candidates existed but eviction could not produce one in this pass.
  public var blocked = false
  /// Candidates whose consumer fan-out did not drain inside one revocation
  /// quantum. Their incomplete transfers were cancelled before return.
  public var revocationNotReady: UInt64 = 0
  /// Incomplete eviction transfers cancelled before the quantum returned.
  public var incompleteTransferCancellations: UInt64 = 0
  /// Transfer requests or incomplete-transfer cancellations the ledger
  /// refused: coordination-invariant evidence, never candidate failure.
  public var transferRefusals: UInt64 = 0
  /// Transfer completion or cancellation calls that refused after the memory
  /// mechanism ran, or completions whose lease evidence did not match the
  /// release the mechanism was asked to perform.
  public var transferFinishRefusals: UInt64 = 0
  /// Pager leases released after their backing epochs had completed and
  /// closed. This is the ownership-order evidence of the batch.
  public var leasesReleased: UInt64 = 0

  public init() {}
}

/// Execute the clean-file eviction rung for at most `pages` produced pages
/// with translation revocation and backing ownership joined through the
/// virtual-memory director. Candidate selection, rotation, stopping and
/// indexed-class accounting remain tarwin-mm's `evictCleanFilePage` mechanism;
/// this composition invokes that mechanism one page at a time so every unit
/// has an exact pre-mutation snapshot and post-mutation transfer edge.
///
/// For every selected candidate the revocation port first snapshots the exact
/// file lease, requests its `.fileEviction` transfer and executes at most one
/// bounded revocation batch. Only `readyForMutation` answers true to the
/// mechanism. The pager release supplied by the caller is deferred inside the
/// mechanism, then performed only after `completeBackingTransfer` has closed
/// the lease epoch and returned the same lease as its release evidence. A
/// failed eviction cancels the transfer instead of releasing the pager lease.
///
/// Large fan-out never becomes an unbounded critical section. It also never
/// strands the page: when one quantum cannot drain the consumer chain, the
/// incomplete transfer is cancelled before the batch returns. The candidate
/// is a pass boundary exactly as other refused evictions are, because the
/// memory mechanism has already rotated it and immediate repetition would
/// scan candidate history rather than produce memory.
public func executeVirtCleanFileEvictionBatch(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  unpinFilePage: FilePageUnpin?,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtCleanFileEvictionBatchReport {
  var report = VirtCleanFileEvictionBatchReport()
  report.candidatesBefore = UInt64(space.cleanFileReclaimCandidateCount())
  while report.evicted < pages {
    if space.cleanFileReclaimCandidateCount() == 0 {
      report.exhaustedCandidates = true
      break
    }
    report.invocations += 1

    var readyObject: MemoryObjectHandle? = nil
    var readyPage = 0
    var readyBacking: MemoryBackingIdentity? = nil
    var releaseToken: UInt64? = nil
    var releaseDirty = false
    var notReadyCandidates: UInt64 = 0
    var incompleteCancellations: UInt64 = 0
    var transferRefusals: UInt64 = 0

    let deferredRelease: FilePageUnpin = { token, dirty in
      releaseToken = token
      releaseDirty = dirty
    }
    // A missing pager-release port is the mechanism's immediate refusal, so
    // no candidate or coordination state is touched. With the port present the
    // revocation closure is inline at the non-escaping mechanism boundary:
    // that is what lets it name the borrowed memory and coordination owners.
    let evicted: Bool
    if unpinFilePage == nil {
      evicted = false
    } else {
      evicted = space.evictCleanFilePage(
        unpinFilePage: deferredRelease,
        revokeTranslations: { object, pageRange in
          guard pageRange.count == 1 else {
            transferRefusals += 1
            return false
          }
          let page = pageRange.lowerBound
          guard let backing = space.backingIdentity(of: object, page: page) else {
            transferRefusals += 1
            return false
          }
          let step = executeVirtFileEvictionRevocation(
            object: object, page: page, backing: backing, director: director,
            cursor: &revocationCursor, invalidate: invalidate)
          if step.incompleteTransferCancelled { incompleteCancellations += 1 }
          if step.cancellationRefused || !step.backingValid
            || (step.backingValid && !step.transferAccepted)
          {
            transferRefusals += 1
          }
          guard step.readyForMutation else {
            if step.transferAccepted { notReadyCandidates += 1 }
            return false
          }
          readyObject = object
          readyPage = page
          readyBacking = backing
          return true
        })
    }

    report.revocationNotReady += notReadyCandidates
    report.incompleteTransferCancellations += incompleteCancellations
    report.transferRefusals += transferRefusals

    if let object = readyObject, let backing = readyBacking {
      switch finishVirtFileEvictionTransfer(
        object: object, page: readyPage, backing: backing, evicted: evicted,
        director: director)
      {
      case .completed(let release):
        if let token = releaseToken, let lease = release.lease,
          lease.token == token, let unpinFilePage
        {
          unpinFilePage(token, releaseDirty)
          report.leasesReleased += 1
        } else {
          report.transferFinishRefusals += 1
        }
      case .cancelled:
        break
      case .refused, .invalidBacking:
        report.transferFinishRefusals += 1
      }
    }

    if evicted {
      report.evicted += 1
    } else {
      report.blocked = true
      break
    }
    if report.transferFinishRefusals != 0 { break }
  }
  if pages == 0 && report.candidatesBefore == 0 {
    report.exhaustedCandidates = true
  }
  report.candidatesAfter = UInt64(space.cleanFileReclaimCandidateCount())
  return report
}

/// True when another batch may immediately have useful work: this batch met
/// the whole assignment, candidates remain indexed, and it did not stop at a
/// refusal or coordination-invariant boundary.
public func virtCleanFileEvictionWorkRemains(
  _ report: VirtCleanFileEvictionBatchReport, budget: UInt64
) -> Bool {
  budget != 0 && report.evicted == budget && !report.blocked
    && report.transferRefusals == 0 && report.transferFinishRefusals == 0
    && report.candidatesAfter != 0
}
