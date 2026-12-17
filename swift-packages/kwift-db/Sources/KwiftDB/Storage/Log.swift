import Foundation

/// One write-ahead log record's fixed header: payload length and CRC-32C.
internal enum LogRecord {
  static let headerBytes = 8
}

/// Files an active WAL can append to and restore after a failed append.
internal protocol LogWritableFile {
  func append(_ data: Data) throws -> UInt64
  func synchronize() throws
  func truncate(to offset: UInt64) throws
  func size() throws -> UInt64
  func close() throws
}

extension StorageFile: LogWritableFile {}

/// The append-only writer for the active write-ahead log.
///
/// The batch's four-byte payload length and four-byte checksum precede the
/// encoded payload. A write is considered acknowledged only after the complete
/// record has been synchronized to storage.
internal final class LogWriter {
  private let file: any LogWritableFile
  private var end: UInt64
  /// A failed write or sync can leave an unacknowledged suffix on disk.
  private var requiresTailRepair = false
  /// Whether records were appended since the last sync.
  private(set) var hasUnsynchronizedRecords = false

  init(file: any LogWritableFile, end: UInt64) {
    self.file = file
    self.end = end
  }

  /// Creates a new, empty log with a never-used file number.
  static func create(at url: URL) throws -> LogWriter {
    LogWriter(file: try StorageFile.createNew(at: url), end: 0)
  }

  /// Reopens an existing log at its current end after recovery.
  static func openForAppend(at url: URL, validByteCount: UInt64) throws -> LogWriter {
    let file = try StorageFile.openForUpdating(at: url)
    try file.truncate(to: validByteCount)
    return LogWriter(file: file, end: validByteCount)
  }

  /// Synchronizes the log file as it stands.
  func synchronize() throws {
    try file.synchronize()
    hasUnsynchronizedRecords = false
  }

  /// Appends a checksummed record and, unless `synchronize` is false,
  /// waits for the file sync to finish. An unsynchronized record is durable
  /// only after a later sync of this log.
  func append(_ batch: SequencedBatch, synchronize: Bool = true) throws {
    let payload = batch.encodePayload()
    guard UInt32(exactly: payload.count) != nil else {
      throw KwiftDBError.io("write batch exceeds the four-byte WAL length")
    }
    var record = Data()
    BinaryWriter.appendBigEndian(UInt32(payload.count), to: &record)
    BinaryWriter.appendBigEndian(CRC32C.checksum(payload), to: &record)
    record.append(payload)
    if requiresTailRepair {
      guard try file.size() >= end else {
        throw KwiftDBError.corruptStorage("write-ahead log is shorter than its acknowledged prefix")
      }
      try file.truncate(to: end)
    }
    // A write can be partial before it throws. A failed fsync can also
    // leave the complete record in the file. In either case the next
    // append must discard that unacknowledged suffix before it writes.
    requiresTailRepair = true
    let offset = try file.append(record)
    guard offset == end else { throw KwiftDBError.io("write-ahead log end changed unexpectedly") }
    if synchronize {
      try file.synchronize()
      hasUnsynchronizedRecords = false
    } else {
      hasUnsynchronizedRecords = true
    }
    end += UInt64(record.count)
    requiresTailRepair = false
  }

  /// Closes the active log file.
  func close() throws { try file.close() }
}

/// Reads every acknowledged batch from a write-ahead log.
internal enum LogReader {
  /// Replays complete records in order.
  ///
  /// A truncated header, truncated payload, or checksum mismatch ends the log:
  /// that record and everything after it was not acknowledged. A complete
  /// checksum-valid record with an invalid batch is corruption and is reported.
  static func read(at url: URL) throws -> LogReadResult {
    let bytes: [UInt8]
    do { bytes = Array(try Data(contentsOf: url)) }
    catch { throw KwiftDBError.io("could not read \(url.path): \(error)") }

    var offset = 0
    var validByteCount = 0
    var batches: [SequencedBatch] = []
    while offset < bytes.count {
      guard bytes.count - offset >= LogRecord.headerBytes else { break }
      let length = readWord(bytes, at: offset)
      let expected = readWord(bytes, at: offset + 4)
      offset += LogRecord.headerBytes
      guard UInt64(length) <= UInt64(bytes.count - offset) else { break }
      let end = offset + Int(length)
      let payload = Array(bytes[offset..<end])
      guard CRC32C.checksum(payload) == expected else { break }
      do { batches.append(try SequencedBatch.decodePayload(Data(payload))) }
      catch { throw KwiftDBError.corruptStorage("invalid batch in \(url.lastPathComponent): \(error.localizedDescription)") }
      offset = end
      validByteCount = end
    }
    return LogReadResult(batches: batches, validByteCount: UInt64(validByteCount))
  }

  private static func readWord(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }
}
