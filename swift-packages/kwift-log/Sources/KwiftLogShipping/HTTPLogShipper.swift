import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import KwiftLog

/// Sends a process's log entries to an HTTP service using the ACS
/// `{"events":["entry",…]}` wire format and bearer authentication.
///
/// Each shipper starts at most one 32 KiB POST every two seconds, even
/// when continuously full. It keeps up to 2 MiB of waiting UTF-8 text and
/// one encoded batch. Entries longer than 4 KiB are shortened for upload.
/// Overflow evicts the oldest waiting entries. Standard error retains the
/// original events and receives outage and loss reports without recursion.
///
/// Transport failures, 408, 425, 429 and server errors back off across
/// batches. A batch gets at most three attempts. Other rejections retire
/// that batch immediately and pause delivery for five minutes.
public actor HTTPLogShipper {
  static let flushInterval: Duration = .seconds(2)
  static let bodyLimit = 32 << 10
  private static let payloadLimit = bodyLimit - #"{"events":[]}"#.utf8.count
  static let batchSize = 200
  static let attemptLimit = 3

  /// Where and as whom entries are sent.
  public struct Destination: Sendable {
    /// The URL entries are posted to.
    public var endpoint: URL
    /// A bearer token the service accepts.
    public var token: String

    /// Uses an endpoint directly, without following redirects.
    public init(endpoint: URL, token: String) {
      self.endpoint = endpoint
      self.token = token
    }
  }

  /// The service to which this instance sends entries.
  public nonisolated let destination: Destination
  private let post: @Sendable (URLRequest) async throws -> Reply
  // An entry consisting entirely of control characters must fit even
  // when every scalar becomes six bytes of JSON escape sequences.
  nonisolated let entries = BoundedLogEntries(
    limit: 10_000 - batchSize, entryLimit: min(4 << 10, (payloadLimit - 3) / 6))
  private var running = false
  private var inFlight = false
  private var nextAttempt: ContinuousClock.Instant?
  private var backoff: Duration = .seconds(5)
  private var pending: Batch?
  private var discarded = 0
  private var reportedDrops = 0
  private var failing: String?

  private struct Batch {
    let body: Data
    let count: Int
    var attempts = 0
  }

  struct Reply: Sendable {
    let status: Int
    var retryAfter: Duration?
  }

  /// The endpoint and token are coupled. Never repeat the upload at
  /// another URL, even for a redirect that preserves the HTTP method.
  private final class DirectPost: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  /// Owns the connection pool until the shipper is released. The delegate
  /// applies even on platforms that do not consult per-task delegates.
  final class DeliverySession: Sendable {
    let session: URLSession

    init(template: URLSession?) {
      let config = template?.configuration ?? .ephemeral
      config.urlCache = nil
      config.httpCookieStorage = nil
      config.urlCredentialStorage = nil
      config.httpAdditionalHeaders = nil
      config.httpMaximumConnectionsPerHost = 1
      config.timeoutIntervalForRequest = 10
      config.timeoutIntervalForResource = 15
      session = URLSession(configuration: config, delegate: DirectPost(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }
  }

  /// Creates a shipper with its own connection pool and delegate queue.
  /// An optional session supplies a configuration template only. Uploads
  /// never use its connections, credentials, cookies or cache.
  public init(destination: Destination, session: URLSession? = nil) {
    self.destination = destination
    let delivery = DeliverySession(template: session)
    self.post = { request in
      let (_, response) = try await delivery.session.data(for: request)
      guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      let header = response.value(forHTTPHeaderField: "Retry-After")
      return Reply(status: response.statusCode, retryAfter: header.flatMap { Self.retryDelay($0) })
    }
  }

  init(destination: Destination, post: @escaping @Sendable (URLRequest) async throws -> Reply) {
    self.destination = destination
    self.post = post
  }

  static func retryDelay(_ value: String, now: Date = Date()) -> Duration? {
    let field = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if let seconds = Int(field), seconds >= 0 { return .seconds(seconds) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    guard let date = formatter.date(from: field) else { return nil }
    return .seconds(max(0, date.timeIntervalSince(now)))
  }

  /// A synchronous backend. Writes never initiate network requests.
  public nonisolated var backend: HTTPLogBackend {
    HTTPLogBackend(entries: entries)
  }

  /// Runs one delivery loop until cancelled. Repeated starts are ignored.
  public func run() async {
    guard !running else { return }
    running = true
    defer { entries.finish() }
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: Self.flushInterval)
      } catch is CancellationError {
        TextLogBackend.writeStandardError("log shipper: delivery timer cancelled")
        return
      } catch {
        TextLogBackend.writeStandardError("log shipper: delivery timer stopped: \(error)")
        return
      }
      await flush()
    }
  }

  /// No producer, retry or shutdown path may bypass this admission check.
  /// A slow POST reserves the slot until its result has been processed.
  func flush(at now: ContinuousClock.Instant = .now) async {
    guard !inFlight, !Task.isCancelled, (nextAttempt.map({ now >= $0 }) ?? true) else { return }
    if pending == nil {
      let lines = entries.takeFirst(limit: Self.batchSize, encodedByteLimit: Self.payloadLimit)
      guard !lines.isEmpty else { return }
      do {
        let body = try JSONEncoder().encode(["events": lines])
        guard body.count <= Self.bodyLimit else {
          discarded += lines.count
          reportFailure("encoded batch exceeded the upload bound")
          return
        }
        pending = Batch(body: body, count: lines.count)
      } catch {
        discarded += lines.count
        reportFailure("encoding a batch failed: \(error)")
        return
      }
    }
    guard var batch = pending else { return }
    batch.attempts += 1
    pending = batch
    inFlight = true
    defer { inFlight = false }
    var request = URLRequest(url: destination.endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 10
    request.setValue("Bearer \(destination.token)", forHTTPHeaderField: "authorization")
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = batch.body
    do {
      let reply = try await post(request)
      if (200..<300).contains(reply.status) {
        nextAttempt = now + Self.flushInterval
        pending = nil
        backoff = .seconds(5)
        if let failing {
          TextLogBackend.writeStandardError("log shipper: delivery resumed after \(failing)")
          self.failing = nil
        }
        let totalDrops = entries.droppedCount + discarded
        if totalDrops > reportedDrops {
          TextLogBackend.writeStandardError("log shipper: \(totalDrops - reportedDrops) entries were dropped")
          reportedDrops = totalDrops
        }
      } else {
        let transient = [408, 425, 429].contains(reply.status) || (500..<600).contains(reply.status)
        reject(batch, at: now, transient: transient, retryAfter: reply.retryAfter, reason: "HTTP \(reply.status)")
      }
    } catch is CancellationError {
      reject(batch, at: now, reason: "upload cancelled")
    } catch {
      reject(batch, at: now, reason: "upload failed: \(error)")
    }
  }

  /// Keep the exact encoded payload on transient failure. The cooldown
  /// survives batch retirement and runs from completion, even on timeout.
  private func reject(
    _ batch: Batch, at now: ContinuousClock.Instant, transient: Bool = true,
    retryAfter: Duration? = nil, reason: String
  ) {
    let ceiling = Duration.seconds(300)
    let delay = max(transient ? backoff : ceiling, min(retryAfter ?? .zero, .seconds(86_400)))
    nextAttempt = max(now, .now) + delay
    backoff = min(ceiling, delay * 2)
    if !transient || batch.attempts >= Self.attemptLimit {
      discarded += batch.count
      pending = nil
    }
    reportFailure(reason)
  }

  private func reportFailure(_ reason: String) {
    if failing == nil {
      TextLogBackend.writeStandardError("log shipper: delivery paused: \(reason)")
    }
    failing = reason
  }
}

/// The KwiftLog backend of an ``HTTPLogShipper``.
public struct HTTPLogBackend: LogBackend {
  private let entries: BoundedLogEntries
  private let text = TextLogBackend { _ in }

  init(entries: BoundedLogEntries) {
    self.entries = entries
  }

  /// Appends a formatted event to the bounded queue.
  public func write(_ event: LogEvent) {
    entries.append(text.format(event))
  }
}

extension HTTPLogShipper {
  /// Runs `body` beside delivery. Normal shutdown sends at most one
  /// eligible batch, respecting the same cooldown as the timer.
  nonisolated(nonsending) public func sending(_ body: () async throws -> Void) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.run() }
      defer { group.cancelAll() }
      try await body()
    }
    await flush()
  }

  /// Installs a shipper beside standard error if both settings are present.
  /// Run the returned instance with ``sending(_:)``.
  public static func install(endpoint: String?, token: String?) -> HTTPLogShipper? {
    guard let url = endpoint.flatMap(URL.init(string:)), let token, !token.isEmpty else { return nil }
    let shipper = HTTPLogShipper(destination: .init(endpoint: url, token: token))
    LogRuntime.configure { configuration in
      configuration.backends = [TextLogBackend(), shipper.backend]
    }
    #log(.info, "log entries are shipped", in: "kwiftlog.shipping") { "endpoint" => url }
    return shipper
  }
}
