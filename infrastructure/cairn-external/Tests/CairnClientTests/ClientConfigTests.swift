import Foundation
import Testing

@testable import CairnAPIExternalFramework

private func tempHome(_ name: String) -> URL {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(name)-\(UUID().uuidString)")
  return root
}

/// Rust `private_file_tests::atomic_secret_files_are_private_and_replaceable`.
@Test func testAtomicSecretFilesArePrivateAndReplaceable() throws {
  let root = tempHome("config")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let target = root.appendingPathComponent("config.json")
  try writePrivateFile(at: target, contents: Data("first".utf8))
  try writePrivateFile(at: target, contents: Data("second".utf8))
  #expect(try Data(contentsOf: target) == Data("second".utf8))
  let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
  let mode = try #require(attributes[.posixPermissions] as? Int)
  #expect(mode & 0o077 == 0)
  // The randomized temp file is gone: the secret file is alone.
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
  try FileManager.default.removeItem(at: root)
}

@Test func deviceAuthorizationPreservesAConcurrentLogin() async throws {
  let home = tempHome("device-account")
  let initial = ClientConfig(server: "https://one.test", token: "cairn_cli_" + UUID().uuidString,
    tokenExpiresAt: Date().timeIntervalSince1970 + 300)
  let replacement = ClientConfig(server: "https://two.test", token: UUID().uuidString)
  try await ClientConfig.authorizeDevice(homeDirectory: home) { initial }
  #expect(try ClientConfig.read(homeDirectory: home, environment: [:]) == initial)
  await #expect(throws: ClientError.self) {
    try await ClientConfig.authorizeDevice(homeDirectory: home) {
      try replacement.save(homeDirectory: home)
      return initial
    }
  }
  #expect(try ClientConfig.read(homeDirectory: home, environment: [:]) == replacement)
  await #expect(throws: ClientError.self) {
    try await ClientConfig.authorizeDevice(homeDirectory: home) {
      ClientConfig(server: initial.server, token: initial.token, tokenExpiresAt: 0)
    }
  }
  #expect(try ClientConfig.read(homeDirectory: home, environment: [:]) == replacement)
  try FileManager.default.removeItem(at: home)
}

@Test func testConfigRoundTripsThroughTheHome() throws {
  let home = tempHome("roundtrip")
  let config = ClientConfig(server: "http://server:9000", token: "sekrit")
  try config.save(homeDirectory: home)
  let loaded = ClientConfig.load(environment: ["CAIRN_HOME": home.path])
  #expect(loaded.server == "http://server:9000")
  #expect(loaded.token == "sekrit")
  try FileManager.default.removeItem(at: home)
}

@Test func testSavingPreservesUnknownFieldsButDropsAStaleExpiry() throws {
  let home = tempHome("config-merge")
  let file = home.appendingPathComponent("config.json")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  try Data(#"{"server":"http://old","token":"old","tokenExpiresAt":123,"future":{"nested":true},"install":"desktop"}"#.utf8)
    .write(to: file)

  try ClientConfig(server: "http://new", token: "new").save(homeDirectory: home)
  let object = try #require(
    JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
  #expect((object["future"] as? [String: Any])?["nested"] as? Bool == true)
  #expect(object["install"] as? String == "desktop")
  #expect(object["tokenExpiresAt"] == nil)
  #expect(object["server"] as? String == "http://new")
  #expect(object["token"] as? String == "new")
  try FileManager.default.removeItem(at: home)
}

@Test func testSavingACredentialClearsRotationBackoff() throws {
  let home = tempHome("config-refresh-backoff")
  let file = home.appendingPathComponent("config.json")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  try Data(
    #"{"server":"http://server","token":"cairn_cli_old","tokenRefreshNotBefore":9999999999,"future":true}"#.utf8)
    .write(to: file)

  try ClientConfig(server: "http://server", token: "cairn_cli_new").save(homeDirectory: home)
  let object = try #require(
    JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
  #expect(object["tokenRefreshNotBefore"] == nil)
  #expect(object["future"] as? Bool == true)
  try FileManager.default.removeItem(at: home)
}

@Test func testSavingTheSameCredentialKeepsRotationBackoff() throws {
  let home = tempHome("config-refresh-backoff-same")
  let file = home.appendingPathComponent("config.json")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  try Data(
    #"{"server":"http://server","token":"cairn_cli_same","tokenRefreshNotBefore":123,"future":true}"#.utf8)
    .write(to: file)

  try ClientConfig(server: "http://server", token: "cairn_cli_same").save(homeDirectory: home)
  let object = try #require(
    JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
  #expect((object["tokenRefreshNotBefore"] as? NSNumber)?.doubleValue == 123)
  try FileManager.default.removeItem(at: home)
}

@Test func testRotationBackoffWaitsOutAConcurrentConfigWriter() async throws {
  let home = tempHome("config-refresh-backoff-busy")
  defer { try? FileManager.default.removeItem(at: home) }
  try ClientConfig(server: "http://server", token: "cairn_cli_same")
    .save(homeDirectory: home)
  let acquired = try ConfigFileLock.acquire(homeDirectory: home, blocking: true)
  let held = try #require(acquired)
  let release = Task {
    try? await Task.sleep(for: .milliseconds(50))
    held.unlock()
  }

  // A non-blocking epilogue would lose the verdict merely because another
  // writer's small atomic replacement was in flight, freeing every queued
  // client to mint its own doomed replacement. The writer finishing proves
  // there was no wedged lock; the backoff must survive that race.
  try ClientConfig.writeTokenRefreshNotBefore(
    123, homeDirectory: home, server: "http://server", token: "cairn_cli_same")
  await release.value
  #expect(ClientConfig.tokenRefreshNotBefore(homeDirectory: home) == 123)
}

@Test func testSavingAnUnchangedConfigDoesNotReplaceTheFile() throws {
  let home = tempHome("config-idempotent")
  let config = ClientConfig(server: "http://server", token: "same")
  try config.save(homeDirectory: home)
  let file = home.appendingPathComponent("config.json")
  let first = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
  try config.save(homeDirectory: home)
  let second = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
  #expect(first != nil && first == second)
  try FileManager.default.removeItem(at: home)
}

@Test func testAnExposedCredentialFileIsMadePrivateAgain() throws {
  let home = tempHome("config-permissions")
  let config = ClientConfig(server: "http://server", token: "same")
  try config.save(homeDirectory: home)
  let file = home.appendingPathComponent("config.json")
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o644], ofItemAtPath: file.path)
  let exposed = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber

  try config.save(homeDirectory: home)
  let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
  let mode = try #require(attributes[.posixPermissions] as? Int)
  #expect(mode & 0o077 == 0)
  #expect((attributes[.systemFileNumber] as? NSNumber) != exposed)
  try FileManager.default.removeItem(at: home)
}

@Test func testConcurrentSavesLeaveOneWholeCredentialConfig() async throws {
  let home = tempHome("config-concurrent")
  defer { try? FileManager.default.removeItem(at: home) }
  try await withThrowingTaskGroup(of: Void.self) { group in
    for index in 0..<32 {
      group.addTask {
        try ClientConfig(
          server: "http://server\(index)", token: "server\(index)")
          .save(homeDirectory: home)
      }
    }
    try await group.waitForAll()
  }
  let object = try #require(
    JSONSerialization.jsonObject(
      with: Data(contentsOf: home.appendingPathComponent("config.json"))) as? [String: Any])
  let server = try #require(object["server"] as? String)
  #expect(object["token"] as? String == server.replacingOccurrences(of: "http://", with: ""))
}

@Test func testTokenExpiryRoundTripsAndNeverAppliesToAnEnvironmentToken() throws {
  let home = tempHome("token-expiry")
  let expiry = Date().timeIntervalSince1970 + 3600
  try ClientConfig(server: "http://server", token: "file-token", tokenExpiresAt: expiry)
    .save(homeDirectory: home)
  #expect(ClientConfig.load(environment: ["CAIRN_HOME": home.path]).tokenExpiresAt == expiry)
  let overridden = ClientConfig.load(environment: [
    "CAIRN_HOME": home.path,
    "CAIRN_TOKEN": "environment-token",
  ])
  #expect(overridden.tokenExpiresAt == nil)
  try FileManager.default.removeItem(at: home)
}

#if canImport(Darwin) || canImport(Glibc)
  /// Concurrent logins and credential rotations are serialized by the side
  /// lock, while atomic replacement protects readers. Whatever writer wins
  /// last, the file left behind is one complete config — never a torn or
  /// interleaved JSON document.
  @Test func testConcurrentConfigWritersLeaveOneCompleteConfig() async throws {
    let home = tempHome("config-race")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<16 {
        group.addTask {
          try ClientConfig(server: "http://server-\(index)", token: "token-\(index)")
            .save(homeDirectory: home)
        }
      }
      for try await _ in group {}
    }
    let data = try Data(contentsOf: home.appendingPathComponent("config.json"))
    let written = try JSONDecoder().decode(ClientConfig.self, from: data)
    #expect(written.server.replacingOccurrences(of: "http://server-", with: "")
      == written.token.replacingOccurrences(of: "token-", with: ""))
    try FileManager.default.removeItem(at: home)
  }

  @Test func testConfigLockExcludesAnotherWriter() throws {
    let home = tempHome("config-lock")
    let first = try ConfigFileLock.acquire(homeDirectory: home, blocking: true)
    #expect(first != nil)
    let blocked = try ConfigFileLock.acquire(homeDirectory: home, blocking: false)
    #expect(blocked == nil)
    first?.unlock()
    let after = try ConfigFileLock.acquire(homeDirectory: home, blocking: false)
    #expect(after != nil)
    after?.unlock()
    try FileManager.default.removeItem(at: home)
  }

  @Test func testAWedgedConfigLockFailsInsteadOfHangingForever() throws {
    let home = tempHome("config-lock-timeout")
    defer { try? FileManager.default.removeItem(at: home) }
    let held = try ConfigFileLock.acquire(homeDirectory: home, blocking: true)
    defer { held?.unlock() }
    #expect(throws: ClientError.self) {
      _ = try ConfigFileLock.acquire(
        homeDirectory: home, blocking: true, maximumWait: 0.02)
    }
  }
#endif

@Test func testEnvironmentWinsOverTheFile() throws {
  let home = tempHome("env")
  try ClientConfig(server: "http://file", token: "file-token")
    .save(homeDirectory: home)
  let loaded = ClientConfig.load(environment: [
    "CAIRN_HOME": home.path,
    "CAIRN_SERVER": "http://env",
    "CAIRN_TOKEN": "env-token",
  ])
  #expect(loaded.server == "http://env")
  #expect(loaded.token == "env-token")
  try FileManager.default.removeItem(at: home)
}

@Test func testLoadDefaultsAndTrimsTrailingSlash() throws {
  let home = tempHome("defaults")
  // No file at all: no server, never a development default; the client
  // refuses to start instead.
  let loaded = ClientConfig.load(environment: ["CAIRN_HOME": home.path])
  #expect(loaded.server == "")
  #expect(throws: ClientError.self) {
    _ = try ClientApi(config: ClientConfig(server: loaded.server, token: "t"))
  }
  #expect(loaded.token == "")
  // A trailing slash is trimmed, several of them too.
  let slashed = ClientConfig.load(environment: [
    "CAIRN_HOME": home.path,
    "CAIRN_SERVER": "http://server//",
  ])
  #expect(slashed.server == "http://server")
}

@Test func testCairnHomeBeatsTheUserDirectory() {
  let home = ClientConfig.home(environment: [
    "CAIRN_HOME": "/tmp/custom-home",
    "HOME": "/Users/someone",
  ])
  #expect(home.path == "/tmp/custom-home")
}

@Test func testDaemonInfoRoundTrips() throws {
  let home = tempHome("daemon")
  let info = DaemonInfo(port: 8788, secret: "shh", pid: 1234, binary: "/daemon/cairnd")
  try info.save(homeDirectory: home)
  let loaded = try #require(DaemonInfo.load(homeDirectory: home))
  #expect(loaded.port == 8788)
  #expect(loaded.secret == "shh")
  #expect(loaded.pid == 1234)
  #expect(loaded.binary == "/daemon/cairnd")
  #expect(DaemonInfo.path(homeDirectory: home).lastPathComponent == "daemon.json")
  // The secret file is private, like `write_private` wrote it.
  let attributes = try FileManager.default.attributesOfItem(
    atPath: DaemonInfo.path(homeDirectory: home).path)
  let mode = try #require(attributes[.posixPermissions] as? Int)
  #expect(mode & 0o077 == 0)
  try FileManager.default.removeItem(at: home)
}

@Test func testDaemonInfoBeforeBinaryStillLoads() throws {
  let home = tempHome("daemon-old")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  try Data("{\"port\":8788,\"secret\":\"shh\",\"pid\":1234}".utf8)
    .write(to: DaemonInfo.path(homeDirectory: home))
  let loaded = try #require(DaemonInfo.load(homeDirectory: home))
  #expect(loaded.binary == nil)
  try FileManager.default.removeItem(at: home)
}

@Test func testJoinAndParent() {
  #expect(join("", "name") == "name")
  #expect(join("a/b", "c") == "a/b/c")
  #expect(parent("a/b/c") == "a/b")
  #expect(parent("top") == "")
}
