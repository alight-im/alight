#if os(macOS)
import Darwin
import Foundation
import TarwinArchHosted
import XCTest

/// Benchmarks process launch against unrelated live hosted processes. The
/// launch primitive holds no registry of children, so its cost is the host
/// spawn itself and must not follow how many tasks the hosted kernel already
/// supervises.
final class HostProcessBenchmarks: XCTestCase {
  private final class NoopExceptionSink: HostExceptionSink, @unchecked Sendable {
    func handle(_ exception: HostException) -> HostExceptionDisposition { .terminate }
    func taskTerminationFinished(_ exception: HostException, status: Int32) {}
  }

  private func measureLaunch(liveCount: Int) throws -> Double {
    var live: [HostProcess] = []
    for _ in 0..<liveCount {
      let bootstrap = try HostPort.receive()
      let send = try bootstrap.makeSend()
      live.append(try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send))
    }
    defer {
      for process in live { try? process.terminate() }
    }

    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed: UInt64
      do {
        let bootstrap = try HostPort.receive()
        let send = try bootstrap.makeSend()
        let start = clock.monotonicNanos()
        let process = try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send)
        elapsed = clock.monotonicNanos() - start
        try process.terminate()
      }
      best = min(best, Double(elapsed))
    }
    return best
  }

  private func measureExceptionLaunch(
    liveCount: Int, exceptionPort: borrowing HostPort
  ) throws -> Double {
    var live: [HostProcess] = []
    for _ in 0..<liveCount {
      let bootstrap = try HostPort.receive()
      let send = try bootstrap.makeSend()
      live.append(try HostProcess.spawn(
        executable: "/usr/bin/true", bootstrapPort: send, exceptionPort: exceptionPort))
    }
    defer {
      for process in live { try? process.terminate() }
    }

    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed: UInt64
      do {
        let bootstrap = try HostPort.receive()
        let send = try bootstrap.makeSend()
        let start = clock.monotonicNanos()
        let process = try HostProcess.spawn(
          executable: "/usr/bin/true", bootstrapPort: send, exceptionPort: exceptionPort)
        elapsed = clock.monotonicNanos() - start
        try process.terminate()
      }
      best = min(best, Double(elapsed))
    }
    return best
  }

  private func measureReap(liveCount: Int) throws -> Double {
    var live: [HostProcess] = []
    for _ in 0..<liveCount {
      let bootstrap = try HostPort.receive()
      let send = try bootstrap.makeSend()
      live.append(try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send))
    }
    defer {
      for process in live { try? process.terminate() }
    }

    let queue = try HostEventQueue()
    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let bootstrap = try HostPort.receive()
      let send = try bootstrap.makeSend()
      let process = try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send)
      let exitToken = try process.registerExit(on: queue)
      try process.resume()
      let events = try queue.wait(timeoutNanos: 2_000_000_000)
      guard events.contains(where: { $0.token == exitToken }) else {
        throw HostError("process exit benchmark edge", code: ETIMEDOUT)
      }
      let start = clock.monotonicNanos()
      let exit = try process.reap()
      let elapsed = clock.monotonicNanos() - start
      guard exit != nil else { throw HostError("process exit benchmark reap", code: ECHILD) }
      best = min(best, Double(elapsed))
    }
    return best
  }

  func testProcessLaunchDoesNotScanLiveProcesses() throws {
    let small = try measureLaunch(liveCount: 0)
    let large = try measureLaunch(liveCount: 16)
    print("benchmark hosted process launch: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 20_000_000,
      "process launch grows with the number of live hosted processes")
  }

  func testExceptionProcessLaunchDoesNotScanLiveProcesses() throws {
    let exceptions = try HostExceptionPort(sink: NoopExceptionSink())
    try withExtendedLifetime(exceptions) {
      let exceptionSend = try exceptions.makeSend()
      let small = try measureExceptionLaunch(liveCount: 0, exceptionPort: exceptionSend)
      let large = try measureExceptionLaunch(liveCount: 16, exceptionPort: exceptionSend)
      print("benchmark hosted exception process launch: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
      XCTAssertLessThan(large, small * 8 + 20_000_000,
        "exception process launch grows with the number of live hosted processes")
    }
  }

  func testProcessReapDoesNotScanLiveProcesses() throws {
    let small = try measureReap(liveCount: 0)
    let large = try measureReap(liveCount: 16)
    print("benchmark hosted process reap: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 20_000_000,
      "process reap grows with the number of live hosted processes")
  }
}
#endif
