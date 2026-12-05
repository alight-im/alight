import KCore
import TarwinMM

// Aging execution in depth (decision RC-025). `AgingClock` decides when an
// epoch runs; tarwin-mm owns the resident-frame and compressed-block aging
// mechanisms. This file is the join that makes one epoch atomic from the
// pressure thread's point of view: resident pages age once, each compressed
// segment ages once, and the pool directory's segment-level coldness summary
// is republished from the aged indexes before any later ladder decision reads
// it. Keeping the join here prevents the two easy composition mistakes —
// aging only resident memory, or aging blocks without refreshing the summary
// swap ordering actually consults.

/// What one compressed segment's aging epoch published. `coldestAge` is 255
/// for an empty segment: emptiness is not cold memory, and swap victim
/// selection already ignores segments whose page count is zero.
public struct CompressedSegmentAgingReport: Equatable, Sendable {
  public var liveBytes: UInt32
  public var pageCount: UInt32
  public var coldestAge: UInt8
  /// Coldest live reclaim-path LZ4 block age, 255 when the segment holds no
  /// LZ4 block. zstd blocks still count in `coldestAge` for swap but must
  /// never make the background compactor believe recompression work exists.
  public var coldestLZ4Age: UInt8

  public init(
    liveBytes: UInt32, pageCount: UInt32, coldestAge: UInt8, coldestLZ4Age: UInt8 = 255
  ) {
    self.liveBytes = liveBytes
    self.pageCount = pageCount
    self.coldestAge = coldestAge
    self.coldestLZ4Age = coldestLZ4Age
  }
}

/// The coldest live block age of one compressed segment, read through the
/// age-ordered all-block index rather than by scanning slots. zstd and LZ4
/// blocks both count: section 13.7 swaps the pool's coldest segments, not only
/// the segments that still need recompression. An empty segment reports 255.
public func compressedSegmentColdestAge(
  _ segment: borrowing CompressedSegment
) -> UInt8 {
  guard let candidate = segment.swapCandidate(coldThreshold: 255),
    let age = segment.accessAge(candidate)
  else { return 255 }
  return age
}

/// The coldest live reclaim-path LZ4 block age of one compressed segment,
/// read through the codec-specific recompression index. This is the summary
/// the pool directory needs for background recompression victim selection:
/// zstd blocks remain compressed memory and swap candidates, but they are
/// not recompression candidates again. An empty or zstd-only segment reports
/// 255.
public func compressedSegmentColdestLZ4Age(
  _ segment: borrowing CompressedSegment
) -> UInt8 {
  guard let candidate = segment.recompressCandidate(coldThreshold: 255),
    let age = segment.accessAge(candidate)
  else { return 255 }
  return age
}

/// Run the resident half of one aging epoch. Access evidence has already been
/// folded into tarwin-mm's frame ages by the fault, copy and mapping paths;
/// this call performs exactly the epoch's halving and candidate reclassification.
/// It is a separate function rather than inline pressure-thread code so the
/// epoch boundary is explicit: evidence collection never halves twice, and a
/// pass the clock says is not an epoch performs none of this work.
public func executeResidentAgingEpoch(space: borrowing MemoryObjectSpace) {
  space.ageResidentPages()
}

/// Run one compressed segment's half of an aging epoch and republish its
/// directory record. The aging itself is proportional to live blocks through
/// the segment's intrusive age lists; the summary read is through the same
/// age index, so neither operation scans free slots or compressed bytes.
/// Absolute accounting is republished after aging even though aging changes
/// no bytes: the directory's invariant is that its record is the segment's
/// current totals, and publishing them here repairs no longer-correct state
/// without depending on per-mutation delta fidelity.
public func executeCompressedSegmentAgingEpoch(
  segment: inout CompressedSegment,
  segmentIndex: Int,
  directory: inout CompressedPoolDirectory
) -> CompressedSegmentAgingReport {
  segment.ageCompressedBlocks()
  _ = noteCompressedSegmentAccounting(
    directory: &directory, segmentIndex: segmentIndex, segment: segment)
  let coldest = compressedSegmentColdestAge(segment)
  let coldestLZ4 = compressedSegmentColdestLZ4Age(segment)
  directory.noteColdestAge(segmentIndex, age: coldest)
  directory.noteColdestLZ4Age(segmentIndex, age: coldestLZ4)
  let record = directory.record(segmentIndex)
  return CompressedSegmentAgingReport(
    liveBytes: record?.liveBytes ?? 0,
    pageCount: record?.pageCount ?? 0,
    coldestAge: coldest, coldestLZ4Age: coldestLZ4)
}

/// Execute one complete aging epoch for one memory object space and one
/// compressed segment. Multi-segment compositions use `executePoolAgingEpoch`;
/// this convenience is the exact single-segment case and exists so the
/// smallest composition cannot accidentally reorder the two halves. The
/// returned segment report is the state later swap and compactor policy reads.
@discardableResult
public func executeAgingEpoch(
  space: borrowing MemoryObjectSpace,
  segment: inout CompressedSegment,
  segmentIndex: Int,
  directory: inout CompressedPoolDirectory
) -> CompressedSegmentAgingReport {
  executeResidentAgingEpoch(space: space)
  return executeCompressedSegmentAgingEpoch(
    segment: &segment, segmentIndex: segmentIndex, directory: &directory)
}

/// What the compressed-pool half of one multi-segment aging epoch did. The
/// scan is over the directory's fixed segment records, never compressed
/// blocks: each segment's own aging then visits exactly its live blocks
/// through their age lists. `coldestAge` is the coldest block reported by any
/// segment aged in this epoch, or 255 when no segment aged.
public struct PoolCompressedAgingReport: Equatable, Sendable {
  /// Directory record slots inspected before the epoch finished or stopped.
  /// This is bounded by the pool's fixed segment cardinality, never by the
  /// number of compressed pages or their free slots.
  public var recordsExamined: UInt32 = 0
  /// Records selected because their state still denotes memory-resident
  /// compressed storage: active, sealed or compacting. Swapped segments are
  /// already write-out state rather than compressed memory to age.
  public var segmentsSelected: UInt32 = 0
  /// Selected segments whose aging epoch completed and whose absolute
  /// accounting and coldest-age summary were republished.
  public var segmentsAged: UInt32 = 0
  /// Compressed logical pages held by the segments that completed aging.
  public var compressedPagesAged: UInt64 = 0
  /// The coldest live block age across all aged segments, 255 when none aged.
  public var coldestAge: UInt8 = 255
  /// The coldest live reclaim-path LZ4 block age across all aged segments,
  /// 255 when none aged or no aged segment holds LZ4 storage.
  public var coldestLZ4Age: UInt8 = 255
  /// A selected directory record named no live segment in the composition.
  /// Aging cannot be rolled back, so segments already aged remain aged; the
  /// epoch stops here because later records can no longer be trusted to form
  /// one complete pool-wide epoch.
  public var segmentMissing = false

  public init() {}
}

/// Execute the compressed-pool half of one aging epoch across every segment
/// whose directory state still denotes memory-resident compressed storage.
/// Active and sealed segments are ordinary compressed memory; a compacting
/// segment still holds blocks while the compactor empties it, so all three
/// age. A swapped segment is already write-out state: its pages fault from
/// swap rather than from the compressed representation, and aging its dead or
/// empty compressed copy would manufacture coldness no swap decision may use.
///
/// Record order is the directory's fixed slot order. That order carries no
/// reclamation meaning; it exists only so one epoch visits every segment
/// exactly once without allocating a cursor. Every successful segment access
/// performs the complete single-segment aging contract before the next record
/// is examined, including absolute accounting and coldest-age republication.
/// A missing segment stops the epoch as composition-invariant evidence rather
/// than silently producing a partial epoch indistinguishable from a complete
/// one.
public func executeCompressedPoolAgingEpoch(
  directory: inout CompressedPoolDirectory,
  withPoolSegment: PoolSegmentAccess
) -> PoolCompressedAgingReport {
  var report = PoolCompressedAgingReport()
  for index in 0..<directory.capacity {
    report.recordsExamined += 1
    guard let record = directory.slotRecord(index) else { continue }
    switch record.state {
    case .active, .sealed, .compacting:
      break
    case .free, .swapped:
      continue
    }
    report.segmentsSelected += 1

    var aged: CompressedSegmentAgingReport? = nil
    let accessed = withPoolSegment(index) { segment in
      aged = executeCompressedSegmentAgingEpoch(
        segment: &segment, segmentIndex: index, directory: &directory)
    }
    guard accessed else {
      report.segmentMissing = true
      break
    }
    guard let aged else { continue }
    report.segmentsAged += 1
    report.compressedPagesAged += UInt64(aged.pageCount)
    if aged.coldestAge < report.coldestAge { report.coldestAge = aged.coldestAge }
    if aged.coldestLZ4Age < report.coldestLZ4Age {
      report.coldestLZ4Age = aged.coldestLZ4Age
    }
  }
  return report
}

/// Execute one complete aging epoch for one memory object space and the whole
/// compressed pool. Resident pages age first, then every memory-resident
/// compressed segment ages once and republishes the directory evidence swap
/// victim selection reads. Keeping this ordering in one place prevents a
/// multi-segment composition from accidentally running the resident half after
/// some segments have already crossed the epoch boundary.
@discardableResult
public func executePoolAgingEpoch(
  space: borrowing MemoryObjectSpace,
  directory: inout CompressedPoolDirectory,
  withPoolSegment: PoolSegmentAccess
) -> PoolCompressedAgingReport {
  executeResidentAgingEpoch(space: space)
  return executeCompressedPoolAgingEpoch(
    directory: &directory, withPoolSegment: withPoolSegment)
}
