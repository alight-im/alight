import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import KwiftLog

/// Sends a process's log entries to an HTTP log service in batches:
/// `POST <endpoint>` with a bearer token and `{"events": ["entry", …]}`,
/// each entry formatted by ``TextLogBackend``.
///
/// Entries are sent every ``flushInterval`` or once ``batchSize`` wait. A
/// batch the service does not take is kept and sent again with the next,
/// up to ``bufferLimit`` entries; past that the oldest go. The shipper
/// cannot report its own trouble through KwiftLog (the report would wait
/// behind the entries that are not going out), so outages and drops go to
/// standard error, once per outage.
public actor HTTPLogShipper {
  enum Item: Sendable {
    case entry(String)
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
  private let items: AsyncStream<Item>
  private let queue: AsyncStream<Item>.Continuation
  private var pending: [String] = []
  private var dropped = 0
  /// Why the last batch was not taken, while sending keeps failing.
  private var failing: String?

  public init(destination: Destination, session: URLSession = .shared) {
    self.destination = destination
    self.session = session
    (items, queue) = AsyncStream.makeStream(of: Item.self, bufferingPolicy: .unbounded)
  }

  /// The backend whose events this shipper sends. Writing to it never
  /// blocks: the formatted entry joins an unbounded queue.
  public nonisolated var backend: HTTPLogBackend { HTTPLogBackend(queue: queue) }

  /// Sends entries until cancelled, then sends what is left once.
  public func run() async {
    let queue = queue
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        while !Task.isCancelled {
          do { try await Task.sleep(for: Self.flushInterval) } catch { break }
          queue.yield(.flush)
        }
        queue.finish()
      }
      for await item in items {
        switch item {
        case .entry(let entry):
          pending.append(entry)
          if pending.count >= Self.batchSize { await send() }
        case .flush:
          await send()
        }
      }
    }
    await send()
  }

  /// Sends every pending entry; keeps them when the service refuses.
  private func send() async {
    guard !pending.isEmpty else { return }
    let batch = pending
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
        keep(reason: "\(destination.endpoint.absoluteString) answered \(status)")
        return
      }
      pending.removeFirst(batch.count)
      if let failing {
        TextLogBackend.writeStandardError("log shipper: \(destination.endpoint.absoluteString) takes entries again after: \(failing)")
        self.failing = nil
      }
      if dropped > 0 {
        TextLogBackend.writeStandardError("log shipper: \(dropped) entries were dropped while it was unreachable")
        dropped = 0
      }
    } catch {
      keep(reason: "\(destination.endpoint.absoluteString): \(error)")
    }
  }

  /// Leaves the entries pending, past the limit dropping the oldest.
  private func keep(reason: String) {
    if failing == nil {
      TextLogBackend.writeStandardError("log shipper: entries are held: \(reason)")
    }
    failing = reason
    guard pending.count > Self.bufferLimit else { return }
    let excess = pending.count - Self.bufferLimit
    pending.removeFirst(excess)
    dropped += excess
  }
}

/// The KwiftLog backend of an ``HTTPLogShipper``.
public struct HTTPLogBackend: LogBackend {
  private let queue: AsyncStream<HTTPLogShipper.Item>.Continuation
  private let text = TextLogBackend { _ in }

  init(queue: AsyncStream<HTTPLogShipper.Item>.Continuation) {
    self.queue = queue
  }

  public func write(_ event: LogEvent) {
    queue.yield(.entry(text.format(event)))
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
