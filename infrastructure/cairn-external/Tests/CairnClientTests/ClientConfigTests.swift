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

@Test func testConfigRoundTripsThroughTheHome() throws {
  let home = tempHome("roundtrip")
  let config = ClientConfig(server: "http://server:9000", token: "sekrit")
  try config.save(homeDirectory: home)
  let loaded = ClientConfig.load(environment: ["CAIRN_HOME": home.path])
  #expect(loaded.server == "http://server:9000")
  #expect(loaded.token == "sekrit")
  try FileManager.default.removeItem(at: home)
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
