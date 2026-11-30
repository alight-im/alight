import KCore
import TarwinMM

// The background compactor in depth (section 13.6: "zstd at level 1 when
// the background compactor recompresses long-unused pages"). tarwin-mm's
// segment knows how to recompress one block and how to move blocks within
// itself; what the segment cannot decide is when the compactor runs, what
// it works on, and how much work one pass may cost. This file is that
// policy: pure decisions over the pool directory's accounting, so the
// compactor itself is an executor of bounded plans and never a scanner.

/// One unit of compactor work. The compactor executes at most one plan per
/// idle pass, and a plan is small by construction: background work that
/// holds the memory lock through unbounded recompression would make the
/// cure worse than the fragmentation.
public enum CompactorWork: Equatable, Sendable {
  /// Recompress the coldest LZ4 blocks of one segment to zstd, up to the
  /// given number of blocks.
  case recompress(segment: Int, blocks: UInt32)
  /// Empty one segment into the others, moving up to the given number of
  /// blocks this pass.
  case compact(victim: Int, blocks: UInt32)
  /// Nothing worth doing.
  case idle
}

/// The compactor's budget per pass (decision RC-011): at most 32 block
/// operations of either kind. A 16 KiB page recompressed at zstd level 1
/// costs microseconds and a move less, so 32 is a few hundred microseconds
/// of idle-time work — enough to drain fragmentation and recompression debt
/// steadily, small enough that a sudden fault burst never waits behind a
/// meaningful queue. The budget is constant rather than scaled: idle time
/// is when the machine has slack, and more slack does not make moving more
/// memory per pass cheaper.
public func compactorPassBudget() -> UInt32 { 32 }

/// What the compactor works on this pass. Recompression of long-unused
/// pages comes before compaction of segments: recompression shrinks blocks
/// in place and needs no free space anywhere, while compaction moves blocks
/// into other segments and is only worth its cost when the fragmentation it
/// repays is real. Compaction is offered only when the victim's utilization
/// is at or below half — above that, moving a hundred blocks to free a
/// segment repays less memory than the pass costs in copies, and the pool
/// is not fragmented in any sense that matters.
public func planCompactorPass(
  directory: borrowing CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  recompressCandidateSegment: Int?
) -> CompactorWork {
  let budget = compactorPassBudget()
  if let segment = recompressCandidateSegment,
    let record = directory.record(segment),
    record.state == .active || record.state == .sealed
  {
    return .recompress(segment: segment, blocks: budget)
  }
  if let victim = directory.pickCompactionVictim(),
    let record = directory.record(victim),
    segmentUtilization(record) <= 128
  {
    return .compact(victim: victim, blocks: budget)
  }
  return .idle
}

/// What the compactor works on this pass when the pool directory is the
/// ownership evidence it already maintains. Unlike the caller-candidate form
/// above, this is pool-wide: the directory's codec-specific aging summary
/// names the coldest segment that still holds reclaim-path LZ4 storage, so
/// the compactor never probes every segment merely to find background work.
public func planCompactorPass(
  directory: borrowing CompressedPoolDirectory,
  thresholds: ColdnessThresholds
) -> CompactorWork {
  let budget = compactorPassBudget()
  if let segment = directory.pickRecompressionVictim(thresholds: thresholds) {
    return .recompress(segment: segment, blocks: budget)
  }
  if let victim = directory.pickCompactionVictim(),
    let record = directory.record(victim),
    segmentUtilization(record) <= 128
  {
    return .compact(victim: victim, blocks: budget)
  }
  return .idle
}

/// The fragmentation measure of the whole pool, in parts per 256 of storage
/// that compaction could recover: for every segment, what sealing its
/// scattered live bytes into the fullest possible packing would free,
/// summed. The pressure thread uses it to decide whether idle time goes to
/// the compactor at all; it is a sum over segments, never memory.
public func poolFragmentation(_ directory: borrowing CompressedPoolDirectory) -> UInt64 {
  var wasted: UInt64 = 0
  var capacity: UInt64 = 0
  for index in 0..<directory.capacity {
    guard let record = directory.slotRecord(index) else { continue }
    if record.state == .active || record.state == .sealed {
      capacity += UInt64(record.capacity)
      if record.pageCount != 0 {
        // A segment at utilization u wastes (256-u)/256 of its capacity to
        // fragmentation, in the limit of perfect packing elsewhere.
        let util = segmentUtilization(record)
        wasted += UInt64(256 - util) * UInt64(record.capacity) / 256
      }
    }
  }
  if capacity == 0 { return 0 }
  return wasted * 256 / capacity
}
