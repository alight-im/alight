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

  public init(liveBytes: UInt32, pageCount: UInt32, coldestAge: UInt8) {
    self.liveBytes = liveBytes
    self.pageCount = pageCount
    self.coldestAge = coldestAge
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
  directory.noteColdestAge(segmentIndex, age: coldest)
  let record = directory.record(segmentIndex)
  return CompressedSegmentAgingReport(
    liveBytes: record?.liveBytes ?? 0,
    pageCount: record?.pageCount ?? 0,
    coldestAge: coldest)
}

/// Execute one complete aging epoch for one memory object space and one
/// compressed segment. Multi-segment compositions call
/// `executeCompressedSegmentAgingEpoch` for every registered segment after
/// the resident half; this convenience is the exact single-segment case and
/// exists so the smallest composition cannot accidentally reorder the two
/// halves. The returned segment report is the state later swap and compactor
/// policy reads.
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
