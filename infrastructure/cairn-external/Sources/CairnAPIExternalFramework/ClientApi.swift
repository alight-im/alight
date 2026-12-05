import CairnCompression
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The server's `/api/vcs` over HTTP — Rust `api.rs`.
///
/// The server may be a group of servers (`CAIRN_SERVER=http://a,http://b`).
/// A request that finds a server down, or a group with no leader yet,
/// moves on to the next one; the one that answered is tried first next
/// time.

/// What a request round-trip looks like, so tests can answer without a
/// server.
public protocol ClientTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `URLSession` doing the real requests — Rust's
/// `reqwest::blocking::Client` with a 120-second request timeout
/// (reqwest also sets a 2-second connect timeout, which `URLSession`
/// does not expose separately).
public struct URLSessionTransport: ClientTransport {
  private let session: URLSession

  public init() {
    let configuration = URLSessionConfiguration.ephemeral
    // Main moves with every landing: an answer is never reused. Ephemeral
    // sessions still keep an in-memory cache unless told not to.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 120
    configuration.timeoutIntervalForResource = 120
    #if canImport(Darwin)
      configuration.waitsForConnectivity = false
    #endif
    session = URLSession(configuration: configuration)
  }

  public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw ClientError("the response is not HTTP")
    }
    return (data, httpResponse)
  }
}

/// The HTTP client, Rust `Api`.
public actor ClientApi {
  /// Every server's `/api`, in the order given.
  public let roots: [String]
  /// The server that answered last — Rust's `AtomicUsize`.
  private var current = 0
  private let token: String
  private let transport: any ClientTransport

  /// Rust `Api::new`.
  public init(
    config: ClientConfig,
    transport: any ClientTransport = URLSessionTransport()
  ) throws {
    guard !config.token.isEmpty else {
      throw ClientError(
        "not signed in: run `cairn login <server> <token>` or set CAIRN_TOKEN")
    }
    let roots = config.server.split(separator: ",")
      .map { piece -> String in
        var root = piece.trimmingCharacters(in: .whitespaces)
        while root.hasSuffix("/") { root.removeLast() }
        return root
      }
      .filter { !$0.isEmpty }
      .map { "\($0)/api" }
    guard !roots.isEmpty else {
      throw ClientError("no server configured")
    }
    self.roots = roots
    self.token = config.token
    self.transport = transport
  }

  /// Sends a request to the servers in turn until one answers with
  /// something other than "unavailable" — Rust `Api::send`.
  private func send(
    _ makeRequest: (String) throws -> URLRequest
  ) async throws -> (Data, HTTPURLResponse) {
    let start = current
    var lastError: Error? = nil
    for offset in 0..<roots.count {
      let index = (start + offset) % roots.count
      var request = try makeRequest(roots[index])
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      // Packs and archives come back as LZFSE, which every platform
      // decodes without a system `libzstd`.
      request.setValue(PackEncoding.lzfse.rawValue, forHTTPHeaderField: PackEncoding.acceptHeader)
      do {
        let reply = try await transport.data(for: request)
        if reply.1.statusCode == 503, offset + 1 < roots.count {
          lastError = ClientError("\(roots[index]) is unavailable")
          continue
        }
        current = index
        return reply
      } catch let error as URLError where error.code.retriesOnNextServer {
        lastError = error
        continue
      }
      // Any other failure — a bad URL, a cancelled task, a TLS error —
      // fails the request, Rust `Err(e) => return Err(e.into())`.
    }
    throw lastError ?? ClientError("no server answered")
  }

  /// Non-2xx becomes a `ClientError` carrying the server's
  /// `error.message` and the status — Rust `Api::check`.
  private static func check(
    _ reply: (Data, HTTPURLResponse)
  ) throws -> (Data, HTTPURLResponse) {
    guard (200..<300).contains(reply.1.statusCode) else {
      let body: JSONValue
      do {
        body = try JSONDecoder().decode(JSONValue.self, from: reply.0)
      } catch {
        // `resp.json().unwrap_or(Value::Null)`.
        body = .null
      }
      let message = body["error"]?["message"]?.string ?? "request failed"
      throw ClientError(
        "\(message) (\(httpStatusText(reply.1.statusCode)))", httpStatus: reply.1.statusCode)
    }
    return reply
  }

  /// `resp.json()?` — the answer body as `Value`.
  private static func decodeJSON(of reply: (Data, HTTPURLResponse)) throws -> JSONValue {
    do {
      return try JSONDecoder().decode(JSONValue.self, from: reply.0)
    } catch {
      throw ClientError(
        "the answer is not JSON", underlying: error)
    }
  }

  /// `format!("{root}{path}")` parsed into a URL.
  private func endpoint(_ root: String, _ path: String) throws -> URL {
    guard let url = URL(string: root + path) else {
      throw ClientError("bad URL \(root)\(path)")
    }
    return url
  }

  private func get(_ root: String, _ path: String) throws -> URLRequest {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "GET"
    return request
  }

  private func postJSON(_ root: String, _ path: String, body: JSONValue) throws
    -> URLRequest
  {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try body.encoded()
    return request
  }

  private func postBody(_ root: String, _ path: String, body: Data) throws
    -> URLRequest
  {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "POST"
    request.httpBody = body
    return request
  }

  // MARK: - any `/api` route

  /// Any `/api` route (not only `/api/vcs`) — Rust `Api::get_api`.
  public func getApi(_ path: String) async throws -> JSONValue {
    let reply = try await send { root in try self.get(root, path) }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::delete_api`.
  public func deleteApi(_ path: String) async throws -> JSONValue {
    let reply = try await send { root in
      var request = URLRequest(url: try self.endpoint(root, path))
      request.httpMethod = "DELETE"
      return request
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Any `/api` route (not only `/api/vcs`) — Rust `Api::post_api`.
  public func postApi(_ path: String, body: JSONValue) async throws -> JSONValue {
    let reply = try await send { root in try self.postJSON(root, path, body: body) }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  // MARK: - `/api/vcs` routes

  /// Rust `Api::get`.
  public func get(_ path: String) async throws -> JSONValue {
    let reply = try await send { root in try self.get(root, "/vcs\(path)") }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::post`.
  public func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    let reply = try await send { root in
      try self.postJSON(root, "/vcs\(path)", body: body)
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::post_bytes` — a zstd body.
  public func postBytes(_ path: String, _ bytes: Data) async throws -> JSONValue {
    let reply = try await send { root in
      var request = try self.postBody(root, "/vcs\(path)", body: bytes)
      request.setValue(PackEncoding.lzfseContentType, forHTTPHeaderField: "Content-Type")
      return request
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::bytes` — a raw body.
  public func bytes(_ path: String) async throws -> Data {
    let reply = try await send { root in try self.get(root, "/vcs\(path)") }
    return try Self.check(reply).0
  }

  /// Rust `Api::blob`.
  public func blob(_ blobId: String) async throws -> Data {
    try await bytes("/blobs/\(blobId)")
  }

  /// An LZFSE answer, unpacked. A zstd answer means the server predates
  /// LZFSE packing and has to be updated.
  static func unpack(_ packed: Data, what: String) throws -> Data {
    do {
      return try Lzfse.decompress(packed, upTo: Int.max)
    } catch .notLzfse(found: .zstd) {
      throw ClientError("the server answered the \(what) in zstd: update cairn-server to a release that packs LZFSE")
    } catch {
      throw ClientError("unpack the \(what): \(error)")
    }
  }

  /// Many blobs in one request, `len`-framed and LZFSE-compressed like
  /// the upload chunks, in the order the ids were asked for. `nil` when
  /// the server is too old to know the route — Rust `Api::blobs_pack`.
  public func blobsPack(_ blobIds: [String]) async throws -> [Data]? {
    let reply = try await send { root in
      try self.postJSON(
        root, "/vcs/blobs/pack",
        body: json(["ids": .array(blobIds.map(JSONValue.string))]))
    }
    if reply.1.statusCode == 404 {
      return nil
    }
    let raw = try Self.unpack(try Self.check(reply).0, what: "blob pack")
    var blobs: [Data] = []
    var offset = 0
    while offset < raw.count {
      guard offset + 8 <= raw.count else {
        throw ClientError("a pack frame is cut short")
      }
      var length: UInt64 = 0
      for byte in raw[offset..<(offset + 8)].reversed() {
        length = (length << 8) | UInt64(byte)
      }
      guard length <= UInt64(raw.count - offset - 8) else {
        throw ClientError("a pack frame is cut short")
      }
      blobs.append(raw[(offset + 8)..<(offset + 8 + Int(length))])
      offset += 8 + Int(length)
    }
    guard blobs.count == blobIds.count else {
      throw ClientError(
        "the pack came back with \(blobs.count) blobs, asked for \(blobIds.count)")
    }
    return blobs
  }

  /// Rust `Api::upload` — the new blob's id.
  public func upload(_ bytes: Data) async throws -> String {
    let reply = try await send { root in
      try self.postBody(root, "/vcs/blobs", body: bytes)
    }
    return try Self.decodeJSON(of: Self.check(reply))["id"]?.string ?? ""
  }

  /// Uploads whichever of `files` (id and contents, read on demand) the
  /// server does not have yet. Returns how many were sent — Rust
  /// `Api::upload_missing`.
  ///
  /// They go in compressed chunks of about `chunkByteLimit`, four at a
  /// time, each read only when its chunk is built; a chunk that fails is
  /// sent again, up to three times in all.
  ///
  /// `nonisolated`: the chunk list and the worker tasks it feeds are a
  /// purely local pipeline; only the network calls hop onto the actor.
  public nonisolated func uploadMissing(
    _ files: [(blobId: String, path: URL)]
  ) async throws -> Int {
    let chunkByteLimit: UInt64 = 16 << 20
    var missing = Set<String>()
    var offset = 0
    while offset < files.count {
      let slice = files[offset..<min(offset + 2000, files.count)]
      let answer = try await post(
        "/blobs/missing",
        body: json(["ids": .array(slice.map { .string($0.blobId) })]))
      missing.formUnion(answer["missing"]?.array?.compactMap(\.string) ?? [])
      offset += slice.count
    }
    // Each missing file once, grouped by size into chunks.
    var chunks: [[(blobId: String, path: URL)]] = []
    var chunkSize: UInt64 = 0
    for file in files where missing.remove(file.blobId) != nil {
      let length: UInt64
      do {
        length = UInt64(
          try file.path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      } catch {
        length = 0
      }
      if chunks.isEmpty
        || (chunkSize + length > chunkByteLimit && !(chunks.last?.isEmpty ?? false))
      {
        chunks.append([])
        chunkSize = 0
      }
      chunks[chunks.count - 1].append(file)
      chunkSize += length
    }
    let sent = chunks.reduce(0) { $0 + $1.count }
    let readyChunks = chunks
    let cursor = ChunkCursor(count: readyChunks.count)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<min(4, readyChunks.count) {
        group.addTask {
          while let index = await cursor.next() {
            try Task.checkCancellation()
            try await self.uploadChunk(readyChunks[index])
          }
        }
      }
      try await group.waitForAll()
    }
    return sent
  }

  /// One chunk: built, compressed, and sent until the server takes it —
  /// Rust `Api::upload_chunk`.
  private func uploadChunk(_ files: [(blobId: String, path: URL)]) async throws {
    var raw = Data()
    for file in files {
      let bytes = try Data(contentsOf: file.path)
      var head = UInt64(bytes.count).littleEndian
      raw.append(Data(bytes: &head, count: 8))
      raw.append(bytes)
    }
    let body: Data
    do {
      body = try Lzfse.compress(raw)
    } catch {
      throw ClientError("compress an upload chunk: \(error)")
    }
    var lastError: Error? = nil
    for attempt in 0..<3 {
      if attempt > 0 {
        try await Task.sleep(for: .milliseconds(500 << attempt))
      }
      let reply: (Data, HTTPURLResponse)
      do {
        reply = try Self.check(
          await send { root in
            try self.postBody(root, "/vcs/blobs/chunk", body: body)
          })
      } catch {
        lastError = error
        continue
      }
      let echoed = try Self.decodeJSON(of: reply)["ids"]?.array?.compactMap(\.string) ?? []
      for (index, file) in files.enumerated() {
        let got = index < echoed.count ? echoed[index] : ""
        guard got == file.blobId else {
          throw ClientError("\(file.path.path) changed while uploading")
        }
      }
      return
    }
    throw lastError ?? ClientError("the chunk was not sent")
  }

  /// The repository's `main` sequence — Rust `Api::main`.
  public func main(repo: String) async throws -> UInt64 {
    let answer = try await get("/repos/\(percentEncode(repo))")
    guard let sequence = answer["repo"]?["main"]?.unsignedInteger else {
      throw ClientError("repository \(repo) did not return a valid main sequence")
    }
    return sequence
  }
}

/// The next unclaimed chunk index — Rust's `AtomicUsize` worker counter.
private actor ChunkCursor {
  private var nextIndex = 0
  private let count: Int

  init(count: Int) {
    self.count = count
  }

  func next() -> Int? {
    guard nextIndex < count else { return nil }
    defer { nextIndex += 1 }
    return nextIndex
  }
}

extension URLError.Code {
  /// Rust's `e.is_connect() || e.is_timeout()`: the failure is about
  /// reaching the server, not about the request, so the next server gets
  /// a turn.
  fileprivate var retriesOnNextServer: Bool {
    switch self {
    case .timedOut, .cannotFindHost, .cannotConnectToHost,
      .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed:
      return true
    default:
      return false
    }
  }
}

/// Percent-encodes a query or path value (keeping `/`) — Rust `enc`.
public func percentEncode(_ value: String) -> String {
  var result = ""
  for byte in value.utf8 {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"),
      UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."),
      UInt8(ascii: "~"), UInt8(ascii: "/"):
      result.append(Character(UnicodeScalar(byte)))
    default:
      result += String(format: "%%%02X", byte)
    }
  }
  return result
}
