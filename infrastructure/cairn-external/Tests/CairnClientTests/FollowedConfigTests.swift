import Foundation
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@testable import CairnAPIExternalFramework
@testable import CairnExternalFramework

/// Answers every request with an empty object and records where it went.
private actor RecordingTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard
      let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      throw ClientError("could not build a test response")
    }
    return (Data("{}".utf8), response)
  }

  func last() throws -> (host: String?, authorization: String?) {
    guard let request = requests.last else { throw ClientError("no request was sent") }
    return (request.url?.host(), request.value(forHTTPHeaderField: "Authorization"))
  }
}

/// Holds the old server's answer in flight while the followed login moves to
/// another server group. The answer — success or transport failure — is then
/// released across that boundary.
private actor HeldOldServerTransport: ClientTransport {
  enum Answer: Equatable {
    case success
    case cannotFindHost
  }

  private let answer: Answer
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var oldStarted = false

  init(answer: Answer) {
    self.answer = answer
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw ClientError("a request without a URL") }
    if url.host() == "old.example" {
      oldStarted = true
      await waitUntilOpen()
      if answer == .cannotFindHost { throw URLError(.cannotFindHost) }
    }
    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (Data("{}".utf8), response)
  }

  func open() {
    isOpen = true
    let waiting = waiters
    waiters.removeAll()
    for waiter in waiting {
      waiter.resume()
    }
  }

  private func waitUntilOpen() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      if isOpen {
        continuation.resume()
      } else {
        waiters.append(continuation)
      }
    }
  }
}

/// A fresh home holding `config.json` with this server and token.
private func home(server: String, token: String, tokenExpiresAt: TimeInterval? = nil) throws -> URL {
  let home = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-followed-\(UUID().uuidString)", isDirectory: true)
  try ClientConfig(server: server, token: token, tokenExpiresAt: tokenExpiresAt)
    .save(homeDirectory: home)
  return home
}

/// Answers cli-token rotation with a fresh credential and every other
/// request with an empty object, recording the order and bearer tokens used.
private actor RefreshTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []
  let refreshStatus: Int
  let refreshPause: Duration

  init(refreshStatus: Int = 200, refreshPause: Duration = .zero) {
    self.refreshStatus = refreshStatus
    self.refreshPause = refreshPause
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard let url = request.url else { throw ClientError("a request without a URL") }
    let refresh = url.path == "/api/auth/cli-token"
    if refresh, refreshPause > .zero {
      try? await Task.sleep(for: refreshPause)
    }
    let status = refresh ? refreshStatus : 200
    let body = refresh && status == 200
      ? Data(#"{"token":"cairn_cli_renewed","expiresInDays":90}"#.utf8)
      : Data("{}".utf8)
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (body, response)
  }
}

/// A rotation answer during which another writer signs the machine in. It
/// exercises the race where refresh must notice the login and abandon its
/// replacement instead of writing the old credential transaction over it.
private actor ReplacingRefreshTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []
  let home: URL
  let refreshStatus: Int

  init(home: URL, refreshStatus: Int = 200) {
    self.home = home
    self.refreshStatus = refreshStatus
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard let url = request.url else { throw ClientError("a request without a URL") }
    let refresh = url.path == "/api/auth/cli-token"
    if refresh {
      try? ClientConfig(server: "http://cairn.example", token: "cairn_cli_login")
        .save(homeDirectory: home)
    }
    let body = refresh && refreshStatus == 200
      ? Data(#"{"token":"cairn_cli_renewed","expiresInDays":90}"#.utf8)
      : Data("{}".utf8)
    let status = refresh ? refreshStatus : 200
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (body, response)
  }
}

/// The first rotation races a login and fails; the replacement credential's
/// own rotation then succeeds. It observes both sides of the replacement
/// boundary in one process, where a stale in-memory backoff would hide the
/// second mint.
private actor ReplacingThenRecoveringRefreshTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []
  let home: URL
  private var refreshAttempts = 0

  init(home: URL) {
    self.home = home
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard let url = request.url else { throw ClientError("a request without a URL") }
    let refresh = url.path == "/api/auth/cli-token"
    if refresh {
      refreshAttempts += 1
      if refreshAttempts == 1 {
        try? ClientConfig(server: "http://cairn.example", token: "cairn_cli_login")
          .save(homeDirectory: home)
      }
    }
    let firstFailedRefresh = refresh && refreshAttempts == 1
    let body = refresh && !firstFailedRefresh
      ? Data(#"{"token":"cairn_cli_renewed","expiresInDays":90}"#.utf8)
      : Data("{}".utf8)
    let status = firstFailedRefresh ? 500 : 200
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (body, response)
  }
}

/// A rotation attempt canceled before any server answer. Cancellation is
/// caller-local evidence, never a machine-wide verdict about the credential.
private actor CancellingRefreshTransport: ClientTransport {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw ClientError("a request without a URL") }
    if url.path == "/api/auth/cli-token" {
      throw URLError(.cancelled)
    }
    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (Data("{}".utf8), response)
  }
}

/// Holds the first member of one group down while a login crosses, then lets
/// failover reach the second member. The credential failover sends is the
/// boundary being pinned.
private actor FailoverAcrossLoginTransport: ClientTransport {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var firstStarted = false
  private(set) var secondAuthorization: String?

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw ClientError("a request without a URL") }
    if url.host() == "old-a" {
      firstStarted = true
      await waitUntilOpen()
      throw URLError(.cannotConnectToHost)
    }
    if url.host() == "old-b" {
      secondAuthorization = request.value(forHTTPHeaderField: "Authorization")
    }
    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (Data("{}".utf8), response)
  }

  func open() {
    isOpen = true
    let waiting = waiters
    waiters.removeAll()
    for waiter in waiting {
      waiter.resume()
    }
  }

  private func waitUntilOpen() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      if isOpen {
        continuation.resume()
      } else {
        waiters.append(continuation)
      }
    }
  }
}

/// Crosses a followed login while one request to the server just left is
/// still in flight, then releases that request and answers what health state
/// the replacement group ended with.
private func healthAfterOldServerAnswerCrossesLogin(
  answer: HeldOldServerTransport.Answer
) async throws -> ServerHealthState {
  let home = try home(server: "http://old.example:8800", token: "first")
  defer { try? FileManager.default.removeItem(at: home) }
  let transport = HeldOldServerTransport(answer: answer)
  let api = try ClientApi(
    following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)
  let request = Task {
    _ = try? await api.getApi("/ping")
  }
  let clock = ContinuousClock()
  let started = clock.now
  while await transport.oldStarted == false {
    guard started.duration(to: clock.now) < .seconds(2) else {
      throw ClientError("the old server request never started")
    }
    try await Task.sleep(for: .milliseconds(1))
  }
  try ClientConfig(server: "https://new.example", token: "second").save(homeDirectory: home)
  _ = await api.settings()
  await transport.open()
  await request.value
  return await api.serverHealth()
}

@Suite("a client that follows config.json")
struct FollowedConfigTests {

  @Test func aLoginToAnotherServerReachesTheNextRequest() async throws {
    let home = try home(server: "http://old.example:8800", token: "first")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RecordingTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    _ = try await api.getApi("/health")
    #expect(try await transport.last().host == "old.example")

    try ClientConfig(server: "https://new.example", token: "second").save(homeDirectory: home)
    _ = try await api.getApi("/health")
    let after = try await transport.last()
    #expect(after.host == "new.example")
    #expect(after.authorization == "Bearer second")
    #expect(await api.settings().server == "https://new.example")
  }

  @Test func aLoginToAnotherServerForgetsOldHealthEvidence() async throws {
    let home = try home(server: "http://old.example:8800", token: "first")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RecordingTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    // RecordingTransport's empty object is not a healthy probe answer, so
    // the old group is offline before the login moves the client.
    _ = await api.checkServerHealth()
    try ClientConfig(server: "https://new.example", token: "second").save(homeDirectory: home)
    _ = await api.settings()
    #expect(await api.serverHealth() == .unknown)
  }

  @Test func aLateSuccessFromTheOldServerDoesNotMarkTheNewGroupOnline() async throws {
    // The successful round-trip never touched the replacement group. Without
    // a generation boundary its late answer would manufacture online evidence
    // and wake recovery waiters on a server that has not answered once.
    #expect(try await healthAfterOldServerAnswerCrossesLogin(answer: .success) == .unknown)
  }

  @Test func aLateFailureFromTheOldServerDoesNotMarkTheNewGroupOffline() async throws {
    // The same boundary applies to negative evidence: a dead server the
    // client just left must not put its replacement into backoff.
    #expect(try await healthAfterOldServerAnswerCrossesLogin(answer: .cannotFindHost) == .unknown)
  }

  @Test func failoverAcrossALoginKeepsTheAttemptedGroupsCredential() async throws {
    let home = try home(server: "http://old-a,http://old-b", token: "first")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = FailoverAcrossLoginTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)
    let request = Task {
      _ = try? await api.getApi("/ping")
    }
    let clock = ContinuousClock()
    let started = clock.now
    while await transport.firstStarted == false {
      guard started.duration(to: clock.now) < .seconds(2) else {
        Issue.record("the first server request never started")
        return
      }
      try await Task.sleep(for: .milliseconds(1))
    }
    try ClientConfig(server: "https://new.example", token: "second").save(homeDirectory: home)
    _ = await api.settings()
    await transport.open()
    await request.value
    // The replacement login's credential belongs only to the replacement
    // group, however the failover of the old attempt ends.
    #expect(await transport.secondAuthorization == "Bearer first")
  }

  @Test func anUnreadableConfigKeepsTheServerLastRead() async throws {
    let home = try home(server: "http://kept.example", token: "first")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RecordingTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    try Data("{ not json".utf8).write(to: home.appendingPathComponent("config.json"))
    _ = try await api.getApi("/health")
    #expect(try await transport.last().host == "kept.example")

    try FileManager.default.removeItem(at: home.appendingPathComponent("config.json"))
    _ = try await api.getApi("/health")
    #expect(try await transport.last().host == "kept.example")

    // Once the file is whole again it is followed.
    try ClientConfig(server: "http://fixed.example", token: "first").save(homeDirectory: home)
    _ = try await api.getApi("/health")
    #expect(try await transport.last().host == "fixed.example")
  }

  @Test func theEnvironmentStillWinsOverTheFollowedFile() async throws {
    let home = try home(server: "http://file.example", token: "first")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RecordingTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: ["CAIRN_SERVER": "http://env.example"]),
      transport: transport)

    try ClientConfig(server: "http://other.example", token: "second").save(homeDirectory: home)
    _ = try await api.getApi("/health")
    let after = try await transport.last()
    #expect(after.host == "env.example")
    #expect(after.authorization == "Bearer second")
  }

  @Test func aCliTokenNearExpiryIsRotatedSavedAndUsed() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RefreshTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    _ = try await api.getApi("/health")
    let requests = await transport.requests
    #expect(requests.map { $0.url?.path } == ["/api/auth/cli-token", "/api/health"])
    #expect(
      requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        == ["Bearer cairn_cli_original", "Bearer cairn_cli_renewed"])
    let saved = try ClientConfig.read(homeDirectory: home, environment: [:])
    #expect(saved.token == "cairn_cli_renewed")
    #expect(saved.tokenExpiresAt != nil)
  }

  @Test func aLegacyCliTokenWithoutAnExpiryIsRotatedOnce() async throws {
    let home = try home(server: "http://cairn.example", token: "cairn_cli_legacy")
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RefreshTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    _ = try await api.getApi("/health")
    _ = try await api.getApi("/health")
    let saved = try ClientConfig.read(homeDirectory: home, environment: [:])
    #expect(saved.token == "cairn_cli_renewed")
    #expect(await api.settings().token == "cairn_cli_renewed")
    let legacyRequests = await transport.requests
    #expect(
      legacyRequests.map { $0.url?.path }
        == ["/api/auth/cli-token", "/api/health", "/api/health"])
  }

  @Test func aFailedRotationDoesNotFailARequestTheCurrentTokenCanServe() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RefreshTransport(refreshStatus: 500)
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    _ = try await api.getApi("/health")
    let requests = await transport.requests
    #expect(requests.map { $0.url?.path } == ["/api/auth/cli-token", "/api/health"])
    #expect(try ClientConfig.read(homeDirectory: home, environment: [:]).token == "cairn_cli_original")
  }

  @Test func aFailedRotationBacksOffEveryClientOnTheMachine() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let failing = RefreshTransport(refreshStatus: 500)
    let first = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: failing)
    _ = try await first.getApi("/health")

    // A fresh client has none of the first client's in-memory state. This is
    // the fleet case: every agent is its own process, and only the credential
    // object's machine-wide backoff can keep them from taking turns hammering
    // the rotation route while it cannot succeed.
    let succeeding = RefreshTransport()
    let second = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: succeeding)
    _ = try await second.getApi("/health")
    let requests = await succeeding.requests
    #expect(requests.map { $0.url?.path } == ["/api/health"])
  }

  @Test func concurrentNearExpiryRotationsMintOnlyOneReplacement() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RefreshTransport(refreshPause: .milliseconds(50))
    let clients = try (0..<16).map { _ in
      try ClientApi(
        following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)
    }

    // Independent ClientApi actors stand in for independent agent processes:
    // none can use the first actor's in-memory refresh serialization, so only
    // the machine-wide rotation lock keeps the simultaneous expiry decisions
    // from minting replacement after replacement.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for client in clients {
        group.addTask {
          _ = try await client.getApi("/health")
        }
      }
      try await group.waitForAll()
    }

    #expect(
      try ClientConfig.read(homeDirectory: home, environment: [:]).token == "cairn_cli_renewed")
    let requests = await transport.requests
    #expect(requests.filter { $0.url?.path == "/api/auth/cli-token" }.count == 1)
  }

  @Test func aCancelledRotationIsNotMachineFailureEvidence() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let cancelled = CancellingRefreshTransport()
    let first = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: cancelled)
    _ = try await first.getApi("/health")

    let succeeding = RefreshTransport()
    let second = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: succeeding)
    _ = try await second.getApi("/health")
    let requests = await succeeding.requests
    #expect(requests.map { $0.url?.path } == ["/api/auth/cli-token", "/api/health"])
  }

  @Test func aLoginWhileRotationIsInFlightIsNeverOverwritten() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = ReplacingRefreshTransport(home: home)
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)

    _ = try await api.getApi("/health")
    let saved = try ClientConfig.read(homeDirectory: home, environment: [:])
    #expect(saved.token == "cairn_cli_login")
  }

  @Test func aServerOverrideNeverRotatesTheFilesCredentialAcrossServers() async throws {
    let home = try home(
      server: "http://file.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = RefreshTransport()
    let api = try ClientApi(
      following: FollowedConfig(
        homeDirectory: home, environment: ["CAIRN_SERVER": "http://override.example"]),
      transport: transport)
    _ = try await api.getApi("/health")
    let requests = await transport.requests
    #expect(requests.map { $0.url?.path } == ["/api/health"])
    let saved = try ClientConfig.read(homeDirectory: home, environment: [:])
    #expect(saved.token == "cairn_cli_original")
  }

  @Test func anImpossiblyFarRotationBackoffIsNotAStickyVerdict() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appendingPathComponent("config.json")
    var object = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    object["tokenRefreshNotBefore"] = Date().timeIntervalSince1970 + 365.0 * 24 * 60 * 60
    try JSONSerialization.data(withJSONObject: object).write(to: file)

    let transport = RefreshTransport()
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)
    _ = try await api.getApi("/health")
    let requests = await transport.requests
    #expect(requests.map { $0.url?.path } == ["/api/auth/cli-token", "/api/health"])
  }

  @Test func aFailedRotationOfAReplacedCredentialDoesNotBackOffTheLogin() async throws {
    let home = try home(
      server: "http://cairn.example", token: "cairn_cli_original",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = ReplacingThenRecoveringRefreshTransport(home: home)
    let api = try ClientApi(
      following: FollowedConfig(homeDirectory: home, environment: [:]), transport: transport)
    _ = try await api.getApi("/health")

    // The failed rotation belonged to the replaced credential. The login that
    // landed during it is a different credential state, so the next request
    // in this same process rotates it instead of inheriting that failure;
    // the machine-wide write must not have attached it either.
    _ = try await api.getApi("/health")
    let requests = await transport.requests
    #expect(
      requests.map { $0.url?.path } == [
        "/api/auth/cli-token", "/api/health",
        "/api/auth/cli-token", "/api/health",
      ])
  }

  @Test func externallyManagedAndEnvironmentTokensAreNotRotatedIntoTheFile() async throws {
    let alightHome = try home(server: "http://cairn.example", token: "alk_externally_managed")
    defer { try? FileManager.default.removeItem(at: alightHome) }
    let alightTransport = RefreshTransport()
    let alightApi = try ClientApi(
      following: FollowedConfig(homeDirectory: alightHome, environment: [:]), transport: alightTransport)
    _ = try await alightApi.getApi("/health")
    let alightRequests = await alightTransport.requests
    #expect(alightRequests.map { $0.url?.path } == ["/api/health"])

    let environmentHome = try home(server: "http://cairn.example", token: "cairn_cli_file")
    defer { try? FileManager.default.removeItem(at: environmentHome) }
    let environmentTransport = RefreshTransport()
    let environmentApi = try ClientApi(
      following: FollowedConfig(
        homeDirectory: environmentHome, environment: ["CAIRN_TOKEN": "cairn_cli_environment"]),
      transport: environmentTransport)
    _ = try await environmentApi.getApi("/health")
    let environmentRequests = await environmentTransport.requests
    #expect(environmentRequests.map { $0.url?.path } == ["/api/health"])
    #expect(try ClientConfig.read(homeDirectory: environmentHome, environment: [:]).token == "cairn_cli_file")
  }
}

@Suite("what the command line does with a running daemon")
struct DaemonVerdictTests {
  private let config = ClientConfig(server: "https://cairn.example/", token: "tok")

  /// A ping from a daemon that matches `config`, changed by `changes`.
  private func ping(_ changes: [String: JSONValue] = [:]) -> JSONValue {
    var fields: [String: JSONValue] = [
      "ok": .bool(true),
      "token": .string(Control.fingerprint("tok")),
      "server": .string("https://cairn.example"),
      "protocol": .number(Double(Control.`protocol`)),
      "stopping": .bool(false),
      "binary": .string("/apps/cairnd"),
      "binaryModified": .number(1_000),
    ]
    fields.merge(changes) { _, changed in changed }
    return .object(fields)
  }

  /// An updated `cairnd` waits for a restoring daemon to finish before the
  /// command line replaces it: the replacement would only restart the restore.
  @Test func anUpdatedBinaryWaitsForARestoringDaemon() {
    let restoring = Control.verdict(
      ping: ping(["restoring": .bool(true)]), config: config, sibling: ("/apps/cairnd", 2_000))
    guard case .keepButWarn = restoring else {
      Issue.record("expected the restoring daemon to be kept, got \(restoring)")
      return
    }
    guard case .replace = Control.verdict(
      ping: ping(["restoring": .bool(false)]), config: config, sibling: ("/apps/cairnd", 2_000))
    else {
      Issue.record("expected the finished daemon to be replaced")
      return
    }
  }

  @Test func aMatchingDaemonIsKept() {
    #expect(
      Control.verdict(ping: ping(), config: config, sibling: ("/apps/cairnd", 1_000)) == .keep)
  }

  @Test func aDaemonWhoseBinaryWasUpdatedIsReplaced() {
    guard case .replace = Control.verdict(ping: ping(), config: config, sibling: ("/apps/cairnd", 2_000))
    else {
      Issue.record("a daemon running an older build of its own cairnd was kept")
      return
    }
  }

  @Test func anotherInstallsDaemonIsNotReplacedForItsAge() {
    #expect(
      Control.verdict(ping: ping(), config: config, sibling: ("/elsewhere/cairnd", 2_000)) == .keep)
  }

  @Test func aDaemonThatPredatesFollowingTheConfigIsReplaced() {
    // The daemon of an older protocol neither follows config.json nor reports its server.
    let old = ping(["protocol": .number(13), "server": .null])
    guard case .replace = Control.verdict(ping: old, config: config, sibling: nil) else {
      Issue.record("a daemon of an older protocol was kept")
      return
    }
  }

  @Test func theMachineDaemonOfAnotherInstallIsNeverReplacedByThisOne() {
    // A development cairn (scratch build) meets the installed app's daemon
    // of another protocol on the machine's home: it fails instead of
    // putting its own scratch cairnd in charge of every workspace.
    let installed = ping(["protocol": .number(13), "binary": .string("/apps/Cairn.app/Contents/MacOS/cairnd")])
    guard case .refuse = Control.verdict(
      ping: installed, config: config, sibling: ("/scratch/build/cairnd", 2_000), machineHome: true)
    else {
      Issue.record("a cairn from another install replaced the machine's daemon")
      return
    }
    // The installed cairn beside it still replaces it, and a separate home
    // (CAIRN_HOME) is that build's own to manage.
    guard case .replace = Control.verdict(
      ping: installed, config: config, sibling: ("/apps/Cairn.app/Contents/MacOS/cairnd", 2_000), machineHome: true),
      case .replace = Control.verdict(
        ping: installed, config: config, sibling: ("/scratch/build/cairnd", 2_000), machineHome: false),
      // And the installed cairn takes the machine back from a stray
      // development daemon.
      case .replace = Control.verdict(
        ping: ping(["protocol": .number(13), "binary": .string("/scratch/build/cairnd")]),
        config: config, sibling: ("/apps/Cairn.app/Contents/MacOS/cairnd", 2_000), machineHome: true)
    else {
      Issue.record("the installed cairn, or a separate home, could not replace an old daemon")
      return
    }
  }

  @Test func theMachineDaemonNeverInheritsAServerOverride() {
    let command = ["CAIRN_SERVER": "http://127.0.0.1:8800", "CAIRN_TOKEN": "dev", "PATH": "/bin"]
    let machine = Control.daemonEnvironment(command)
    #expect(machine["CAIRN_SERVER"] == nil && machine["CAIRN_TOKEN"] == nil)
    #expect(machine["PATH"] == "/bin")
    // The configured server is what such a daemon then uses.
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-machine-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try? Data(#"{"server": "https://cairn.example", "token": "tok"}"#.utf8)
      .write(to: home.appendingPathComponent("config.json"))
    let followed = ClientConfig.load(homeDirectory: home, environment: machine)
    #expect(followed.server == "https://cairn.example")
    // Spelling the machine's home out in CAIRN_HOME does not make it separate.
    var spelled = command
    spelled["HOME"] = home.deletingLastPathComponent().path
    spelled["CAIRN_HOME"] = home.deletingLastPathComponent().appendingPathComponent(".cairn").path
    #expect(Control.daemonEnvironment(spelled)["CAIRN_SERVER"] == nil)
    // A separate home is that setup's own: its overrides stay.
    let separate = Control.daemonEnvironment(
      command.merging(["CAIRN_HOME": home.path, "HOME": home.path]) { a, _ in a })
    #expect(separate["CAIRN_SERVER"] == "http://127.0.0.1:8800")
  }

  @Test func theInstalledCairnTakesTheMachineBackFromADevelopmentDaemon() {
    // Same protocol and token: only where it runs from differs.
    let development = ping(["binary": .string("/scratch/build/cairnd")])
    guard case .replace = Control.verdict(
      ping: development, config: config, sibling: ("/apps/Cairn.app/Contents/MacOS/cairnd", 1_000),
      machineHome: true)
    else {
      Issue.record("the installed cairn kept a development daemon on the machine's home")
      return
    }
    // On a separate home it is left alone.
    #expect(
      Control.verdict(
        ping: development, config: config, sibling: ("/apps/Cairn.app/Contents/MacOS/cairnd", 1_000),
        machineHome: false) == .keep)
  }

  @Test func aDevelopmentCairnCannotRestartTheInstalledDaemon() {
    let installed = ping(["binary": .string("/apps/Cairn.app/Contents/MacOS/cairnd")])
    #expect(
      Control.restartRefusal(
        ping: installed, sibling: ("/scratch/build/cairnd", 1_000), machineHome: true) != nil)
    #expect(
      Control.restartRefusal(
        ping: installed, sibling: ("/apps/Cairn.app/Contents/MacOS/cairnd", 1_000),
        machineHome: true) == nil)
    #expect(
      Control.restartRefusal(
        ping: installed, sibling: ("/scratch/build/cairnd", 1_000), machineHome: false) == nil)
  }

  @Test func aDaemonSignedInWithAnotherTokenIsReplaced() {
    guard case .replace = Control.verdict(
      ping: ping(["token": .string(Control.fingerprint("other"))]), config: config, sibling: nil)
    else {
      Issue.record("a daemon with another token was kept")
      return
    }
  }

  @Test func aDaemonOnAnotherServerIsKeptWithAWarning() {
    guard case .keepButWarn = Control.verdict(
      ping: ping(["server": .string("http://127.0.0.1:8800")]), config: config, sibling: nil)
    else {
      Issue.record("a daemon talking to another server went unremarked")
      return
    }
  }
}

/// Answers a blob request with Cloudflare's 530 the first time, then with
/// the blob; any other request with an empty object.
private actor FlakyBlobTransport: ClientTransport {
  let blob: Data
  private(set) var blobRequests = 0

  init(blob: Data) { self.blob = blob }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw ClientError("a request without a URL") }
    let isBlob = url.path.contains("/vcs/blobs/")
    if isBlob { blobRequests += 1 }
    let status = isBlob && blobRequests == 1 ? 530 : 200
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a test response") }
    return (isBlob && status == 200 ? blob : Data("{}".utf8), response)
  }
}

@Suite("the machine's client in long-lived processes")
struct MachineApiTests {
  /// The FSKit and File Provider extensions build their client this way:
  /// a login after the volume mounted must reach its next download.
  @Test func aLoginAfterTheMountReachesTheNextDownload() async throws {
    let home = try home(server: "http://127.0.0.1:8800", token: "first")
    defer { removeHome(home) }
    let transport = RecordingTransport()
    let api = try Control.machineApi(
      homeDirectory: home, environment: ["CAIRN_HOME": home.path], transport: transport)

    _ = try await api.getApi("/health")
    #expect(try await transport.last().host == "127.0.0.1")

    try ClientConfig(server: "https://cairn.example", token: "second").save(homeDirectory: home)
    _ = try await api.getApi("/health")
    let after = try await transport.last()
    #expect(after.host == "cairn.example")
    #expect(after.authorization == "Bearer second")
  }

  /// A download that fails (an origin answering 530) is not kept: the next
  /// read downloads again and serves the right bytes, and nothing partial
  /// is left in the cache.
  @Test func aFailedDownloadDoesNotStick() async throws {
    let home = try home(server: "http://cairn.example", token: "token")
    let blobs = home.appendingPathComponent("blobs", isDirectory: true)
    defer { removeHome(home) }
    let payload = Data("the file's contents".utf8)
    let id = blobId(of: payload)
    let transport = FlakyBlobTransport(blob: payload)
    let api = try Control.machineApi(
      homeDirectory: home, environment: ["CAIRN_HOME": home.path], transport: transport)
    let cache = BlobCache(directory: blobs)

    await #expect(throws: (any Error).self) {
      _ = try await cache.openForReading(api: api, id: id)
    }
    #expect(!FileManager.default.fileExists(atPath: cache.path(of: id).path(percentEncoded: false)))

    let opened = try await cache.openForReading(api: api, id: id)
    defer { opened.close() }
    var buffer = [UInt8](repeating: 0, count: payload.count)
    let read = try buffer.withUnsafeMutableBytes { try opened.read(into: $0, at: 0) }
    #expect(read == payload.count)
    #expect(Data(buffer) == payload)
    #expect(await transport.blobRequests == 2)
  }
}

/// Removes a test home; a failure to remove it is recorded, not ignored.
private func removeHome(_ home: URL) {
  do {
    try FileManager.default.removeItem(at: home)
  } catch {
    Issue.record("could not remove \(home.path): \(error)")
  }
}
