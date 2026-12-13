import Foundation
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

import CairnAPIExternalFramework
import CairnExternalFramework

/// A constant-time `/me` plus a controllable credential mint. The account is
/// read from the bearer token so adoption can be tested across equal and
/// different accounts without a server.
private actor TokenLoginTransport: ClientTransport {
  private(set) var mintRequests = 0
  let mintStatus: Int
  let mintPause: Duration

  init(mintStatus: Int = 200, mintPause: Duration = .zero) {
    self.mintStatus = mintStatus
    self.mintPause = mintPause
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw ClientError("a request without a URL") }
    let bearer = request.value(forHTTPHeaderField: "Authorization")?
      .replacingOccurrences(of: "Bearer ", with: "") ?? ""
    let mint = url.path == "/api/auth/cli-token"
    if mint {
      mintRequests += 1
      if mintPause > .zero {
        try? await Task.sleep(for: mintPause)
      }
    }
    let body: Data
    if mint {
      body = Data(#"{"token":"cairn_cli_minted","expiresInDays":90}"#.utf8)
    } else {
      let username = bearer.contains("other") ? "other" : "user"
      body = Data(#"{"username":"\#(username)"}"#.utf8)
    }
    let status = mint ? mintStatus : 200
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a login test response") }
    return (body, response)
  }
}

private func tokenLoginHome() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-token-login-test-\(UUID().uuidString)", isDirectory: true)
}

@Suite("token CLI login")
struct TokenLoginTests {
  @Test func aValidExistingCliCredentialIsTheSameLogin() async throws {
    let home = tokenLoginHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try ClientConfig(
      server: "http://cairn.example", token: "cairn_cli_existing",
      tokenExpiresAt: Date().timeIntervalSince1970 + 3600)
      .save(homeDirectory: home)
    let transport = TokenLoginTransport()

    let signedIn = try await TokenLogin.signIn(
      server: "http://cairn.example", token: "cairn_s_input",
      homeDirectory: home, transport: transport)

    #expect(signedIn.token == "cairn_cli_existing")
    #expect(await transport.mintRequests == 0)
  }

  @Test func concurrentCopiesOfOneLoginMintOneCliCredential() async throws {
    let home = tokenLoginHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = TokenLoginTransport(mintPause: .milliseconds(50))

    // Independent tasks stand in for independent agent processes. The first
    // exchange is deliberately slow so every one of them is already waiting
    // when the machine-wide credential appears.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<16 {
        group.addTask {
          _ = try await TokenLogin.signIn(
            server: "http://cairn.example", token: "cairn_s_input",
            homeDirectory: home, transport: transport)
        }
      }
      try await group.waitForAll()
    }

    #expect(await transport.mintRequests == 1)
    #expect(
      try ClientConfig.read(homeDirectory: home, environment: [:]).token == "cairn_cli_minted")
  }

  @Test func aRepeatedLoginAfterAnExchangeFailureDoesNotMintAgain() async throws {
    let home = tokenLoginHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let transport = TokenLoginTransport(mintStatus: 500)

    let first = try await TokenLogin.signIn(
      server: "http://cairn.example", token: "cairn_s_input",
      homeDirectory: home, transport: transport)
    let second = try await TokenLogin.signIn(
      server: "http://cairn.example", token: "cairn_s_input",
      homeDirectory: home, transport: transport)

    #expect(first.token == "cairn_s_input")
    #expect(second.token == "cairn_s_input")
    #expect(await transport.mintRequests == 1)
  }

  @Test func aDifferentAccountReplacesTheExistingCliCredential() async throws {
    let home = tokenLoginHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try ClientConfig(
      server: "http://cairn.example", token: "cairn_cli_existing",
      tokenExpiresAt: Date().timeIntervalSince1970 + 3600)
      .save(homeDirectory: home)
    let transport = TokenLoginTransport()

    let signedIn = try await TokenLogin.signIn(
      server: "http://cairn.example", token: "cairn_s_other",
      homeDirectory: home, transport: transport)

    #expect(signedIn.token == "cairn_cli_minted")
    #expect(await transport.mintRequests == 1)
  }

  @Test func anExternallyManagedScopedTokenIsSavedExactly() async throws {
    let home = tokenLoginHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try ClientConfig(
      server: "http://cairn.example", token: "cairn_cli_existing",
      tokenExpiresAt: Date().timeIntervalSince1970 + 3600)
      .save(homeDirectory: home)
    let transport = TokenLoginTransport()

    let signedIn = try await TokenLogin.signIn(
      server: "http://cairn.example", token: "alk_scoped",
      homeDirectory: home, transport: transport)

    #expect(signedIn.token == "alk_scoped")
    #expect(await transport.mintRequests == 0)
  }
}
