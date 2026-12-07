import Foundation
import Synchronization
import TarwinNetFS
import XCTest

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Exact-byte transport over the parent end of a socket pair. Unlike a pipe
/// write, a socket write can suppress SIGPIPE on the socket, so a failing
/// client process reports its own nonzero exit instead of taking down the
/// test runner while the server answers its last frame.
private final class NinePServerInteropSocketTransport: NinePByteTransport {
  let descriptor: Int32
  private let openState = Mutex(true)

  init?(descriptor: Int32) {
    guard descriptor >= 0 else { return nil }
    self.descriptor = descriptor
    #if canImport(Darwin)
    var yes: Int32 = 1
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    #endif
  }

  func invalidate() {
    let closeNow = openState.withLock { open in
      guard open else { return false }
      open = false
      return true
    }
    guard closeNow else { return }
    // Shutdown wakes the blocked receiver before the descriptor is closed;
    // closing alone is not specified to interrupt a blocking recv and could
    // otherwise leave the server thread waiting forever after client exit.
    _ = shutdown(descriptor, SHUT_RDWR)
    _ = close(descriptor)
  }

  private var open: Bool { openState.withLock { $0 } }

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard open else { return false }
    if bytes.isEmpty { return true }
    var done = 0
    while done < bytes.count {
      let written = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = MSG_NOSIGNAL
        #endif
        return send(descriptor, base.advanced(by: done), bytes.count - done, flags)
      }
      if written > 0 {
        done += written
      } else if written < 0, errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard open, count >= 0 else { return nil }
    if count == 0 { return [] }
    var result = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let amount = result.withUnsafeMutableBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return recv(descriptor, base.advanced(by: done), count - done, 0)
      }
      if amount > 0 {
        done += amount
      } else if amount < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return result
  }
}

/// The server is started once and then owned by exactly this worker thread.
/// Foundation's thread closure is sendable in Swift 6, so the transfer is
/// explicit rather than hidden behind a data-race-prone shared reference.
private struct NinePServerThreadBox<T>: @unchecked Sendable {
  let value: T
}

private final class NinePServerThreadResult: @unchecked Sendable {
  private let state = Mutex<String?>(nil)

  func record(_ error: Error) {
    state.withLock { value in
      if value == nil { value = String(describing: error) }
    }
  }

  var error: String? { state.withLock { $0 } }
}

/// Runs `ninep_client_ref.py` as a real subprocess speaking binary 9P frames
/// on a socket pair while the production `NinePServer` serves the other end
/// in a worker thread. The Python implementation shares no code with either
/// Swift side; protocol bytes are the only interface.
private final class IndependentNinePClientProcess {
  let process = Process()
  let transport: NinePServerInteropSocketTransport
  let thread: Thread
  let result = NinePServerThreadResult()

  init?(volume: MemoryWritableVolume, python: String, script: String, arguments: [String]) {
    var pair: [Int32] = [-1, -1]
    #if canImport(Darwin)
    let socketType = SOCK_STREAM
    #else
    let socketType = Int32(SOCK_STREAM.rawValue)
    #endif
    guard socketpair(AF_UNIX, socketType, 0, &pair) == 0 else { return nil }
    let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script] + arguments
    process.standardInput = child
    process.standardOutput = child

    do {
      try process.run()
    } catch {
      _ = close(pair[0])
      _ = close(pair[1])
      return nil
    }
    _ = close(pair[1])
    guard let transport = NinePServerInteropSocketTransport(descriptor: pair[0]) else {
      process.terminate()
      _ = close(pair[0])
      return nil
    }
    self.transport = transport
    let server = NinePServerThreadBox(value: NinePServer(volume: volume, transport: transport))
    let result = self.result
    thread = Thread {
      do {
        try server.value.serve()
      } catch {
        result.record(error)
      }
    }
    thread.start()
  }

  deinit { transport.invalidate() }

  func finish(file: StaticString = #filePath, line: UInt = #line) throws {
    let deadline = Date().addingTimeInterval(10)
    while process.isRunning, Date() < deadline {
      usleep(10_000)
    }
    if process.isRunning {
      process.terminate()
      XCTFail("independent 9P client did not finish", file: file, line: line)
    }
    process.waitUntilExit()
    transport.invalidate()
    let threadDeadline = Date().addingTimeInterval(2)
    while thread.isExecuting, Date() < threadDeadline {
      usleep(10_000)
    }
    XCTAssertFalse(thread.isExecuting, "9P server thread did not finish", file: file, line: line)
    XCTAssertEqual(process.terminationStatus, 0, file: file, line: line)
    if let error = result.error {
      // End-of-stream is the correct terminal state after a successful
      // client process exits: exact-byte framing cannot represent a clean
      // unmount, so the server's documented terminal error is expected here.
      XCTAssertEqual(error, "transportLost", file: file, line: line)
    }
  }
}

final class NinePServerIndependentClientTests: XCTestCase {
  private func executableOnSearchPath(_ name: String) -> String? {
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
      let path = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
      if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
  }

  private func harness(arguments: [String]) throws -> IndependentNinePClientProcess {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = root.appendingPathComponent("external-reference/tools/ninep_client_ref.py").path
    let python = try XCTUnwrap(
      executableOnSearchPath("python3"), "python3 is required for independent 9P wire evidence")
    return try XCTUnwrap(IndependentNinePClientProcess(
      volume: MemoryWritableVolume(), python: python, script: script, arguments: arguments))
  }

  /// A second implementation of the 9P2000.L client side drives creation,
  /// positional I/O, resize, directory enumeration, hard-link qid identity,
  /// symlinks, staged xattrs, rename, unlink, statfs and fsync through real
  /// frames. The Swift server is not stubbed and the harness does not share
  /// protocol code with the production Swift client.
  func testLinuxIndependentClientDrivesProductionServer() throws {
    try harness(arguments: []).finish()
  }

  /// The same independent implementation then speaks base 9P2000, covering
  /// the different attach shape, create/open state, exact stat protocol
  /// behavior implicitly exercised through file I/O, dot/dot-dot walks and
  /// removal. This is server evidence independent of `NinePClient`.
  func testBaseIndependentClientDrivesProductionServer() throws {
    try harness(arguments: ["--base"]).finish()
  }
}
