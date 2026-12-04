import TarwinUpdate
import Testing

/// §29.1: the backing that keeps a train download across a power cut. These
/// tests cut power by keeping only what the backing reports written and by
/// damaging journal writes after the fact.
@Suite struct DownloadStoreTests {
  enum Event: Equatable {
    case read(offset: Int, count: Int)
    case write(offset: Int, count: Int)
    case flush
  }

  final class MemoryBacking: TrainDownloadBacking {
    var bytes: [UInt8]
    var events: [Event] = []
    var readsFail = false
    var failedReadOffsets: [Int] = []
    var writesFail = false

    init(bytes: Int) { self.bytes = [UInt8](repeating: 0, count: bytes) }

    func read(at offset: Int, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      events.append(.read(offset: offset, count: bytes.count))
      guard !readsFail, !failedReadOffsets.contains(offset), offset >= 0,
        offset + bytes.count <= self.bytes.count
      else { return false }
      bytes.copyBytes(from: self.bytes[offset..<(offset + bytes.count)])
      return true
    }

    func write(at offset: Int, from bytes: UnsafeRawBufferPointer) -> Bool {
      events.append(.write(offset: offset, count: bytes.count))
      guard !writesFail, offset >= 0, offset + bytes.count <= self.bytes.count else { return false }
      for i in 0..<bytes.count { self.bytes[offset + i] = bytes[i] }
      return true
    }

    func flush() -> Bool {
      events.append(.flush)
      return true
    }

    func firstWrite(at offset: Int) -> Int? {
      events.firstIndex {
        if case .write(offset: let at, count: _) = $0 { return at == offset }
        return false
      }
    }

    func firstWrite(before offset: Int) -> Int? {
      events.firstIndex {
        if case .write(offset: let at, count: _) = $0 { return at < offset }
        return false
      }
    }

    func flush(after index: Int, before end: Int) -> Bool {
      guard index + 1 < end else { return false }
      return events[(index + 1)..<end].contains(.flush)
    }

    func journalWrites() -> [Int] {
      events.compactMap {
        if case .write(offset: let at, count: _) = $0, at < trainDownloadStagingOffset {
          return at
        }
        return nil
      }
    }
  }

  func backing(for staging: UnsafeMutableRawBufferPointer) -> MemoryBacking {
    MemoryBacking(bytes: trainDownloadBackingBytes(stagedBytes: staging.count))
  }

  func checkpoint(_ mark: UInt8) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    for i in bytes.indices { bytes[i] = mark &+ UInt8(i) }
    return bytes
  }

  @Test func stagedBytesAreCopiedAndFlushedBeforeTheRecordThatNamesThem() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    for i in 100..<300 { staging[i] = UInt8(i & 0xff) }

    let stagedStored = store.storeStaged(100..<300)
    #expect(stagedStored)
    let stagedStart = trainDownloadStagingOffset + 100
    #expect(
      Array(backing.bytes[stagedStart..<(stagedStart + 200)])
        == Array(100..<300).map { UInt8($0 & 0xff) })
    let storedRecord = checkpoint(7)
    let stored = storedRecord.withUnsafeBytes { store.storeRecord($0) }
    #expect(stored)

    guard let stagedWrite = backing.firstWrite(at: trainDownloadStagingOffset + 100),
      let recordWrite = backing.firstWrite(before: trainDownloadStagingOffset)
    else {
      Issue.record("the staged write or the record write is missing: \(backing.events)")
      return
    }
    #expect(stagedWrite < recordWrite)
    #expect(backing.flush(after: stagedWrite, before: recordWrite))
    #expect(backing.flush(after: recordWrite, before: backing.events.count))
  }

  @Test func aTornNewestRecordLeavesThePreviousGenerationToContinueFrom() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let first = checkpoint(3)
    let second = checkpoint(9)
    #expect(first.withUnsafeBytes { store.storeRecord($0) })
    #expect(second.withUnsafeBytes { store.storeRecord($0) })
    guard let newestWrite = backing.journalWrites().last else {
      Issue.record("no record was written")
      return
    }
    // A power cut part-way through the newest write leaves bytes that are
    // neither the old entry nor a valid new one.
    for i in 0..<53 { backing.bytes[newestWrite + i] = 0xff }

    var fresh = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    let loaded = resumed.withUnsafeMutableBytes { fresh.loadRecord(into: $0) }
    #expect(loaded)
    #expect(resumed == first)
  }

  @Test func theNewestWholeGenerationIsTheRecordANewRunSees() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let first = checkpoint(3)
    let second = checkpoint(9)
    #expect(first.withUnsafeBytes { store.storeRecord($0) })
    #expect(second.withUnsafeBytes { store.storeRecord($0) })

    var fresh = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    #expect(resumed.withUnsafeMutableBytes { fresh.loadRecord(into: $0) })
    #expect(resumed == second)
  }

  @Test func discardingTheRecordIsAGenerationNewerThanTheRecord() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let record = checkpoint(5)
    #expect(record.withUnsafeBytes { store.storeRecord($0) })
    store.discardRecord()

    var fresh = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    #expect(!resumed.withUnsafeMutableBytes { fresh.loadRecord(into: $0) })

    // If the tombstone itself is torn, the older record may come back. That
    // is deliberate: installing an already installed train is idempotent,
    // while mistaking a torn record write for a tombstone would lose work.
    guard let tombstone = backing.journalWrites().last else {
      Issue.record("no tombstone was written")
      return
    }
    backing.bytes[tombstone] ^= 0xff
    var afterTombstoneTorn = JournaledTrainDownloadStore(staging: staging, backing: backing)
    #expect(resumed.withUnsafeMutableBytes { afterTombstoneTorn.loadRecord(into: $0) })
    #expect(resumed == record)
  }

  @Test func aDamagedOnlyRecordIsNoRecordAndBadInputWritesNothing() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let record = checkpoint(5)
    #expect(record.withUnsafeBytes { store.storeRecord($0) })
    guard let written = backing.journalWrites().last else {
      Issue.record("no record was written")
      return
    }
    backing.bytes[written + 80] ^= 0x20

    var fresh = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    #expect(!resumed.withUnsafeMutableBytes { fresh.loadRecord(into: $0) })

    let writes = backing.events.count
    let negativeStored = store.storeStaged((-1)..<4)
    let overflowingStored = store.storeStaged((staging.count - 1)..<(staging.count + 1))
    #expect(!negativeStored)
    #expect(!overflowingStored)
    let short = [UInt8](repeating: 1, count: trainDownloadCheckpointBytes - 1)
    #expect(!short.withUnsafeBytes { store.storeRecord($0) })
    #expect(backing.events.count == writes)
  }

  @Test func aSlotReadFailureDoesNotLetAnOlderGenerationReplaceTheNewest() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let first = checkpoint(3)
    let second = checkpoint(9)
    #expect(first.withUnsafeBytes { store.storeRecord($0) })
    #expect(second.withUnsafeBytes { store.storeRecord($0) })
    guard let newestWrite = backing.journalWrites().last else {
      Issue.record("no record was written")
      return
    }

    // The newest slot does not answer. Reading may use the older record, but
    // writing must not restart the generation sequence from it: when the slot
    // answers again the newer record is still the download's state.
    backing.failedReadOffsets = [newestWrite]
    var degraded = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    #expect(resumed.withUnsafeMutableBytes { degraded.loadRecord(into: $0) })
    #expect(resumed == first)
    let third = checkpoint(12)
    let writtenWhileDegraded = third.withUnsafeBytes { degraded.storeRecord($0) }
    #expect(!writtenWhileDegraded)

    backing.failedReadOffsets = []
    var restored = JournaledTrainDownloadStore(staging: staging, backing: backing)
    #expect(resumed.withUnsafeMutableBytes { restored.loadRecord(into: $0) })
    #expect(resumed == second)
  }

  @Test func backingFailureLeavesTheStoreWithoutANewRecord() {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    let backing = backing(for: staging)
    backing.readsFail = true
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    let record = checkpoint(8)
    #expect(!record.withUnsafeBytes { store.storeRecord($0) })

    backing.readsFail = false
    backing.writesFail = true
    #expect(!record.withUnsafeBytes { store.storeRecord($0) })
    backing.writesFail = false
    var fresh = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var resumed = [UInt8](repeating: 0, count: trainDownloadCheckpointBytes)
    #expect(!resumed.withUnsafeMutableBytes { fresh.loadRecord(into: $0) })
  }
}
