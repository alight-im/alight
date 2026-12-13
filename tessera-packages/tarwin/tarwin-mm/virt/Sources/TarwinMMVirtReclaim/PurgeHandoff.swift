import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Volatile-purge backing handoff composition in depth. Volatile discard is
// object-granular: every backing page of the object — resident frame,
// compressed block, swap generation or pinned file lease — is about to be
// destroyed or returned in one survival result, so every published
// translation of every one of those backing pages must be proven gone first.
// The unjoined batch proves that through one whole-object revocation port;
// this composition instead joins each backing page to the virt director's
// `.purge` backing-transfer machine exactly as compression and clean-file
// eviction are joined. Large fan-out on any page costs bounded revocation
// quanta rather than one unbounded sweep across the object, and a discarded
// page can never escape the ownership edge that retires its storage. Because
// volatile purge is opportunistic pressure work, a quantum that cannot reach
// the object-granular mutation cancels the transfers it prepared before
// returning: revocations already completed remain real translation progress,
// while live users are never stranded behind a discard the pressure thread
// may not resume.
//
// Fixed-capacity discipline is the same as the rest of the coordination
// surface: the caller pins one backing-identity scratch slot per page of the
// largest volatile object the composition may meet, exactly as the handoff
// ledger is provisioned for the largest concurrent backing history. The
// pre-mutation snapshot of every backing page must survive the atomic discard
// because the memory owner no longer names storage it has retired, and the
// finish edge of each page must complete or cancel exactly the transfer whose
// mutation was attempted.

/// Whether one backing storage class is destroyed or returned by volatile
/// discard and therefore needs a `.purge` ownership transfer. Hole backing
/// carries no storage at all: no translation can name it, nothing is handed
/// to another owner, and the discard only rewrites the memory owner's entry.
public func virtPurgeStorageNeedsTransfer(_ storage: MemoryBackingIdentity.Storage) -> Bool {
  switch storage {
  case .residentFrame, .compressedBlock, .swapSlot, .fileLease:
    return true
  case .demandZero, .fileHole:
    return false
  }
}

/// The exact transfer source of one volatile object's backing page: its
/// coordination identity, the backing kind the ledger itself already proves
/// or the storage-derived kind a fresh record needs, and the pager lease a
/// file-lease page carries.
///
/// When the ledger already holds a record of this backing the snapshot's kind
/// is the only correct answer: the record was opened by the fault path with
/// the mapping's exact private or shared file semantics, which the reclaim
/// side cannot rederive, and `requestTransfer` refuses a kind that disagrees
/// with the record. When no record exists there are provably no consumers or
/// admissions — publication only ever exists inside a record — so the fresh
/// record is coordination evidence alone and closes at the finish edge
/// whether the discard completes or is cancelled. Its kind therefore never
/// constrains a later fault: file leases use the shared-file kind purely as
/// a storage-derived default, resident frames keep the ownership-derived
/// resident or copy-on-write distinction, and compressed and swap storage
/// name their exact kinds.
private func virtPurgeSource(
  object: MemoryObjectHandle, page: Int, backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector
) -> (identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?)? {
  guard virtPurgeStorageNeedsTransfer(backing.storage) else { return nil }
  let identity = virtBackingIdentity(of: backing, object: object, page: page)
  guard identity.valid else { return nil }
  if let existing = director.handoffs.snapshot(of: identity) {
    var lease: VirtPagerLease? = nil
    if backing.storage == .fileLease {
      lease = VirtPagerLease(
        token: backing.leaseToken, physical: backing.leasePhysical,
        write: backing.leaseWritable, dirty: backing.leaseDirty)
    }
    return (identity, existing.kind, lease)
  }
  var lease: VirtPagerLease? = nil
  let kind: VirtBackingKind
  switch backing.storage {
  case .residentFrame:
    guard backing.frame >= 0 else { return nil }
    kind = backing.exclusive ? .resident : .copyOnWrite
  case .compressedBlock:
    guard backing.compressed != nil else { return nil }
    kind = .compressed
  case .swapSlot:
    guard backing.swapSlot >= 0 else { return nil }
    kind = .swapped
  case .fileLease:
    kind = .fileShared
    lease = VirtPagerLease(
      token: backing.leaseToken, physical: backing.leasePhysical,
      write: backing.leaseWritable, dirty: backing.leaseDirty)
  case .demandZero, .fileHole:
    return nil
  }
  return (identity, kind, lease)
}

/// What one bounded purge-revocation step of a single backing page proved.
/// A step executes at most one director revocation batch. `readyForMutation`
/// is the only truth the memory mechanism may act on: it means the handoff
/// ledger itself has entered `readyForMutation` for this backing's purge
/// transfer.
public struct VirtPurgeRevocationReport {
  /// The memory-owner backing snapshot names storage volatile discard
  /// destroys or returns and can therefore be the source of a purge transfer.
  public var backingValid = false
  /// The ledger accepted or continued exactly this purge transfer.
  public var transferAccepted = false
  /// Status answered when the transfer was requested or continued.
  public var initialStatus: VirtTransferStatus? = nil
  /// The bounded revocation batch executed for this step, when consumers
  /// remained. Nil means the ledger was already empty and ready.
  public var batch: VirtTranslationRevocationBatchReport? = nil
  /// Every consumer of the backing epoch is revoked and volatile discard may
  /// retire the storage. Anything else means the discard is forbidden for
  /// this page in this quantum.
  public var readyForMutation = false
  /// An incomplete transfer was cancelled before the quantum returned. The
  /// revocations themselves remain real progress, while admission is open
  /// again for consumers still using the page.
  public var incompleteTransferCancelled = false
  /// Cancellation of an incomplete transfer refused. Correct serialized use
  /// cannot produce this after the transfer was accepted; it is coordination
  /// invariant evidence and never permission to discard.
  public var cancellationRefused = false

  public init() {}
}

/// The result of the post-mutation transfer edge of one purged backing page.
public enum VirtPurgeTransferOutcome: Equatable, Sendable {
  /// Discard retired the backing and its ownership epoch closed. The release
  /// is the ledger's exact handoff evidence: a file lease that may now be
  /// unpinned, or empty proof for anonymous storage.
  case completed(VirtBackingRelease)
  /// Discard did not retire this page's backing, so the transfer was
  /// cancelled and the surviving backing epoch reopened or closed
  /// unpublished.
  case cancelled
  /// The ledger refused the completion or cancellation. Correct serialized
  /// use cannot produce this after a truthful revocation drain; it is a
  /// coordination invariant failure and must stop the purge batch.
  case refused
  /// The pre-mutation backing snapshot was absent or not discardable storage.
  case invalidBacking
}

/// Request or continue purge ownership transfer of one backing page and
/// execute at most one bounded revocation batch against it. The function
/// never loops to fan-out size: if 32 consumers are drained and more remain,
/// `readyForMutation` is false, the caller must refuse the object's discard
/// in this quantum and the incomplete transfer is cancelled before return.
/// Completed invalidations are real progress; a later fresh transfer scans
/// only surviving consumers rather than rescinding revocation work.
///
/// `invalidate` is the translation owner's CPU or device invalidation port.
/// It runs inside the caller's memory-owner serialization and must not mutate
/// the director. The backing snapshot must be the memory owner's pre-revoke
/// snapshot of the same object page.
public func executeVirtPurgeRevocation(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtPurgeRevocationReport {
  var report = VirtPurgeRevocationReport()
  guard let source = virtPurgeSource(object: object, page: page, backing: backing, director: director)
  else { return report }
  report.backingValid = true

  let status = director.beginBackingTransfer(
    source.identity, kind: source.kind, lease: source.lease, mutation: .purge)
  report.initialStatus = status
  switch status {
  case .ready:
    report.transferAccepted = true
    report.readyForMutation = true
  case .revokeRequired:
    report.transferAccepted = true
    let batch = director.executeTranslationRevocationBatch(
      source.identity, scope: virtBackingMutationRevocationScope(.purge),
      cursor: &cursor, invalidate: invalidate)
    report.batch = batch
    report.readyForMutation = director.handoffs.snapshot(of: source.identity)?.state
      == .readyForMutation
  case .invalid, .conflict:
    break
  }
  if report.transferAccepted && !report.readyForMutation {
    if director.cancelBackingTransfer(source.identity, mutation: .purge) {
      report.incompleteTransferCancelled = true
      _ = director.closeUnpublishedBacking(source.identity)
    } else {
      report.cancellationRefused = true
    }
  }
  return report
}

/// Cancel every already prepared purge transfer in the first `pages` entries
/// of a backing scratch snapshot. Object-granular discard is all or nothing:
/// when a later page cannot become ready in this quantum, the pages that did
/// become ready must reopen as well rather than keeping their users locked
/// out behind a mutation that is not running.
private func cancelPreparedVirtPurgeTransfers(
  object: MemoryObjectHandle,
  backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
  pages: Int,
  director: borrowing VirtFaultDirector
) -> (cancelled: UInt64, refusals: UInt64) {
  var cancelled: UInt64 = 0
  var refusals: UInt64 = 0
  for page in 0..<pages {
    guard let backing = unsafe backingScratch[page],
      virtPurgeStorageNeedsTransfer(backing.storage)
    else { continue }
    let identity = virtBackingIdentity(of: backing, object: object, page: page)
    guard let snapshot = director.handoffs.snapshot(of: identity),
      snapshot.mutation == .purge,
      snapshot.state == .transferRequested || snapshot.state == .readyForMutation
    else { continue }
    if director.cancelBackingTransfer(identity, mutation: .purge) {
      cancelled += 1
      _ = director.closeUnpublishedBacking(identity)
    } else {
      refusals += 1
    }
  }
  return (cancelled, refusals)
}

/// Finish the backing-transfer edge of one purged page. `discarded` is the
/// memory mechanism's per-page outcome, never the caller's intention: true
/// completes and closes the backing epoch only after the object entry has
/// genuinely stopped naming the storage; false cancels the mutation because
/// the page's backing survived — write-sealed, pinned or otherwise refused
/// inside the all-or-nothing discard. Cancellation closes the coordination
/// record when no consumer or in-flight admission names it, so fixed handoff
/// storage does not accumulate across backing history, while a still-admitted
/// fault keeps the same open epoch because backing was never replaced.
public func finishVirtPurgeTransfer(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity?,
  discarded: Bool,
  director: borrowing VirtFaultDirector
) -> VirtPurgeTransferOutcome {
  guard let backing,
    let source = virtPurgeSource(object: object, page: page, backing: backing, director: director)
  else { return .invalidBacking }
  if discarded {
    guard let release = director.completeBackingTransfer(source.identity, mutation: .purge)
    else { return .refused }
    return .completed(release)
  }
  guard director.cancelBackingTransfer(source.identity, mutation: .purge)
  else { return .refused }
  _ = director.closeUnpublishedBacking(source.identity)
  return .cancelled
}

/// What one bounded virt-joined volatile-purge batch did. Counts are exact
/// mechanism and coordination outcomes: objects are the unit of selection
/// because volatile contents survive or are lost as one object, while pages
/// are the unit the ladder owes.
public struct VirtVolatilePurgeBatchReport: Equatable, Sendable {
  /// Indexed volatile objects selected for reclamation.
  public var objectsAttempted: UInt64 = 0
  /// Objects whose volatile backing was discarded after every backing page's
  /// transfer reached `readyForMutation`.
  public var objectsDiscarded: UInt64 = 0
  /// Resident, compressed, swapped and file-cache pages whose backing the
  /// batch released. This may exceed the assignment by less than one object:
  /// volatile loss is object-granular, and a page range cannot be partly lost
  /// without violating the object's survival result.
  public var pagesDiscarded: UInt64 = 0
  /// Backing pages whose transfer request the ledger refused as invalid or
  /// conflicting. This is coordination-invariant evidence, never candidate
  /// failure, and is a batch boundary.
  public var transferRefusals: UInt64 = 0
  /// Selected objects whose pinned, sealed or backing state refused discard
  /// after every page was fully revoked. The object remains volatile and may
  /// become discardable when that state changes.
  public var discardRefusals: UInt64 = 0
  /// Backing-transfer completion or cancellation calls that refused after
  /// the discard ran: coordination-invariant evidence, never candidate
  /// failure.
  public var transferFinishRefusals: UInt64 = 0
  /// Selected objects whose consumer fan-out did not drain inside this
  /// quantum. The object is not charged a failure: its revocations are real
  /// progress, while its incomplete transfers were cancelled before return
  /// because volatile purge is opportunistic pressure work. Immediate
  /// repetition cannot pass over it, so a blocked object ends the batch
  /// exactly as a refusal does.
  public var objectsBlocked: UInt64 = 0
  /// Incomplete page transfers cancelled before the batch returned. This
  /// includes cancellation of earlier pages of the same object whose
  /// transfers had become ready: discard is object-granular, so either every
  /// prepared page reaches the mutation in this quantum or none remains
  /// closed to admission after it.
  public var incompleteTransferCancellations: UInt64 = 0
  /// Selected objects whose page count exceeds the caller's backing-scratch
  /// capacity. Fixed coordination storage sized below the largest volatile
  /// object is a configuration failure, exactly like handoff-ledger
  /// exhaustion; the object can never be purged by this composition until
  /// provisioning matches.
  public var oversizedObjects: UInt64 = 0
  /// No indexed volatile object with reclaimable backing remained.
  public var exhaustedCandidates = false
  /// Candidates existed, or may still exist, but the batch could not produce
  /// from the selected head in this pass. Immediate repetition would reselect
  /// the same evidence rather than reclaim different memory.
  public var blocked = false

  public init() {}
}

/// Execute the volatile-purge rung for at most `pages` owed pages with
/// translation revocation and backing ownership joined through the
/// virtual-memory director. The candidate walk, stopping discipline and
/// compressed-pool accounting match the unjoined batch exactly: selection is
/// tarwin-mm's intrusive volatile class, a successful discard unlinks the
/// object when its backing is gone, and a refusal rotates the blocked head
/// inside a fixed object quantum rather than rescanning or starving the rest
/// of the class.
///
/// For every selected object the composition runs three exact phases:
///
/// 1. a pre-mutation backing snapshot of every page is pinned into the
///    caller's backing scratch, and every page whose storage the discard
///    would destroy or retire — resident frames about to be reused,
///    compressed blocks and swap generations about to be retired, clean file
///    leases about to return to the pager — has its `.purge` transfer
///    requested or continued and at most one bounded revocation batch
///    executed. Hole backing needs none: no translation can name storage
///    that does not exist. Any page still draining means the object cannot
///    be discarded in this quantum; because purge is opportunistic pressure
///    work, the transfers prepared for that object are cancelled before the
///    victim rotates behind the class, reopening admission while completed
///    revocations remain real progress;
/// 2. only when every backing page of the object is `readyForMutation` does
///    tarwin-mm's object-granular volatile discard run, with the compressed
///    pool and swap ledger present so volatile objects in every backing
///    state can be reclaimed rather than skipped;
/// 3. every page's transfer is then finished on its exact pre-mutation
///    snapshot: a page whose post-discard backing no longer equals the
///    snapshot genuinely lost its storage and completes, closing the epoch
///    and releasing any pager lease; a page the all-or-nothing discard
///    skipped or refused — write-sealed, pinned, or the whole object refused
///    — cancels, reopening or closing the surviving epoch unpublished.
///
/// Compressed-pool accounting is republished as absolute totals after the
/// batch, exactly as the unjoined executor does.
// Invariant: backingScratch is the caller's pinned storage for this batch,
// with at least one slot per page of the largest volatile object the batch
// may select. It is written only inside the memory owner's serialization of
// one candidate and reused from the next candidate onwards.
public func executeVirtVolatilePurgeBatch(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pool: inout CompressedSegment,
  poolSegment: Int,
  directory: inout CompressedPoolDirectory,
  ledger: inout SwapLedger,
  unpinFilePage: FilePageUnpin?,
  backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool,
  compressedPools population: CompressedPoolReferences? = nil
) -> VirtVolatilePurgeBatchReport {
  var report = VirtVolatilePurgeBatchReport()
  let indexedObjects = UInt64(space.volatileReclaimCandidateCount())
  let mechanismLimit = UInt64(volatilePurgeBatchExecutionLimit())
  let objectLimit = indexedObjects < mechanismLimit ? indexedObjects : mechanismLimit
  report.exhaustedCandidates = indexedObjects == 0
  var invariantFailure = false
  var terminalCoordinationFailure = false
  while report.pagesDiscarded < pages && report.objectsAttempted < objectLimit {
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
      invariantFailure = true
      break
    }
    guard info.pages <= backingScratch.count else {
      report.oversizedObjects += 1
      if space.volatileReclaimCandidateCount() > 1,
        !space.rotateVolatileReclaimCandidate()
      {
        invariantFailure = true
        break
      }
      continue
    }

    var allReady = true
    var refused = false
    var preparedPages = 0
    for page in 0..<info.pages {
      let backing = space.backingIdentity(of: candidate, page: page)
      unsafe backingScratch[page] = backing
      preparedPages = page + 1
      guard let backing, virtPurgeStorageNeedsTransfer(backing.storage) else { continue }
      let step = executeVirtPurgeRevocation(
        object: candidate, page: page, backing: backing, director: director,
        cursor: &revocationCursor, invalidate: invalidate)
      if step.incompleteTransferCancelled { report.incompleteTransferCancellations += 1 }
      if step.cancellationRefused || (step.backingValid && !step.transferAccepted) {
        refused = true
        break
      }
      if !step.readyForMutation { allReady = false }
    }
    if refused || !allReady {
      // The current page's own incomplete transfer has already been
      // cancelled by its revocation step. Cancel the earlier pages too:
      // discard did not run, so no part of this object may keep admission
      // closed after the opportunistic quantum returns.
      let cancellation = unsafe cancelPreparedVirtPurgeTransfers(
        object: candidate, backingScratch: backingScratch, pages: preparedPages,
        director: director)
      report.incompleteTransferCancellations += cancellation.cancelled
      report.transferRefusals += cancellation.refusals
      if refused {
        // A transfer request or cancellation refusal is coordination evidence
        // rather than ordinary victim ineligibility. Rotating to another object
        // would hide a ledger/ownership invariant failure behind more work.
        report.transferRefusals += 1
        terminalCoordinationFailure = true
        break
      }
      report.objectsBlocked += 1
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

    var finishRefused = false
    for page in 0..<info.pages {
      guard let before = unsafe backingScratch[page], virtPurgeStorageNeedsTransfer(before.storage)
      else { continue }
      let pageDiscarded: Bool
      if discarded == 0 {
        pageDiscarded = false
      } else if let after = space.backingIdentity(of: candidate, page: page) {
        pageDiscarded = after != before
      } else {
        pageDiscarded = true
      }
      switch finishVirtPurgeTransfer(
        object: candidate, page: page, backing: before, discarded: pageDiscarded,
        director: director)
      {
      case .completed, .cancelled:
        break
      case .refused, .invalidBacking:
        report.transferFinishRefusals += 1
        finishRefused = true
      }
    }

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
    if finishRefused {
      terminalCoordinationFailure = true
      break
    }
  }
  report.exhaustedCandidates = report.exhaustedCandidates
    || (report.objectsDiscarded != 0 && space.volatileReclaimCandidate() == nil)
  report.blocked = invariantFailure || terminalCoordinationFailure
    || (report.objectsDiscarded == 0
      && (report.transferRefusals != 0 || report.discardRefusals != 0
        || report.objectsBlocked != 0 || report.oversizedObjects != 0))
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

/// Convert one virt-joined volatile-purge batch into measured rung
/// production. As with the unjoined batch, the executor never starts another
/// object after crossing the assignment, so every page above `ask` is part of
/// the indivisible object whose discard crossed it rather than mechanism
/// overreporting.
public func virtVolatilePurgeStepResult(
  _ report: VirtVolatilePurgeBatchReport, ask: UInt64
) -> RungStepResult {
  let overshoot = report.pagesDiscarded > ask ? report.pagesDiscarded - ask : 0
  return RungStepResult(produced: report.pagesDiscarded, atomicOvershoot: overshoot)
}
