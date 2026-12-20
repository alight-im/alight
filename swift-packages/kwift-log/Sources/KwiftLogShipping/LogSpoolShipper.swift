import Foundation
import Kten
import KwiftLog

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The machine's shipper: carries every spool under a root to the log
/// service, separate from every producer (docs: Logging, Spool and shipper).
///
/// Each pass visits every service folder in turn, starting one further
/// along each time so a busy service cannot starve the others, and sends at
/// most one batch per folder: one source's records as a Kten ``LogBatch``,
/// `POST`ed to ``Configuration/endpoint``. A folder's cursor moves only
/// after the service accepts the batch, so delivery is at least once; the
/// service deduplicates by incarnation and sequence. Failures back off and
/// keep the records in the spool. The shipper holds one batch in memory,
/// enforces the spool root's byte limit, ships the Swift backtracer's
/// reports, and writes a heartbeat to its own spool every minute.
public actor LogSpoolShipper {
  /// Where the shipper reads, where it sends, and its bounds.
  public struct Configuration: Sendable {
    /// The spool root: one folder per service.
    public var root: URL
    /// The log service's ingest URL (`…/v1/logs/events`).
    public var endpoint: URL
    /// Where each upload's bearer comes from; none sends no credential.
    public var credentials: ShipperCredentials?
    /// The machine's journal, when the shipper reads it.
    public var journal: JournalSource.Configuration?
    /// The most records one batch holds.
    public var recordLimit: Int
    /// About the most bytes one batch holds.
    public var byteLimit: Int
    /// The most the whole spool root may hold.
    public var spoolLimit: Int
    /// The time between passes.
    public var interval: Duration
    /// The time between heartbeats.
    public var heartbeatInterval: Duration

    /// A configuration with the default bounds.
    public init(
      root: URL, endpoint: URL, credentials: ShipperCredentials? = nil, journal: JournalSource.Configuration? = nil, recordLimit: Int = 2_000, byteLimit: Int = 256 << 10,
      spoolLimit: Int = 256 << 20, interval: Duration = .seconds(1), heartbeatInterval: Duration = .seconds(60)
    ) {
      self.root = root
      self.endpoint = endpoint
      self.credentials = credentials
      self.journal = journal
      self.recordLimit = recordLimit
      self.byteLimit = byteLimit
      self.spoolLimit = spoolLimit
      self.interval = interval
      self.heartbeatInterval = heartbeatInterval
    }
  }

  /// The log service's answer to one upload.
  public struct Reply: Sendable {
    public var status: Int
    public var retryAfter: Duration?

    public init(status: Int, retryAfter: Duration? = nil) {
      self.status = status
      self.retryAfter = retryAfter
    }
  }

  /// What one pass did.
  public struct Pass: Sendable, Equatable {
    /// Records the service accepted.
    public var shipped = 0
    /// Uploads that failed.
    public var failed = 0
  }

  /// The longest a backtracer report is shipped; the rest stays on disk.
  static let reportLimit = 256 << 10

  public nonisolated let configuration: Configuration
  /// The shipper's own spool: its events, heartbeats and loss notes.
  public nonisolated let spool: LogSpool?
  private let post: @Sendable (URLRequest) async throws -> Reply
  private var nextAttempt: ContinuousClock.Instant?
  private var backoff: Duration = .seconds(1)
  private var start = 0
  private var recordLimit: Int
  private var lastHeartbeat: ContinuousClock.Instant?
  private var failing: String?
  private var lastJournalRead: ContinuousClock.Instant?
  /// How often the journal is read: each read runs `journalctl`.
  static let journalInterval: Duration = .seconds(10)

  /// A shipper posting with its own URL session.
  public init(configuration: Configuration, spool: LogSpool?) {
    let session = URLSession(configuration: .ephemeral)
    self.init(configuration: configuration, spool: spool) { request in
      let (_, response) = try await session.data(for: request)
      guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      let header = response.value(forHTTPHeaderField: "Retry-After")
      return Reply(status: response.statusCode, retryAfter: header.flatMap(Int.init).map { .seconds($0) })
    }
  }

  /// A shipper posting through `post`.
  public init(configuration: Configuration, spool: LogSpool?, post: @escaping @Sendable (URLRequest) async throws -> Reply) {
    self.configuration = configuration
    self.spool = spool
    self.post = post
    self.recordLimit = configuration.recordLimit
  }

  /// Ships until cancelled.
  public func run() async {
    while !Task.isCancelled {
      _ = await pass()
      do {
        try await Task.sleep(for: configuration.interval)
      } catch {
        #log(.notice, "the shipper stopped", in: "kwiftlog.shipper") { "reason" => "\(error)" }
        return
      }
    }
  }

  /// One pass over every service folder.
  public func pass(now: ContinuousClock.Instant = .now) async -> Pass {
    var result = Pass()
    heartbeatIfDue(now)
    enforceSpoolLimit()
    if let nextAttempt, now < nextAttempt { return result }
    let folders: [URL]
    do {
      folders = try serviceFolders()
    } catch {
      #log(.error, "the spool root could not be listed", in: "kwiftlog.shipper") {
        "root" => configuration.root.path
        "error" => error
      }
      return result
    }
    switch await shipJournal(now) {
    case .stop:
      result.failed += 1
      return result
    case .continue(let shipped):
      result.shipped += shipped
    }
    guard !folders.isEmpty else { return result }
    start = (start + 1) % folders.count
    for folder in folders[start...] + folders[..<start] {
      switch await shipCrashReports(in: folder) {
      case .stop:
        result.failed += 1
        return result
      case .continue(let shipped):
        result.shipped += shipped
      }
      switch await shipBatch(from: folder) {
      case .stop:
        result.failed += 1
        return result
      case .continue(let shipped):
        result.shipped += shipped
      }
    }
    return result
  }

  private enum Step {
    case `continue`(Int)
    case stop
  }

  /// Ships what is new in the machine's journal, every
  /// ``journalInterval``, and moves its cursor once every unit's batch is
  /// accepted.
  private func shipJournal(_ now: ContinuousClock.Instant) async -> Step {
    guard let journal = configuration.journal else { return .continue(0) }
    if let lastJournalRead, now - lastJournalRead < Self.journalInterval { return .continue(0) }
    lastJournalRead = now
    let source = JournalSource(configuration: journal)
    do {
      guard let (batches, cursor) = try await source.read() else { return .continue(0) }
      var shipped = 0
      for batch in batches {
        switch await upload(batch) {
        case .accepted:
          shipped += batch.records.count
        case .refused(let status):
          note(LogEvent.shipper(.error, "the log service refused a journal batch; its records were dropped", [
            LogField("service", batch.source.service), LogField("records", batch.records.count), LogField("status", status),
          ]), kind: .loss)
        case .retry:
          return .stop
        }
      }
      try source.commit(cursor)
      return .continue(shipped)
    } catch {
      #log(.error, "the journal could not be read", in: "kwiftlog.shipper") { "error" => error }
      return .continue(0)
    }
  }

  private func serviceFolders() throws -> [URL] {
    let files = FileManager.default
    guard files.fileExists(atPath: configuration.root.path) else { return [] }
    return try files.contentsOfDirectory(at: configuration.root, includingPropertiesForKeys: [.isDirectoryKey])
      .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private func shipBatch(from folder: URL) async -> Step {
    let reader = LogSpoolReader(directory: folder)
    do {
      let cursor = try reader.savedCursor()
      guard let batch = try reader.read(after: cursor, recordLimit: recordLimit, byteLimit: configuration.byteLimit)
      else { return .continue(0) }
      guard let source = batch.source, !batch.records.isEmpty else {
        if batch.end != cursor { try reader.commit(batch.end) }
        return .continue(0)
      }
      switch await upload(LogBatch(source: source, records: batch.records)) {
      case .accepted:
        try reader.commit(batch.end)
        recordLimit = configuration.recordLimit
        return .continue(batch.records.count)
      case .refused(let status):
        // The service will never take this batch: skip it, visibly.
        try reader.commit(batch.end)
        note(LogEvent.shipper(.error, "the log service refused a batch; its records were dropped", [
          LogField("service", source.service), LogField("records", batch.records.count), LogField("status", status),
        ]), kind: .loss)
        return .continue(0)
      case .retry:
        return .stop
      }
    } catch {
      #log(.error, "a spool folder could not be read", in: "kwiftlog.shipper") {
        "folder" => folder.path
        "error" => error
      }
      return .continue(0)
    }
  }

  /// Ships each report the Swift backtracer wrote in `crashes`, then
  /// deletes it.
  private func shipCrashReports(in folder: URL) async -> Step {
    let crashes = folder.appending(path: "crashes", directoryHint: .isDirectory)
    let files = FileManager.default
    guard files.fileExists(atPath: crashes.path) else { return .continue(0) }
    var shipped = 0
    do {
      for report in try files.contentsOfDirectory(at: crashes, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
        let handle = try FileHandle(forReadingFrom: report)
        let text = try handle.read(upToCount: Self.reportLimit) ?? Data()
        try handle.close()
        let identity = Self.stableIdentity(folder.lastPathComponent + "/" + report.lastPathComponent)
        var source = spool?.source ?? LogSource(service: folder.lastPathComponent)
        source.service = folder.lastPathComponent
        source.incarnation = identity
        let modified = (try files.attributesOfItem(atPath: report.path)[.modificationDate] as? Date) ?? Date()
        let event = LogEvent(
          timestamp: modified, level: .critical, subsystem: "kwiftlog.crash", message: "a crash report was written",
          fields: [LogField("report", report.lastPathComponent), LogField("backtrace", String(decoding: text, as: UTF8.self))],
          context: LogContext(fileID: "KwiftLogShipping/LogSpoolShipper.swift", filePath: #filePath, line: #line, function: #function))
        switch await upload(LogBatch(source: source, records: [LogRecord(kind: .crash, incarnation: identity, sequence: 1, event: event)])) {
        case .accepted, .refused:
          try files.removeItem(at: report)
          shipped += 1
        case .retry:
          return .stop
        }
      }
    } catch {
      #log(.error, "a crash report could not be shipped", in: "kwiftlog.shipper") {
        "folder" => crashes.path
        "error" => error
      }
    }
    return .continue(shipped)
  }

  private enum Outcome {
    case accepted
    case refused(Int)
    case retry
  }

  private func upload(_ batch: LogBatch) async -> Outcome {
    var request = URLRequest(url: configuration.endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 30
    request.setValue("application/x-kten", forHTTPHeaderField: "content-type")
    do {
      if let token = try await configuration.credentials?.bearer() {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
      }
      request.httpBody = try KtenEncoder().encode(batch)
    } catch {
      fail("the batch or the credential could not be prepared: \(error)", after: .seconds(60))
      return .retry
    }
    let reply: Reply
    do {
      reply = try await post(request)
    } catch {
      fail("the upload failed: \(error)", after: backoff)
      return .retry
    }
    switch reply.status {
    case 200..<300:
      if let failing {
        #log(.notice, "log delivery resumed", in: "kwiftlog.shipper") { "after" => failing }
        self.failing = nil
      }
      backoff = .seconds(1)
      nextAttempt = nil
      return .accepted
    case 401, 403:
      await configuration.credentials?.invalidate()
      fail("the log service refused the credential (HTTP \(reply.status))", after: .seconds(300))
      return .retry
    case 413:
      recordLimit = max(1, recordLimit / 2)
      return .retry
    case 408, 425, 429, 500..<600:
      fail("the log service is unavailable (HTTP \(reply.status))", after: max(backoff, reply.retryAfter ?? .zero))
      return .retry
    default:
      return .refused(reply.status)
    }
  }

  private func fail(_ reason: String, after delay: Duration) {
    if failing == nil {
      #log(.warning, "log delivery paused", in: "kwiftlog.shipper") {
        "reason" => reason
        "retry_ms" => Int(delay.components.seconds * 1000)
      }
    }
    failing = reason
    nextAttempt = .now + delay
    backoff = min(.seconds(60), backoff * 2)
  }

  private func heartbeatIfDue(_ now: ContinuousClock.Instant) {
    if let lastHeartbeat, now - lastHeartbeat < configuration.heartbeatInterval { return }
    lastHeartbeat = now
    let (bytes, segments) = spoolSize()
    note(LogEvent.shipper(.info, "the shipper is running", [
      LogField("spool_bytes", bytes), LogField("segments", segments),
    ]), kind: .heartbeat)
  }

  private func note(_ event: LogEvent, kind: LogRecordKind) {
    spool?.append(event, kind: kind)
  }

  /// Every segment under the root, oldest first, with its folder and size.
  private func allSegments() -> [(folder: URL, name: String, bytes: Int)] {
    var found: [(URL, String, Int)] = []
    do {
      for folder in try serviceFolders() {
        for name in try LogSpoolReader(directory: folder).segments() {
          let size = (try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)[.size] as? NSNumber)?.intValue ?? 0
          found.append((folder, name, size))
        }
      }
    } catch {
      #log(.error, "the spool root could not be measured", in: "kwiftlog.shipper") { "error" => error }
    }
    return found.sorted { $0.1 < $1.1 }
  }

  private func spoolSize() -> (bytes: Int, segments: Int) {
    let segments = allSegments()
    return (segments.reduce(0) { $0 + $1.bytes }, segments.count)
  }

  /// Deletes the oldest finished segments until the root fits its limit,
  /// noting each in a loss record.
  private func enforceSpoolLimit() {
    var segments = allSegments()
    var total = segments.reduce(0) { $0 + $1.bytes }
    guard total > configuration.spoolLimit else { return }
    while total > configuration.spoolLimit, !segments.isEmpty {
      let oldest = segments.removeFirst()
      let reader = LogSpoolReader(directory: oldest.folder)
      let names: [String]
      do { names = try reader.segments() } catch { continue }
      guard reader.isFinished(oldest.name, among: names) else { continue }
      do {
        try FileManager.default.removeItem(at: oldest.folder.appending(path: oldest.name))
      } catch {
        #log(.error, "a spool segment could not be removed", in: "kwiftlog.shipper") {
          "segment" => oldest.name
          "error" => error
        }
        continue
      }
      total -= oldest.bytes
      note(LogEvent.shipper(.warning, "a spool segment was dropped to keep the spool under its limit", [
        LogField("service", oldest.folder.lastPathComponent), LogField("segment", oldest.name), LogField("bytes", oldest.bytes),
      ]), kind: .loss)
    }
  }

  /// A stable 64-bit identity for a name (FNV-1a), so a report shipped
  /// twice is stored once.
  static func stableIdentity(_ name: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in name.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01B3
    }
    return max(1, hash)
  }
}

extension LogEvent {
  /// An event the shipper writes about itself.
  static func shipper(_ level: LogLevel, _ message: String, _ fields: [LogField]) -> LogEvent {
    LogEvent(
      timestamp: Date(), level: level, subsystem: "kwiftlog.shipper", message: message, fields: fields,
      context: LogContext(fileID: "KwiftLogShipping/LogSpoolShipper.swift", filePath: #filePath, line: #line, function: #function))
  }
}
