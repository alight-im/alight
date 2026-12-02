import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Background recompression backing handoff composition in depth. The
// compressed pool's LZ4-to-zstd maintenance replaces the compressed identity
// an object owner names. That mutation is outside the fault path, so the
// reverse index and backing epoch must prove the old storage drained before
// tarwin-mm retargets the owner. Compressed storage is not ordinarily
// publishable translation backing, but an in-flight fault may still have
// classified it; closing the old epoch is exactly the race proof that fault
// needs. Clone sharing makes recompression conservative: one owner's
// conversion can leave the source block alive for another owner, yet the
// coordination key is storage-wide. Completing the transfer therefore closes
// the old ledger epoch for every later admission and lets a still-live shared
// source reopen honestly on its next fault, rather than pretending ownership
// tracking can distinguish what the storage key deliberately does not.

private func virtRecompressionSource(
  object: MemoryObjectHandle, page: Int, backing: MemoryBackingIdentity
) -> VirtBackingIdentity? {
  guard backing.storage == .compressedBlock, backing.compressed != nil else { return nil }
  let identity = virtBackingIdentity(of: backing, object: object, page: page)
  return identity.valid ? identity : nil
}

/// What one bounded recompression-revocation step proved. As with initial
/// compression, `readyForMutation` is the only state the memory mechanism may
/// act on. An incomplete transfer is cancelled before the opportunistic
/// maintenance quantum returns, so backing admission never remains closed for
/// work the compactor may not resume promptly.
public struct VirtRecompressionRevocationReport {
  public var backingValid = false
  public var transferAccepted = false
  public var initialStatus: VirtTransferStatus? = nil
  public var batch: VirtTranslationRevocationBatchReport? = nil
  public var readyForMutation = false
  public var incompleteTransferCancelled = false
  public var cancellationRefused = false

  public init() {}
}

/// Request the recompression transfer of one compressed block and execute at
/// most one bounded revocation batch against it. The backing snapshot must be
/// the memory owner's pre-mutation snapshot of the same object page. Large or
/// refused fan-out is progress but not permission: the incomplete transfer is
/// cancelled, revoked consumers stay revoked, and a later quantum starts from
/// the consumers then honestly published.
public func executeVirtRecompressionRevocation(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtRecompressionRevocationReport {
  var report = VirtRecompressionRevocationReport()
  guard let identity = virtRecompressionSource(object: object, page: page, backing: backing)
  else { return report }
  report.backingValid = true

  let status = director.beginBackingTransfer(
    identity, kind: .compressed, lease: nil, mutation: .recompression)
  report.initialStatus = status
  switch status {
  case .ready:
    report.transferAccepted = true
    report.readyForMutation = true
  case .revokeRequired:
    report.transferAccepted = true
    let batch = director.executeTranslationRevocationBatch(
      identity, scope: virtBackingMutationRevocationScope(.recompression),
      cursor: &cursor, invalidate: invalidate)
    report.batch = batch
    report.readyForMutation = director.handoffs.snapshot(of: identity)?.state
      == .readyForMutation
  case .invalid, .conflict:
    break
  }
  if report.transferAccepted && !report.readyForMutation {
    if director.cancelBackingTransfer(identity, mutation: .recompression) {
      report.incompleteTransferCancelled = true
      _ = director.closeUnpublishedBacking(identity)
    } else {
      report.cancellationRefused = true
    }
  }
  return report
}

/// The post-mutation transfer edge of one recompression attempt.
public enum VirtRecompressionTransferOutcome: Equatable, Sendable {
  case completed(VirtBackingRelease)
  case cancelled
  case refused
  case invalidBacking
}

/// Finish the backing-transfer edge of one recompression attempt.
/// `recompressed` is the memory mechanism's outcome: true only after the
/// object entry genuinely names the zstd replacement. Failure cancels the
/// transfer because the source backing remains the object owner's backing.
public func finishVirtRecompressionTransfer(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity?,
  recompressed: Bool,
  director: borrowing VirtFaultDirector
) -> VirtRecompressionTransferOutcome {
  guard let backing,
    let identity = virtRecompressionSource(object: object, page: page, backing: backing)
  else { return .invalidBacking }
  if recompressed {
    guard let release = director.completeBackingTransfer(identity, mutation: .recompression)
    else { return .refused }
    return .completed(release)
  }
  guard director.cancelBackingTransfer(identity, mutation: .recompression)
  else { return .refused }
  _ = director.closeUnpublishedBacking(identity)
  return .cancelled
}

/// What one virt-joined owner-aware recompression batch did. `base` keeps
/// tarwin-mm's conversion counts exact: only candidates whose revocation
/// drained and whose conversion mechanism was invoked count as attempted.
/// Blocked candidates are separate because their bounded revocation work is
/// real even though no conversion ran.
public struct VirtObjectRecompressionBatchReport: Equatable, Sendable {
  public var base = ObjectRecompressionBatchReport()
  /// Candidates whose fan-out did not drain in one revocation quantum or
  /// whose transfer was coordination-refused. The batch stops because the
  /// owner-aware selector would reselect the same still-LZ4 candidate.
  public var blocked: UInt32 = 0
  /// Transfer completion or cancellation refusals after the mechanism ran:
  /// coordination-invariant evidence, never candidate failure.
  public var transferFinishRefusals: UInt32 = 0

  public init() {}
}

/// Execute a bounded owner-aware LZ4-to-zstd recompression batch with
/// translation revocation and backing ownership joined through the virtual
/// memory director. Candidate selection, age inheritance, owner retargeting
/// and stopping discipline remain tarwin-mm's mechanism; this composition
/// adds the exact pre-mutation revocation and post-mutation epoch edge.
public func executeVirtObjectRecompressionBatch<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  coldThreshold: UInt8,
  blocks: UInt32,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  workspace: inout ZstdWorkspace,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtObjectRecompressionBatchReport {
  var report = VirtObjectRecompressionBatchReport()
  let limit = blocks < recompressionExecutionLimit() ? blocks : recompressionExecutionLimit()
  while report.base.attempted + report.blocked < limit {
    guard let candidate = space.zstdRecompressionCandidate(
      pool: pool, coldThreshold: coldThreshold)
    else {
      report.base.exhaustedCandidates = true
      break
    }
    guard let backingBefore = space.backingIdentity(of: candidate.handle, page: candidate.page)
    else {
      report.base.failed += 1
      break
    }
    let revocation = executeVirtRecompressionRevocation(
      object: candidate.handle, page: candidate.page, backing: backingBefore,
      director: director, cursor: &revocationCursor, invalidate: invalidate)
    guard revocation.readyForMutation else {
      report.blocked += 1
      break
    }

    report.base.attempted += 1
    let recompressed = unsafe space.recompressCompressedPage(
      candidate.handle, page: candidate.page, pool: &pool, scratch: scratch,
      table: &table, workspace: &workspace)
    switch finishVirtRecompressionTransfer(
      object: candidate.handle, page: candidate.page, backing: backingBefore,
      recompressed: recompressed, director: director)
    {
    case .completed, .cancelled:
      break
    case .refused, .invalidBacking:
      report.transferFinishRefusals += 1
    }
    if recompressed {
      report.base.recompressed += 1
    } else {
      report.base.failed += 1
    }
    if !recompressed || report.transferFinishRefusals != 0 { break }
  }
  return report
}

/// True when another virt-joined recompression batch may immediately have
/// useful work. Blocked revocation and transfer-edge refusals are not useful
/// immediate repetition: they require newly published consumers to drain or
/// the coordination invariant to change first. A full conversion quantum with
/// candidates still present may continue in the next serialized batch.
public func virtObjectRecompressionBatchWorkRemains(
  _ report: VirtObjectRecompressionBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.base.failed != 0 || report.blocked != 0
    || report.transferFinishRefusals != 0
  {
    return false
  }
  let effective = budget < recompressionExecutionLimit() ? budget : recompressionExecutionLimit()
  return report.base.attempted == effective && !report.base.exhaustedCandidates
}

/// Execute one bounded victim-ordered pool-wide recompression pass with the
/// same backing-transfer join. Victim selection and codec-specific aging
/// republication remain `executeRecompressionVictimPass`'s exact ordering;
/// every victim batch is the virt-joined owner conversion above.
public func executeVirtRecompressionVictimPass<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  blocks: UInt32,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  workspace: inout ZstdWorkspace,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> RecompressionVictimPassReport {
  return withoutActuallyEscaping(invalidate) { invalidate in
    return executeRecompressionVictimPass(
      directory: &directory, thresholds: thresholds, blocks: blocks
    ) { victim, coldThreshold, budget in
      var evidence: RecompressionVictimBatchEvidence? = nil
      let accessed = withPoolSegment(victim) { segment in
        let batch = unsafe executeVirtObjectRecompressionBatch(
          space: space, pool: &segment, coldThreshold: coldThreshold, blocks: budget,
          scratch: scratch, table: &table, workspace: &workspace,
          director: director, revocationCursor: &revocationCursor,
          invalidate: invalidate)
        let used = segment.usedBytes
        evidence = RecompressionVictimBatchEvidence(
          report: batch.base,
          liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
          pageCount: compressedSegmentPageCount(segment),
          coldestAge: compressedSegmentColdestAge(segment),
          coldestLZ4Age: compressedSegmentColdestLZ4Age(segment),
          blocked: batch.blocked,
          transferFinishRefusals: batch.transferFinishRefusals)
      }
      guard accessed else { return nil }
      return evidence
    }
  }
}
