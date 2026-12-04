import FuzzCore
import TarwinUpdate

// Surface 6: the journaled download record store (UP-054) and the staged
// bytes it makes durable before any record that names them. The backing is
// storage a power cut interrupts: a completed write is visible to later
// reads at once but durable only when a flush has answered, and a cut
// leaves any subset of an unflushed write's bytes behind. The oracle is the
// harness's own scan of the medium as a reader sees it, and the journal's
// rules stated again: a record the load returns is one the harness handed
// the store, the generation of an acknowledged replacement never goes back
// even across service restarts, and bytes `storeStaged` reported stored are
// on the medium.

extension UpdateFuzz {
  /// Byte storage with a flush boundary and injected faults. Writes are
  /// visible to reads at once (as storage behaves) but join `durable` only
  /// through a flush that answers true; a power cut applies a subset of
  /// each unflushed write's bytes and drops the rest.
  final class Backing: TrainDownloadBacking {
    var durable: [UInt8]
    var pending: [(at: Int, bytes: [UInt8])] = []
    var failReads = 0
    var failWrites = 0
    var failFlushes = 0
    /// Offsets whose read was failed, since the harness last cleared it.
    var faultedReads: [Int] = []
    var misused = false

    init(bytes: Int) { durable = [UInt8](repeating: 0, count: bytes) }

    func read(at offset: Int, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      guard offset >= 0, offset + bytes.count <= durable.count else {
        misused = true
        return false
      }
      if failReads > 0 {
        failReads -= 1
        faultedReads.append(offset)
        return false
      }
      let view = viewBytes()
      for at in 0..<bytes.count { bytes[at] = view[offset + at] }
      return true
    }

    func write(at offset: Int, from bytes: UnsafeRawBufferPointer) -> Bool {
      guard offset >= 0, offset + bytes.count <= durable.count else {
        misused = true
        return false
      }
      if failWrites > 0 {
        failWrites -= 1
        return false
      }
      pending.append((offset, Array(bytes)))
      return true
    }

    func flush() -> Bool {
      if failFlushes > 0 {
        failFlushes -= 1
        return false
      }
      for write in pending {
        durable.replaceSubrange(write.at..<(write.at + write.bytes.count), with: write.bytes)
      }
      pending = []
      return true
    }

    /// The medium as a reader sees it: the durable bytes overlaid with the
    /// writes not yet flushed, in the order they were made.
    func viewBytes() -> [UInt8] {
      var view = durable
      for write in pending {
        view.replaceSubrange(write.at..<(write.at + write.bytes.count), with: write.bytes)
      }
      return view
    }

    /// Power is gone. Each unflushed write reaches the medium whole, is
    /// lost, or is torn: at a byte boundary as a prefix, at sector
    /// granularity as storage tears, or byte by byte as the worst a medium
    /// could do. Everything flushed stays. True when any write landed
    /// short of whole.
    @discardableResult
    func cut(_ masks: inout FuzzBytes) -> Bool {
      var torn = false
      for write in pending {
        let count = write.bytes.count
        switch masks.u8() % 5 {
        case 0:
          durable.replaceSubrange(write.at..<(write.at + count), with: write.bytes)
        case 1:
          break  // lost
        case 2:
          // A prefix landed, as when the write is torn at one point.
          let landed = min(count, Int(masks.u8()))
          if landed > 0 {
            durable.replaceSubrange(write.at..<(write.at + landed), with: write.bytes[0..<landed])
          }
          if landed < count { torn = true }
        case 3:
          // Sectors land or do not, as storage tears: a bit for each.
          let bitmap = masks.u8()
          var kept = write.bytes
          var landedBytes = 0
          for at in 0..<count {
            if bitmap & (1 << UInt8((at / 512) % 8)) == 0 {
              kept[at] = durable[write.at + at]
            } else {
              landedBytes += 1
            }
          }
          if landedBytes > 0 {
            durable.replaceSubrange(write.at..<(write.at + count), with: kept)
            if landedBytes < count { torn = true }
          }
        default:
          // The worst a medium could do: any subset of the bytes.
          let mask = masks.u64()
          var kept = write.bytes
          var landedBytes = 0
          for at in 0..<count {
            if mask & (1 << UInt64(at % 64)) == 0 {
              kept[at] = durable[write.at + at]
            } else {
              landedBytes += 1
            }
          }
          if landedBytes > 0 {
            durable.replaceSubrange(write.at..<(write.at + count), with: kept)
            if landedBytes < count { torn = true }
          }
        }
      }
      pending = []
      return torn
    }
  }

  // MARK: The harness's own reading of the journal format

  /// The newest whole generation the journal bytes `view` shows, slot reads
  /// in `faulted` counting as unreadable, as an independent reader of the
  /// format states it: magic, revision, a kind the record length agrees
  /// with, reserved zeros and the digest over the fixed bytes.
  static func journalScan(_ view: [UInt8], faulted: Set<Int>) -> (
    reads: Int, generation: UInt64, kind: UInt8, record: [UInt8]?
  ) {
    var reads = 0
    var found = false
    var generation: UInt64 = 0
    var kind: UInt8 = 0
    var record: [UInt8]?
    for slot in 0..<2 {
      if faulted.contains(slot) { continue }
      reads += 1
      let at = slot * trainDownloadRecordSlotBytes
      guard at + 280 <= view.count else { continue }
      let entry = Array(view[at..<(at + 280)])
      guard entry[0] == 0x54, entry[1] == 0x44, entry[2] == 0x52, entry[3] == 0x4a,
        entry[4] == 1, (entry[5] == 1 || entry[5] == 2),
        entry[6] == 0, entry[7] == 0
      else { continue }
      let want: UInt64 = entry[5] == 1 ? UInt64(trainDownloadCheckpointBytes) : 0
      guard little(entry, 16, 2) == want, zero(entry, 18..<24),
        sha256(Array(entry[0..<248])) == Array(entry[248..<280])
      else { continue }
      let entryGeneration = little(entry, 8, 8)
      guard !found || entryGeneration > generation else { continue }
      found = true
      generation = entryGeneration
      kind = entry[5]
      record = kind == 1 ? Array(entry[24..<(24 + trainDownloadCheckpointBytes)]) : nil
    }
    return (reads, found ? generation : 0, kind, record)
  }

  /// A record content the harness hands the store: unique per `number`.
  static func journalRecord(_ number: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    put(&out, UInt64(number), at: 0, width: 8)
    for at in 8..<out.count {
      out[at] = UInt8(truncatingIfNeeded: number &* 31 &+ at &* 7 &+ 3)
    }
    return out
  }

  static func journalCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let stagingBytes = 4096
    let backing = Backing(bytes: trainDownloadBackingBytes(stagedBytes: stagingBytes))
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: stagingBytes, alignment: 16)
    defer { staging.deallocate() }
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var result = FuzzEvaluation(outcome: "journal:done")
    var recordNumber = 0
    /// Every record handed to `storeRecord`, acknowledged or not: an
    /// unacknowledged write can still reach the medium, so a load may
    /// answer either kind, but never bytes the harness never wrote.
    var recordsWritten: Set<[UInt8]> = []
    /// The generation of the newest replacement the store acknowledged,
    /// across restarts: an acknowledged entry is destroyed only by a write
    /// two generations later, which the scan that precedes it cannot order
    /// without passing through the generation between.
    var acknowledged: UInt64 = 0

    let steps = 8 + Int(bytes.u8() % 24)
    for _ in 0..<steps {
      switch bytes.u8() % 11 {
      case 0, 1:
        // Stage a range and check it is durable the moment the store says so.
        let start = Int(bytes.u8()) * 16 % stagingBytes
        let length = 1 + Int(bytes.u8()) * 16 % (stagingBytes - start)
        let fill = bytes.u8()
        for at in start..<(start + length) { staging[at] = fill &+ UInt8(truncatingIfNeeded: at) }
        let stored = store.storeStaged(start..<(start + length))
        result.edge("journal:staged:\(stored)")
        if stored {
          // The flush inside the operation answers true only when the write
          // is durable: the bytes are on the medium now.
          var durableHolds = true
          let durableBytes = backing.durable
          for at in start..<(start + length) {
            if durableBytes[trainDownloadStagingOffset + at] != fill &+ UInt8(truncatingIfNeeded: at)
            {
              durableHolds = false
            }
          }
          result.require(durableHolds, "journal-staged-not-durable")
        }
      case 2, 3, 4, 5:
        recordNumber += 1
        let record = journalRecord(recordNumber)
        recordsWritten.insert(record)
        let stored = buffer(record) { store.storeRecord($0) }
        result.edge("journal:record:\(stored)")
        if stored {
          // Scan the medium as the harness reads it: the replacement just
          // acknowledged is the newest generation whole, and the sequence
          // never goes back, however often the service restarted.
          let scan = journalScan(backing.durable, faulted: [])
          result.require(scan.generation > acknowledged, "journal-generation-went-back")
          result.require(scan.kind == 1 && scan.record == record, "journal-write-differs")
          acknowledged = max(acknowledged, scan.generation)
        }
      case 6:
        store.discardRecord()
        result.edge("journal:discarded")
      case 7:
        // A verification load, sometimes with power cut first, so the load
        // answers from what survived rather than what was written last.
        if bytes.u8() & 1 != 0 {
          let torn = backing.cut(&bytes)
          result.edge("journal:cut-before-load:\(torn)")
        }
        backing.faultedReads = []
        var loaded = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
        let found = loaded.withUnsafeMutableBytes { store.loadRecord(into: $0) }
        // Which slot reads were failed during this very load.
        var faulted: Set<Int> = []
        for at in backing.faultedReads { faulted.insert(at / trainDownloadRecordSlotBytes) }
        let scan = journalScan(backing.viewBytes(), faulted: faulted)
        // The load's answer is the medium's own: the newest whole record
        // generation among the slots that answered, nothing else.
        let expect = scan.reads > 0 && scan.kind == 1 ? scan.record : nil
        result.require(found == (expect != nil), "journal-load-differs")
        if found, let expect {
          result.require(loaded == expect, "journal-load-differs")
          result.require(recordsWritten.contains(loaded), "journal-record-invented")
          result.edge("journal:loaded")
        } else if scan.kind == 2 {
          result.edge("journal:tombstoned")
        } else {
          result.edge("journal:none")
        }
        if scan.reads == 1, faulted.count == 1 { result.edge("journal:slot-skipped") }
      case 8:
        let torn = backing.cut(&bytes)
        result.edge("journal:cut:\(torn)")
      case 9:
        // The service restarted: the store is made again over the same
        // backing, its generation memory gone.
        store = JournaledTrainDownloadStore(staging: staging, backing: backing)
        result.edge("journal:restart")
      default:
        // Fail the next reads, writes or flushes of the backing.
        switch bytes.u8() % 3 {
        case 0: backing.failReads += 1 + Int(bytes.u8() % 2)
        case 1: backing.failWrites += 1
        default: backing.failFlushes += 1
        }
        result.edge("journal:faulted")
      }
    }
    result.require(!backing.misused, "journal-backing-misused")
    return result
  }
}
