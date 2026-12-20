import Foundation
import MeshScaleCore
import MeshScaleKit
import NIOPosix
import Testing
@testable import MeshScaleAgent
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The daemon's control socket across restarts: a file an earlier run left
/// behind never stops the next start, and a live daemon's socket is never
/// taken over.
@Suite("Daemon control socket")
struct IPCSocketTests {
  @Test("a socket file left by a run that died is reclaimed and served, and removed when serving ends")
  func staleSocketIsReclaimed() async throws {
    let path = Self.socketPath()
    try Self.leaveStaleSocket(at: path)
    #expect(try IPCSocketPath.answers(path) == false)

    let server = IPCServer(path: path) { _ in .failure("test") }
    let serving = Task { try await server.run(on: MultiThreadedEventLoopGroup.singleton) }
    try await Self.waitUntilAnswering(path)
    await server.close()
    try await serving.value
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  @Test("a socket a live daemon serves is refused and left in place")
  func liveSocketIsRefused() async throws {
    let path = Self.socketPath()
    let first = IPCServer(path: path) { _ in .failure("test") }
    let serving = Task { try await first.run(on: MultiThreadedEventLoopGroup.singleton) }
    try await Self.waitUntilAnswering(path)

    let second = IPCServer(path: path) { _ in .failure("test") }
    await #expect(throws: MeshScaleError.self) {
      try await second.run(on: MultiThreadedEventLoopGroup.singleton)
    }
    #expect(try IPCSocketPath.answers(path))

    await first.close()
    try await serving.value
  }

  @Test("a path that is not a socket is refused and left untouched")
  func nonSocketIsRefused() throws {
    let path = Self.socketPath()
    #expect(FileManager.default.createFile(atPath: path, contents: Data("keep".utf8)))
    defer { IPCSocketPath.release(path) }
    #expect(throws: MeshScaleError.self) { try IPCSocketPath.claim(path) }
    #expect(FileManager.default.contents(atPath: path) == Data("keep".utf8))
  }

  @Test("a free path is free")
  func freePath() throws {
    #expect(try IPCSocketPath.claim(Self.socketPath()) == .free)
  }

  /// A short path in the temporary directory: unix socket paths are limited
  /// to about a hundred bytes.
  static func socketPath() -> String {
    FileManager.default.temporaryDirectory
      .appending(path: "ms-\(UUID().uuidString.prefix(8)).sock").path()
  }

  /// Binds a unix socket at `path` and closes it without removing the file,
  /// the way a killed or crashed daemon leaves it.
  static func leaveStaleSocket(at path: String) throws {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    #if canImport(Glibc)
    let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    #endif
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0)
    try #require(listen(descriptor, 1) == 0)
  }

  /// Waits until a server accepts connections at `path`.
  static func waitUntilAnswering(_ path: String) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if FileManager.default.fileExists(atPath: path), try IPCSocketPath.answers(path) { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("nothing served \(path) within ten seconds")
  }
}
