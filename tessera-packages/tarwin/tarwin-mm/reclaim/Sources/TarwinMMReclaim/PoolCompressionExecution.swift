import KCore
import TarwinMM

// Multi-segment compression execution in depth. `executeCompressionBatch`
// compresses cold resident pages into one segment the caller holds; the pool
// of section 13.6 is many segments under a directory, and a batch that stops
// when its one segment fills abandons memory the ladder is owed while other
// segments hold room. This executor is the pool-wide join: every candidate
// is stored through the directory's best-fit placement, placement failure
// falls back to the fullest-free overflow segment exactly once, and absolute
// accounting is republished for the segment each store lands in before the
// next candidate is selected, so best-fit ordering inside one batch follows
// the pool the batch itself is changing.
//
// The selection bound is the untagged logical frame. A compression worth
// making never produces output larger than the frame it came from — a page
// whose output does not shrink is not compressed memory, it is resident
// memory paying a decompression at every touch forever — so a segment whose
// free space reaches the untagged frame bound can hold any worthwhile
// untagged store, and a failure of the untagged attempt there is never
// capacity. The tagged fallback's frame is one thirty-second larger; a
// tagged output landing in the narrow window between the two bounds is the
// one store an adequate segment can wrongly refuse, a bounded
// misclassification priced against excluding every exactly-one-frame
// segment from the pool forever. Below the bound no proof exists because
// output size is unknowable before the atomic copy-and-store; the overflow
// segment is then the only honest attempt, because no other active segment
// has more room.

/// The serialized port into the composition's segment storage. Runs `body`
/// against the live segment the directory's `index` names and answers true,
/// or answers false without running `body` when the directory names a
/// segment the composition does not hold — a composition invariant failure,
/// which ends the batch rather than compressing into records that describe
/// nothing. The body is non-escaping and runs inside the caller's memory
/// serialization exactly once.
public typealias PoolSegmentAccess = (
  _ index: Int, _ body: (inout CompressedSegment) -> Void
) -> Bool

/// What one bounded pool-wide compression batch did. Counts are logical
/// resident pages exactly as `CompressionBatchReport` counts them; the
/// pool-wide fields are the evidence the single-segment report could not
/// carry.
public struct PoolCompressionBatchReport: Equatable, Sendable {
  /// Candidates selected from the object space's age-indexed compression
  /// candidate class whose store was attempted.
  public var attempted: UInt32 = 0
  /// Candidates whose resident frames were replaced by compressed blocks.
  public var compressed: UInt32 = 0
  /// Compressed pages whose frames include the packed memory tags.
  public var tagged: UInt32 = 0
  /// Distinct pool segments that received at least one compressed page:
  /// evidence that placement is pool-wide rather than fixed to one segment.
  public var segmentsStored: UInt32 = 0
  /// Stores placed through the overflow fallback because no active segment
  /// could prove room for a worst-case frame. A nonzero count is the exact
  /// evidence that the pool is nearly full and compaction or growth is the
  /// means of making compression cheap again.
  public var overflowStores: UInt32 = 0
  /// The candidate at which the batch stopped because revocation or the
  /// compression mechanism refused it. Same discipline as the single-segment
  /// batch: the public candidate interface has no failure cursor, so the
  /// batch stops rather than selecting the same still-resident candidate
  /// forever.
  public var failed: UInt32 = 0
  /// No candidate remained before the execution budget was spent.
  public var exhaustedCandidates: Bool = false
  /// The caller's scratch cannot represent even an untagged logical frame.
  public var scratchTooSmall: Bool = false
  /// No active segment could accept a store: best-fit found no segment with
  /// room for a worst-case frame and the overflow fallback found no active
  /// segment with any free byte at all. The candidate was not consumed, its
  /// translations were never revoked, and it is not counted as a failure:
  /// capacity is pool state the compactor, a growth of the pool or the swap
  /// rung changes, never evidence against the page. Immediate repetition
  /// still cannot progress, so the batch ends here.
  public var poolCapacityExhausted: Bool = false
  /// The directory named a segment the composition does not hold: a broken
  /// composition invariant, neither the candidate's refusal nor pool
  /// capacity. The batch ends rather than compressing into records that
  /// describe nothing. The candidate's translations were already revoked —
  /// revocation is safe on a page that stays resident — but the page was
  /// never charged a failure, because nothing about it was ever tried.
  public var segmentMissing: Bool = false
  /// Backing-transfer completion or cancellation calls that refused after
  /// revocation succeeded. This is coordination-invariant evidence rather
  /// than candidate failure; a successful compression in the same batch still
  /// counts as compressed because the object mutation genuinely happened.
  public var transferFinishRefusals: UInt32 = 0

  public init() {}
}

/// True when another pool compression batch may have work: the effective
/// budget was spent before the candidate index ran out, and the batch did
/// not stop at a failure or a full pool that immediate repetition would
/// reselect against unchanged evidence.
public func poolCompressionBatchWorkRemains(
  _ report: PoolCompressionBatchReport, budget: UInt32
) -> Bool {
  if budget == 0 || report.failed != 0 || report.scratchTooSmall
    || report.poolCapacityExhausted || report.segmentMissing
    || report.transferFinishRefusals != 0
  { return false }
  let effective = budget < compressionBatchExecutionLimit() ? budget : compressionBatchExecutionLimit()
  return report.attempted == effective && !report.exhaustedCandidates
}

/// Execute one bounded batch of resident anonymous-page compressions across
/// the whole compressed pool, coldest first through tarwin-mm's indexed
/// candidate class. At most `blocks` candidates are attempted, clamped to
/// `compressionBatchExecutionLimit`: the pass quantum does not grow with the
/// pool's segment count.
///
/// Placement contract for each candidate:
///
/// 1. the store segment is `pickStoreSegment` at the untagged logical frame
///    bound — the directory's exact best-fit order over active segments that
///    can prove room for any worthwhile compression;
/// 2. when no segment can prove that, the store attempts
///    `pickOverflowStoreSegment`, the active segment with the most free
///    space. Output is data-dependent and usually far below the bound, so
///    this store often succeeds; when it fails, the output needed more than
///    the most free space there is, so no other segment could have held it
///    either and the refusal is the candidate's, ending the batch exactly as
///    a mechanism refusal does;
/// 3. when no active segment has any free byte, the batch ends with
///    `poolCapacityExhausted` before the candidate's translations are
///    revoked: nothing about the page has been tried, and nothing in the
///    pass retries it. A directory record naming a segment the composition
///    does not hold is discovered at the access itself and reported as
///    `segmentMissing`, because it is a broken composition invariant rather
///    than pool state;
/// 4. translations are revoked before the resident frame is copied, exactly
///    as the single-segment batch requires, and tags travel exactly: the
///    untagged frame is attempted first and the tagged frame is the
///    fallback, so a nonzero tag set is compressed alongside its page;
/// 5. a successful store republishes the receiving segment's absolute
///    accounting before the next candidate is selected, so best-fit inside
///    one batch follows the filling pool rather than the batch's first
///    snapshot.
///
/// Revocation failure stops the batch with the candidate unconsumed, the
/// discipline of RC-024 unchanged. A failure of the untagged attempt inside
/// an adequate best-fit segment is never capacity — the bound proves room
/// for anything worth storing — so it is the candidate's own refusal and
/// ends the batch without retrying smaller segments, which could only hold
/// less.
public func executePoolCompressionBatch<H: MatchTable>(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  coldThreshold: UInt8,
  blocks: UInt32,
  frameScratch: UnsafeMutableBufferPointer<UInt8>,
  table: inout H,
  withPoolSegment: PoolSegmentAccess,
  revokeTranslations: PageTranslationRevoke,
  finishTransfer: CompressionTransferFinish = { _, _, _, _ in true }
) -> PoolCompressionBatchReport {
  var report = PoolCompressionBatchReport()
  let untaggedBytes64 = frameBytes(UInt64(space.pageSize), tagged: false)
  let taggedBytes64 = frameBytes(UInt64(space.pageSize), tagged: true)
  guard untaggedBytes64 != 0, taggedBytes64 != 0,
    untaggedBytes64 <= UInt64(Int.max), taggedBytes64 <= UInt64(Int.max),
    untaggedBytes64 <= UInt64(UInt32.max),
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
  let storeBound = UInt32(untaggedBytes64)
  let limit = blocks < compressionBatchExecutionLimit() ? blocks : compressionBatchExecutionLimit()
  var storedSegments = InlineArray<32, Int>(repeating: -1)
  var storedSegmentCount = 0

  while report.attempted < limit {
    guard let candidate = space.compressionCandidate(coldThreshold: coldThreshold)
    else {
      report.exhaustedCandidates = true
      break
    }

    // Placement is decided before revocation: a candidate the pool cannot
    // receive keeps its translations and is never charged an attempt.
    var overflow = false
    var segment = directory.pickStoreSegment(pageBytes: storeBound)
    if segment == nil {
      segment = directory.pickOverflowStoreSegment()
      overflow = segment != nil
    }
    guard let segment else {
      report.poolCapacityExhausted = true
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
    var storedLiveBytes: UInt32 = 0
    var storedPageCount: UInt32 = 0
    let accessed = withPoolSegment(segment) { pool in
      let untaggedScratch = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same scratch allocation with the same count bound, so every write stays inside the pinned scratch.
        start: base, count: untaggedBytes)
      compressed = unsafe space.compressPage(  // Invariant: space is the pinned object space for the pass lifetime; the scratch and pool passed are live storage borrowed for the call.
        candidate.handle, page: candidate.page, tagged: false,
        scratch: untaggedScratch, pool: &pool, table: &table)
      if !compressed && frameScratch.count >= taggedBytes {
        let taggedScratch = unsafe UnsafeMutableBufferPointer(  // Invariant: the rebased buffer is the same scratch allocation with the same count bound, so every write stays inside the pinned scratch.
          start: base, count: taggedBytes)
        compressed = unsafe space.compressPage(  // Invariant: space is the pinned object space for the pass lifetime; the scratch and pool passed are live storage borrowed for the call.
          candidate.handle, page: candidate.page, tagged: true,
          scratch: taggedScratch, pool: &pool, table: &table)
        compressedTagged = compressed
      }
      if compressed {
        let used = pool.usedBytes
        storedLiveBytes = used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max)))
        storedPageCount = compressedSegmentPageCount(pool)
      }
    }
    if !finishTransfer(candidate.handle, candidate.page, backingBefore, compressed) {
      report.transferFinishRefusals += 1
    }
    guard accessed else {
      report.segmentMissing = true
      break
    }

    if compressed {
      report.compressed += 1
      if compressedTagged { report.tagged += 1 }
      if overflow { report.overflowStores += 1 }
      var known = false
      for i in 0..<storedSegmentCount where storedSegments[i] == segment {
        known = true
      }
      if !known {
        if storedSegmentCount < 32 {
          storedSegments[storedSegmentCount] = segment
          storedSegmentCount += 1
          report.segmentsStored += 1
        }
      }

      // Absolute accounting after every store, not at batch end: the next
      // candidate's best-fit selection reads these records, so a batch of
      // many pages must place against the pool it is itself filling.
      directory.noteStored(
        segment, liveBytes: storedLiveBytes, pageCount: storedPageCount)
    } else {
      report.failed += 1
    }
    if !compressed || report.transferFinishRefusals != 0 { break }
  }
  return report
}
