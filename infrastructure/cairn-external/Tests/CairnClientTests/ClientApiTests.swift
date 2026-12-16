import CairnCompression
import Foundation
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@testable import CairnAPIExternalFramework
@testable import CairnExternalFramework

@Test func immutableRedirectKeepsAuthenticationWithinTheServer() throws {
  let url = try #require(URL(string: "https://example.test/api/vcs/repos/repo/file?path=a"))
  var request = URLRequest(url: url)
  request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
  func redirect(_ location: String) throws -> URLRequest? {
    let response = try #require(HTTPURLResponse(
      url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": location]))
    return try URLSessionTransport.redirect(request, response: response)
  }
  let destination = try redirect("/api/vcs/blobs/id")
  let follow = try #require(destination)
  #expect(follow.url?.path == "/api/vcs/blobs/id")
  #expect(follow.value(forHTTPHeaderField: "Authorization") == request.value(forHTTPHeaderField: "Authorization"))
  for other in ["//elsewhere.test/blob", "http://example.test/blob", "https://example.test:8443/blob"] {
    #expect(throws: ClientError.self) { try redirect(other) }
  }
}

/// Answers `ClientApi` requests without a server: each `Step` is one
/// round-trip, and every request is recorded for pinning.
private actor FakeTransport: ClientTransport {
  enum Step {
    case respond(status: Int, body: Data, headers: [String: String] = [:])
    case fail(URLError)
  }

  private var steps: [Step]
  private(set) var requests: [URLRequest] = []

  init(_ steps: [Step]) {
    self.steps = steps
  }

  static func response(url: URL, status: Int, headers: [String: String] = [:]) throws -> HTTPURLResponse {
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: headers)
    else {
      throw ClientError("could not build a test response")
    }
    return response
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    // Recovery probes run beside the request sequence being pinned. They
    // neither consume a canned API answer nor count as one: whether and
    // when a probe wins a race is the recovery tests' subject, not every
    // retry test's.
    if request.url?.path.hasSuffix("/api/health") == true {
      return (Data(), try Self.response(url: request.url ?? URL(filePath: "/"), status: 500))
    }
    requests.append(request)
    guard !steps.isEmpty else {
      throw ClientError("a test request had no canned answer")
    }
    switch steps.removeFirst() {
    case .respond(let status, let body, let headers):
      return (body, try Self.response(url: request.url ?? URL(filePath: "/"), status: status, headers: headers))
    case .fail(let error):
      throw error
    }
  }
}

private func testApi<Transport: ClientTransport>(
  _ transport: Transport, server: String = "http://one",
  transientRetry: TransientRetry = TransientRetry(firstPause: .zero, window: .zero)
) throws -> ClientApi {
  try ClientApi(
    config: ClientConfig(server: server, token: "tok"), transport: transport,
    transientRetry: transientRetry)
}

/// Retries at once and for long enough that only the canned answers end them.
private let quickRetry = TransientRetry(firstPause: .milliseconds(1), window: .seconds(60))

/// A transport whose API is down until its first health probe is released.
/// It counts the probes so concurrent recovery can be pinned as coalesced.
private actor RecoveryTransport: ClientTransport {
  private var servingAPI = false
  private var healthOpen = false
  private var healthWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var apiRequests = 0
  private(set) var healthRequests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.path.hasSuffix("/api/health") {
      healthRequests += 1
      await waitForHealthGate()
      servingAPI = true
      return (
        Data(#"{"ok":true}"#.utf8),
        try FakeTransport.response(url: url, status: 200)
      )
    }
    apiRequests += 1
    guard servingAPI else { throw URLError(.cannotConnectToHost) }
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }

  func openHealth() {
    healthOpen = true
    let waiters = healthWaiters
    healthWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private func waitForHealthGate() async {
    if healthOpen { return }
    await withCheckedContinuation { continuation in
      if healthOpen {
        continuation.resume()
      } else {
        healthWaiters.append(continuation)
      }
    }
  }
}

/// Every probe reaches a healthy server, recording what was asked.
private actor HealthProbeTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let url = request.url ?? URL(filePath: "/")
    return (
      Data(#"{"ok":true}"#.utf8),
      try FakeTransport.response(url: url, status: 200)
    )
  }
}

/// The first member's health route is down while the second answers healthy.
/// API requests are recorded separately so the probe's effect on server
/// selection is visible in the next request's first destination.
private actor ProbeSelectsHealthyMemberTransport: ClientTransport {
  private(set) var apiRequestURLs: [String] = []

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.path.hasSuffix("/api/health") {
      if url.host() == "down" { throw URLError(.cannotConnectToHost) }
      return (
        Data(#"{"ok":true}"#.utf8),
        try FakeTransport.response(url: url, status: 200)
      )
    }
    apiRequestURLs.append(url.absoluteString)
    if url.host() == "down" { throw URLError(.cannotConnectToHost) }
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }
}

/// `/health` stays in flight while the API itself answers. Its eventual
/// negative probe answer is stale and must not erase that positive evidence.
private actor StaleProbeTransport: ClientTransport {
  private var healthOpen = false
  private var healthWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var healthRequests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.path.hasSuffix("/api/health") {
      healthRequests += 1
      await waitForHealthGate()
      return (Data(), try FakeTransport.response(url: url, status: 500))
    }
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }

  func openHealth() {
    healthOpen = true
    let waiters = healthWaiters
    healthWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private func waitForHealthGate() async {
    if healthOpen { return }
    await withCheckedContinuation { continuation in
      if healthOpen {
        continuation.resume()
      } else {
        healthWaiters.append(continuation)
      }
    }
  }
}

/// One load-shed refusal with a healthy `/health`: the server's explicit
/// Retry-After budget must not be shortened by recovery evidence.
private actor RetryAfterTransport: ClientTransport {
  private let clock = ContinuousClock()
  private(set) var apiTimes: [ContinuousClock.Instant] = []
  private(set) var healthRequests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.path.hasSuffix("/api/health") {
      healthRequests += 1
      return (
        Data(#"{"ok":true}"#.utf8),
        try FakeTransport.response(url: url, status: 200)
      )
    }
    apiTimes.append(clock.now)
    if apiTimes.count == 1 {
      return (Data(), try FakeTransport.response(url: url, status: 503, headers: ["Retry-After": "1"]))
    }
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }
}

/// The first group member is down while the second's answer is still in
/// flight. The member failure must not become group offline evidence before
/// failover has had its answer.
private actor FailoverInFlightTransport: ClientTransport {
  private var secondOpen = false
  private var secondWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var secondStarted = false

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.host() == "down" {
      throw URLError(.cannotConnectToHost)
    }
    secondStarted = true
    await waitForSecond()
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }

  func openSecond() {
    secondOpen = true
    let waiters = secondWaiters
    secondWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private func waitForSecond() async {
    if secondOpen { return }
    await withCheckedContinuation { continuation in
      if secondOpen {
        continuation.resume()
      } else {
        secondWaiters.append(continuation)
      }
    }
  }
}

/// The API fails once and then recovers while `/health` keeps answering
/// 500: the sequence a sticky health verdict must never be able to hide.
private actor FalseNegativeHealthTransport: ClientTransport {
  private(set) var apiRequests = 0
  private(set) var healthRequests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    if url.path.hasSuffix("/api/health") {
      healthRequests += 1
      return (Data(), try FakeTransport.response(url: url, status: 500))
    }
    apiRequests += 1
    if apiRequests == 1 { throw URLError(.cannotConnectToHost) }
    return (Data("{}".utf8), try FakeTransport.response(url: url, status: 200))
  }
}

/// Counts recovery-probe invocations so a test can wait until a waiter has
/// truly registered rather than racing the monitor's first probe.
private actor ProbeCounter {
  private(set) var calls = 0

  @discardableResult
  func note() -> Int {
    calls += 1
    return calls
  }
}

/// Holds one probe in flight until the test has crossed the state boundary
/// the probe is meant not to survive.
private actor ProbeGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var entered = false

  func wait() async {
    entered = true
    if isOpen { return }
    await withCheckedContinuation { continuation in
      if isOpen {
        continuation.resume()
      } else {
        waiters.append(continuation)
      }
    }
  }

  func open() {
    isOpen = true
    let waiting = waiters
    waiters.removeAll()
    for waiter in waiting {
      waiter.resume()
    }
  }
}

private func jsonBody(_ request: URLRequest) throws -> JSONValue {
  try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
}

// MARK: - request shapes

@Test func testRepositoryStatisticsQueriesAndFiltersStoredCounts() async throws {
  let transport = FakeTransport([
    .respond(status: 200, body: Data("{\"status\":\"ready\",\"sequence\":10,\"path\":\"some folder\",\"rulesVersion\":1,\"languages\":[{\"language\":\"swift\",\"files\":2,\"bytes\":20,\"code\":7,\"comments\":3,\"blank\":2},{\"language\":\"c\",\"files\":1,\"bytes\":5,\"code\":1,\"comments\":0,\"blank\":0}],\"excluded\":[{\"origin\":\"vendor\",\"language\":\"swift\",\"files\":1,\"bytes\":30,\"code\":10,\"comments\":2,\"blank\":1}]}".utf8)),
    .respond(status: 202, body: Data("{\"status\":\"indexing\"}".utf8)),
  ])
  let api = try testApi(transport)
  let spec = try #require(Cli.find("stats"))
  guard case .run(let args) = try Cli.parse(spec, ["repo", "some folder", "--at", "10", "--lang", "swift", "--no-blank", "--no-comments"]) else {
    Issue.record("unexpected help")
    return
  }
  let query = try RepositoryStatistics(arguments: args)
  let result = try query.project(await query.execute(using: api))
  let rows = try #require(result["languages"]?.array)
  #expect(rows.count == 1)
  #expect(rows.first?["lines"]?.integer == 7)
  #expect(rows.first?["language"]?.string == "swift")
  #expect(result["excluded"]?.array?.first?["lines"]?.integer == 10)
  #expect(result["excluded"]?.array?.first?["origin"]?.string == "vendor")
  #expect(try query.project(await query.execute(using: api))["status"]?.string == "indexing")
  let requests = await transport.requests
  #expect(requests.count == 2)
  #expect(requests.first?.url?.absoluteString == "http://one/api/vcs/repos/repo/stats?path=some%20folder&at=10")
}

@Test func testRequestStatisticsUseRevisionAndKeepSignedDeltas() async throws {
  let transport = FakeTransport([
    .respond(status: 200, body: Data("{\"status\":\"ready\",\"sequence\":10,\"path\":\"Sources\",\"rulesVersion\":1,\"languages\":[{\"language\":\"swift\",\"files\":-1,\"bytes\":-9,\"code\":-4,\"comments\":1,\"blank\":1}],\"excluded\":[]}".utf8))
  ])
  let api = try testApi(transport)
  let spec = try #require(Cli.find("stats"))
  guard case .run(let args) = try Cli.parse(spec, ["repo", "Sources", "--request", "7", "--revision", "2"]) else {
    Issue.record("unexpected help")
    return
  }
  let query = try RepositoryStatistics(arguments: args)
  let result = try query.project(await query.execute(using: api))
  #expect(result["languages"]?.array?.first?["lines"]?.integer == -2)
  #expect(await transport.requests.first?.url?.absoluteString == "http://one/api/vcs/repos/repo/changesets/7/stats?path=Sources&revision=2")
}

@Test func testStatisticsRejectConflictingRevisionOptions() throws {
  let spec = try #require(Cli.find("stats"))
  for words in [["repo", "--revision", "1"], ["repo", "--request", "4", "--at", "3"], ["repo", "--request", "0"]] {
    guard case .run(let arguments) = try Cli.parse(spec, words) else {
      Issue.record("unexpected help for \(words)")
      continue
    }
    #expect(throws: UsageError.self) { try RepositoryStatistics(arguments: arguments) }
  }
}

@Test func testRepositoryRefusalCommandsSendAtomicPatternRequests() async throws {
  let transport = FakeTransport([
    .respond(status: 200, body: Data("{\"items\":[]}".utf8)),
    .respond(status: 200, body: Data("{\"items\":[\"*.docc\"]}".utf8)),
    .respond(status: 200, body: Data("{\"items\":[]}".utf8)),
  ])
  let api = try testApi(transport)
  let spec = try #require(Cli.find("refusals"))
  for words in [["sample repo"], ["sample repo", "add", "*.docc"], ["sample repo", "remove", "*.docc"]] {
    guard case .run(let arguments) = try Cli.parse(spec, words) else {
      Issue.record("unexpected help for \(words)")
      continue
    }
    _ = try await RepositoryRefusals(arguments: arguments).execute(using: api)
  }
  let requests = await transport.requests
  #expect(requests.count == 3)
  #expect(requests.map(\.httpMethod) == ["GET", "POST", "POST"])
  #expect(requests.map { $0.url?.absoluteString } == [
    "http://one/api/vcs/repos/sample%20repo/refusals",
    "http://one/api/vcs/repos/sample%20repo/refusals/add",
    "http://one/api/vcs/repos/sample%20repo/refusals/remove",
  ])
  #expect(try jsonBody(requests[1]) == .object(["pattern": .string("*.docc")]))
  #expect(try jsonBody(requests[2]) == .object(["pattern": .string("*.docc")]))
}

@Test func testRepositoryRefusalsRejectIncompleteOrUnknownOperations() throws {
  let spec = try #require(Cli.find("refusals"))
  for words in [["repo", "add"], ["repo", "remove"], ["repo", "replace", "*.docc"], ["repo", "add", ""]] {
    guard case .run(let arguments) = try Cli.parse(spec, words) else {
      Issue.record("unexpected help for \(words)")
      continue
    }
    #expect(throws: UsageError.self) { try RepositoryRefusals(arguments: arguments) }
  }
  #expect(throws: UsageError.self) { try Cli.parse(spec, ["repo", "add", "a", "extra"]) }
}

@Test func testRepositoryRefusalsRejectMalformedServerLists() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{\"items\":[1]}".utf8))])
  let api = try testApi(transport)
  await #expect(throws: ClientError.self) {
    try await RepositoryRefusals.list(repository: "repo").execute(using: api)
  }
}

@Test func testRepositoryRefusalPermissionFailureIsReported() async throws {
  let transport = FakeTransport([.respond(status: 403, body: Data("{\"error\":\"forbidden\"}".utf8))])
  let api = try testApi(transport)
  await #expect(throws: (any Error).self) {
    try await RepositoryRefusals.add(repository: "repo", pattern: "*.docc").execute(using: api)
  }
  #expect(await transport.requests.count == 1)
}

@Test func testGetSendsBearerAndVcsPath() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{}".utf8))])
  let api = try testApi(transport)
  _ = try await api.get("/repos/mono/tree?path=&at=4")
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "GET")
  #expect(request.url?.absoluteString == "http://one/api/vcs/repos/mono/tree?path=&at=4")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
}

@Test func testGetApiLeavesTheRootAlone() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{}".utf8))])
  let api = try testApi(transport)
  _ = try await api.getApi("/cluster/status")
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "http://one/api/cluster/status")
}

@Test func testPostWritesJsonBody() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{}".utf8))])
  let api = try testApi(transport)
  _ = try await api.post("/merge", body: json(["base": .number(1)]))
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "POST")
  #expect(request.url?.absoluteString == "http://one/api/vcs/merge")
  #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
  #expect(try jsonBody(request) == .object(["base": .number(1)]))
}

@Test func testPostBytesSendsLzfseContentType() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{}".utf8))])
  let api = try testApi(transport)
  _ = try await api.postBytes("/whatever", Data([1, 2, 3]))
  let request = try #require(await transport.requests.first)
  #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-lzfse")
  #expect(request.httpBody == Data([1, 2, 3]))
}

@Test func testDeleteApiUsesDeleteMethod() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("{}".utf8))])
  let api = try testApi(transport)
  _ = try await api.deleteApi("/cluster/members/7")
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "DELETE")
  #expect(request.url?.absoluteString == "http://one/api/cluster/members/7")
}

// MARK: - failover

@Test func testFailoverToNextServerAndSticks() async throws {
  let transport = FakeTransport([
    .fail(URLError(.cannotConnectToHost)),
    .respond(status: 200, body: Data("{}".utf8)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://down, http://up")
  _ = try await api.get("/repos")
  _ = try await api.get("/repos")
  let requests = await transport.requests
  #expect(requests.count == 3)
  #expect(requests[0].url?.absoluteString == "http://down/api/vcs/repos")
  // The server that answered is tried first next time.
  #expect(requests[1].url?.absoluteString == "http://up/api/vcs/repos")
  #expect(requests[2].url?.absoluteString == "http://up/api/vcs/repos")
}

@Test func testUnavailableMovesToNextServer() async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data()),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b")
  _ = try await api.get("/repos")
  let requests = await transport.requests
  #expect(requests.count == 2)
  #expect(requests[1].url?.host() == "b")
}

@Test func testOneMemberDownIsNotOfflineEvidenceWhileFailoverRuns() async throws {
  let transport = FailoverInFlightTransport()
  let api = try testApi(transport, server: "http://down,http://up")
  let answer = Task {
    _ = try await api.get("/repos")
  }
  let clock = ContinuousClock()
  let started = clock.now
  while await transport.secondStarted == false {
    guard started.duration(to: clock.now) < .seconds(2) else {
      Issue.record("failover never reached the second server")
      return
    }
    try await Task.sleep(for: .milliseconds(1))
  }
  // The first member is down, but the group may still answer through the
  // second. Health evidence is only offline once failover itself has failed.
  #expect(await api.serverHealth() != .offline)
  await transport.openSecond()
  try await answer.value
}

@Test func testAReadFailsOverABadGateway() async throws {
  let transport = FakeTransport([
    .respond(status: 502, body: Data()),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b")
  _ = try await api.get("/repos")
  #expect(await transport.requests.last?.url?.host() == "b")
}

@Test func testEveryServerDownFailsWithLastError() async throws {
  let transport = FakeTransport([
    .fail(URLError(.cannotConnectToHost)),
    .fail(URLError(.timedOut)),
  ])
  let api = try testApi(transport, server: "http://a,http://b")
  await #expect(throws: URLError.self) {
    _ = try await api.get("/repos")
  }
}

// MARK: - transient failures

@Test func testReadRetriesATimeoutOnTheOnlyServer() async throws {
  let transport = FakeTransport([
    .fail(URLError(.timedOut)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  _ = try await api.get("/repos")
  #expect(await transport.requests.count == 2)
}

@Test func testBlobsPackRetriesABadGateway() async throws {
  var raw = Data()
  var head = UInt64(4).littleEndian
  raw.append(Data(bytes: &head, count: 8))
  raw.append(Data("blob".utf8))
  let transport = FakeTransport([
    .respond(status: 502, body: Data()),
    .respond(status: 504, body: Data()),
    .respond(status: 200, body: try Lzfse.compress(raw)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  let blobs = try #require(try await api.blobsPack(["aa"]))
  #expect(blobs == [Data("blob".utf8)])
  #expect(await transport.requests.count == 3)
}

@Test func testBlobsPackReportsAStreamCutShort() async throws {
  var raw = Data()
  var head = UInt64(4).littleEndian
  raw.append(Data(bytes: &head, count: 8))
  raw.append(Data("blob".utf8))
  let whole = try Lzfse.compress(raw)
  let transport = FakeTransport([
    .respond(status: 200, body: whole.dropLast(4)),
    .respond(status: 200, body: whole),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: BlobPackCutShort.self) {
    _ = try await api.blobsPack(["aa"])
  }
  #expect(await transport.requests.count == 1)
}

@Test func testWriteIsNotRepeatedAfterATimeout() async throws {
  let transport = FakeTransport([
    .fail(URLError(.timedOut)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: URLError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  #expect(await transport.requests.count == 1)
}

@Test func testWriteRetriesARefusedConnection() async throws {
  // A refused connection means not a byte reached the server — the write
  // never arrived — so a restarting server does not fail a push outright.
  let transport = FakeTransport([
    .fail(URLError(.cannotConnectToHost)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  _ = try await api.post("/merge", body: json(["base": .number(1)]))
  #expect(await transport.requests.count == 2)
}

@Test func testWriteIsNotRepeatedAfterALostConnection() async throws {
  // A lost connection may mean the write landed before the drop.
  let transport = FakeTransport([
    .fail(URLError(.networkConnectionLost)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: URLError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  #expect(await transport.requests.count == 1)
}

@Test func testWriteDoesNotFailOverAfterATimeout() async throws {
  // A write that timed out may have landed on the first server: asking
  // the next one would apply it twice.
  let transport = FakeTransport([
    .fail(URLError(.timedOut)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: quickRetry)
  await #expect(throws: URLError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  let requests = await transport.requests
  #expect(requests.count == 1)
  #expect(requests.first?.url?.host() == "a")
}

@Test func testWriteDoesNotFailOverABadGateway() async throws {
  // A gateway answer does not prove whether the write reached the server
  // behind it, so only a read may try the next server after one.
  let transport = FakeTransport([
    .respond(status: 502, body: Data()),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: quickRetry)
  await #expect(throws: ClientError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  #expect(await transport.requests.count == 1)
}

@Test func testWriteFailsOverWhenRefused() async throws {
  let transport = FakeTransport([
    .fail(URLError(.cannotConnectToHost)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: quickRetry)
  _ = try await api.post("/merge", body: json(["base": .number(1)]))
  let requests = await transport.requests
  #expect(requests.count == 2)
  #expect(requests[1].url?.host() == "b")
}

@Test func testWriteRetriesTheLoadSheddersPreRoutingRefusal() async throws {
  // `MemoryBudgetBusy` is raised before the request reaches its route:
  // retrying it cannot apply the write twice.
  let transport = FakeTransport([
    .respond(status: 503, body: Data(), headers: ["Retry-After": "0"]),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  _ = try await api.post("/merge", body: json(["base": .number(1)]))
  #expect(await transport.requests.count == 2)
}

@Test func testSharedRecoveryProbeShortensLockstepBackoff() async throws {
  // Thirty-two operations fail into backoff together after one outage.
  // Once `/health` answers, all wake through the one shared probe loop; none
  // waits for its own backoff expiry or runs a private recovery poller.
  let transport = RecoveryTransport()
  let api = try testApi(
    transport,
    transientRetry: TransientRetry(firstPause: .seconds(5), window: .seconds(60)))
  let clock = ContinuousClock()
  let started = clock.now
  try await withThrowingTaskGroup(of: Void.self) { group in
    for _ in 0..<32 {
      group.addTask {
        _ = try await api.get("/repos/tessera")
      }
    }
    group.addTask {
      let clock = ContinuousClock()
      let started = clock.now
      while await transport.healthRequests == 0 {
        guard started.duration(to: clock.now) < .seconds(2) else {
          throw ClientError("recovery was never probed")
        }
        try await Task.sleep(for: .milliseconds(5))
      }
      await transport.openHealth()
    }
    try await group.waitForAll()
  }
  #expect(started.duration(to: clock.now) < .seconds(2))
  #expect(await transport.apiRequests > 32)
  #expect(await transport.healthRequests < 3)
}

@Test func testServerHealthNeverGatesTheNextRequest() async throws {
  // `/health` remains false-negative while the API itself recovers. The
  // request's own retry is what proves recovery; there is no remembered
  // verdict that could keep refusing operations after this process observes
  // them succeeding.
  let transport = FalseNegativeHealthTransport()
  let api = try testApi(
    transport,
    transientRetry: TransientRetry(firstPause: .milliseconds(20), window: .seconds(5)))
  _ = try await api.get("/repos/tessera")
  #expect(await transport.apiRequests >= 2)
  #expect(await api.serverHealth() == .online)
  _ = try await api.get("/repos/tessera")
  #expect(await transport.apiRequests >= 3)
}

@Test func testExplicitServerHealthUsesLightweightPublicRoute() async throws {
  let transport = HealthProbeTransport()
  let retry = TransientRetry(firstPause: .zero, window: .zero, probeTimeout: .milliseconds(123))
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: retry)
  #expect(await api.checkServerHealth())
  let requests = await transport.requests
  #expect(requests.count == 1)
  #expect(requests.first?.url?.path() == "/api/health")
  #expect(requests.first?.httpMethod == "GET")
  #expect(requests.first?.timeoutInterval == retry.probeTimeoutInterval)
  #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
  #expect(await api.serverHealth() == .online)
}

@Test func testHealthyProbePrefersTheAnsweringMember() async throws {
  let transport = ProbeSelectsHealthyMemberTransport()
  let api = try testApi(transport, server: "http://down,http://up")
  #expect(await api.checkServerHealth())
  _ = try await api.get("/repos")
  // The probe already proved the first member down and the second healthy:
  // the retried API request must not pay another refused connection (or, on
  // a blackholed member, another full request timeout) before failover.
  #expect(await transport.apiRequestURLs == ["http://up/api/vcs/repos"])
}

@Test func testStaleNegativeProbeCannotOverwritePositiveRequestEvidence() async throws {
  let transport = StaleProbeTransport()
  let api = try testApi(transport)
  async let probe = api.checkServerHealth()
  let clock = ContinuousClock()
  let started = clock.now
  while await transport.healthRequests == 0 {
    guard started.duration(to: clock.now) < .seconds(2) else {
      Issue.record("the health probe never started")
      return
    }
    try await Task.sleep(for: .milliseconds(1))
  }
  _ = try await api.get("/repos/tessera")
  await transport.openHealth()
  let probeAnswer = await probe
  #expect(probeAnswer == false)
  #expect(await api.serverHealth() == .online)
}

@Test func testLoadShedBackoffIsNotShortenedByAHealthyProbe() async throws {
  let transport = RetryAfterTransport()
  let clock = ContinuousClock()
  let started = clock.now
  let api = try testApi(
    transport,
    transientRetry: TransientRetry(firstPause: .milliseconds(1), window: .seconds(5)))
  _ = try await api.get("/repos/tessera")
  #expect(await transport.apiTimes.count == 2)
  #expect(started.duration(to: clock.now) >= .milliseconds(900))
  // A healthy health route must not erase explicit server backpressure.
  #expect(await transport.healthRequests == 0)
  // The load shedder's answer is itself proof that the server is online.
  #expect(await api.serverHealth() == .online)
}

@Test func testWriteIsNotRepeatedAfterAPlainUnavailableAnswer() async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data()),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: ClientError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  #expect(await transport.requests.count == 1)
}

@Test func testWriteDoesNotFailOverAfterAPlainUnavailableAnswer() async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data()),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: quickRetry)
  await #expect(throws: ClientError.self) {
    _ = try await api.post("/merge", body: json(["base": .number(1)]))
  }
  let requests = await transport.requests
  #expect(requests.count == 1)
  #expect(requests.first?.url?.host() == "a")
}

@Test func testWriteFailsOverAfterTheLoadSheddersRefusal() async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data(), headers: ["Retry-After": "0"]),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, server: "http://a,http://b", transientRetry: quickRetry)
  _ = try await api.post("/merge", body: json(["base": .number(1)]))
  let requests = await transport.requests
  #expect(requests.count == 2)
  #expect(requests[1].url?.host() == "b")
}

@Test func testMissingBlobsAskAgainAfterATimeout() async throws {
  // `/blobs/missing` only asks: the POST body carries what a GET cannot,
  // and a transient failure is retried like a read's.
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-upload-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("file.txt")
  try Data("payload".utf8).write(to: file)
  let transport = FakeTransport([
    .fail(URLError(.timedOut)),
    .respond(status: 200, body: Data(#"{"missing":["one"]}"#.utf8)),
    .respond(status: 200, body: Data(#"{"ids":["one"]}"#.utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  #expect(try await api.uploadMissing([(blobId: "one", path: file)]) == 1)
  #expect(await transport.requests.count == 3)
}

@Test(arguments: ["120", "99999999999999999999999999999"])
func testReadHonorsRetryAfterBeyondItsWindow(seconds: String) async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data(), headers: ["Retry-After": seconds]),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: ClientError.self) {
    _ = try await api.get("/repos")
  }
  #expect(await transport.requests.count == 1)
}

@Test(arguments: ["0", "later", "-1"])
func testReadUsesBackoffWhenRetryAfterAllowsIt(value: String) async throws {
  let transport = FakeTransport([
    .respond(status: 503, body: Data(), headers: ["Retry-After": value]),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  _ = try await api.get("/repos")
  #expect(await transport.requests.count == 2)
}

@Test func testReadDoesNotRetryAServerError() async throws {
  let transport = FakeTransport([
    .respond(status: 500, body: Data("oops".utf8)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: ClientError.self) {
    _ = try await api.get("/repos")
  }
  #expect(await transport.requests.count == 1)
}

@Test func testReadFailsAtOnceWhenTheMachineIsOffline() async throws {
  let transport = FakeTransport([
    .fail(URLError(.notConnectedToInternet)),
    .respond(status: 200, body: Data("{}".utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  await #expect(throws: URLError.self) {
    _ = try await api.get("/repos")
  }
  #expect(await transport.requests.count == 1)
}

@Test func testReadGivesUpOnceTheRetryWindowCloses() async throws {
  let transport = FakeTransport(Array(repeating: .fail(URLError(.timedOut)), count: 1000))
  let api = try testApi(
    transport,
    transientRetry: TransientRetry(firstPause: .milliseconds(5), window: .milliseconds(50)))
  await #expect(throws: URLError.self) {
    _ = try await api.get("/repos")
  }
  let tries = await transport.requests.count
  #expect(tries > 1 && tries < 1000)
}

// MARK: - error mapping

@Test func testErrorMapsServerMessageAndStatus() async throws {
  let body = Data(#"{"error":{"status":404,"message":"folder `docs` not found"}}"#.utf8)
  let transport = FakeTransport([.respond(status: 404, body: body)])
  let api = try testApi(transport)
  do {
    _ = try await api.get("/repos/mono/tree?path=docs&at=1")
    Issue.record("the request should have failed")
  } catch let error as ClientError {
    #expect(
      error.description == "folder `docs` not found (404 Not Found)")
  }
}

@Test func testErrorFallsBackToRequestFailed() async throws {
  // A body that is not the `{"error":{"message":…}}` shape still fails.
  let transport = FakeTransport([.respond(status: 500, body: Data("oops".utf8))])
  let api = try testApi(transport)
  do {
    _ = try await api.get("/repos")
    Issue.record("the request should have failed")
  } catch let error as ClientError {
    #expect(error.description == "request failed (500 Internal Server Error)")
  }
}

// MARK: - blobs

@Test func testBlobReadsBlobPath() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data([9, 9]))])
  let api = try testApi(transport)
  let bytes = try await api.blob("ab12")
  #expect(bytes == Data([9, 9]))
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "http://one/api/vcs/blobs/ab12")
}

@Test func testBlobsPackDecodesFramesInOrder() async throws {
  var raw = Data()
  for blob in [Data("first".utf8), Data("second".utf8)] {
    var head = UInt64(blob.count).littleEndian
    raw.append(Data(bytes: &head, count: 8))
    raw.append(blob)
  }
  let packed = try Lzfse.compress(raw)
  let transport = FakeTransport([.respond(status: 200, body: packed)])
  let api = try testApi(transport)
  let blobs = try #require(try await api.blobsPack(["aa", "bb"]))
  #expect(blobs == [Data("first".utf8), Data("second".utf8)])
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "http://one/api/vcs/blobs/pack")
  #expect(try jsonBody(request) == .object(["ids": .array([.string("aa"), .string("bb")])]))
}

@Test func testBlobsPackMissingRouteReturnsNil() async throws {
  let transport = FakeTransport([.respond(status: 404, body: Data("{}".utf8))])
  let api = try testApi(transport)
  #expect(try await api.blobsPack(["aa"]) == nil)
}

@Test func testBlobsPackShortFrameFails() async throws {
  let raw = Data([4, 0, 0, 0, 0, 0, 0, 0, 65])
  let transport = FakeTransport([.respond(status: 200, body: try Lzfse.compress(raw))])
  let api = try testApi(transport)
  do {
    _ = try await api.blobsPack(["aa"])
    Issue.record("the pack should have failed")
  } catch let error as ClientError {
    #expect(error.description == "a pack frame is cut short")
  }
}

@Test func testBlobsPackTrailingGarbageFails() async throws {
  var raw = Data()
  var head = UInt64(1).littleEndian
  raw.append(Data(bytes: &head, count: 8))
  raw.append(65)
  raw.append(0)  // half a second frame header: never silently ignored
  let transport = FakeTransport([.respond(status: 200, body: try Lzfse.compress(raw))])
  let api = try testApi(transport)
  do {
    _ = try await api.blobsPack(["aa"])
    Issue.record("trailing pack garbage should have failed")
  } catch let error as ClientError {
    #expect(error.description == "a pack frame is cut short")
  }
}

@Test func testBlobsPackFrameCountMismatchFails() async throws {
  var raw = Data()
  var head = UInt64(1).littleEndian
  raw.append(Data(bytes: &head, count: 8))
  raw.append(65)
  let transport = FakeTransport([.respond(status: 200, body: try Lzfse.compress(raw))])
  let api = try testApi(transport)
  do {
    _ = try await api.blobsPack(["aa", "bb"])
    Issue.record("a short pack answer should have failed")
  } catch let error as ClientError {
    #expect(error.description == "the pack came back with 1 blobs, asked for 2")
  }
}

@Test func testBlobsPackOversizedLengthPrefixFails() async throws {
  var raw = Data()
  var head = UInt64.max.littleEndian
  raw.append(Data(bytes: &head, count: 8))
  raw.append(65)
  let transport = FakeTransport([.respond(status: 200, body: try Lzfse.compress(raw))])
  let api = try testApi(transport)
  do {
    _ = try await api.blobsPack(["aa"])
    Issue.record("an oversized frame should have failed")
  } catch let error as ClientError {
    #expect(error.description == "a pack frame is cut short")
  }
}

@Test func testBlobsPackGarbageCompressionFails() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data("not lzfse".utf8))])
  let api = try testApi(transport)
  do {
    _ = try await api.blobsPack(["aa"])
    Issue.record("garbage compression should have failed")
  } catch {
    #expect(String(describing: error).contains("LZFSE") || String(describing: error).contains("frame"))
  }
}

@Test func testUploadReturnsBlobId() async throws {
  let transport = FakeTransport([.respond(status: 200, body: Data(#"{"id":"beef"}"#.utf8))])
  let api = try testApi(transport)
  #expect(try await api.upload(Data("data".utf8)) == "beef")
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "http://one/api/vcs/blobs")
}

@Test func testMainReadsRepoMain() async throws {
  let transport = FakeTransport([
    .respond(status: 200, body: Data(#"{"repo":{"main":42}}"#.utf8))
  ])
  let api = try testApi(transport)
  #expect(try await api.main(repo: "mono") == 42)
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "http://one/api/vcs/repos/mono")
}

@Test func testUploadMissingSendsOnlyMissing() async throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-upload-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let first = root.appendingPathComponent("first.txt")
  let second = root.appendingPathComponent("second.txt")
  try Data("first".utf8).write(to: first)
  try Data("second".utf8).write(to: second)
  let transport = FakeTransport([
    // `/blobs/missing`: only "two" is missing.
    .respond(status: 200, body: Data(#"{"missing":["two"]}"#.utf8)),
    // `/blobs/chunk`: echo the ids it was given.
    .respond(status: 200, body: Data(#"{"ids":["two"]}"#.utf8)),
  ])
  let api = try testApi(transport)
  let sent = try await api.uploadMissing([
    (blobId: "one", path: first), (blobId: "two", path: second),
  ])
  #expect(sent == 1)
  let requests = await transport.requests
  #expect(requests.count == 2)
  #expect(requests[0].url?.absoluteString == "http://one/api/vcs/blobs/missing")
  #expect(try jsonBody(requests[0]) == .object(["ids": .array([.string("one"), .string("two")])]))
  #expect(requests[1].url?.absoluteString == "http://one/api/vcs/blobs/chunk")
  // The chunk body decompresses to one len-framed blob: "second".
  let chunk = try Lzfse.decompress(try #require(requests[1].httpBody), upTo: Int.max)
  #expect(chunk.count == 8 + 6)
  #expect(chunk.suffix(6) == Data("second".utf8))
  try FileManager.default.removeItem(at: root)
}

@Test func testUploadMissingRetriesAConnectionDrop() async throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-upload-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("file.txt")
  try Data("payload".utf8).write(to: file)
  let transport = FakeTransport([
    .respond(status: 200, body: Data(#"{"missing":["one"]}"#.utf8)),
    .fail(URLError(.networkConnectionLost)),
    .respond(status: 200, body: Data(#"{"ids":["one"]}"#.utf8)),
  ])
  let api = try testApi(transport)
  #expect(try await api.uploadMissing([(blobId: "one", path: file)]) == 1)
  #expect(await transport.requests.count == 3)
}

@Test func testBlobUploadRetriesATimeoutLikeARead() async throws {
  // A blob is named by its contents, so repeating its upload can never
  // apply the write twice: a transient failure is retried on the read
  // schedule instead of failing the push it belongs to.
  let transport = FakeTransport([
    .fail(URLError(.timedOut)),
    .respond(status: 200, body: Data(#"{"id":"beef"}"#.utf8)),
  ])
  let api = try testApi(transport, transientRetry: quickRetry)
  #expect(try await api.upload(Data("data".utf8)) == "beef")
  #expect(await transport.requests.count == 2)
}

@Test func testChunkUploadRidesOutATransientStorm() async throws {
  // Every blob in a chunk is named by its contents and the answer is
  // verified id by id, so the chunk is as repeatable as a read. The send's
  // own transient schedule then rides out a restart's worth of dropped
  // connections; the three outer attempts alone would exhaust long before
  // the sixth failure here.
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-upload-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("file.txt")
  try Data("payload".utf8).write(to: file)
  var steps: [FakeTransport.Step] = [
    .respond(status: 200, body: Data(#"{"missing":["one"]}"#.utf8))
  ]
  for _ in 0..<5 {
    steps.append(.fail(URLError(.networkConnectionLost)))
  }
  steps.append(.respond(status: 200, body: Data(#"{"ids":["one"]}"#.utf8)))
  let transport = FakeTransport(steps)
  let api = try testApi(transport, transientRetry: quickRetry)
  #expect(try await api.uploadMissing([(blobId: "one", path: file)]) == 1)
  #expect(await transport.requests.count == 7)
}

@Test func testWaitForRecoveryAnswersWhetherPositiveEvidenceEndedTheWait() async throws {
  let monitor = ServerHealthMonitor()
  // Nothing recovers: the wait runs its pause and answers false, so the
  // caller retries on its plain backoff schedule without any spread.
  let group = await monitor.currentServerGroup()
  #expect(try await monitor.waitForRecovery(for: .milliseconds(20)) {
    (false, group)
  } == false)
  // Positive evidence ends the wait early and answers true, so the caller
  // knows its retry is part of the recovery wave and spreads it.
  await monitor.noteRequestGroupUnreachable(serverGroup: group)
  async let recovered = monitor.waitForRecovery(for: .seconds(30)) {
    (false, group)
  }
  try await Task.sleep(for: .milliseconds(50))
  await monitor.noteRequestAnswered(serverGroup: group)
  #expect(try await recovered == true)
}

@Test func testServerGroupChangeWakesOldEvidenceWaitersWithoutRecovery() async throws {
  let monitor = ServerHealthMonitor()
  let probes = ProbeCounter()
  let group = await monitor.currentServerGroup()
  await monitor.noteRequestGroupUnreachable(serverGroup: group)
  async let waiting = monitor.waitForRecovery(for: .seconds(30)) {
    await probes.note()
    return (false, group)
  }
  let clock = ContinuousClock()
  let started = clock.now
  while await probes.calls == 0 {
    guard started.duration(to: clock.now) < .seconds(2) else {
      Issue.record("the recovery waiter never started probing")
      return
    }
    try await Task.sleep(for: .milliseconds(1))
  }
  await monitor.noteServerGroupChanged(to: group + 1)
  // The waiter retries at once on the new group, but the answer is not
  // positive recovery evidence and must not be spread as part of a wave.
  #expect(try await waiting == false)
}

@Test func testServerGroupChangeForgetsOldEvidence() async {
  let monitor = ServerHealthMonitor()
  let group = await monitor.currentServerGroup()
  await monitor.noteRequestGroupUnreachable(serverGroup: group)
  await monitor.noteServerGroupChanged(to: group + 1)
  #expect(await monitor.state == .unknown)
}

@Test func testAnOutOfOrderOlderServerGroupBoundaryDoesNotRegressEvidence() async {
  let monitor = ServerHealthMonitor()
  let group = await monitor.currentServerGroup()
  await monitor.noteServerGroupChanged(to: group + 2)
  await monitor.noteServerGroupChanged(to: group + 1)
  await monitor.noteRequestAnswered(serverGroup: group + 2)
  #expect(await monitor.state == .online)
}

@Test func testServerGroupChangeDiscardsInFlightPositiveProbeFromOldGroup() async throws {
  let monitor = ServerHealthMonitor()
  let gate = ProbeGate()
  let probeGroup = await monitor.currentServerGroup()
  async let healthy = monitor.check {
    await gate.wait()
    return (true, probeGroup)
  }
  let clock = ContinuousClock()
  let started = clock.now
  while await gate.entered == false {
    guard started.duration(to: clock.now) < .seconds(2) else {
      Issue.record("the health check never started probing")
      return
    }
    try await Task.sleep(for: .milliseconds(1))
  }
  let oldGroup = await monitor.currentServerGroup()
  await monitor.noteServerGroupChanged(to: oldGroup + 1)
  await gate.open()
  // The probe did answer healthy, but on the group the client just left.
  // Positive evidence may race a failure on one group; it may not cross a
  // server-group boundary and wake the new group's waiters as a recovery.
  #expect(await healthy == true)
  #expect(await monitor.state == .unknown)
}

@Test func testPositiveProbeFromAnotherGroupDoesNotStopRecoveryProbing() async throws {
  let monitor = ServerHealthMonitor()
  let probes = ProbeCounter()
  let group = await monitor.currentServerGroup()
  async let recovered = monitor.waitForRecovery(for: .seconds(30)) {
    let call = await probes.note()
    // The first answer is positive evidence, but not for this group. It
    // neither recovers the waiter nor ends the probe loop; the next current
    // positive answer does both.
    return (true, call == 1 ? group + 1 : group)
  }
  #expect(try await recovered == true)
  #expect(await probes.calls > 1)
}

@Test func testUploadMissingRejectsAnInterleavedChunkEcho() async throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-upload-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("file.txt")
  try Data("payload".utf8).write(to: file)
  let transport = FakeTransport([
    .respond(status: 200, body: Data(#"{"missing":["one"]}"#.utf8)),
    // A duplicated/replayed answer for another chunk must not be accepted as
    // this chunk's acknowledgement.
    .respond(status: 200, body: Data(#"{"ids":["two"]}"#.utf8)),
  ])
  let api = try testApi(transport)
  do {
    _ = try await api.uploadMissing([(blobId: "one", path: file)])
    Issue.record("a mismatched chunk echo should have failed")
  } catch let error as ClientError {
    #expect(error.description.contains("changed while uploading"))
  }
}

// MARK: - init failures

@Test func testNotSignedInWithoutToken() async throws {
  #expect(throws: ClientError.self) {
    _ = try ClientApi(config: ClientConfig(server: "http://one", token: ""))
  }
  do {
    _ = try ClientApi(config: ClientConfig(server: "http://one", token: ""))
    Issue.record("init should have failed")
  } catch let error as ClientError {
    #expect(
      error.description
        == "not signed in: run `cairn login <server> <token>` or set CAIRN_TOKEN")
  }
}

@Test func testNoServerConfigured() async throws {
  // No server is never filled in with a default: the client refuses.
  #expect(throws: ClientError.self) {
    _ = try ClientApi(config: ClientConfig(server: " , ", token: "t"))
  }
}

// MARK: - helpers

@Test func testPercentEncode() {
  #expect(percentEncode("a/b c") == "a/b%20c")
  #expect(percentEncode("plain/path") == "plain/path")
  #expect(percentEncode("a?b&c") == "a%3Fb%26c")
  // UTF-8 bytes are escaped per byte — Rust `s.bytes()`.
  #expect(percentEncode("é") == "%C3%A9")
  #expect(percentEncode("") == "")
}

@Test func testScopeFollowsThePrefix() {
  let view = View(repo: "mono", prefix: "infrastructure/cairn")
  #expect(view.scope(of: "") == .only("infrastructure"))
  #expect(view.scope(of: "infrastructure") == .only("cairn"))
  #expect(view.scope(of: "infrastructure/cairn") == .all)
  #expect(view.scope(of: "infrastructure/cairn/docs") == .all)
  #expect(view.scope(of: "apps") == .nothing)
  #expect(view.scope(of: "infrastructure/cairnish") == .nothing)
  #expect(view.covers("infrastructure"))
  #expect(view.covers("infrastructure/cairn/x"))
  #expect(!view.covers("apps/x"))
  #expect(View(repo: "mono", prefix: "").scope(of: "anything") == .all)
}

/// A file read whose answer names its blob is checked against it: an answer
/// cut short throws instead of coming back as a shorter file, so `cairn cat`
/// writes nothing and exits non-zero.
@Test func aFileAnswerCutShortIsAnError() async throws {
  let whole = Data("the whole file\n".utf8)
  let id = blobId(of: whole)
  let transport = FakeTransport([
    .respond(status: 200, body: whole.prefix(4), headers: ["x-cairn-blob": id]),
    .respond(status: 200, body: Data(), headers: ["x-cairn-blob": id]),
    .respond(status: 200, body: whole, headers: ["x-cairn-blob": id]),
  ])
  let api = try testApi(transport)
  await #expect(throws: ClientError.self) { _ = try await api.bytes("/repos/repo/file?path=a.txt") }
  await #expect(throws: ClientError.self) { _ = try await api.bytes("/repos/repo/file?path=a.txt") }
  #expect(try await api.bytes("/repos/repo/file?path=a.txt") == whole)
}
