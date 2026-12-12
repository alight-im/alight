import KCore
import TarwinMM

// Resident compression execution in depth (decision RC-024). tarwin-mm owns
// the exact resident-page candidate index and the single-page compression
// mechanism; this executor turns the ladder's compression assignment into a
// bounded batch. Its two rules are the ones every composition would otherwise
// repeat: translations are revoked before the resident frame is copied and
// released, and memory tags are never dropped merely because the owner cannot
// tell the allocator whether they are zero. The batch is separate from policy
// for the same reason as the compactor's: selection, failure discipline and
// accounting are mechanism invariants, not decisions a pressure pass should
// reimplement.

/// The most resident pages one compression execution pass attempts. The fixed
/// quantum is the compactor and swap batch's 32-block quantum: one attempt is
/// bounded by one base page copied and LZ4-compressed, so the pass is a small
/// bounded amount of memory-bandwidth work even when the pass goal is large.
/// Larger deficits are met by repeated pressure passes, each against a fresh
/// availability snapshot, rather than by holding the memory lock through an
/// unbounded sweep.
public func compressionBatchExecutionLimit() -> UInt32 { 32 }

/// Completion port of the backing-transfer epoch revocation proved before
/// one compression attempt. `backingBefore` is the exact memory-owner backing
/// snapshot taken before revocation and copying; `compressed` is whether the
/// object mutation replaced it. The port answers true when it completed that
/// replacement or cancelled the unperformed mutation exactly. A false answer
/// is a coordination invariant failure: the batch records it and stops rather
/// than reusing or abandoning backing ownership state it can no longer trust.
/// The backing snapshot is nil only when the object entry itself cannot be
/// classified, in which case no transfer port could have admitted the page.
public typealias CompressionTransferFinish = (
  _ object: MemoryObjectHandle,
  _ page: Int,
  _ backingBefore: MemoryBackingIdentity?,
  _ compressed: Bool
) -> Bool

/// What one bounded compression batch did. Counts are logical resident pages,
/// not compressed bytes: selection and stopping are in pages because one
/// page's work is bounded by the architecture page geometry while its
/// compressed size is data-dependent.
public struct CompressionBatchReport: Equatable, Sendable {
  /// Candidates selected from the object space's age-indexed compression
  /// candidate class.
  public var attempted: UInt32 = 0
  /// Candidates whose resident frames were replaced by compressed blocks.
  public var compressed: UInt32 = 0
  /// Compressed pages whose frames include the packed memory tags. This count
  /// is evidence that section 13.11's tags travel with the page rather than
  /// being implicitly zeroed by reclamation.
  public var tagged: UInt32 = 0
  /// The candidate at which the batch stopped because revocation or the
  /// compression mechanism refused it. The object-space candidate interface
  /// has no failure cursor, so the batch deliberately stops rather than
  /// selecting the same still-resident candidate forever.
  public var failed: UInt32 = 0
  /// True when no candidate remained before the execution budget was spent.
  public var exhaustedCandidates: Bool = false
  /// True when the caller's scratch cannot represent even an untagged logical
  /// frame. Nothing is attempted in that state: scratch geometry is a
  /// composition invariant, not a per-candidate failure.
  public var scratchTooSmall: Bool = false
  /// Backing-transfer completion or cancellation calls that refused after
  /// revocation succeeded. This is coordination-invariant evidence rather
  /// than candidate failure; a successful compression in the same batch still
  /// counts as compressed because the object mutation genuinely happened.
  public var transferFinishRefusals: UInt32 = 0

  public init() {}
}

/// True when another compression batch may have work: the effective budget
/// was spent before the candidate index ran out, and the batch did not stop
/// at a candidate that immediate repetition would reselect.
public func compressionBatchWorkRemains(
  _ report: CompressionBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 || report.scratchTooSmall
    || report.transferFinishRefusals != 0
  { return false }
  let effective = budget < compressionBatchExecutionLimit() ? budget : compressionBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}

/// The number of live compressed blocks in one segment. The segment maintains
/// this cardinality incrementally with store and final-reference discard, so
/// directory accounting is constant time even as compressed-pool shard
/// geometry grows; it never scans compressed blocks, free slots or shards.
public func compressedSegmentPageCount(
  _ segment: borrowing CompressedSegment
) -> UInt32 {
  let total = UInt64(segment.liveBlockCount)
  let maximum = UInt64(UInt32.max)
  return UInt32(total < maximum ? total : maximum)
}

/// Publish one segment's current accounting to the pool directory. This is
/// the only update composition code needs after a batch of mutations: totals
/// are absolute rather than deltas, so a missed or retried batch cannot drift
/// the directory away from the segment it describes. Answers false when the
/// directory slot does not name a live segment.
public func noteCompressedSegmentAccounting(
  directory: inout CompressedPoolDirectory,
  segmentIndex: Int,
  segment: borrowing CompressedSegment
) -> Bool {
  guard directory.record(segmentIndex) != nil else { return false }
  let used = UInt64(segment.usedBytes)
  let maximum = UInt64(UInt32.max)
  let liveBytes = UInt32(used < maximum ? used : maximum)
  directory.noteStored(
    segmentIndex, liveBytes: liveBytes,
    pageCount: compressedSegmentPageCount(segment))
  return true
}

/// Execute one bounded batch of resident anonymous-page compressions, coldest
/// first through tarwin-mm's indexed candidate class. At most `blocks`
/// candidates are attempted, clamped to `compressionBatchExecutionLimit`.
///
/// A successful compression removes the candidate from the resident candidate
/// index, so the next coldest-first query makes progress. A failure stops the
/// batch: the failed candidate remains resident and the public candidate
/// interface has no cursor that would let this executor skip it without
/// reselecting it forever. Failure is either pass-global (scratch or pool
/// capacity), translation revocation that must be retried as a whole, or
/// evidence that object memory's candidate invariant refused conversion;
/// none justifies spinning on the same block for the rest of a bounded pass.
///
/// Tags are handled exactly. The executor first attempts the untagged logical
/// frame, which succeeds precisely for a frame whose tags are all zero. When
/// it does not, the same page is compressed as a tagged frame. Thus a nonzero
/// MTE tag set is compressed alongside its page as sections 13.6 and 13.11
/// require, while the common all-zero frame does not pay for a tag area. The
/// caller's scratch must have room for the tagged frame when tag preservation
/// can be needed; slicing here makes each `compressPage` call see the exact
/// logical size tarwin-mm requires.
// Invariant: frameScratch is the caller's pinned storage for this pass. Every
// sub-buffer formed here is no longer than frameScratch because its byte count
// is checked first, and reuse begins only after tarwin-mm has either installed
// the compressed reference or left the resident representation untouched.
public func executeCompressionBatch<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  pool: inout CompressedSegment,
  poolSegment: Int,
  directory: inout CompressedPoolDirectory,
  coldThreshold: UInt8,
  blocks: UInt32,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  revokeTranslations: PageTranslationRevoke,
  finishTransfer: CompressionTransferFinish = { _, _, _, _ in true }
) -> CompressionBatchReport {
  var report = CompressionBatchReport()
  let untaggedBytes64 = frameBytes(UInt64(space.pageSize), tagged: false)
  let taggedBytes64 = frameBytes(UInt64(space.pageSize), tagged: true)
  guard untaggedBytes64 != 0, taggedBytes64 != 0,
    untaggedBytes64 <= UInt64(Int.max), taggedBytes64 <= UInt64(Int.max),
    frameScratch.count >= Int(untaggedBytes64)
  else {
    report.scratchTooSmall = true
    return report
  }
  // Invariant: the scratch is the caller's initialized memory for its whole
  // count, so the positive count the guard proved has a base address; the
  // slices formed below write only positions inside that count.
  guard let base = frameScratch.baseAddress else {
    report.scratchTooSmall = true
    return report
  }
  let untaggedBytes = Int(untaggedBytes64)
  let taggedBytes = Int(taggedBytes64)
  let limit = blocks < compressionBatchExecutionLimit() ? blocks : compressionBatchExecutionLimit()

  while report.attempted < limit {
    guard let candidate = space.compressionCandidate(coldThreshold: coldThreshold)
    else {
      report.exhaustedCandidates = true
      break
    }
    report.attempted += 1
    let backingBefore = space.backingIdentity(of: candidate.handle, page: candidate.page)
    guard revokeTranslations(candidate.handle, candidate.page..<(candidate.page + 1)) else {
      report.failed += 1
      break
    }

    var compressed = false
    var compressedTagged = false
    let untaggedScratch = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same scratch allocation with the same count bound, so every write stays inside the pinned scratch.
      start: base, count: untaggedBytes)
    compressed = unsafe space.compressPage(  // Invariant: space is the pinned object space for the batch lifetime; the scratch and pool passed are live storage borrowed for the call.
      candidate.handle, page: candidate.page, tagged: false,
      scratch: untaggedScratch, pool: &pool, table: &table)
    if !compressed && frameScratch.count >= taggedBytes {
      let taggedScratch = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same scratch allocation with the same count bound, so every write stays inside the pinned scratch.
        start: base, count: taggedBytes)
      compressed = unsafe space.compressPage(  // Invariant: space is the pinned object space for the batch lifetime; the scratch and pool passed are live storage borrowed for the call.
        candidate.handle, page: candidate.page, tagged: true,
        scratch: taggedScratch, pool: &pool, table: &table)
      compressedTagged = compressed
    }

    if compressed {
      report.compressed += 1
      if compressedTagged { report.tagged += 1 }
    } else {
      report.failed += 1
    }
    if !finishTransfer(candidate.handle, candidate.page, backingBefore, compressed) {
      report.transferFinishRefusals += 1
    }
    if !compressed || report.transferFinishRefusals != 0 { break }
  }

  // Absolute accounting after the batch, not a delta per mechanism attempt:
  // compression can fail after pool-internal work has been rolled back, while
  // the directory's contract is the segment's observable total state.
  _ = noteCompressedSegmentAccounting(
    directory: &directory, segmentIndex: poolSegment, segment: pool)
  return report
}
