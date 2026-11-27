import Foundation
import MeshScaleCore
import Testing

@testable import MeshScaleAgent

/// The Linux resolver integration: `/etc/resolv.conf` points straight at
/// Magic DNS, whatever systemd-resolved machinery was there is gone, and
/// release restores what was.
@Suite(.serialized)
struct ResolverIntegrationTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "meshscale-resolver-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  @Test func resolvConfNamesMagicDNSDirectly() async throws {
    let directory = try scratch()
    let resolvConf = directory.appending(path: "resolv.conf")
    try "nameserver 192.0.2.53\n".write(to: resolvConf, atomically: false, encoding: .utf8)
    let integration = SystemdResolvedIntegration(
      dropIn: directory.appending(path: "resolved.conf.d/zz-meshscale.conf"),
      resolvConf: resolvConf)
    try await integration.route(zone: "mesh", names: [], to: Endpoint(host: "::1", port: 53))
    let written = try String(contentsOf: resolvConf, encoding: .utf8)
    #expect(written.contains("nameserver ::1"))
    #expect(!written.contains("192.0.2.53"))
    try await integration.release()
  }

  @Test func symlinkedResolvConfIsReplacedNotFollowed() async throws {
    let directory = try scratch()
    let target = directory.appending(path: "elsewhere.conf")
    try "nameserver 192.0.2.53\n".write(to: target, atomically: false, encoding: .utf8)
    let resolvConf = directory.appending(path: "resolv.conf")
    try FileManager.default.createSymbolicLink(atPath: resolvConf.path(), withDestinationPath: target.path())
    let integration = SystemdResolvedIntegration(
      dropIn: directory.appending(path: "resolved.conf.d/zz-meshscale.conf"),
      resolvConf: resolvConf)
    try await integration.route(zone: "mesh", names: [], to: Endpoint(host: "::1", port: 53))
    // The link itself is gone — and the target it pointed at is untouched.
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: resolvConf.path())) == nil)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("192.0.2.53"))
    try await integration.release()
  }

  @Test func releaseRestoresTheOriginal() async throws {
    let directory = try scratch()
    let resolvConf = directory.appending(path: "resolv.conf")
    try "nameserver 192.0.2.53\n".write(to: resolvConf, atomically: false, encoding: .utf8)
    let integration = SystemdResolvedIntegration(
      dropIn: directory.appending(path: "resolved.conf.d/zz-meshscale.conf"),
      resolvConf: resolvConf)
    try await integration.route(zone: "mesh", names: [], to: Endpoint(host: "::1", port: 53))
    try await integration.release()
    #expect(try String(contentsOf: resolvConf, encoding: .utf8) == "nameserver 192.0.2.53\n")
  }

  @Test func legacyDropInsAreRemoved() async throws {
    let directory = try scratch()
    let dropInDirectory = directory.appending(path: "resolved.conf.d")
    try FileManager.default.createDirectory(at: dropInDirectory, withIntermediateDirectories: true)
    for name in ["zz-meshscale.conf", "meshscale.conf"] {
      try "[Resolve]\n".write(to: dropInDirectory.appending(path: name), atomically: false, encoding: .utf8)
    }
    let resolvConf = directory.appending(path: "resolv.conf")
    try "nameserver 192.0.2.53\n".write(to: resolvConf, atomically: false, encoding: .utf8)
    let integration = SystemdResolvedIntegration(
      dropIn: dropInDirectory.appending(path: "zz-meshscale.conf"),
      resolvConf: resolvConf)
    try await integration.route(zone: "mesh", names: [], to: Endpoint(host: "::1", port: 53))
    for name in ["zz-meshscale.conf", "meshscale.conf"] {
      #expect(!FileManager.default.fileExists(atPath: dropInDirectory.appending(path: name).path()))
    }
    try await integration.release()
  }

  @Test func aNonStandardPortIsRefused() async throws {
    let directory = try scratch()
    let resolvConf = directory.appending(path: "resolv.conf")
    try "nameserver 192.0.2.53\n".write(to: resolvConf, atomically: false, encoding: .utf8)
    let integration = SystemdResolvedIntegration(
      dropIn: directory.appending(path: "resolved.conf.d/zz-meshscale.conf"),
      resolvConf: resolvConf)
    await #expect(throws: (any Error).self) {
      try await integration.route(zone: "mesh", names: [], to: Endpoint(host: "::1", port: 5354))
    }
    // And resolv.conf is untouched.
    #expect(try String(contentsOf: resolvConf, encoding: .utf8) == "nameserver 192.0.2.53\n")
  }
}
