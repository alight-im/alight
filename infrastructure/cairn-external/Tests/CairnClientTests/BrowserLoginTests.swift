import Foundation
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@testable import CairnExternalFramework

#if canImport(Darwin) || canImport(Glibc)
  private func connectLoopback(port: UInt16) throws -> Int32 {
    #if canImport(Darwin)
      let socketType = Int32(SOCK_STREAM)
    #else
      let socketType = Int32(SOCK_STREAM.rawValue)
    #endif
    let descriptor = socket(AF_INET, socketType, 0)
    guard descriptor >= 0 else {
      throw ClientError("socket: \(String(cString: strerror(errno)))")
    }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian
    address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else {
      let failure = errno
      close(descriptor)
      throw ClientError("connect: \(String(cString: strerror(failure)))")
    }
    return descriptor
  }
#endif

private func loginTestHome() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-login-test-\(UUID().uuidString)", isDirectory: true)
}

@Suite("browser CLI login callbacks")
struct BrowserLoginTests {
  @Test func theIssuedLifetimeIsAcceptedWithTheCredential() throws {
    let credential = try #require(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token&expires_in_days=90",
        expectedState: "abc123"))
    #expect(credential.token == "cairn_cli_valid-token")
    #expect(credential.expiresAt != nil)
  }

  @Test func aCallbackWithoutALifetimeStaysBackwardCompatible() throws {
    let credential = try #require(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token",
        expectedState: "abc123"))
    #expect(credential.expiresAt == nil)
  }

  @Test func unexpectedDuplicateAndMalformedFieldsAreRejected() {
    let valid = "state=abc123&token=cairn_cli_valid-token&expires_in_days=90"
    #expect(BrowserLogin.validCallback("\(valid)&extra=1", expectedState: "abc123") == nil)
    #expect(BrowserLogin.validCallback("\(valid)&expires_in_days=90", expectedState: "abc123") == nil)
    #expect(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token&expires_in_days=zero",
        expectedState: "abc123") == nil)
    #expect(BrowserLogin.validCallback(valid, expectedState: "other") == nil)
  }

  @Test func aValidationOutageNeverDropsTheIssuedCredential() async throws {
    let home = loginTestHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let config = ClientConfig(server: "https://cairn.example", token: "cairn_cli_issued")
    let outcome = try await BrowserLogin.saveIssuedCredential(
      config, homeDirectory: home
    ) { () -> String? in
      // Validation starts only after the delivered credential is durable;
      // a crash or outage in the check cannot lose it.
      #expect(
        try ClientConfig.read(homeDirectory: home, environment: [:]).token
          == config.token)
      throw ClientError("the server cannot be reached")
    }
    #expect(outcome.validationError != nil)
    #expect(try ClientConfig.read(homeDirectory: home, environment: [:]).token == config.token)
  }

  #if canImport(Darwin) || canImport(Glibc)
    @Test func aSilentCallbackConnectionCannotHoldLoginOpenForever() async throws {
      let listener = try LoopbackHTTP(port: 0)
      let client = try connectLoopback(port: listener.port)
      defer { close(client) }
      let pending = try await Task.detached {
        try listener.accept(timeout: .seconds(2))
      }.value
      let connection = try #require(pending)
      defer { connection.close() }

      #expect(throws: ClientError.self) {
        try LoopbackHTTP.readRequest(connection, timeout: .milliseconds(50))
      }
    }
  #endif
}
