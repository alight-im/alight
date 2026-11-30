import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import KwiftLog

/// Sends a process's log entries to an HTTP log service in batches:
/// `POST <endpoint>` with a bearer token and `{"events": ["entry", …]}`,
/// each entry formatted by ``TextLogBackend``.
///
/// Entries are sent every ``flushInterval`` or once ``batchSize`` wait, in
/// batches of at most ``batchSize``. A batch the service does not take stays
/// in the bounded buffer and is sent again with the next. Once ``bufferLimit``
/// entries are waiting or in flight the oldest waiting ones go, so an outage
/// cannot grow memory without bound. The shipper cannot report its own trouble
/// through KwiftLog (the report would wait behind the entries that are not
/// going out), so outages go to standard error once per outage and drops are
/// reported there when a batch next succeeds.
public actor HTTPLogShipper {
  enum Signal: Sendable {
    case entry
    case flush
  }

  static let flushInterval: Duration = .seconds(2)
  static let batchSize = 200
  static let bufferLimit = 10_000

  /// Where and as whom entries are sent.
  public struct Destination: Sendable {
    /// The URL entries are posted to.
    public var endpoint: URL
    /// A bearer token the service accepts.
    public var token: String

    public init(endpoint: URL, token: String) {
      self.endpoint = endpoint
      self.token = token
    }
  }

  public nonisolated let destination: Destination
  private let session: URLSession
  private let entries: BoundedLogEntries
  private let signals: AsyncStream<Signal>
  private let signalContinuation: AsyncStream<Signal>.Continuation
  private var reportedDrops = 0
  /// Why the last batch was not taken, while sending keeps failing.
  private var failing: String?

  public init(destination: Destination, session: URLSession = .shared) {
    self.destination = destination
    self.session = session
    // One in-flight batch is part of the advertised buffer bound, so the
    // waiting half reserves room for it rather than exceeding the bound
    // whenever a network attempt overlaps a burst of new entries.
    entries = BoundedLogEntries(limit: Self.bufferLimit - Self.batchSize)
    (signals, signalContinuation) = AsyncStream.makeStream(of: Signal.self, bufferingPolicy: .bufferingNewest(1))
  }

  /// The backend whose events this shipper sends. Writing to it never
  /// blocks: the formatted entry joins the bounded buffer and one coalesced
  /// signal wakes the shipping loop.
  public nonisolated var backend: HTTPLogBackend {
    HTTPLogBackend(entries: entries, signalContinuation: signalContinuation)
  }

  /// Sends entries until cancelled, then sends what is left once.
  public func run() async {
    let signalContinuation = signalContinuation
    let entries = entries
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        while !Task.isCancelled {
          do { try await Task.sleep(for: Self.flushInterval) } catch { break }
          signalContinuation.yield(.flush)
        }
        entries.finish()
        signalContinuation.finish()
      }
      for await signal in signals {
        switch signal {
        case .entry:
          await sendFullBatches()
        case .flush:
          if await send() { await sendFullBatches() }
        }
      }
    }
    await sendAll()
  }

  /// Sends the oldest waiting entries; keeps them when the service refuses.
  /// Returns whether the service took the batch.
  @discardableResult
  private func send() async -> Bool {
    let batch = entries.takeFirst(limit: Self.batchSize)
    guard !batch.isEmpty else { return true }
    var request = URLRequest(url: destination.endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 10
    request.setValue("Bearer \(destination.token)", forHTTPHeaderField: "authorization")
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    do {
      // The log service's existing wire contract is JSON.
      request.httpBody = try JSONEncoder().encode(["events": batch])
      let (_, response) = try await session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else {
        entries.requeueFront(batch)
        keep(reason: "\(destination.endpoint.absoluteString) answered \(status)")
        return false
      }
      if let failing {
        TextLogBackend.writeStandardError("log shipper: \(destination.endpoint.absoluteString) takes entries again after: \(failing)")
        self.failing = nil
      }
      let totalDrops = entries.droppedCount
      if totalDrops > reportedDrops {
        TextLogBackend.writeStandardError(
          "log shipper: \(totalDrops - reportedDrops) entries were dropped because the buffer was full"
        )
        reportedDrops = totalDrops
      }
      return true
    } catch {
      entries.requeueFront(batch)
      keep(reason: "\(destination.endpoint.absoluteString): \(error)")
      return false
    }
  }

  /// Sends batches while enough entries are waiting for a full one. Coalesced
  /// signals mean one wake can represent many writes; stopping after one
  /// batch would leave the backlog asleep until the next flush.
  private func sendFullBatches() async {
    while entries.count >= Self.batchSize {
      guard await send() else { return }
    }
  }

  /// Sends every buffered entry after the input stream finishes, stopping at
  /// the first batch the service does not take.
  private func sendAll() async {
    while entries.count > 0 {
      guard await send() else { return }
    }
  }

  /// Leaves the entries buffered for the next send.
  private func keep(reason: String) {
    if failing == nil {
      TextLogBackend.writeStandardError("log shipper: entries are held: \(reason)")
    }
    failing = reason
  }
}

/// The KwiftLog backend of an ``HTTPLogShipper``.
public struct HTTPLogBackend: LogBackend {
  private let entries: BoundedLogEntries
  private let signalContinuation: AsyncStream<HTTPLogShipper.Signal>.Continuation
  private let text = TextLogBackend { _ in }

  init(
    entries: BoundedLogEntries,
    signalContinuation: AsyncStream<HTTPLogShipper.Signal>.Continuation
  ) {
    self.entries = entries
    self.signalContinuation = signalContinuation
  }

  public func write(_ event: LogEvent) {
    if entries.append(text.format(event)) {
      signalContinuation.yield(.entry)
    }
  }
}

extension HTTPLogShipper {
  /// Runs `body` with this shipper sending beside it, and sends what is
  /// left when `body` returns or throws. `body` runs in the caller's
  /// isolation, not the shipper's.
  nonisolated(nonsending) public func sending(_ body: () async throws -> Void) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.run() }
      defer { group.cancelAll() }
      try await body()
    }
  }
}

extension HTTPLogShipper {
  /// Installs a shipper for `endpoint` beside standard error when both
  /// `endpoint` and `token` are set, and returns it to run with
  /// ``sending(_:)``; nil, leaving logging as it was, otherwise.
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
