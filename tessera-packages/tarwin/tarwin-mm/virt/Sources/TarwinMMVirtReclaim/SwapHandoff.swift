import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Swap backing handoff composition in depth. Compressed memory being written
// to swap is backing storage whose ownership epoch changes exactly as a
// resident frame being compressed does: once the conversion begins, no fault
// may newly publish a translation of the compressed block the write-out is
// about to retire, every already published consumer must be proven gone in
// the director's fixed bounded quanta, and the completion or cancellation
// edge must finish exactly the transfer whose mutation was attempted. This
// target joins tarwin-mm's owner-aware compressed-to-swap conversion with
// the virt director's `.swapOut` backing-transfer machine without moving
// either mechanism out of its owner. Large fan-out costs bounded revocation
// quanta rather than one unbounded sweep, and a swapped block can never
// escape the ownership edge that retires its compressed storage. Because
// pressure may turn to another rung before write-out resumes, a quantum that
// cannot reach the conversion cancels its incomplete transfer before
// returning: completed revocations remain real progress, while live users are
// never stranded behind a mutation the pressure thread may not resume.

/// What one bounded swap-revocation step proved. A step executes at most one
/// director revocation batch. `readyForMutation` is the only truth the memory
/// mechanism may act on: it means the handoff ledger itself has entered
/// `readyForMutation` for this backing's swap transfer.
public struct VirtSwapRevocationReport {
  /// The memory-owner backing snapshot names compressed-block storage and can
  /// therefore be the source of a swap-out transfer.
  public var backingValid = false
  /// The ledger accepted or continued exactly this swap transfer.
  public var transferAccepted = false
  /// Status answered when the transfer was requested or continued.
  public var initialStatus: VirtTransferStatus? = nil
  /// The bounded revocation batch executed for this step, when consumers
  /// remained. Nil means the ledger was already empty and ready.
  public var batch: VirtTranslationRevocationBatchReport? = nil
  /// Every consumer of the backing epoch is revoked and swap write-out may
  /// retire the compressed block. Anything else means the conversion is
  /// forbidden in this quantum.
  public var readyForMutation = false
  /// An incomplete transfer was cancelled before the quantum returned. The
  /// revocations themselves remain real translation progress, while backing
  /// admission is open again instead of being stranded behind write-out the
  /// pressure thread may not resume.
  public var incompleteTransferCancelled = false
  /// Cancellation of an incomplete transfer refused. Correct serialized use
  /// cannot produce this after the transfer was accepted; it is coordination
  /// invariant evidence and never permission to convert.
  public var cancellationRefused = false

  public init() {}
}

/// The result of the post-mutation transfer edge of one swap conversion.
public enum VirtSwapTransferOutcome: Equatable, Sendable {
  /// Swap write-out replaced the backing and its compressed ownership epoch
  /// closed. The release is the ledger's exact handoff evidence.
  case completed(VirtBackingRelease)
  /// The conversion did not happen, so the transfer was cancelled and the
  /// still-compressed backing epoch reopened or closed unpublished.
  case cancelled
  /// The ledger refused the completion or cancellation. Correct serialized
  /// use cannot produce this after a truthful revocation drain; it is a
  /// coordination invariant failure and must stop the write-out batch.
  case refused
  /// The pre-mutation backing snapshot was absent or not compressed storage.
  case invalidBacking
}

private func virtSwapSource(
  object: MemoryObjectHandle, page: Int, backing: MemoryBackingIdentity
) -> VirtBackingIdentity? {
  guard backing.storage == .compressedBlock, backing.compressed != nil else { return nil }
  let identity = virtBackingIdentity(of: backing, object: object, page: page)
  guard identity.valid else { return nil }
  return identity
}

/// Request or continue swap ownership transfer of one compressed block and
/// execute at most one bounded revocation batch against it. The function
/// never loops to fan-out size: if 32 consumers are drained and more remain,
/// `readyForMutation` is false and the caller must refuse this conversion in
/// this quantum. Before returning, the incomplete transfer is cancelled again.
/// Swap write-out is pressure work whose next rung is never guaranteed: the
/// pass may meet its goal through cheaper memory, escalate to jetsam, or turn
/// back to compression, so admission may not stay closed after the memory
/// owner has stopped driving the mutation. Revocations already completed stay
/// complete because their translations were removed; a consumer that faults
/// again republishes and must be revoked by a later attempt. Cancellation also
/// intentionally invalidates cursor continuity through the ledger's transfer
/// key, so a later quantum scans the consumers then honestly published rather
/// than trusting a scan position captured while admission was closed.
///
/// `invalidate` is the translation owner's CPU or device invalidation port.
/// It runs inside the caller's memory-owner serialization and must not mutate
/// the director. The backing snapshot must be the memory owner's pre-revoke
/// snapshot of the same object page.
public func executeVirtSwapRevocation(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtSwapRevocationReport {
  var report = VirtSwapRevocationReport()
  guard let identity = virtSwapSource(object: object, page: page, backing: backing)
  else { return report }
  report.backingValid = true

  let status = director.beginBackingTransfer(
    identity, kind: .compressed, lease: nil, mutation: .swapOut)
  report.initialStatus = status
  switch status {
  case .ready:
    report.transferAccepted = true
    report.readyForMutation = true
  case .revokeRequired:
    report.transferAccepted = true
    let batch = director.executeTranslationRevocationBatch(
      identity, scope: virtBackingMutationRevocationScope(.swapOut),
      cursor: &cursor, invalidate: invalidate)
    report.batch = batch
    report.readyForMutation = director.handoffs.snapshot(of: identity)?.state
      == .readyForMutation
  case .invalid, .conflict:
    break
  }
  if report.transferAccepted && !report.readyForMutation {
    if director.cancelBackingTransfer(identity, mutation: .swapOut) {
      report.incompleteTransferCancelled = true
      _ = director.closeUnpublishedBacking(identity)
    } else {
      report.cancellationRefused = true
    }
  }
  return report
}

/// Finish the backing-transfer edge of one swap conversion. `swapped` is the
/// memory mechanism's outcome, never the caller's intention: true completes
/// and closes the old compressed backing epoch only after every owner has
/// genuinely been retargeted to the swap slot; false cancels the mutation
/// because the block remains compressed. Cancellation closes the coordination
/// record when no consumer or in-flight admission names it, so fixed handoff
/// storage does not accumulate across backing history, while a still-admitted
/// fault keeps the same open epoch because backing was never replaced.
public func finishVirtSwapTransfer(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity?,
  swapped: Bool,
  director: borrowing VirtFaultDirector
) -> VirtSwapTransferOutcome {
  guard let backing,
    let identity = virtSwapSource(object: object, page: page, backing: backing)
  else { return .invalidBacking }
  if swapped {
    guard let release = director.completeBackingTransfer(identity, mutation: .swapOut)
    else { return .refused }
    return .completed(release)
  }
  guard director.cancelBackingTransfer(identity, mutation: .swapOut)
  else { return .refused }
  _ = director.closeUnpublishedBacking(identity)
  return .cancelled
}

/// Evidence of one complete virt-joined compressed-to-swap conversion
/// attempt. Unlike the memory-image convenience path, the publication edge is
/// supplied by the caller, so sector-backed implementations can commit each
/// frame before answering a slot while translation revocation and object-owner
/// migration keep exactly the same ordering.
public struct VirtSwapConversionReport {
  /// The bounded revocation step. Only its `.readyForMutation` truth allowed
  /// publication to begin.
  public var revocation = VirtSwapRevocationReport()
  /// Non-nil once publication was attempted. Scratch, compressed-reference or
  /// backing write failure is publication failure, never object mutation.
  public var publicationOutcome: SwapPublicationOutcome? = nil
  /// Non-nil when ciphertext was published and owner adoption was attempted.
  public var adoption: CompressedSwapAdoption? = nil
  /// Exact abort evidence for a failed adoption that still owned an
  /// unconsumed publication. Nil after successful adoption or when publication
  /// itself never produced a frame.
  public var abort: SwapPublicationAbortReport? = nil
  /// Exact backing-transfer completion/cancellation edge.
  public var transferOutcome: VirtSwapTransferOutcome? = nil
  /// True only when every compressed owner was retargeted and the transfer
  /// completion was accepted. Publication or cancellation evidence may still
  /// be useful when this is false.
  public var converted = false

  public init() {}
}

/// Execute one revocation-first compressed-to-swap conversion whose swap
/// publication is committed through `publisher`. This is the reusable exact
/// join for backing that cannot expose a whole memory-image frame window: the
/// compressed bytes are copied into fixed scratch, the backing implementation
/// publishes and durably commits them before returning a slot, object owners
/// adopt that unconsumed publication with clone-shared reference cardinality,
/// and any failed adoption applies the publication abort discipline. The old
/// compressed backing epoch is completed only after owner adoption succeeds.
///
/// Ordering is strict:
///
/// 1. one bounded `.swapOut` revocation quantum must leave the director's
///    handoff ledger `readyForMutation`;
/// 2. publication may then write ciphertext but still moves no object owner;
/// 3. adoption either retargets every exact compressed owner or none;
/// 4. completion/cancellation finishes the pre-mutation transfer snapshot.
///
/// An incomplete fan-out is cancelled inside the revocation step before this
/// function returns, so the pressure pass is free never to resume this victim.
/// A publication whose adoption fails does not strand memory: compressed
/// backing remains intact, and abortable failure retires the ciphertext slot
/// before the transfer cancellation edge runs.
// Invariant: compressedScratch is pinned for this conversion and publisher is
// a non-escaping backing commitment edge. It must not retain the input bytes;
// the next conversion may reuse that scratch only after this conversion's
// ledger/object transaction and transfer edge are complete.
public func executeVirtSwapConversion(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  publisher: SwapSlotPublisher,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtSwapConversionReport {
  var report = VirtSwapConversionReport()
  report.revocation = executeVirtSwapRevocation(
    object: object, page: page, backing: backing,
    director: director, cursor: &revocationCursor, invalidate: invalidate)
  guard report.revocation.readyForMutation else {
    if report.revocation.incompleteTransferCancelled {
      report.transferOutcome = .cancelled
    }
    return report
  }

  guard let compressed = backing.compressed else {
    report.transferOutcome = finishVirtSwapTransfer(
      object: object, page: page, backing: backing, swapped: false, director: director)
    return report
  }
  let logicalBytes = Int(frameBytes(UInt64(space.pageSize), tagged: backing.tagged))
  let publicationOutcome = unsafe publishCompressedPageToSwap(
    segment: pool, page: compressed, logicalBytes: logicalBytes,
    tagged: backing.tagged, ledger: &ledger, key: key,
    nonceScratch: nonceScratch, publisher: publisher,
    scratch: compressedScratch)
  report.publicationOutcome = publicationOutcome
  var swapped = false
  if case .published(let publication) = publicationOutcome {
    let adoption = adoptSwapPublicationOwners(
      space: space, source: compressed, publication: publication,
      pool: &pool, ledger: &ledger)
    report.adoption = adoption
    if case .adopted = adoption {
      swapped = true
    } else {
      report.abort = abortUnconsumedSwapPublication(
        ledger: &ledger, publication: publication, adoption: adoption)
    }
  }
  report.transferOutcome = finishVirtSwapTransfer(
    object: object, page: page, backing: backing, swapped: swapped,
    director: director)
  if swapped, case .completed = report.transferOutcome {
    report.converted = true
  }
  return report
}

/// What one bounded virt-joined swap batch did. `base` is the owner-aware
/// batch outcome exactly as the unjoined mechanism counts it; the handoff
/// fields are the coordination evidence the base report cannot carry.
public struct VirtSwapBatchReport: Equatable, Sendable {
  /// Owner candidates, conversions, failures and exhaustion counted exactly
  /// as `ObjectSwapBatchReport` counts them.
  public var base = ObjectSwapBatchReport()
  /// Candidates whose backing transfer was requested or continued but whose
  /// consumer fan-out did not drain inside this quantum. The candidate is
  /// not charged a failure: its revocation is real progress the next
  /// serialized quantum resumes. Immediate repetition of the batch cannot
  /// pass over it, so a blocked candidate ends the batch exactly as a
  /// refusal does.
  public var blocked: UInt32 = 0
  /// Backing-transfer completion or cancellation calls that refused after
  /// revocation succeeded: coordination-invariant evidence, never candidate
  /// failure.
  public var transferFinishRefusals: UInt32 = 0
  /// Incomplete transfers cancelled before their quanta returned because the
  /// fan-out was not fully drained. Cancellation is the correctness edge that
  /// keeps backing admission open when this batch stops driving the mutation.
  public var incompleteTransferCancellations: UInt32 = 0
  /// Incomplete-transfer cancellations the ledger refused. Correct serialized
  /// use cannot produce this after the transfer was accepted; it is invariant
  /// evidence and never permission to convert.
  public var cancellationRefusals: UInt32 = 0

  public init() {}
}

/// Execute a bounded batch of complete compressed-to-swap conversions with
/// translation revocation and backing ownership joined through the
/// virtual-memory director, coldest first. At most `blocks` owner candidates
/// are attempted, clamped to `swapBatchExecutionLimit`.
///
/// For every selected candidate:
///
/// 1. its exact pre-mutation backing snapshot is taken;
/// 2. the `.swapOut` transfer of that compressed backing is requested or
///    continued and one bounded revocation batch drains its consumers. A
///    candidate whose fan-out is larger than one revocation quantum is not
///    converted in this quantum: the batch truthfully reports a blocked
///    conversion and stops, and the incomplete transfer is cancelled before
///    the quantum returns so backing admission is never stranded behind
///    write-out the pressure thread may not resume;
/// 3. only after the ledger itself is `readyForMutation` is ciphertext
///    published non-destructively, then tarwin-mm's owner-aware adoption
///    retargets every owner — clone-shared reference cardinality preserved,
///    compressed references dropped only after their owners name the swap
///    slot. This batch uses the memory-image publisher edge, while the public
///    conversion entry point admits sector-backed publishers;
/// 4. the transfer is then completed or cancelled on the exact pre-mutation
///    snapshot, so the compressed ownership epoch closes only when backing
///    genuinely moved.
///
/// Stopping discipline matches the unjoined batch: a conversion failure ends
/// the batch because the owner-aware candidate interface has no cursor past
/// the same compressed block, and a blocked candidate ends it because the
/// same candidate is the coldest convertible evidence the next selection
/// would reselect.
// Invariant: compressedScratch and nonceScratch are the caller's pinned
// storage for this batch. Each conversion bounds and slices them for the
// frame it handles before use; reuse begins only after that conversion's
// durable ledger and object state are complete.
/// Execute the bounded virt-joined swap batch through the fixed memory-image
/// publication edge. This convenience preserves the composition used when the
/// whole swap file is pinned memory; staged backing uses
/// `executeVirtSwapBatchWithPublisher` so each frame is durably committed
/// before owner adoption.
public func executeVirtSwapBatch(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtSwapBatchReport {
  var report = VirtSwapBatchReport()
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()
  while report.base.attempted < limit {
    guard let candidate = space.swapCandidate(pool: pool, coldThreshold: coldThreshold)
    else {
      report.base.exhaustedCandidates = true
      break
    }
    report.base.attempted += 1
    guard let backingBefore = space.backingIdentity(of: candidate.handle, page: candidate.page)
    else {
      report.base.failed += 1
      break
    }
    let revocation = executeVirtSwapRevocation(
      object: candidate.handle, page: candidate.page, backing: backingBefore,
      director: director, cursor: &revocationCursor, invalidate: invalidate)
    if revocation.incompleteTransferCancelled { report.incompleteTransferCancellations += 1 }
    if revocation.cancellationRefused { report.cancellationRefusals += 1 }
    guard revocation.readyForMutation else {
      report.blocked += 1
      break
    }
    // The memory-image edge uses the same publication/adoption transaction as
    // staged backing. Publication writes ciphertext first; adoption either
    // moves every exact compressed owner or none, and a failed adoption
    // abandons only a publication still carrying its transaction reference.
    var swapped = false
    if let compressed = backingBefore.compressed {
      let logicalBytes = Int(frameBytes(UInt64(space.pageSize), tagged: backingBefore.tagged))
      let outcome = unsafe publishCompressedPageToSwap(
        segment: pool, page: compressed, logicalBytes: logicalBytes,
        tagged: backingBefore.tagged, ledger: &ledger, key: key,
        scratch: compressedScratch, swapOutput: swapOutput,
        nonceScratch: nonceScratch)
      if case .published(let publication) = outcome {
        let adoption = adoptSwapPublicationOwners(
          space: space, source: compressed, publication: publication,
          pool: &pool, ledger: &ledger)
        if case .adopted = adoption {
          swapped = true
        } else {
          _ = abortUnconsumedSwapPublication(
            ledger: &ledger, publication: publication, adoption: adoption)
        }
      }
    }
    switch finishVirtSwapTransfer(
      object: candidate.handle, page: candidate.page, backing: backingBefore,
      swapped: swapped, director: director)
    {
    case .completed, .cancelled:
      break
    case .refused, .invalidBacking:
      report.transferFinishRefusals += 1
    }
    if swapped {
      report.base.swapped += 1
    } else {
      report.base.failed += 1
    }
    if !swapped || report.transferFinishRefusals != 0 { break }
  }
  return report
}

/// Execute the bounded virt-joined swap batch through a backing-specific
/// publication edge. The publisher runs only after revocation has proven the
/// compressed backing mutable and receives bytes already copied into fixed
/// scratch; its non-nil slot answer must mean ciphertext is complete in the
/// backing it owns. Owner adoption, abort discipline and transfer completion
/// are identical for every backing implementation. This is the entry point
/// sector-backed swap files use when one staging buffer must be committed
/// before the next frame may be encrypted.
public func executeVirtSwapBatchWithPublisher(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  publisher: SwapSlotPublisher,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtSwapBatchReport {
  var report = VirtSwapBatchReport()
  let limit = blocks < swapBatchExecutionLimit() ? blocks : swapBatchExecutionLimit()
  while report.base.attempted < limit {
    guard let candidate = space.swapCandidate(pool: pool, coldThreshold: coldThreshold)
    else {
      report.base.exhaustedCandidates = true
      break
    }
    report.base.attempted += 1
    guard let backingBefore = space.backingIdentity(of: candidate.handle, page: candidate.page)
    else {
      // A candidate handle is minted by the object space itself, so a missing
      // backing snapshot is an owner-index invariant failure. It is charged
      // as a failure rather than a blocked revocation: no transfer was ever
      // opened, and repetition would reselect the same broken evidence.
      report.base.failed += 1
      break
    }
    let conversion = unsafe executeVirtSwapConversion(
      object: candidate.handle, page: candidate.page, backing: backingBefore,
      space: space, pool: &pool, ledger: &ledger, key: key,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      publisher: publisher,
      director: director, revocationCursor: &revocationCursor,
      invalidate: invalidate)
    if conversion.revocation.incompleteTransferCancelled {
      report.incompleteTransferCancellations += 1
    }
    if conversion.revocation.cancellationRefused { report.cancellationRefusals += 1 }
    guard conversion.revocation.readyForMutation else {
      report.blocked += 1
      break
    }
    var swapped = false
    if case .adopted = conversion.adoption { swapped = true }
    switch conversion.transferOutcome {
    case .completed, .cancelled, nil:
      break
    case .refused, .invalidBacking:
      report.transferFinishRefusals += 1
    }
    if swapped {
      report.base.swapped += 1
    } else {
      report.base.failed += 1
    }
    if !swapped || report.transferFinishRefusals != 0 { break }
  }
  return report
}

/// Execute one victim-ordered swap rung through both swap-file growth policy
/// and the virtual-memory backing-transfer composition. This is the complete
/// write-out edge: file capacity is measured and extended before the ladder's
/// assignment is committed, while every conversion inside the resulting batch
/// still proves compressed consumers revoked and closes exactly its ownership
/// transfer. The two policies must meet here rather than in separate callers:
/// growth before revocation would be harmless but wasted, while growth after
/// victim selection would let a batch commit to slots the file does not yet
/// publish. Growth refusal caps only unwritten future capacity; already
/// published free slots remain usable exactly as the governed unjoined rung
/// requires.
/// Execute governed victim write-out through the fixed memory-image
/// publication edge. Staged backing uses
/// `executeGovernedVirtSwapVictimRungWithPublisher` so file growth policy and
/// per-frame durable commitment compose without pretending sector backing is
/// a pinned memory image.
public func executeGovernedVirtSwapVictimRung(
  governor: inout SwapFileGovernor,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool,
  extendFile: (UInt64, UInt64) -> Bool
) -> GovernedSwapVictimRungReport {
  // Prepare first and close the ledger access before victim execution. The
  // batch step below needs the same ledger for conversion, so routing through
  // a runner that itself holds `ledger` inout for its whole call would be
  // overlapping access rather than merely awkward layering.
  let plan = planGovernedSwapVictimWrite(
    governor: &governor, ledger: &ledger, pages: pages, extendFile: extendFile)
  var empty = SwapVictimRungReport()
  empty.assigned = pages
  guard !plan.geometryBlocked, plan.fileLimitedPages != 0 else {
    return GovernedSwapVictimRungReport(
      preparation: plan.preparation, freeSlots: plan.freeSlots,
      geometryBlocked: plan.geometryBlocked, rung: empty)
  }

  return withoutActuallyEscaping(invalidate) { invalidate in
    unsafe withoutActuallyEscaping(swapOutput) { swapOutput in
      var rung = executeSwapVictimRung(
        directory: &directory, thresholds: thresholds, pages: plan.fileLimitedPages
      ) { victim, coldThreshold, budget in
        var evidence: SwapVictimBatchEvidence? = nil
        let accessed = withPoolSegment(victim) { segment in
          let batch = unsafe executeVirtSwapBatch(
            space: space, pool: &segment, coldThreshold: coldThreshold, blocks: budget,
            ledger: &ledger, key: key, compressedScratch: compressedScratch,
            swapOutput: swapOutput, nonceScratch: nonceScratch,
            director: director, revocationCursor: &revocationCursor,
            invalidate: invalidate)
          let used = segment.usedBytes
          let coldest = compressedSegmentColdestAge(segment)
          evidence = SwapVictimBatchEvidence(
            report: batch.base,
            liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
            pageCount: compressedSegmentPageCount(segment),
            coldestAge: coldest,
            blocked: batch.blocked,
            transferFinishRefusals: batch.transferFinishRefusals,
            incompleteTransferCancellations: batch.incompleteTransferCancellations,
            cancellationRefusals: batch.cancellationRefusals)
        }
        guard accessed else { return nil }
        return evidence
      }
      rung.assigned = pages
      return GovernedSwapVictimRungReport(
        preparation: plan.preparation, freeSlots: plan.freeSlots,
        geometryBlocked: false, rung: rung)
    }
  }
}

/// Execute governed victim write-out through a backing-specific publication
/// edge. File growth is still planned before victim execution, while every
/// accepted frame is encrypted and committed by `publisher` inside its own
/// conversion before object owners move. The publisher is never a substitute
/// for the governor: it answers slot ciphertext writes, and the governor's
/// geometry decides which slots are writable file space.
public func executeGovernedVirtSwapVictimRungWithPublisher(
  governor: inout SwapFileGovernor,
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  publisher: SwapSlotPublisher,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool,
  extendFile: (UInt64, UInt64) -> Bool
) -> GovernedSwapVictimRungReport {
  // Prepare first and close the ledger access before victim execution. The
  // batch step below needs the same ledger for conversion, so routing through
  // a runner that itself holds `ledger` inout for its whole call would be
  // overlapping access rather than merely awkward layering.
  let plan = planGovernedSwapVictimWrite(
    governor: &governor, ledger: &ledger, pages: pages, extendFile: extendFile)
  var empty = SwapVictimRungReport()
  empty.assigned = pages
  guard !plan.geometryBlocked, plan.fileLimitedPages != 0 else {
    return GovernedSwapVictimRungReport(
      preparation: plan.preparation, freeSlots: plan.freeSlots,
      geometryBlocked: plan.geometryBlocked, rung: empty)
  }

  // As in `executeVirtSwapVictimRung`, these ports are non-escaping in fact:
  // they are handed through the victim-step composition only for the duration
  // of this serialized call and are never stored.
  return unsafe withoutActuallyEscaping(publisher) { publisher in
    withoutActuallyEscaping(invalidate) { invalidate in
      var rung = executeSwapVictimRung(
        directory: &directory, thresholds: thresholds, pages: plan.fileLimitedPages
      ) { victim, coldThreshold, budget in
        var evidence: SwapVictimBatchEvidence? = nil
        let accessed = withPoolSegment(victim) { segment in
          let batch = unsafe executeVirtSwapBatchWithPublisher(
            space: space, pool: &segment, coldThreshold: coldThreshold, blocks: budget,
            ledger: &ledger, key: key, compressedScratch: compressedScratch,
            nonceScratch: nonceScratch, publisher: publisher,
            director: director, revocationCursor: &revocationCursor,
            invalidate: invalidate)
          let used = segment.usedBytes
          let coldest = compressedSegmentColdestAge(segment)
          evidence = SwapVictimBatchEvidence(
            report: batch.base,
            liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
            pageCount: compressedSegmentPageCount(segment),
            coldestAge: coldest,
            blocked: batch.blocked,
            transferFinishRefusals: batch.transferFinishRefusals,
            incompleteTransferCancellations: batch.incompleteTransferCancellations,
            cancellationRefusals: batch.cancellationRefusals)
        }
        guard accessed else { return nil }
        return evidence
      }
      rung.assigned = pages
      return GovernedSwapVictimRungReport(
        preparation: plan.preparation, freeSlots: plan.freeSlots,
        geometryBlocked: false, rung: rung)
    }
  }
}

/// Execute the victim-ordered swap rung with translation revocation and
/// backing ownership joined through the virtual-memory director. This is the
/// production-shaped composition of the two owned mechanisms for section
/// 13.7: victims are attempted in the directory's exact coldest-first order,
/// every conversion inside them first proves the compressed backing's
/// consumers revoked in bounded quanta, and each conversion's completion or
/// cancellation edge finishes exactly the transfer whose mutation ran.
///
/// The victim pass is the quantum and this runner is the ladder-assignment
/// join, exactly as `executeSwapVictimRung` composes the unjoined batch. A
/// victim whose coldest candidate is still draining large fan-out reports
/// zero production for the quantum; the rung then stops because victim
/// reselection cannot cure the coordination state. The candidate's incomplete
/// transfer has already been cancelled, so users are not locked out while the
/// ladder chooses whether another pressure pass ever returns to swap.
/// Execute the victim-ordered virt-joined swap rung through the fixed
/// memory-image publication edge. Staged backing uses
/// `executeVirtSwapVictimRungWithPublisher` so its own per-frame commit edge
/// composes with the same victim ordering and revocation discipline.
public func executeVirtSwapVictimRung(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> SwapVictimRungReport {
  // These closures are passed directly into the non-escaping mechanism ports.
  // The victim step is itself invoked through the composition's segment-access
  // port, so the invalidation and frame-sink ports must be escapable in name
  // for the duration of this one serialized call; neither is stored.
  return withoutActuallyEscaping(invalidate) { invalidate in
    unsafe withoutActuallyEscaping(swapOutput) { swapOutput in
      executeSwapVictimRung(
        directory: &directory, thresholds: thresholds, pages: pages
      ) { victim, coldThreshold, budget in
        var evidence: SwapVictimBatchEvidence? = nil
        let accessed = withPoolSegment(victim) { segment in
          let batch = unsafe executeVirtSwapBatch(
            space: space, pool: &segment, coldThreshold: coldThreshold, blocks: budget,
            ledger: &ledger, key: key, compressedScratch: compressedScratch,
            swapOutput: swapOutput, nonceScratch: nonceScratch,
            director: director, revocationCursor: &revocationCursor,
            invalidate: invalidate)
          let used = segment.usedBytes
          let coldest = compressedSegmentColdestAge(segment)
          evidence = SwapVictimBatchEvidence(
            report: batch.base,
            liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
            pageCount: compressedSegmentPageCount(segment),
            coldestAge: coldest,
            blocked: batch.blocked,
            transferFinishRefusals: batch.transferFinishRefusals,
            incompleteTransferCancellations: batch.incompleteTransferCancellations,
            cancellationRefusals: batch.cancellationRefusals)
        }
        guard accessed else { return nil }
        return evidence
      }
    }
  }
}

/// Execute victim-ordered virt-joined write-out through a backing-specific
/// publication edge. Victim ordering, bounded revocation quanta, incomplete
/// transfer cancellation, clone-owner adoption and transfer completion are
/// unchanged; only the durable slot-commit mechanism is supplied by the
/// caller. This keeps staged backing honest without moving TRFS or another
/// storage implementation into the memory-owner layer.
public func executeVirtSwapVictimRungWithPublisher(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  compressedScratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  publisher: SwapSlotPublisher,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> SwapVictimRungReport {
  // These closures are passed directly into the non-escaping mechanism ports.
  // The victim step is itself invoked through the composition's segment-access
  // port, so the invalidation port must be escapable in name for the duration
  // of this one serialized call; it never escapes the call, because every
  // port here runs inside it and none is stored.
  return unsafe withoutActuallyEscaping(publisher) { publisher in
    withoutActuallyEscaping(invalidate) { invalidate in
      executeSwapVictimRung(
        directory: &directory, thresholds: thresholds, pages: pages
      ) { victim, coldThreshold, budget in
      var evidence: SwapVictimBatchEvidence? = nil
      let accessed = withPoolSegment(victim) { segment in
        let batch = unsafe executeVirtSwapBatchWithPublisher(
          space: space, pool: &segment, coldThreshold: coldThreshold, blocks: budget,
          ledger: &ledger, key: key, compressedScratch: compressedScratch,
          nonceScratch: nonceScratch, publisher: publisher,
          director: director, revocationCursor: &revocationCursor,
          invalidate: invalidate)
        let used = segment.usedBytes
        let coldest = compressedSegmentColdestAge(segment)
        evidence = SwapVictimBatchEvidence(
          report: batch.base,
          liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
          pageCount: compressedSegmentPageCount(segment),
          coldestAge: coldest,
          blocked: batch.blocked,
          transferFinishRefusals: batch.transferFinishRefusals,
          incompleteTransferCancellations: batch.incompleteTransferCancellations,
          cancellationRefusals: batch.cancellationRefusals)
      }
      guard accessed else { return nil }
      return evidence
    }
    }
  }
}
