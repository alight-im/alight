import CKwiftLogCrash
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

/// A process's spool: the append-only segment files its records are written
/// to before anything ships them (docs: Logging, Spool and shipper).
///
/// Each record is one `write` of a whole frame on a file opened for
/// appending, so a record is in the kernel's page cache once ``append(_:kind:)``
/// returns and survives the process hanging or dying. Critical events are
/// also synchronized to disk. Segments are named
/// `<start ms>-<incarnation hex>-<first sequence>.spool`, so names sort in
/// writing order and say what a missing file held. The newest segment is
/// held under an exclusive `flock` for as long as the process writes it,
/// which tells a reader whether its writer is still alive.
///
/// The spool is bounded: a segment closes at ``Limits/segmentBytes``, and
/// opening one past ``Limits/capacityBytes`` deletes the oldest segment and
/// writes a loss record naming the sequences that went. Logging never waits
/// for delivery.
///
/// The lock is held for one `write`: logging is synchronous and must never
/// suspend or hop executors, and the record's sequence must match its place
/// in the file, so an actor cannot serve here.
public final class LogSpool: @unchecked Sendable {
  /// A spool's size bounds.
  public struct Limits: Sendable, Equatable {
    /// The size at which a segment closes and the next opens.
    public var segmentBytes: Int
    /// The most this process's segments may hold together.
    public var capacityBytes: Int

    /// Bounds of `segmentBytes` per segment and `capacityBytes` in all.
    public init(segmentBytes: Int = 1 << 20, capacityBytes: Int = 32 << 20) {
      self.segmentBytes = max(4 << 10, segmentBytes)
      self.capacityBytes = max(self.segmentBytes * 2, capacityBytes)
    }
  }

  /// The bytes every segment starts with.
  public static let magic = Data("KWLSPOOL".utf8)
  /// The extension of segment files.
  public static let segmentExtension = "spool"
  /// The largest encoded event a record keeps; a larger one keeps its
  /// message and loses its fields, which a field says.
  public static let eventLimit = 64 << 10

  /// The service folder the segments are in.
  public let directory: URL
  /// The process the records belong to.
  public let source: LogSource
  /// The spool's bounds.
  public let limits: Limits

  private struct Segment {
    var name: String
    var firstSequence: UInt64
    var bytes: Int
  }

  private let lock = NSLock()
  private var descriptor: Int32 = -1
  private var segments: [Segment] = []
  private var headerBytes = 0
  private var nextSequence: UInt64 = 1
  private var pendingLoss: (first: UInt64, last: UInt64, count: UInt64)?
  private var reportedFailure = false

  /// Opens a spool in `directory` (created if needed) for `source`, and its
  /// first segment.
  public init(directory: URL, source: LogSource, limits: Limits = Limits()) throws {
    #if os(Windows) || os(WASI)
      throw LogSpoolError.unsupportedPlatform
    #else
      self.directory = directory
      self.source = source
      self.limits = limits
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      // Where the Swift backtracer writes this process's crash reports
      // (`SWIFT_BACKTRACE=…,output-to=<spool>/crashes`), for the shipper.
      try FileManager.default.createDirectory(at: directory.appending(path: "crashes", directoryHint: .isDirectory), withIntermediateDirectories: true)
      let name = Self.segmentName(source, firstSequence: 1)
      let (opened, header) = try openSegment(name)
      descriptor = opened
      headerBytes = header
      segments = [Segment(name: name, firstSequence: 1, bytes: header)]
      kwiftlog_crash_set_descriptor(opened)
      kwiftlog_crash_set_next_sequence(1)
    #endif
  }

  deinit { close() }

  /// The name of the segment of `source` whose first record is `firstSequence`.
  public static func segmentName(_ source: LogSource, firstSequence: UInt64) -> String {
    let started = UInt64(max(0, source.started.timeIntervalSince1970 * 1000))
    let millis = String(started)
    let incarnation = String(source.incarnation, radix: 16)
    let sequence = String(firstSequence)
    return String(repeating: "0", count: max(0, 13 - millis.count)) + millis + "-"
      + String(repeating: "0", count: 16 - incarnation.count) + incarnation + "-"
      + String(repeating: "0", count: max(0, 12 - sequence.count)) + sequence + "." + segmentExtension
  }

  /// The incarnation a segment name belongs to, or nil for another file.
  public static func incarnation(ofSegment name: String) -> UInt64? {
    let parts = name.split(separator: "-")
    guard parts.count == 3, name.hasSuffix("." + segmentExtension) else { return nil }
    return UInt64(parts[1], radix: 16)
  }

  /// The sequence of a segment's first record, from its name.
  public static func firstSequence(ofSegment name: String) -> UInt64? {
    let parts = name.dropLast(segmentExtension.count + 1).split(separator: "-")
    guard parts.count == 3, name.hasSuffix("." + segmentExtension) else { return nil }
    return UInt64(parts[2])
  }

  /// The KwiftLog backend writing every event it receives to this spool.
  public var backend: SpoolLogBackend { SpoolLogBackend(spool: self) }

  /// Appends one record holding `event`. Never throws and never waits on
  /// anything but its own `write`: a record that cannot be written is
  /// counted and reported by a loss record once writing works again.
  public func append(_ event: LogEvent, kind: LogRecordKind = .event) {
    let encoded: Data
    do {
      encoded = try Self.encode(event)
    } catch {
      TextLogBackend.writeStandardError("log spool: an event could not be encoded: \(error)")
      return
    }
    lock.lock()
    defer { lock.unlock() }
    guard descriptor >= 0 else { return }
    writeLossIfPending()
    writeRecord(kind: kind, encoded: encoded, synchronize: event.level == .critical || kind == .crash)
  }

  /// Synchronizes everything written so far to disk.
  public func synchronize() {
    lock.lock()
    defer { lock.unlock() }
    guard descriptor >= 0 else { return }
    _ = fsync(descriptor)
  }

  /// Closes the spool; later appends are ignored. Its segments stay for
  /// the shipper.
  public func close() {
    lock.lock()
    defer { lock.unlock() }
    guard descriptor >= 0 else { return }
    _ = fsync(descriptor)
    _ = closeDescriptor(descriptor)
    descriptor = -1
    kwiftlog_crash_set_descriptor(-1)
  }

  /// Runs `body` with the descriptor of the segment being written, under
  /// the spool's lock (for installing the crash handler).
  func withDescriptor<Result>(_ body: (Int32) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(descriptor)
  }

  // MARK: - Writing (under the lock)

  private static func encode(_ event: LogEvent) throws -> Data {
    let encoded = try event.ktenEncoded()
    guard encoded.count > eventLimit else { return encoded }
    var bounded = event
    bounded.fields = [LogField("fields_dropped", bounded.fields.count), LogField("encoded_bytes", encoded.count)]
    return try bounded.ktenEncoded()
  }

  private func writeRecord(kind: LogRecordKind, encoded: Data, synchronize: Bool) {
    let sequence = nextSequence
    let frame = LogFrame.record(kind: kind, sequence: sequence, event: encoded)
    if let current = segments.last, current.bytes > headerBytes, current.bytes + frame.count > limits.segmentBytes {
      rotate()
    }
    nextSequence += 1
    kwiftlog_crash_set_next_sequence(nextSequence)
    guard writeAll(descriptor, frame) else {
      noteLoss(sequence)
      return
    }
    segments[segments.count - 1].bytes += frame.count
    if synchronize { _ = fsync(descriptor) }
    if reportedFailure {
      reportedFailure = false
      TextLogBackend.writeStandardError("log spool: writing resumed in \(directory.path)")
    }
  }

  private func noteLoss(_ sequence: UInt64) {
    if let loss = pendingLoss {
      pendingLoss = (loss.first, sequence, loss.count + 1)
    } else {
      pendingLoss = (sequence, sequence, 1)
    }
    if !reportedFailure {
      reportedFailure = true
      TextLogBackend.writeStandardError("log spool: a record could not be written in \(directory.path): errno \(errno)")
    }
  }

  private func noteDropped(first: UInt64, last: UInt64) {
    guard last >= first else { return }
    let count = last - first + 1
    if let loss = pendingLoss {
      pendingLoss = (min(loss.first, first), max(loss.last, last), loss.count + count)
    } else {
      pendingLoss = (first, last, count)
    }
  }

  private func writeLossIfPending() {
    guard let loss = pendingLoss else { return }
    pendingLoss = nil
    let event = LogEvent(
      timestamp: Date(), level: .warning, subsystem: "kwiftlog.spool", message: "records were dropped from the spool",
      fields: [LogField("first", loss.first), LogField("last", loss.last), LogField("count", loss.count)],
      context: LogContext(fileID: "KwiftLog/LogSpool.swift", filePath: #filePath, line: #line, function: #function))
    do {
      writeRecord(kind: .loss, encoded: try KtenEncoder().encode(event), synchronize: false)
    } catch {
      TextLogBackend.writeStandardError("log spool: a loss record could not be encoded: \(error)")
    }
  }

  /// Opens the next segment, then enforces the capacity from the oldest.
  private func rotate() {
    let name = Self.segmentName(source, firstSequence: nextSequence)
    let opened: Int32
    let header: Int
    do {
      (opened, header) = try openSegment(name)
    } catch {
      if !reportedFailure {
        reportedFailure = true
        TextLogBackend.writeStandardError("log spool: the next segment could not be opened: \(error)")
      }
      return
    }
    let previous = descriptor
    descriptor = opened
    kwiftlog_crash_set_descriptor(opened)
    _ = closeDescriptor(previous)
    segments.append(Segment(name: name, firstSequence: nextSequence, bytes: header))
    var total = segments.reduce(0) { $0 + $1.bytes }
    while total > limits.capacityBytes, segments.count > 1 {
      let oldest = segments.removeFirst()
      total -= oldest.bytes
      // A segment the shipper already sent and deleted is no loss.
      if unlink(directory.appending(path: oldest.name).path) == 0 {
        noteDropped(first: oldest.firstSequence, last: segments[0].firstSequence - 1)
      }
    }
  }

  private func openSegment(_ name: String) throws -> (Int32, Int) {
    let path = directory.appending(path: name).path
    let opened = openSegmentFile(path)
    guard opened >= 0 else { throw LogSpoolError.system(operation: "open", path: path, code: errno) }
    // Held until the segment is closed or the process ends: a reader that
    // can take it knows no one writes the segment any more.
    SegmentLock.hold(opened)
    var header = Self.magic
    header.append(try LogFrame.source(source))
    guard writeAll(opened, header) else {
      let code = errno
      _ = closeDescriptor(opened)
      throw LogSpoolError.system(operation: "write", path: path, code: code)
    }
    return (opened, header.count)
  }

  private func writeAll(_ target: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { buffer in
      var written = 0
      while written < buffer.count {
        let result = write(target, buffer.baseAddress! + written, buffer.count - written)
        if result < 0 {
          if errno == EINTR { continue }
          return false
        }
        written += result
      }
      return true
    }
  }

  private func closeDescriptor(_ target: Int32) -> Int32 {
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

/// The backend that writes every event to a ``LogSpool``.
public struct SpoolLogBackend: LogBackend {
  /// The spool events go to.
  public let spool: LogSpool

  /// Writes events to `spool`.
  public init(spool: LogSpool) {
    self.spool = spool
  }

  public func write(_ event: LogEvent) {
    spool.append(event)
  }
}

/// Opens a segment file for appending, creating it if needed. A free
/// function, so `open` is the system call and not ``LogSpool/open(source:environment:)``.
private func openSegmentFile(_ path: String) -> Int32 {
  #if os(Windows) || os(WASI)
    return -1
  #else
    return open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o640)
  #endif
}
