import KCore
import TarwinMM

// The compressed pool in depth (decision RC-005). tarwin-mm's
// `CompressedSegment` is one segment: caller-owned storage, LZ4 on the
// reclaim path, zstd recompression, per-block ages, compaction. What one
// segment cannot be is the pool of section 13.6, because under pressure the
// pool must hold what the machine's cold anonymous memory is, not what one
// buffer fits. This file is the directory over a fixed set of segments the
// composition owns: where a page is stored, how full every segment is,
// which segment a compaction empties, and which segments are the coldest
// for swap. The directory never touches compressed bytes itself; it is the
// policy and accounting layer the segment operations are driven through, so
// every cost it incurs is in the records of the pool's own segments and
// never in a scan of memory.

/// Lifecycle of one segment of the pool.
public enum SegmentState: UInt8, Equatable, Sendable {
  /// Accepting new pages.
  case active = 0
  /// Closed to new pages: full, or chosen to age out. Still readable, still
  /// recompressible, still swappable.
  case sealed = 1
  /// Being emptied by the compactor; no new stores, blocks migrating out.
  case compacting = 2
  /// Written to swap wholesale; its blocks now fault from the swap file.
  case swapped = 3
  /// Not part of the pool. The record's other fields are meaningless.
  case free = 4
}

/// The directory's record of one segment. Every field is accounting the
/// segment operations report back; the directory never reads the segment's
/// storage.
public struct SegmentRecord {
  public var state: SegmentState
  /// Total storage bytes of the segment, fixed at registration.
  public var capacity: UInt32
  /// Bytes currently live in the segment, as the segment reports them after
  /// every mutation.
  public var liveBytes: UInt32
  /// Compressed pages currently stored.
  public var pageCount: UInt32
  /// The smallest block age the segment reported at the last aging epoch —
  /// the age of its coldest block, since ages decay by halving from 255 at
  /// the last access: the segment-level coldness summary swap ordering
  /// reads, so that ordering never walks blocks.
  public var coldestAge: UInt8
  /// The smallest reclaim-path LZ4 block age reported at the last aging
  /// epoch. This is separate from `coldestAge` because swap ordering covers
  /// every compressed block while zstd recompression may select only blocks
  /// still in the reclaim-path codec. 255 means no live LZ4 block.
  public var coldestLZ4Age: UInt8
  /// Epoch at which the segment was last the victim of a compaction or
  /// swap-out attempt, so the compactor never churns one segment twice
  /// while others wait.
  public var lastVictimEpoch: UInt64

  public init() {
    state = .free
    capacity = 0
    liveBytes = 0
    pageCount = 0
    coldestAge = 0
    coldestLZ4Age = 255
    lastVictimEpoch = 0
  }
}

/// Utilization in parts per 256, so a comparison never divides: live bytes
/// scaled into the segment's capacity. A segment's utilization is the
/// measure of what compaction buying it back earns; the emptiest segment is
/// the cheapest to empty and the most storage won per block moved.
public func segmentUtilization(_ record: SegmentRecord) -> UInt32 {
  if record.capacity == 0 { return 0 }
  return UInt32((UInt64(record.liveBytes) * 256) / UInt64(record.capacity))
}

/// The pool directory in depth. Fixed storage, composition-owned segments:
/// the initializer takes the records buffer the kernel pins for it, and no
/// operation allocates, sleeps or scans memory outside the records.
public struct CompressedPoolDirectory: ~Copyable {
  private let records: ReclaimRecords<SegmentRecord>
  /// Count of segments not in `.free` state.
  public private(set) var segmentCount: Int = 0
  /// Total live bytes across the pool: the compressed-memory term of every
  /// footprint and of the pressure thread's accounting, maintained
  /// incrementally so reporting it never scans.
  public private(set) var totalLiveBytes: UInt64 = 0
  /// Total compressed pages across the pool.
  public private(set) var totalPages: UInt64 = 0
  /// Probes of the last store-segment selection, for the scale tests.
  public private(set) var lastStoreProbes: Int = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(records: UnsafeMutableBufferPointer<SegmentRecord>) {
    let table = unsafe ReclaimRecords(records)
    for i in table.indices { table[i] = SegmentRecord() }
    self.records = table
  }

  /// Bring a segment into the pool as active. Answers the record index the
  /// composition addresses it by, or nil when the directory is full. The
  /// scan is over the fixed records, never memory.
  public mutating func register(capacity: UInt32) -> Int? {
    guard capacity != 0 else { return nil }
    for i in records.indices {
      if records[i].state == .free {
        records[i] = SegmentRecord()
        records[i].state = .active
        records[i].capacity = capacity
        segmentCount += 1
        return i
      }
    }
    return nil
  }

  /// Take a segment out of the pool. Only an empty segment may retire:
  /// blocks still in it are memory the ledger owes their owners, and
  /// dropping the record would orphan them.
  public mutating func retire(_ segment: Int) -> Bool {
    guard records.indices.contains(segment), records[segment].state != .free,
      records[segment].liveBytes == 0, records[segment].pageCount == 0
    else { return false }
    records[segment] = SegmentRecord()
    segmentCount -= 1
    return true
  }

  public borrowing func record(_ segment: Int) -> SegmentRecord? {
    guard records.indices.contains(segment), records[segment].state != .free
    else { return nil }
    return records[segment]
  }

  /// The number of record slots the directory was built over, live or free.
  public var capacity: Int { records.count }

  /// The record of any slot, including free ones — for iteration, where the
  /// caller filters by state itself. Never nil for an in-range index.
  public borrowing func slotRecord(_ index: Int) -> SegmentRecord? {
    guard records.indices.contains(index) else { return nil }
    return records[index]
  }

  /// The segment a new compressed page is stored into (decision RC-006):
  /// the active segment with the least free space that still fits the page —
  /// best-fit, so small pages pack into nearly-full segments and whole
  /// segments stay available for large pages, and full segments seal
  /// themselves out of rotation. Among equal fits the lowest index wins,
  /// keeping the hot end of the pool compact. Best-fit over the directory's
  /// records is a scan of the pool's segments, not of memory: the pool is
  /// tens of segments at every machine size the kernel serves.
  public mutating func pickStoreSegment(pageBytes: UInt32) -> Int? {
    var best = -1
    var bestFree: UInt64 = UInt64.max
    var probes = 0
    for i in records.indices {
      if records[i].state != .active { continue }
      probes += 1
      let free = UInt64(records[i].capacity) - UInt64(records[i].liveBytes)
      if free >= UInt64(pageBytes) && free < bestFree {
        best = i
        bestFree = free
      }
    }
    lastStoreProbes = probes
    return best < 0 ? nil : best
  }

  /// The overflow store segment: the active segment with the most free
  /// space, ties toward the lowest index, or nil when no active segment has
  /// any free byte at all. This is the fallback a store attempt takes when
  /// best-fit can no longer prove a segment adequate for a worst-case
  /// frame: compressed output is data-dependent and almost always far below
  /// the frame it came from, so the fullest-free segment is the one store
  /// attempt that can still succeed when every segment is nearly full. If
  /// even it cannot hold the output, no other active segment can.
  public borrowing func pickOverflowStoreSegment() -> Int? {
    var best = -1
    var bestFree: UInt64 = 0
    for i in records.indices {
      if records[i].state != .active { continue }
      let free = UInt64(records[i].capacity) - UInt64(records[i].liveBytes)
      if free == 0 { continue }
      if best < 0 || free > bestFree {
        best = i
        bestFree = free
      }
    }
    return best < 0 ? nil : best
  }

  /// Accounting of one store the segment accepted. The composition reports
  /// the segment's new totals rather than deltas, so a lost update can never
  /// drift the directory from the segment it describes.
  public mutating func noteStored(_ segment: Int, liveBytes: UInt32, pageCount: UInt32) {
    guard records.indices.contains(segment), records[segment].state != .free else { return }
    totalLiveBytes = totalLiveBytes - UInt64(records[segment].liveBytes) + UInt64(liveBytes)
    totalPages = totalPages - UInt64(records[segment].pageCount) + UInt64(pageCount)
    records[segment].liveBytes = liveBytes
    records[segment].pageCount = pageCount
  }

  /// Seal a full segment out of the store rotation. Idempotent; a sealed
  /// segment's blocks still fault, recompress and swap exactly as before.
  public mutating func seal(_ segment: Int) -> Bool {
    guard records.indices.contains(segment), records[segment].state == .active
    else { return false }
    records[segment].state = .sealed
    return true
  }

  /// Mark the segment the compactor is emptying.
  public mutating func beginCompaction(_ segment: Int, epoch: UInt64) -> Bool {
    guard records.indices.contains(segment),
      records[segment].state == .active || records[segment].state == .sealed
    else { return false }
    records[segment].state = .compacting
    records[segment].lastVictimEpoch = epoch
    return true
  }

  /// The compaction victim (decision RC-007): the non-free segment with the
  /// lowest utilization, because emptying it costs the fewest block moves
  /// per segment-storage byte won, and blocks of an emptying segment move to
  /// the fullest ones, packing the pool. Ties break for the segment least
  /// recently a victim, then lowest index, so repeated compaction walks the
  /// pool instead of rewriting one segment forever. Never a segment already
  /// being compacted or already swapped.
  public borrowing func pickCompactionVictim() -> Int? {
    var victim = -1
    var victimUtil: UInt32 = UInt32.max
    var victimEpoch: UInt64 = UInt64.max
    for i in records.indices {
      let state = records[i].state
      if state == .free || state == .compacting || state == .swapped { continue }
      if records[i].pageCount == 0 { continue }
      let util = segmentUtilization(records[i])
      if util < victimUtil
        || (util == victimUtil && victim >= 0 && records[i].lastVictimEpoch < victimEpoch)
      {
        victim = i
        victimUtil = util
        victimEpoch = records[i].lastVictimEpoch
      }
    }
    return victim < 0 ? nil : victim
  }

  /// The swap victim in depth (section 13.7: the pool's coldest segments):
  /// the active-or-sealed segment whose coldest block's age is the smallest,
  /// ties breaking toward lower utilization — the colder half-empty segment
  /// is written before the equally cold full one, because what it costs in
  /// slot space it partly returns in RAM. Never a segment being compacted
  /// (its blocks are in motion) and never one already swapped.
  public borrowing func pickSwapVictim(thresholds: ColdnessThresholds) -> Int? {
    var victim = -1
    var victimAge: UInt8 = 255
    var victimUtil: UInt32 = UInt32.max
    for i in records.indices {
      let state = records[i].state
      if state == .free || state == .compacting || state == .swapped { continue }
      if records[i].pageCount == 0 { continue }
      let age = records[i].coldestAge
      if !swapCandidate(age: age, thresholds: thresholds) { continue }
      let util = segmentUtilization(records[i])
      if victim < 0 || age < victimAge || (age == victimAge && util < victimUtil) {
        victim = i
        victimAge = age
        victimUtil = util
      }
    }
    return victim < 0 ? nil : victim
  }

  /// The aging epoch's report of one segment: the age of its coldest block —
  /// the smallest age in it, since coldness is a low age.
  public mutating func noteColdestAge(_ segment: Int, age: UInt8) {
    guard records.indices.contains(segment), records[segment].state != .free else { return }
    records[segment].coldestAge = age
  }

  /// The aging epoch's codec-specific report of one segment's coldest live
  /// reclaim-path LZ4 block. Keeping this beside the all-block coldness is
  /// what lets background recompression choose a segment from fixed pool
  /// records rather than probing every segment's block index.
  public mutating func noteColdestLZ4Age(_ segment: Int, age: UInt8) {
    guard records.indices.contains(segment), records[segment].state != .free else { return }
    records[segment].coldestLZ4Age = age
  }

  /// The zstd recompression victim: the active-or-sealed segment whose
  /// coldest reclaim-path LZ4 block reaches the coldest threshold, coldest
  /// first and ties toward the lowest index. Compacting segments are excluded
  /// because shrinking blocks that are already being moved would pay for
  /// maintenance whose bytes are about to move; swapped segments no longer
  /// hold compressed memory. The scan is over fixed segment records only.
  public borrowing func pickRecompressionVictim(thresholds: ColdnessThresholds) -> Int? {
    var victim = -1
    var victimAge: UInt8 = 255
    for i in records.indices {
      let state = records[i].state
      if state != .active && state != .sealed { continue }
      if records[i].pageCount == 0 { continue }
      let age = records[i].coldestLZ4Age
      if !recompressionCandidate(age: age, thresholds: thresholds) { continue }
      if victim < 0 || age < victimAge {
        victim = i
        victimAge = age
      }
    }
    return victim < 0 ? nil : victim
  }

  /// Mark a segment written out wholesale.
  public mutating func noteSwapped(_ segment: Int) -> Bool {
    guard records.indices.contains(segment),
      records[segment].state == .active || records[segment].state == .sealed
    else { return false }
    records[segment].state = .swapped
    return true
  }

  /// The number of cold-and-colder compressed pages the swap rung may
  /// claim, estimated from the segments' own accounting so the ladder never
  /// walks blocks: pages of segments whose coldest age reaches the swap
  /// threshold.
  public borrowing func swappablePages(thresholds: ColdnessThresholds) -> UInt64 {
    var total: UInt64 = 0
    for i in records.indices {
      let state = records[i].state
      if state == .free || state == .compacting || state == .swapped { continue }
      if swapCandidate(age: records[i].coldestAge, thresholds: thresholds) {
        total += UInt64(records[i].pageCount)
      }
    }
    return total
  }
}
