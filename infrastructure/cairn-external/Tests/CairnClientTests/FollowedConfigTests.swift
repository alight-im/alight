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

/// A fresh home holding `config.json` with this server and token.
private func home(server: String, token: String) throws -> URL {
  let home = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-followed-\(UUID().uuidString)", isDirectory: true)
  try ClientConfig(server: server, token: token).save(homeDirectory: home)
  return home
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
