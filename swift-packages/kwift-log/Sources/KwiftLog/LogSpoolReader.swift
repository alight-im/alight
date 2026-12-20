import Foundation
import Kten

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

/// Where a reader has got to in a service folder: a segment and the offset
/// after the last frame it consumed.
public struct LogSpoolCursor: Hashable, Codable, Sendable {
  /// The segment's file name.
  public var segment: String
  /// The offset in it after the last consumed frame.
  public var offset: UInt64
  /// The incarnation and sequence of the last record consumed, so a reader
  /// can tell when the segments that follow skip sequences.
  public var incarnation: UInt64?
  public var sequence: UInt64?

  /// Creates a cursor.
  public init(segment: String, offset: UInt64, incarnation: UInt64? = nil, sequence: UInt64? = nil) {
    self.segment = segment
    self.offset = offset
    self.incarnation = incarnation
    self.sequence = sequence
  }
}

/// Reads one service folder of a spool root, for the shipper: bounded
/// batches of one source's records from a cursor, oldest first.
///
/// A frame cut short or failing its checksum at the end of a segment that
/// is still being written is read again later; in a segment whose writer
/// has finished with it, it is a frame torn by a crash, and the rest of the
/// segment is skipped with a loss record.
public struct LogSpoolReader: Sendable {
  /// One batch: its source, its records and where the next read starts.
  public struct Batch: Sendable {
    /// The process the records came from; nil when the batch only moved
    /// the cursor past segments that held nothing more.
    public var source: LogSource?
    /// The records, oldest first.
    public var records: [LogRecord]
    /// The cursor after the batch.
    public var end: LogSpoolCursor
  }

  /// The service folder.
  public let directory: URL

  /// A reader of `directory`.
  public init(directory: URL) {
    self.directory = directory
  }

  /// The folder's segment names, in writing order.
  public func segments() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { LogSpool.incarnation(ofSegment: $0) != nil }
      .sorted()
  }

  /// The cursor last committed, if any.
  public func savedCursor() throws -> LogSpoolCursor? {
    let file = directory.appending(path: "cursor")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try KtenDecoder().decode(LogSpoolCursor.self, from: Data(contentsOf: file))
  }

  /// Records `cursor` as delivered (by an atomic rename) and deletes every
  /// segment before it whose writer has finished with it, and the cursor's
  /// own segment once it is wholly read and finished.
  public func commit(_ cursor: LogSpoolCursor) throws {
    let file = directory.appending(path: "cursor")
    let staged = directory.appending(path: "cursor.next")
    try KtenEncoder().encode(cursor).write(to: staged)
    guard rename(staged.path, file.path) == 0 else {
      throw LogSpoolError.system(operation: "rename", path: file.path, code: errno)
    }
    let names = try segments()
    for name in names where name <= cursor.segment {
      let path = directory.appending(path: name).path
      if name == cursor.segment {
        let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? .max
        guard cursor.offset >= size else { continue }
      }
      guard isFinished(name, among: names) else { continue }
      _ = unlink(path)
    }
  }

  /// Reads up to `recordLimit` records or about `byteLimit` bytes after
  /// `cursor` (from the first segment without one), all of one source.
  /// Answers nil when there is nothing at all to read.
  public func read(after cursor: LogSpoolCursor?, recordLimit: Int = 2_000, byteLimit: Int = 256 << 10) throws -> Batch? {
    let names = try segments()
    guard !names.isEmpty else { return nil }
    var index: Int
    var offset: Int
    if let cursor {
      if let found = names.firstIndex(of: cursor.segment) {
        index = found
        offset = Int(cursor.offset)
      } else if let later = names.firstIndex(where: { $0 > cursor.segment }) {
        index = later
        offset = 0
      } else {
        return nil
      }
    } else {
      index = 0
      offset = 0
    }
    var batch = Batch(source: nil, records: [], end: cursor ?? LogSpoolCursor(segment: names[index], offset: 0))
    var bytes = 0
    var last = (incarnation: cursor?.incarnation, sequence: cursor?.sequence ?? 0)
    while index < names.count {
      let name = names[index]
      let data = try Data(contentsOf: directory.appending(path: name))
      let (segmentSource, headerEnd) = try Self.header(of: data, name: name)
      // A batch holds one source's records; a segment of another starts the next.
      if !batch.records.isEmpty, batch.source?.incarnation != segmentSource.incarnation { return batch }
      batch.source = segmentSource
      if offset < headerEnd, let first = LogSpool.firstSequence(ofSegment: name) {
        // Segments deleted by a cap, with any loss records they held: the
        // gap in sequence numbers says what went.
        let expected = last.incarnation == segmentSource.incarnation ? last.sequence + 1 : 1
        if first > expected {
          batch.records.append(Self.gap(segment: name, source: segmentSource, first: expected, last: first - 1))
        }
        last = (segmentSource.incarnation, first - 1)
      }
      offset = max(offset, headerEnd)
      let finished = isFinished(name, among: names)
      reading: while offset < data.count {
        switch LogFrame.parse(data, at: offset) {
        case .frame(let frame):
          let record = Self.record(frame, source: segmentSource, segment: name)
          batch.records.append(record)
          if record.sequence > 0 { last = (segmentSource.incarnation, record.sequence) }
          bytes += frame.end - offset
          offset = frame.end
          batch.end = LogSpoolCursor(segment: name, offset: UInt64(offset), incarnation: last.incarnation, sequence: last.sequence)
          if batch.records.count >= recordLimit || bytes >= byteLimit { return batch }
        case .incomplete, .corrupt:
          guard finished else { return batch }
          batch.records.append(Self.torn(segment: name, source: segmentSource, at: offset))
          offset = data.count
          break reading
        }
      }
      batch.end = LogSpoolCursor(segment: name, offset: UInt64(data.count), incarnation: last.incarnation, sequence: last.sequence)
      guard finished else { return batch }
      index += 1
      offset = 0
    }
    return batch
  }

  /// Whether no process writes `segment` any more: a later segment of its
  /// incarnation exists, or no one holds its lock.
  public func isFinished(_ segment: String, among names: [String]) -> Bool {
    guard let incarnation = LogSpool.incarnation(ofSegment: segment) else { return true }
    if names.contains(where: { $0 > segment && LogSpool.incarnation(ofSegment: $0) == incarnation }) { return true }
    let path = directory.appending(path: segment).path
    let descriptor = open(path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return true }
    defer { _ = Self.closeDescriptor(descriptor) }
    return SegmentLock.isFree(descriptor)
  }

  // MARK: - Decoding

  static func header(of data: Data, name: String) throws -> (LogSource, Int) {
    guard data.starts(with: LogSpool.magic),
      case .frame(let frame) = LogFrame.parse(data, at: LogSpool.magic.count), frame.kind == LogFrame.sourceKind
    else { throw LogSpoolError.notASegment(name) }
    return (try KtenDecoder().decode(LogSource.self, from: frame.payload), frame.end)
  }

  static func record(_ frame: LogFrame.Parsed, source: LogSource, segment: String) -> LogRecord {
    do {
      if frame.kind == LogRecordKind.crash.rawValue { return try CrashFrame(payload: frame.payload).record }
      guard let kind = LogRecordKind(rawValue: frame.kind) else {
        throw LogSpoolError.malformedFrame("unknown frame kind \(frame.kind)")
      }
      return try LogFrame.decodeRecord(kind: kind, payload: frame.payload, incarnation: source.incarnation)
    } catch {
      return loss("a spool record could not be decoded", source: source, segment: segment, fields: ["error" => error])
    }
  }

  static func gap(segment: String, source: LogSource, first: UInt64, last: UInt64) -> LogRecord {
    loss(
      "records were dropped from the spool", source: source, segment: segment,
      fields: [LogField("first", first), LogField("last", last), LogField("count", last - first + 1)])
  }

  static func torn(segment: String, source: LogSource, at offset: Int) -> LogRecord {
    loss("a torn frame ended a spool segment", source: source, segment: segment, fields: [LogField("offset", offset)])
  }

  private static func loss(_ message: String, source: LogSource, segment: String, fields: [LogField]) -> LogRecord {
    let event = LogEvent(
      timestamp: Date(), level: .warning, subsystem: "kwiftlog.spool", message: message,
      fields: [LogField("segment", segment)] + fields,
      context: LogContext(fileID: "KwiftLog/LogSpoolReader.swift", filePath: #filePath, line: #line, function: #function))
    // Sequence 0 is never a written record's, so a loss the reader notes
    // never replaces one; its time keeps it distinct from other losses.
    return LogRecord(kind: .loss, incarnation: source.incarnation, sequence: 0, event: event)
  }

  private static func closeDescriptor(_ target: Int32) -> Int32 {
    #if canImport(Darwin)
      return Darwin.close(target)
    #elseif canImport(Glibc)
      return Glibc.close(target)
    #elseif canImport(Musl)
      return Musl.close(target)
    #elseif canImport(Android)
      return Android.close(target)
    #else
      return -1
    #endif
  }
}
