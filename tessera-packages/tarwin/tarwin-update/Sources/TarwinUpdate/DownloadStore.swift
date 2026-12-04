// Tarwin §29.1: the power-cut-safe backing of a download the update service
// keeps between its runs. The journal of progress records occupies the first
// two 4 KiB slots of the backing; the staging bytes follow it, so a record
// write never shares a block with staged bytes or with the other record copy.

/// Bytes one copy of a download record journal entry spans in the backing.
/// The slots are this far apart whether or not an entry fills one.
public let trainDownloadRecordSlotBytes = 4096

/// Bytes the two record journal slots span.
public let trainDownloadRecordJournalBytes = 2 * trainDownloadRecordSlotBytes

/// Where the staging bytes begin in the backing. Keeping the journal first
/// gives it one location however large the staging memory is, so a restarted
/// service finds it before it has reasoned about the train's sizes.
public let trainDownloadStagingOffset = trainDownloadRecordJournalBytes

private let journalEntryBytes = 280
private let journalMagic0 = UInt8(0x54)  // T
private let journalMagic1 = UInt8(0x44)  // D
private let journalMagic2 = UInt8(0x52)  // R
private let journalMagic3 = UInt8(0x4a)  // J
private let journalRevision = UInt8(1)
private let journalRecord = UInt8(1)
private let journalDiscarded = UInt8(2)

/// How much backing a download of `stagedBytes` of staging memory needs:
/// both record slots and then the staged bytes.
public func trainDownloadBackingBytes(stagedBytes: Int) -> Int {
  trainDownloadStagingOffset + stagedBytes
}

/// Byte storage behind a download: a file of the data volume, or the piece
/// of one reserved for this download. Reads and writes either cover the whole
/// extent or fail; `flush` returns only when what was written is durable.
/// A byte buffer is the caller's only for the duration of the call.
/// When this is a piece of a larger file, its offset zero is a 4096-byte
/// boundary of that file, so the two journal slots are apart in the backing
/// store itself and not only in this numbering.
public protocol TrainDownloadBacking: ~Copyable {
  mutating func read(at offset: Int, into bytes: UnsafeMutableRawBufferPointer) -> Bool
  mutating func write(at offset: Int, from bytes: UnsafeRawBufferPointer) -> Bool
  mutating func flush() -> Bool
}

/// A `TrainDownloadStore` over byte storage. Staged bytes are copied into the
/// backing and flushed before the progress record. The record is not trusted
/// to one write: every replacement carries a generation and its digest in one
/// of two block-separated slots, alternating generations, and removal is a
/// generationed tombstone. A power cut may destroy the newest write; the older
/// valid generation is still there to continue from.
///
/// `staging` is caller-owned memory and must outlive the store. It is the
/// memory the `TrainDownload` itself stages in.
public struct JournaledTrainDownloadStore<B: TrainDownloadBacking & ~Copyable>:
  TrainDownloadStore, ~Copyable
{
  public private(set) var backing: B
  public let staging: UnsafeMutableRawBufferPointer
  private var generation: UInt64
  private var scanned: Bool

  public init(staging: UnsafeMutableRawBufferPointer, backing: consuming B) {
    self.staging = staging
    self.backing = backing
    generation = 0
    scanned = false
  }

  /// Copy `range` of staging memory into the backing after the journal and
  /// flush it there. The record is written only after this has succeeded, so
  /// a record never names bytes a power cut could lose.
  public mutating func storeStaged(_ range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= staging.count else { return false }
    if range.isEmpty { return true }
    guard backing.write(
      at: trainDownloadStagingOffset + range.lowerBound,
      from: UnsafeRawBufferPointer(rebasing: staging[range]))
    else { return false }
    return backing.flush()
  }

  /// Read `range` of the durable staging bytes back into staging memory. The
  /// update service asks only for the prefix a checkpoint covers, so a run's
  /// restart cost is the bytes it can resume, not the whole staging file.
  public mutating func loadStaged(_ range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= staging.count else { return false }
    if range.isEmpty { return true }
    return backing.read(
      at: trainDownloadStagingOffset + range.lowerBound,
      into: UnsafeMutableRawBufferPointer(rebasing: staging[range]))
  }

  /// Write the record as the next generation in the slot the generation
  /// chooses, then flush it. The other slot keeps the previous generation.
  public mutating func storeRecord(_ record: UnsafeRawBufferPointer) -> Bool {
    guard record.count == trainDownloadCheckpointBytes else { return false }
    guard scanned || scanJournal() else { return false }
    guard generation < UInt64.max else { return false }
    let next = generation + 1
    guard writeEntry(kind: journalRecord, generation: next, record: record) else {
      return false
    }
    generation = next
    return true
  }

  /// Read both slots and use the newest generation whose whole entry,
  /// including its digest, is intact. False when the newest intact generation
  /// is a tombstone, when neither slot holds an intact entry, or when neither
  /// slot can be read.
  public mutating func loadRecord(into record: UnsafeMutableRawBufferPointer) -> Bool {
    guard record.count >= trainDownloadCheckpointBytes else { return false }
    var found = false
    var reads = 0
    var newestGeneration: UInt64 = 0
    var newestKind = UInt8(0)
    for slot in 0..<2 {
      var entry = InlineArray<280, UInt8>(repeating: 0)
      let read = withUnsafeMutableBytes(of: &entry) { bytes in
        backing.read(at: slot * trainDownloadRecordSlotBytes, into: bytes)
      }
      guard read else { continue }
      reads += 1
      withUnsafeBytes(of: &entry) { bytes in
        let raw = UnsafeRawBufferPointer(rebasing: bytes[0..<journalEntryBytes])
        guard entryValid(raw) else { return }
        let generation = littleWord(raw, at: 8, count: 8)
        guard !found || generation > newestGeneration else { return }
        found = true
        newestGeneration = generation
        newestKind = raw[5]
        if newestKind == journalRecord {
          UnsafeMutableRawBufferPointer(
            rebasing: record[0..<trainDownloadCheckpointBytes]
          ).copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[24..<248]))
        }
      }
    }
    guard reads > 0 else { return false }
    if reads == 2 {
      generation = found ? newestGeneration : 0
      scanned = true
    }
    return found && newestKind == journalRecord
  }

  /// Write a tombstone as the next generation. A record left readable by a
  /// failed or torn tombstone is only old work done again: the download and
  /// installation are idempotent. The protocol reports nothing here, so a
  /// backing failure simply leaves that safe outcome.
  public mutating func discardRecord() {
    guard scanned || scanJournal() else { return }
    guard generation < UInt64.max else { return }
    let next = generation + 1
    if writeEntry(kind: journalDiscarded, generation: next, record: nil) {
      generation = next
    }
  }

  /// Find the newest intact generation, so a new run of the service continues
  /// the sequence rather than overwriting the newest slot with generation 1.
  private mutating func scanJournal() -> Bool {
    var found = false
    var reads = 0
    var newest: UInt64 = 0
    for slot in 0..<2 {
      var entry = InlineArray<280, UInt8>(repeating: 0)
      let read = withUnsafeMutableBytes(of: &entry) { bytes in
        backing.read(at: slot * trainDownloadRecordSlotBytes, into: bytes)
      }
      guard read else { continue }
      reads += 1
      withUnsafeBytes(of: &entry) { bytes in
        let raw = UnsafeRawBufferPointer(rebasing: bytes[0..<journalEntryBytes])
        guard entryValid(raw) else { return }
        let generation = littleWord(raw, at: 8, count: 8)
        if !found || generation > newest {
          found = true
          newest = generation
        }
      }
    }
    // A slot that cannot be read may hide the newest generation. Writing
    // with a lower generation could overwrite or lose it when the fault
    // clears, so replacements wait for both slots to answer; an unreadable
    // slot that answers later as damaged is only redundancy lost.
    guard reads == 2 else { return false }
    generation = found ? newest : 0
    scanned = true
    return true
  }

  /// Write one generationed entry. The digest covers the fixed 248 bytes
  /// before it: magic, revision, kind, generation, record length, reserved
  /// zero bytes and the record. Bytes after the digest are not part of the
  /// entry; slots are a block apart so a torn write cannot corrupt the other.
  private mutating func writeEntry(
    kind: UInt8, generation: UInt64, record: UnsafeRawBufferPointer?
  ) -> Bool {
    var entry = InlineArray<280, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &entry) { bytes in
      bytes[0] = journalMagic0
      bytes[1] = journalMagic1
      bytes[2] = journalMagic2
      bytes[3] = journalMagic3
      bytes[4] = journalRevision
      bytes[5] = kind
      putLittle(bytes, at: 8, count: 8, value: generation)
      putLittle(
        bytes, at: 16, count: 2,
        value: UInt64(kind == journalRecord ? trainDownloadCheckpointBytes : 0))
      if let record {
        UnsafeMutableRawBufferPointer(rebasing: bytes[24..<248]).copyMemory(from: record)
      }
      let digest = SHA256.hash(UnsafeRawBufferPointer(rebasing: bytes[0..<248]))
      digest.write(into: bytes, at: 248)
      let slot = Int(generation & 1)
      guard backing.write(
        at: slot * trainDownloadRecordSlotBytes,
        from: UnsafeRawBufferPointer(rebasing: bytes[0..<journalEntryBytes]))
      else { return false }
      return backing.flush()
    }
  }
}

/// Whether an entry is whole and internally consistent. A torn or damaged
/// write is simply not a generation, never a partially trusted record.
private func entryValid(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard bytes.count >= journalEntryBytes else { return false }
  guard bytes[0] == journalMagic0, bytes[1] == journalMagic1,
    bytes[2] == journalMagic2, bytes[3] == journalMagic3,
    bytes[4] == journalRevision
  else { return false }
  let kind = bytes[5]
  guard kind == journalRecord || kind == journalDiscarded else { return false }
  guard bytes[6] == 0, bytes[7] == 0 else { return false }
  let recordBytes = littleWord(bytes, at: 16, count: 2)
  guard recordBytes == (kind == journalRecord ? UInt64(trainDownloadCheckpointBytes) : 0)
  else { return false }
  for i in 18..<24 where bytes[i] != 0 { return false }
  let digest = SHA256.hash(UnsafeRawBufferPointer(rebasing: bytes[0..<248]))
  return digest == Digest256(bytes, at: 248)
}
