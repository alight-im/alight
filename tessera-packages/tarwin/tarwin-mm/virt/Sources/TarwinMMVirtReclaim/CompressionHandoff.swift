import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt

// Compression backing handoff composition in depth. tarwin-mm's compression
// mechanism correctly requires translations to be revoked before a resident
// frame is copied and released, while the virt director owns the exact
// reverse-index and backing-epoch machine that proves those translations are
// gone. This target joins them without moving either mechanism out of its
// owner: one page's transfer is requested before compression, revocation is
// drained in the director's fixed bounded quanta, and the compression batch's
// post-mutation port completes or cancels exactly the epoch whose mutation
// was attempted. Large fan-out therefore costs bounded batches rather than
// one unbounded revocation sweep, and a compressed frame can never escape
// the ownership edge that makes its old resident frame reusable.

/// What one bounded compression-revocation step proved. A step executes at
/// most one director revocation batch. `readyForMutation` is the only truth
/// the memory mechanism may act on: it means the handoff ledger itself has
/// entered `readyForMutation` for this backing's compression transfer.
public struct VirtCompressionRevocationReport {
  /// The memory-owner backing snapshot names resident-frame storage and can
  /// therefore be the source of a compression transfer.
  public var backingValid = false
  /// The ledger accepted or continued exactly this compression transfer.
  public var transferAccepted = false
  /// Status answered when the transfer was requested or continued.
  public var initialStatus: VirtTransferStatus? = nil
  /// The bounded revocation batch executed for this step, when consumers
  /// remained. Nil means the ledger was already empty and ready.
  public var batch: VirtTranslationRevocationBatchReport? = nil
  /// Every consumer of the backing epoch is revoked and compression may
  /// replace the frame. Anything else means the object mutation is forbidden.
  public var readyForMutation = false

  public init() {}
}

/// The result of the post-mutation transfer edge of one compression attempt.
public enum VirtCompressionTransferOutcome: Equatable, Sendable {
  /// Compression replaced the backing and its old ownership epoch closed.
  /// The release is the ledger's exact handoff evidence; resident anonymous
  /// compression normally carries no lease.
  case completed(VirtBackingRelease)
  /// Compression did not replace the backing, so the transfer was cancelled
  /// and the still-resident backing epoch reopened or closed unpublished.
  case cancelled
  /// The ledger refused the completion or cancellation. Correct serialized
  /// use cannot produce this after a truthful revocation drain; it is a
  /// coordination invariant failure and must stop the reclamation batch.
  case refused
  /// The pre-mutation backing snapshot was absent or not resident storage.
  case invalidBacking
}

private func virtCompressionSource(
  object: MemoryObjectHandle, page: Int, backing: MemoryBackingIdentity
) -> (identity: VirtBackingIdentity, kind: VirtBackingKind)? {
  guard backing.storage == .residentFrame, backing.frame >= 0 else { return nil }
  let identity = virtBackingIdentity(of: backing, object: object, page: page)
  guard identity.valid else { return nil }
  return (identity, backing.exclusive ? .resident : .copyOnWrite)
}

/// Request or continue compression ownership transfer of one resident frame
/// and execute at most one bounded revocation batch against it. The function
/// never loops to fan-out size: if 32 consumers are drained and more remain,
/// `readyForMutation` is false and the caller must refuse this memory
/// mechanism invocation. Its cursor survives in caller-owned fixed state, so
/// the next serialized quantum resumes exactly after the nodes this one had
/// not examined instead of rescanning sharing history.
///
/// `invalidate` is the translation owner's CPU or device invalidation port.
/// It runs inside the caller's memory-owner serialization and must not mutate
/// the director. The backing snapshot must be the memory owner's pre-revoke
/// snapshot of the same object page.
public func executeVirtCompressionRevocation(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtCompressionRevocationReport {
  var report = VirtCompressionRevocationReport()
  guard let source = virtCompressionSource(object: object, page: page, backing: backing)
  else { return report }
  report.backingValid = true

  let status = director.beginBackingTransfer(
    source.identity, kind: source.kind, lease: nil, mutation: .compression)
  report.initialStatus = status
  switch status {
  case .ready:
    report.transferAccepted = true
    report.readyForMutation = true
  case .revokeRequired:
    report.transferAccepted = true
    let batch = director.executeTranslationRevocationBatch(
      source.identity, scope: .allConsumers, cursor: &cursor, invalidate: invalidate)
    report.batch = batch
    report.readyForMutation = director.handoffs.snapshot(of: source.identity)?.state
      == .readyForMutation
  case .invalid, .conflict:
    break
  }
  return report
}

/// Finish the backing-transfer edge of one compression attempt. `compressed`
/// is the memory mechanism's outcome, never the caller's intention: true
/// completes and closes the old resident backing epoch only after the object
/// entry has genuinely moved to compressed storage; false cancels the
/// mutation because the frame remains resident. Cancellation closes the
/// coordination record when no consumer or in-flight admission names it, so
/// fixed handoff storage does not accumulate across backing history, but a
/// still-admitted fault keeps the same open epoch because backing was never
/// replaced.
public func finishVirtCompressionTransfer(
  object: MemoryObjectHandle,
  page: Int,
  backing: MemoryBackingIdentity?,
  compressed: Bool,
  director: borrowing VirtFaultDirector
) -> VirtCompressionTransferOutcome {
  guard let backing,
    let source = virtCompressionSource(object: object, page: page, backing: backing)
  else { return .invalidBacking }
  if compressed {
    guard let release = director.completeBackingTransfer(
      source.identity, mutation: .compression)
    else { return .refused }
    return .completed(release)
  }
  guard director.cancelBackingTransfer(source.identity, mutation: .compression)
  else { return .refused }
  _ = director.closeUnpublishedBacking(source.identity)
  return .cancelled
}

/// Execute the pool-wide compression rung with translation revocation and
/// backing ownership joined through the virtual-memory director. This is the
/// production-shaped composition of the two owned mechanisms: for every
/// selected candidate the reverse index is drained in bounded quanta before
/// tarwin-mm may copy or release the resident frame, and the batch's exact
/// pre-mutation backing snapshot then completes or cancels the transfer.
///
/// A candidate whose fan-out is larger than one revocation quantum is not
/// compressed in that quantum. The mechanism truthfully reports a blocked
/// compression attempt, the transfer and cursor remain valid, and the next
/// pressure quantum resumes rather than restarting or violating the bounded
/// critical-section rule. Once the ledger is empty the same invocation chain
/// compresses and closes the old backing epoch before production is counted.
public func executeVirtPoolCompressionRung<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  coldThreshold: UInt8,
  pages: UInt64,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  withPoolSegment: PoolSegmentAccess,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> PoolCompressionRungReport {
  // These closures are passed directly into the non-escaping mechanism ports.
  // Keeping them at the call edge is required by Swift ownership: both capture
  // borrowed coordination state and must never become independently escaping
  // closure values.
  return unsafe executePoolCompressionRung(
    space: space, directory: &directory, coldThreshold: coldThreshold,
    pages: pages, frameScratch: frameScratch, table: &table,
    withPoolSegment: withPoolSegment,
    revokeTranslations: { object, pageRange in
      guard pageRange.count == 1 else { return false }
      let page = pageRange.lowerBound
      guard let backing = space.backingIdentity(of: object, page: page) else { return false }
      return executeVirtCompressionRevocation(
        object: object, page: page, backing: backing, director: director,
        cursor: &revocationCursor, invalidate: invalidate).readyForMutation
    },
    finishTransfer: { object, page, backing, compressed in
      switch finishVirtCompressionTransfer(
        object: object, page: page, backing: backing, compressed: compressed,
        director: director)
      {
      case .completed, .cancelled:
        return true
      case .refused, .invalidBacking:
        return false
      }
    })
}
